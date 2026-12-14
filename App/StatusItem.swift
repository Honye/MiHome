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
        let host = NSHostingView(rootView: MenuPanel(
            close: { [weak self] in self?.popover.performClose(nil) },
            onSizeChange: { [weak self] in self?.resize(to: $0) }
        ).environment(store))
        // 高度由 resize 逐帧设置；交给系统推算会先跳到最终高度，再重新过渡。
        host.sizingOptions = []
        host.autoresizingMask = [.width, .height]
        // 外面包一层普通视图，避免弹出层按内容的最小高度自行收缩。
        let controller = NSViewController()
        controller.view = NSView(frame: NSRect(x: 0, y: 0, width: MenuPanel.width, height: 200))
        host.frame = controller.view.bounds
        controller.view.addSubview(host)
        popover.contentViewController = controller
        popover.contentSize = controller.view.frame.size
        updateTitle()
    }

    @objc func toggle() {
        guard let button = item.button else { return }
        if popover.isShown { popover.performClose(nil); return }
        // 先弹出再激活：当前空间（包括全屏应用的空间）已有本应用的窗口，激活时就不会切换桌面。
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        configurePanelWindow()
        NSApp.activate()
        popover.contentViewController?.view.window?.makeKey()
    }

    /// 让面板能出现在任意空间，并显示在全屏应用的窗口之上。
    private func configurePanelWindow() {
        guard let window = popover.contentViewController?.view.window else { return }
        window.collectionBehavior.formUnion([.canJoinAllSpaces, .fullScreenAuxiliary])
        if window.level < .popUpMenu { window.level = .popUpMenu }
    }

    private func resize(to required: CGSize) {
        let size = NSSize(width: required.width.rounded(.up), height: required.height.rounded(.up))
        guard popover.contentSize != size else { return }
        // 展开动画由内容驱动，弹出层自带的尺寸动画会与它错位。
        let animates = popover.animates
        popover.animates = false
        popover.contentSize = size
        popover.animates = animates
    }

    func popoverWillShow(_ notification: Notification) {
        store.isPanelVisible = true
        configurePanelWindow()
    }
    func popoverDidClose(_ notification: Notification) { store.isPanelVisible = false }

    private func updateTitle() {
        withObservationTracking {
            item.button?.title = store.menuBarText.map { " \($0)" } ?? ""
        } onChange: { [weak self] in
            Task { @MainActor in self?.updateTitle() }
        }
    }
}
