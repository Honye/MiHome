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
  {"id":"1","type":"Door","width":0.8,"height":1.4,"ypos":0.01,"hosts":["100","uuid"],"worldPositions":[{"x":4,"y":0,"z":1}]},
  {"id":"2","type":"Window","width":1,"height":1,"ypos":0.5,"hosts":["100"],"worldPositions":[{"x":0,"y":0,"z":2}]}],
 "Furniture":[{"id":"sofa","type":"three-seat-sofa","hostId":"100","position":{"x":1,"y":0,"z":1},"rotation":{"y":90},"scale":{"x":1,"z":1},"extra":"keep"}],
 "Devices":[{"did":"55","type":"air-conditioner","curType":2,"position":{"x":2,"y":1.5,"z":0.2},"rotation":{"y":0}},
  {"type":"curtain","position":{"x":0,"z":0}},
  {"did":"c1","type":"curtain","curType":3,"position":{"x":0,"y":0,"z":2},"rotation":{"y":90}}]}],
 "lights":[{"floorId":"f","roomLights":[{"id":"100","lights":[{"x":2,"y":0,"z":2,"size":2}]}]}],
 "settings":{"wallsHeight":2}}
"""#

private func samplePlan() throws -> FloorPlan {
    try #require(FloorPlan(try JSONDecoder().decode(JSONValue.self, from: Data(planJSON.utf8))))
}

@Test func floorPlanParsesAndSkipsBrokenRooms() throws {
    let plan = try samplePlan(), floor = plan.floors[0]
    #expect(floor.rooms.map(\.id) == ["100", "uuid"] && floor.name == "1 层" && plan.wallHeight == 2)
    #expect(floor.openings.map(\.isDoor) == [true, false] && floor.furniture.first?.rotation == 90)
    #expect(floor.devices.map(\.did) == ["55", "c1"] && floor.devices[0].elevation == 1.5 && floor.devices[0].variant == 2)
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

// MARK: 户型编辑

@Test func floorPlanDraftKeepsUntouchedData() throws {
    let plan = try samplePlan()
    let draft = FloorPlanDraft(plan)
    #expect(draft.raw == plan.raw && draft.plan == plan)
}

@Test func floorPlanDraftEditsFurniture() throws {
    var draft = FloorPlanDraft(try samplePlan())
    draft.moveFurniture("sofa", to: .init(x: 5, z: 1))
    draft.rotateFurniture("sofa", to: -90)
    var sofa = try #require(draft.plan?.floors[0].furniture.first)
    #expect(sofa.center == .init(x: 5, z: 1) && sofa.rotation == 270 && sofa.roomId == "uuid")
    // 未修改的字段原样保留。
    let raw = try #require(draft.raw["floors"]?.arrayValue?[0]["Furniture"]?.arrayValue?[0])
    #expect(raw["extra"] == "keep" && raw["scale"] == ["x": 1, "z": 1])

    let id = draft.addFurniture(type: "toilet", name: "马桶", at: .init(x: 2, z: 3), rotation: 180, floor: "f")
    sofa = try #require(draft.plan?.floors[0].furniture.first { $0.id == id })
    #expect(sofa.type == "toilet" && sofa.roomId == "100" && sofa.rotation == 180)
    draft.deleteFurniture("sofa")
    #expect(draft.plan?.floors[0].furniture.map(\.id) == [id])
}

@Test func floorPlanDraftMovesDevicesAndOpenings() throws {
    var draft = FloorPlanDraft(try samplePlan())
    draft.moveDevice("55", to: .init(x: 5, z: 1.5))
    let ac = try #require(draft.plan?.floors[0].devices.first)
    #expect(ac.center == .init(x: 5, z: 1.5) && ac.elevation == 1.5)
    #expect(draft.raw["floors"]?.arrayValue?[0]["Devices"]?.arrayValue?[0]["hostId"] == "uuid")

    // 窗户贴到最近的墙上，只属于客厅；门在两间之间的墙上，属于两侧。
    draft.moveOpening("2", to: .init(x: 2, z: -0.3))
    draft.setOpeningWidth("2", 1.5)
    var window = try #require(draft.plan?.floors[0].openings.first { $0.id == "2" })
    #expect(window.center == .init(x: 2, z: 0) && window.hosts == ["100"] && window.width == 1.5)
    // 窗帘跟着窗户移动。
    #expect(draft.plan?.floors[0].devices.first { $0.did == "c1" }?.center == .init(x: 2, z: 0))
    draft.moveOpening("2", to: .init(x: 4.1, z: 1.5))
    window = try #require(draft.plan?.floors[0].openings.first { $0.id == "2" })
    // 这段墙长 2，宽 1.5 的窗两端各留 10 厘米，中心最多到 z = 1.15。
    #expect(window.center.x == 4 && abs(window.center.z - 1.15) < 1e-9 && Set(window.hosts) == ["100", "uuid"])

    let added = draft.addOpening(isDoor: true, at: .init(x: 5, z: 2.2), floor: "f")
    let id = try #require(added)
    let door = try #require(draft.plan?.floors[0].openings.first { $0.id == id })
    #expect(id == "3" && door.isDoor && door.center == .init(x: 5, z: 2) && door.hosts == ["uuid"])
    // 门窗高度与米家 App 新建的一致。
    #expect(door.height == 1.4 && door.sill == 0.01 && door.width == 0.8)
    let addedWindow = draft.addOpening(isDoor: false, at: .init(x: 2, z: 4.2), floor: "f")
    let windowId = try #require(addedWindow)
    let newWindow = try #require(draft.plan?.floors[0].openings.first { $0.id == windowId })
    #expect(newWindow.height == 1.35 && newWindow.sill == 0.35 && newWindow.width == 1.2)
    draft.deleteOpening(windowId)
    draft.deleteOpening("1")
    #expect(draft.plan?.floors[0].openings.map(\.id) == ["2", "3"])
}

@Test func floorPlanDraftMovesSharedCorners() throws {
    var draft = FloorPlanDraft(try samplePlan())
    draft.moveCorner(at: .init(x: 4, z: 4), to: .init(x: 5, z: 4), floor: "f")
    let floor = try #require(draft.plan?.floors[0])
    #expect(floor.rooms[0].outline.contains(.init(x: 5, z: 4)) && !floor.rooms[0].outline.contains(.init(x: 4, z: 4)))
    // 只移动这一处墙角，另一间房不受影响。
    #expect(floor.rooms[1].outline == [.init(x: 4, z: 0), .init(x: 6, z: 0), .init(x: 6, z: 2), .init(x: 4, z: 2)])

    // 两间房共用的墙角一起移动，门跟着墙移动后仍在墙上。
    draft.moveCorner(at: .init(x: 4, z: 0), to: .init(x: 4, z: -1), floor: "f")
    let moved = try #require(draft.plan?.floors[0])
    #expect(moved.rooms.allSatisfy { $0.outline.contains(.init(x: 4, z: -1)) })
    let door = try #require(moved.openings.first { $0.id == "1" })
    #expect(try #require(moved.nearestWallPoint(to: door.center)).distance < 0.01)
    // 吸顶灯随客厅范围缩放：x 方向 4 → 5，z 方向 4 → 5；大小按两次中较小的缩放，仍为 2。
    let light = try #require(draft.raw["lights"]?.arrayValue?[0]["roomLights"]?.arrayValue?[0]["lights"]?.arrayValue?[0])
    #expect(light["x"]?.doubleValue == 2.5 && light["z"]?.doubleValue == 1.5 && light["size"]?.doubleValue == 2)
}

@Test func floorPlanFurnitureCoversItsFootprint() throws {
    let sofa = try #require(try samplePlan().floors[0].furniture.first)
    // 三座沙发宽 2.16、深 0.9，转了 90°，长边沿 z。
    #expect(sofa.covers(.init(x: 1, z: 2)) && !sofa.covers(.init(x: 2, z: 1)))
}

@Test func floorPlanSaveUsesSaveEndpoint() async throws {
    let cloud = FakeCloud(token: "ok")
    let home = try #require(Home(["id": 1, "uid": 2], isShared: true))
    try await cloud.client { _, _ in (200, #"{"code":0,"result":{}}"#) }.saveFloorPlan(try samplePlan().raw, of: home)
    #expect(cloud.requests == ["/app/3dhome/save_user_floorplan_data"])
}

@Test func jsonEquivalenceIgnoresNumberForm() {
    #expect(JSONValue.object(["x": .int(-2), "a": [.double(1.5)]]).isEquivalent(to: ["x": .double(-2), "a": [.double(1.5)]]))
    #expect(!JSONValue.object(["x": .int(-2)]).isEquivalent(to: ["x": .double(-1.999)]))
    #expect(!JSONValue.object(["x": 1]).isEquivalent(to: ["x": 1, "y": 2]))
}

@Test func floorPlanSaveCheckIgnoresServerComputedLights() throws {
    let plan = try samplePlan()
    var submitted = FloorPlanDraft(plan)
    submitted.deleteRoom("uuid")
    guard case .object(var saved) = submitted.raw else { Issue.record("户型应为对象"); return }
    // 服务器按新的房间重新计算了灯位。
    saved["lights"] = []
    #expect(try #require(FloorPlan(.object(saved))).matches(submitted: submitted.raw))
    // 其他内容不同仍算没有保存。
    #expect(!plan.matches(submitted: submitted.raw))
}

@Test func floorPlanDraftAddsLinksAndDeletesRooms() throws {
    var draft = FloorPlanDraft(try samplePlan())
    let id = draft.addRoom(at: .init(x: 7.5, z: 1), width: 3, depth: 2, floor: "f")
    var floor = try #require(draft.plan?.floors[0])
    let added = try #require(floor.rooms.first { $0.id == id })
    #expect(added.name == "" && added.contains(.init(x: 7, z: 1)) && !added.contains(.init(x: 5, z: 1)))

    // 对应到米家房间后，引用这间房的家具、门窗和灯位一起改。
    draft.linkRoom("100", to: "200", name: "主卧")
    floor = try #require(draft.plan?.floors[0])
    #expect(floor.rooms.map(\.id).contains("200") && floor.rooms.first { $0.id == "200" }?.name == "主卧")
    #expect(floor.furniture[0].roomId == "200" && Set(floor.openings.first { $0.id == "1" }!.hosts) == ["200", "uuid"])
    #expect(draft.raw["lights"]?.arrayValue?[0]["roomLights"]?.arrayValue?[0]["id"] == "200")
    // 已被占用的 ID 不能再用。
    draft.linkRoom("uuid", to: "200", name: "x")
    #expect(draft.plan?.floors[0].rooms.contains { $0.id == "uuid" } == true)

    // 删除房间后，只属于它的窗户一并删除，两间共用墙上的门保留。
    draft.deleteRoom("uuid")
    floor = try #require(draft.plan?.floors[0])
    #expect(!floor.rooms.contains { $0.id == "uuid" } && floor.openings.map(\.id) == ["1", "2"])
}

@Test func floorPlanDraftMirrorsFloor() throws {
    func area(_ r: FloorPlan.Room) -> Double { r.edges.reduce(0) { $0 + $1.0.x * $1.1.z - $1.1.x * $1.0.z } }
    func turn(_ a: Double) -> Double { (a.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360) }
    var start = FloorPlanDraft(try samplePlan())
    let sofa = start.addFurniture(type: "four-seat-sofa-left", name: "四座沙发", at: .init(x: 2, z: 2), rotation: 30, floor: start.plan!.floors[0].id)
    let before = try #require(start.plan?.floors[0])
    for axis in [FloorPlanDraft.MirrorAxis.x, .z] {
        func flip(_ p: FloorPlan.Point) -> FloorPlan.Point { axis == .x ? .init(x: 6 - p.x, z: p.z) : .init(x: p.x, z: 6 - p.z) }
        var draft = start
        draft.mirrorFloor(before.id, axis: axis, around: 3)
        let after = try #require(draft.plan?.floors[0])
        for (a, b) in zip(before.rooms, after.rooms) {
            #expect(b.outline == a.outline.reversed().map(flip))
            #expect(abs(area(a) - area(b)) < 1e-6)
        }
        // 门窗仍在墙上，家具和设备的正面跟着翻转，仍在原来的房间里。
        #expect(after.openings.map(\.center) == before.openings.map { flip($0.center) })
        #expect(after.openings.allSatisfy { after.wallSegment(at: $0.center) != nil })
        for (a, b) in zip(before.furniture, after.furniture) {
            #expect(b.center == flip(a.center) && b.rotation == turn(axis == .x ? -a.rotation : 180 - a.rotation) && b.roomId == a.roomId)
            let front = FloorPlan.place(.init(x: 0, z: 1), at: a.center, rotation: a.rotation)
            #expect(FloorPlan.place(.init(x: 0, z: 1), at: b.center, rotation: b.rotation).distance(to: flip(front)) < 1e-6)
        }
        #expect(after.devices.map(\.center) == before.devices.map { flip($0.center) })
        #expect(after.devices.map(\.elevation) == before.devices.map(\.elevation))
        #expect(after.furniture.first { $0.id == sofa }?.type == "four-seat-sofa-right")

        draft.mirrorFloor(before.id, axis: axis, around: 3)
        #expect(draft.plan?.floors[0].furniture == before.furniture && draft.plan?.floors[0].openings == before.openings)
        #expect(draft.plan?.floors[0].rooms == before.rooms)
    }
    // 其他楼层不受影响。
    guard case .object(var raw) = start.raw, case .array(var floors) = raw["floors"] ?? .null, case .object(var upper) = floors[0] else {
        Issue.record("户型应为对象"); return
    }
    upper["id"] = "g"
    floors.append(.object(upper))
    raw["floors"] = .array(floors)
    var both = FloorPlanDraft(try #require(FloorPlan(.object(raw))))
    both.mirrorFloor("g", axis: .x, around: 3)
    let result = try #require(both.plan?.floors)
    #expect(result[0] == before && result[1].rooms != before.rooms)
}

@Test func floorPlanDraftEditsZones() throws {
    let plan = try samplePlan(), floor = plan.floors[0]
    var draft = FloorPlanDraft(plan)
    func box() -> [Double] { draft.zones.first.map { [$0.minX, $0.maxX, $0.minZ, $0.maxZ] } ?? [] }

    // 往任意方向拖都可以；离墙近的边贴到墙上（x = 0），其余对齐到 5 厘米。
    let tiny = draft.addZone(id: "tiny", from: .init(x: 1, z: 1), to: .init(x: 1.2, z: 3), floor: floor.id)
    let added = draft.addZone(id: "z", from: .init(x: 2.02, z: 3.01), to: .init(x: 0.12, z: 1.03), floor: floor.id)
    #expect(!tiny && added)
    #expect(box() == [0, 2, 1.05, 3])

    // 右边贴到 x = 4 的墙上，大小不变。
    draft.moveZone("z", by: 1.9, -0.5)
    #expect(box() == [2, 4, 0.55, 2.5])
    draft.resizeZone("z", .maxZ, to: .init(x: 3, z: 3.31))
    #expect(box() == [2, 4, 0.55, 3.3])
    // 拖过对边时停在最短边长。
    draft.resizeZone("z", .minX, to: .init(x: 9, z: 2))
    #expect(box() == [3.7, 4, 0.55, 3.3])

    draft.linkZone("z", to: "101")
    #expect(try JSONDecoder().decode([FloorPlan.Zone].self, from: JSONEncoder().encode(draft.zones)) == draft.zones)
    // 区域不进入米家的数据，也不产生墙。
    #expect(draft.raw == plan.raw && draft.plan == plan && draft != FloorPlanDraft(plan))

    draft.mirrorFloor(floor.id, axis: .x, around: 3)
    #expect(box() == [2, 2.3, 0.55, 3.3] && draft.zones[0].roomId == "101")
    draft.mirrorFloor(floor.id, axis: .z, around: 2)
    #expect(box() == [2, 2.3, 0.7, 3.45])

    // 重叠时取小的。
    draft.addZone(id: "big", from: .init(x: 1, z: 0.5), to: .init(x: 3, z: 3.5), floor: floor.id)
    #expect(draft.zones.zone(at: .init(x: 2.1, z: 1))?.id == "z" && draft.zones.zone(at: .init(x: 1.5, z: 1))?.id == "big")
    draft.deleteZone("z")
    #expect(draft.zones.map(\.id) == ["big"] && draft.zones.zone(at: .init(x: 5, z: 5)) == nil)
    #expect(zip(draft.zones[0].area.edges, FloorPlan.Zone.Edge.allCases).allSatisfy { e, edge in
        switch edge {
        case .minX, .maxX: e.0.x == e.1.x
        case .minZ, .maxZ: e.0.z == e.1.z
        }
    })
}

@Test func floorPlanDraftEditsPartitions() throws {
    let plan = try samplePlan(), floor = plan.floors[0]
    var draft = FloorPlanDraft(plan)
    func p(_ x: Double, _ z: Double) -> FloorPlan.Point { .init(x: x, z: z) }
    func ends(_ id: String = "a") -> [FloorPlan.Point] { draft.partitions.first { $0.id == id }.map { [$0.from, $0.to] } ?? [] }

    // 太短，或整段落在房间的墙上（包括跨过墙的交接处）时不添加。
    let tiny = draft.addPartition(id: "tiny", from: p(1, 1), to: p(1.2, 1), floor: floor.id)
    let onWall = draft.addPartition(id: "dup", from: p(4, 0.5), to: p(4.05, 3.5), floor: floor.id)
    #expect(!tiny && !onWall && draft.partitions.isEmpty)

    // 起点贴到 x = 0 的墙上，终点拉直并对齐到 5 厘米。
    let added = draft.addPartition(id: "a", from: p(0.1, 3), to: p(2.02, 3.08), floor: floor.id)
    #expect(added && ends() == [p(0, 3), p(2, 3)])
    // 接着上一段的端点画，拼成折线。
    draft.addPartition(id: "b", from: p(2.06, 2.95), to: p(2.97, 1.48), floor: floor.id)
    #expect(ends("b") == [p(2, 3), p(2.95, 1.5)])
    draft.deletePartition("b")

    // 拖端点：靠近墙角时贴上去；太短时不变；拉直后停在墙上。
    draft.resizePartition("a", .to, to: p(3.95, 3.9))
    #expect(ends() == [p(0, 3), p(4, 4)])
    draft.resizePartition("a", .to, to: p(0.2, 3))
    #expect(ends() == [p(0, 3), p(4, 4)])
    draft.resizePartition("a", .to, to: p(3.93, 3.1))
    #expect(ends() == [p(0, 3), p(4, 3)])
    draft.resizePartition("a", .to, to: p(2, 3))

    // 平移时长度不变，端点对齐到墙；移到与墙重合处时不动。
    draft.movePartition("a", by: 1.92, -0.98)
    #expect(ends() == [p(2, 2), p(4, 2)])
    draft.movePartition("a", by: 0, 2)
    #expect(ends() == [p(2, 2), p(4, 2)])
    draft.movePartition("a", by: -1.02, 0.52)
    #expect(ends() == [p(1, 2.5), p(3, 2.5)])

    // 区域的边可以贴到墙段上。
    draft.addZone(id: "z", from: p(1.5, 1), to: p(2.5, 2.42), floor: floor.id)
    #expect(draft.zones[0].maxZ == 2.5)

    // 不进入米家的数据，也不参与门窗的吸附。
    #expect(draft.raw == plan.raw && draft.plan == plan && draft != FloorPlanDraft(plan))
    #expect(draft.plan?.floors[0].wallSegments.count == floor.wallSegments.count)
    #expect(try JSONDecoder().decode([FloorPlan.Partition].self, from: JSONEncoder().encode(draft.partitions)) == draft.partitions)

    draft.mirrorFloor(floor.id, axis: .x, around: 3)
    #expect(ends() == [p(5, 2.5), p(3, 2.5)])
    draft.mirrorFloor(floor.id, axis: .z, around: 2)
    #expect(ends() == [p(5, 1.5), p(3, 1.5)])
    draft.deletePartition("a")
    #expect(draft.partitions.isEmpty)
}

@Test func floorPlanDraftMovesWholeWalls() throws {
    var draft = FloorPlanDraft(try samplePlan())
    // 客厅的左墙向左移 1 米。
    draft.moveWall(from: .init(x: 0, z: 0), to: .init(x: 0, z: 4), by: -1, 0, floor: "f")
    let room = try #require(draft.plan?.floors[0].rooms.first { $0.id == "100" })
    #expect(room.outline == [.init(x: -1, z: 0), .init(x: 4, z: 0), .init(x: 4, z: 4), .init(x: -1, z: 4)])
    // 窗户在这面墙上，跟着移动；窗帘跟着窗户。
    #expect(draft.plan?.floors[0].openings.first { $0.id == "2" }?.center == .init(x: -1, z: 2))
    #expect(draft.plan?.floors[0].devices.first { $0.did == "c1" }?.center == .init(x: -1, z: 2))

    // 上墙与右边房间只共用一个墙角：右边房间不变形。
    draft.moveWall(from: .init(x: -1, z: 0), to: .init(x: 4, z: 0), by: 0, -1, floor: "f")
    let floor = try #require(draft.plan?.floors[0])
    #expect(floor.rooms[0].outline.first == .init(x: -1, z: -1) && floor.rooms[0].outline[1] == .init(x: 4, z: -1))
    #expect(floor.rooms[1].outline == [.init(x: 4, z: 0), .init(x: 6, z: 0), .init(x: 6, z: 2), .init(x: 4, z: 2)])
}

@Test func floorPlanDraftPlacesAndRemovesDevices() throws {
    var draft = FloorPlanDraft(try samplePlan())
    // 窗帘落到最近的窗户正中；不支持的种类和已摆放的设备不做修改。
    let added = [
        draft.addDevice(did: "c2", type: "curtain", name: "纱帘", at: .init(x: 1, z: 2.5), floor: "f"),
        draft.addDevice(did: "x", type: "light", name: "灯", at: .init(x: 1, z: 1), floor: "f"),
        draft.addDevice(did: "55", type: "air-conditioner", name: "空调", at: .init(x: 1, z: 1), floor: "f"),
        draft.addDevice(did: "f1", type: "fan", name: "风扇", at: .init(x: 5, z: 1), floor: "f"),
    ]
    #expect(added == [true, false, false, true])
    let floor = try #require(draft.plan?.floors[0])
    let curtain = try #require(floor.devices.first { $0.did == "c2" })
    #expect(curtain.center == .init(x: 0, z: 2) && curtain.variant == 3 && curtain.elevation == 0)
    #expect(draft.raw["floors"]?.arrayValue?[0]["Devices"]?.arrayValue?.last?["hostId"]?.stringValue == "uuid")
    draft.removeDevice("c2")
    #expect(draft.plan?.floors[0].devices.map(\.did) == ["55", "c1", "f1"])
}

@Test func floorPlanDraftResizesOpeningsFromOneEnd() throws {
    var draft = FloorPlanDraft(try samplePlan())
    // 窗户在 x = 0 的墙上，中心 z = 2、宽 1：拖动 z = 2.5 的一端到 z = 3，另一端 z = 1.5 不动。
    draft.resizeOpening("2", keeping: .init(x: 0, z: 1.5), dragTo: .init(x: 0.2, z: 3))
    let window = try #require(draft.plan?.floors[0].openings.first { $0.id == "2" })
    #expect(window.width == 1.5 && window.center == .init(x: 0, z: 2.25))
    // 窗帘跟着窗户。
    #expect(draft.plan?.floors[0].devices.first { $0.did == "c1" }?.center == .init(x: 0, z: 2.25))
}

@Test func floorPlanDraftMovesOneRoomsWall() throws {
    var draft = FloorPlanDraft(try samplePlan())
    // 只移动右边房间的左墙（与客厅共用的一段），客厅不变。
    draft.moveWall(from: .init(x: 4, z: 2), to: .init(x: 4, z: 0), by: -1, 0, room: "uuid", floor: "f")
    let floor = try #require(draft.plan?.floors[0])
    #expect(floor.rooms[1].outline == [.init(x: 3, z: 0), .init(x: 6, z: 0), .init(x: 6, z: 2), .init(x: 3, z: 2)])
    #expect(floor.rooms[0].outline == [.init(x: 0, z: 0), .init(x: 4, z: 0), .init(x: 4, z: 4), .init(x: 0, z: 4)])
}

@Test func floorPlanDraftKeepsOpeningsWithinOneWall() throws {
    var draft = FloorPlanDraft(try samplePlan())
    // 窗宽 1，拖到墙角外：停在左墙内，离墙角留出余量，不拐到上墙。
    draft.moveOpening("2", to: .init(x: -0.5, z: 3.9))
    var window = try #require(draft.plan?.floors[0].openings.first { $0.id == "2" })
    #expect(window.center.x == 0 && abs(window.center.z - (4 - 0.1 - 0.5)) < 1e-9 && window.width == 1)
    // 沿墙拖过墙角也留在原来的墙上。
    draft.moveOpening("2", to: .init(x: 0.1, z: 4.6))
    #expect(draft.plan?.floors[0].openings.first { $0.id == "2" }?.center.x == 0)
    // 客厅右墙在 z = 2 处被右边房间的墙角分开：门不跨过交接处。
    draft.moveOpening("1", to: .init(x: 4, z: 2.4))
    let door = try #require(draft.plan?.floors[0].openings.first { $0.id == "1" })
    #expect(door.center.x == 4 && abs(door.center.z - (2 + 0.1 + 0.4)) < 1e-9)
    // 拉伸不超出这段墙。
    draft.resizeOpening("2", keeping: .init(x: 0, z: 3.9), dragTo: .init(x: 0, z: -3))
    window = try #require(draft.plan?.floors[0].openings.first { $0.id == "2" })
    #expect(abs(window.width - 3.8) < 1e-9 && abs(window.center.z - 2) < 1e-9)
}
