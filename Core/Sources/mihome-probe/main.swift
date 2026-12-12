import AppKit
import Foundation
import MiHomeKit

let usage = """
用法：mihome-probe <命令>
  login                             显示二维码并等待米家 App 扫码
  report                            只读检查：家庭、设备、属性、场景、历史数据
  overview                          按应用界面模型列出设备和当前值
  renew                             测试静默续期
  poll [次数]                       每 10 秒读取一次，检查是否限流（默认 30 次）
  get <did> <siid> <piid>           读取一个属性
  set <did> <siid> <piid> <值>      写入一个属性（会真实控制设备）
  run-scene <场景ID>                执行一个场景（会真实控制设备）
  logout                            清除本机保存的凭据
"""

let store = KeychainCredentialStore(service: "MiHomeMac.probe")
let client = CloudClient(store: store)
let cacheDir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appending(path: "MiHomeMac/specs")
let specs = SpecStore(directory: cacheDir)

func login() async throws {
    let account = AccountService()
    let code = try await account.requestQRCode()
    let file = FileManager.default.temporaryDirectory.appending(path: "mihome-login-\(UUID().uuidString).png")
    try code.imageData.write(to: file)
    defer { try? FileManager.default.removeItem(at: file) }
    NSWorkspace.shared.open(file)
    print("二维码已在“预览”中打开，请在 5 分钟内用米家 App 扫码并确认。")
    try store.save(try await account.waitForScan(code))
    print("登录成功，凭据已存入钥匙串。")
}

func readable(_ device: Device, _ spec: DeviceSpec) -> [(PropertyID, String, DeviceSpec.Property)] {
    spec.services.filter { $0.name != "device-information" }.flatMap { s in
        (s.properties ?? []).filter(\.isReadable).map {
            (PropertyID(did: device.id, siid: s.iid, piid: $0.iid), "\(s.name).\($0.name)", $0)
        }
    }
}

func report() async throws {
    let homes = try await client.homes()
    let devices = try await client.devices(in: homes)
    var place: [String: String] = [:]
    for h in homes {
        print("家庭：\(h.name)\(h.isShared ? "（共享）" : "")，\(h.rooms.count) 个房间")
        for r in h.rooms { for d in r.deviceIds { place[d] = "\(h.name)/\(r.name)" } }
        for d in h.unassignedDeviceIds { place[d] = place[d] ?? "\(h.name)/未分配" }
        do {
            let scenes = try await client.scenes(in: h)
            print("  手动场景 \(scenes.count) 个：" + scenes.map { "\($0.name)[\($0.id)]" }.joined(separator: "、"))
        } catch { print("  场景读取失败：\(error.localizedDescription)") }
    }
    print("\n设备共 \(devices.count) 台，在线 \(devices.filter(\.isOnline).count) 台")
    let historyNames: Set = ["temperature", "relative-humidity", "pm2.5-density", "power-consumption", "electric-power"]
    for d in devices {
        print("\n● \(d.name) | \(d.model) | \(place[d.id] ?? "无家庭信息") | \(d.isOnline ? "在线" : "离线") | did=\(d.id)")
        do {
            guard let spec = try await specs.spec(for: d) else { print("  没有能力描述"); continue }
            let props = readable(d, spec)
            let writable = spec.services.flatMap { $0.properties ?? [] }.filter(\.isWritable).count
            let actions = spec.services.reduce(0) { $0 + ($1.actions?.count ?? 0) }
            print("  类别 \(spec.category)，可读 \(props.count)，可写 \(writable)，动作 \(actions)")
            let results = try await client.read(props.map(\.0))
            let byId = Dictionary(results.map { ($0.id, $0) }) { a, _ in a }
            let ok = results.filter { $0.code == 0 && $0.value != nil }.count
            print("  实际读到 \(ok)/\(props.count)")
            for (id, name, p) in props {
                guard let r = byId[id], r.code == 0, let v = r.value else { continue }
                print("    \(id.siid).\(id.piid) \(name) = \(v)\(p.isWritable ? " [可写]" : "")")
            }
            for (id, name, p) in props where historyNames.contains(p.name) {
                let key = "\(id.siid).\(id.piid)", from = Date.now.addingTimeInterval(-7 * 86400)
                let h = (try? await client.history(did: d.id, key: key, from: from, to: .now))?.count
                let s = (try? await client.statistics(did: d.id, key: key, granularity: "day", from: from, to: .now))?.count
                print("  历史 \(name)：记录 \(h.map(String.init) ?? "失败")，日统计 \(s.map(String.init) ?? "失败")")
            }
        } catch { print("  读取失败：\(error.localizedDescription)") }
    }
}

/// 统计可局域网直连的设备，只发握手包；令牌不打印。
func lan() async throws {
    let homes = try await client.homes()
    var seen = Set<String>(), found: [(name: String, model: String, ip: String, hasToken: Bool, shared: Bool)] = []
    for h in homes {
        let r = try await client.diagnosticCall("/v2/home/home_device_list", [
            "home_owner": .int(Int64(h.ownerId)!), "home_id": .int(Int64(h.id)!), "limit": 200, "start_did": "",
            "get_split_device": true, "support_smart_home": true, "get_third_device": true])
        for d in r["device_info"]?.arrayValue ?? [] {
            guard let id = d["did"]?.stringValue, seen.insert(id).inserted else { continue }
            found.append((d["name"]?.stringValue ?? "", d["model"]?.stringValue ?? "", d["localip"]?.stringValue ?? "",
                          (d["token"]?.stringValue?.count ?? 0) == 32, h.isShared))
        }
    }
    print("设备 \(found.count)，有 IP \(found.count { !$0.ip.isEmpty })，有令牌 \(found.count { $0.hasToken })")
    for d in found where !d.ip.isEmpty {
        print(d.name, d.model, "网段", d.ip.split(separator: ".").prefix(3).joined(separator: "."), d.hasToken ? "有令牌" : "无令牌",
              helloUDP(d.ip) ? "握手成功" : "无响应", separator: " | ")
    }
}

func helloUDP(_ ip: String) -> Bool {
    let fd = socket(AF_INET, SOCK_DGRAM, 0); defer { close(fd) }
    var tv = timeval(tv_sec: 1, tv_usec: 0)
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    var a = sockaddr_in(); a.sin_family = sa_family_t(AF_INET); a.sin_port = UInt16(54321).bigEndian
    guard inet_pton(AF_INET, ip, &a.sin_addr) == 1 else { return false }
    let hello: [UInt8] = [0x21, 0x31, 0, 0x20] + Array(repeating: 0xff, count: 28)
    for _ in 0..<2 {
        _ = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            sendto(fd, hello, 32, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        var buf = [UInt8](repeating: 0, count: 64)
        if recv(fd, &buf, 64, 0) == 32 { return true }
    }
    return false
}

func poll(_ rounds: Int) async throws {
    let snapshot = try await HomeSnapshot.fetchStructure(client: client, specs: specs)
    let ids = Array(Set(snapshot.profiles.values.flatMap(\.controls).filter { $0.isReadable && !$0.isAdvanced }.map(\.id)))
    var failures = 0
    for n in 1...max(1, rounds) {
        let start = ContinuousClock.now
        do {
            let r = try await client.read(ids)
            print("第 \(n) 次：\(r.filter { $0.code == 0 }.count)/\(ids.count)，耗时 \(ContinuousClock.now - start)")
        } catch { failures += 1; print("第 \(n) 次失败：\(error.localizedDescription)") }
        if n < rounds { try await Task.sleep(for: .seconds(10)) }
    }
    print("完成，失败 \(failures) 次")
}

/// 按应用的界面模型列出设备，核对控制项与名称。
func overview() async throws {
    let snapshot = try await HomeSnapshot.fetchStructure(client: client, specs: specs)
    let ids = Array(Set(snapshot.profiles.values.flatMap(\.controls).filter(\.isReadable).map(\.id)))
    let values = Dictionary(try await client.read(ids).compactMap { r in r.code == 0 ? r.value.map { (r.id, $0) } : nil }) { $1 }
    for d in snapshot.devices {
        guard let p = snapshot.profiles[d.id] else { print("● \(d.name)：无描述"); continue }
        print("● \(d.name) | \(snapshot.roomName(of: d.id) ?? "-") | \(p.category)\(d.isOnline ? "" : " 离线")\(p.isStateless ? " 无状态" : "") | 电源 \(p.power.map { values[$0]?.description ?? "未知" } ?? "无")")
        func line(_ t: String, _ c: [DeviceControl]) {
            if !c.isEmpty { print("    \(t)：" + c.map { "\($0.title)=\($0.text(for: values[$0.id]))" }.joined(separator: "，")) }
        }
        line("控制", p.main); line("读数", p.readings)
        if !p.actions.isEmpty { print("    动作：" + p.actions.map(\.title).joined(separator: "，")) }
    }
}

func parseValue(_ s: String) -> JSONValue {
    (try? JSONDecoder().decode(JSONValue.self, from: Data(s.utf8))) ?? .string(s)
}

setvbuf(stdout, nil, _IOLBF, 0)
let args = Array(CommandLine.arguments.dropFirst())
do {
    switch args.first {
    case "login": try await login()
    case "report": try await report()
    case "overview": try await overview()
    case "renew":
        let c = try await client.renewSession()
        print("续期成功，距首次登录 \(Int(Date.now.timeIntervalSince(c.loggedInAt) / 3600)) 小时")
    case "poll": try await poll(args.dropFirst().first.flatMap { Int($0) } ?? 30)
    case "set" where args.count == 5:
        guard let s = Int(args[2]), let p = Int(args[3]) else { print(usage); exit(2) }
        let id = PropertyID(did: args[1], siid: s, piid: p)
        _ = try await client.write(id, value: parseValue(args[4]))
        try await Task.sleep(for: .seconds(1))
        print("写入完成，回读：\(try await client.read([id]).first?.value?.description ?? "无")")
    case "get" where args.count == 4:
        guard let s = Int(args[2]), let p = Int(args[3]) else { print(usage); exit(2) }
        print(try await client.read([PropertyID(did: args[1], siid: s, piid: p)]).first?.value?.description ?? "无")
    case "run-scene" where args.count == 2:
        for h in try await client.homes() {
            if let s = try await client.scenes(in: h).first(where: { $0.id == args[1] }) {
                try await client.run(s); print("已执行：\(s.name)"); exit(0)
            }
        }
        print("找不到该场景"); exit(1)
    case "lan": try await lan()
    case "logout": try store.clear(); print("已清除凭据")
    default: print(usage); exit(args.isEmpty ? 0 : 2)
    }
} catch {
    print("失败：\(error.localizedDescription)")
    exit(1)
}
