import AppKit
import SwiftUI

/// 菜单栏图标与弹出面板。自行管理 NSStatusItem，以便快捷键能直接打开面板。
@MainActor
final class StatusItemController: NSObject, NSPopoverDelegate {
    private let store: HomeStore
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let popover = NSPopover()
    /// 由 SwiftUI 场景提供，主窗口首次出现时设置。
    static var openMain: (() -> Void)?
    static var openSettings: (() -> Void)?

    init(store: HomeStore) {
        self.store = store
        super.init()
        item.button?.image = NSImage(systemSymbolName: "house", accessibilityDescription: "米家")
        item.button?.imagePosition = .imageLeading
        item.button?.target = self
        item.button?.action = #selector(toggle)
        popover.behavior = .transient
        popover.hasFullSizeContent = true // 面板底色延伸到箭头
        popover.delegate = self
        let host = NSHostingController(rootView: MenuPanel { [weak self] in self?.popover.performClose(nil) }.environment(store))
        host.sizingOptions = .preferredContentSize
        popover.contentViewController = host
        updateTitle()
    }

    @objc func toggle() {
        guard let button = item.button else { return }
        if popover.isShown { popover.performClose(nil); return }
        NSApp.activate()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }

    func popoverWillShow(_ notification: Notification) { store.isPanelVisible = true }
    func popoverDidClose(_ notification: Notification) { store.isPanelVisible = false }

    private func updateTitle() {
        withObservationTracking {
            item.button?.title = store.menuBarText.map { " \($0)" } ?? ""
        } onChange: { [weak self] in
            Task { @MainActor in self?.updateTitle() }
        }
    }
}
