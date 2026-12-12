import Foundation

/// 家庭结构与上次状态。主应用写入，控件扩展只读；不含任何凭据。
public struct HomeSnapshot: Codable, Sendable {
    public struct Value: Codable, Sendable { let id: PropertyID, value: JSONValue }

    public var homes: [Home] = []
    public var devices: [Device] = []
    public var profiles: [String: DeviceProfile] = [:]
    public var scenes: [HomeScene] = []
    public var updatedAt: Date?
    private var storedValues: [Value] = []

    public var values: [PropertyID: JSONValue] {
        get { Dictionary(storedValues.map { ($0.id, $0.value) }) { $1 } }
        set { storedValues = newValue.map { Value(id: $0.key, value: $0.value) } }
    }

    public init() {}

    public static func load(from url: URL) -> HomeSnapshot? {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(HomeSnapshot.self, from: $0) }
    }
    public func save(to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
    }

    /// 设备位置，例如"客厅"。
    public func roomName(of did: String) -> String? {
        for home in homes { if let r = home.rooms.first(where: { $0.deviceIds.contains(did) }) { return r.name } }
        return nil
    }
    public func home(of did: String) -> Home? {
        homes.first { h in h.unassignedDeviceIds.contains(did) || h.rooms.contains { $0.deviceIds.contains(did) } }
    }

    /// 按家庭、房间、名称排序；接口返回的顺序并不固定。
    func sorted(_ devices: [Device]) -> [Device] {
        var rank: [String: Int] = [:]
        for home in homes {
            for room in home.rooms { let n = rank.count; for d in room.deviceIds where rank[d] == nil { rank[d] = n } }
        }
        return devices.sorted {
            let a = rank[$0.id] ?? .max, b = rank[$1.id] ?? .max
            if a != b { return a < b }
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
    }

    /// 拉取家庭结构。单个家庭的场景或单个型号的描述失败时不影响其他内容。
    public static func fetchStructure(client: CloudClient, specs: SpecStore) async throws -> HomeSnapshot {
        var snapshot = HomeSnapshot()
        snapshot.homes = try await client.homes()
        snapshot.devices = snapshot.sorted(try await client.devices(in: snapshot.homes))
        for home in snapshot.homes { snapshot.scenes += (try? await client.scenes(in: home)) ?? [] }
        let channels = Dictionary(grouping: snapshot.devices.compactMap(\.channel), by: \.parentId)
            .mapValues { Set($0.map(\.siid)) }
        for device in snapshot.devices {
            guard let spec = try? await specs.spec(for: device) else { continue }
            let names = await specs.translations(for: device)
            snapshot.profiles[device.id] = DeviceProfile(
                device: device, spec: spec, names: names, channelServices: channels[device.id] ?? [])
        }
        return snapshot
    }
}
