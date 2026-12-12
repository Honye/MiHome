import AppKit
import MiHomeKit
import SceneKit
import SwiftUI

/// 环绕户型的正交镜头。场景与叠加的房间名称共用同一套投影，位置才能对齐。
struct FloorPlanCamera: Equatable {
    /// 默认角度与米家 App 一致。
    var yaw = -Double.pi / 4
    var pitch = 0.62
    var zoom = 1.0

    static let pitches = 0.25...(Double.pi / 2 - 0.02)
    static let zooms = 0.7...3.0

    private var back: SIMD3<Double> { [cos(pitch) * cos(yaw), sin(pitch), cos(pitch) * sin(yaw)] }
    private var right: SIMD3<Double> { [sin(yaw), 0, -cos(yaw)] }
    private var up: SIMD3<Double> { [-sin(pitch) * cos(yaw), cos(pitch), -sin(pitch) * sin(yaw)] }

    /// 画面半高对应的长度。按外接圆取景，旋转时大小不变。
    func halfHeight(_ bounds: FloorPlanBounds, _ size: CGSize) -> Double {
        let aspect = max(0.1, size.width / max(1, size.height))
        let vertical = bounds.radius * sin(pitch) + bounds.height / 2 * cos(pitch)
        return max(vertical, bounds.radius / aspect) * 1.04 / zoom
    }

    func project(_ p: FloorPlan.Point, y: Double = 0, _ bounds: FloorPlanBounds, _ size: CGSize) -> CGPoint {
        let d = SIMD3(p.x, y, -p.z) - bounds.center, k = size.height / 2 / halfHeight(bounds, size)
        return CGPoint(x: size.width / 2 + (d * right).sum() * k, y: size.height / 2 - (d * up).sum() * k)
    }

    /// 画面上一点所指的地面位置。
    func ground(at s: CGPoint, _ bounds: FloorPlanBounds, _ size: CGSize) -> FloorPlan.Point {
        let k = halfHeight(bounds, size) / (size.height / 2)
        let p = bounds.center + right * ((s.x - size.width / 2) * k) + up * ((size.height / 2 - s.y) * k)
        let hit = p - back * (p.y / back.y)
        return .init(x: hit.x, z: -hit.z)
    }

    func transform(_ bounds: FloorPlanBounds) -> simd_float4x4 {
        func column(_ v: SIMD3<Double>, _ w: Float) -> SIMD4<Float> { SIMD4(SIMD3<Float>(v), w) }
        return simd_float4x4(column(right, 0), column(up, 0), column(back, 0), column(bounds.center + back * 100, 1))
    }
}

/// 场景坐标中的范围。户型数据来自左手坐标系，场景里 z 取反。
struct FloorPlanBounds: Equatable {
    let center: SIMD3<Double>
    let radius, height: Double

    init(_ floor: FloorPlan.Floor, height: Double) {
        let points = floor.rooms.flatMap(\.outline)
        let x = (points.map(\.x).min()! + points.map(\.x).max()!) / 2, z = (points.map(\.z).min()! + points.map(\.z).max()!) / 2
        center = [x, height / 2, -z]
        radius = max(0.5, points.map { hypot($0.x - x, $0.z - z) }.max()!)
        self.height = height
    }
}

/// 一层楼的 3D 场景。只有状态变化时才改动材质，画面静止时不重绘。
@MainActor
final class FloorPlanScene {
    let scene = SCNScene()
    let cameraNode = SCNNode()
    private var floors: [String: SCNMaterial] = [:]
    private let isDark: Bool

    init(floor: FloorPlan.Floor, height: Double, isDark: Bool) {
        self.isDark = isDark
        cameraNode.camera = SCNCamera()
        cameraNode.camera?.usesOrthographicProjection = true
        cameraNode.camera?.zNear = 1
        cameraNode.camera?.zFar = 200
        scene.rootNode.addChildNode(cameraNode)

        for room in floor.rooms { addFloor(room) }
        for item in floor.furniture { addFurniture(item) }
        addWalls(floor, height)
    }

    func update(lit: Set<String>, selected: String?) {
        for (id, material) in floors {
            let isOn = lit.contains(id), isSelected = id == selected
            let color: NSColor = switch (isOn, isDark) {
            case (true, true): NSColor(srgbRed: 0.93, green: 0.68, blue: 0.30, alpha: 1)
            case (true, false): NSColor(srgbRed: 1.00, green: 0.82, blue: 0.45, alpha: 1)
            case (false, true): NSColor(srgbRed: 0.17, green: 0.18, blue: 0.36, alpha: 1)
            case (false, false): NSColor(srgbRed: 0.80, green: 0.82, blue: 0.93, alpha: 1)
            }
            let accent = NSColor.controlAccentColor.usingColorSpace(.sRGB) ?? .systemBlue
            material.diffuse.contents = isSelected ? color.blended(withFraction: isOn ? 0.3 : 0.45, of: accent) : color
        }
    }

    private func material(_ color: NSColor, alpha: CGFloat = 1) -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .constant
        m.diffuse.contents = color
        m.isDoubleSided = true
        if alpha < 1 {
            m.transparency = alpha
            m.writesToDepthBuffer = false
        }
        return m
    }

    private func addFloor(_ room: FloorPlan.Room) {
        let path = NSBezierPath()
        path.move(to: CGPoint(x: room.outline[0].x, y: room.outline[0].z))
        for p in room.outline.dropFirst() { path.line(to: CGPoint(x: p.x, y: p.z)) }
        path.close()
        let depth = 0.12
        let shape = SCNShape(path: path, extrusionDepth: depth)
        let top = material(.gray)
        let side = material(isDark ? NSColor(srgbRed: 0.30, green: 0.31, blue: 0.58, alpha: 1)
                                   : NSColor(srgbRed: 0.62, green: 0.65, blue: 0.84, alpha: 1))
        shape.materials = [top, top, side]
        floors[room.id] = top
        let node = SCNNode(geometry: shape)
        node.eulerAngles.x = -.pi / 2
        node.position.y = -depth / 2
        scene.rootNode.addChildNode(node)
    }

    private func addWalls(_ floor: FloorPlan.Floor, _ height: Double) {
        let wall = isDark ? NSColor(srgbRed: 0.56, green: 0.58, blue: 0.95, alpha: 1) : NSColor(srgbRed: 0.36, green: 0.39, blue: 0.75, alpha: 1)
        let edge = isDark ? NSColor(srgbRed: 0.72, green: 0.74, blue: 1, alpha: 1) : NSColor(srgbRed: 0.38, green: 0.41, blue: 0.74, alpha: 1)
        // 两个方向的墙深浅不同，才看得出转角。
        let faces = [material(wall, alpha: isDark ? 0.30 : 0.22), material(wall, alpha: isDark ? 0.18 : 0.12)]
        let glass = material(isDark ? NSColor(srgbRed: 0.78, green: 0.84, blue: 1, alpha: 1) : .white, alpha: isDark ? 0.22 : 0.55)
        let line = material(edge), frame = material(edge, alpha: 0.75)

        for panel in floor.wallPanels(height: height) {
            let length = hypot(panel.to.x - panel.from.x, panel.to.z - panel.from.z)
            let plane = SCNPlane(width: length, height: panel.top - panel.bottom)
            let alongX = abs(panel.to.x - panel.from.x) > abs(panel.to.z - panel.from.z)
            plane.firstMaterial = panel.kind == .glass ? glass : faces[alongX ? 0 : 1]
            add(plane, panel.from, panel.to, y: (panel.top + panel.bottom) / 2, order: 10)
            if panel.kind == .glass {
                for y in [panel.bottom, panel.top] { bar(panel.from, panel.to, y: y, 0.03, frame, order: 11) }
                for p in [panel.from, panel.to] { post(p, panel.bottom, panel.top, 0.03, frame, order: 11) }
            }
        }
        for (a, b) in floor.wallSegments { bar(a, b, y: height, 0.045, line, order: 0) }
        var corners = Set<[Int]>()
        for p in floor.rooms.flatMap(\.outline) where corners.insert([Int((p.x * 50).rounded()), Int((p.z * 50).rounded())]).inserted {
            post(p, 0, height, 0.03, frame, order: 11)
        }
        for o in floor.openings where o.isDoor {
            guard let s = floor.wallSegments.first(where: { a, b in
                let l = hypot(b.x - a.x, b.z - a.z), dx = o.center.x - a.x, dz = o.center.z - a.z
                let along = (dx * (b.x - a.x) + dz * (b.z - a.z)) / l
                return abs(dx * (b.z - a.z) - dz * (b.x - a.x)) / l < 0.1 && along >= -0.01 && along <= l + 0.01
            }) else { continue }
            let l = hypot(s.to.x - s.from.x, s.to.z - s.from.z)
            let ux = (s.to.x - s.from.x) / l * o.width / 2, uz = (s.to.z - s.from.z) / l * o.width / 2
            let a = FloorPlan.Point(x: o.center.x - ux, z: o.center.z - uz), b = FloorPlan.Point(x: o.center.x + ux, z: o.center.z + uz)
            let top = min(height, o.sill + o.height)
            bar(a, b, y: top, 0.03, frame, order: 11)
            for p in [a, b] { post(p, 0, top, 0.03, frame, order: 11) }
        }
    }

    private func add(_ geometry: SCNGeometry, _ a: FloorPlan.Point, _ b: FloorPlan.Point, y: Double, order: Int) {
        let node = SCNNode(geometry: geometry)
        node.position = SCNVector3((a.x + b.x) / 2, y, -(a.z + b.z) / 2)
        node.eulerAngles.y = atan2(b.z - a.z, b.x - a.x)
        node.renderingOrder = order
        scene.rootNode.addChildNode(node)
    }

    private func bar(_ a: FloorPlan.Point, _ b: FloorPlan.Point, y: Double, _ t: Double, _ m: SCNMaterial, order: Int) {
        let box = SCNBox(width: hypot(b.x - a.x, b.z - a.z) + t, height: t, length: t, chamferRadius: 0)
        box.firstMaterial = m
        add(box, a, b, y: y, order: order)
    }

    private func post(_ p: FloorPlan.Point, _ y0: Double, _ y1: Double, _ t: Double, _ m: SCNMaterial, order: Int) {
        let box = SCNBox(width: t, height: y1 - y0, length: t, chamferRadius: 0)
        box.firstMaterial = m
        add(box, p, p, y: (y0 + y1) / 2, order: order)
    }

    /// 云端只给出类型名，没有模型和尺寸；这里按常见尺寸画成简单体块，不认识的类型不画。
    private func addFurniture(_ item: FloorPlan.Furniture) {
        let size: (width: Double, height: Double, depth: Double)
        if item.type.contains("sofa") { size = (item.type.contains("three") ? 2.1 : 1.5, 0.5, 0.9) }
        else if item.type.contains("table") { size = (1.2, 0.7, 0.8) }
        else if item.type.contains("bed") { size = (1.6, 0.45, 2.0) }
        else { return }
        let box = SCNBox(width: size.width * item.scaleX, height: size.height, length: size.depth * item.scaleZ, chamferRadius: 0.06)
        let m = material(isDark ? NSColor(srgbRed: 0.62, green: 0.64, blue: 0.92, alpha: 1) : NSColor(srgbRed: 0.55, green: 0.58, blue: 0.80, alpha: 1), alpha: 0.55)
        m.isDoubleSided = false
        box.firstMaterial = m
        let node = SCNNode(geometry: box)
        node.position = SCNVector3(item.center.x, size.height / 2, -item.center.z)
        node.eulerAngles.y = -item.rotation * .pi / 180
        node.renderingOrder = 5
        scene.rootNode.addChildNode(node)
    }
}

struct FloorPlanSceneView: NSViewRepresentable {
    let floor: FloorPlan.Floor
    let height: Double
    let camera: FloorPlanCamera
    let bounds: FloorPlanBounds
    let size: CGSize
    let lit: Set<String>
    let selected: String?

    @MainActor final class Coordinator {
        struct Key: Equatable { let floor: FloorPlan.Floor, height: Double, isDark: Bool }
        struct Look: Equatable { let lit: Set<String>, selected: String? }
        var key: Key?, look: Look?, plan: FloorPlanScene?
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
        let key = Coordinator.Key(floor: floor, height: height, isDark: context.environment.colorScheme == .dark)
        if c.key != key {
            let plan = FloorPlanScene(floor: floor, height: height, isDark: key.isDark)
            view.scene = plan.scene
            view.pointOfView = plan.cameraNode
            c.key = key; c.plan = plan; c.look = nil
        }
        let look = Coordinator.Look(lit: lit, selected: selected)
        SCNTransaction.begin()
        SCNTransaction.animationDuration = 0
        if c.look != look { c.plan?.update(lit: lit, selected: selected); c.look = look }
        c.plan?.cameraNode.simdTransform = camera.transform(bounds)
        c.plan?.cameraNode.camera?.orthographicScale = camera.halfHeight(bounds, size)
        SCNTransaction.commit()
    }
}
