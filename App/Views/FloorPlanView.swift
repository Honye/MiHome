import MiHomeKit
import SwiftUI

/// 概览页的 3D 户型：有灯亮着的房间会亮起，点按房间可查看并控制其中的设备。
struct FloorPlanSection: View {
    @Environment(HomeStore.self) private var store
    let home: Home
    let plan: FloorPlan
    @Binding var selected: String?
    @State private var floorId: String?
    @State private var roomId: String?
    @State private var camera = FloorPlanCamera()

    var body: some View {
        let floor = plan.floors.first { $0.id == floorId } ?? plan.floors[0]
        let rooms = Dictionary(floor.rooms.map { ($0.id, store.room(for: $0, in: home)) }) { a, _ in a }
        let lit = Set(floor.rooms.filter { r in rooms[r.id]?.map { isLit($0) } ?? false }.map(\.id))
        let unlinked = floor.rooms.count { rooms[$0.id]?.map { _ in false } ?? true }
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("户型").font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
                if unlinked > 0 { Text("\(unlinked) 个房间未关联，点按房间即可关联").foregroundStyle(.secondary) }
                Spacer()
                if camera != FloorPlanCamera() {
                    Button("复位视角", systemImage: "arrow.counterclockwise") { camera = FloorPlanCamera() }
                }
                if plan.floors.count > 1 {
                    Picker("楼层", selection: Binding { floor.id } set: { floorId = $0; roomId = nil }) {
                        ForEach(plan.floors) { Text($0.name).tag($0.id) }
                    }
                    .labelsHidden().fixedSize()
                }
            }
            FloorPlanCanvas(floor: floor, height: plan.wallHeight, lit: lit, names: rooms.compactMapValues { $0?.name },
                            selected: $roomId, camera: $camera)
                .frame(height: 360)
                .background(.quinary, in: .rect(cornerRadius: 12))
                .clipShape(.rect(cornerRadius: 12))
            if let room = floor.rooms.first(where: { $0.id == roomId }) { details(room, rooms[room.id] ?? nil) }
        }
    }

    private func isLit(_ room: Room) -> Bool { store.lights(in: store.devices(in: room)).contains { store.isOn($0) == true } }

    @ViewBuilder private func details(_ planRoom: FloorPlan.Room, _ room: Room?) -> some View {
        let devices = room.map(store.devices(in:)) ?? []
        HStack(alignment: .firstTextBaseline) {
            Text(room?.name ?? "未关联的房间").font(.headline)
            if room != nil { Text(devices.isEmpty ? "没有设备" : "\(devices.count) 台设备").foregroundStyle(.secondary) }
            Spacer()
            Picker("对应的米家房间", selection: Binding { room?.id } set: { id in
                store.link(planRoom, to: home.rooms.first { $0.id == id }, in: home)
            }) {
                Text("不关联").tag(String?.none)
                Divider()
                ForEach(home.rooms) { Text($0.name).tag(String?.some($0.id)) }
            }
            .fixedSize()
        }
        if room == nil {
            Text("选择对应的米家房间后，这里会显示其中的设备。").font(.callout).foregroundStyle(.secondary)
        } else if !devices.isEmpty {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: 12)], spacing: 12) {
                ForEach(devices) { d in
                    DeviceCard(device: d, isSelected: selected == d.id) { selected = selected == d.id ? nil : d.id }
                }
            }
        }
    }
}

/// 3D 画面与叠加的房间名称。拖动旋转，双指开合缩放。
private struct FloorPlanCanvas: View {
    let floor: FloorPlan.Floor
    let height: Double
    let lit: Set<String>
    let names: [String: String]
    @Binding var selected: String?
    @Binding var camera: FloorPlanCamera
    @State private var dragStart: FloorPlanCamera?
    @State private var zoomStart: Double?

    var body: some View {
        let bounds = FloorPlanBounds(floor, height: height)
        GeometryReader { geometry in
            let size = geometry.size
            ZStack {
                FloorPlanSceneView(floor: floor, height: height, camera: camera, bounds: bounds, size: size, lit: lit, selected: selected)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                Color.clear.contentShape(.rect)
                    .onTapGesture { location in
                        let p = camera.ground(at: location, bounds, size)
                        toggle(floor.rooms.first { $0.contains(p) }?.id)
                    }
                    .gesture(drag)
                    .simultaneousGesture(magnify)
                    .accessibilityHidden(true)
                ForEach(floor.rooms) { room in
                    label(room).position(camera.project(room.labelPoint, bounds, size))
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("3D 户型")
    }

    private func toggle(_ id: String?) { selected = selected == id ? nil : id }

    private func label(_ room: FloorPlan.Room) -> some View {
        let name = names[room.id], isLit = lit.contains(room.id), isSelected = selected == room.id
        return Button { toggle(room.id) } label: {
            Group {
                if let name { Text(name).lineLimit(1) } else { Image(systemName: "link.badge.plus") }
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(isSelected ? Color.white : name == nil ? .secondary : .primary)
            .padding(.horizontal, 7).padding(.vertical, 3)
            .background(isSelected ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.regularMaterial), in: .capsule)
            .fixedSize()
        }
        .buttonStyle(.plain)
        .help(name ?? "关联米家房间")
        .accessibilityLabel(name ?? "未关联的房间")
        .accessibilityValue(name == nil ? "" : isLit ? "有灯亮着" : "没有灯亮着")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var drag: some Gesture {
        DragGesture(minimumDistance: 4).onChanged { g in
            let start = dragStart ?? camera
            dragStart = start
            camera.yaw = start.yaw + g.translation.width * 0.008
            camera.pitch = min(max(start.pitch + g.translation.height * 0.006, FloorPlanCamera.pitches.lowerBound), FloorPlanCamera.pitches.upperBound)
        }
        .onEnded { _ in dragStart = nil }
    }

    private var magnify: some Gesture {
        MagnifyGesture().onChanged { g in
            let start = zoomStart ?? camera.zoom
            zoomStart = start
            camera.zoom = min(max(start * g.magnification, FloorPlanCamera.zooms.lowerBound), FloorPlanCamera.zooms.upperBound)
        }
        .onEnded { _ in zoomStart = nil }
    }
}
