import AppKit
import Carbon.HIToolbox

/// 全局快捷键 ⌃⌥M，打开菜单栏面板。使用系统热键接口，不需要辅助功能权限。
@MainActor
enum HotKey {
    static var action: (() -> Void)?
    private static var reference: EventHotKeyRef?
    private static var handler: EventHandlerRef?

    @discardableResult
    static func setEnabled(_ enabled: Bool) -> Bool {
        if let r = reference { UnregisterEventHotKey(r); reference = nil }
        guard enabled else { return true }
        if handler == nil {
            var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
                MainActor.assumeIsolated { HotKey.action?() }
                return noErr
            }, 1, &type, nil, &handler)
        }
        let id = EventHotKeyID(signature: 0x4D_49_48_4D, id: 1)
        return RegisterEventHotKey(UInt32(kVK_ANSI_M), UInt32(controlKey | optionKey), id,
                                   GetApplicationEventTarget(), 0, &reference) == noErr
    }
}
