import AppIntents
import MiHomeKit
import SwiftUI
import WidgetKit

/// 桌面小组件：显示收藏的设备，可直接开关。
struct FavoritesWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "com.imarkr.MiHome.favorites", provider: FavoritesProvider()) { entry in
            FavoritesView(entry: entry).containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("收藏设备")
        .description("查看和开关收藏的设备")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

struct FavoritesEntry: TimelineEntry {
    struct Item: Identifiable {
        let id: String, name: String, status: String, category: String
        let isOn: Bool?
        /// 可直接开关时才有值；高风险设备只显示状态。
        let device: SwitchableDevice?
    }
    let date: Date
    var items: [Item] = []
    var message: String?
}

struct FavoritesProvider: TimelineProvider {
    func placeholder(in context: Context) -> FavoritesEntry {
        FavoritesEntry(date: .now, items: [
            .init(id: "1", name: "客厅灯", status: "已打开", category: "light", isOn: true, device: nil),
            .init(id: "2", name: "卧室灯", status: "已关闭", category: "light", isOn: false, device: nil),
        ])
    }

    func getSnapshot(in context: Context, completion: @escaping @Sendable (FavoritesEntry) -> Void) {
        if context.isPreview && Shared.favorites.isEmpty { completion(placeholder(in: context)); return }
        Task { completion(await load()) }
    }

    func getTimeline(in context: Context, completion: @escaping @Sendable (Timeline<FavoritesEntry>) -> Void) {
        Task {
            let entry = await load()
            // 主应用运行时会在状态变化后主动刷新；这里只是兜底。
            completion(Timeline(entries: [entry], policy: .after(.now.addingTimeInterval(entry.message == nil ? 900 : 300))))
        }
    }

    private func load() async -> FavoritesEntry {
        StaleProcess.exitIfReplaced()
        let snapshot = Shared.snapshot()
        let devices = Shared.favorites.prefix(8).compactMap { id in snapshot.devices.first { $0.id == id } }
        guard !devices.isEmpty else { return FavoritesEntry(date: .now, message: "在米家中收藏设备后会显示在这里") }
        func shown(_ p: DeviceProfile) -> [DeviceControl] {
            p.power == nil ? Array(p.readings.prefix(2)) : []
        }
        let profiles = (devices + devices.flatMap { snapshot.keys(of: $0.id) }).compactMap { snapshot.profiles[$0.id] }
        let ids = Array(Set(profiles.compactMap(\.power) + profiles.flatMap { (shown($0) + $0.switchModes).map(\.id) }))
        var values: [PropertyID: JSONValue] = [:]
        do {
            for r in try await Shared.client.read(ids) where r.code == 0 { values[r.id] = r.value }
        } catch MiHomeError.notLoggedIn, MiHomeError.sessionExpired {
            return FavoritesEntry(date: .now, message: "请打开米家重新登录")
        } catch {
            return FavoritesEntry(date: .now, message: "暂时无法连接")
        }
        let items = devices.map { d -> FavoritesEntry.Item in
            let p = snapshot.profiles[d.id]
            let isWireless = p?.isWireless(values) == true
            let on = isWireless ? nil : p?.power.flatMap { values[$0]?.boolValue }
            let status = if isWireless { "已转无线" } else if let summary = snapshot.keySummary(of: d.id, values: values) { summary }
                else if let on { on ? "已打开" : "已关闭" } else if p?.power != nil { "不可用" } else {
                p.map { shown($0).compactMap { c in values[c.id].map { c.text(for: $0) } }.joined(separator: " · ") } ?? ""
            }
            let place = snapshot.roomName(of: d.id) ?? ""
            let device = on != nil && p?.isHighRisk == false
                ? SwitchableDevice(id: d.id, name: d.name, place: place, category: p!.category, power: p!.power!, profile: p) : nil
            return .init(id: d.id, name: d.name, status: status.isEmpty ? place : status, category: p?.category ?? "",
                         isOn: on, device: device)
        }
        return FavoritesEntry(date: .now, items: items)
    }
}

private struct FavoritesView: View {
    @Environment(\.widgetFamily) private var family
    let entry: FavoritesEntry

    var body: some View {
        if let message = entry.message {
            VStack(spacing: 8) {
                Image(systemName: "house").font(.title2)
                Text(message).font(.caption).multilineTextAlignment(.center)
            }
            .foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            let columns = family == .systemSmall ? 1 : 2
            let limit = switch family { case .systemSmall: 2; case .systemMedium: 4; default: 8 }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: columns), spacing: 8) {
                ForEach(entry.items.prefix(limit)) { tile($0) }
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
    }

    @ViewBuilder private func tile(_ item: FavoritesEntry.Item) -> some View {
        if let device = item.device {
            if item.isOn == true {
                Button(intent: TurnOffDeviceIntent(device: device)) { label(item) }.buttonStyle(.plain)
            } else {
                Button(intent: TurnOnDeviceIntent(device: device)) { label(item) }.buttonStyle(.plain)
            }
        } else { label(item) }
    }

    private func label(_ item: FavoritesEntry.Item) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbolName(category: item.category, isOn: item.isOn == true))
                .frame(width: 20).foregroundStyle(item.isOn == true ? Color.accentColor : .secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.name).font(.caption.weight(.medium)).lineLimit(1)
                Text(item.status).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10).frame(height: 56)
        .background(.quaternary, in: .rect(cornerRadius: 10))
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityHint(item.device == nil ? "" : item.isOn == true ? "关闭" : "打开")
    }
}
