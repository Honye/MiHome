import Foundation

/// 在米家 App 中创建的 3D 户型。坐标为俯视平面上的 x、z，单位近似为米。
public struct FloorPlan: Codable, Hashable, Sendable {
    public struct Point: Codable, Hashable, Sendable {
        public var x, z: Double
        public init(x: Double, z: Double) { self.x = x; self.z = z }
        func distance(to p: Point) -> Double { hypot(x - p.x, z - p.z) }
    }

    public struct Room: Codable, Hashable, Sendable, Identifiable {
        /// 已在米家 App 中关联的房间，与家庭里的房间 ID 相同；否则是随机编号。
        public let id: String
        public let name: String
        public let outline: [Point]
    }

    public struct Opening: Codable, Hashable, Sendable {
        public let isDoor: Bool
        public let center: Point
        public let width, height: Double
        /// 下沿离地高度。
        public let sill: Double
    }

    public struct Furniture: Codable, Hashable, Sendable {
        public let type: String
        public let center: Point
        /// 绕竖直轴的角度；从上往下看顺时针为正。
        public let rotation: Double
        public let scaleX, scaleZ: Double
    }

    public struct Floor: Codable, Hashable, Sendable, Identifiable {
        public let id: String
        public let name: String
        public let rooms: [Room]
        public let openings: [Opening]
        public let furniture: [Furniture]
    }

    public let floors: [Floor]
    public let wallHeight: Double

    /// 没有可显示的房间时返回 nil。个别字段缺失或无法识别时只跳过该项。
    public init?(_ json: JSONValue) {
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
                return Opening(isDoor: o["type"]?.stringValue == "Door", center: center, width: width, height: height,
                               sill: max(0, o["ypos"]?.doubleValue ?? 0))
            }
            let furniture: [Furniture] = (f["Furniture"]?.arrayValue ?? []).compactMap { i in
                guard let type = i["type"]?.stringValue, let center = point(i["position"]) else { return nil }
                return Furniture(type: type, center: center, rotation: i["rotation"]?["y"]?.doubleValue ?? 0,
                                 scaleX: positive(i["scale"]?["x"]) ?? 1, scaleZ: positive(i["scale"]?["z"]) ?? 1)
            }
            let name = f["floorName"]?.stringValue ?? ""
            return Floor(id: f["id"]?.stringValue ?? String(index), name: name.isEmpty ? "\(index + 1) 层" : name,
                         rooms: rooms, openings: openings, furniture: furniture)
        }
        guard !floors.isEmpty else { return nil }
        wallHeight = positive(json["settings"]?["wallsHeight"]) ?? 2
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

    /// 离各面墙最远的室内位置，用来放名称；凹形房间的几何中心可能落在室外。
    public var labelPoint: FloorPlan.Point {
        let xs = outline.map(\.x), zs = outline.map(\.z)
        let x0 = xs.min()!, x1 = xs.max()!, z0 = zs.min()!, z1 = zs.max()!
        var best = outline[0], distance = -1.0
        for i in 1..<32 {
            for j in 1..<32 {
                let p = FloorPlan.Point(x: x0 + (x1 - x0) * Double(i) / 32, z: z0 + (z1 - z0) * Double(j) / 32)
                guard contains(p) else { continue }
                var d = Double.infinity, b = outline[outline.count - 1]
                for a in outline { d = min(d, segmentDistance(p, a, b)); b = a }
                // 同样远时取靠近外框中心的，避免长条房间的名称偏向一端。
                d -= 0.01 * hypot(p.x - (x0 + x1) / 2, p.z - (z0 + z1) / 2)
                if d > distance { distance = d; best = p }
            }
        }
        return best
    }
}

private func segmentDistance(_ p: FloorPlan.Point, _ a: FloorPlan.Point, _ b: FloorPlan.Point) -> Double {
    let dx = b.x - a.x, dz = b.z - a.z, l = dx * dx + dz * dz
    let t = l == 0 ? 0 : max(0, min(1, ((p.x - a.x) * dx + (p.z - a.z) * dz) / l))
    return p.distance(to: FloorPlan.Point(x: a.x + t * dx, z: a.z + t * dz))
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
