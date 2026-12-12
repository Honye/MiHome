import MiHomeKit
import SwiftUI

/// 当前家庭的概览：3D 户型、环境读数与曲线、亮着的灯、运行中的电器。
struct OverviewView: View {
    @Environment(HomeStore.self) private var store
    @Binding var selected: String?
    @State private var confirmingLightsOff = false

    var body: some View {
        let devices = store.currentHome.map(store.devices(in:)) ?? []
        let ids = Set(devices.map(\.id))
        let readings = store.environmentReadings.filter { ids.contains($0.device.id) }
        let lights = store.lights(in: devices)
        let running = devices.filter {
            $0.isOnline && store.isOn($0) == true && !["light", "switch", "outlet"].contains(store.profile($0)?.category)
        }
        let home = store.currentHome
        let plan = home.flatMap { store.floorPlans[$0.id] }
        Group {
            if devices.isEmpty && store.syncError == nil && store.snapshot.devices.isEmpty {
                ProgressView("正在读取设备…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if plan == nil && readings.isEmpty && lights.isEmpty && running.isEmpty {
                ContentUnavailableView("没有可汇总的设备", systemImage: "house",
                                       description: Text("当前家庭没有在线的灯具、环境读数或运行中的电器。"))
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 28) {
                        if let home, let plan { FloorPlanSection(home: home, plan: plan, selected: $selected).id(home.id) }
                        if !readings.isEmpty { EnvironmentSection(readings: readings) }
                        if !lights.isEmpty { lighting(lights) }
                        if !running.isEmpty { section("运行中的电器", "\(running.count) 台") { cards(running) } }
                    }
                    .padding(20)
                }
            }
        }
        .task(id: home?.id) { if let home { await store.loadFloorPlan(of: home) } }
    }

    private func lighting(_ lights: [Device]) -> some View {
        let lit = lights.filter { store.isOn($0) == true }
        return section("照明", litSummary(lit)) { cards(lit) } accessory: {
            if !lit.isEmpty {
                Button("全部关闭…", systemImage: "lightbulb.slash") { confirmingLightsOff = true }
                    .confirmationDialog("关闭 \(lit.count) 盏灯？", isPresented: $confirmingLightsOff) {
                        Button("全部关闭") { store.turnOff(lit) }
                    } message: { Text(lit.map(place).joined(separator: "、")) }
            }
        }
    }

    private func place(_ d: Device) -> String {
        guard let room = store.snapshot.roomName(of: d.id), !d.name.hasPrefix(room) else { return d.name }
        return room + d.name
    }

    /// 例如"2 盏亮着：主卧 1、客厅 1"。
    private func litSummary(_ lit: [Device]) -> String {
        guard !lit.isEmpty else { return "灯都关着" }
        var rooms: [(name: String, count: Int)] = []
        for d in lit {
            let name = store.snapshot.roomName(of: d.id) ?? "未分配房间"
            if let i = rooms.firstIndex(where: { $0.name == name }) { rooms[i].count += 1 } else { rooms.append((name, 1)) }
        }
        return "\(lit.count) 盏亮着：" + rooms.map { "\($0.name) \($0.count)" }.joined(separator: "、")
    }

    @ViewBuilder private func cards(_ devices: [Device]) -> some View {
        if !devices.isEmpty {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: 12)], spacing: 12) {
                ForEach(devices) { d in
                    DeviceCard(device: d, isSelected: selected == d.id) { selected = selected == d.id ? nil : d.id }
                        .help(place(d))
                }
            }
        }
    }

    private func section(_ title: String, _ detail: String, @ViewBuilder content: () -> some View,
                         @ViewBuilder accessory: () -> some View = { EmptyView() }) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
                Text(detail).foregroundStyle(.secondary)
                Spacer()
                accessory()
            }
            content()
        }
    }
}

/// 环境读数；点选其中一项，下方显示它最近 24 小时的曲线。
private struct EnvironmentSection: View {
    @Environment(HomeStore.self) private var store
    let readings: [HomeStore.Reading]
    @AppStorage("overviewReading") private var selectedId = ""
    @State private var points: [HistoryPoint] = []

    private var current: HomeStore.Reading { readings.first { $0.id == selectedId } ?? readings[0] }

    var body: some View {
        let current = current
        VStack(alignment: .leading, spacing: 12) {
            Text("环境").font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: 12)], spacing: 12) {
                ForEach(readings) { r in
                    Button { selectedId = r.id } label: { tile(r, isSelected: r.id == current.id) }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(r.id == current.id ? .isSelected : [])
                        .help(r.device.name)
                }
            }
            if points.count > 1 {
                HistoryLineChart(points: points, control: current.control, seconds: 86400).frame(height: 180)
                    .accessibilityLabel("\(current.control.title)最近 24 小时")
            } else {
                Text("还没有\(current.control.title)的历史记录").font(.callout).foregroundStyle(.secondary)
            }
        }
        .task(id: "\(current.id)/\(store.historyRevision)/\(store.valuesUpdatedAt?.timeIntervalSince1970.rounded(.down) ?? 0)") { await load(current) }
        .onChange(of: current.id) { points = [] }
    }

    private func tile(_ r: HomeStore.Reading, isSelected: Bool) -> some View {
        let isAvailable = r.device.isOnline && !store.unreadable.contains(r.control.id)
        return VStack(alignment: .leading, spacing: 6) {
            Label(r.control.title, systemImage: readingSymbol(r.control.key)).font(.callout).foregroundStyle(.secondary)
            Text(isAvailable ? r.control.text(for: store.values[r.control.id]) : "不可用")
                .font(.title2.weight(.medium)).monospacedDigit()
            Text(store.snapshot.roomName(of: r.device.id) ?? r.device.name).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quinary, in: .rect(cornerRadius: 12))
        .overlay { if isSelected, readings.count > 1 { RoundedRectangle(cornerRadius: 12).strokeBorder(Color.accentColor, lineWidth: 2) } }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }

    private func load(_ r: HomeStore.Reading) async {
        store.fetchCloudHistory(r.control.id)
        let interval = store.cloudHistory.contains(r.control.id) ? 3600 : 300
        let p = try? await store.history?.series(r.control.id, from: .now.addingTimeInterval(-86400), to: .now, bucket: 300, interval: interval)
        if !Task.isCancelled { points = p ?? [] }
    }
}
