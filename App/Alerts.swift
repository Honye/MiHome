import Foundation
import MiHomeKit
import Observation
import UserNotifications

/// 通知规则的保存、判断与发送。
@MainActor @Observable
final class Alerts: NSObject {
    var rules: [AlertRule] { didSet { save(rules, "rules") } }
    var quietHours: QuietHours { didSet { save(quietHours, "quietHours") } }
    private(set) var isDenied = false
    private var engine: RuleEngine

    override init() {
        rules = Self.load("rules") ?? []
        quietHours = Self.load("quietHours") ?? QuietHours()
        engine = Self.load("ruleEngine") ?? RuleEngine()
        super.init()
        UNUserNotificationCenter.current().delegate = self
        Task { await refreshPermission() }
    }

    func refreshPermission() async {
        isDenied = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .denied
    }

    func requestPermission() async {
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
        await refreshPermission()
    }

    /// 新增规则，或替换同一条规则；首次保存时请求通知权限。
    func save(_ rule: AlertRule) {
        if let i = rules.firstIndex(where: { $0.id == rule.id }) { rules[i] = rule } else { rules.append(rule) }
        Task { await requestPermission() }
    }

    func evaluate(_ store: HomeStore) {
        guard !rules.isEmpty else { return }
        let devices = Dictionary(store.snapshot.devices.map { ($0.id, $0) }) { a, _ in a }
        let fired = engine.evaluate(rules, now: .now, isQuiet: quietHours.contains(.now)) { rule in
            guard let d = devices[rule.deviceId] else { return nil }
            if let p = rule.property, store.unreadable.contains(p) { return nil }
            return rule.isMet(value: rule.property.flatMap { store.values[$0] }, isOnline: d.isOnline)
        }
        save(engine, "ruleEngine")
        for rule in fired {
            let content = UNMutableNotificationContent()
            content.title = devices[rule.deviceId]?.name ?? "米家"
            content.body = store.describe(rule)
            if let room = store.snapshot.roomName(of: rule.deviceId) { content.subtitle = room }
            content.sound = .default
            // 同一规则的新提醒替换旧提醒，避免堆积。
            UNUserNotificationCenter.current().add(
                UNNotificationRequest(identifier: rule.id.uuidString, content: content, trigger: nil))
        }
    }

    private static func load<T: Decodable>(_ key: String) -> T? {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }
    private func save(_ value: some Encodable, _ key: String) {
        UserDefaults.standard.set(try? JSONEncoder().encode(value), forKey: key)
    }
}

extension Alerts: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }
}

extension HomeStore {
    func control(_ id: PropertyID, of deviceId: String) -> DeviceControl? {
        snapshot.profiles[deviceId]?.controls.first { $0.id == id }
    }

    /// 例如"温度 高于 30℃，持续 5 分钟"。
    func describe(_ rule: AlertRule) -> String {
        var text: String
        if rule.trigger == .offline { text = "设备离线" } else {
            guard let p = rule.property, let c = control(p, of: rule.deviceId) else { return "设备或属性已不存在" }
            switch rule.trigger {
            case .above(let x): text = "\(c.title) 高于 \(c.text(for: .double(x)))"
            case .below(let x): text = "\(c.title) 低于 \(c.text(for: .double(x)))"
            case .equals(let x): text = "\(c.title)：\(c.options.isEmpty ? c.text(for: .bool(x == 1)) : c.text(for: .int(Int64(x))))"
            case .offline: text = "设备离线"
            }
        }
        if rule.holdMinutes > 0 { text += "，持续 \(rule.holdMinutes) 分钟" }
        return text
    }
}
