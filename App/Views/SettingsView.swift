import ServiceManagement
import SwiftUI

struct SettingsView: View {
    @Environment(HomeStore.self) private var store
    @Environment(Updater.self) private var updater
    @AppStorage("hideDock") private var hideDock = false
    @AppStorage("hotKey") private var hotKey = false
    @State private var hotKeyFailed = false
    @State private var confirmingClear = false
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var launchError: String?
    @State private var confirmingSignOut = false

    var body: some View {
        Form {
            Section("通用") {
                Toggle("登录时启动", isOn: Binding { launchAtLogin } set: { on in
                    do {
                        if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                        launchError = nil
                    } catch { launchError = error.localizedDescription }
                    launchAtLogin = SMAppService.mainApp.status == .enabled
                })
                if let launchError { Text(launchError).font(.caption).foregroundStyle(.red) }
                Toggle("隐藏 Dock 图标", isOn: $hideDock).onChange(of: hideDock) { AppDelegate.applyDockPreference() }
                Toggle("用 ⌃⌥M 打开菜单栏面板", isOn: $hotKey).onChange(of: hotKey) { hotKeyFailed = !HotKey.setEnabled(hotKey) }
                if hotKeyFailed { Text("快捷键已被其他应用占用").font(.caption).foregroundStyle(.red) }
                Picker("菜单栏图标旁显示", selection: Binding { store.menuBarKey } set: { store.menuBarKey = $0 }) {
                    Text("不显示").tag(String?.none)
                    ForEach(store.environmentReadings) { Text("\($0.device.name) · \($0.control.title)").tag(String?.some($0.id)) }
                }
            }
            Section("更新") {
                LabeledContent("当前版本", value: Updater.currentVersion)
                Toggle("自动检查更新", isOn: Binding { updater.automaticallyChecksForUpdates } set: { updater.automaticallyChecksForUpdates = $0 })
                Button("检查更新…") { updater.checkForUpdates() }.disabled(!updater.canCheckForUpdates)
            }
            Section("菜单栏面板顶部显示") {
                if store.environmentReadings.isEmpty { Text("没有可用的环境读数").foregroundStyle(.secondary) }
                ForEach(store.environmentReadings) { r in
                    Toggle(isOn: Binding { store.summaryKeys.contains(r.id) } set: { on in
                        if on { store.summaryKeys.append(r.id) } else { store.summaryKeys.removeAll { $0 == r.id } }
                    }) {
                        Text("\(r.device.name) · \(r.control.title)")
                        Text(r.control.text(for: store.values[r.control.id]))
                    }
                }
            }
            Section("控制中心与快捷指令") {
                Picker("可选择的设备", selection: Binding { store.offersFavoritesOnly } set: { store.offersFavoritesOnly = $0 }) {
                    Text("全部").tag(false)
                    Text("仅收藏").tag(true)
                }
                Text("在控制中心点按“编辑控制”，搜索“米家”即可添加设备开关或场景。取暖、烹饪类设备不提供控制中心开关。")
                    .foregroundStyle(.secondary)
            }
            Section("历史记录") {
                if let e = store.historyError { Text(e).foregroundStyle(.red) }
                LabeledContent("保存在这台 Mac 上，保留一年") {
                    Button("清除…", role: .destructive) { confirmingClear = true }
                        .confirmationDialog("清除全部历史记录？", isPresented: $confirmingClear) {
                            Button("清除", role: .destructive) { Task { try? await store.history?.clear() } }
                        } message: { Text("此操作无法撤销。米家云中保存的温湿度等数据，会在下次查看时重新取回。") }
                }
            }
            if store.session == .signedIn {
                Section("账号") {
                    Button("退出登录…", role: .destructive) { confirmingSignOut = true }
                        .confirmationDialog("退出登录？", isPresented: $confirmingSignOut) {
                            Button("退出登录", role: .destructive) { store.signOut() }
                        } message: { Text("将清除这台 Mac 上的登录凭据、设备缓存和预设，收藏与历史记录会保留。") }
                }
            }
        }
        .formStyle(.grouped).frame(width: 460, height: 560)
    }
}
