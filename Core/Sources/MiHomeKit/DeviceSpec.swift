import Foundation

/// 设备能力描述（miot-spec.org 公开数据）。
public struct DeviceSpec: Codable, Sendable {
    public struct Service: Codable, Sendable {
        public let iid: Int
        public let type: String
        public let description: String
        public let properties: [Property]?
        public let actions: [Action]?
        public var name: String { DeviceSpec.shortName(type) }
    }
    public struct Property: Codable, Sendable {
        public let iid: Int
        public let type: String
        public let description: String
        public let format: String
        public let access: [String]
        public let unit: String?
        public let valueRange: [Double]?
        public let valueList: [Option]?
        public var name: String { DeviceSpec.shortName(type) }
        public var isReadable: Bool { access.contains("read") }
        public var isWritable: Bool { access.contains("write") }
        enum CodingKeys: String, CodingKey {
            case iid, type, description, format, access, unit
            case valueRange = "value-range", valueList = "value-list"
        }
    }
    public struct Option: Codable, Sendable {
        public let value: Int
        public let description: String
    }
    public struct Action: Codable, Sendable {
        public let iid: Int
        public let type: String
        public let description: String
        public let input: [JSONValue]?
        public var name: String { DeviceSpec.shortName(type) }
        enum CodingKeys: String, CodingKey { case iid, type, description, input = "in" }
    }

    public let type: String
    public let description: String
    public let services: [Service]
    /// 设备类别，例如 light、air-conditioner。
    public var category: String { Self.shortName(type) }

    /// urn:miot-spec-v2:property:on:00000006:… → on
    static func shortName(_ urn: String) -> String {
        let parts = urn.split(separator: ":")
        return parts.count > 3 ? String(parts[3]) : urn
    }
}

/// 能力描述按型号缓存在磁盘，内容不含任何个人信息。
public actor SpecStore {
    private let directory: URL
    private var memory: [String: DeviceSpec] = [:]
    private var names: [String: [String: String]] = [:]
    private var modelIndex: [String: String]?

    public init(directory: URL) { self.directory = directory }

    public func spec(for device: Device) async throws -> DeviceSpec? {
        guard let urn = try await urn(for: device) else { return nil }
        if let hit = memory[urn] { return hit }
        let data = try await cached(urn, suffix: "") { try await self.fetch(
            "https://miot-spec.org/miot-spec-v2/instance?" + formEncode([("type", urn)])) }
        let spec = try JSONDecoder().decode(DeviceSpec.self, from: data)
        memory[urn] = spec
        return spec
    }

    /// 官方中文名称。键形如 service:002:property:001:valuelist:000；没有翻译时返回空字典。
    public func translations(for device: Device) async -> [String: String] {
        struct Response: Decodable { let data: [String: [String: String]]? }
        guard let urn = try? await urn(for: device) else { return [:] }
        if let hit = names[urn] { return hit }
        guard let data = try? await cached(urn, suffix: ".zh", load: { try await self.fetch(
            "https://miot-spec.org/instance/v2/multiLanguage?" + formEncode([("urn", urn)])) }) else { return [:] }
        let result = (try? JSONDecoder().decode(Response.self, from: data))?.data?["zh_cn"] ?? [:]
        names[urn] = result
        return result
    }

    private func urn(for device: Device) async throws -> String? {
        if let type = device.specType { return type }
        return try await index()[device.model]
    }

    private func cached(_ urn: String, suffix: String, load: () async throws -> Data) async throws -> Data {
        let safe = urn.map { $0.isASCII && ($0.isLetter || $0.isNumber || "-.".contains($0)) ? $0 : "_" }
        let file = directory.appending(path: String(safe) + suffix + ".json")
        if let data = try? Data(contentsOf: file) { return data }
        let data = try await load()
        _ = try JSONDecoder().decode(JSONValue.self, from: data)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
        return data
    }

    private func index() async throws -> [String: String] {
        if let modelIndex { return modelIndex }
        struct Response: Decodable {
            struct Item: Decodable { let model: String; let version: Int; let type: String }
            let instances: [Item]
        }
        let items = try JSONDecoder().decode(Response.self, from: await fetch("https://miot-spec.org/miot-spec-v2/instances?status=released")).instances
        var best: [String: Response.Item] = [:]
        for i in items where i.version >= (best[i.model]?.version ?? 0) { best[i.model] = i }
        let result = best.mapValues(\.type)
        modelIndex = result
        return result
    }

    private func fetch(_ url: String) async throws -> Data {
        let (data, response) = try await URLSession.shared.data(from: URL(string: url)!)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else { throw MiHomeError.http(code) }
        return data
    }
}
