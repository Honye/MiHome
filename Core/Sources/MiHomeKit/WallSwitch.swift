import Foundation

/// 墙壁开关的按键：多键面板的按键在云端是独立子设备，界面上合并到面板显示。
extension DeviceProfile {
    /// 开关所在服务的"有线/无线"模式属性。转为无线后按键只触发自动化，开关值不再反映灯的状态。
    public var switchModes: [DeviceControl] {
        guard let power else { return [] }
        return controls.filter { c in
            c.key == "switch.mode" && c.isReadable && c.id.did == power.did && c.id.siid == power.siid
                && c.options.contains(where: Self.isWirelessOnly)
        }
    }

    /// 尚未读到模式时按有线处理。
    public func isWireless(_ values: [PropertyID: JSONValue]) -> Bool {
        switchModes.contains { c in
            guard let v = values[c.id]?.intValue else { return false }
            return c.options.contains { Int64($0.value) == v && Self.isWirelessOnly($0) }
        }
    }

    /// 有的型号另有一个含义为"待定"的模式属性，名称不匹配即忽略。
    private static func isWirelessOnly(_ o: DeviceControl.Option) -> Bool {
        let t = o.title.lowercased()
        return (t.contains("无线") || t.contains("wireless")) && !t.contains("有线") && !t.contains("wired")
    }
}

extension HomeSnapshot {
    /// 面板上的按键，按物理顺序排列；不是面板时为空。
    public func keys(of panelId: String) -> [Device] {
        devices.filter { $0.channel?.parentId == panelId }.sorted { $0.channel!.siid < $1.channel!.siid }
    }
    /// 按键所属的面板。
    public func panel(of device: Device) -> Device? {
        device.channel.flatMap { c in devices.first { $0.id == c.parentId } }
    }
    /// 未改名的按键形如"按键3-面板名"，在面板内只需显示"按键3"。
    public func keyTitle(_ key: Device) -> String {
        guard let panel = panel(of: key), key.name.hasSuffix("-" + panel.name) else { return key.name }
        let title = key.name.dropLast(panel.name.count + 1)
        return title.isEmpty ? key.name : String(title)
    }
    /// 各按键的状态，例如"开 · 关 · 无线"；不是面板时为 nil。
    public func keySummary(of panelId: String, values: [PropertyID: JSONValue]) -> String? {
        let keys = keys(of: panelId)
        guard !keys.isEmpty else { return nil }
        return keys.map { key in
            guard let p = profiles[key.id] else { return "—" }
            if p.isWireless(values) { return "无线" }
            return p.power.flatMap { values[$0]?.boolValue }.map { $0 ? "开" : "关" } ?? "—"
        }.joined(separator: " · ")
    }
}
