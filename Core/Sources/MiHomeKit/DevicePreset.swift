import Foundation

/// 把一台设备一次设为指定状态，例如"空调制冷 26℃"。
public struct DevicePreset: Codable, Hashable, Sendable, Identifiable {
    public struct Step: Codable, Hashable, Sendable { public let property: PropertyID, value: JSONValue }
    public let id: UUID
    public var name: String
    public let deviceId: String
    public let category: String
    public let steps: [Step]

    /// 由当前状态生成。关闭的设备只记录"关闭"；高风险或读不到状态的设备返回 nil。
    public init?(name: String, device: Device, profile: DeviceProfile, values: [PropertyID: JSONValue]) {
        guard !profile.isHighRisk else { return nil }
        var steps: [Step] = []
        if let power = profile.power {
            guard let on = values[power] else { return nil }
            steps.append(Step(property: power, value: on))
        }
        if steps.first?.value.boolValue != false {
            // 先切模式：很多设备切换模式时会重置温度、亮度。
            let controls = profile.main.filter(\.isReadable)
            let ordered = controls.filter { $0.kind == .choice } + controls.filter { $0.kind != .choice }
            steps += ordered.compactMap { c in values[c.id].map { Step(property: c.id, value: $0) } }
        }
        guard !steps.isEmpty else { return nil }
        id = UUID(); self.name = name; deviceId = device.id; category = profile.category; self.steps = steps
    }

    public func apply(with client: CloudClient) async throws {
        for step in steps { try await client.writeConfirmed(step.property, value: step.value) }
    }
}
