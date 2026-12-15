import Foundation

/// 户型的编辑稿。直接在云端原始数据上按 ID 修改，未识别的字段原样保留，保存时整份写回。
/// 是值类型，撤销只需保留之前的副本。
public struct FloorPlanDraft: Hashable, Sendable {
    public private(set) var raw: JSONValue
    /// 各楼层的无墙区域，只存本机，不在 raw 中。
    public private(set) var zones: [FloorPlan.Zone]

    /// 各楼层的独立墙段，同样只存本机。
    public private(set) var partitions: [FloorPlan.Partition]

    public init(_ plan: FloorPlan, zones: [FloorPlan.Zone] = [], partitions: [FloorPlan.Partition] = []) {
        raw = plan.raw; self.zones = zones; self.partitions = partitions
    }

    /// 当前内容；改到没有可显示的房间时为 nil。
    public var plan: FloorPlan? { FloorPlan(raw) }

    // MARK: 家具

    public mutating func moveFurniture(_ id: String, to p: FloorPlan.Point) {
        update("Furniture", id) { item, floor in
            item["position"] = Self.position(p, y: item["position"]?["y"])
            if let room = floor.rooms.first(where: { $0.contains(p) }) { item["hostId"] = .string(room.id) }
        }
    }

    /// 设置朝向，单位为度，从上往下看顺时针为正。
    public mutating func rotateFurniture(_ id: String, to degrees: Double) {
        update("Furniture", id) { item, _ in item["rotation"] = Self.rotation(degrees, item["rotation"]) }
    }

    public mutating func deleteFurniture(_ id: String) { remove("Furniture", id) }

    /// 添加家具，返回新家具的 ID。字段与米家 App 创建的一致。
    @discardableResult
    public mutating func addFurniture(type: String, name: String, at p: FloorPlan.Point, rotation: Double = 0, floor floorId: String) -> String {
        let id = UUID().uuidString.lowercased()
        let room = plan?.floors.first { $0.id == floorId }?.rooms.first { $0.contains(p) }
        var item: [String: JSONValue] = [
            "id": .string(id), "type": .string(type), "name": .string(name),
            "position": Self.position(p, y: nil), "rotation": Self.rotation(rotation, nil),
            "scale": ["x": 1, "y": 1, "z": 1],
        ]
        if let room { item["hostId"] = .string(room.id) }
        append("Furniture", .object(item), floor: floorId)
        return id
    }

    // MARK: 设备

    public mutating func moveDevice(_ did: String, to p: FloorPlan.Point) {
        update("Devices", did, key: "did") { item, floor in
            item["position"] = Self.position(p, y: item["position"]?["y"])
            if let room = floor.rooms.first(where: { $0.contains(p) }) { item["hostId"] = .string(room.id) }
        }
    }

    public mutating func rotateDevice(_ did: String, to degrees: Double) {
        update("Devices", did, key: "did") { item, _ in item["rotation"] = Self.rotation(degrees, item["rotation"]) }
    }

    /// 把设备摆进户型。type 是户型中的设备种类（见 FloorPlan.PlacedDevice.placeTypes），不支持的种类不做修改。
    /// 窗帘落在最近的窗户正中，门锁和门铃落在最近的门上；挂墙和吊顶的设备按常见高度摆放。字段与米家 App 创建的一致。
    @discardableResult
    public mutating func addDevice(did: String, type: String, name: String, at p: FloorPlan.Point, floor floorId: String) -> Bool {
        guard let placeType = FloorPlan.PlacedDevice.placeTypes[type]?.first,
              let floor = plan?.floors.first(where: { $0.id == floorId }),
              !floor.devices.contains(where: { $0.did == did }) else { return false }
        var spot = p
        if placeType == 3 || placeType == 4 {
            let isDoor = placeType == 4
            guard let o = floor.openings.filter({ $0.isDoor == isDoor }).min(by: { $0.center.distance(to: p) < $1.center.distance(to: p) }) else { return false }
            spot = o.center
        }
        let elevation: Double = switch placeType {
        case 1: 0.75
        case 2: type == "air-conditioner" ? 1.47 : 1.2
        case 6: 1.5
        default: 0
        }
        let room = floor.rooms.first { $0.contains(spot) } ?? floor.rooms.first { floor.rooms(around: spot).contains($0.id) }
        var item: [String: JSONValue] = [
            "id": .string(did), "did": .string(did), "type": .string(type), "curType": .int(Int64(placeType)), "name": .string(name),
            "position": Self.position(spot, y: .double(elevation)), "rotation": Self.rotation(0, nil),
            "scale": placeType == 3 ? 0 : 1,
        ]
        if let room { item["hostId"] = .string(room.id) }
        append("Devices", .object(item), floor: floorId)
        return true
    }

    /// 把设备从户型中移出，设备本身不受影响。
    public mutating func removeDevice(_ did: String) { remove("Devices", did, key: "did") }

    // MARK: 门窗

    /// 把门窗移到最近的一段墙上，并重新确定它两侧的房间。门窗整个落在这段墙内，不跨过墙角和墙的交接处；
    /// 墙不够宽时放到能放下的墙上，都放不下时收窄。
    public mutating func moveOpening(_ id: String, to p: FloorPlan.Point) {
        guard let floor = plan?.floors.first(where: { $0.openings.contains { $0.id == id } }),
              let o = floor.openings.first(where: { $0.id == id }),
              let spot = floor.openingSpot(near: p, width: o.width, prefer: floor.wallSegment(at: o.center)) else { return }
        place(id, at: spot.point, width: spot.width, floor: floor, from: o.center)
    }

    public mutating func setOpeningWidth(_ id: String, _ width: Double) {
        update("Opening", id) { item, _ in item["width"] = .double(Self.round(max(0.3, width))) }
    }

    /// 拖动门窗的一端改变宽度，另一端 fixed 不动；拖动的一端不超出所在的这段墙。
    public mutating func resizeOpening(_ id: String, keeping fixed: FloorPlan.Point, dragTo end: FloorPlan.Point) {
        guard let floor = plan?.floors.first(where: { $0.openings.contains { $0.id == id } }),
              let o = floor.openings.first(where: { $0.id == id }), let wall = floor.wallSegment(at: o.center) else { return }
        let (a, b) = wall
        let l = a.distance(to: b), ux = (b.x - a.x) / l, uz = (b.z - a.z) / l
        func along(_ p: FloorPlan.Point) -> Double { (p.x - a.x) * ux + (p.z - a.z) * uz }
        let m = FloorPlan.Floor.openingMargin
        let tf = min(max(along(fixed), m), l - m), te = min(max(along(end), m), l - m)
        // 拉伸方向：从不动的一端指向门窗中心。
        let sign: Double = along(o.center) >= tf ? 1 : -1
        let room = sign > 0 ? l - m - tf : tf - m
        let width = min(room, max(0.3, Self.round((te - tf) * sign)))
        guard width >= 0.3 else { return }
        let c = tf + sign * width / 2
        place(id, at: .init(x: a.x + ux * c, z: a.z + uz * c), width: width, floor: floor, from: o.center)
    }

    private mutating func place(_ id: String, at p: FloorPlan.Point, width: Double, floor: FloorPlan.Floor, from old: FloorPlan.Point) {
        update("Opening", id) { item, _ in
            item["worldPositions"] = [Self.position(p, y: item["worldPositions"]?.arrayValue?.first?["y"])]
            item["width"] = .double(Self.round(width))
            item["hosts"] = .array(floor.rooms(around: p).map { .string($0) })
        }
        moveCurtains(from: old, to: p)
    }

    /// 在离 p 最近、放得下的墙上添加门或窗，返回新门窗的 ID。
    @discardableResult
    public mutating func addOpening(isDoor: Bool, at p: FloorPlan.Point, floor floorId: String) -> String? {
        guard let floor = plan?.floors.first(where: { $0.id == floorId }),
              let wall = floor.openingSpot(near: p, width: isDoor ? 0.8 : 1.2) else { return nil }
        // 与米家 App 新建的一致：窗高 1.35、离地 0.35；门高取户型设置的 doorsHeight（默认 1.4）、离地 0.01。
        // 墙较矮时压低，顶部不碰到墙顶。
        let wallHeight = raw["settings"]?["wallsHeight"]?.doubleValue ?? 2.8
        let height = min(isDoor ? raw["settings"]?["doorsHeight"]?.doubleValue ?? 1.4 : 1.35, wallHeight - 0.25)
        let sill = isDoor ? 0.01 : max(0.01, min(0.35, wallHeight - 0.25 - height))
        // 门窗 ID 是递增的数字。
        let next = (floor.openings.compactMap { Int($0.id) }.max() ?? 0) + 1
        let item: [String: JSONValue] = [
            "id": .string(String(next)), "type": .string(isDoor ? "Door" : "Window"),
            "worldPositions": [Self.position(wall.point, y: nil)],
            "width": .double(Self.round(wall.width)), "height": .double(Self.round(height)), "ypos": .double(Self.round(sill)),
            "hosts": .array(floor.rooms(around: wall.point).map { .string($0) }),
        ]
        append("Opening", .object(item), floor: floorId)
        return String(next)
    }

    public mutating func deleteOpening(_ id: String) { remove("Opening", id) }

    // MARK: 房间

    /// 以 center 为中心添加一间矩形空房间，返回新房间的 ID。还没有对应的米家房间，名称为空。
    @discardableResult
    public mutating func addRoom(at center: FloorPlan.Point, width: Double = 3, depth: Double = 3, floor floorId: String) -> String {
        let id = UUID().uuidString.lowercased(), w = width / 2, d = depth / 2
        let corners = [(-w, -d), (w, -d), (w, d), (-w, d)].map { FloorPlan.Point(x: center.x + $0.0, z: center.z + $0.1) }
        let room: [String: JSONValue] = [
            "type": "Room", "id": .string(id), "name": "", "area": 0,
            "worldPositions": [.array(corners.map { Self.position($0, y: nil) })],
        ]
        append("Rooms", .object(room), floor: floorId)
        return id
    }

    /// 删除房间。不再落在任何墙上的门窗一并删除；其中的家具和设备保留。
    public mutating func deleteRoom(_ id: String) {
        remove("Rooms", id)
        guard let plan, case .array(let floors) = raw["floors"] ?? .null else { return }
        for (index, f) in floors.enumerated() {
            let floorId = f["id"]?.stringValue ?? String(index)
            guard let floor = plan.floors.first(where: { $0.id == floorId }) else { continue }
            let stranded = Set(floor.openings.filter { floor.rooms(around: $0.center).isEmpty }.map(\.id))
            guard !stranded.isEmpty else { continue }
            updateFloor(floorId) { f in
                f["Opening"] = .array((f["Opening"]?.arrayValue ?? []).filter { !stranded.contains($0["id"]?.stringValue ?? "") })
            }
        }
    }

    /// 把户型房间对应到米家房间：房间 ID 改为米家房间 ID，名称随之改变，家具、设备、门窗和灯位中的引用一起更新。
    /// 新 ID 已被其他房间使用时不做修改。
    public mutating func linkRoom(_ id: String, to newId: String, name: String) {
        guard id != newId, plan?.floors.contains(where: { $0.rooms.contains { $0.id == newId } }) == false else {
            if id == newId { renameRoom(id, name) }
            return
        }
        func replace(_ v: JSONValue) -> JSONValue {
            switch v {
            case .object(var o):
                for (k, x) in o {
                    if ["id", "hostId"].contains(k), x.stringValue == id, case .string = x { o[k] = .string(newId) }
                    else if k == "hosts", case .array(let hosts) = x { o[k] = .array(hosts.map { $0.stringValue == id ? .string(newId) : $0 }) }
                    else { o[k] = replace(x) }
                }
                // 房间和灯位里的名称跟着换。
                if o["id"]?.stringValue == newId, o["name"] != nil, o["worldPositions"] != nil || o["lights"] != nil { o["name"] = .string(name) }
                return .object(o)
            case .array(let a): return .array(a.map(replace))
            default: return v
            }
        }
        raw = replace(raw)
    }

    private mutating func renameRoom(_ id: String, _ name: String) {
        update("Rooms", id) { room, _ in room["name"] = .string(name) }
    }

    /// 平移一面墙。只移动以这两点为两端的墙：所在房间以及完整共用这面墙的相邻房间一起变，
    /// 只共用一个墙角的房间不受影响。墙上的门窗和窗帘跟着平移。
    /// room 不为空时只移动这个房间的墙，相邻房间不变（与米家 App 一致）。
    public mutating func moveWall(from a: FloorPlan.Point, to b: FloorPlan.Point, by dx: Double, _ dz: Double, room roomId: String? = nil, floor floorId: String) {
        guard dx != 0 || dz != 0, let floor = plan?.floors.first(where: { $0.id == floorId }) else { return }
        let tolerance = 0.01
        func shifted(_ p: FloorPlan.Point) -> FloorPlan.Point { .init(x: p.x + dx, z: p.z + dz) }
        let onWall = floor.openings.filter { segmentDistance($0.center, a, b) < 0.1 }
        let before = Dictionary(floor.rooms.map { ($0.id, $0.bounds) }, uniquingKeysWith: { x, _ in x })
        updateFloor(floorId) { f in
            f["Rooms"] = f["Rooms"].map { rooms in
                Self.mapArray(rooms) { room in
                    guard case .object(var room) = room, roomId == nil || room["id"]?.stringValue == roomId,
                          case .array(var rings) = room["worldPositions"] ?? .null,
                          case .array(var ring) = rings.first ?? .null else { return room }
                    let points = ring.map { v in FloorPlan.Point(x: v["x"]?.doubleValue ?? .nan, z: v["z"]?.doubleValue ?? .nan) }
                    var moving = Set<Int>()
                    for i in points.indices {
                        let j = (i + 1) % points.count, p = points[i], q = points[j]
                        if (p.distance(to: a) < tolerance && q.distance(to: b) < tolerance) || (p.distance(to: b) < tolerance && q.distance(to: a) < tolerance) {
                            moving.formUnion([i, j])
                        }
                    }
                    guard !moving.isEmpty else { return .object(room) }
                    for i in moving { ring[i] = Self.position(shifted(points[i]), y: ring[i]["y"]) }
                    rings[0] = .array(ring)
                    room["worldPositions"] = .array(rings)
                    return .object(room)
                }
            }
            f["Opening"] = f["Opening"].map { openings in
                Self.mapArray(openings) { o in
                    guard let id = o["id"]?.stringValue, let old = onWall.first(where: { $0.id == id }), case .object(var o) = o else { return o }
                    o["worldPositions"] = [Self.position(shifted(old.center), y: o["worldPositions"]?.arrayValue?.first?["y"])]
                    return .object(o)
                }
            }
        }
        for o in onWall { moveCurtains(from: o.center, to: shifted(o.center)) }
        scaleLights(from: before, floor: floorId)
    }

    // MARK: 墙角

    /// 移动墙角。所有房间中位于同一位置的墙角一起移动，共用的墙不会分开；
    /// 相邻墙上的门窗按原来在墙上的比例跟着移动，吸顶灯位置随房间范围缩放。
    public mutating func moveCorner(at old: FloorPlan.Point, to new: FloorPlan.Point, floor floorId: String) {
        guard let floor = plan?.floors.first(where: { $0.id == floorId }) else { return }
        let tolerance = 0.01
        func moved(_ p: FloorPlan.Point) -> FloorPlan.Point { p.distance(to: old) < tolerance ? new : p }
        // 先记下门窗在哪面墙上的什么位置。
        var follow: [String: (a: FloorPlan.Point, b: FloorPlan.Point, t: Double)] = [:]
        for o in floor.openings {
            for room in floor.rooms {
                for (a, b) in room.edges where segmentDistance(o.center, a, b) < 0.1 && (a.distance(to: old) < tolerance || b.distance(to: old) < tolerance) {
                    let l = a.distance(to: b)
                    follow[o.id] = (a, b, ((o.center.x - a.x) * (b.x - a.x) + (o.center.z - a.z) * (b.z - a.z)) / (l * l))
                }
            }
        }
        let before = Dictionary(floor.rooms.map { ($0.id, $0.bounds) }, uniquingKeysWith: { a, _ in a })
        var curtainMoves: [(FloorPlan.Point, FloorPlan.Point)] = []
        defer { for (a, b) in curtainMoves { moveCurtains(from: a, to: b) } }
        updateFloor(floorId) { f in
            f["Rooms"] = f["Rooms"].map { rooms in
                Self.mapArray(rooms) { room in
                    guard case .object(var room) = room else { return room }
                    room["worldPositions"] = room["worldPositions"].map { rings in
                        .array((rings.arrayValue ?? []).map { ring in
                            .array((ring.arrayValue ?? []).map { v in
                                guard let x = v["x"]?.doubleValue, let z = v["z"]?.doubleValue,
                                      FloorPlan.Point(x: x, z: z).distance(to: old) < tolerance else { return v }
                                return Self.position(new, y: v["y"])
                            })
                        })
                    }
                    return .object(room)
                }
            }
            f["Opening"] = f["Opening"].map { openings in
                Self.mapArray(openings) { o in
                    guard let id = o["id"]?.stringValue, let w = follow[id], case .object(var o) = o else { return o }
                    let a = moved(w.a), b = moved(w.b)
                    let p = FloorPlan.Point(x: a.x + (b.x - a.x) * w.t, z: a.z + (b.z - a.z) * w.t)
                    o["worldPositions"] = [Self.position(p, y: o["worldPositions"]?.arrayValue?.first?["y"])]
                    curtainMoves.append((floor.openings.first { $0.id == id }!.center, p))
                    return .object(o)
                }
            }
        }
        scaleLights(from: before, floor: floorId)
    }

    /// 吸顶灯按房间外框的缩放跟着移动。before 是改动前各房间的外框。
    private mutating func scaleLights(from before: [String: FloorPlan.Room.Bounds], floor floorId: String) {
        guard let after = plan?.floors.first(where: { $0.id == floorId }) else { return }
        let changed = after.rooms.filter { before[$0.id] != nil && before[$0.id]! != $0.bounds }
        guard !changed.isEmpty, case .array(var lights) = raw["lights"] ?? .null else { return }
        for i in lights.indices where lights[i]["floorId"]?.stringValue == floorId || lights.count == 1 {
            guard case .object(var entry) = lights[i], case .array(var rooms) = entry["roomLights"] ?? .null else { continue }
            for j in rooms.indices {
                guard case .object(var r) = rooms[j], let id = r["id"]?.stringValue,
                      let room = changed.first(where: { $0.id == id }), let from = before[id] else { continue }
                let to = room.bounds
                let sx = (to.maxX - to.minX) / max(0.01, from.maxX - from.minX), sz = (to.maxZ - to.minZ) / max(0.01, from.maxZ - from.minZ)
                r["lights"] = r["lights"].map { list in
                    Self.mapArray(list) { l in
                        guard let x = l["x"]?.doubleValue, let z = l["z"]?.doubleValue, case .object(var l) = l else { return l }
                        l["x"] = .double(to.minX + (x - from.minX) * sx)
                        l["z"] = .double(to.minZ + (z - from.minZ) * sz)
                        if let size = l["size"]?.doubleValue { l["size"] = .double(size * min(sx, sz)) }
                        return .object(l)
                    }
                }
                rooms[j] = .object(r)
            }
            entry["roomLights"] = .array(rooms)
            lights[i] = .object(entry)
        }
        set("lights", .array(lights))
    }

    /// 窗帘摆在窗户正中，窗户移动时跟着移动。
    private mutating func moveCurtains(from old: FloorPlan.Point, to new: FloorPlan.Point) {
        guard old != new else { return }
        let curtains = plan?.floors.flatMap(\.devices).filter { $0.type == "curtain" && $0.center.distance(to: old) < 0.05 } ?? []
        for c in curtains {
            update("Devices", c.did, key: "did") { item, _ in
                item["position"] = Self.position(new, y: item["position"]?["y"])
            }
        }
    }

    // MARK: 区域

    /// 由拖动的起点和终点添加区域。太小时不添加，返回 false。
    @discardableResult
    public mutating func addZone(id: String, from a: FloorPlan.Point, to b: FloorPlan.Point, floor floorId: String) -> Bool {
        guard let zone = FloorPlan.Zone(id: id, floorId: floorId, from: snapped(a, floorId), to: snapped(b, floorId)) else { return false }
        zones.append(zone)
        return true
    }

    /// 平移区域。任一边靠近墙时贴到墙上，否则对齐到 5 厘米。
    public mutating func moveZone(_ id: String, by dx: Double, _ dz: Double) {
        guard let i = zones.firstIndex(where: { $0.id == id }) else { return }
        let z = zones[i]
        let low = FloorPlan.Point(x: z.minX + dx, z: z.minZ + dz), high = FloorPlan.Point(x: z.maxX + dx, z: z.maxZ + dz)
        let a = walls(near: low, z.floorId), b = walls(near: high, z.floorId), grid = Self.grid(low)
        let x = a.x ?? b.x.map { $0 - z.width } ?? grid.x, y = a.z ?? b.z.map { $0 - z.depth } ?? grid.z
        (zones[i].minX, zones[i].maxX) = (Self.round(x), Self.round(x + z.width))
        (zones[i].minZ, zones[i].maxZ) = (Self.round(y), Self.round(y + z.depth))
    }

    /// 把一条边拖到 p，不会小于最短边长。
    public mutating func resizeZone(_ id: String, _ edge: FloorPlan.Zone.Edge, to p: FloorPlan.Point) {
        guard let i = zones.firstIndex(where: { $0.id == id }) else { return }
        let p = snapped(p, zones[i].floorId), side = FloorPlan.Zone.minimumSide
        switch edge {
        case .minX: zones[i].minX = Self.round(min(p.x, zones[i].maxX - side))
        case .maxX: zones[i].maxX = Self.round(max(p.x, zones[i].minX + side))
        case .minZ: zones[i].minZ = Self.round(min(p.z, zones[i].maxZ - side))
        case .maxZ: zones[i].maxZ = Self.round(max(p.z, zones[i].minZ + side))
        }
    }

    /// 关联米家房间，nil 表示不关联。
    public mutating func linkZone(_ id: String, to roomId: String?) {
        if let i = zones.firstIndex(where: { $0.id == id }) { zones[i].roomId = roomId }
    }

    public mutating func deleteZone(_ id: String) { zones.removeAll { $0.id == id } }

    private static func grid(_ p: FloorPlan.Point) -> FloorPlan.Point {
        .init(x: round((p.x * 20).rounded() / 20), z: round((p.z * 20).rounded() / 20))
    }

    private func snapped(_ p: FloorPlan.Point, _ floorId: String) -> FloorPlan.Point {
        let wall = walls(near: p, floorId), grid = Self.grid(p)
        return .init(x: wall.x ?? grid.x, z: wall.z ?? grid.z)
    }

    /// p 旁边 15 厘米内横、竖两个方向的墙所在的坐标。
    private func walls(near p: FloorPlan.Point, _ floorId: String) -> (x: Double?, z: Double?) {
        let reach = 0.15
        var x: Double?, z: Double?
        for (a, b) in segments(on: floorId) where segmentDistance(p, a, b) <= reach {
            if abs(a.x - b.x) < 0.01, abs(a.x - p.x) < abs((x ?? .infinity) - p.x) { x = Self.round(a.x) }
            if abs(a.z - b.z) < 0.01, abs(a.z - p.z) < abs((z ?? .infinity) - p.z) { z = Self.round(a.z) }
        }
        return (x, z)
    }

    /// 一层中房间的墙和独立墙段。excluded 为正在修改的墙段，不吸附到它自己。
    private func segments(on floorId: String, excluding excluded: String? = nil) -> [(from: FloorPlan.Point, to: FloorPlan.Point)] {
        (plan?.floors.first { $0.id == floorId }?.wallSegments ?? [])
            + partitions.filter { $0.floorId == floorId && $0.id != excluded }.map { ($0.from, $0.to) }
    }

    // MARK: 独立墙段

    /// 端点吸附到墙和墙角的距离。
    private static let reach = 0.15

    /// 由拖动的起点和终点添加一段墙。太短，或整段与房间的墙重合时不添加，返回 false。
    @discardableResult
    public mutating func addPartition(id: String, from a: FloorPlan.Point, to b: FloorPlan.Point, floor floorId: String) -> Bool {
        let walls = segments(on: floorId), start = Self.snappedEnd(a, other: nil, walls)
        guard let new = FloorPlan.Partition(id: id, floorId: floorId, from: start, to: Self.snappedEnd(b, other: start, walls)),
              !liesOnRoomWall(new) else { return false }
        partitions.append(new)
        return true
    }

    /// 平移墙段，长度和方向不变。任一端靠近墙角或墙时按它对齐，否则对齐到 5 厘米。
    public mutating func movePartition(_ id: String, by dx: Double, _ dz: Double) {
        guard let i = partitions.firstIndex(where: { $0.id == id }) else { return }
        let old = partitions[i], walls = segments(on: old.floorId, excluding: id)
        let moved = FloorPlan.Partition.End.allCases.map { FloorPlan.Point(x: old.point($0).x + dx, z: old.point($0).z + dz) }
        // 两端中取离吸附点最近的；墙角优先于墙面。
        func nearest(_ snap: (FloorPlan.Point) -> FloorPlan.Point?) -> (FloorPlan.Point, FloorPlan.Point)? {
            moved.compactMap { p in snap(p).map { (p, $0) } }.min { $0.0.distance(to: $0.1) < $1.0.distance(to: $1.1) }
        }
        let (p, q) = nearest { Self.corner(near: $0, walls) } ?? nearest { Self.wallPoint(near: $0, walls) } ?? (moved[0], Self.grid(moved[0]))
        func shifted(_ o: FloorPlan.Point) -> FloorPlan.Point {
            .init(x: Self.round(o.x + dx + q.x - p.x), z: Self.round(o.z + dz + q.z - p.z))
        }
        var new = old
        (new.from, new.to) = (shifted(old.from), shifted(old.to))
        if !liesOnRoomWall(new) { partitions[i] = new }
    }

    /// 拖动墙段的一端，另一端不动。会变得太短，或整段与房间的墙重合时不改。
    public mutating func resizePartition(_ id: String, _ end: FloorPlan.Partition.End, to p: FloorPlan.Point) {
        guard let i = partitions.firstIndex(where: { $0.id == id }) else { return }
        let old = partitions[i], fixed = old.point(end == .from ? .to : .from)
        let q = Self.snappedEnd(p, other: fixed, segments(on: old.floorId, excluding: id))
        guard let new = FloorPlan.Partition(id: id, floorId: old.floorId, from: end == .from ? q : fixed, to: end == .from ? fixed : q),
              !liesOnRoomWall(new) else { return }
        partitions[i] = new
    }

    public mutating func deletePartition(_ id: String) { partitions.removeAll { $0.id == id } }

    /// 端点的位置：先吸附到墙角和墙段的端点；与另一端接近水平或竖直时拉直；再吸附到墙；最后对齐到 5 厘米。
    private static func snappedEnd(_ p: FloorPlan.Point, other: FloorPlan.Point?, _ walls: [(from: FloorPlan.Point, to: FloorPlan.Point)]) -> FloorPlan.Point {
        if let corner = corner(near: p, walls) { return corner }
        if let other {
            let dx = abs(p.x - other.x), dz = abs(p.z - other.z)
            if min(dx, dz) <= reach, dx != dz {
                let alongX = dx > dz
                let line = alongX ? FloorPlan.Point(x: p.x, z: other.z) : .init(x: other.x, z: p.z)
                // 沿这条直线找附近与墙的交点。
                let crossing = walls.compactMap { crossing($0, with: other, alongX: alongX) }
                    .filter { $0.distance(to: line) <= reach }.min { $0.distance(to: line) < $1.distance(to: line) }
                if let crossing { return crossing }
                let g = grid(p)
                return alongX ? .init(x: g.x, z: other.z) : .init(x: other.x, z: g.z)
            }
        }
        return wallPoint(near: p, walls) ?? grid(p)
    }

    private static func corner(near p: FloorPlan.Point, _ walls: [(from: FloorPlan.Point, to: FloorPlan.Point)]) -> FloorPlan.Point? {
        walls.flatMap { [$0.from, $0.to] }.filter { $0.distance(to: p) <= reach }.min { $0.distance(to: p) < $1.distance(to: p) }.map(rounded)
    }

    private static func wallPoint(near p: FloorPlan.Point, _ walls: [(from: FloorPlan.Point, to: FloorPlan.Point)]) -> FloorPlan.Point? {
        walls.map { nearestPoint(to: p, $0.from, $0.to) }.filter { $0.distance(to: p) <= reach }
            .min { $0.distance(to: p) < $1.distance(to: p) }.map(rounded)
    }

    /// 墙与经过 o 的水平线或竖直线的交点；平行时为 nil。
    private static func crossing(_ wall: (from: FloorPlan.Point, to: FloorPlan.Point), with o: FloorPlan.Point, alongX: Bool) -> FloorPlan.Point? {
        let (a, b) = wall, across = alongX ? b.z - a.z : b.x - a.x
        guard abs(across) > 0.001 else { return nil }
        let t = (alongX ? o.z - a.z : o.x - a.x) / across
        guard t >= -0.001, t <= 1.001 else { return nil }
        return alongX ? .init(x: round(a.x + (b.x - a.x) * t), z: o.z) : .init(x: o.x, z: round(a.z + (b.z - a.z) * t))
    }

    private static func rounded(_ p: FloorPlan.Point) -> FloorPlan.Point { .init(x: round(p.x), z: round(p.z)) }

    /// 整段都落在房间的墙上，3D 中会与原来的墙叠在一起。墙在交接处断开，所以逐点检查而不是只比较一段。
    private func liesOnRoomWall(_ w: FloorPlan.Partition) -> Bool {
        guard let walls = plan?.floors.first(where: { $0.id == w.floorId })?.wallSegments else { return false }
        let steps = max(2, Int((w.length / 0.1).rounded(.up)))
        return (0...steps).allSatisfy { i in
            let t = Double(i) / Double(steps)
            let p = FloorPlan.Point(x: w.from.x + (w.to.x - w.from.x) * t, z: w.from.z + (w.to.z - w.from.z) * t)
            return walls.contains { segmentDistance(p, $0.from, $0.to) < 0.02 }
        }
    }

    // MARK: 镜像

    public enum MirrorAxis: Sendable { case x, z }

    /// 镜像翻转一层：沿 axis 方向以 center 为中线对调，房间、门窗、家具、设备、灯位、区域和独立墙段一起翻转。
    public mutating func mirrorFloor(_ floorId: String, axis: MirrorAxis, around center: Double) {
        guard floorIndex(floorId) != nil else { return }
        for i in zones.indices where zones[i].floorId == floorId {
            let z = zones[i]
            switch axis {
            case .x: (zones[i].minX, zones[i].maxX) = (Self.round(2 * center - z.maxX), Self.round(2 * center - z.minX))
            case .z: (zones[i].minZ, zones[i].maxZ) = (Self.round(2 * center - z.maxZ), Self.round(2 * center - z.minZ))
            }
        }
        for i in partitions.indices where partitions[i].floorId == floorId {
            func flip(_ p: FloorPlan.Point) -> FloorPlan.Point {
                Self.rounded(axis == .x ? .init(x: 2 * center - p.x, z: p.z) : .init(x: p.x, z: 2 * center - p.z))
            }
            (partitions[i].from, partitions[i].to) = (flip(partitions[i].from), flip(partitions[i].to))
        }
        let key = axis == .x ? "x" : "z"
        func flip(_ v: JSONValue) -> JSONValue {
            guard case .object(var o) = v, let old = o[key]?.doubleValue else { return v }
            o[key] = .double(Self.round(2 * center - old))
            return .object(o)
        }
        func flipItem(_ v: JSONValue) -> JSONValue {
            guard case .object(var o) = v else { return v }
            o["position"] = o["position"].map(flip)
            if let a = o["rotation"]?["y"]?.doubleValue { o["rotation"] = Self.rotation(axis == .x ? -a : 180 - a, o["rotation"]) }
            // 带贵妃位的沙发分左右两种。
            switch o["type"]?.stringValue {
            case "four-seat-sofa-left": o["type"] = "four-seat-sofa-right"
            case "four-seat-sofa-right": o["type"] = "four-seat-sofa-left"
            default: break
            }
            return .object(o)
        }
        updateFloor(floorId) { f in
            f["Rooms"] = f["Rooms"].map { rooms in
                Self.mapArray(rooms) { room in
                    guard case .object(var room) = room else { return room }
                    // 镜像会让轮廓的绕向反过来，倒序后与原来一致。
                    room["worldPositions"] = room["worldPositions"].map { rings in
                        Self.mapArray(rings) { ring in
                            guard case .array(let points) = ring else { return ring }
                            return .array(points.reversed().map(flip))
                        }
                    }
                    return .object(room)
                }
            }
            f["Opening"] = f["Opening"].map { openings in
                Self.mapArray(openings) { o in
                    guard case .object(var o) = o else { return o }
                    o["worldPositions"] = o["worldPositions"].map { Self.mapArray($0, flip) }
                    return .object(o)
                }
            }
            for list in ["Furniture", "Devices"] { f[list] = f[list].map { Self.mapArray($0, flipItem) } }
        }
        guard case .array(var lights) = raw["lights"] ?? .null else { return }
        for i in lights.indices where lights[i]["floorId"]?.stringValue == floorId || lights.count == 1 {
            guard case .object(var entry) = lights[i] else { continue }
            entry["roomLights"] = entry["roomLights"].map { rooms in
                Self.mapArray(rooms) { r in
                    guard case .object(var r) = r else { return r }
                    r["lights"] = r["lights"].map { Self.mapArray($0, flip) }
                    return .object(r)
                }
            }
            lights[i] = .object(entry)
        }
        set("lights", .array(lights))
    }

    // MARK: 原始数据的读写

    /// 楼层在原始数据里的位置。与 FloorPlan 的解析一致：没有 id 时用序号。
    private func floorIndex(_ floorId: String) -> Int? {
        raw["floors"]?.arrayValue?.indices.first { i in
            (raw["floors"]?.arrayValue?[i]["id"]?.stringValue ?? String(i)) == floorId
        }
    }

    private mutating func set(_ key: String, _ value: JSONValue) {
        guard case .object(var o) = raw else { return }
        o[key] = value
        raw = .object(o)
    }

    private mutating func updateFloor(_ floorId: String, _ change: (inout [String: JSONValue]) -> Void) {
        guard let index = floorIndex(floorId), case .array(var floors) = raw["floors"] ?? .null,
              case .object(var f) = floors[index] else { return }
        change(&f)
        floors[index] = .object(f)
        set("floors", .array(floors))
    }

    /// 在所有楼层中找到 ID 匹配的一项并修改；回调里同时给出修改前的楼层，用于判断所在房间。
    private mutating func update(_ list: String, _ id: String, key: String = "id",
                                 _ change: (inout [String: JSONValue], FloorPlan.Floor) -> Void) {
        guard let plan, case .array(let floors) = raw["floors"] ?? .null else { return }
        for (index, f) in floors.enumerated() {
            let floorId = f["id"]?.stringValue ?? String(index)
            guard let floor = plan.floors.first(where: { $0.id == floorId }),
                  f[list]?.arrayValue?.contains(where: { $0[key]?.stringValue == id }) == true else { continue }
            updateFloor(floorId) { f in
                f[list] = f[list].map { items in
                    Self.mapArray(items) { item in
                        guard item[key]?.stringValue == id, case .object(var o) = item else { return item }
                        change(&o, floor)
                        return .object(o)
                    }
                }
            }
            return
        }
    }

    private mutating func remove(_ list: String, _ id: String, key: String = "id") {
        guard case .array(let floors) = raw["floors"] ?? .null else { return }
        for (index, f) in floors.enumerated() where f[list]?.arrayValue?.contains(where: { $0[key]?.stringValue == id }) == true {
            updateFloor(f["id"]?.stringValue ?? String(index)) { f in
                f[list] = .array((f[list]?.arrayValue ?? []).filter { $0[key]?.stringValue != id })
            }
        }
    }

    private mutating func append(_ list: String, _ item: JSONValue, floor floorId: String) {
        updateFloor(floorId) { f in f[list] = .array((f[list]?.arrayValue ?? []) + [item]) }
    }

    private static func mapArray(_ v: JSONValue, _ transform: (JSONValue) -> JSONValue) -> JSONValue {
        guard case .array(let a) = v else { return v }
        return .array(a.map(transform))
    }

    /// 保留到毫米。
    private static func round(_ v: Double) -> Double { (v * 1000).rounded() / 1000 }

    private static func position(_ p: FloorPlan.Point, y: JSONValue?) -> JSONValue {
        ["x": .double(round(p.x)), "y": y ?? 0, "z": .double(round(p.z))]
    }

    private static func rotation(_ degrees: Double, _ old: JSONValue?) -> JSONValue {
        let d = (degrees.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
        return ["x": old?["x"] ?? 0, "y": .double(round(d)), "z": old?["z"] ?? 0]
    }
}

extension FloorPlan.Room {
    /// 各面墙的两端。
    public var edges: [(FloorPlan.Point, FloorPlan.Point)] {
        outline.indices.map { (outline[$0], outline[($0 + 1) % outline.count]) }
    }

    struct Bounds: Equatable { let minX, maxX, minZ, maxZ: Double }

    var bounds: Bounds {
        Bounds(minX: outline.map(\.x).min()!, maxX: outline.map(\.x).max()!, minZ: outline.map(\.z).min()!, maxZ: outline.map(\.z).max()!)
    }
}

extension FloorPlan.Floor {
    /// 离 p 最近的墙上的点。
    /// 门窗两端离墙角（墙的交接处）至少留出的距离：半个墙厚再多留一点。
    static let openingMargin = 0.1

    /// 门窗能放的位置：整个落在一段墙内，两端不碰墙角和墙的交接处（各段墙已在交接处断开）。
    /// 优先放得下原宽度的墙；都放不下时用离得最近的墙并收窄，墙太短（不到 0.3 米）则不放。
    /// prefer 为门窗当前所在的墙：拖动时留在这面墙上，指针明显靠近别的墙才换过去。
    public func openingSpot(near p: FloorPlan.Point, width: Double,
                            prefer: (from: FloorPlan.Point, to: FloorPlan.Point)? = nil) -> (point: FloorPlan.Point, width: Double)? {
        let m = Self.openingMargin
        var best: (point: FloorPlan.Point, width: Double, score: Double)?
        for (a, b) in wallSegments {
            let l = a.distance(to: b), w = min(width, l - 2 * m)
            guard w >= 0.3 else { continue }
            let ux = (b.x - a.x) / l, uz = (b.z - a.z) / l
            let t = min(max((p.x - a.x) * ux + (p.z - a.z) * uz, m + w / 2), l - m - w / 2)
            let q = FloorPlan.Point(x: a.x + ux * t, z: a.z + uz * t)
            // 放不下原宽度的墙排在后面。
            let current = prefer.map { a.distance(to: $0.from) < 0.01 && b.distance(to: $0.to) < 0.01 } ?? false
            let score = q.distance(to: p) + (w < width - 0.001 ? 1000 : 0) - (current ? 0.6 : 0)
            if best == nil || score < best!.score { best = (q, w, score) }
        }
        return best.map { ($0.point, $0.width) }
    }

    public func nearestWallPoint(to p: FloorPlan.Point) -> (point: FloorPlan.Point, distance: Double)? {
        var best: (point: FloorPlan.Point, distance: Double)?
        for (a, b) in wallSegments {
            let dx = b.x - a.x, dz = b.z - a.z, l = dx * dx + dz * dz
            let t = l == 0 ? 0 : max(0, min(1, ((p.x - a.x) * dx + (p.z - a.z) * dz) / l))
            let q = FloorPlan.Point(x: a.x + t * dx, z: a.z + t * dz)
            if best == nil || q.distance(to: p) < best!.distance { best = (q, q.distance(to: p)) }
        }
        return best
    }

    /// 墙上某点两侧的房间。
    public func rooms(around p: FloorPlan.Point) -> [String] {
        rooms.filter { room in room.edges.contains { segmentDistance(p, $0.0, $0.1) < 0.05 } }.map(\.id)
    }

    /// 所有房间的墙角，同一位置只算一次。
    public var corners: [FloorPlan.Point] {
        var seen = Set<[Int]>()
        return rooms.flatMap(\.outline).filter { seen.insert([Int(($0.x * 100).rounded()), Int(($0.z * 100).rounded())]).inserted }
    }
}
