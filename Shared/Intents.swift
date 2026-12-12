import AppIntents
import MiHomeKit

// MARK: 可选对象

struct SwitchableDevice: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "设备"
    static let defaultQuery = SwitchableDeviceQuery()

    let id: String
    let name: String
    let place: String
    let category: String
    let power: PropertyID

    var displayRepresentation: DisplayRepresentation { .init(title: "\(name)", subtitle: "\([place, categoryName(category)].compactMap(\.self).joined(separator: " · "))") }
}

struct SwitchableDeviceQuery: EntityStringQuery {
    /// 高风险设备和没有真实开关状态的设备不提供。
    private func all() -> [SwitchableDevice] {
        let s = Shared.snapshot()
        return s.devices.compactMap { d in
            guard let p = s.profiles[d.id], let power = p.power, !p.isHighRisk else { return nil }
            return SwitchableDevice(id: d.id, name: d.name, place: s.roomName(of: d.id) ?? "未分配房间",
                                    category: p.category, power: power)
        }
    }
    func entities(for identifiers: [String]) async throws -> [SwitchableDevice] {
        all().filter { identifiers.contains($0.id) }
    }
    func entities(matching string: String) async throws -> [SwitchableDevice] {
        all().filter { $0.name.localizedStandardContains(string) || $0.place.localizedStandardContains(string) }
    }
    func suggestedEntities() async throws -> [SwitchableDevice] {
        guard Shared.offersFavoritesOnly else { return all() }
        let favorites = Set(Shared.favorites)
        return all().filter { favorites.contains($0.id) }
    }
}

struct SceneEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "场景"
    static let defaultQuery = SceneEntityQuery()
    let scene: HomeScene
    let homeName: String
    var id: String { scene.id }
    var displayRepresentation: DisplayRepresentation { .init(title: "\(scene.name)", subtitle: "\(homeName)") }
}

struct SceneEntityQuery: EntityStringQuery {
    private func all() -> [SceneEntity] {
        let s = Shared.snapshot()
        return s.scenes.map { x in SceneEntity(scene: x, homeName: s.homes.first { $0.id == x.homeId }?.name ?? "") }
    }
    func entities(for identifiers: [String]) async throws -> [SceneEntity] {
        all().filter { identifiers.contains($0.id) }
    }
    func entities(matching string: String) async throws -> [SceneEntity] {
        all().filter { $0.scene.name.localizedStandardContains(string) }
    }
    func suggestedEntities() async throws -> [SceneEntity] { all() }
}

struct IntentFailure: Error, CustomLocalizedStringResourceConvertible {
    let message: String
    init(_ message: String) { self.message = message }
    init(_ error: Error) { message = error.localizedDescription }
    var localizedStringResource: LocalizedStringResource { "\(message)" }
}

// MARK: 动作

/// 控件开关。失败时抛错，系统会把开关恢复原状，不会误显示为成功。
struct SetDevicePowerIntent: SetValueIntent {
    static let title: LocalizedStringResource = "开关设备"
    @Parameter(title: "设备") var device: SwitchableDevice
    @Parameter(title: "打开") var value: Bool

    init() {}
    init(device: SwitchableDevice) { self.device = device }

    static var parameterSummary: some ParameterSummary { Summary("将 \(\.$device) 设为 \(\.$value)") }

    func perform() async throws -> some IntentResult {
        do { try await Shared.client.writeConfirmed(device.power, value: .bool(value)) }
        catch { throw IntentFailure(error) }
        return .result()
    }
}

struct RunSceneIntent: AppIntent {
    static let title: LocalizedStringResource = "执行场景"
    @Parameter(title: "场景") var scene: SceneEntity

    init() {}
    init(scene: SceneEntity) { self.scene = scene }

    static var parameterSummary: some ParameterSummary { Summary("执行 \(\.$scene)") }

    func perform() async throws -> some IntentResult {
        do { try await Shared.client.run(scene.scene) } catch { throw IntentFailure(error) }
        return .result()
    }
}

// MARK: 快捷指令

struct TurnOnDeviceIntent: AppIntent {
    static let title: LocalizedStringResource = "打开设备"
    @Parameter(title: "设备") var device: SwitchableDevice
    init() {}
    init(device: SwitchableDevice) { self.device = device }
    static var parameterSummary: some ParameterSummary { Summary("打开 \(\.$device)") }
    func perform() async throws -> some IntentResult & ProvidesDialog {
        do { try await Shared.client.writeConfirmed(device.power, value: true) } catch { throw IntentFailure(error) }
        return .result(dialog: "已打开\(device.name)")
    }
}

struct TurnOffDeviceIntent: AppIntent {
    static let title: LocalizedStringResource = "关闭设备"
    @Parameter(title: "设备") var device: SwitchableDevice
    init() {}
    init(device: SwitchableDevice) { self.device = device }
    static var parameterSummary: some ParameterSummary { Summary("关闭 \(\.$device)") }
    func perform() async throws -> some IntentResult & ProvidesDialog {
        do { try await Shared.client.writeConfirmed(device.power, value: false) } catch { throw IntentFailure(error) }
        return .result(dialog: "已关闭\(device.name)")
    }
}

/// 设备的一个数值或状态，例如"空调 · 设定温度"。
struct DeviceValue: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "设备数值"
    static let defaultQuery = DeviceValueQuery()
    let id: String
    let deviceName: String
    let place: String
    let control: DeviceControl
    var displayRepresentation: DisplayRepresentation { .init(title: "\(deviceName) · \(control.title)", subtitle: "\(place)") }
}

struct DeviceValueQuery: EntityStringQuery {
    static func all(adjustableOnly: Bool = false) -> [DeviceValue] {
        let s = Shared.snapshot()
        return s.devices.flatMap { d -> [DeviceValue] in
            guard let p = s.profiles[d.id], !(adjustableOnly && p.isHighRisk) else { return [] }
            return p.controls.filter { c in
                guard c.isReadable, !c.isAdvanced else { return false }
                if case .slider = c.kind { return true }
                return !adjustableOnly
            }.map { c in
                DeviceValue(id: "\(d.id)/\(c.id.siid)/\(c.id.piid)", deviceName: d.name,
                            place: s.roomName(of: d.id) ?? "未分配房间", control: c)
            }
        }
    }
    func entities(for identifiers: [String]) async throws -> [DeviceValue] { Self.all().filter { identifiers.contains($0.id) } }
    func entities(matching string: String) async throws -> [DeviceValue] {
        Self.all().filter { "\($0.place)\($0.deviceName)\($0.control.title)".localizedStandardContains(string) }
    }
    func suggestedEntities() async throws -> [DeviceValue] { Self.all() }
}

struct AdjustableValueOptions: DynamicOptionsProvider {
    func results() async throws -> [DeviceValue] { DeviceValueQuery.all(adjustableOnly: true) }
}

struct SetDeviceValueIntent: AppIntent {
    static let title: LocalizedStringResource = "设置设备数值"
    static let description = IntentDescription("设置亮度、色温、温度、窗帘位置等数值。")
    @Parameter(title: "项目", optionsProvider: AdjustableValueOptions()) var target: DeviceValue
    @Parameter(title: "数值") var number: Double
    static var parameterSummary: some ParameterSummary { Summary("将 \(\.$target) 设为 \(\.$number)") }
    func perform() async throws -> some IntentResult {
        guard case .slider(let lo, let hi, let step) = target.control.kind,
              DeviceValueQuery.all(adjustableOnly: true).contains(where: { $0.id == target.id }) else {
            throw IntentFailure("\(target.control.title)不能通过快捷指令设置")
        }
        guard (lo...hi).contains(number) else {
            throw IntentFailure("\(target.control.title)的范围是 \(lo.formatted()) 到 \(hi.formatted())")
        }
        let value = ((number - lo) / step).rounded() * step + lo
        do { try await Shared.client.writeConfirmed(target.control.id, value: target.control.json(value)) }
        catch { throw IntentFailure(error) }
        return .result()
    }
}

struct ReadDeviceValueIntent: AppIntent {
    static let title: LocalizedStringResource = "读取设备状态"
    @Parameter(title: "项目") var target: DeviceValue
    static var parameterSummary: some ParameterSummary { Summary("读取 \(\.$target)") }
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let result: PropertyResult?
        do { result = try await Shared.client.read([target.control.id]).first } catch { throw IntentFailure(error) }
        guard let result, result.code == 0, let value = result.value else { throw IntentFailure("无法读取\(target.deviceName)的状态") }
        let text = target.control.text(for: value)
        return .result(value: text, dialog: "\(target.deviceName)\(target.control.title)：\(text)")
    }
}

// MARK: 预设

struct PresetEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "预设"
    static let defaultQuery = PresetQuery()
    let id: String
    let name: String
    let deviceName: String
    let category: String
    var displayRepresentation: DisplayRepresentation { .init(title: "\(name)", subtitle: "\(deviceName)") }
}

struct PresetQuery: EntityStringQuery {
    private func all() -> [PresetEntity] {
        let devices = Shared.snapshot().devices
        return Shared.presets().map { p in
            PresetEntity(id: p.id.uuidString, name: p.name,
                         deviceName: devices.first { $0.id == p.deviceId }?.name ?? "设备已移除", category: p.category)
        }
    }
    func entities(for identifiers: [String]) async throws -> [PresetEntity] { all().filter { identifiers.contains($0.id) } }
    func entities(matching string: String) async throws -> [PresetEntity] {
        all().filter { "\($0.name)\($0.deviceName)".localizedStandardContains(string) }
    }
    func suggestedEntities() async throws -> [PresetEntity] { all() }
}

struct RunPresetIntent: AppIntent {
    static let title: LocalizedStringResource = "应用设备预设"
    @Parameter(title: "预设") var preset: PresetEntity
    init() {}
    init(preset: PresetEntity) { self.preset = preset }
    static var parameterSummary: some ParameterSummary { Summary("应用 \(\.$preset)") }
    func perform() async throws -> some IntentResult {
        guard let p = Shared.presets().first(where: { $0.id.uuidString == preset.id }) else { throw IntentFailure("预设已被删除") }
        do { try await p.apply(with: Shared.client) } catch { throw IntentFailure(error) }
        return .result()
    }
}
