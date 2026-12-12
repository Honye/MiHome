import Foundation
import MiHomeKit

/// 主应用与控件扩展共用的存储位置和客户端。
enum Shared {
    static let appGroup = "JUWHF23XW6.com.imarkr.MiHome"
    static let keychainGroup = "JUWHF23XW6.com.imarkr.MiHome.shared"

    static let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)
        ?? URL.applicationSupportDirectory.appending(path: "MiHomeMac")
    static let snapshotURL = container.appending(path: "snapshot.json")

    /// 主应用写入、扩展读取的设置。
    nonisolated(unsafe) static let defaults = UserDefaults(suiteName: appGroup) ?? .standard
    static var favorites: [String] {
        get { defaults.stringArray(forKey: "favorites") ?? [] }
        set { defaults.set(newValue, forKey: "favorites") }
    }
    /// 控制中心和快捷指令挑选设备时只列出收藏。已添加的控件不受影响。
    static var offersFavoritesOnly: Bool {
        get { defaults.bool(forKey: "offersFavoritesOnly") }
        set { defaults.set(newValue, forKey: "offersFavoritesOnly") }
    }

    static let presetsURL = container.appending(path: "presets.json")

    static func presets() -> [DevicePreset] {
        (try? Data(contentsOf: presetsURL)).flatMap { try? JSONDecoder().decode([DevicePreset].self, from: $0) } ?? []
    }

    static let floorPlansURL = container.appending(path: "floorplans.json")

    static func floorPlans() -> [String: FloorPlan] {
        (try? Data(contentsOf: floorPlansURL)).flatMap { try? JSONDecoder().decode([String: FloorPlan].self, from: $0) } ?? [:]
    }

    static let store = KeychainCredentialStore(service: "MiHomeMac", accessGroup: keychainGroup)
    static let client = CloudClient(store: store)
    static let specs = SpecStore(directory: container.appending(path: "specs"))

    static func snapshot() -> HomeSnapshot { HomeSnapshot.load(from: snapshotURL) ?? HomeSnapshot() }
}
