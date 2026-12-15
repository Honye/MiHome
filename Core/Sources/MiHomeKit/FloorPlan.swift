import Foundation

/// 在米家 App 中创建的 3D 户型。坐标为俯视平面上的 x、z，单位近似为米。
public struct FloorPlan: Codable, Hashable, Sendable {
    public struct Point: Codable, Hashable, Sendable {
        public var x, z: Double
        public init(x: Double, z: Double) { self.x = x; self.z = z }
        public func distance(to p: Point) -> Double { hypot(x - p.x, z - p.z) }
    }

    public struct Room: Codable, Hashable, Sendable, Identifiable {
        /// 已在米家 App 中关联的房间，与家庭里的房间 ID 相同；否则是随机编号。
        public let id: String
        public let name: String
        public let outline: [Point]
    }

    /// 框选出的矩形区域，用来表示没有墙的空间，如客厅里的餐厅。
    /// 米家的户型没有区域，只由本应用保存在本机，不写入米家云。
    public struct Zone: Codable, Hashable, Sendable, Identifiable {
        /// 四条边，顺序与 area.edges 一致。
        public enum Edge: Hashable, Sendable, CaseIterable { case minZ, maxX, maxZ, minX }

        /// 最短的边长。
        public static let minimumSide = 0.3

        public let id: String
        public let floorId: String
        /// 关联的米家房间。
        public var roomId: String?
        public internal(set) var minX, maxX, minZ, maxZ: Double

        /// 由对角的两点生成，任一边太短时返回 nil。
        public init?(id: String, floorId: String, from a: Point, to b: Point) {
            guard abs(a.x - b.x) > Self.minimumSide - 1e-6, abs(a.z - b.z) > Self.minimumSide - 1e-6 else { return nil }
            self.id = id
            self.floorId = floorId
            (minX, maxX, minZ, maxZ) = (min(a.x, b.x), max(a.x, b.x), min(a.z, b.z), max(a.z, b.z))
        }

        public var width: Double { maxX - minX }
        public var depth: Double { maxZ - minZ }
        public var center: Point { .init(x: (minX + maxX) / 2, z: (minZ + maxZ) / 2) }

        /// 当作房间使用，以便共用轮廓和边的计算。
        public var area: Room {
            Room(id: id, name: "", outline: [.init(x: minX, z: minZ), .init(x: maxX, z: minZ), .init(x: maxX, z: maxZ), .init(x: minX, z: maxZ)])
        }

        public func contains(_ p: Point) -> Bool { p.x >= minX && p.x <= maxX && p.z >= minZ && p.z <= maxZ }
    }

    /// 不围成房间的一段直墙，如隔断、玄关墙。多段首尾相接可以拼成折线。
    /// 米家的户型没有这种墙，与区域一样只保存在本机；上面不能放门窗，也不计入 Floor.wallSegments。
    public struct Partition: Codable, Hashable, Sendable, Identifiable {
        public enum End: Hashable, Sendable, CaseIterable { case from, to }

        public static let minimumLength = 0.3

        public let id: String
        public let floorId: String
        public internal(set) var from, to: Point

        /// 太短时返回 nil。
        public init?(id: String, floorId: String, from: Point, to: Point) {
            guard from.distance(to: to) > Self.minimumLength - 1e-6 else { return nil }
            self.id = id
            self.floorId = floorId
            self.from = from
            self.to = to
        }

        public var length: Double { from.distance(to: to) }
        public var center: Point { .init(x: (from.x + to.x) / 2, z: (from.z + to.z) / 2) }
        public func point(_ end: End) -> Point { end == .from ? from : to }
    }

    public struct Opening: Codable, Hashable, Sendable, Identifiable {
        public let id: String
        /// 门窗所在墙两侧的房间。
        public let hosts: [String]
        public let isDoor: Bool
        public let center: Point
        public let width, height: Double
        /// 下沿离地高度。
        public let sill: Double
    }

    /// 家具。朝向为 0 时正面朝 +z、背面贴 -z 一侧的墙；旋转从上往下看顺时针为正，单位为度。
    public struct Furniture: Codable, Hashable, Sendable, Identifiable {
        public let id: String
        public let type: String
        public let name: String
        /// 所在房间。
        public let roomId: String?
        public let center: Point
        public let rotation: Double
        public let scaleX, scaleZ: Double
    }

    /// 摆放在户型中的米家设备。
    public struct PlacedDevice: Codable, Hashable, Sendable {
        public let did: String
        /// 户型中的设备种类，如 curtain、air-conditioner，与设备的能力描述类别不完全相同。
        public let type: String
        /// 同一种类下的样式，例如窗帘 3 为布帘、5 为纱帘。
        public let variant: Int
        public let center: Point
        /// 离地高度。
        public let elevation: Double
        public let rotation: Double

        /// 米家户型能显示的设备种类及其摆放方式（MiHome3D.bundle/AllConfig.json），第一种为默认：
        /// 0 落地、1 台面、2 挂墙、3 窗户、4 门、6 吊顶。种类名与设备能力描述的类别相同。
        public static let placeTypes: [String: [Int]] = [
            "air-conditioner": [0, 2], "air-condition-outlet": [0, 2], "air-fresh": [2], "air-purifier": [0],
            "camera": [1, 2], "dehumidifier": [0, 1], "fan": [0, 1], "fridge": [0], "heater": [0], "humidifier": [0, 1],
            "vacuum": [0], "washer": [0], "lock": [4], "video-doorbell": [4], "curtain": [3], "air-fryer": [1],
            "cooker": [1], "health-pot": [1], "television": [2], "tv-box": [2], "router": [1], "airer": [6],
            "water-heater": [2], "fish-tank": [1], "hood": [2], "kettle": [1], "microwave-oven": [1],
            "projector": [0, 1, 2], "pet-feeder": [0], "water-dispenser": [1], "dishwasher": [0],
            "pet-drinking-fountain": [0], "diffuser": [1], "oven": [1], "juicer": [1], "pressure-cooker": [1],
            "induction-cooker": [1], "dryer": [0], "speaker": [1],
        ]
    }

    public struct Floor: Codable, Hashable, Sendable, Identifiable {
        public let id: String
        public let name: String
        public let rooms: [Room]
        public let openings: [Opening]
        public let furniture: [Furniture]
        public let devices: [PlacedDevice]
    }

    public let floors: [Floor]
    public let wallHeight: Double
    /// 云端返回的原始数据。编辑时在它上面按 ID 修改，未识别的字段原样保留。
    public let raw: JSONValue

    /// 没有可显示的房间时返回 nil。个别字段缺失或无法识别时只跳过该项。
    public init?(_ json: JSONValue) {
        raw = json
        func point(_ v: JSONValue?) -> Point? {
            guard let x = v?["x"]?.doubleValue, let z = v?["z"]?.doubleValue, x.isFinite, z.isFinite else { return nil }
            return Point(x: x, z: z)
        }
        func positive(_ v: JSONValue?) -> Double? { v?.doubleValue.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } }
        floors = (json["floors"]?.arrayValue ?? []).enumerated().compactMap { index, f in
            let rooms: [Room] = (f["Rooms"]?.arrayValue ?? []).compactMap { r in
                guard let id = r["id"]?.stringValue,
                      let outline = r["worldPositions"]?.arrayValue?.first?.arrayValue?.compactMap(point), outline.count >= 3
                else { return nil }
                return Room(id: id, name: r["name"]?.stringValue ?? "", outline: outline)
            }
            guard !rooms.isEmpty else { return nil }
            let openings: [Opening] = (f["Opening"]?.arrayValue ?? []).compactMap { o in
                guard let center = point(o["worldPositions"]?.arrayValue?.first),
                      let width = positive(o["width"]), let height = positive(o["height"]) else { return nil }
                return Opening(id: o["id"]?.stringValue ?? "", hosts: o["hosts"]?.arrayValue?.compactMap(\.stringValue) ?? [],
                               isDoor: o["type"]?.stringValue == "Door", center: center, width: width, height: height,
                               sill: max(0, o["ypos"]?.doubleValue ?? 0))
            }
            let furniture: [Furniture] = (f["Furniture"]?.arrayValue ?? []).compactMap { i in
                guard let type = i["type"]?.stringValue, let center = point(i["position"]) else { return nil }
                return Furniture(id: i["id"]?.stringValue ?? "", type: type, name: i["name"]?.stringValue ?? "", roomId: i["hostId"]?.stringValue, center: center,
                                 rotation: i["rotation"]?["y"]?.doubleValue ?? 0,
                                 scaleX: positive(i["scale"]?["x"]) ?? 1, scaleZ: positive(i["scale"]?["z"]) ?? 1)
            }
            let devices: [PlacedDevice] = (f["Devices"]?.arrayValue ?? []).compactMap { i in
                guard let did = i["did"]?.stringValue, let type = i["type"]?.stringValue, let center = point(i["position"]) else { return nil }
                return PlacedDevice(did: did, type: type, variant: Int(i["curType"]?.intValue ?? 0), center: center,
                                    elevation: max(0, i["position"]?["y"]?.doubleValue ?? 0), rotation: i["rotation"]?["y"]?.doubleValue ?? 0)
            }
            let id = f["id"]?.stringValue ?? String(index)
            let name = f["floorName"]?.stringValue ?? ""
            return Floor(id: id, name: name.isEmpty ? "\(index + 1) 层" : name,
                         rooms: rooms, openings: openings, furniture: furniture, devices: devices)
        }
        guard !floors.isEmpty else { return nil }
        wallHeight = positive(json["settings"]?["wallsHeight"]) ?? 2
    }

    // 缓存中只存原始数据，读取时重新解析，两者不会不一致。
    public init(from decoder: Decoder) throws {
        let raw = try JSONValue(from: decoder)
        guard let plan = FloorPlan(raw) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "无法识别的户型"))
        }
        self = plan
    }

    public func encode(to encoder: Encoder) throws { try raw.encode(to: encoder) }

    /// 保存后从云端读回的户型是否与提交的一致。
    /// 不比较灯位 lights：房间有变化时，米家服务器会按新的房间重新计算。
    public func matches(submitted: JSONValue) -> Bool {
        guard case .object(var saved) = raw, case .object(var sent) = submitted else { return false }
        saved["lights"] = nil
        sent["lights"] = nil
        return JSONValue.object(saved).isEquivalent(to: .object(sent))
    }

    /// 户型房间对应的米家房间。手动选择优先，空字符串表示明确不关联；其次按 ID，再按唯一的同名房间。
    public static func linkedRoomId(for room: Room, in home: Home, chosen: String?) -> String? {
        if chosen == "" { return nil }
        if let chosen, home.rooms.contains(where: { $0.id == chosen }) { return chosen }
        if home.rooms.contains(where: { $0.id == room.id }) { return room.id }
        let same = home.rooms.filter { !room.name.isEmpty && $0.name == room.name }
        return same.count == 1 ? same[0].id : nil
    }
}

extension FloorPlan {
    /// 把物体自身坐标（x 向右、z 向正面）换算到户型坐标。rotation 为度，从上往下看顺时针为正。
    public static func place(_ local: Point, at center: Point, rotation: Double) -> Point {
        let a = rotation * .pi / 180
        return Point(x: center.x + local.x * cos(a) + local.z * sin(a), z: center.z - local.x * sin(a) + local.z * cos(a))
    }
}

extension FloorPlan.Furniture {
    /// 可以添加的家具种类及默认名称，均有专门的模型。
    /// 米家 App 可添加的家具，顺序与名称同米家 App（MiHome3D.bundle/AllConfig.json）。
    public static let catalog: [(type: String, name: String)] = [
        ("dinner-table-4", "小餐桌"), ("desk", "书桌"), ("dinner-table-6", "大餐桌"), ("tea-table", "茶几"),
        ("bedside-table", "床头柜"), ("toilet", "马桶"), ("double-bed", "双人床"), ("single-bed", "单人床"),
        ("child-bed", "儿童床"), ("single-sofa", "单人沙发"), ("three-seat-sofa", "三座沙发"),
        ("four-seat-sofa-left", "四座沙发"), ("four-seat-sofa-right", "四座沙发"), ("sink", "水槽柜"),
        ("cupboard-universal", "橱柜"), ("cupboard-stove", "灶台柜"), ("low-cabinet", "矮柜"), ("high-cabinet", "高柜"),
        ("table-universal", "通用台"), ("TV-cabinet", "电视柜"),
    ]

    /// 米家提供的家具图标。
    public static func iconURL(of type: String) -> URL? {
        URL(string: "https://floorplan-data.cnbj1.mi-fds.com/floorplan-data/icon/furniture-\(type).png")
    }

    /// 沙发的座位数。
    static func seats(_ type: String) -> Int {
        type.contains("four") ? 3 : type.contains("three") ? 3 : type.contains("single") ? 1 : 2
    }

    /// 模型在自身坐标中的占地，宽沿 x、深沿 z，未计缩放。
    public static func footprint(of type: String) -> (width: Double, depth: Double) {
        switch type {
        case let t where t.hasPrefix("four-seat-sofa"): (2.46, 1.6)
        case let t where t.contains("sofa"): (Double(seats(t)) * 0.62 + 0.3, 0.9)
        case "child-bed": (1.1, 1.75)
        case let t where t.contains("bed") && !t.contains("bedside"): ((t.contains("single") ? 1.2 : 1.8) + 0.1, 2.1)
        case "dinner-table-6": (1.8, 1.7)
        case let t where t.contains("dinner"): (1.3, 1.7)
        case "desk": (1.2, 0.95)
        case "tea-table": (1.1, 0.55)
        case "TV-cabinet": (1.8, 0.42)
        case "high-cabinet": (0.8, 0.4)
        case "low-cabinet": (0.8, 0.4)
        case "bedside-table": (0.45, 0.4)
        case "cupboard-universal", "cupboard-stove", "sink": (0.8, 0.6)
        case "table-universal": (0.4, 0.4)
        case "toilet": (0.42, 0.7)
        default: (0.6, 0.6)
        }
    }

    /// 俯视时是否压在这个点上。
    public func covers(_ p: FloorPlan.Point, margin: Double = 0.05) -> Bool {
        let size = Self.footprint(of: type), a = -rotation * .pi / 180
        // 转回家具自身坐标：place 的逆变换。
        let dx = p.x - center.x, dz = p.z - center.z
        let lx = dx * cos(a) + dz * sin(a), lz = -dx * sin(a) + dz * cos(a)
        return abs(lx) <= size.width * scaleX / 2 + margin && abs(lz) <= size.depth * scaleZ / 2 + margin
    }
}

extension FloorPlan.Room {
    public func contains(_ p: FloorPlan.Point) -> Bool {
        var inside = false
        var b = outline[outline.count - 1]
        for a in outline {
            if (a.z > p.z) != (b.z > p.z), p.x < (b.x - a.x) * (p.z - a.z) / (b.z - a.z) + a.x { inside.toggle() }
            b = a
        }
        return inside
    }

    /// 到最近一面墙的距离。
    public func distanceToWall(from p: FloorPlan.Point) -> Double {
        var d = Double.infinity, b = outline[outline.count - 1]
        for a in outline { d = min(d, segmentDistance(p, a, b)); b = a }
        return d
    }
}

extension Sequence where Element == FloorPlan.Zone {
    /// 这个点所在的区域，重叠时取面积最小的。
    public func zone(at p: FloorPlan.Point) -> FloorPlan.Zone? {
        filter { $0.contains(p) }.min { $0.width * $0.depth < $1.width * $1.depth }
    }
}

/// 线段 ab 上离 p 最近的点。
func nearestPoint(to p: FloorPlan.Point, _ a: FloorPlan.Point, _ b: FloorPlan.Point) -> FloorPlan.Point {
    let dx = b.x - a.x, dz = b.z - a.z, l = dx * dx + dz * dz
    let t = l == 0 ? 0 : max(0, min(1, ((p.x - a.x) * dx + (p.z - a.z) * dz) / l))
    return FloorPlan.Point(x: a.x + t * dx, z: a.z + t * dz)
}

func segmentDistance(_ p: FloorPlan.Point, _ a: FloorPlan.Point, _ b: FloorPlan.Point) -> Double {
    p.distance(to: nearestPoint(to: p, a, b))
}

/// 墙面上的一块竖直矩形。
public struct WallPanel: Hashable, Sendable {
    public enum Kind: Hashable, Sendable { case wall, glass }
    public let kind: Kind
    public let from, to: FloorPlan.Point
    public let bottom, top: Double
}

extension FloorPlan.Floor {
    /// 所有墙段。相邻房间共用的墙只保留一份，否则半透明墙面会叠加两次。
    public var wallSegments: [(from: FloorPlan.Point, to: FloorPlan.Point)] {
        let tolerance = 0.01
        let corners = rooms.flatMap(\.outline)
        struct Key: Hashable { let a, b: [Int] }
        var seen = Set<Key>(), out: [(from: FloorPlan.Point, to: FloorPlan.Point)] = []
        for room in rooms {
            var a = room.outline[room.outline.count - 1]
            for b in room.outline {
                defer { a = b }
                let length = a.distance(to: b)
                guard length > tolerance else { continue }
                // 在落于这面墙上的其他墙角处断开，部分重合的墙才能识别出来。
                let cuts = corners.filter { segmentDistance($0, a, b) < tolerance }
                    .map { (($0.x - a.x) * (b.x - a.x) + ($0.z - a.z) * (b.z - a.z)) / length }
                var last = 0.0
                for cut in (cuts + [length]).sorted() where cut - last > tolerance {
                    func at(_ d: Double) -> FloorPlan.Point { .init(x: a.x + (b.x - a.x) * d / length, z: a.z + (b.z - a.z) * d / length) }
                    let from = at(last), to = at(cut)
                    last = cut
                    func key(_ p: FloorPlan.Point) -> [Int] { [Int((p.x * 50).rounded()), Int((p.z * 50).rounded())] }
                    let ends = [key(from), key(to)].sorted { $0.lexicographicallyPrecedes($1) }
                    if seen.insert(Key(a: ends[0], b: ends[1])).inserted { out.append((from, to)) }
                }
            }
        }
        return out
    }

    /// 经过某点的墙段，例如门窗所在的墙。
    public func wallSegment(at p: FloorPlan.Point) -> (from: FloorPlan.Point, to: FloorPlan.Point)? {
        wallSegments.first { a, b in
            let l = a.distance(to: b), dx = p.x - a.x, dz = p.z - a.z
            let along = (dx * (b.x - a.x) + dz * (b.z - a.z)) / l
            return abs(dx * (b.z - a.z) - dz * (b.x - a.x)) / l < 0.1 && along >= -0.01 && along <= l + 0.01
        }
    }

    /// 某个房间四周的墙面，门窗处同样留出开口。
    public func wallPanels(of room: FloorPlan.Room, height: Double) -> [WallPanel] {
        FloorPlan.Floor(id: id, name: name, rooms: [room], openings: openings, furniture: [], devices: [])
            .wallPanels(height: height)
    }

    /// 在门窗处留出开口的墙面；窗口处另有玻璃。
    public func wallPanels(height: Double) -> [WallPanel] {
        wallSegments.flatMap { a, b -> [WallPanel] in
            let length = a.distance(to: b)
            func at(_ d: Double) -> FloorPlan.Point { .init(x: a.x + (b.x - a.x) * d / length, z: a.z + (b.z - a.z) * d / length) }
            var holes: [(start: Double, end: Double, opening: FloorPlan.Opening)] = []
            for o in openings {
                // 开口以中心定位；先判断中心是否在这面墙所在的直线上，开口可能跨越两段墙。
                let along = ((o.center.x - a.x) * (b.x - a.x) + (o.center.z - a.z) * (b.z - a.z)) / length
                let off = abs((o.center.x - a.x) * (b.z - a.z) - (o.center.z - a.z) * (b.x - a.x)) / length
                let start = max(0, along - o.width / 2), end = min(length, along + o.width / 2)
                if off < 0.1, end - start > 0.01 { holes.append((start, end, o)) }
            }
            holes.sort { $0.start < $1.start }
            var panels: [WallPanel] = [], last = 0.0
            for h in holes where h.end > last {
                let start = max(h.start, last)
                if start > last { panels.append(.init(kind: .wall, from: at(last), to: at(start), bottom: 0, top: height)) }
                let sill = min(height, h.opening.sill), head = min(height, h.opening.sill + h.opening.height)
                if !h.opening.isDoor {
                    if sill > 0.02 { panels.append(.init(kind: .wall, from: at(start), to: at(h.end), bottom: 0, top: sill)) }
                    if head > sill { panels.append(.init(kind: .glass, from: at(start), to: at(h.end), bottom: sill, top: head)) }
                }
                if height > head { panels.append(.init(kind: .wall, from: at(start), to: at(h.end), bottom: head, top: height)) }
                last = h.end
            }
            if length - last > 0.001 { panels.append(.init(kind: .wall, from: at(last), to: b, bottom: 0, top: height)) }
            return panels
        }
    }
}
