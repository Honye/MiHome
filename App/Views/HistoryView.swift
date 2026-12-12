import Charts
import MiHomeKit
import SwiftUI

struct HistoryView: View {
    enum Range: String, CaseIterable, Identifiable {
        case day = "日", week = "周", month = "月"
        var id: Self { self }
        var seconds: TimeInterval { switch self { case .day: 86400; case .week: 7 * 86400; case .month: 30 * 86400 } }
        var bucket: Int { switch self { case .day: 300; case .week: 3600; case .month: 86400 } }
    }

    @Environment(HomeStore.self) private var store
    @AppStorage("historyReading") private var selectedId = ""
    @State private var range = Range.day
    @State private var points: [HistoryPoint] = []
    @State private var energy: [(day: Date, kWh: Double)] = []
    @State private var error: String?

    private var readings: [HomeStore.Reading] { store.trackedReadings }
    private var reading: HomeStore.Reading? { readings.first { $0.id == selectedId } ?? readings.first }

    var body: some View {
        if let reading {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Picker("数据", selection: Binding { reading.id } set: { selectedId = $0 }) {
                        ForEach(readings) { Text("\($0.device.name) · \($0.control.title)").tag($0.id) }
                    }
                    .labelsHidden().frame(maxWidth: 340)
                    Spacer()
                    Picker("范围", selection: $range) { ForEach(Range.allCases) { Text($0.rawValue).tag($0) } }
                        .pickerStyle(.segmented).labelsHidden().fixedSize()
                }
                if let error = error ?? store.historyError {
                    ContentUnavailableView("无法读取历史记录", systemImage: "exclamationmark.triangle", description: Text(error))
                } else if points.isEmpty {
                    ContentUnavailableView("还没有记录", systemImage: "chart.xyaxis.line",
                        description: Text("这项数据在米家云没有历史，由这台 Mac 每 5 分钟记录一次。应用退出或 Mac 睡眠时不会记录。"))
                } else if isEnergy && energy.isEmpty {
                    ContentUnavailableView("正在积累数据", systemImage: "bolt",
                        description: Text("已开始记录，至少需要两次采样才能计算用电量，请过几分钟再来查看。"))
                } else if isEnergy { energyChart } else {
                    summary(reading.control)
                    HistoryLineChart(points: points, control: reading.control, seconds: range.seconds).frame(minHeight: 260)
                    Text(isFromCloud ? "本机没有记录的时段使用米家云的每小时数据。" : "由这台 Mac 每 5 分钟记录，应用未运行的时段留空。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(20)
            .task(id: "\(reading.id)\(range.rawValue)\(store.historyRevision)/\(store.valuesUpdatedAt?.timeIntervalSince1970.rounded(.down) ?? 0)") { await load(reading) }
        } else {
            ContentUnavailableView("没有可记录的数据", systemImage: "chart.xyaxis.line")
        }
    }

    private var isFromCloud: Bool { reading.map { store.cloudHistory.contains($0.control.id) } ?? false }
    private var isEnergy: Bool {
        guard let key = reading?.control.key else { return false }
        return key.hasSuffix(".power-consumption") || (key.hasSuffix(".electric-power") && range != .day)
    }

    private func load(_ r: HomeStore.Reading) async {
        guard let history = store.history else { return }
        if !isEnergy { store.fetchCloudHistory(r.control.id) }
        let now = Date.now, from = now.addingTimeInterval(-range.seconds), id = r.control.id
        do {
            let p = try await history.series(id, from: from, to: now, bucket: range.bucket, interval: isFromCloud ? 3600 : 300)
            let e: [(day: Date, kWh: Double)] = if r.control.key.hasSuffix(".power-consumption") {
                try await history.dailyIncrease(total: id, from: from, to: now)
            } else if r.control.key.hasSuffix(".electric-power") {
                try await history.dailyEnergy(power: id, from: from, to: now)
            } else { [] }
            guard !Task.isCancelled else { return }
            points = p; energy = e; error = nil
        } catch { self.error = error.localizedDescription }
    }

    private func summary(_ c: DeviceControl) -> some View {
        HStack(spacing: 28) {
            stat("最低", points.map(\.minimum).min(), c)
            stat("平均", points.map(\.average).reduce(0, +) / Double(points.count), c)
            stat("最高", points.map(\.maximum).max(), c)
        }
    }
    private func stat(_ title: String, _ v: Double?, _ c: DeviceControl) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(c.text(for: v.map { .double($0) })).font(.title2.weight(.medium)).monospacedDigit()
        }
    }

    private var energyChart: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text("合计用电").font(.caption).foregroundStyle(.secondary)
                Text("\(energy.reduce(0) { $0 + $1.kWh }.formatted(.number.precision(.fractionLength(2)))) kWh")
                    .font(.title2.weight(.medium)).monospacedDigit()
            }
            Chart(energy, id: \.day) { e in
                BarMark(x: .value("日期", e.day, unit: .day), y: .value("用电", e.kWh))
            }
            .chartXScale(domain: Calendar.current.startOfDay(for: .now.addingTimeInterval(-range.seconds))...Date.now)
            .chartYAxisLabel("kWh").frame(minHeight: 260)
            Text("从本机开始记录后计算。应用没有运行的时段可能不完整。").font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// 读数随时间变化的折线，缺口处断开。
struct HistoryLineChart: View {
    let points: [HistoryPoint]
    let control: DeviceControl
    let seconds: TimeInterval

    var body: some View {
        let sizes = Dictionary(grouping: points, by: \.segment).mapValues(\.count)
        Chart(points) { p in
            LineMark(x: .value("时间", p.date), y: .value(control.title, p.average), series: .value("段", p.segment))
                .interpolationMethod(.monotone)
            // 单独的点没有线段可画，用圆点表示。
            if sizes[p.segment] == 1 {
                PointMark(x: .value("时间", p.date), y: .value(control.title, p.average))
            }
        }
        .chartXScale(domain: Date.now.addingTimeInterval(-seconds)...Date.now)
        .chartYScale(domain: .automatic(includesZero: false))
        .chartYAxisLabel(control.unit?.trimmingCharacters(in: .whitespaces) ?? "")
    }
}
