import AppKit
import MiHomeKit
import Network
import Observation
import WidgetKit

/// 主应用的唯一状态来源：登录、同步、乐观更新与刷新节奏。
@MainActor @Observable
final class HomeStore {
    enum Session: Equatable { case loading, signedOut(expired: Bool), signedIn }

    private(set) var session: Session = .loading
    private(set) var snapshot = HomeSnapshot()
    private(set) var values: [PropertyID: JSONValue] = [:]
    /// 最近一次读取失败的属性（离线或无权限）。
    private(set) var unreadable: Set<PropertyID> = []
    private(set) var busy: Set<PropertyID> = []
    /// 正在执行动作（如窗帘、扫地机）的设备。
    private(set) var performing: Set<String> = []
    @ObservationIgnored private let pathMonitor = NWPathMonitor()
    @ObservationIgnored private var isNetworkUp = true
    private(set) var errors: [String: String] = [:]
    private(set) var valuesUpdatedAt: Date?
    /// 显示的是缓存或较早的状态：启动后尚未刷新，或连续刷新失败。
    private(set) var isStale = true
    private(set) var syncError: String?
    private(set) var runningScene: String?
    private(set) var isSyncing = false

    private(set) var qrImage: NSImage?
    private(set) var loginError: String?

    var favorites: [String] { didSet { Shared.favorites = favorites; WidgetCenter.shared.reloadAllTimelines() } }
    var offersFavoritesOnly = Shared.offersFavoritesOnly { didSet { Shared.offersFavoritesOnly = offersFavoritesOnly } }
    /// 菜单栏摘要里显示的读数，格式 did/siid/piid。
    var summaryKeys: [String] { didSet { UserDefaults.standard.set(summaryKeys, forKey: "summary") } }
    var homeId: String? { didSet { UserDefaults.standard.set(homeId, forKey: "home") } }

    var menuBarKey: String? { didSet { UserDefaults.standard.set(menuBarKey, forKey: "menuBar") } }
    private(set) var presets: [DevicePreset] = Shared.presets()
    private(set) var runningPreset: UUID?
    /// 最近成功执行的场景或预设，几秒后清除。
    private(set) var lastCompleted: String?

    let alerts = Alerts()
    let history: HistoryStore?
    private(set) var historyError: String?
    /// 有云端每小时数据的属性。
    private(set) var cloudHistory: Set<PropertyID> = []
    /// 云端历史取回后递增，供图表刷新。
    private(set) var historyRevision = 0
    @ObservationIgnored private var cloudHistoryFetchedAt: [PropertyID: Date] = [:]
    private var lastSample = Date.distantPast
    private var valuesSavedAt = Date.distantPast
    private var onlineCheckedAt = Date.distantPast
    /// 菜单栏应用需要持续刷新，避免被系统的 App Nap 暂停；不阻止 Mac 睡眠。
    private let activity = ProcessInfo.processInfo.beginActivity(
        options: .userInitiatedAllowingIdleSystemSleep, reason: "刷新米家设备状态")

    /// 各家庭的 3D 户型；没有创建户型的家庭不在其中。
    private(set) var floorPlans: [String: FloorPlan] = Shared.floorPlans()
    /// 手动选择的房间对应关系，键为"家庭 ID/户型房间 ID"，值为米家房间 ID，空字符串表示不关联。
    private(set) var roomLinks: [String: String] = UserDefaults.standard.dictionary(forKey: "roomLinks") as? [String: String] ?? [:] {
        didSet { UserDefaults.standard.set(roomLinks, forKey: "roomLinks") }
    }
    /// 各家庭户型中的无墙区域，键为家庭 ID。米家没有区域，只存在本机；重新读取不到，退出登录后也保留。
    private(set) var zones: [String: [FloorPlan.Zone]] = UserDefaults.standard.data(forKey: "floorPlanZones")
        .flatMap { try? JSONDecoder().decode([String: [FloorPlan.Zone]].self, from: $0) } ?? [:] {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(zones), forKey: "floorPlanZones") }
    }
    /// 各家庭户型中不围成房间的墙段，与区域一样只存在本机。
    private(set) var partitions: [String: [FloorPlan.Partition]] = UserDefaults.standard.data(forKey: "floorPlanPartitions")
        .flatMap { try? JSONDecoder().decode([String: [FloorPlan.Partition]].self, from: $0) } ?? [:] {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(partitions), forKey: "floorPlanPartitions") }
    }
    @ObservationIgnored private var floorPlanFetchedAt: [String: Date] = [:]

    private var loop: Task<Void, Never>?
    private var loginTask: Task<Void, Never>?
    private var writeGeneration: [PropertyID: Int] = [:]
    private var structureSyncedAt = Date.distantPast

    init() {
        let d = UserDefaults.standard
        // 早期版本把收藏存在主应用自己的设置里，迁移到共享位置。
        if let old = d.stringArray(forKey: "favorites") {
            if Shared.favorites.isEmpty { Shared.favorites = old }
            d.removeObject(forKey: "favorites")
        }
        favorites = Shared.favorites
        summaryKeys = d.stringArray(forKey: "summary") ?? []
        homeId = d.string(forKey: "home")
        menuBarKey = d.string(forKey: "menuBar")
        do { history = try HistoryStore(url: Shared.container.appending(path: "history.sqlite")) }
        catch { history = nil; historyError = error.localizedDescription }
        snapshot = Shared.snapshot()
        values = snapshot.values
        valuesUpdatedAt = snapshot.updatedAt
        do {
            if try Shared.store.load() != nil { session = .signedIn; startLoop() }
            else { session = .signedOut(expired: false) }
        } catch {
            session = .signedOut(expired: false)
            loginError = error.localizedDescription
        }
        observeSystem()
    }

    // MARK: 登录

    func beginLogin() {
        loginTask?.cancel()
        loginError = nil
        qrImage = nil
        loginTask = Task {
            do {
                let account = AccountService()
                let code = try await account.requestQRCode()
                qrImage = NSImage(data: code.imageData)
                let credentials = try await account.waitForScan(code)
                try Task.checkCancellation()
                try Shared.store.save(credentials)
                qrImage = nil
                session = .signedIn
                structureSyncedAt = .distantPast
                startLoop()
            } catch is CancellationError {
            } catch let error as URLError where error.code == .cancelled {
            } catch {
                qrImage = nil
                loginError = error.localizedDescription
            }
        }
    }

    func cancelLogin() { loginTask?.cancel() }

    func signOut() {
        loop?.cancel()
        do { try Shared.store.clear() } catch { syncError = error.localizedDescription; return }
        try? FileManager.default.removeItem(at: Shared.snapshotURL)
        try? FileManager.default.removeItem(at: Shared.presetsURL)
        try? FileManager.default.removeItem(at: Shared.floorPlansURL)
        try? FileManager.default.removeItem(at: Self.backupDirectory)
        floorPlans = [:]; floorPlanFetchedAt = [:]
        presets = []
        snapshot = HomeSnapshot(); values = [:]; valuesUpdatedAt = nil; errors = [:]; unreadable = []
        session = .signedOut(expired: false)
        reloadExtensions()
    }

    // MARK: 刷新

    /// 主窗口被完全遮住或最小化时不算可见。
    var isMainWindowVisible = true {
        didSet { if isMainWindowVisible, !oldValue, session == .signedIn { startLoop() } }
    }
    var isPanelVisible = false {
        didSet { if isPanelVisible, !oldValue, session == .signedIn { startLoop() } }
    }
    private var isWatched: Bool { isPanelVisible || isMainWindowVisible }

    func refreshNow() {
        structureSyncedAt = .distantPast
        floorPlanFetchedAt = [:]
        startLoop()
        if let currentHome { Task { await loadFloorPlan(of: currentHome) } }
    }

    /// 睡眠唤醒或网络恢复后立即刷新，不等退避间隔结束。
    private func observeSystem() {
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.resumeAfterInterruption() }
        }
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let isUp = path.status == .satisfied
            Task { @MainActor in
                guard let self else { return }
                let recovered = isUp && !self.isNetworkUp
                self.isNetworkUp = isUp
                if recovered { self.resumeAfterInterruption() }
            }
        }
        pathMonitor.start(queue: .global(qos: .utility))
    }

    private func resumeAfterInterruption() {
        guard session == .signedIn else { return }
        if Date.now.timeIntervalSince(valuesUpdatedAt ?? .distantPast) > 120 { isStale = true }
        onlineCheckedAt = .distantPast
        startLoop()
    }

    private func startLoop() {
        loop?.cancel()
        loop = Task {
            var failures = 0
            while !Task.isCancelled, session == .signedIn {
                do {
                    try await sync()
                    failures = 0
                    syncError = nil
                    if isStale { isStale = false }
                } catch is CancellationError { return
                } catch let error as URLError where error.code == .cancelled { return
                } catch MiHomeError.sessionExpired, MiHomeError.notLoggedIn {
                    session = .signedOut(expired: true)
                    reloadExtensions()
                    return
                } catch {
                    failures += 1
                    syncError = error.localizedDescription
                    isStale = Date.now.timeIntervalSince(valuesUpdatedAt ?? .distantPast) > 120
                }
                let base: Double = isWatched ? 10 : 60
                try? await Task.sleep(for: .seconds(min(300, base * pow(2, Double(min(failures, 5))))))
            }
        }
    }

    private func sync() async throws {
        isSyncing = true
        defer { isSyncing = false }
        if Date.now.timeIntervalSince(structureSyncedAt) > 600 {
            var fresh = try await HomeSnapshot.fetchStructure(client: Shared.client, specs: Shared.specs)
            try Task.checkCancellation()
            fresh.values = values
            fresh.updatedAt = valuesUpdatedAt
            // 描述服务暂时不可用时沿用已有的界面模型。
            for d in fresh.devices where fresh.profiles[d.id] == nil { fresh.profiles[d.id] = snapshot.profiles[d.id] }
            snapshot = fresh
            structureSyncedAt = .now
            onlineCheckedAt = .now
            try? snapshot.save(to: Shared.snapshotURL)
            MiHomeShortcuts.updateAppShortcutParameters()
        } else if Date.now.timeIntervalSince(onlineCheckedAt) > 60 {
            let fresh = try await Shared.client.devices(in: snapshot.homes)
            try Task.checkCancellation()
            let byId = Dictionary(fresh.map { ($0.id, $0) }) { a, _ in a }
            let devices = snapshot.devices.map { byId[$0.id] ?? $0 }
            if devices != snapshot.devices { snapshot.devices = devices }
            onlineCheckedAt = .now
        }
        // 开关的有线/无线模式虽归入"更多设置"，但决定能否直接控制，需一并刷新。
        try await readValues(snapshot.profiles.values.flatMap { p in
            (p.controls.filter { $0.isReadable && !$0.isAdvanced } + p.switchModes).map(\.id)
        })
        valuesUpdatedAt = .now
        if Date.now.timeIntervalSince(valuesSavedAt) > 300 { saveValues() }
        alerts.evaluate(self)
        await recordHistory()
    }

    /// 状态只用于下次启动时先显示内容，不必每次刷新都写盘。
    func saveValues() {
        guard session == .signedIn, let valuesUpdatedAt else { return }
        valuesSavedAt = .now
        var copy = snapshot
        copy.values = values
        copy.updatedAt = valuesUpdatedAt
        try? copy.save(to: Shared.snapshotURL)
    }

    private func recordHistory() async {
        guard let history, Date.now.timeIntervalSince(lastSample) >= 295 else { return }
        lastSample = .now
        let online = Set(snapshot.devices.filter(\.isOnline).map(\.id))
        var sample: [PropertyID: Double] = [:]
        for r in trackedReadings where online.contains(r.device.id) && !unreadable.contains(r.control.id) {
            sample[r.control.id] = values[r.control.id]?.numericValue
        }
        do { try await history.record(sample); historyError = nil } catch { historyError = error.localizedDescription }
    }

    /// 取回云端的每小时历史，补上本机没有记录的时段。每个属性每小时最多一次。
    func fetchCloudHistory(_ id: PropertyID) {
        guard let history, session == .signedIn else { return }
        let last = cloudHistoryFetchedAt[id]
        guard Date.now.timeIntervalSince(last ?? .distantPast) > 3600 else { return }
        cloudHistoryFetchedAt[id] = .now
        Task {
            do {
                let days: Double = last == nil ? 30 : 2
                let values = try await Shared.client.hourlyHistory(id, from: .now.addingTimeInterval(-days * 86400), to: .now)
                guard !values.isEmpty else { return }
                try await history.fill(id, hourly: values)
                cloudHistory.insert(id)
                historyRevision += 1
            } catch is URLError {
                cloudHistoryFetchedAt[id] = last // 网络问题，下次刷新时重试。
            } catch {} // 该属性没有云端历史，只用本机记录。
        }
    }

    // MARK: 3D 户型

    /// 户型很少变动，每个家庭每小时最多读取一次；失败时沿用本机保存的户型。
    func loadFloorPlan(of home: Home) async {
        guard session == .signedIn, Date.now.timeIntervalSince(floorPlanFetchedAt[home.id] ?? .distantPast) > 3600 else { return }
        floorPlanFetchedAt[home.id] = .now
        do {
            let plan = try await Shared.client.floorPlan(of: home)
            guard session == .signedIn, floorPlans[home.id] != plan else { return }
            floorPlans[home.id] = plan
            try? JSONEncoder().encode(floorPlans).write(to: Shared.floorPlansURL, options: .atomic)
        } catch { floorPlanFetchedAt[home.id] = nil }
    }

    /// 立即重新读取户型，不受每小时一次的限制。
    func reloadFloorPlan(of home: Home) async {
        floorPlanFetchedAt[home.id] = nil
        await loadFloorPlan(of: home)
    }

    func room(for planRoom: FloorPlan.Room, in home: Home) -> Room? {
        let id = FloorPlan.linkedRoomId(for: planRoom, in: home, chosen: roomLinks["\(home.id)/\(planRoom.id)"])
        return home.rooms.first { $0.id == id }
    }
    /// 传入 nil 表示不关联。
    func link(_ planRoom: FloorPlan.Room, to room: Room?, in home: Home) {
        roomLinks["\(home.id)/\(planRoom.id)"] = room?.id ?? ""
    }

    func zones(of home: Home) -> [FloorPlan.Zone] { zones[home.id] ?? [] }
    func setZones(_ list: [FloorPlan.Zone], of home: Home) { zones[home.id] = list.isEmpty ? nil : list }
    func partitions(of home: Home) -> [FloorPlan.Partition] { partitions[home.id] ?? [] }
    func setPartitions(_ list: [FloorPlan.Partition], of home: Home) { partitions[home.id] = list.isEmpty ? nil : list }
    func room(for zone: FloorPlan.Zone, in home: Home) -> Room? { home.rooms.first { $0.id == zone.roomId } }
    /// 传入 nil 表示不关联。
    func link(_ zone: FloorPlan.Zone, to room: Room?, in home: Home) {
        setZones(zones(of: home).map { z in
            var z = z
            if z.id == zone.id { z.roomId = room?.id }
            return z
        }, of: home)
    }

    enum FloorPlanSaveError: LocalizedError {
        case changedElsewhere, notSaved
        var errorDescription: String? {
            switch self {
            case .changedElsewhere: "户型在你编辑期间被其他人改动过。"
            case .notSaved: "保存后读回的户型与提交的不一致，请检查米家 App 中的户型，必要时恢复备份。"
            }
        }
    }

    /// 把编辑后的户型写回米家云。base 是开始编辑时的户型：云端已被他人改动且不覆盖时抛出 changedElsewhere。
    /// 写入前把云端当前的户型备份到本机，写入后读回核对。
    func saveFloorPlan(_ raw: JSONValue, base: FloorPlan, of home: Home, overwrite: Bool = false) async throws {
        let current = try await Shared.client.floorPlan(of: home)
        if !overwrite, !(current?.raw.isEquivalent(to: base.raw) ?? false) { throw FloorPlanSaveError.changedElsewhere }
        if let current { try backUp(current, of: home) }
        try await Shared.client.saveFloorPlan(raw, of: home)
        let saved = try await Shared.client.floorPlan(of: home)
        if let saved { store(saved, of: home) }
        guard saved?.matches(submitted: raw) == true else { throw FloorPlanSaveError.notSaved }
    }

    /// 本机保存的户型备份，新的在前。
    func floorPlanBackups(of home: Home) -> [(date: Date, url: URL)] {
        let files = (try? FileManager.default.contentsOfDirectory(at: Self.backupDirectory, includingPropertiesForKeys: nil)) ?? []
        return files.compactMap { url -> (Date, URL)? in
            let name = url.deletingPathExtension().lastPathComponent
            guard name.hasPrefix(home.id + "-"), let t = Double(name.dropFirst(home.id.count + 1)) else { return nil }
            return (Date(timeIntervalSince1970: t), url)
        }
        .sorted { $0.0 > $1.0 }
    }

    /// 用备份覆盖云端户型。恢复前同样先备份当前户型，恢复本身也可以撤回。
    func restoreFloorPlan(from url: URL, of home: Home) async throws {
        let raw = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: url))
        guard let plan = FloorPlan(raw) else { throw MiHomeError.invalidResponse("备份文件无法识别") }
        try await saveFloorPlan(plan.raw, base: plan, of: home, overwrite: true)
    }

    private static let backupDirectory = Shared.container.appending(path: "floorplan-backups")

    /// 每个家庭保留最近 10 份。
    private func backUp(_ plan: FloorPlan, of home: Home) throws {
        try FileManager.default.createDirectory(at: Self.backupDirectory, withIntermediateDirectories: true)
        let name = "\(home.id)-\(Int(Date.now.timeIntervalSince1970)).json"
        try JSONEncoder().encode(plan.raw).write(to: Self.backupDirectory.appending(path: name), options: .atomic)
        for old in floorPlanBackups(of: home).dropFirst(10) { try? FileManager.default.removeItem(at: old.url) }
    }

    private func store(_ plan: FloorPlan, of home: Home) {
        floorPlans[home.id] = plan
        floorPlanFetchedAt[home.id] = .now
        try? JSONEncoder().encode(floorPlans).write(to: Shared.floorPlansURL, options: .atomic)
    }

    /// 读取期间被用户改动过的属性不覆盖。
    private func readValues(_ ids: [PropertyID]) async throws {
        let unique = Array(Set(ids))
        let before = writeGeneration
        let results = try await Shared.client.read(unique)
        try Task.checkCancellation()
        let powers = Set(snapshot.profiles.values.compactMap(\.power))
        let modes = Set(snapshot.profiles.values.flatMap(\.switchModes).map(\.id))
        var powerChanged = false, modeChanged = false
        for r in results where !busy.contains(r.id) && writeGeneration[r.id] == before[r.id] {
            if r.code == 0, let v = r.value {
                if values[r.id].map({ !$0.matches(v) }) ?? true {
                    if powers.contains(r.id) { powerChanged = true }
                    if modes.contains(r.id) { modeChanged = true }
                }
                if values[r.id] != v { values[r.id] = v }
                unreadable.remove(r.id)
            } else if r.code != 0 {
                unreadable.insert(r.id)
            }
        }
        if modeChanged { switchModesChanged() } else if powerChanged { reloadExtensions() }
    }

    /// 控件和快捷指令依据快照决定提供哪些按键，模式变化后立即写入。
    private func switchModesChanged() {
        saveValues()
        MiHomeShortcuts.updateAppShortcutParameters()
        reloadExtensions()
    }

    func loadDetails(of device: Device) async {
        let profiles = ([device] + keys(of: device)).compactMap(profile)
        try? await readValues(profiles.flatMap(\.controls).filter(\.isReadable).map(\.id))
    }

    private func reloadExtensions() {
        ControlCenter.shared.reloadAllControls()
        WidgetCenter.shared.reloadAllTimelines()
    }

    // MARK: 操作

    func set(_ id: PropertyID, to value: JSONValue, on device: Device) {
        let old = values[id]
        let generation = (writeGeneration[id] ?? 0) + 1
        writeGeneration[id] = generation
        let isReadable = profile(device)?.controls.first { $0.id == id }?.isReadable ?? true
        if isReadable { values[id] = value }
        busy.insert(id)
        errors[device.id] = nil
        Task {
            var failure: Error?
            do {
                if isReadable { try await Shared.client.writeConfirmed(id, value: value) }
                else { _ = try await Shared.client.write(id, value: value) }
            } catch { failure = error }
            // 已有更新的操作时，由它负责收尾。
            guard writeGeneration[id] == generation else { return }
            busy.remove(id)
            if let failure {
                values[id] = old
                errors[device.id] = failure.localizedDescription
            }
            if profile(device)?.switchModes.contains(where: { $0.id == id }) == true { switchModesChanged() }
            else if profile(device)?.power == id { reloadExtensions() }
            // 开关一台设备常会影响同设备的其他属性（如分组灯、空调模式）。
            if let p = profile(device) { try? await readValues(p.controls.filter { $0.isReadable && !$0.isAdvanced }.map(\.id)) }
        }
    }

    /// 逐台关闭并各自回读确认；失败的设备会恢复为打开并显示原因。
    func turnOff(_ devices: [Device]) {
        for d in devices { if let power = profile(d)?.power { set(power, to: false, on: d) } }
    }

    func perform(_ action: DeviceAction, on device: Device) {
        errors[device.id] = nil
        performing.insert(device.id)
        Task {
            defer { performing.remove(device.id) }
            do {
                try await Shared.client.perform(did: action.did, siid: action.siid, aiid: action.aiid)
                try? await Task.sleep(for: .seconds(1))
                await loadDetails(of: device)
            } catch { errors[device.id] = error.localizedDescription }
        }
    }

    func run(_ scene: HomeScene) {
        guard runningScene == nil else { return }
        runningScene = scene.id
        errors[scene.id] = nil
        Task {
            do { try await Shared.client.run(scene); markCompleted(scene.id); try? await Task.sleep(for: .seconds(1)); startLoop() }
            catch { errors[scene.id] = error.localizedDescription }
            runningScene = nil
        }
    }

    // MARK: 预设

    func savePreset(named name: String, for device: Device) -> Bool {
        guard let p = profile(device), !isWireless(device),
              let preset = DevicePreset(name: name, device: device, profile: p, values: values) else { return false }
        return storePresets(presets + [preset])
    }
    func deletePreset(_ preset: DevicePreset) { _ = storePresets(presets.filter { $0.id != preset.id }) }

    private func storePresets(_ new: [DevicePreset]) -> Bool {
        do {
            try JSONEncoder().encode(new).write(to: Shared.presetsURL, options: .atomic)
            presets = new
            MiHomeShortcuts.updateAppShortcutParameters()
            reloadExtensions()
            return true
        } catch { syncError = error.localizedDescription; return false }
    }

    private func markCompleted(_ id: String) {
        lastCompleted = id
        Task {
            try? await Task.sleep(for: .seconds(4))
            if lastCompleted == id { lastCompleted = nil }
        }
    }

    func run(_ preset: DevicePreset) {
        guard runningPreset == nil else { return }
        let key = preset.id.uuidString
        if let d = snapshot.devices.first(where: { $0.id == preset.deviceId }), isWireless(d) {
            errors[key] = "按键已转无线，不能直接开关"
            return
        }
        runningPreset = preset.id
        errors[key] = nil
        errors[preset.deviceId] = nil
        Task {
            do { try await preset.apply(with: Shared.client); markCompleted(key) } catch {
                errors[key] = error.localizedDescription
                errors[preset.deviceId] = error.localizedDescription
            }
            if let d = snapshot.devices.first(where: { $0.id == preset.deviceId }) { await loadDetails(of: d) }
            runningPreset = nil
        }
    }

    // MARK: 查询

    func profile(_ device: Device) -> DeviceProfile? { snapshot.profiles[device.id] }

    var currentHome: Home? {
        snapshot.homes.first { $0.id == homeId } ?? snapshot.homes.max { count($0) < count($1) }
    }
    private func count(_ h: Home) -> Int { h.rooms.reduce(h.unassignedDeviceIds.count) { $0 + $1.deviceIds.count } }

    /// 面板的按键合并到面板显示，不单独列出。
    private func merged(_ ids: Set<String>) -> [Device] {
        let all = Set(snapshot.devices.map(\.id))
        return snapshot.devices.filter { d in ids.contains(d.id) && !(d.channel.map { all.contains($0.parentId) } ?? false) }
    }
    func devices(in home: Home) -> [Device] { merged(Set(home.unassignedDeviceIds + home.rooms.flatMap(\.deviceIds))) }
    func devices(in room: Room) -> [Device] { merged(Set(room.deviceIds)) }
    /// 可设置提醒的设备：面板与各按键分别列出；已转无线的按键状态没有意义，不列出。
    func alertableDevices(in home: Home) -> [Device] {
        let ids = Set(home.unassignedDeviceIds + home.rooms.flatMap(\.deviceIds))
        return snapshot.devices.filter { ids.contains($0.id) && profile($0) != nil && !($0.channel != nil && isWireless($0)) }
    }

    /// 能确认亮灭的灯具。不含墙壁开关（打开不代表灯亮着）和灯组（会与成员重复）。
    func lights(in devices: [Device]) -> [Device] {
        devices.filter { !$0.isGroup && profile($0)?.category == "light" && $0.isOnline && isOn($0) != nil }
    }

    func keys(of panel: Device) -> [Device] { panel.channel == nil ? snapshot.keys(of: panel.id) : [] }
    /// 按键已转无线：只触发自动化，不能直接开关。
    func isWireless(_ d: Device) -> Bool { profile(d)?.isWireless(values) ?? false }
    /// 名称匹配；面板也可用按键名称找到。
    func matches(_ d: Device, search: String) -> Bool {
        matchesSearch(search, in: [d.name]) || keys(of: d).contains { matchesSearch(search, in: [$0.name]) }
    }
    var favoriteDevices: [Device] { favorites.compactMap { id in snapshot.devices.first { $0.id == id } } }

    func isFavorite(_ d: Device) -> Bool { favorites.contains(d.id) }
    func toggleFavorite(_ d: Device) {
        if let i = favorites.firstIndex(of: d.id) { favorites.remove(at: i) } else { favorites.append(d.id) }
    }

    func isBusy(_ d: Device) -> Bool { performing.contains(d.id) || profile(d)?.controls.contains { busy.contains($0.id) } ?? false }

    func isOn(_ d: Device) -> Bool? { isWireless(d) ? nil : profile(d)?.power.flatMap { values[$0]?.boolValue } }
    /// 设备打开，或面板上有按键打开。
    func isActive(_ d: Device) -> Bool { d.isOnline && (isOn(d) == true || keys(of: d).contains { isOn($0) == true }) }

    func hasError(_ d: Device) -> Bool { errors[d.id] != nil || keys(of: d).contains { errors[$0.id] != nil } }

    /// 设备卡片上的一行说明。墙壁开关常与灯具同名，因此标明类型。
    func statusText(_ d: Device) -> String {
        if let e = errors[d.id] { return e }
        if isBusy(d) { return "正在执行…" }
        let keys = keys(of: d)
        if let k = keys.first(where: { errors[$0.id] != nil }) { return "\(snapshot.keyTitle(k))：\(errors[k.id]!)" }
        var text = plainStatus(d)
        if isStale, !text.isEmpty, d.isOnline, profile(d)?.isStateless == false { text = "上次：\(text)" }
        if !keys.isEmpty { return text }
        guard profile(d)?.category == "switch" else { return text }
        return text.isEmpty ? "按键面板" : "墙壁开关 · \(text)"
    }

    private func plainStatus(_ d: Device) -> String {
        if !d.isOnline { return "离线" }
        guard let p = profile(d) else { return "暂不支持" }
        if let summary = d.channel == nil ? snapshot.keySummary(of: d.id, values: values) : nil { return summary }
        if isWireless(d) { return "已转无线" }
        if p.isStateless { return "红外设备，无法获知状态" }
        let readable = p.controls.filter { $0.isReadable && !$0.isAdvanced }
        if !readable.isEmpty, readable.allSatisfy({ unreadable.contains($0.id) }) { return "无权读取状态" }
        func text(_ key: String) -> String? {
            readable.first { $0.key.hasSuffix(key) }.flatMap { c in values[c.id].map { c.text(for: $0) } }
        }
        let on = isOn(d)
        if on == false { return "已关闭" }
        let parts = switch p.category {
        case "light": [text(".brightness")]
        case "air-conditioner": [text(".mode"), text(".target-temperature")]
        case "fan": [text(".fan-level")]
        case "speaker": [text(".volume").map { "音量 \($0)" }]
        case "curtain", "airer": [text(".target-position"), text(".status")]
        default: p.power == nil ? p.readings.prefix(2).map { c in values[c.id].map { c.text(for: $0) } } : []
        }
        let detail = parts.compactMap(\.self).joined(separator: " · ")
        return !detail.isEmpty ? detail : (on == true ? "已打开" : "")
    }

    struct Reading: Identifiable { let id: String; let device: Device; let control: DeviceControl }
    private func readings(_ suffixes: [String]) -> [Reading] {
        snapshot.devices.flatMap { d in
            (profile(d)?.controls ?? []).filter { c in
                c.kind == .reading && suffixes.contains { c.key.hasSuffix($0) }
            }.map { Reading(id: "\(d.id)/\($0.id.siid)/\($0.id.piid)", device: d, control: $0) }
        }
    }
    private static let environment = [".temperature", ".relative-humidity", ".pm2.5-density", ".co2-density", ".illumination"]
    var environmentReadings: [Reading] { readings(Self.environment) }
    /// 会记录历史的读数。
    var trackedReadings: [Reading] { environmentReadings + readings([".electric-power", ".power-consumption"]) }

    var menuBarText: String? {
        guard let key = menuBarKey, let r = environmentReadings.first(where: { $0.id == key }),
              r.device.isOnline, !unreadable.contains(r.control.id), let v = values[r.control.id] else { return nil }
        return r.control.text(for: v)
    }
}
