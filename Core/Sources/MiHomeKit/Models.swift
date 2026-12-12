import Foundation

public struct Room: Codable, Hashable, Sendable, Identifiable {
    public let id: String
    public let name: String
    public let deviceIds: [String]
}

public struct Home: Codable, Hashable, Sendable, Identifiable {
    public let id: String
    public let ownerId: String
    public let name: String
    public let isShared: Bool
    public let rooms: [Room]
    /// 属于家庭但未分配房间的设备。
    public let unassignedDeviceIds: [String]

    init?(_ json: JSONValue, isShared: Bool) {
        guard let id = json["id"]?.stringValue else { return nil }
        func dids(_ v: JSONValue?) -> [String] { v?.arrayValue?.compactMap(\.stringValue) ?? [] }
        self.id = id
        ownerId = json["uid"]?.stringValue ?? ""
        name = json["name"]?.stringValue ?? "未命名家庭"
        self.isShared = isShared
        rooms = json["roomlist"]?.arrayValue?.compactMap { r in
            r["id"]?.stringValue.map {
                Room(id: $0, name: r["name"]?.stringValue ?? "未命名房间", deviceIds: dids(r["dids"]))
            }
        } ?? []
        unassignedDeviceIds = dids(json["dids"])
    }
}

/// 只保留界面需要的字段；响应中的设备密钥、Wi-Fi 信息等不解析也不保存。
public struct Device: Codable, Hashable, Sendable, Identifiable {
    public let id: String
    public let name: String
    public let model: String
    public let isOnline: Bool
    public let specType: String?
    public let parentId: String?
    /// 多键开关拆分出的子设备：属性实际位于父设备的某个服务上。
    public let channel: Channel?

    /// 灯组等虚拟设备，成员另有各自的设备，统计时不应重复计算。
    public var isGroup: Bool { id.hasPrefix("group.") }

    public struct Channel: Codable, Hashable, Sendable {
        public let parentId: String
        public let siid: Int
    }

    init?(_ json: JSONValue) {
        guard let id = json["did"]?.stringValue else { return nil }
        func nonEmpty(_ k: String) -> String? { json[k]?.stringValue.flatMap { $0.isEmpty ? nil : $0 } }
        self.id = id
        name = nonEmpty("name") ?? id
        model = json["model"]?.stringValue ?? ""
        isOnline = json["isOnline"]?.boolValue ?? false
        specType = nonEmpty("spec_type")
        parentId = nonEmpty("parent_id")
        let split = json["extra"]?["split"]
        if let parent = split?["parentId"]?.stringValue, let module = split?["moduleId"]?.intValue {
            channel = Channel(parentId: parent, siid: Int(module))
        } else {
            channel = nil
        }
    }
}

public struct HomeScene: Codable, Hashable, Sendable, Identifiable {
    public let id: String
    public let name: String
    public let homeId: String
    public let ownerId: String
    public init(id: String, name: String, homeId: String, ownerId: String) {
        self.id = id; self.name = name; self.homeId = homeId; self.ownerId = ownerId
    }
}

public struct PropertyID: Codable, Hashable, Sendable {
    public let did: String
    public let siid: Int
    public let piid: Int
    public init(did: String, siid: Int, piid: Int) {
        self.did = did; self.siid = siid; self.piid = piid
    }
}

public struct PropertyResult: Sendable {
    public let id: PropertyID
    public let code: Int64
    public let value: JSONValue?
    /// 写入时返回 1 表示指令已下发但设备尚未确认，需要回读。
    public var isSuccess: Bool { code == 0 || code == 1 }

    init?(_ json: JSONValue) {
        guard let did = json["did"]?.stringValue, let s = json["siid"]?.intValue, let p = json["piid"]?.intValue
        else { return nil }
        id = PropertyID(did: did, siid: Int(s), piid: Int(p))
        code = json["code"]?.intValue ?? 0
        value = json["value"]
    }
}
