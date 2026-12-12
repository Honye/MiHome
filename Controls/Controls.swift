import AppIntents
import MiHomeKit
import SwiftUI
import WidgetKit

@main
struct MiHomeControls: WidgetBundle {
    init() { StaleProcess.recordLaunch() }

    var body: some Widget {
        DevicePowerControl()
        SceneControl()
        PresetControl()
        FavoritesWidget()
    }
}

struct DevicePowerConfiguration: ControlConfigurationIntent {
    static let title: LocalizedStringResource = "选择设备"
    @Parameter(title: "设备") var device: SwitchableDevice?
}

struct DevicePowerControl: ControlWidget {
    struct State { let device: SwitchableDevice?; let isOn: Bool; let problem: String? }

    struct Provider: AppIntentControlValueProvider {
        func previewValue(configuration: DevicePowerConfiguration) -> State {
            State(device: configuration.device, isOn: false, problem: nil)
        }
        func currentValue(configuration: DevicePowerConfiguration) async throws -> State {
            StaleProcess.exitIfReplaced()
            guard let device = configuration.device else { return State(device: nil, isOn: false, problem: nil) }
            do {
                let modes = device.profile?.switchModes.map(\.id) ?? []
                let results = try await Shared.client.read([device.power] + modes)
                let values = Dictionary(results.compactMap { r in r.code == 0 ? r.value.map { (r.id, $0) } : nil }) { a, _ in a }
                if device.profile?.isWireless(values) == true {
                    return State(device: device, isOn: false, problem: "已转无线")
                }
                guard let on = values[device.power]?.boolValue else {
                    return State(device: device, isOn: false, problem: "设备不可用")
                }
                return State(device: device, isOn: on, problem: nil)
            } catch MiHomeError.notLoggedIn, MiHomeError.sessionExpired {
                return State(device: device, isOn: false, problem: "请重新登录")
            }
        }
    }

    var body: some ControlWidgetConfiguration {
        AppIntentControlConfiguration(kind: "com.imarkr.MiHome.power", provider: Provider()) { state in
            // 未选设备时用占位实体；添加控件时系统会先要求选择设备。
            let device = state.device ?? SwitchableDevice(
                id: "", name: "选择设备", place: "", category: "", power: PropertyID(did: "", siid: 0, piid: 0))
            ControlWidgetToggle(device.name, isOn: state.isOn, action: SetDevicePowerIntent(device: device)) { isOn in
                Label(state.problem ?? (isOn ? "已打开" : "已关闭"),
                      systemImage: symbolName(category: device.category, isOn: isOn))
            }
            .disabled(state.device == nil)
        }
        .displayName("设备开关")
        .description("打开或关闭一台米家设备")
        .promptsForUserConfiguration()
    }
}

struct SceneConfiguration: ControlConfigurationIntent {
    static let title: LocalizedStringResource = "选择场景"
    @Parameter(title: "场景") var scene: SceneEntity?
}

struct SceneControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        AppIntentControlConfiguration(kind: "com.imarkr.MiHome.scene", intent: SceneConfiguration.self) { config in
            let scene = config.scene ?? SceneEntity(
                scene: HomeScene(id: "", name: "选择场景", homeId: "", ownerId: ""), homeName: "")
            ControlWidgetButton(action: RunSceneIntent(scene: scene)) {
                Label(scene.scene.name, systemImage: "sparkles")
            }
            .disabled(config.scene == nil)
        }
        .displayName("执行场景")
        .description("执行一个米家手动场景")
        .promptsForUserConfiguration()
    }
}

struct PresetConfiguration: ControlConfigurationIntent {
    static let title: LocalizedStringResource = "选择预设"
    @Parameter(title: "预设") var preset: PresetEntity?
}

struct PresetControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        AppIntentControlConfiguration(kind: "com.imarkr.MiHome.preset", intent: PresetConfiguration.self) { config in
            let preset = config.preset ?? PresetEntity(id: "", name: "选择预设", deviceName: "", category: "")
            ControlWidgetButton(action: RunPresetIntent(preset: preset)) {
                Label(preset.name, systemImage: preset.category.isEmpty ? "slider.horizontal.3" : symbolName(category: preset.category, isOn: true))
            }
            .disabled(config.preset == nil)
        }
        .displayName("设备预设")
        .description("把设备一次设为保存好的状态")
        .promptsForUserConfiguration()
    }
}
