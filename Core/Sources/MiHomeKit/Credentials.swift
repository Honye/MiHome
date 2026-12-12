import Foundation
import Security

public struct Credentials: Codable, Sendable {
    public var userId: String
    public var passToken: String
    public var ssecurity: String
    public var serviceToken: String
    public var deviceId: String
    public var loggedInAt: Date
    public var renewedAt: Date
}

extension Credentials: CustomStringConvertible, CustomDebugStringConvertible {
    // 避免凭据被意外打印到日志。
    public var description: String { "Credentials(<redacted>)" }
    public var debugDescription: String { description }
}

public protocol CredentialStore: Sendable {
    func load() throws -> Credentials?
    func save(_ credentials: Credentials) throws
    func clear() throws
}

public struct KeychainCredentialStore: CredentialStore {
    private let service: String
    private let accessGroup: String?

    /// 传入 accessGroup 时使用数据保护钥匙串，供主应用与控件扩展共享。
    public init(service: String, accessGroup: String? = nil) {
        self.service = service
        self.accessGroup = accessGroup
    }

    private var query: [CFString: Any] {
        var q: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: "xiaomi",
        ]
        if let accessGroup {
            q[kSecAttrAccessGroup] = accessGroup
            q[kSecUseDataProtectionKeychain] = true
        }
        return q
    }

    public func load() throws -> Credentials? {
        var q = query
        q[kSecReturnData] = true
        var out: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = out as? Data else { throw MiHomeError.keychain(status) }
        return try JSONDecoder().decode(Credentials.self, from: data)
    }

    public func save(_ credentials: Credentials) throws {
        let data = try JSONEncoder().encode(credentials)
        var status = SecItemUpdate(query as CFDictionary, [kSecValueData: data] as CFDictionary)
        if status == errSecItemNotFound {
            var q = query
            q[kSecValueData] = data
            if accessGroup != nil { q[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly }
            status = SecItemAdd(q as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw MiHomeError.keychain(status) }
    }

    public func clear() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw MiHomeError.keychain(status) }
    }
}
