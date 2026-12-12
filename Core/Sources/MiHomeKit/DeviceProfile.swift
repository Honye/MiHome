import Foundation

/// 一个可显示或可操作的属性。
public struct DeviceControl: Codable, Hashable, Sendable, Identifiable {
    public enum Kind: Codable, Hashable, Sendable {
        case toggle
        case slider(min: Double, max: Double, step: Double)
        case choice
        case color
        case reading
    }
    public struct Option: Codable, Hashable, Sendable, Identifiable {
        public let value: Int
        public let title: String
        public var id: Int { value }
    }

    public let id: PropertyID
    /// 服务名.属性名，例如 light.brightness。
    public let key: String
    public let title: String
    public let unit: String?
    public let kind: Kind
    public let options: [Option]
    /// false 表示只能下发、无法得知当前值（如窗帘电机、红外空调）。
    public let isReadable: Bool
    public let isAdvanced: Bool
    public let isInteger: Bool

    public func text(for value: JSONValue?) -> String {
        guard let value else { return "—" }
        if let i = value.intValue, let o = options.first(where: { Int64($0.value) == i }) { return o.title }
        if case .bool(let b) = value {
            if key.hasSuffix(".contact-state") { return b ? "已关闭" : "已打开" }
            if key.hasSuffix(".motion-state") { return b ? "有人移动" : "无人移动" }
            return kind == .toggle ? (b ? "已打开" : "已关闭") : (b ? "是" : "否")
        }
        guard let d = value.doubleValue else { return value.description }
        return d.formatted(.number.precision(.fractionLength(0...1)).grouping(.never)) + (unit ?? "")
    }

    public func json(_ number: Double) -> JSONValue { isInteger ? .int(Int64(number.rounded())) : .double(number) }
}

public struct DeviceAction: Codable, Hashable, Sendable, Identifiable {
    public let did: String
    public let siid: Int
    public let aiid: Int
    public let name: String
    public let title: String
    public var id: String { "\(did).\(siid).\(aiid)" }
}

/// 由能力描述推导出的界面模型。
public struct DeviceProfile: Codable, Hashable, Sendable {
    public let category: String
    public let power: PropertyID?
    public let controls: [DeviceControl]
    public let actions: [DeviceAction]
    /// 红外等只能下发指令的设备，状态不可知。
    public let isStateless: Bool
    /// 取暖、烹饪类设备：快捷入口需二次确认，不进入控制中心。
    public let isHighRisk: Bool

    public var main: [DeviceControl] { controls.filter { !$0.isAdvanced && $0.kind != .reading && $0.id != power } }
    public var readings: [DeviceControl] { controls.filter { !$0.isAdvanced && $0.kind == .reading } }
    public var advanced: [DeviceControl] { controls.filter(\.isAdvanced) }

    private static let powerServices = [
        "light", "switch", "air-conditioner", "fan", "air-purifier", "humidifier", "dehumidifier", "heater", "outlet",
    ]
    private static let knownServices = Set(powerServices + [
        "fan-control", "ir-aircondition-control", "ir-fan-control", "curtain", "airer", "window-opener", "vacuum",
        "battery", "environment", "occupancy-sensor", "motion-sensor", "magnet-sensor", "temperature-humidity-sensor",
        "illumination-sensor", "speaker", "play-control", "filter", "power-consumption", "router",
        "indicator-light", "alarm", "physical-controls-locked", "off-delay-time",
    ])
    /// 直接展示的属性，其余归入"更多设置"。
    private static let mainProperties: Set<String> = [
        "on", "brightness", "color-temperature", "color", "target-temperature", "target-humidity", "mode", "fan-level",
        "vertical-swing", "horizontal-swing", "motor-control", "target-position", "current-position", "status",
        "temperature", "relative-humidity", "pm2.5-density", "co2-density", "air-quality", "illumination",
        "occupancy-status", "motion-state", "contact-state", "battery-level", "charging-state", "volume", "mute",
        "playing-state", "filter-life-level", "electric-power", "power-consumption", "suction-level", "sweep-mop-type",
        "mop-water-output-level", "ir-mode", "ir-temperature", "no-one-duration", "download-speed",
        "connected-device-number",
    ]
    private static let secondaryServices: Set<String> = ["indicator-light", "alarm", "physical-controls-locked", "off-delay-time"]
    private static let riskyCategories: Set<String> = [
        "heater", "bath-heater", "oven", "microwave-oven", "cooker", "pressure-cooker", "induction-cooker", "health-pot",
        "kettle", "electric-blanket", "gas-stove", "lock",
    ]

    /// - Parameter channelServices: 已拆分为独立子设备的服务编号，父设备不再重复展示。
    public init(device: Device, spec: DeviceSpec, names: [String: String] = [:], channelServices: Set<Int> = []) {
        let did = device.channel?.parentId ?? device.id
        category = device.channel == nil ? spec.category : "switch"
        isHighRisk = Self.riskyCategories.contains(spec.category)

        var services = spec.services.filter { $0.name != "device-information" }
        if let channel = device.channel {
            services = services.filter { $0.iid == channel.siid }
        } else {
            services = services.filter { !channelServices.contains($0.iid) }
            let known = services.filter { Self.knownServices.contains($0.name) }
            // 按键已拆成独立子设备的面板只剩厂商配置项，不展示。
            if !known.isEmpty || !channelServices.isEmpty { services = known }
        }

        let primary = Self.powerServices.lazy
            .compactMap { name in services.first { $0.name == name } }.first
        let powerProperty = primary?.properties?.first { $0.name == "on" && $0.isWritable && $0.isReadable }
        // 有独立子设备的面板没有"总开关"，避免误导。
        // 晾衣机、窗帘上的开关只控制附带的灯，同样不算总开关。
        power = channelServices.isEmpty && !["airer", "curtain"].contains(spec.category)
            ? powerProperty.map { PropertyID(did: did, siid: primary!.iid, piid: $0.iid) } : nil

        let repeated = Dictionary(grouping: services, by: \.name).filter { $1.count > 1 }.keys
        func title(_ key: String, _ name: String, _ fallback: String) -> String {
            if let t = names[key].map(Self.withoutNotes), !t.isEmpty { return t }
            return Self.fallbackNames[name] ?? fallback
        }

        let serviceTitles = services.map { title("service:" + Self.pad($0.iid), $0.name, $0.description) }

        var controls: [DeviceControl] = [], actions: [DeviceAction] = []
        for (order, s) in services.enumerated() {
            let sKey = "service:" + Self.pad(s.iid)
            let same = serviceTitles.filter { $0 == serviceTitles[order] }.count > 1
            let prefix = repeated.contains(s.name)
                ? serviceTitles[order] + (same ? " \(order + 1) " : " ") : ""
            for p in s.properties ?? [] where p.isReadable || p.isWritable {
                let pKey = "\(sKey):property:\(Self.pad(p.iid))"
                let options = (p.valueList ?? []).enumerated().map { i, o in
                    DeviceControl.Option(value: o.value, title: {
                        let t = names["\(pKey):valuelist:\(Self.pad(i))"] ?? o.description
                        return Self.optionNames[t.lowercased()] ?? t
                    }())
                }
                let kind: DeviceControl.Kind
                if !p.isWritable { kind = .reading }
                else if p.format == "bool" { kind = .toggle }
                else if p.name == "color" { kind = .color }
                else if !options.isEmpty { kind = .choice }
                else if let r = p.valueRange, r.count == 3, r[1] > r[0], r[2] > 0, r[1] - r[0] <= 100_000 {
                    kind = .slider(min: r[0], max: r[1], step: r[2])
                } else { continue }
                if p.format == "string" || (kind == .reading && p.name == "fault") { continue }
                // 仅可写的数值没有已知起点，除红外温度外不展示。
                if !p.isReadable, kind != .choice, p.name != "ir-temperature" { continue }
                let propertyID = PropertyID(did: did, siid: s.iid, piid: p.iid)
                // 不是总开关的 on 用服务名称呼，例如晾衣机的"灯"。
                let name = p.name == "on" && propertyID != power && prefix.isEmpty
                    ? serviceTitles[order] : prefix + title(pKey, p.name, p.description)
                let isSwitchMode = s.name == "switch" && p.name != "on"
                controls.append(DeviceControl(
                    id: propertyID,
                    key: "\(s.name).\(p.name)",
                    title: name,
                    unit: Self.units[p.unit ?? ""],
                    kind: kind, options: options, isReadable: p.isReadable,
                    isAdvanced: isSwitchMode || Self.secondaryServices.contains(s.name)
                        || !Self.mainProperties.contains(p.name),
                    isInteger: p.format != "float"
                ))
            }
            for a in s.actions ?? [] where (a.input ?? []).isEmpty && !Self.isHidden(a.name) {
                actions.append(DeviceAction(
                    did: did, siid: s.iid, aiid: a.iid, name: a.name,
                    title: title("\(sKey):action:\(Self.pad(a.iid))", a.name, a.description)))
            }
        }
        self.controls = controls
        self.actions = actions
        isStateless = !controls.contains(where: \.isReadable) && !(controls.isEmpty && actions.isEmpty)
    }

    /// 去掉翻译里的括号备注，例如"设定位置（0 全遮住）"。
    private static func withoutNotes(_ text: String) -> String {
        text.replacing(/[（(].*[）)]/, with: "").trimmingCharacters(in: .whitespaces)
    }
    private static func isHidden(_ action: String) -> Bool {
        ["toggle", "identify", "wake-up", "reboot"].contains(action)
            || ["reset", "restore", "set-", "get-", "delete"].contains { action.hasPrefix($0) }
    }
    private static func pad(_ n: Int) -> String { String(format: "%03d", n) }

    private static let units = [
        "percentage": "%", "celsius": "℃", "kelvin": "K", "lux": " lx", "watt": " W", "minutes": " 分钟",
        "seconds": " 秒", "hours": " 小时", "days": " 天", "ppm": " ppm", "kWh": " kWh", "kwh": " kWh", "μg/m3": " μg/m³",
    ]
    /// 官方翻译里常见的遗漏。
    private static let optionNames = [
        "moveless": "有人静止", "no one": "无人", "has one": "有人", "moving": "有人活动", "motion": "有人活动",
        "auto": "自动", "cool": "制冷", "heat": "制热", "dry": "除湿", "fan": "送风", "sleep": "睡眠",
        "cloud recommendation": "云端推荐", "custom": "自定义", "idle": "空闲", "charging": "充电中",
        "not charging": "未充电", "sweeping": "清扫中", "paused": "已暂停", "go charging": "回充中",
        "low": "低", "medium": "中", "high": "高", "open": "打开", "close": "关闭", "pause": "暂停", "stop": "停止",
    ]
    private static let fallbackNames = [
        "on": "开关", "brightness": "亮度", "color-temperature": "色温", "color": "颜色", "mode": "模式",
        "target-temperature": "目标温度", "target-humidity": "目标湿度", "fan-level": "风速", "status": "状态",
        "temperature": "温度", "relative-humidity": "湿度", "motor-control": "电机", "target-position": "目标位置",
        "current-position": "当前位置", "battery-level": "电量", "charging-state": "充电状态", "volume": "音量",
        "mute": "静音", "illumination": "光照", "occupancy-status": "有人状态", "electric-power": "功率", "power-consumption": "累计用电",
        "light": "灯", "horizontal-swing-on": "开始摆风", "horizontal-swing-off": "停止摆风",
        "download-speed": "下载速度", "connected-device-number": "已连接设备", "switch": "开关",
        "start-sweep": "开始清扫", "stop-sweeping": "停止清扫", "pause-sweeping": "暂停", "continue-sweep": "继续清扫",
        "start-charge": "回充", "stop-and-gocharge": "停止并回充", "turn-on": "打开", "turn-off": "关闭",
        "temperature-up": "温度 +", "temperature-down": "温度 −", "fan-speed-up": "风速 +", "fan-speed-down": "风速 −",
        "ir-mode": "模式", "ir-temperature": "温度", "horizontal-swing": "左右摆风", "vertical-swing": "上下摆风",
    ]
}
