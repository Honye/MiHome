import Foundation

/// 米家云（中国大陆区）客户端。接口并非官方公开，所有细节都收敛在此文件，便于替换。
public actor CloudClient {
    private static let base = "https://api.io.mi.com/app"
    private let store: any CredentialStore
    private let renewCredentials: @Sendable (Credentials) async throws -> Credentials
    private let transport: @Sendable (URLRequest) async throws -> (Data, URLResponse)
    private var renewal: Task<Credentials, Error>?

    public init(store: any CredentialStore) {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.timeoutIntervalForRequest = 15
        let session = URLSession(configuration: config)
        self.init(store: store, renew: { try await AccountService().renew($0) }, transport: { try await session.data(for: $0) })
    }

    init(store: any CredentialStore, renew: @escaping @Sendable (Credentials) async throws -> Credentials,
         transport: @escaping @Sendable (URLRequest) async throws -> (Data, URLResponse)) {
        self.store = store
        renewCredentials = renew
        self.transport = transport
    }

    // MARK: 会话

    @discardableResult
    public func renewSession() async throws -> Credentials {
        if let renewal { return try await renewal.value }
        let current = try currentCredentials()
        // 保存也在任务内完成：等待同一次续期的请求恢复时，存储里必须已是新令牌。
        let task = Task { [renewCredentials, store] in
            let new = try await renewCredentials(current)
            try store.save(new)
            return new
        }
        renewal = task
        defer { renewal = nil }
        return try await task.value
    }

    /// 每次从存储读取：主应用与控件扩展各自续期或退出登录后，另一方能立即看到。
    private func currentCredentials() throws -> Credentials {
        guard let loaded = try store.load() else { throw MiHomeError.notLoggedIn }
        return loaded
    }

    // MARK: 家庭与设备

    public func homes() async throws -> [Home] {
        let r = try await call("/v2/homeroom/gethome", [
            "fg": true, "fetch_share": true, "fetch_share_dev": true, "limit": 300, "app_ver": 7,
        ])
        let own = r["homelist"]?.arrayValue?.compactMap { Home($0, isShared: false) } ?? []
        let shared = r["share_home_list"]?.arrayValue?.compactMap { Home($0, isShared: true) } ?? []
        return own + shared
    }

    /// 某个家庭的设备。共享家庭的设备只能通过此接口取得。
    public func devices(in home: Home) async throws -> [Device] {
        guard let uid = Int64(home.ownerId), let hid = Int64(home.id) else {
            throw MiHomeError.invalidResponse("家庭 ID 无效")
        }
        return try await pagedDevices("/v2/home/home_device_list", listKey: "device_info", nextKey: "max_did", [
            "home_owner": .int(uid), "home_id": .int(hid),
            "get_split_device": true, "support_smart_home": true, "get_third_device": true,
        ])
    }

    /// 所有家庭的设备，加上他人单独共享、不属于任何家庭的设备。
    public func devices(in homes: [Home]) async throws -> [Device] {
        var all = try await pagedDevices("/v2/home/device_list_page", listKey: "list", nextKey: "next_start_did", [
            "getVirtualModel": true, "getHuamiDevices": 1, "get_split_device": true,
            "support_smart_home": true, "get_third_device": true,
        ])
        for home in homes { all += try await devices(in: home) }
        var seen = Set<String>()
        return all.filter { seen.insert($0.id).inserted }
    }

    private func pagedDevices(_ path: String, listKey: String, nextKey: String,
                              _ base: [String: JSONValue]) async throws -> [Device] {
        var all: [Device] = [], start = ""
        for _ in 0..<20 {
            var body = base
            body["limit"] = 200
            body["start_did"] = .string(start)
            let r = try await call(path, .object(body))
            all += r[listKey]?.arrayValue?.compactMap(Device.init) ?? []
            guard r["has_more"]?.boolValue == true, let next = r[nextKey]?.stringValue, !next.isEmpty, next != start
            else { break }
            start = next
        }
        return all
    }

    /// 在米家 App 中创建的 3D 户型；没有创建时为 nil。
    public func floorPlan(of home: Home) async throws -> FloorPlan? {
        FloorPlan(try await call("/3dhome/get_user_floorplan_data", [
            "home_id": .string(home.id), "owner_uid": .string(home.ownerId),
        ]))
    }

    /// 整份写回户型，米家 App 中的户型随之改变。raw 须是完整的户型数据，通常来自 FloorPlanDraft。
    /// 共享家庭同样可以写入。
    public func saveFloorPlan(_ raw: JSONValue, of home: Home) async throws {
        _ = try await call("/3dhome/save_user_floorplan_data", [
            "home_id": .string(home.id), "owner_uid": .string(home.ownerId), "data": raw,
        ])
    }

    // MARK: 属性与动作

    public func read(_ ids: [PropertyID]) async throws -> [PropertyResult] {
        var out: [PropertyResult] = []
        for start in stride(from: 0, to: ids.count, by: 50) {
            let params = ids[start..<min(start + 50, ids.count)].map(Self.json)
            let r = try await call("/miotspec/prop/get", ["params": .array(params), "datasource": 1])
            out += r.arrayValue?.compactMap(PropertyResult.init) ?? []
        }
        return out
    }

    public func write(_ id: PropertyID, value: JSONValue) async throws -> PropertyResult {
        guard case .object(var param) = Self.json(id) else { fatalError() }
        param["value"] = value
        let r = try await call("/miotspec/prop/set", ["params": [.object(param)]], retryOnNetworkError: false)
        guard let first = r.arrayValue?.first.flatMap(PropertyResult.init) else {
            throw MiHomeError.invalidResponse("写入结果为空")
        }
        guard first.isSuccess else { throw MiHomeError.api(code: first.code, message: "设备未接受该操作") }
        return first
    }

    /// 写入并确认。云端仅表示"已下发"时回读核对，未生效则抛错。
    public func writeConfirmed(_ id: PropertyID, value: JSONValue) async throws {
        guard try await write(id, value: value).code == 1 else { return }
        for _ in 0..<3 {
            try await Task.sleep(for: .milliseconds(700))
            if let now = try await read([id]).first?.value, now.matches(value) { return }
        }
        throw MiHomeError.unconfirmed
    }

    public func perform(did: String, siid: Int, aiid: Int, input: [JSONValue] = []) async throws {
        let r = try await call("/miotspec/action", ["params": [
            "did": .string(did), "siid": .int(Int64(siid)), "aiid": .int(Int64(aiid)), "in": .array(input),
        ]], retryOnNetworkError: false)
        let code = r["code"]?.intValue ?? 0
        guard code == 0 || code == 1 else { throw MiHomeError.api(code: code, message: "设备未接受该动作") }
    }

    // MARK: 场景

    public func scenes(in home: Home) async throws -> [HomeScene] {
        let r = try await call("/appgateway/miot/appsceneservice/AppSceneService/GetSimpleSceneList", [
            "app_version": 12, "get_type": 2, "home_id": .string(home.id), "owner_uid": .string(home.ownerId),
        ])
        return r["manual_scene_info_list"]?.arrayValue?.compactMap { s in
            guard let id = s["scene_id"]?.stringValue else { return nil }
            return HomeScene(id: id, name: s["name"]?.stringValue ?? "未命名场景", homeId: home.id, ownerId: home.ownerId)
        } ?? []
    }

    public func run(_ scene: HomeScene) async throws {
        _ = try await call("/appgateway/miot/appsceneservice/AppSceneService/NewRunScene", [
            "scene_id": .string(scene.id), "scene_type": 2, "phone_id": "null",
            "home_id": .string(scene.homeId), "owner_uid": .string(scene.ownerId),
        ], retryOnNetworkError: false)
    }

    // MARK: 历史

    /// 原始上报记录。key 形如 "2.1"（siid.piid）。
    public func history(did: String, key: String, from: Date, to: Date, limit: Int = 50) async throws -> [JSONValue] {
        try await call("/user/get_user_device_data", [
            "did": .string(did), "key": .string(key), "type": "prop", "limit": .int(Int64(limit)),
            "time_start": .int(Int64(from.timeIntervalSince1970)), "time_end": .int(Int64(to.timeIntervalSince1970)),
        ]).arrayValue ?? []
    }

    /// 汇总统计，granularity 为 hour / day / week / month。
    public func statistics(did: String, key: String, granularity: String, from: Date, to: Date,
                           limit: Int = 31) async throws -> [JSONValue] {
        try await call("/v2/user/statistics", [
            "did": .string(did), "key": .string(key), "data_type": .string("stat_\(granularity)_v3"),
            "limit": .int(Int64(limit)),
            "time_start": .int(Int64(from.timeIntervalSince1970)), "time_end": .int(Int64(to.timeIntervalSince1970)),
        ]).arrayValue ?? []
    }

    /// 每小时一个值，时间为整点。仅温湿度、光照等部分属性有数据，其他属性会报错。
    /// 不含尚未结束的当前小时。日、周、月粒度均被云端拒绝，只能用小时。
    public func hourlyHistory(_ id: PropertyID, from: Date, to: Date) async throws -> [Date: Double] {
        // 单次最多返回 300 条，按 10 天分段。
        let span: TimeInterval = 10 * 86400
        var out: [Date: Double] = [:], start = from
        while start < to {
            let end = min(start.addingTimeInterval(span), to)
            for row in try await statistics(did: id.did, key: "\(id.siid).\(id.piid)", granularity: "hour", from: start, to: end, limit: 300) {
                // value 是内容为数组的字符串，例如 "[18.6]"。
                guard let t = row["time"]?.intValue, let text = row["value"]?.stringValue,
                      let v = try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)).arrayValue?.first?.numericValue
                else { continue }
                let date = Date(timeIntervalSince1970: Double(t))
                if date.addingTimeInterval(3600) <= to { out[date] = v }
            }
            start = end
        }
        return out
    }

    // MARK: 传输

    /// 仅供验证工具探查接口结构。返回值可能含敏感字段，不要直接打印。
    public func diagnosticCall(_ path: String, _ body: JSONValue) async throws -> JSONValue {
        try await call(path, body)
    }

    private static func json(_ id: PropertyID) -> JSONValue {
        ["did": .string(id.did), "siid": .int(Int64(id.siid)), "piid": .int(Int64(id.piid))]
    }

    /// 控制类请求不因网络错误自动重发，避免重复执行。
    private func call(_ path: String, _ body: JSONValue, retryOnNetworkError: Bool = true) async throws -> JSONValue {
        let used = try currentCredentials()
        do {
            return try await send(path, body, used)
        } catch MiHomeError.sessionExpired {
            // 其他请求可能已经完成续期，此时直接用新令牌重试。
            if try currentCredentials().serviceToken == used.serviceToken { try await renewSession() }
            return try await send(path, body, try currentCredentials())
        } catch let error as URLError where retryOnNetworkError && error.code == .networkConnectionLost {
            return try await send(path, body, used)
        }
    }

    private func send(_ path: String, _ body: JSONValue, _ auth: Credentials) async throws -> JSONValue {
        let cipher = try RequestCipher(ssecurity: auth.ssecurity)
        let text = String(decoding: try JSONEncoder().encode(body), as: UTF8.self)
        var request = URLRequest(url: URL(string: Self.base + path)!)
        request.httpMethod = "POST"
        request.httpBody = Data(formEncode(cipher.form(path: path, json: text)).utf8)
        let headers = [
            "Content-Type": "application/x-www-form-urlencoded",
            "Accept-Encoding": "identity",
            "User-Agent": "MiHomeMac/0.1 APP/xiaomi.smarthome APPV/62830",
            "x-xiaomi-protocal-flag-cli": "PROTOCAL-HTTP2",
            "MIOT-ENCRYPT-ALGORITHM": "ENCRYPT-RC4",
            "Cookie": "userId=\(auth.userId); yetAnotherServiceToken=\(auth.serviceToken); "
                + "serviceToken=\(auth.serviceToken); locale=zh_CN; channel=MI_APP_STORE",
        ]
        for (k, v) in headers { request.setValue(v, forHTTPHeaderField: k) }
        let (data, response) = try await transport(request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 { throw MiHomeError.sessionExpired }
        guard status == 200 else { throw MiHomeError.http(status) }
        return try Self.unwrap(data, cipher)
    }

    static func unwrap(_ data: Data, _ cipher: RequestCipher) throws -> JSONValue {
        let decoder = JSONDecoder()
        // 错误响应有时是明文。
        let plain = try? decoder.decode(JSONValue.self, from: data)
        let json: JSONValue
        if let plain, plain.objectValue != nil { json = plain }
        else if let raw = cipher.decrypt(data), let v = try? decoder.decode(JSONValue.self, from: raw) { json = v }
        else { throw MiHomeError.invalidResponse("无法解密") }
        let code = json["code"]?.intValue ?? 0
        if code == 2 || code == 3 { throw MiHomeError.sessionExpired }
        guard code == 0 else {
            throw MiHomeError.api(code: code, message: json["message"]?.stringValue ?? json["desc"]?.stringValue ?? "")
        }
        return json["result"] ?? .null
    }
}
