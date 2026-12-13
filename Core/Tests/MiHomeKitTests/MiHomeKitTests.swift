import Foundation
import Testing
@testable import MiHomeKit

@Test func rc4MatchesPublishedVector() {
    var rc4 = RC4(key: Array("Key".utf8))
    #expect(rc4.apply(Data("Plaintext".utf8)).map { String(format: "%02X", $0) }.joined() == "BBF316E8D940AF0AD3")
}

/// RFC 6229，40 位密钥 0102030405，偏移 1024。
@Test func rc4DropMatchesRFC6229() {
    var rc4 = RC4(key: [1, 2, 3, 4, 5], drop: 1024)
    let hex = rc4.apply(Data(count: 16)).map { String(format: "%02x", $0) }.joined()
    #expect(hex == "30abbcc7c20b01609f23ee2d5f6bb7df")
}

@Test func cipherRoundTripAndFormFields() throws {
    let cipher = try RequestCipher(ssecurity: Data(repeating: 7, count: 16).base64EncodedString())
    let text = #"{"名称":"客厅灯"}"#
    #expect(cipher.decrypt(Data(cipher.encrypt(text).utf8)) == Data(text.utf8))
    let form = cipher.form(path: "/home/x", json: text)
    #expect(form.map(\.0) == ["data", "rc4_hash__", "signature", "ssecurity", "_nonce"])
    #expect(Data(base64Encoded: cipher.nonce)?.count == 12)
}

@Test func formEncodingEscapesBase64() {
    #expect(formEncode([("a", "+/= &")]) == "a=%2B%2F%3D%20%26")
}

@Test func jsonKeepsNumericTypes() throws {
    let v = try JSONDecoder().decode(JSONValue.self, from: Data(#"[true,1,1.5,"1",9007199254740993]"#.utf8))
    #expect(v == [true, 1, .double(1.5), "1", 9007199254740993])
}

@Test func unwrapMapsErrors() throws {
    let cipher = try RequestCipher(ssecurity: Data(repeating: 1, count: 16).base64EncodedString())
    let body = Data(cipher.encrypt(#"{"code":0,"result":{"ok":true}}"#).utf8)
    #expect(try CloudClient.unwrap(body, cipher) == ["ok": true])
    #expect(throws: MiHomeError.sessionExpired) {
        try CloudClient.unwrap(Data(#"{"code":3,"message":"auth err"}"#.utf8), cipher)
    }
    #expect(throws: MiHomeError.api(code: -8, message: "bad")) {
        try CloudClient.unwrap(Data(#"{"code":-8,"message":"bad"}"#.utf8), cipher)
    }
}

@Test func loginOnlyFollowsXiaomiHTTPS() {
    #expect(AccountService.xiaomiURL("https://sts.api.io.mi.com/sts?x=1") != nil)
    #expect(AccountService.xiaomiURL("http://account.xiaomi.com/") == nil)
    #expect(AccountService.xiaomiURL("https://evilmi.com/") == nil)
    #expect(AccountService.xiaomiURL("https://mi.com.evil.test/") == nil)
}

@Test func credentialsNeverPrintSecrets() {
    let c = Credentials(userId: "u", passToken: "SECRET", ssecurity: "SECRET", serviceToken: "SECRET",
                        deviceId: "d", loggedInAt: .now, renewedAt: .now)
    #expect(!"\(c)".contains("SECRET") && !String(reflecting: c).contains("SECRET"))
}

@Test func homeAcceptsNumericAndStringIds() throws {
    let j: JSONValue = ["id": 12, "uid": 34, "name": "家", "dids": ["a"],
                        "roomlist": [["id": "5", "name": "客厅", "dids": ["b", 6]]]]
    let home = try #require(Home(j, isShared: false))
    #expect(home.id == "12" && home.ownerId == "34" && home.rooms.first?.deviceIds == ["b", "6"])
}

private func makeSpec(_ json: String) throws -> DeviceSpec {
    try JSONDecoder().decode(DeviceSpec.self, from: Data(json.utf8))
}
private let twoKeySwitch = """
{"type":"urn:miot-spec-v2:device:switch:0000A003:x:1","description":"Switch","services":[
 {"iid":2,"type":"urn:miot-spec-v2:service:switch:1:x:1","description":"L","properties":[{"iid":1,"type":"urn:miot-spec-v2:property:on:1:x:1","description":"On","format":"bool","access":["read","write"]}]},
 {"iid":3,"type":"urn:miot-spec-v2:service:switch:1:x:1","description":"R","properties":[{"iid":1,"type":"urn:miot-spec-v2:property:on:1:x:1","description":"On","format":"bool","access":["read","write"]}]}]}
"""

@Test func splitChannelTargetsParentService() throws {
    let json: JSONValue = ["did": "9.s3", "name": "右键", "extra": ["split": ["parentId": "9", "moduleId": 3]]]
    let device = try #require(Device(json))
    let profile = DeviceProfile(device: device, spec: try makeSpec(twoKeySwitch))
    #expect(profile.power == PropertyID(did: "9", siid: 3, piid: 1))
    #expect(profile.controls.count == 1)
}

@Test func splitParentHasNoMasterSwitch() throws {
    let device = try #require(Device(["did": "9", "extra": ["split": [:]]]))
    #expect(device.channel == nil)
    let profile = DeviceProfile(device: device, spec: try makeSpec(twoKeySwitch), channelServices: [2, 3])
    #expect(profile.power == nil && profile.controls.isEmpty)
}

@Test func infraredDeviceIsStateless() throws {
    let spec = try makeSpec("""
    {"type":"urn:miot-spec-v2:device:air-conditioner:0000A004:miir:1","description":"AC","services":[
     {"iid":2,"type":"urn:miot-spec-v2:service:ir-aircondition-control:1:x:1","description":"IR",
      "properties":[{"iid":1,"type":"urn:miot-spec-v2:property:ir-mode:1:x:1","description":"Mode","format":"uint8","access":["write"],"value-list":[{"value":0,"description":"Cool"}]}],
      "actions":[{"iid":6,"type":"urn:miot-spec-v2:action:turn-on:1:x:1","description":"On","in":[]}]}]}
    """)
    let device = try #require(Device(["did": "ir.1"]))
    let p = DeviceProfile(device: device, spec: spec, names: ["service:002:property:001:valuelist:000": "制冷"])
    #expect(p.isStateless && p.power == nil)
    #expect(p.main.first?.options.first?.title == "制冷")
    #expect(p.actions.map(\.name) == ["turn-on"])
}

@Test func snapshotRoundTripsValues() throws {
    var s = HomeSnapshot()
    s.values = [PropertyID(did: "a", siid: 2, piid: 1): true]
    let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).json")
    defer { try? FileManager.default.removeItem(at: url) }
    try s.save(to: url)
    #expect(HomeSnapshot.load(from: url)?.values == s.values)
}

private let lamp = PropertyID(did: "a", siid: 2, piid: 1)
private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

@Test func ruleWaitsForHoldThenFiresOnce() {
    var rule = AlertRule(deviceId: "a", property: lamp, trigger: .equals(1))
    rule.holdMinutes = 5
    var engine = RuleEngine()
    func at(_ m: Double, _ met: Bool?, quiet: Bool = false) -> Int {
        engine.evaluate([rule], now: t0 + m * 60, isQuiet: quiet) { _ in met }.count
    }
    #expect(at(0, true) == 0 && at(4, true) == 0 && at(5, true) == 1 && at(6, true) == 0)
    #expect(at(7, false) == 0 && at(8, true) == 0 && at(13, true) == 1)
}

@Test func ruleRepeatsAndDefersDuringQuietHours() {
    var rule = AlertRule(deviceId: "a", property: lamp, trigger: .above(30))
    rule.repeatMinutes = 10
    var engine = RuleEngine()
    #expect(engine.evaluate([rule], now: t0, isQuiet: true) { _ in true }.isEmpty)
    #expect(engine.evaluate([rule], now: t0 + 60, isQuiet: false) { _ in true }.count == 1)
    #expect(engine.evaluate([rule], now: t0 + 600, isQuiet: false) { _ in true }.isEmpty)
    #expect(engine.evaluate([rule], now: t0 + 660, isQuiet: false) { _ in true }.count == 1)
}

@Test func ruleRestartsHoldAfterSleep() {
    var rule = AlertRule(deviceId: "a", property: lamp, trigger: .equals(1))
    rule.holdMinutes = 5
    var engine = RuleEngine()
    _ = engine.evaluate([rule], now: t0, isQuiet: false) { _ in true }
    #expect(engine.evaluate([rule], now: t0 + 7200, isQuiet: false) { _ in true }.isEmpty)
}

@Test func ruleConditionIsUnknownWhenOffline() {
    let hot = AlertRule(deviceId: "a", property: lamp, trigger: .above(30))
    #expect(hot.isMet(value: 31, isOnline: true) == true)
    #expect(hot.isMet(value: 31, isOnline: false) == nil && hot.isMet(value: nil, isOnline: true) == nil)
    #expect(AlertRule(deviceId: "a", property: nil, trigger: .offline).isMet(value: nil, isOnline: false) == true)
    #expect(AlertRule(deviceId: "a", property: lamp, trigger: .equals(0)).isMet(value: false, isOnline: true) == true)
}

@Test func quietHoursCrossMidnight() {
    var q = QuietHours(); q.isEnabled = true
    var utc = Calendar(identifier: .gregorian); utc.timeZone = .gmt
    func at(_ h: Int) -> Bool { q.contains(Date(timeIntervalSince1970: Double(h * 3600)), calendar: utc) }
    #expect(at(23) && at(3) && !at(7) && !at(12))
}

@Test func historyAggregatesGapsAndEnergy() async throws {
    let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).sqlite")
    defer { for s in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: url.path + s) } }
    let store = try HistoryStore(url: url)
    let start = Date(timeIntervalSince1970: 1_800_000_000 / 86400 * 86400)
    // 一小时恒定 1000W，随后两小时空缺，再补一个点。
    for i in 0...12 { try await store.record([lamp: 1000], at: start + Double(i * 300)) }
    try await store.record([lamp: 500], at: start + 3 * 3600)
    let points = try await store.series(lamp, from: start, to: start + 86400, bucket: 300, timeZone: .gmt)
    #expect(points.count == 14 && points.last?.segment == 1)
    var utc = Calendar(identifier: .gregorian); utc.timeZone = .gmt
    let energy = try await store.dailyEnergy(power: lamp, from: start, to: start + 86400, calendar: utc)
    #expect(energy.count == 1 && abs(energy[0].kWh - 1) < 0.0001)
    try await store.record([lamp: 1], at: start + 400 * 86400)
    #expect(try await store.series(lamp, from: start, to: start + 86400, bucket: 300).isEmpty)
}

@Test func devicesSortByRoomThenName() throws {
    var s = HomeSnapshot()
    s.homes = [try #require(Home(["id": 1, "uid": 1, "dids": ["x"], "roomlist": [
        ["id": 1, "name": "甲", "dids": ["c", "b"]], ["id": 2, "name": "乙", "dids": ["a"]]]], isShared: false))]
    let devices = ["x", "a", "b", "c"].compactMap { Device(["did": .string($0), "name": .string($0)]) }
    #expect(s.sorted(devices).map(\.id) == ["b", "c", "a", "x"])
}

// MARK: 会话续期与重试

private final class FakeCloud: CredentialStore, @unchecked Sendable {
    private let lock = NSLock()
    private var saved: Credentials?
    private var log: [String] = []
    private var renewals = 0

    init(token: String) {
        saved = Credentials(userId: "1", passToken: "p", ssecurity: Data(repeating: 3, count: 16).base64EncodedString(),
                            serviceToken: token, deviceId: "d", loggedInAt: .now, renewedAt: .now)
    }
    func load() throws -> Credentials? { lock.withLock { saved } }
    func save(_ c: Credentials) throws { lock.withLock { saved = c } }
    func clear() throws { lock.withLock { saved = nil } }
    var requests: [String] { lock.withLock { log } }
    var renewCount: Int { lock.withLock { renewals } }

    func client(respond: @escaping @Sendable (_ cookie: String, _ count: Int) throws -> (Int, String)) -> CloudClient {
        CloudClient(store: self) { old in
            self.lock.withLock { self.renewals += 1 }
            try await Task.sleep(for: .milliseconds(30))
            var new = old; new.serviceToken = "new"; return new
        } transport: { request in
            let cookie = request.value(forHTTPHeaderField: "Cookie") ?? ""
            let count = self.lock.withLock { self.log.append(request.url!.path); return self.log.count }
            let (status, body) = try respond(cookie, count)
            return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
    }
}
private let okRead = #"{"code":0,"result":[{"did":"a","siid":2,"piid":1,"code":0,"value":true}]}"#

@Test func expiredSessionRenewsOnceAndRetries() async throws {
    let cloud = FakeCloud(token: "old")
    let client = cloud.client { cookie, _ in cookie.contains("serviceToken=new") ? (200, okRead) : (401, "") }
    async let first = client.read([lamp])
    async let second = client.read([lamp])
    let results = try await (first, second)
    #expect(results.0.first?.value == true && results.1.first?.value == true)
    #expect(cloud.renewCount == 1)
    #expect(try cloud.load()?.serviceToken == "new")
}

@Test func controlIsNotResentAfterNetworkLoss() async throws {
    let cloud = FakeCloud(token: "ok")
    let client = cloud.client { _, _ in throw URLError(.networkConnectionLost) }
    await #expect(throws: URLError.self) { _ = try await client.write(lamp, value: true) }
    #expect(cloud.requests.count == 1)
    await #expect(throws: URLError.self) { _ = try await client.read([lamp]) }
    #expect(cloud.requests.count == 3)
}

@Test func unconfirmedWriteIsReported() async throws {
    let cloud = FakeCloud(token: "ok")
    // 云端仅表示已下发，设备状态始终没有变化。
    let client = cloud.client { _, n in
        n == 1 ? (200, #"{"code":0,"result":[{"did":"a","siid":2,"piid":1,"code":1}]}"#)
               : (200, okRead.replacingOccurrences(of: "true", with: "false"))
    }
    await #expect(throws: MiHomeError.unconfirmed) { try await client.writeConfirmed(lamp, value: true) }
}

@Test func offlineWriteFails() async throws {
    let client = FakeCloud(token: "ok").client { _, _ in
        (200, #"{"code":0,"result":[{"did":"a","siid":2,"piid":1,"code":-704042011}]}"#)
    }
    await #expect { try await client.writeConfirmed(lamp, value: true) } throws: { $0.localizedDescription == "设备离线" }
}

// MARK: 云端历史

@Test func cloudHistoryFillsOnlyMissingHours() async throws {
    let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).sqlite")
    defer { try? FileManager.default.removeItem(at: url) }
    let store = try HistoryStore(url: url)
    let hour = Date(timeIntervalSince1970: 1_800_000_000) // 整点
    try await store.record([lamp: 10], at: hour.addingTimeInterval(600))
    try await store.record([lamp: 12], at: hour.addingTimeInterval(900))
    let cloud = [hour: 99.0, hour.addingTimeInterval(3600): 20, hour.addingTimeInterval(7200): 30]
    try await store.fill(lamp, hourly: cloud)
    try await store.fill(lamp, hourly: cloud) // 重复取回不产生重复记录
    let utc = TimeZone(identifier: "UTC")!, end = hour.addingTimeInterval(10800)
    let hourly = try await store.series(lamp, from: hour, to: end, bucket: 3600, interval: 3600, timeZone: utc)
    #expect(hourly.map(\.average) == [11, 20, 30])
    #expect(Set(hourly.map(\.segment)).count == 1)
    // 每小时权重相同，不受采样疏密影响：(11+20+30)/3。
    let daily = try await store.series(lamp, from: hour, to: end, bucket: 86400, timeZone: utc)
    #expect(abs(daily.reduce(0) { $0 + $1.average } / Double(daily.count) - 61.0 / 3) < 0.001)
}

@Test func hourlyHistoryParsesAndSkipsCurrentHour() async throws {
    let cloud = FakeCloud(token: "ok")
    let client = cloud.client { _, _ in
        (200, #"{"code":0,"result":[{"time":1800000000,"value":"[18.6]"},{"time":1800003600,"value":"[19]"},{"time":1800007200,"value":"[]"}]}"#)
    }
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    let r = try await client.hourlyHistory(lamp, from: start, to: start.addingTimeInterval(5400))
    #expect(r == [start: 18.6])
    #expect(cloud.requests.count == 1)
    _ = try await client.hourlyHistory(lamp, from: start.addingTimeInterval(-30 * 86400), to: start)
    #expect(cloud.requests.count == 4)
}

@Test func lightGroupIsDistinguishedFromItsMembers() {
    #expect(Device(["did": "group.123", "model": "mijia.light.group3"])?.isGroup == true)
    #expect(Device(["did": "123", "model": "lemesh.light.wy0c15"])?.isGroup == false)
}

@Test func searchRequiresEveryTermInAnyField() {
    let lamp = ["壁灯", "主卧", "灯具"]
    #expect(matchesSearch("", in: lamp) && matchesSearch("  ", in: lamp))
    #expect(matchesSearch("主卧 灯", in: lamp) && matchesSearch("灯\u{3000}主卧", in: lamp))
    #expect(!matchesSearch("客厅 灯", in: lamp))
    #expect(matchesSearch("p30", in: ["P30 Pro"]))
}

@Test func panelSummarizesKeysAndDetectsWirelessMode() throws {
    func service(_ iid: Int) -> String {
        """
        {"iid":\(iid),"type":"urn:miot-spec-v2:service:switch:1:x:1","description":"S","properties":[
         {"iid":1,"type":"urn:miot-spec-v2:property:on:1:x:1","description":"On","format":"bool","access":["read","write"]},
         {"iid":2,"type":"urn:miot-spec-v2:property:mode:1:x:1","description":"Mode","format":"uint8","access":["read","write"],
          "value-list":[{"value":0,"description":"Wired And Wireless"},{"value":1,"description":"Wireless"}]}]}
        """
    }
    let spec = try makeSpec(#"{"type":"urn:miot-spec-v2:device:switch:0000A003:x:1","description":"S","services":[\#(service(2)),\#(service(3)),\#(service(4))]}"#)
    func key(_ n: Int, _ name: String) throws -> Device {
        try #require(Device(["did": .string("9.s\(n)"), "name": .string(name), "extra": ["split": ["parentId": "9", "moduleId": .int(Int64(n))]]]))
    }
    var s = HomeSnapshot()
    s.devices = [try key(4, "按键3-面板"), try #require(Device(["did": "9", "name": "面板"])), try key(2, "射灯"), try key(3, "-面板")]
    for d in s.devices where d.channel != nil { s.profiles[d.id] = DeviceProfile(device: d, spec: spec) }
    func id(_ siid: Int, _ piid: Int) -> PropertyID { PropertyID(did: "9", siid: siid, piid: piid) }
    let values: [PropertyID: JSONValue] = [id(2, 1): true, id(2, 2): 0, id(3, 1): true, id(3, 2): 1, id(4, 1): false]
    #expect(s.keys(of: "9").map(\.id) == ["9.s2", "9.s3", "9.s4"])
    #expect(s.keySummary(of: "9", values: values) == "开 · 无线 · 关") // 没读到模式时按有线处理
    #expect(s.keySummary(of: "9.s2", values: values) == nil)
    #expect(s.keys(of: "9").map(s.keyTitle) == ["射灯", "-面板", "按键3"])
    #expect(s.profiles["9.s3"]?.isWireless(values) == true && s.profiles["9.s2"]?.isWireless(values) == false)

    // 含义待定的模式属性不作为依据。
    let vague = DeviceProfile(device: try key(3, "x"), spec: spec, names: [
        "service:003:property:002:valuelist:000": "待定", "service:003:property:002:valuelist:001": "待定"])
    #expect(vague.switchModes.isEmpty && !vague.isWireless(values))
}

/// 左右相邻的两个房间：左边 4×4，右边 2×2，共用右墙的下半段，上面有一扇门；左墙有一扇窗。
private let planJSON = #"""
{"floors":[{"id":"f","floorName":"","Rooms":[
  {"id":"100","name":"客厅","worldPositions":[[{"x":0,"y":0,"z":0},{"x":4,"y":0,"z":0},{"x":4,"y":0,"z":4},{"x":0,"y":0,"z":4}]]},
  {"id":"uuid","name":"","worldPositions":[[{"x":4,"z":0},{"x":6,"z":0},{"x":6,"z":2.0},{"x":4,"z":2}]]},
  {"id":"broken","name":"","worldPositions":[]}],
 "Opening":[
  {"type":"Door","width":0.8,"height":1.4,"ypos":0.01,"worldPositions":[{"x":4,"y":0,"z":1}]},
  {"type":"Window","width":1,"height":1,"ypos":0.5,"worldPositions":[{"x":0,"y":0,"z":2}]}],
 "Furniture":[{"type":"three-seat-sofa","hostId":"100","position":{"x":1,"y":0,"z":1},"rotation":{"y":90},"scale":{"x":1,"z":1}}],
 "Devices":[{"did":"55","type":"air-conditioner","curType":2,"position":{"x":2,"y":1.5,"z":0.2},"rotation":{"y":0}},
  {"type":"curtain","position":{"x":0,"z":0}}]}],
 "settings":{"wallsHeight":2}}
"""#

private func samplePlan() throws -> FloorPlan {
    try #require(FloorPlan(try JSONDecoder().decode(JSONValue.self, from: Data(planJSON.utf8))))
}

@Test func floorPlanParsesAndSkipsBrokenRooms() throws {
    let plan = try samplePlan(), floor = plan.floors[0]
    #expect(floor.rooms.map(\.id) == ["100", "uuid"] && floor.name == "1 层" && plan.wallHeight == 2)
    #expect(floor.openings.map(\.isDoor) == [true, false] && floor.furniture.first?.rotation == 90)
    #expect(floor.devices.map(\.did) == ["55"] && floor.devices[0].elevation == 1.5 && floor.devices[0].variant == 2)
    #expect(floor.furniture[0].roomId == "100")
    #expect(try JSONDecoder().decode(FloorPlan.self, from: JSONEncoder().encode(plan)) == plan)
    #expect(FloorPlan(.null) == nil && FloorPlan(["floors": []]) == nil)
}

@Test func floorPlanSharesWallsAndCutsOpenings() throws {
    let floor = try samplePlan().floors[0]
    func length(_ a: FloorPlan.Point, _ b: FloorPlan.Point) -> Double { hypot(a.x - b.x, a.z - b.z) }
    // 周长 16 + 8，减去共用的 2。
    #expect(abs(floor.wallSegments.reduce(0) { $0 + length($1.from, $1.to) } - 22) < 0.001)
    let panels = floor.wallPanels(height: 2)
    let area = panels.filter { $0.kind == .wall }.reduce(0) { $0 + length($1.from, $1.to) * ($1.top - $1.bottom) }
    #expect(abs(area - (44 - 0.8 * 1.41 - 1)) < 0.001)
    // 右边的小房间：周长 8，其中共用墙上有一扇门。
    let small = floor.wallPanels(of: floor.rooms[1], height: 2).filter { $0.kind == .wall }
    #expect(abs(small.reduce(0) { $0 + length($1.from, $1.to) * ($1.top - $1.bottom) } - (16 - 0.8 * 1.41)) < 0.001)
    let glass = panels.filter { $0.kind == .glass }
    #expect(glass.count == 1 && glass[0].bottom == 0.5 && glass[0].top == 1.5)
}

@Test func floorPlanRoomContainsAndMeasuresConcaveShape() {
    func p(_ x: Double, _ z: Double) -> FloorPlan.Point { .init(x: x, z: z) }
    let room = FloorPlan.Room(id: "1", name: "", outline: [p(0, 0), p(10, 0), p(10, 1), p(1, 1), p(1, 10), p(0, 10)])
    #expect(room.contains(p(0.5, 5)) && !room.contains(p(5, 5)))
    #expect(abs(room.distanceToWall(from: p(0.5, 5)) - 0.5) < 1e-9)
}

@Test func floorPlanLinksRooms() throws {
    let home = try #require(Home(["id": "1", "uid": "2", "roomlist": [
        ["id": "100", "name": "客厅"], ["id": "101", "name": "主卧"], ["id": "102", "name": "次卧"], ["id": "103", "name": "次卧"]]], isShared: false))
    let rooms = try samplePlan().floors[0].rooms
    func link(_ r: FloorPlan.Room, _ chosen: String? = nil) -> String? { FloorPlan.linkedRoomId(for: r, in: home, chosen: chosen) }
    #expect(link(rooms[0]) == "100" && link(rooms[0], "101") == "101" && link(rooms[0], "") == nil)
    #expect(link(rooms[0], "已删除") == "100" && link(rooms[1]) == nil)
    #expect(link(.init(id: "x", name: "主卧", outline: [])) == "101")
    #expect(link(.init(id: "x", name: "次卧", outline: [])) == nil) // 重名时不猜测
}

@Test func floorPlanRequestHandlesMissingPlan() async throws {
    let cloud = FakeCloud(token: "ok")
    let home = try #require(Home(["id": 1, "uid": 2], isShared: true))
    let none = try await cloud.client { _, _ in (200, #"{"code":0,"result":null}"#) }.floorPlan(of: home)
    #expect(none == nil)
    let json = planJSON
    let some = try await cloud.client { _, _ in (200, #"{"code":0,"result":\#(json)}"#) }.floorPlan(of: home)
    #expect(some?.floors.count == 1)
}

/// 实测：贴着 +x 墙摆放的柜子朝向为 270，贴 -z 墙的为 0，即背面在自身 -z 一侧。
@Test func floorPlanItemsFaceAwayFromTheirBack() {
    func back(_ rotation: Double) -> FloorPlan.Point {
        let p = FloorPlan.place(.init(x: 0, z: -1), at: .init(x: 0, z: 0), rotation: rotation)
        return .init(x: p.x.rounded(), z: p.z.rounded())
    }
    #expect(back(0) == .init(x: 0, z: -1) && back(270) == .init(x: 1, z: 0))
    #expect(back(90) == .init(x: -1, z: 0) && back(180) == .init(x: 0, z: 1))
}
