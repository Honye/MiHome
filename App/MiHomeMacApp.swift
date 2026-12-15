import SwiftUI

@main
struct MiHomeMacApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        Window("米家", id: "main") {
            MainView().environment(delegate.store)
        }
        .defaultSize(width: 980, height: 660)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("检查更新…") { delegate.updater.checkForUpdates() }.disabled(!delegate.updater.canCheckForUpdates)
            }
            CommandGroup(after: .toolbar) {
                Button("刷新") { delegate.store.refreshNow() }.keyboardShortcut("r")
            }
        }

        Settings { SettingsView().environment(delegate.store).environment(delegate.updater) }
    }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    let store = HomeStore()
    let updater = Updater()
    private var statusItem: StatusItemController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        Self.applyDockPreference()
        // 窗口打开、关闭、最小化时重新决定是否显示 Dock 图标。
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.willCloseNotification,
                     NSWindow.didMiniaturizeNotification, NSWindow.didChangeOcclusionStateNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                // 关闭通知发出时窗口仍可见，等它真正关闭后再判断。
                DispatchQueue.main.async { Self.applyDockPreference() }
            }
        }
        // 随系统登录启动时只留在菜单栏；未登录则仍显示窗口以便扫码。
        let event = NSAppleEventManager.shared().currentAppleEvent
        if event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem,
           store.session == .signedIn {
            DispatchQueue.main.async { NSApp.windows.first { $0.identifier?.rawValue.hasPrefix("main") == true }?.close() }
        }
        let statusItem = StatusItemController(store: store)
        self.statusItem = statusItem
        HotKey.action = { statusItem.toggle() }
        if UserDefaults.standard.bool(forKey: "hotKey") { HotKey.setEnabled(true) }
    }
    func applicationWillTerminate(_ notification: Notification) { store.saveValues() }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// 选择隐藏 Dock 图标时，仅在没有打开主窗口和设置窗口时隐藏；菜单栏面板不算窗口。
    @MainActor static func applyDockPreference() {
        // 用 ⌘H 隐藏应用时窗口仍算打开，否则无法从 Dock 恢复。
        guard !NSApp.isHidden else { return }
        // 最小化的窗口 canBecomeMain 为 false，因此按窗口类型判断。
        let hasWindow = NSApp.windows.contains { ($0.isVisible || $0.isMiniaturized) && $0.styleMask.contains(.titled) && !($0 is NSPanel) }
        let policy: NSApplication.ActivationPolicy = UserDefaults.standard.bool(forKey: "hideDock") && !hasWindow ? .accessory : .regular
        guard NSApp.activationPolicy() != policy else { return }
        NSApp.setActivationPolicy(policy)
        // 只会因用户打开窗口而恢复图标；重新激活后窗口才会到最前并显示顶部菜单。
        if policy == .regular { NSApp.activate() }
    }
}
