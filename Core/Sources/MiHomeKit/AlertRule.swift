import Foundation

public struct AlertRule: Codable, Hashable, Sendable, Identifiable {
    public enum Trigger: Codable, Hashable, Sendable {
        case offline, above(Double), below(Double), equals(Int)

        func matches(_ v: Double) -> Bool {
            switch self {
            case .offline: false
            case .above(let x): v > x
            case .below(let x): v < x
            case .equals(let x): v == Double(x)
            }
        }
    }
    public var id = UUID()
    public var deviceId: String
    public var property: PropertyID?
    public var trigger: Trigger
    /// 条件持续多久才提醒，0 为立即。
    public var holdMinutes = 0
    /// 条件仍成立时的重复间隔，0 为不重复。
    public var repeatMinutes = 0
    public var isEnabled = true

    public init(deviceId: String, property: PropertyID?, trigger: Trigger) {
        self.deviceId = deviceId; self.property = property; self.trigger = trigger
    }

    /// nil 表示当前无法判断（离线、无权限、尚未读取）。
    public func isMet(value: JSONValue?, isOnline: Bool) -> Bool? {
        if trigger == .offline { return !isOnline }
        guard isOnline, let v = value?.numericValue else { return nil }
        return trigger.matches(v)
    }
}

/// 决定何时提醒。状态可持久化，重启应用不会重复提醒同一件事。
public struct RuleEngine: Codable, Sendable {
    struct State: Codable { var since: Date, lastSeen: Date, lastFired: Date? }
    private var states: [UUID: State] = [:]
    /// 超过该时长没有观察（睡眠、断网），持续时间重新计算。
    static let maxGap: TimeInterval = 600

    public init() {}

    public mutating func evaluate(_ rules: [AlertRule], now: Date, isQuiet: Bool,
                                  isMet: (AlertRule) -> Bool?) -> [AlertRule] {
        let active = Set(rules.filter(\.isEnabled).map(\.id))
        states = states.filter { active.contains($0.key) }
        var fired: [AlertRule] = []
        for rule in rules where rule.isEnabled {
            guard let met = isMet(rule) else { continue }
            guard met else { states[rule.id] = nil; continue }
            var s = states[rule.id] ?? State(since: now, lastSeen: now, lastFired: nil)
            if now.timeIntervalSince(s.lastSeen) > Self.maxGap, s.lastFired == nil { s.since = now }
            s.lastSeen = now
            let due = if let last = s.lastFired {
                rule.repeatMinutes > 0 && now.timeIntervalSince(last) >= Double(rule.repeatMinutes) * 60
            } else {
                now.timeIntervalSince(s.since) >= Double(rule.holdMinutes) * 60
            }
            // 免打扰期间不记为已提醒，结束后若条件仍成立会补发。
            if due && !isQuiet { s.lastFired = now; fired.append(rule) }
            states[rule.id] = s
        }
        return fired
    }
}

public struct QuietHours: Codable, Hashable, Sendable {
    public var isEnabled = false
    /// 当天零点起的分钟数。
    public var start = 23 * 60
    public var end = 7 * 60
    public init() {}

    public func contains(_ date: Date, calendar: Calendar = .current) -> Bool {
        guard isEnabled, start != end else { return false }
        let c = calendar.dateComponents([.hour, .minute], from: date)
        let m = c.hour! * 60 + c.minute!
        return start < end ? (start..<end).contains(m) : (m >= start || m < end)
    }
}
