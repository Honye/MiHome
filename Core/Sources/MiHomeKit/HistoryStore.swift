import Foundation
import SQLite3

public struct HistoryPoint: Sendable, Identifiable {
    public let date: Date
    public let average: Double
    public let minimum: Double
    public let maximum: Double
    /// 连续记录的编号；中间有缺口时递增，绘图时不跨缺口连线。
    public let segment: Int
    public var id: Date { date }
}

/// 历史数据：本机采样，加上从云端取回的每小时数值。
public actor HistoryStore {
    private var db: OpaquePointer?
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    public struct Failure: LocalizedError {
        let message: String
        public var errorDescription: String? { "历史记录无法访问：\(message)" }
    }

    public init(url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var handle: OpaquePointer?
        let ok = sqlite3_open(url.path, &handle) == SQLITE_OK && sqlite3_exec(handle, """
            PRAGMA journal_mode=WAL;
            CREATE TABLE IF NOT EXISTS samples(key TEXT NOT NULL, t INTEGER NOT NULL, v REAL NOT NULL,
              PRIMARY KEY(key, t)) WITHOUT ROWID;
            """, nil, nil, nil) == SQLITE_OK
        guard ok else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "无法打开"
            sqlite3_close(handle)
            throw Failure(message: message)
        }
        db = handle
    }

    isolated deinit { sqlite3_close(db) }

    public static func key(_ id: PropertyID) -> String { "\(id.did)/\(id.siid)/\(id.piid)" }

    public func record(_ values: [PropertyID: Double], at date: Date = .now, retentionDays: Int = 365) throws {
        try run("BEGIN")
        do {
            for (id, v) in values {
                try run("INSERT OR REPLACE INTO samples VALUES(?1, ?2, ?3)", Self.key(id), Int64(date.timeIntervalSince1970), v)
            }
            try run("DELETE FROM samples WHERE t < ?1", Int64(date.timeIntervalSince1970) - Int64(retentionDays) * 86400)
            try run("COMMIT")
        } catch { try? run("ROLLBACK"); throw error }
    }

    /// 用云端的每小时数值补上本机没有采样的小时；已有本机采样的小时不动。
    public func fill(_ id: PropertyID, hourly: [Date: Double]) throws {
        let key = Self.key(id)
        try run("BEGIN")
        do {
            for (date, v) in hourly {
                try run("""
                    INSERT INTO samples SELECT ?1, ?2, ?3
                    WHERE NOT EXISTS(SELECT 1 FROM samples WHERE key = ?1 AND t >= ?2 AND t < ?2 + 3600)
                    """, key, Int64(date.timeIntervalSince1970), v)
            }
            try run("COMMIT")
        } catch { try? run("ROLLBACK"); throw error }
    }

    /// 按 bucket 秒聚合。没有采样的时段不产生点。interval 为预期的采样间隔，超过两倍视为缺口。
    /// 先按小时平均，避免采样较密的小时在日均值中占比过大。
    public func series(_ id: PropertyID, from: Date, to: Date, bucket: Int, interval: Int = 300,
                       timeZone: TimeZone = .current) throws -> [HistoryPoint] {
        let offset = Int64(timeZone.secondsFromGMT(for: to))
        var rows: [(Int64, Double, Double, Double)] = []
        try run("""
            SELECT b, avg(a), min(lo), max(hi) FROM (
              SELECT (t + ?4) / ?5 * ?5 - ?4 AS b, avg(v) AS a, min(v) AS lo, max(v) AS hi FROM samples
              WHERE key = ?1 AND t >= ?2 AND t <= ?3 GROUP BY b, t / 3600)
            GROUP BY b ORDER BY b
            """, Self.key(id), Int64(from.timeIntervalSince1970), Int64(to.timeIntervalSince1970), offset, Int64(bucket)) {
            rows.append((sqlite3_column_int64($0, 0), sqlite3_column_double($0, 1),
                         sqlite3_column_double($0, 2), sqlite3_column_double($0, 3)))
        }
        var segment = 0, previous: Int64?
        return rows.map { t, a, lo, hi in
            if let p = previous, t - p > Int64(max(bucket, interval)) * 2 { segment += 1 }
            previous = t
            return HistoryPoint(date: Date(timeIntervalSince1970: Double(t)), average: a, minimum: lo, maximum: hi, segment: segment)
        }
    }

    /// 由功率（W）采样积分得到每日用电（kWh）。超过 15 分钟的缺口不计入，因此可能偏低。
    public func dailyEnergy(power id: PropertyID, from: Date, to: Date, calendar: Calendar = .current) throws -> [(day: Date, kWh: Double)] {
        try daily(id, from, to, calendar) { a, b in b.0 - a.0 <= 900 ? (a.1 + b.1) / 2 * (b.0 - a.0) / 3_600_000 : 0 }
    }

    /// 由累计电量（kWh）得到每日增量。读数变小视为设备清零，忽略该次差值。
    public func dailyIncrease(total id: PropertyID, from: Date, to: Date, calendar: Calendar = .current) throws -> [(day: Date, kWh: Double)] {
        try daily(id, from, to, calendar) { a, b in max(0, b.1 - a.1) }
    }

    private func daily(_ id: PropertyID, _ from: Date, _ to: Date, _ calendar: Calendar,
                       _ amount: ((Double, Double), (Double, Double)) -> Double) throws -> [(day: Date, kWh: Double)] {
        var rows: [(Double, Double)] = []
        try run("SELECT t, v FROM samples WHERE key = ?1 AND t >= ?2 AND t <= ?3 ORDER BY t",
                Self.key(id), Int64(from.timeIntervalSince1970), Int64(to.timeIntervalSince1970)) {
            rows.append((sqlite3_column_double($0, 0), sqlite3_column_double($0, 1)))
        }
        var days: [Date: Double] = [:]
        for (a, b) in zip(rows, rows.dropFirst()) {
            days[calendar.startOfDay(for: Date(timeIntervalSince1970: b.0)), default: 0] += amount(a, b)
        }
        return days.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
    }

    public func clear() throws { try run("DELETE FROM samples"); try run("VACUUM") }

    private func run(_ sql: String, _ args: any Sendable..., row: (OpaquePointer) -> Void = { _ in }) throws {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else { throw failure() }
        defer { sqlite3_finalize(statement) }
        for (i, a) in args.enumerated() {
            let n = Int32(i + 1)
            switch a {
            case let s as String: sqlite3_bind_text(statement, n, s, -1, Self.transient)
            case let v as Int64: sqlite3_bind_int64(statement, n, v)
            case let v as Double: sqlite3_bind_double(statement, n, v)
            default: preconditionFailure("不支持的参数类型")
            }
        }
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: row(statement)
            case SQLITE_DONE: return
            default: throw failure()
            }
        }
    }
    private func failure() -> Failure { Failure(message: String(cString: sqlite3_errmsg(db))) }
}
