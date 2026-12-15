import MiHomeKit
import SwiftUI

/// 概览页的 3D 户型：有灯亮着的房间会亮起，摆放的设备显示当前状态；点按房间或设备可查看并控制。
/// “编辑户型”打开平面编辑器，保存后写回米家云。
struct FloorPlanSection: View {
    @Environment(HomeStore.self) private var store
    let home: Home
    let plan: FloorPlan
    @Binding var selected: String?
    @State private var floorId: String?
    @State private var roomId: String?
    @State private var camera = FloorPlanCamera()
    @State private var editing = false
    @State private var restoring: (date: Date, url: URL)?
    @State private var busy = false
    @State private var failure: String?

    var body: some View {
        let floor = plan.floors.first { $0.id == floorId } ?? plan.floors[0]
        let rooms = Dictionary(floor.rooms.map { ($0.id, store.room(for: $0, in: home)) }) { a, _ in a }
        let zones = store.zones(of: home).filter { $0.floorId == floor.id }
        let partitions = store.partitions(of: home).filter { $0.floorId == floor.id }
        let zoneRooms = Dictionary(zones.map { ($0.id, store.room(for: $0, in: home)) }) { a, _ in a }
        // 房间和区域的编号互不重复，合在一起按编号查。
        let areas = rooms.merging(zoneRooms) { a, _ in a }
        let lit = Set(areas.filter { $0.value.map(isLit) ?? false }.keys)
        let placed = floor.devices.compactMap { p in store.snapshot.devices.first { $0.id == p.did }.map { (p, $0) } }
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
                backupMenu
                Button("编辑户型", systemImage: "pencil") { editing = true }.disabled(busy)
            }
            // 和米家一样按时间切换白天、夜晚两种配色，每分钟检查一次。
            TimelineView(.everyMinute) { context in
                let isDay = FloorPlanPalette.isDay(context.date)
                FloorPlanCanvas(floor: floor, zones: zones, partitions: partitions, height: plan.wallHeight, names: areas.compactMapValues { $0?.name },
                                look: look(lit: lit, placed: placed), placed: placed, isDay: isDay,
                                selected: $roomId, selectedDevice: $selected, camera: $camera)
                    .background((isDay ? FloorPlanPalette.day : .night).background)
            }
            // 随窗口变高，占可见区域的大部分，下方内容滚动可见。
            .containerRelativeFrame(.vertical) { height, _ in max(460, height * 0.72) }
            .clipShape(.rect(cornerRadius: 12))
            // 画布背景始终偏深，叠加的图标用深色外观。
            .environment(\.colorScheme, .dark)
            if let zone = zones.first(where: { $0.id == roomId }) {
                details(areas[zone.id] ?? nil, unlinked: "未关联的区域") { store.link(zone, to: $0, in: home) }
            } else if let room = floor.rooms.first(where: { $0.id == roomId }) {
                details(areas[room.id] ?? nil, unlinked: "未关联的房间") { store.link(room, to: $0, in: home) }
            }
        }
        .sheet(isPresented: $editing) {
            FloorPlanEditor(home: home, plan: plan, zones: store.zones(of: home), partitions: store.partitions(of: home), floorId: floor.id)
        }
        .confirmationDialog("恢复备份？", isPresented: Binding { restoring != nil } set: { if !$0 { restoring = nil } },
                            presenting: restoring) { backup in
            Button("恢复") { restore(backup.url) }
        } message: { backup in
            Text("用 \(backup.date.formatted(date: .abbreviated, time: .shortened)) 的备份替换米家云中的户型，米家 App 中的户型也会改变。当前的户型会先备份。")
        }
        .alert("没有恢复", isPresented: Binding { failure != nil } set: { if !$0 { failure = nil } }) {
            Button("好") {}
        } message: { Text(failure ?? "") }
    }

    /// 每次保存前自动备份的云端户型，可从这里恢复。
    @ViewBuilder private var backupMenu: some View {
        let backups = store.floorPlanBackups(of: home)
        if busy {
            ProgressView().controlSize(.small).accessibilityLabel("正在恢复")
        } else if !backups.isEmpty {
            Menu("恢复备份", systemImage: "clock.arrow.circlepath") {
                ForEach(backups, id: \.url) { b in
                    Button(b.date.formatted(date: .abbreviated, time: .shortened)) { restoring = b }
                }
            }
            .fixedSize()
        }
    }

    private func restore(_ url: URL) {
        busy = true
        Task {
            defer { busy = false }
            do { try await store.restoreFloorPlan(from: url, of: home) } catch { failure = error.localizedDescription }
        }
    }

    private func look(lit: Set<String>, placed: [(FloorPlan.PlacedDevice, Device)]) -> FloorPlanLook {
        var look = FloorPlanLook(lit: lit, selectedRoom: roomId)
        for (_, d) in placed {
            var state = FloorPlanLook.Device(isOn: store.isActive(d))
            if store.profile(d)?.category == "curtain" {
                // 位置 100 为完全打开。
                let readings = store.profile(d)?.controls ?? []
                let c = readings.first { $0.key.hasSuffix(".current-position") } ?? readings.first { $0.key.hasSuffix(".target-position") }
                state.openness = c.flatMap { store.values[$0.id]?.doubleValue }.map { min(1, max(0, $0 / 100)) }
                state.isOn = false
            }
            look.devices[d.id] = state
        }
        return look
    }

    private func isLit(_ room: Room) -> Bool { store.lights(in: store.devices(in: room)).contains { store.isOn($0) == true } }

    /// 选中的房间或区域对应的米家房间及其中的设备。
    @ViewBuilder private func details(_ room: Room?, unlinked: String, link: @escaping (Room?) -> Void) -> some View {
        let devices = room.map(store.devices(in:)) ?? []
        HStack(alignment: .firstTextBaseline) {
            Text(room?.name ?? unlinked).font(.headline)
            if room != nil { Text(devices.isEmpty ? "没有设备" : "\(devices.count) 台设备").foregroundStyle(.secondary) }
            Spacer()
            Picker("对应的米家房间", selection: Binding { room?.id } set: { id in
                link(home.rooms.first { $0.id == id })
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

/// 3D 画面与叠加的设备图标；点按地面选择房间或区域。拖动旋转，双指开合缩放。
private struct FloorPlanCanvas: View {
    @Environment(HomeStore.self) private var store
    let floor: FloorPlan.Floor
    let zones: [FloorPlan.Zone]
    let partitions: [FloorPlan.Partition]
    let height: Double
    let names: [String: String]
    let look: FloorPlanLook
    let placed: [(FloorPlan.PlacedDevice, Device)]
    let isDay: Bool
    @Binding var selected: String?
    @Binding var selectedDevice: String?
    @Binding var camera: FloorPlanCamera
    @State private var dragStart: FloorPlanCamera?
    @State private var zoomStart: Double?

    var body: some View {
        let bounds = FloorPlanBounds(floor, partitions: partitions, height: height)
        GeometryReader { geometry in
            let size = geometry.size
            ZStack {
                FloorPlanSceneView(floor: floor, zones: zones, partitions: partitions, height: height, camera: camera, bounds: bounds, size: size, look: look, isDay: isDay)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                Color.clear.contentShape(.rect)
                    .onTapGesture { location in
                        let p = camera.ground(at: location, bounds, size)
                        toggle(p.flatMap { p in zones.zone(at: p)?.id ?? floor.rooms.first { $0.contains(p) }?.id })
                    }
                    .gesture(drag)
                    .simultaneousGesture(magnify)
                    .accessibilityHidden(true)
                // 同一位置可能有多台设备（如布帘和纱帘），依次错开。
                ForEach(Array(placed.enumerated()), id: \.offset) { i, item in
                    let (p, d) = item
                    let overlap = placed[..<i].count { $0.0.center.distance(to: p.center) < 0.3 }
                    badge(d).position(camera.project(p.center, y: FloorPlanScene.badgeHeight(p, wallHeight: height), bounds, size))
                        .offset(x: CGFloat(overlap) * 26)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("3D 户型")
        // 画面上不显示房间名称，旁白仍可逐个选择房间。
        .accessibilityChildren {
            ForEach(floor.rooms) { label($0.id, unlinked: "未关联的房间") }
            ForEach(zones) { label($0.id, unlinked: "未关联的区域") }
        }
    }

    private func toggle(_ id: String?) { selected = selected == id ? nil : id }

    private func label(_ id: String, unlinked: String) -> some View {
        let name = names[id], isLit = look.lit.contains(id)
        return Button(name ?? unlinked) { toggle(id) }
            .accessibilityValue(name == nil ? "" : isLit ? "有灯亮着" : "没有灯亮着")
            .accessibilityAddTraits(selected == id ? .isSelected : [])
    }

    private func badge(_ d: Device) -> some View {
        let isOn = look.devices[d.id]?.isOn == true, isSelected = selectedDevice == d.id
        return Button { selectedDevice = isSelected ? nil : d.id } label: {
            Image(systemName: symbolName(category: store.profile(d)?.category ?? "", isOn: isOn))
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(isOn ? Color.white : .primary)
                .frame(width: 22, height: 22)
                .background(isOn ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.regularMaterial), in: .circle)
                .overlay { Circle().strokeBorder(isSelected ? Color.accentColor : Color.primary.opacity(0.15), lineWidth: isSelected ? 2 : 0.5) }
                .opacity(d.isOnline ? 1 : 0.5)
        }
        .buttonStyle(.plain)
        .help("\(d.name)：\(store.statusText(d))")
        .accessibilityLabel(d.name)
        .accessibilityValue(store.statusText(d))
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
