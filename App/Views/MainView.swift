import MiHomeKit
import SwiftUI

struct MainView: View {
    @Environment(HomeStore.self) private var store
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        Group {
            switch store.session {
            case .loading: ProgressView()
            case .signedOut(let expired): LoginView(expired: expired)
            case .signedIn: HomeView()
            }
        }
        .frame(minWidth: 720, minHeight: 460)
        .onAppear {
            store.isMainWindowVisible = true
            StatusItemController.openMain = { openWindow(id: "main") }
            StatusItemController.openSettings = { openSettings() }
        }
        .onDisappear { store.isMainWindowVisible = false }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification)) { note in
            guard let window = note.object as? NSWindow, window.identifier?.rawValue.hasPrefix("main") == true else { return }
            let visible = window.occlusionState.contains(.visible)
            if store.isMainWindowVisible != visible { store.isMainWindowVisible = visible }
        }
    }
}

private enum Destination: Hashable { case overview, favorites, all, scenes, history, alerts, room(String) }

private struct HomeView: View {
    @Environment(HomeStore.self) private var store
    @State private var destination: Destination? = .overview
    @State private var selected: String?
    @State private var search = ""

    var body: some View {
        @Bindable var store = store
        NavigationSplitView {
            List(selection: $destination) {
                Section {
                    Label("概览", systemImage: "house").tag(Destination.overview)
                    Label("收藏", systemImage: "star").tag(Destination.favorites)
                    Label("全部设备", systemImage: "square.grid.2x2").tag(Destination.all)
                    Label("场景", systemImage: "sparkles").tag(Destination.scenes)
                    Label("历史统计", systemImage: "chart.xyaxis.line").tag(Destination.history)
                    Label("通知规则", systemImage: "bell").tag(Destination.alerts)
                }
                Section("房间") {
                    ForEach(store.currentHome?.rooms ?? []) { Label($0.name, systemImage: "door.left.hand.closed").tag(Destination.room($0.id)) }
                }
            }
            .safeAreaInset(edge: .top) {
                Picker("家庭", selection: Binding { store.currentHome?.id } set: { store.homeId = $0; destination = .overview; selected = nil }) {
                    ForEach(store.snapshot.homes) { Text($0.isShared ? "\($0.name)（共享）" : $0.name).tag(String?.some($0.id)) }
                }
                .labelsHidden().padding(.horizontal, 12).padding(.vertical, 6)
            }
            .navigationSplitViewColumnWidth(min: 170, ideal: 200)
        } detail: {
            Group {
                switch destination {
                case .overview: OverviewView(selected: $selected)
                case .scenes: SceneList()
                case .history: HistoryView()
                case .alerts: AlertRulesView()
                default: grid
                }
            }
            .navigationTitle(title)
            .navigationSubtitle(subtitle)
            .searchable(text: $search, prompt: "搜索设备")
            .onChange(of: search) { if !search.isEmpty, !showsDevices { destination = .all } }
            .toolbar {
                Button("刷新", systemImage: "arrow.clockwise") { store.refreshNow() }.disabled(store.isSyncing)
            }
            .inspector(isPresented: Binding { selectedDevice != nil } set: { if !$0 { selected = nil } }) {
                if let d = selectedDevice { DeviceDetail(device: d) { selected = $0 }.id(d.id).inspectorColumnWidth(min: 280, ideal: 320, max: 420) }
            }
        }
    }

    private var showsDevices: Bool { ![.overview, .scenes, .history, .alerts].contains(destination) }
    private var selectedDevice: Device? {
        guard showsDevices || destination == .overview else { return nil }
        return store.snapshot.devices.first { $0.id == selected }
    }

    private var devices: [Device] {
        guard let home = store.currentHome else { return [] }
        if !search.isEmpty { return store.devices(in: home).filter { store.matches($0, search: search) } }
        switch destination {
        case .favorites: return store.favoriteDevices
        case .room(let id): return home.rooms.first { $0.id == id }.map(store.devices(in:)) ?? []
        default: return store.devices(in: home)
        }
    }

    private var title: String {
        if !search.isEmpty, showsDevices { return "搜索结果" }
        return switch destination {
        case .overview: "概览"
        case .favorites: "收藏"
        case .scenes: "场景"
        case .history: "历史统计"
        case .alerts: "通知规则"
        case .room(let id): store.currentHome?.rooms.first { $0.id == id }?.name ?? "房间"
        default: store.currentHome?.name ?? "全部设备"
        }
    }

    private var subtitle: String {
        if let e = store.syncError { return "未能更新：\(e)" }
        guard let t = store.valuesUpdatedAt else { return "正在读取设备…" }
        return "更新于 " + t.formatted(date: Calendar.current.isDateInToday(t) ? .omitted : .abbreviated, time: .standard)
    }

    @ViewBuilder private var grid: some View {
        if devices.isEmpty {
            if store.snapshot.devices.isEmpty && store.syncError == nil { ProgressView("正在读取设备…") }
            else if destination == .favorites && search.isEmpty {
                ContentUnavailableView("还没有收藏", systemImage: "star", description: Text("右键点按设备即可收藏，收藏的设备会显示在菜单栏面板中。"))
            } else { ContentUnavailableView("没有设备", systemImage: "magnifyingglass") }
        } else {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: 12)], spacing: 12) {
                    ForEach(devices) { d in
                        DeviceCard(device: d, isSelected: selected == d.id) { selected = selected == d.id ? nil : d.id }
                            .contextMenu {
                                Button(store.isFavorite(d) ? "取消收藏" : "收藏") { store.toggleFavorite(d) }
                                Button("显示详情") { selected = d.id }
                            }
                    }
                }
                .padding(16)
            }
        }
    }
}

private struct SceneList: View {
    @Environment(HomeStore.self) private var store

    var body: some View {
        let scenes = store.snapshot.scenes.filter { $0.homeId == store.currentHome?.id }
        List {
            Section("手动场景") {
                if scenes.isEmpty {
                    Text("当前家庭没有手动场景。这里只列出米家 App“智能”页中可点按执行的手动场景，不包括自动化，也不是 App 首页的“场景”看板。创建后点击刷新即可显示。")
                        .foregroundStyle(.secondary).padding(.vertical, 4)
                }
                ForEach(scenes) { s in
                    HStack {
                        Label(s.name, systemImage: "sparkles")
                        Spacer()
                        outcome(s.id, isRunning: store.runningScene == s.id, error: store.errors[s.id])
                        Button("执行") { store.run(s) }.disabled(store.runningScene != nil)
                    }
                    .padding(.vertical, 4)
                }
            }
            Section("设备预设") {
                if store.presets.isEmpty {
                    Text("在设备详情中点击“将当前状态存为预设…”，即可在这里一键恢复。")
                        .foregroundStyle(.secondary).padding(.vertical, 4)
                }
                ForEach(store.presets) { p in
                    HStack {
                        Label(p.name, systemImage: symbolName(category: p.category, isOn: p.steps.first?.value.boolValue != false))
                        Text(store.snapshot.devices.first { $0.id == p.deviceId }?.name ?? "设备已移除").foregroundStyle(.secondary)
                        Spacer()
                        outcome(p.id.uuidString, isRunning: store.runningPreset == p.id, error: store.errors[p.id.uuidString])
                        Button("应用") { store.run(p) }.disabled(store.runningPreset != nil)
                        Button("删除", systemImage: "trash", role: .destructive) { store.deletePreset(p) }
                            .labelStyle(.iconOnly).buttonStyle(.borderless)
                    }
                    .padding(.vertical, 4)
                }
            }
        }
    }

    @ViewBuilder private func outcome(_ id: String, isRunning: Bool, error: String?) -> some View {
        if isRunning { ProgressView().controlSize(.small) }
        else if let error { Text(error).font(.caption).foregroundStyle(.red) }
        else if store.lastCompleted == id { Label("已完成", systemImage: "checkmark").font(.caption).foregroundStyle(.secondary) }
    }
}
