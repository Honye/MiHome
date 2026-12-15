import AppKit
import Observation
import Sparkle

/// 通过 Sparkle 检查并安装新版本。更新源是 GitHub 最新 Release 中的 appcast.xml，见 scripts/package.sh。
@MainActor @Observable final class Updater: NSObject, SPUStandardUserDriverDelegate {
    private(set) var canCheckForUpdates = false
    @ObservationIgnored private var controller: SPUStandardUpdaterController!
    @ObservationIgnored private var observation: NSKeyValueObservation?

    override init() {
        super.init()
        controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: self)
        observation = controller.updater.observe(\.canCheckForUpdates, options: [.initial, .new]) { [weak self] updater, _ in
            let can = updater.canCheckForUpdates
            MainActor.assumeIsolated { self?.canCheckForUpdates = can }
        }
    }

    var automaticallyChecksForUpdates: Bool {
        get { access(keyPath: \.automaticallyChecksForUpdates); return controller.updater.automaticallyChecksForUpdates }
        set { withMutation(keyPath: \.automaticallyChecksForUpdates) { controller.updater.automaticallyChecksForUpdates = newValue } }
    }

    func checkForUpdates() {
        // 隐藏 Dock 图标时应用处于后台，先激活，更新窗口才会出现在最前。
        NSApp.activate()
        controller.checkForUpdates(nil)
    }

    static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
    }

    // 应用常驻菜单栏，后台检查到更新时不抢占焦点，由 Sparkle 以不打扰的方式提示。
    nonisolated var supportsGentleScheduledUpdateReminders: Bool { true }
}
