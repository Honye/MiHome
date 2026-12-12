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
            CommandGroup(after: .toolbar) {
                Button("刷新") { delegate.store.refreshNow() }.keyboardShortcut("r")
            }
        }

        Settings { SettingsView().environment(delegate.store) }
    }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    let store = HomeStore()
    private var statusItem: StatusItemController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        Self.applyDockPreference()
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

    @MainActor static func applyDockPreference() {
        NSApp.setActivationPolicy(UserDefaults.standard.bool(forKey: "hideDock") ? .accessory : .regular)
    }
}
