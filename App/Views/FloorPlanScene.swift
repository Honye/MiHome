import AppKit
import CoreImage
import MiHomeKit
import SceneKit
import SwiftUI

/// 环绕户型的透视镜头。场景与叠加的设备图标共用同一套投影，位置才能对齐。
struct FloorPlanCamera: Equatable {
    /// 默认角度与米家 App 一致。
    var yaw = -Double.pi / 4
    var pitch = 0.62
    var zoom = 1.0

    static let pitches = 0.25...(Double.pi / 2 - 0.02)
    static let zooms = 0.7...3.0
    /// 竖直方向的视角，单位为度。视角小，透视变形就轻。
    static let fieldOfView = 28.0
    private static var tangent: Double { tan(fieldOfView / 2 * .pi / 180) }

    private var back: SIMD3<Double> { [cos(pitch) * cos(yaw), sin(pitch), cos(pitch) * sin(yaw)] }
    private var right: SIMD3<Double> { [sin(yaw), 0, -cos(yaw)] }
    private var up: SIMD3<Double> { [-sin(pitch) * cos(yaw), cos(pitch), -sin(pitch) * sin(yaw)] }

    /// 镜头对准的位置和距离：按当前角度把所有墙角放进画面、居中并留出边距。
    /// 按实际墙角计算，透视下近处放大的部分也不会出画；旋转时大小随角度略有变化。
    private func framing(_ bounds: FloorPlanBounds, _ size: CGSize) -> (target: SIMD3<Double>, distance: Double) {
        let fill = 0.92, vertical = Self.tangent * fill, horizontal = Self.tangent * max(0.1, size.width / max(1, size.height)) * fill
        func distance(to target: SIMD3<Double>) -> Double {
            bounds.corners.reduce(0) { needed, p in
                let v = p - target, toward = (v * back).sum()
                return max(needed, toward + abs((v * right).sum()) / horizontal, toward + abs((v * up).sum()) / vertical)
            }
        }
        // 先按几何中心取景，再把画面上的范围居中，最后按新的中心收紧。
        let first = distance(to: bounds.center)
        var x = (lo: Double.infinity, hi: -Double.infinity), y = x
        for p in bounds.corners {
            let v = p - bounds.center, depth = first - (v * back).sum()
            let u = (v * right).sum() / depth, w = (v * up).sum() / depth
            x = (min(x.lo, u), max(x.hi, u)); y = (min(y.lo, w), max(y.hi, w))
        }
        let target = bounds.center + right * ((x.lo + x.hi) / 2 * first) + up * ((y.lo + y.hi) / 2 * first)
        return (target, distance(to: target) / zoom)
    }

    private func eye(_ bounds: FloorPlanBounds, _ size: CGSize) -> SIMD3<Double> {
        let f = framing(bounds, size)
        return f.target + back * f.distance
    }

    private func focal(_ size: CGSize) -> Double { size.height / 2 / Self.tangent }

    func project(_ p: FloorPlan.Point, y: Double = 0, _ bounds: FloorPlanBounds, _ size: CGSize) -> CGPoint {
        let v = SIMD3(p.x, y, -p.z) - eye(bounds, size)
        let depth = max(0.01, -(v * back).sum()), f = focal(size)
        return CGPoint(x: size.width / 2 + (v * right).sum() / depth * f, y: size.height / 2 - (v * up).sum() / depth * f)
    }

    /// 画面上一点所指的地面位置；指向地平线以上时为 nil。
    func ground(at s: CGPoint, _ bounds: FloorPlanBounds, _ size: CGSize) -> FloorPlan.Point? {
        let f = focal(size), eye = eye(bounds, size)
        let ray = -back + right * ((s.x - size.width / 2) / f) + up * ((size.height / 2 - s.y) / f)
        guard ray.y < -1e-6 else { return nil }
        let hit = eye + ray * (-eye.y / ray.y)
        return .init(x: hit.x, z: -hit.z)
    }

    func transform(_ bounds: FloorPlanBounds, _ size: CGSize) -> simd_float4x4 {
        func column(_ v: SIMD3<Double>, _ w: Float) -> SIMD4<Float> { SIMD4(SIMD3<Float>(v), w) }
        return simd_float4x4(column(right, 0), column(up, 0), column(back, 0), column(eye(bounds, size), 1))
    }
}

/// 场景坐标中的范围。户型数据来自左手坐标系，场景里 z 取反。
struct FloorPlanBounds: Equatable {
    let center: SIMD3<Double>
    /// 墙角在地面和墙顶的位置。
    let corners: [SIMD3<Double>]

    init(_ floor: FloorPlan.Floor, partitions: [FloorPlan.Partition] = [], height: Double) {
        let points = floor.rooms.flatMap(\.outline) + partitions.flatMap { [$0.from, $0.to] }
        let x = (points.map(\.x).min()! + points.map(\.x).max()!) / 2, z = (points.map(\.z).min()! + points.map(\.z).max()!) / 2
        center = [x, height / 2, -z]
        var seen = Set<[Int]>()
        // 墙顶再高一点，给设备图标留位置。
        corners = points.filter { seen.insert([Int(($0.x * 50).rounded()), Int(($0.z * 50).rounded())]).inserted }
            .flatMap { [SIMD3($0.x, 0, -$0.z), SIMD3($0.x, height + 0.3, -$0.z)] }
    }
}

/// 场景中随设备状态变化的部分。
struct FloorPlanLook: Equatable {
    struct Device: Equatable {
        var isOn = false
        /// 窗帘打开的比例，0 为完全关闭；未知时为 nil。
        var openness: Double?
    }
    /// 有灯亮着的房间和区域。
    var lit: Set<String> = []
    /// 选中的房间或区域。
    var selectedRoom: String?
    var devices: [String: Device] = [:]
}

/// 夜间风格的配色，不随系统外观变化。
/// 户型配色。白天是浅蓝色调、墙面近白；夜晚是深蓝色调、墙面泛紫光。
struct FloorPlanPalette {
    static func rgb(_ hex: Int) -> NSColor {
        NSColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
    }
    let floor, slabSide, wall, edge, frame, furniture, cushion, screen, device, curtain, ambient: NSColor
    /// 墙面两侧的不透明度。
    let wallAlpha: (CGFloat, CGFloat)
    /// 开灯房间的灯光色。
    let litFloor, litWall, litEdge, litFurniture, litCushion: NSColor
    /// 画布背景，从上到下。
    let background: LinearGradient

    static let night = FloorPlanPalette(
        floor: rgb(0x1E2045), slabSide: rgb(0x4A4D9C), wall: rgb(0x8387DE), edge: rgb(0xB9BCFF), frame: rgb(0xD2D4FF),
        furniture: rgb(0x363970), cushion: rgb(0x44488A), screen: rgb(0x101127), device: rgb(0xE9EAF8), curtain: rgb(0xA9ACF6),
        ambient: rgb(0x9FA3E8), wallAlpha: (0.24, 0.14),
        litFloor: rgb(0xC4AC99), litWall: rgb(0xDCC5B1), litEdge: rgb(0xEEDDCB), litFurniture: rgb(0xA08A7E), litCushion: rgb(0xB49D90),
        background: LinearGradient(colors: [Color(red: 0.03, green: 0.03, blue: 0.09), Color(red: 0.15, green: 0.16, blue: 0.32)],
                                   startPoint: .top, endPoint: .bottom))

    static let day = FloorPlanPalette(
        floor: rgb(0x7380AD), slabSide: rgb(0x9AA8D2), wall: rgb(0xE4E9F7), edge: rgb(0xEEF1FB), frame: rgb(0xF4F6FC),
        furniture: rgb(0x8890B2), cushion: rgb(0x99A1C1), screen: rgb(0x2B3047), device: rgb(0xF6F7FB), curtain: rgb(0xF1F3FA),
        ambient: rgb(0xD5DCF2), wallAlpha: (0.32, 0.2),
        litFloor: rgb(0xD8CCC6), litWall: rgb(0xE9DED7), litEdge: rgb(0xF1E8E2), litFurniture: rgb(0x9E95A2), litCushion: rgb(0xB0A7B3),
        background: LinearGradient(colors: [Color(red: 0.24, green: 0.35, blue: 0.59), Color(red: 0.45, green: 0.54, blue: 0.76)],
                                   startPoint: .top, endPoint: .bottom))

    /// 6 点到 18 点算白天。
    static func isDay(_ date: Date) -> Bool { (6..<18).contains(Calendar.current.component(.hour, from: date)) }
}

/// 一层楼的 3D 场景。只有状态变化时才改动材质，画面静止时不重绘。
@MainActor
final class FloorPlanScene {
    let scene = SCNScene()
    let cameraNode = SCNNode()
    private let floor: FloorPlan.Floor
    /// 无墙区域，大的在前。
    private let zones: [FloorPlan.Zone]
    private let height: Double
    private var zonePatches: [String: (node: SCNNode, material: SCNMaterial)] = [:]
    private var floors: [String: SCNMaterial] = [:]
    /// 每件家具的材质及其平时与开灯时的颜色，按所在房间分组。
    private var furniture: [String: [(material: SCNMaterial, normal: NSColor, lit: NSColor)]] = [:]
    private var deviceMaterials: [String: SCNMaterial] = [:]
    private var curtains: [String: [(node: SCNNode, side: Double, width: Double)]] = [:]
    /// 开灯房间的暖色墙面，首次开灯时生成。
    private var litWalls: [String: SCNNode] = [:]
    /// 独立墙段的墙面和边线材质，以及两侧的房间或已关联的区域。
    private var partitions: [(face: SCNMaterial, edge: SCNMaterial, areas: Set<String>)] = []
    private var selection: SCNNode?
    private var selectedRoom: String?

    let palette: FloorPlanPalette

    init(floor: FloorPlan.Floor, zones: [FloorPlan.Zone] = [], partitions: [FloorPlan.Partition] = [], height: Double, palette: FloorPlanPalette = .night) {
        self.palette = palette
        self.floor = floor
        self.zones = zones.sorted { $0.width * $0.depth > $1.width * $1.depth }
        self.height = height
        cameraNode.camera = SCNCamera()
        cameraNode.camera?.fieldOfView = FloorPlanCamera.fieldOfView
        cameraNode.camera?.zNear = 0.5
        cameraNode.camera?.zFar = 120
        scene.rootNode.addChildNode(cameraNode)

        // 家具和设备用漫反射材质，靠这几盏灯显出体积；地面和墙不受光照影响。
        for (type, intensity, angles) in [(SCNLight.LightType.ambient, 420.0, SCNVector3Zero),
                                          (.directional, 900, SCNVector3(-1.05, 0.6, 0)),
                                          (.directional, 260, SCNVector3(-0.5, -2.4, 0))] {
            let node = SCNNode()
            node.light = SCNLight()
            node.light?.type = type
            node.light?.intensity = intensity
            node.light?.color = type == .ambient ? palette.ambient : NSColor.white
            node.eulerAngles = angles
            scene.rootNode.addChildNode(node)
        }

        for room in floor.rooms { addFloor(room) }
        for (i, zone) in self.zones.enumerated() { addZone(zone, order: i) }
        for item in floor.furniture { addFurniture(item) }
        for device in floor.devices { addDevice(device) }
        addWalls()
        for w in partitions { addPartition(w) }
    }

    func update(_ look: FloorPlanLook) {
        let accent = NSColor.controlAccentColor.usingColorSpace(.sRGB) ?? .systemBlue
        // 开灯的房间整间换成灯光色；选中的房间混入强调色并描出轮廓，两者可以同时出现。
        for (id, material) in floors {
            let base = look.lit.contains(id) ? palette.litFloor : palette.floor
            material.diffuse.contents = id == look.selectedRoom ? base.blended(withFraction: 0.3, of: accent) ?? base : base
        }
        for zone in zones {
            guard let patch = zonePatches[zone.id] else { continue }
            let isSelected = look.selectedRoom == zone.id
            // 没有关联米家房间时跟随所在房间的地面，只在选中时盖上色块。
            let source = zone.roomId != nil ? zone.id : floor.rooms.first { $0.contains(zone.center) }?.id ?? ""
            let base = look.lit.contains(source) ? palette.litFloor : palette.floor
            patch.material.diffuse.contents = isSelected ? base.blended(withFraction: 0.3, of: accent) ?? base : base
            patch.node.isHidden = zone.roomId == nil && !isSelected
        }
        for (room, items) in furniture {
            for i in items { i.material.diffuse.contents = look.lit.contains(room) ? i.lit : i.normal }
        }
        for room in floor.rooms {
            let isLit = look.lit.contains(room.id)
            if isLit, litWalls[room.id] == nil { litWalls[room.id] = outline(room, face: palette.litWall, edge: palette.litEdge) }
            litWalls[room.id]?.isHidden = !isLit
        }
        for w in partitions {
            let isLit = !w.areas.isDisjoint(with: look.lit)
            w.face.diffuse.contents = isLit ? palette.litWall : palette.wall
            w.edge.diffuse.contents = isLit ? palette.litEdge : palette.edge
        }
        if selectedRoom != look.selectedRoom {
            selection?.removeFromParentNode()
            selection = look.selectedRoom.flatMap { id in
                if let zone = zones.first(where: { $0.id == id }) { return border(zone, flat(accent), y: 0.05, thickness: 0.06) }
                return floor.rooms.first { $0.id == id }.map { outline($0, face: nil, edge: accent, lift: 0.02) }
            }
            selectedRoom = look.selectedRoom
        }
        for (did, material) in deviceMaterials {
            let isOn = look.devices[did]?.isOn == true
            material.diffuse.contents = isOn ? accent : palette.device
            material.emission.contents = isOn ? accent.withAlphaComponent(0.7) : NSColor.black
        }
        for (did, panels) in curtains {
            // 两片从窗户两侧向中间合拢；收起时保留一小段。
            let cover = max(0.14, 1 - (look.devices[did]?.openness ?? 0))
            for p in panels {
                p.node.scale.x = cover
                p.node.position.x = p.side * p.width * (1 - cover / 2)
            }
        }
    }

    // MARK: 材质

    private func flat(_ color: NSColor, alpha: CGFloat = 1) -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .constant
        m.diffuse.contents = color
        m.isDoubleSided = true
        if alpha < 1 { m.transparency = alpha; m.writesToDepthBuffer = false }
        return m
    }

    private func shaded(_ color: NSColor, alpha: CGFloat = 1) -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .lambert
        m.diffuse.contents = color
        if alpha < 1 { m.transparency = alpha; m.writesToDepthBuffer = false; m.isDoubleSided = true }
        return m
    }

    // MARK: 地面与墙

    private func addFloor(_ room: FloorPlan.Room) {
        let path = NSBezierPath()
        path.move(to: CGPoint(x: room.outline[0].x, y: room.outline[0].z))
        for p in room.outline.dropFirst() { path.line(to: CGPoint(x: p.x, y: p.z)) }
        path.close()
        let depth = 0.14
        let shape = SCNShape(path: path, extrusionDepth: depth)
        let top = flat(palette.floor), side = flat(palette.slabSide)
        shape.materials = [top, top, side]
        floors[room.id] = top
        let node = SCNNode(geometry: shape)
        node.eulerAngles.x = -.pi / 2
        node.position.y = -depth / 2
        scene.rootNode.addChildNode(node)
    }

    /// 区域只在地面上铺一块颜色、描一圈细线，没有墙。重叠的区域依次抬高一点，避免闪烁。
    private func addZone(_ zone: FloorPlan.Zone, order: Int) {
        let plane = SCNPlane(width: zone.width, height: zone.depth)
        let material = flat(palette.floor)
        plane.firstMaterial = material
        let node = SCNNode(geometry: plane)
        node.eulerAngles.x = -.pi / 2
        node.position = SCNVector3(zone.center.x, 0.01 + Double(order) * 0.003, -zone.center.z)
        scene.rootNode.addChildNode(node)
        zonePatches[zone.id] = (node, material)
        _ = border(zone, flat(palette.edge, alpha: 0.6), y: 0.03, thickness: 0.03)
    }

    /// 贴着地面的一圈边线。
    private func border(_ zone: FloorPlan.Zone, _ material: SCNMaterial, y: Double, thickness: Double) -> SCNNode {
        let group = SCNNode()
        scene.rootNode.addChildNode(group)
        for (a, b) in zone.area.edges { bar(group, a, b, y: y, thickness, material, order: 5) }
        return group
    }

    private func addWalls() {
        // 两个方向的墙深浅不同，才看得出转角。
        let faces = [flat(palette.wall, alpha: palette.wallAlpha.0), flat(palette.wall, alpha: palette.wallAlpha.1)]
        let glass = flat(palette.wall, alpha: 0.10)
        let line = flat(palette.edge), frame = flat(palette.frame, alpha: 0.85), post = flat(palette.edge, alpha: 0.45)
        let root = scene.rootNode

        for panel in floor.wallPanels(height: height) {
            let length = panel.from.distance(to: panel.to)
            let plane = SCNPlane(width: length, height: panel.top - panel.bottom)
            let alongX = abs(panel.to.x - panel.from.x) > abs(panel.to.z - panel.from.z)
            plane.firstMaterial = panel.kind == .glass ? glass : faces[alongX ? 0 : 1]
            add(plane, to: root, panel.from, panel.to, y: (panel.top + panel.bottom) / 2, order: 10)
            if panel.kind == .glass { addWindowFrame(panel, frame) }
        }
        for (a, b) in floor.wallSegments { bar(root, a, b, y: height, 0.05, line, order: 12) }
        var corners = Set<[Int]>()
        for p in floor.rooms.flatMap(\.outline) where corners.insert([Int((p.x * 50).rounded()), Int((p.z * 50).rounded())]).inserted {
            column(root, p, 0, height, 0.025, post, order: 11)
        }
        for o in floor.openings where o.isDoor {
            guard let (a, b) = span(of: o) else { continue }
            let top = min(height, o.sill + o.height)
            bar(root, a, b, y: top, 0.025, frame, order: 11)
            for p in [a, b] { column(root, p, 0, top, 0.025, frame, order: 11) }
        }
    }

    /// 不围成房间的墙段，与房间的墙同高同色。
    private func addPartition(_ w: FloorPlan.Partition) {
        let dx = w.to.x - w.from.x, dz = w.to.z - w.from.z, l = w.length
        let face = flat(palette.wall, alpha: abs(dx) > abs(dz) ? palette.wallAlpha.0 : palette.wallAlpha.1)
        let line = flat(palette.edge), root = scene.rootNode
        let plane = SCNPlane(width: l, height: height)
        plane.firstMaterial = face
        add(plane, to: root, w.from, w.to, y: height / 2, order: 10)
        bar(root, w.from, w.to, y: height, 0.05, line, order: 12)
        for p in [w.from, w.to] { column(root, p, 0, height, 0.025, flat(palette.edge, alpha: 0.45), order: 11) }
        // 墙段两侧稍远处各取一点，看它挨着哪些房间或已关联的区域。
        let linked = zones.filter { $0.roomId != nil }
        let areas = [0.1, -0.1].compactMap { d -> String? in
            let p = FloorPlan.Point(x: w.center.x - dz / l * d, z: w.center.z + dx / l * d)
            return linked.zone(at: p)?.id ?? floor.rooms.first { $0.contains(p) }?.id
        }
        partitions.append((face, line, Set(areas)))
    }

    /// 窗框与竖向分格，宽窗分成多扇。
    private func addWindowFrame(_ panel: WallPanel, _ m: SCNMaterial) {
        let root = scene.rootNode, length = panel.from.distance(to: panel.to)
        for y in [panel.bottom, panel.top] { bar(root, panel.from, panel.to, y: y, 0.03, m, order: 11) }
        let panes = max(2, Int((length / 0.45).rounded()))
        for i in 0...panes {
            let t = Double(i) / Double(panes)
            let p = FloorPlan.Point(x: panel.from.x + (panel.to.x - panel.from.x) * t, z: panel.from.z + (panel.to.z - panel.from.z) * t)
            column(root, p, panel.bottom, panel.top, i == 0 || i == panes ? 0.03 : 0.018, m, order: 11)
        }
    }

    /// 门窗在所在墙上的两端。
    private func span(of o: FloorPlan.Opening) -> (FloorPlan.Point, FloorPlan.Point)? {
        guard let s = floor.wallSegment(at: o.center) else { return nil }
        let l = s.from.distance(to: s.to)
        let ux = (s.to.x - s.from.x) / l * o.width / 2, uz = (s.to.z - s.from.z) / l * o.width / 2
        return (.init(x: o.center.x - ux, z: o.center.z - uz), .init(x: o.center.x + ux, z: o.center.z + uz))
    }

    /// 房间四周的染色墙面和轮廓线；face 为 nil 时只描轮廓。
    private func outline(_ room: FloorPlan.Room, face color: NSColor?, edge: NSColor, lift: Double = 0) -> SCNNode {
        let group = SCNNode()
        scene.rootNode.addChildNode(group)
        let line = flat(edge)
        // 向房间内侧略微收进，避免与原有墙面重叠闪烁。
        let c = room.outline.reduce(FloorPlan.Point(x: 0, z: 0)) { .init(x: $0.x + $1.x, z: $0.z + $1.z) }
        func inset(_ p: FloorPlan.Point) -> FloorPlan.Point {
            let cx = c.x / Double(room.outline.count), cz = c.z / Double(room.outline.count)
            let d = max(0.001, hypot(cx - p.x, cz - p.z))
            return .init(x: p.x + (cx - p.x) / d * 0.015, z: p.z + (cz - p.z) / d * 0.015)
        }
        if let color { for panel in floor.wallPanels(of: room, height: height) where panel.kind == .wall {
            let face = flat(color, alpha: 0.34)
            let plane = SCNPlane(width: panel.from.distance(to: panel.to), height: panel.top - panel.bottom)
            plane.firstMaterial = face
            add(plane, to: group, inset(panel.from), inset(panel.to), y: (panel.top + panel.bottom) / 2, order: 13)
        } }
        var a = room.outline[room.outline.count - 1]
        for b in room.outline {
            bar(group, a, b, y: height + 0.01 + lift, 0.06 + lift, line, order: 14)
            column(group, b, 0, height, 0.03 + lift, line, order: 14)
            a = b
        }
        return group
    }

    private func add(_ geometry: SCNGeometry, to parent: SCNNode, _ a: FloorPlan.Point, _ b: FloorPlan.Point, y: Double, order: Int) {
        let node = SCNNode(geometry: geometry)
        node.position = SCNVector3((a.x + b.x) / 2, y, -(a.z + b.z) / 2)
        node.eulerAngles.y = atan2(b.z - a.z, b.x - a.x)
        node.renderingOrder = order
        parent.addChildNode(node)
    }

    private func bar(_ parent: SCNNode, _ a: FloorPlan.Point, _ b: FloorPlan.Point, y: Double, _ t: Double, _ m: SCNMaterial, order: Int) {
        let box = SCNBox(width: a.distance(to: b) + t, height: t, length: t, chamferRadius: 0)
        box.firstMaterial = m
        add(box, to: parent, a, b, y: y, order: order)
    }

    private func column(_ parent: SCNNode, _ p: FloorPlan.Point, _ y0: Double, _ y1: Double, _ t: Double, _ m: SCNMaterial, order: Int) {
        let box = SCNBox(width: t, height: y1 - y0, length: t, chamferRadius: 0)
        box.firstMaterial = m
        add(box, to: parent, p, p, y: (y0 + y1) / 2, order: order)
    }

    // MARK: 家具

    /// 放在户型中的物体：自身坐标 x 向右、z 向正面、y 向上，与户型数据一致。
    private func item(at center: FloorPlan.Point, rotation: Double) -> SCNNode {
        let node = SCNNode()
        node.position = SCNVector3(center.x, 0, -center.z)
        node.eulerAngles.y = -rotation * .pi / 180
        scene.rootNode.addChildNode(node)
        return node
    }

    /// 物体的一个长方体部件。x、z 为部件中心，y 为底面高度。
    @discardableResult
    private func box(_ parent: SCNNode, x: Double = 0, z: Double = 0, width: Double, depth: Double, y: Double = 0, height: Double,
                     _ material: SCNMaterial, round: Double = 0.012) -> SCNNode {
        let geometry = SCNBox(width: width, height: height, length: depth, chamferRadius: min(round, width / 2, height / 2, depth / 2))
        geometry.chamferSegmentCount = round > 0.03 ? 4 : 1
        geometry.firstMaterial = material
        let node = SCNNode(geometry: geometry)
        node.position = SCNVector3(x, y + height / 2, -z)
        node.renderingOrder = 5
        parent.addChildNode(node)
        return node
    }

    /// 俯视呈 D 形的块：back 一侧平直，front 一侧为半圆，顶边倒圆。
    @discardableResult
    private func rounded(_ parent: SCNNode, back: Double, front: Double, width: Double, y: Double = 0, height: Double,
                         _ material: SCNMaterial, round: Double = 0) -> SCNNode {
        let r = width / 2, c = max(back, front - r)
        let path = NSBezierPath()
        path.move(to: NSPoint(x: -r, y: back))
        path.line(to: NSPoint(x: r, y: back))
        path.line(to: NSPoint(x: r, y: c))
        path.appendArc(withCenter: NSPoint(x: 0, y: c), radius: r, startAngle: 0, endAngle: 180)
        path.close()
        path.flatness = 0.002
        let shape = SCNShape(path: path, extrusionDepth: height)
        shape.chamferRadius = min(round, height / 2, r / 2)
        shape.chamferMode = .front
        shape.firstMaterial = material
        let node = SCNNode(geometry: shape)
        // 路径平面转到水平面：路径的 y 对应家具的前后方向，挤出方向朝上。
        node.eulerAngles.x = -.pi / 2
        node.position = SCNVector3(0, y + height / 2, 0)
        node.renderingOrder = 5
        parent.addChildNode(node)
        return node
    }

    /// 俯视为圆角矩形的板，用于桌面、凳面。
    private func slab(_ parent: SCNNode, x: Double = 0, z: Double = 0, width: Double, depth: Double, y: Double, height: Double,
                      corner: Double, _ material: SCNMaterial) {
        let path = NSBezierPath(roundedRect: NSRect(x: -width / 2, y: -depth / 2, width: width, height: depth), xRadius: corner, yRadius: corner)
        path.flatness = 0.002
        let shape = SCNShape(path: path, extrusionDepth: height)
        shape.chamferRadius = min(0.01, height / 3)
        shape.chamferMode = .front
        shape.firstMaterial = material
        let node = SCNNode(geometry: shape)
        node.eulerAngles.x = -.pi / 2
        node.position = SCNVector3(x, y + height / 2, -z)
        node.renderingOrder = 5
        parent.addChildNode(node)
    }

    /// 四条腿，x、z 为腿到中心的距离。
    private func legs(_ n: SCNNode, x: Double, z: Double, oz: Double = 0, height: Double, _ m: SCNMaterial, t: Double = 0.035) {
        for sx in [-1.0, 1.0] { for sz in [-1.0, 1.0] { box(n, x: sx * x, z: oz + sz * z, width: t, depth: t, height: height, m, round: 0) } }
    }

    /// 云端只给出家具类型，没有模型和尺寸。这里按常见尺寸拼出轮廓，与米家 App 中的摆放间距相符。
    private func addFurniture(_ f: FloorPlan.Furniture) {
        let placed = item(at: f.center, rotation: f.rotation)
        placed.scale = SCNVector3(f.scaleX, 1, f.scaleZ)
        // 贴墙家具的背面恰好落在墙面上，两者重合会闪出色块；整体向前挪开一点。
        let n = SCNNode()
        n.position.z = -0.015
        placed.addChildNode(n)
        let body = shaded(palette.furniture), soft = shaded(palette.cushion), screen = shaded(palette.screen)
        // 已关联的区域有自己的灯光，其中的家具跟着它变色。
        let room = zones.filter { $0.roomId != nil }.zone(at: f.center)?.id
            ?? f.roomId.flatMap { id in floor.rooms.contains { $0.id == id } ? id : nil }
            ?? floor.rooms.first { $0.contains(f.center) }?.id ?? ""
        furniture[room, default: []] += [(body, palette.furniture, palette.litFurniture), (soft, palette.cushion, palette.litCushion)]
        let tall = min(1.9, height * 0.95)
        let footprint = FloorPlan.Furniture.footprint(of: f.type)
        switch f.type {
        case let t where t.contains("sofa"):
            let seats = t.contains("three") || t.contains("four") ? 3 : t.contains("single") ? 1 : 2
            let w = Double(seats) * 0.62 + 0.3
            if t.hasPrefix("four-seat-sofa") {
                // 四座沙发：三人位加一侧向前伸出的贵妃位，左右两种。整体后移，让占地中心落在家具位置上。
                n.position.z += 0.35
                let side = t.hasSuffix("left") ? -1.0 : 1.0, x = side * (w / 2 - 0.36)
                box(n, x: x, z: 0.62, width: 0.72, depth: 0.76, y: 0.08, height: 0.3, body, round: 0.04)
                box(n, x: x, z: 0.62, width: 0.68, depth: 0.72, y: 0.38, height: 0.12, soft, round: 0.05)
                box(n, x: x + side * 0.28, z: 0.62, width: 0.16, depth: 0.76, y: 0.08, height: 0.5, body, round: 0.06)
            }
            box(n, z: 0.02, width: w, depth: 0.86, y: 0.08, height: 0.3, body, round: 0.04)
            for side in [-1.0, 1.0] { box(n, x: side * (w / 2 - 0.08), z: 0.02, width: 0.16, depth: 0.86, y: 0.08, height: 0.5, body, round: 0.06) }
            box(n, z: -0.36, width: w - 0.04, depth: 0.16, y: 0.08, height: 0.7, body, round: 0.06)
            let cw = (w - 0.32) / Double(seats)
            for i in 0..<seats {
                let x = -(w - 0.32) / 2 + cw * (Double(i) + 0.5)
                box(n, x: x, z: 0.07, width: cw - 0.02, depth: 0.62, y: 0.38, height: 0.12, soft, round: 0.05)
                box(n, x: x, z: -0.22, width: cw - 0.03, depth: 0.14, y: 0.45, height: 0.36, soft, round: 0.06)
            }
            legs(n, x: w / 2 - 0.08, z: 0.34, height: 0.08, body, t: 0.04)
        case let t where t.contains("bed") && !t.contains("bedside"):
            let w = t == "child-bed" ? 0.9 : t.contains("single") ? 1.2 : 1.8
            box(n, z: 0.03, width: w + 0.06, depth: 2.04, height: 0.3, body, round: 0.03)
            box(n, z: 0.05, width: w - 0.04, depth: 1.95, y: 0.3, height: 0.2, soft, round: 0.06)
            // 被子盖住床尾三分之二。
            box(n, z: 0.38, width: w + 0.02, depth: 1.3, y: 0.42, height: 0.12, soft, round: 0.06)
            box(n, z: -0.99, width: w + 0.12, depth: 0.1, height: 1.0, body, round: 0.05)
            for x in (w < 1.5 ? [0.0] : [-0.43, 0.43]) {
                box(n, x: x, z: -0.72, width: 0.62, depth: 0.34, y: 0.5, height: 0.14, soft, round: 0.07)
            }
        case let t where t.contains("dinner"):
            // 圆角桌面，一侧两把（大餐桌三把）四条腿的椅子，另一侧一条长板凳。
            let large = t == "dinner-table-6", tw = large ? 1.7 : 1.2
            slab(n, width: tw, depth: 0.8, y: 0.71, height: 0.04, corner: 0.12, body)
            legs(n, x: tw / 2 - 0.1, z: 0.3, height: 0.71, body)
            for x in large ? [-0.55, 0, 0.55] : [-0.3, 0.3] {
                let z = 0.62
                box(n, x: x, z: z, width: 0.42, depth: 0.42, y: 0.43, height: 0.04, soft, round: 0.01)
                for lx in [-0.18, 0.18] { for lz in [-0.18, 0.18] {
                    box(n, x: x + lx, z: z + lz, width: 0.03, depth: 0.03, height: 0.43, body, round: 0)
                } }
                box(n, x: x, z: z + 0.19, width: 0.42, depth: 0.04, y: 0.47, height: 0.42, body, round: 0.01)
            }
            slab(n, z: -0.56, width: tw - 0.1, depth: 0.3, y: 0.41, height: 0.05, corner: 0.04, soft)
            legs(n, x: tw / 2 - 0.13, z: 0.1, oz: -0.56, height: 0.41, body, t: 0.035)
        case "desk":
            // 书桌：桌面、一侧抽屉柜和一把椅子。
            slab(n, z: -0.15, width: 1.2, depth: 0.6, y: 0.72, height: 0.04, corner: 0.02, body)
            legs(n, x: 0.56, z: 0.26, oz: -0.15, height: 0.72, body)
            box(n, x: -0.38, z: -0.15, width: 0.4, depth: 0.52, height: 0.6, soft, round: 0.01)
            box(n, z: 0.3, width: 0.46, depth: 0.44, y: 0.44, height: 0.05, soft, round: 0.03)
            box(n, z: 0.5, width: 0.44, depth: 0.05, y: 0.49, height: 0.4, soft, round: 0.02)
            box(n, z: 0.3, width: 0.05, depth: 0.05, height: 0.44, body, round: 0)
        case "tea-table":
            slab(n, width: 1.1, depth: 0.55, y: 0.38, height: 0.04, corner: 0.08, body)
            box(n, width: 1.0, depth: 0.46, y: 0.1, height: 0.02, soft, round: 0.01)
            legs(n, x: 0.48, z: 0.2, height: 0.38, body, t: 0.035)
        case "TV-cabinet":
            box(n, width: 1.8, depth: 0.4, y: 0.08, height: 0.36, body)
            legs(n, x: 0.82, z: 0.15, height: 0.08, body)
            box(n, z: -0.12, width: 1.45, depth: 0.04, y: 0.58, height: 0.82, screen, round: 0.01)
            box(n, z: -0.1, width: 0.3, depth: 0.16, y: 0.44, height: 0.03, screen)
            box(n, z: -0.12, width: 0.06, depth: 0.04, y: 0.44, height: 0.15, screen, round: 0)
        case "high-cabinet", "low-cabinet", "bedside-table", "cupboard-universal", "cupboard-stove", "sink", "table-universal":
            let spec: [String: (Double, Double, Double, Int)] = [
                "high-cabinet": (0.8, 0.4, tall, 2), "low-cabinet": (0.8, 0.4, 0.85, 2), "bedside-table": (0.45, 0.4, 0.5, 1),
                "cupboard-universal": (0.8, 0.6, 0.88, 2), "cupboard-stove": (0.8, 0.6, 0.88, 2), "sink": (0.8, 0.6, 0.85, 2),
                "table-universal": (0.4, 0.4, 0.85, 1),
            ]
            let (w, d, h, doors) = spec[f.type]!
            box(n, width: w, depth: d, height: h, body)
            // 柜门缝和把手。
            let gap = 0.012, dw = (w - gap * Double(doors + 1)) / Double(doors)
            for i in 0..<doors {
                let x = -w / 2 + gap + dw / 2 + Double(i) * (dw + gap)
                // 柜门整块凸出柜面，背面若与柜面重合会因深度精度不足而闪出色块。
                box(n, x: x, z: d / 2 + 0.008, width: dw, depth: 0.012, y: 0.03, height: h - 0.06, soft, round: 0.004)
                box(n, x: x + (doors == 1 ? 0 : (i == 0 ? 1 : -1) * (dw / 2 - 0.05)), z: d / 2 + 0.02, width: 0.015, depth: 0.014,
                    y: h * (f.type == "high-cabinet" ? 0.45 : 0.75), height: min(0.2, h * 0.15), body, round: 0)
            }
            if f.type == "sink" || f.type.hasPrefix("cupboard") {
                box(n, z: 0.02, width: w + 0.02, depth: d + 0.02, y: h, height: 0.03, soft, round: 0.005)
            }
            if f.type == "cupboard-stove" {
                // 两个深色灶眼。
                for x in [-0.19, 0.19] { slab(n, x: x, z: 0.02, width: 0.26, depth: 0.26, y: h + 0.03, height: 0.012, corner: 0.13, screen) }
            }
            if f.type == "sink" {
                // 深色圆角水盆，后面一个亮色的弯管水龙头，便于辨认。
                let top = h + 0.03, basin = 0.04
                slab(n, z: basin, width: 0.52, depth: 0.36, y: top, height: 0.004, corner: 0.06, screen)
                let tap = shaded(palette.device), back = basin - 0.18 - 0.06
                box(n, z: back, width: 0.06, depth: 0.06, y: top, height: 0.02, tap, round: 0.01)
                box(n, z: back, width: 0.025, depth: 0.025, y: top, height: 0.3, tap, round: 0.01)
                box(n, z: back + 0.08, width: 0.025, depth: 0.18, y: top + 0.28, height: 0.025, tap, round: 0.01)
                box(n, z: back + 0.16, width: 0.025, depth: 0.025, y: top + 0.21, height: 0.08, tap, round: 0.01)
                box(n, x: 0.04, z: back, width: 0.06, depth: 0.015, y: top + 0.12, height: 0.015, tap, round: 0)
            }
        case "toilet":
            box(n, z: -0.27, width: 0.4, depth: 0.17, height: 0.78, soft, round: 0.04)
            // 坐便和马桶圈俯视呈 D 形：后部方、前部半圆。
            rounded(n, back: -0.2, front: 0.31, width: 0.34, height: 0.37, soft, round: 0.03)
            rounded(n, back: -0.19, front: 0.33, width: 0.38, y: 0.37, height: 0.035, body, round: 0.015)
        default:
            box(n, width: 0.6, depth: 0.6, height: 0.6, body, round: 0.04)
        }
        addShadow(n, footprint)
    }

    /// 家具底下的柔和阴影，让物体落在地面上。
    private func addShadow(_ parent: SCNNode, _ footprint: (width: Double, depth: Double)) {
        let plane = SCNPlane(width: footprint.width / 0.56, height: footprint.depth / 0.56)
        let m = SCNMaterial()
        m.lightingModel = .constant
        m.diffuse.contents = Self.shadowImage
        m.writesToDepthBuffer = false
        plane.firstMaterial = m
        let node = SCNNode(geometry: plane)
        node.eulerAngles.x = -.pi / 2
        node.position.y = 0.004
        node.renderingOrder = 3
        parent.addChildNode(node)
    }

    // MARK: 设备

    /// 设备模型的顶部高度，用来放置可点按的图标。
    static func badgeHeight(_ d: FloorPlan.PlacedDevice, wallHeight: Double) -> Double {
        switch d.type {
        case "air-conditioner": d.elevation + 0.45
        case "airer": min(wallHeight, d.elevation + 0.35) + 0.15
        case "curtain": min(wallHeight, 1.9) + 0.1
        case "vacuum": 0.4
        default: d.elevation + 0.5
        }
    }

    private func addDevice(_ d: FloorPlan.PlacedDevice) {
        let m = shaded(palette.device)
        deviceMaterials[d.did] = m
        switch d.type {
        case "air-conditioner":
            let n = item(at: d.center, rotation: d.rotation)
            box(n, z: -0.05, width: 0.9, depth: 0.22, y: d.elevation, height: 0.3, m, round: 0.08)
        case "airer":
            let n = item(at: d.center, rotation: d.rotation)
            // 晾衣架的长边沿局部 z，和空调相差 90°；对照米家，它与窗户所在的墙平行。
            let top = min(height, d.elevation + 0.35)
            // 吸顶的机身在中间，两根晾杆分在两侧，与平面编辑中的样子一致。
            box(n, width: 0.36, depth: 1.4, y: top - 0.08, height: 0.08, m, round: 0.03)
            for x in [-0.15, 0.15] {
                box(n, x: x, width: 0.03, depth: 1.5, y: d.elevation, height: 0.03, m, round: 0)
                for z in [-0.6, 0.6] { box(n, x: x, z: z, width: 0.012, depth: 0.012, y: d.elevation, height: top - 0.08 - d.elevation, m, round: 0) }
            }
        case "vacuum":
            let disc = SCNCylinder(radius: 0.17, height: 0.09)
            disc.firstMaterial = m
            let node = SCNNode(geometry: disc)
            node.position = SCNVector3(d.center.x, 0.045, -d.center.z)
            node.renderingOrder = 5
            scene.rootNode.addChildNode(node)
            addShadow(node, (0.36, 0.36))
        case "curtain":
            addCurtain(d)
        default:
            let n = item(at: d.center, rotation: d.rotation)
            box(n, width: 0.3, depth: 0.3, y: d.elevation, height: 0.3, m, round: 0.05)
        }
    }

    /// 带褶皱的窗帘，挂在最近的窗户内侧，宽度取窗户宽度。纱帘更透明。
    private func addCurtain(_ d: FloorPlan.PlacedDevice) {
        let windows = floor.openings.filter { !$0.isDoor }
        guard let window = windows.min(by: { $0.center.distance(to: d.center) < $1.center.distance(to: d.center) }),
              window.center.distance(to: d.center) < 0.5, let wall = floor.wallSegment(at: window.center) else { return }
        let l = wall.from.distance(to: wall.to)
        let ux = (wall.to.x - wall.from.x) / l, uz = (wall.to.z - wall.from.z) / l
        // 朝向有房间的一侧偏移，窗帘才在室内。
        let sides = [FloorPlan.Point(x: -uz, z: ux), FloorPlan.Point(x: uz, z: -ux)]
        let normal = sides.first { n in
            let probe = FloorPlan.Point(x: window.center.x + n.x * 0.3, z: window.center.z + n.z * 0.3)
            return floor.rooms.contains { $0.contains(probe) }
        } ?? sides[0]
        let isSheer = d.variant == 5
        let inset = isSheer ? 0.08 : 0.16
        let anchor = SCNNode()
        let x = window.center.x + normal.x * inset, z = window.center.z + normal.z * inset
        anchor.position = SCNVector3(x, 0, -z)
        anchor.eulerAngles.y = atan2(uz, ux)
        scene.rootNode.addChildNode(anchor)

        let width = (window.width + 0.3) / 2
        let top: Double = min(height - 0.03, max(window.sill + window.height + 0.15, 1.6))
        let m = flat(isSheer ? .white : palette.curtain, alpha: isSheer ? 0.25 : 0.62)
        if !isSheer {
            let rail = SCNBox(width: width * 2 + 0.1, height: 0.03, length: 0.04, chamferRadius: 0.01)
            rail.firstMaterial = flat(palette.frame)
            let node = SCNNode(geometry: rail)
            node.position.y = top + 0.02
            node.renderingOrder = 6
            anchor.addChildNode(node)
        }
        let folds = Self.foldedPanel(width: width, height: top - 0.04)
        folds.firstMaterial = m
        for side in [-1.0, 1.0] {
            let node = SCNNode(geometry: folds)
            node.position = SCNVector3(side * width / 2, 0.04, 0)
            node.renderingOrder = 6
            anchor.addChildNode(node)
            curtains[d.did, default: []].append((node, side, width))
        }
    }

    /// 一片带波浪褶皱的窗帘，底边在原点高度，宽度方向居中。褶皱的明暗直接写在顶点颜色里，不依赖光照。
    private static func foldedPanel(width: Double, height: Double) -> SCNGeometry {
        let pleat = 0.11, amplitude = 0.022, steps = max(8, Int(width / pleat * 8))
        var vertices: [SCNVector3] = [], colors: [SIMD4<Float>] = [], indices: [Int32] = []
        for i in 0...steps {
            let x = -width / 2 + width * Double(i) / Double(steps), phase = 2 * Double.pi * x / pleat
            let z = amplitude * sin(phase), shade = Float(0.72 + 0.28 * cos(phase))
            vertices += [SCNVector3(x, 0, z), SCNVector3(x, height, z)]
            colors += [SIMD4(shade * 0.92, shade * 0.92, shade * 0.92, 1), SIMD4(shade, shade, shade, 1)]
            if i > 0 {
                let b = Int32(2 * i)
                indices += [b - 2, b, b - 1, b - 1, b, b + 1]
            }
        }
        let colorData = colors.withUnsafeBufferPointer { Data(buffer: $0) }
        let colorSource = SCNGeometrySource(data: colorData, semantic: .color, vectorCount: colors.count, usesFloatComponents: true,
                                            componentsPerVector: 4, bytesPerComponent: 4, dataOffset: 0, dataStride: 16)
        return SCNGeometry(sources: [SCNGeometrySource(vertices: vertices), colorSource],
                           elements: [SCNGeometryElement(indices: indices, primitiveType: .triangles)])
    }

    /// 模糊的圆角矩形，占图片中间约 56%。
    private static let shadowImage: NSImage = {
        let size = 128.0, inset = size * 0.22
        let base = CIImage(color: .black).cropped(to: CGRect(x: inset, y: inset, width: size - 2 * inset, height: size - 2 * inset))
        let blurred = base.applyingGaussianBlur(sigma: 7).cropped(to: CGRect(x: 0, y: 0, width: size, height: size))
        let faded = blurred.applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0.55)])
        guard let cg = CIContext().createCGImage(faded, from: CGRect(x: 0, y: 0, width: size, height: size)) else { return NSImage() }
        return NSImage(cgImage: cg, size: NSSize(width: size, height: size))
    }()
}

struct FloorPlanSceneView: NSViewRepresentable {
    let floor: FloorPlan.Floor
    let zones: [FloorPlan.Zone]
    let partitions: [FloorPlan.Partition]
    let height: Double
    let camera: FloorPlanCamera
    let bounds: FloorPlanBounds
    let size: CGSize
    let look: FloorPlanLook
    let isDay: Bool

    @MainActor final class Coordinator {
        struct Key: Equatable { let floor: FloorPlan.Floor, zones: [FloorPlan.Zone], partitions: [FloorPlan.Partition], height: Double, isDay: Bool }
        var key: Key?, look: FloorPlanLook?, plan: FloorPlanScene?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> SCNView {
        let view = SCNView()
        view.backgroundColor = .clear
        view.antialiasingMode = .multisampling4X
        view.setAccessibilityElement(false)
        return view
    }

    func updateNSView(_ view: SCNView, context: Context) {
        let c = context.coordinator
        let key = Coordinator.Key(floor: floor, zones: zones, partitions: partitions, height: height, isDay: isDay)
        if c.key != key {
            let plan = FloorPlanScene(floor: floor, zones: zones, partitions: partitions, height: height, palette: isDay ? .day : .night)
            view.scene = plan.scene
            view.pointOfView = plan.cameraNode
            c.key = key; c.plan = plan; c.look = nil
        }
        SCNTransaction.begin()
        SCNTransaction.animationDuration = 0
        if c.look != look { c.plan?.update(look); c.look = look }
        c.plan?.cameraNode.simdTransform = camera.transform(bounds, size)
        SCNTransaction.commit()
    }
}
