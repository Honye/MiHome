import AppIntents

struct MiHomeShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: TurnOnDeviceIntent(), phrases: ["用\(.applicationName)打开\(\.$device)", "在\(.applicationName)中打开设备"],
                    shortTitle: "打开设备", systemImageName: "lightbulb.fill")
        AppShortcut(intent: TurnOffDeviceIntent(), phrases: ["用\(.applicationName)关闭\(\.$device)", "在\(.applicationName)中关闭设备"],
                    shortTitle: "关闭设备", systemImageName: "lightbulb.slash")
        AppShortcut(intent: RunSceneIntent(), phrases: ["用\(.applicationName)执行\(\.$scene)", "在\(.applicationName)中执行场景"],
                    shortTitle: "执行场景", systemImageName: "sparkles")
        AppShortcut(intent: RunPresetIntent(), phrases: ["用\(.applicationName)应用\(\.$preset)", "在\(.applicationName)中应用预设"],
                    shortTitle: "应用预设", systemImageName: "slider.horizontal.3")
    }
}
