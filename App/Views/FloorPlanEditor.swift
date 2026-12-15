import MiHomeKit
import SwiftUI

/// 平面编辑时选中的对象。设备按摆放位置成组，选中时记组里的第一台。
enum PlanSelection: Hashable {
    case room(String), furniture(String), device(String), opening(String), zone(String), partition(String)
}

/// 一次编辑：开始时的户型、当前编辑稿和撤销记录。
struct PlanEditing {
    let base: FloorPlan
    private(set) var draft: FloorPlanDraft
    private(set) var undo: [FloorPlanDraft] = [], redo: [FloorPlanDraft] = []

    private let baseZones: [FloorPlan.Zone]
    private let basePartitions: [FloorPlan.Partition]

    init(_ plan: FloorPlan, zones: [FloorPlan.Zone], partitions: [FloorPlan.Partition]) {
        base = plan; baseZones = zones; basePartitions = partitions
        draft = FloorPlanDraft(plan, zones: zones, partitions: partitions)
    }

    /// 需要写入米家云的改动，不含只存本机的区域和独立墙段。
    var planChanged: Bool { !draft.raw.isEquivalent(to: base.raw) }
    var hasChanges: Bool { planChanged || draft.zones != baseZones || draft.partitions != basePartitions }
    var plan: FloorPlan { draft.plan ?? base }

    /// 修改编辑稿并记入撤销。
    mutating func change(_ edit: (inout FloorPlanDraft) -> Void) {
        var next = draft
        edit(&next)
        commit(next)
    }

    /// 改到没有可显示的房间时放弃这次修改。
    mutating func commit(_ next: FloorPlanDraft) {
        guard next != draft, next.plan != nil else { return }
        undo.append(draft)
        redo = []
        draft = next
    }

    mutating func undoLast() {
        guard let last = undo.popLast() else { return }
        redo.append(draft); draft = last
    }

    mutating func redoLast() {
        guard let next = redo.popLast() else { return }
        undo.append(draft); draft = next
    }
}

/// 与米家 App 一致的平面户型编辑器。
/// “房间”中拖入空房间和门窗，拖动墙上的箭头调整房间；“设备”中选房间后拖入家具和设备，点选后可移动、旋转或删除。
/// 完成后写回米家云。
struct FloorPlanEditor: View {
    enum Tab: Hashable { case rooms, devices }
    enum Shelf: Hashable { case furniture, devices }
    /// 点一下后在平面图上拖动画出的组件。
    enum DrawTool: Hashable { case zone, wall }

    @Environment(HomeStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let home: Home
    @State private var editing: PlanEditing
    @State private var floorId: String
    @State private var tab = Tab.rooms
    @State private var shelf = Shelf.furniture
    @State private var selection: PlanSelection?
    /// “设备”中当前的房间：左侧列出它的设备，新家具默认放进它。
    @State private var focusRoom: String?
    /// 拖动中的预览稿，松开后才记入撤销。
    @State private var preview: FloorPlanDraft?
    @State private var action: DragAction?
    @State private var zoom = 1.0
    @State private var pan = CGSize.zero
    /// 平面图逆时针转过的角度，单位为度，一直累加，保证每次都朝同一方向转。只改变画面，不改户型。
    @State private var angle = 0.0
    /// 镜像翻转过的次数，只用来播放翻转的过渡；户型本身的翻转记在编辑稿里。
    @State private var flips = 0.0
    @State private var zoomStart: Double?
    /// 正在画区域或墙，在平面图上拖动画出。
    @State private var drawing: DrawTool?
    @State private var saving = false
    @State private var confirmingSave = false
    @State private var confirmingExit = false
    @State private var conflict = false
    @State private var failure: String?

    init(home: Home, plan: FloorPlan, zones: [FloorPlan.Zone], partitions: [FloorPlan.Partition], floorId: String) {
        self.home = home
        _editing = State(initialValue: PlanEditing(plan, zones: zones, partitions: partitions))
        _floorId = State(initialValue: floorId)
    }

    /// 一次按下到松开的拖动在做什么。
    enum DragAction {
        case pan(start: CGSize)
        case furniture(String, from: FloorPlan.Point)
        case devices([String], from: FloorPlan.Point)
        case opening(String, from: FloorPlan.Point)
        /// 拖动门窗的一端，另一端不动。
        case openingEnd(String, fixed: FloorPlan.Point)
        case wall(room: String, FloorPlan.Point, FloorPlan.Point)
        /// 框选新区域、移动区域、拖动区域的一条边。
        case drawZone(String), zone(String), zoneEdge(String, FloorPlan.Zone.Edge)
        /// 画新的墙段、移动墙段、拖动墙段的一端。
        case drawPartition(String), partition(String), partitionEnd(String, FloorPlan.Partition.End, from: FloorPlan.Point)
        /// 按下后还没有移动，松开时算作点按。
        case pending(Hit)
    }

    /// 按下的位置落在什么上。
    enum Hit {
        case none, room(String), item(PlanSelection)
        case wall(room: String, FloorPlan.Point, FloorPlan.Point)
        case openingEnd(String, fixed: FloorPlan.Point)
        case zoneEdge(String, FloorPlan.Zone.Edge)
        case partitionEnd(String, FloorPlan.Partition.End)
    }

    var body: some View {
        let plan = (preview?.plan) ?? editing.plan
        let floor = plan.floors.first { $0.id == floorId } ?? plan.floors[0]
        VStack(spacing: 0) {
            topBar
            GeometryReader { geometry in
                ZStack(alignment: .topLeading) {
                    PlanCamera(angle: angle, zoom: zoom, pan: pan, flips: flips, flipsTarget: flips) { angle, zoom, pan, flip in
                        // 按开始编辑时的户型取景，拖动墙或添加房间时画面不会跟着跳动。
                        planArea(floor, PlanLayout(floor: editing.base.floors.first { $0.id == floor.id } ?? floor,
                                                   size: geometry.size, zoom: zoom, pan: pan, angle: angle, flip: flip))
                    }
                    palette(floor).padding(.leading, 24).padding(.vertical, 24)
                    bottomBar(plan)
                }
                .clipped()
            }
        }
        .background(Self.canvas)
        .frame(minWidth: 980, idealWidth: 1200, minHeight: 700, idealHeight: 860)
        .environment(\.colorScheme, .light)
        .onDeleteCommand { delete(selection) }
        .onAppear { focusRoom = focusRoom ?? floorRooms.first?.id }
        .onChange(of: tab) { selection = nil; drawing = nil }
        .confirmationDialog(editing.planChanged ? "把户型保存到米家云？" : "保存区域和墙？", isPresented: $confirmingSave) {
            Button("保存") { save(overwrite: false) }
        } message: {
            Text(!editing.planChanged ? "区域和单独画的墙只保存在这台 Mac，不会写入米家云，米家 App 中看不到。" : "米家 App 中的户型也会随之改变。保存前会在本机备份云端当前的户型，可在户型旁的“恢复备份”中恢复。")
        }
        .confirmationDialog("退出编辑？", isPresented: $confirmingExit) {
            Button("放弃修改", role: .destructive) { dismiss() }
            Button("继续编辑", role: .cancel) {}
        } message: {
            Text("所做的修改还没有保存。")
        }
        .alert("户型已被其他人改动", isPresented: $conflict) {
            Button("用我的修改覆盖", role: .destructive) { save(overwrite: true) }
            Button("放弃我的修改") {
                Task { await store.reloadFloorPlan(of: home) }
                dismiss()
            }
            Button("继续编辑", role: .cancel) {}
        } message: {
            Text("你开始编辑后，云端的户型有了变化，可能是在米家 App 中改动的。覆盖会替换掉那些变化。")
        }
        .alert("没有保存", isPresented: Binding { failure != nil } set: { if !$0 { failure = nil } }) {
            Button("好") {}
        } message: { Text(failure ?? "") }
    }

    /// 平面图和跟着它走的名称、图钉、操作按钮。
    private func planArea(_ floor: FloorPlan.Floor, _ layout: PlanLayout) -> some View {
        let pins = devicePins(floor), zones = zones(on: floor)
        return ZStack(alignment: .topLeading) {
            PlanDrawing(floor: floor, zones: zones, partitions: partitions(on: floor), layout: layout, tab: tab, selection: selection, focusRoom: focusRoom, showsHandles: !isDragging)
                .contentShape(.rect)
                .pointerStyle(drawing != nil ? .rectSelection : nil)
                .gesture(drag(floor, pins, layout))
                .simultaneousGesture(MagnifyGesture().onChanged { g in
                    let start = zoomStart ?? zoom
                    zoomStart = start
                    zoom = min(max(start * g.magnification, 0.4), 4)
                }.onEnded { _ in zoomStart = nil })
                .dropDestination(for: String.self) { items, location in
                    guard let item = items.first else { return false }
                    return add(item, at: layout.plan(location), floor)
                }
            roomLabels(floor, zones, layout)
            zoneLabels(zones, layout)
            if tab == .devices { pinViews(pins, layout) }
            if !isDragging { selectionControls(floor, pins, layout) }
        }
    }

    /// 正在拖动（不是刚按下）。拖动时隐藏拖动柄和按钮。
    private var isDragging: Bool {
        switch action {
        case nil, .pending: false
        default: true
        }
    }

    static let canvas = Color(red: 0.965, green: 0.965, blue: 0.975)

    private func zones(on floor: FloorPlan.Floor) -> [FloorPlan.Zone] {
        (preview ?? editing.draft).zones.filter { $0.floorId == floor.id }
    }

    private func partitions(on floor: FloorPlan.Floor) -> [FloorPlan.Partition] {
        (preview ?? editing.draft).partitions.filter { $0.floorId == floor.id }
    }

    /// “设备”中这个点所属的地方：已关联的区域优先，其次是房间。
    private func area(at p: FloorPlan.Point, _ floor: FloorPlan.Floor) -> String? {
        zones(on: floor).filter { $0.roomId != nil }.zone(at: p)?.id ?? floor.rooms.first { $0.contains(p) }?.id
    }

    private var floorRooms: [FloorPlan.Room] {
        (editing.plan.floors.first { $0.id == floorId } ?? editing.plan.floors[0]).rooms
    }

    // MARK: 顶栏与底栏

    private var topBar: some View {
        HStack {
            Button("退出") { if editing.hasChanges { confirmingExit = true } else { dismiss() } }
                .disabled(saving)
            Spacer()
            HStack(spacing: 0) {
                segment("房间", .rooms)
                segment("设备", .devices)
            }
            .padding(3)
            .background(Color.black.opacity(0.06), in: .rect(cornerRadius: 12))
            .frame(width: 380)
            Spacer()
            if saving {
                ProgressView().controlSize(.small).accessibilityLabel("正在保存")
            } else {
                Button("生成") { if editing.hasChanges { confirmingSave = true } else { dismiss() } }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .buttonStyle(.plain)
        .font(.title3.weight(.medium))
        .padding(.horizontal, 24).padding(.top, 14).padding(.bottom, 8)
    }

    private func segment(_ title: String, _ value: Tab) -> some View {
        Button { tab = value } label: {
            Text(title).font(.body.weight(tab == value ? .semibold : .regular))
                .foregroundStyle(tab == value ? .primary : .secondary)
                .frame(maxWidth: .infinity).frame(height: 32)
                .background(tab == value ? Color.white : .clear, in: .rect(cornerRadius: 10))
                .shadow(color: .black.opacity(tab == value ? 0.08 : 0), radius: 2, y: 1)
                .contentShape(.rect)
        }
        .accessibilityAddTraits(tab == value ? .isSelected : [])
    }

    private func bottomBar(_ plan: FloorPlan) -> some View {
        VStack {
            Spacer()
            HStack(spacing: 12) {
                Spacer().frame(width: 290)
                Menu {
                    ForEach(plan.floors) { f in
                        Button(f.name) { floorId = f.id; selection = nil; focusRoom = f.rooms.first?.id }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(plan.floors.first { $0.id == floorId }?.name ?? "")
                        Image(systemName: "arrowtriangle.down.fill").font(.system(size: 8))
                    }
                    .foregroundStyle(.primary)
                }
                .menuStyle(.button).buttonStyle(.plain).fixedSize()
                .help("切换楼层")
                Spacer()
                // 转向后长宽互换，重新取景，让整层都能看到。
                Button("旋转 90°", systemImage: "rotate.left") {
                    withAnimation(reduceMotion ? nil : .smooth(duration: 0.5)) { angle += 90; zoom = 1; pan = .zero }
                }
                    .labelStyle(.iconOnly).buttonStyle(RoundButtonStyle())
                    .help("把平面图逆时针旋转 90°")
                Button("镜像翻转", systemImage: "arrow.left.and.right.righttriangle.left.righttriangle.right") { mirror() }
                    .labelStyle(.iconOnly).buttonStyle(RoundButtonStyle())
                    .help("把当前楼层左右镜像翻转")
                HStack(spacing: 0) {
                    Button("撤销", systemImage: "arrow.uturn.backward") { editing.undoLast(); selection = nil }
                        .keyboardShortcut("z").disabled(editing.undo.isEmpty)
                    Divider().frame(height: 18)
                    Button("重做", systemImage: "arrow.uturn.forward") { editing.redoLast(); selection = nil }
                        .keyboardShortcut("z", modifiers: [.command, .shift]).disabled(editing.redo.isEmpty)
                }
                .labelStyle(.iconOnly).buttonStyle(RoundButtonStyle(capsule: true))
            }
            .padding(.trailing, 24).padding(.bottom, 24)
        }
    }

    // MARK: 左侧组件栏

    @ViewBuilder private func palette(_ floor: FloorPlan.Floor) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            switch tab {
            case .rooms:
                Text("拖动添加").font(.title3).frame(maxWidth: .infinity).padding(.top, 22)
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 26) {
                    paletteItem("空房间", payload: "room") { RoomIcon() }
                    paletteItem("门", payload: "door") { OpeningIcon(isDoor: true) }
                    paletteItem("窗", payload: "window") { OpeningIcon(isDoor: false) }
                    drawButton("墙", .wall, payload: "wall", help: "在平面图上画一段不围成房间的墙", floor) {
                        Capsule().fill(PlanDrawing.wall).frame(width: 50, height: 5).rotationEffect(.degrees(-35))
                    }
                    drawButton("区域", .zone, payload: "zone", help: "在平面图上框选没有墙的区域", floor) {
                        RoundedRectangle(cornerRadius: 3).fill(PlanDrawing.zoneFill)
                            .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(PlanDrawing.zoneEdge, style: .init(lineWidth: 2, dash: [5, 3])))
                            .frame(width: 44, height: 44)
                    }
                }
                .padding(.horizontal, 10)
                Text(drawingHint)
                    .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 20)
            case .devices:
                deviceShelf(floor)
            }
            Spacer(minLength: 0)
        }
        .frame(width: 250)
        .frame(maxHeight: .infinity)
        .background(.white, in: .rect(cornerRadius: 20))
    }

    private var drawingHint: String {
        switch drawing {
        case .zone: "在平面图上拖动，框出区域。按 Esc 取消。"
        case .wall: "在平面图上拖动，画出一段墙。按 Esc 取消。"
        case nil: "“墙”用来画隔断等不围成房间的墙，“区域”用来划分没有墙的空间。点一下后在平面图上拖动画出，只保存在这台 Mac。"
        }
    }

    /// 与其他组件不同，墙和区域不是拖进来的，点一下后在平面图上画。
    private func drawButton(_ name: String, _ tool: DrawTool, payload: String, help: String, _ floor: FloorPlan.Floor,
                            @ViewBuilder icon: () -> some View) -> some View {
        let isActive = drawing == tool
        return Button { drawing = isActive ? nil : tool; selection = nil } label: {
            VStack(spacing: 8) {
                icon().frame(width: 70, height: 62)
                Text(name).font(.callout)
            }
            .frame(maxWidth: .infinity)
            .background { if isActive { RoundedRectangle(cornerRadius: 10).fill(PlanDrawing.accent.opacity(0.12)).padding(.vertical, -6) } }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .keyboardShortcut(isActive ? KeyboardShortcut.cancelAction : nil)
        .help(help)
        .accessibilityAddTraits(isActive ? .isSelected : [])
        .accessibilityAction(named: "添加到平面图") { _ = add(payload, at: nil, floor) }
    }

    @ViewBuilder private func deviceShelf(_ floor: FloorPlan.Floor) -> some View {
        let zone = zones(on: floor).first { $0.id == focusRoom }
        let room = floor.rooms.first { $0.id == focusRoom }
        let devices = shelfDevices(zone.map(\.roomId) ?? room?.id)
        let placed = devices.filter { d in floor.devices.contains { $0.did == d.id } }.count
        VStack(alignment: .leading, spacing: 2) {
            Text(zone.map(zoneName) ?? room.map { $0.name.isEmpty ? "未命名" : $0.name } ?? "选择房间").font(.title3)
            Text(shelf == .devices ? "\(placed)/\(devices.count)" : " ").font(.caption).foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 16).padding(.top, 18)
        HStack(spacing: 0) {
            shelfSegment("家具", .furniture)
            shelfSegment("设备", .devices)
        }
        .padding(3)
        .background(Color.black.opacity(0.05), in: .rect(cornerRadius: 12))
        .padding(.horizontal, 8)
        ScrollView {
            switch shelf {
            case .furniture:
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 18) {
                    ForEach(FloorPlan.Furniture.catalog, id: \.type) { item in
                        paletteItem(Self.furnitureName(item.type, item.name), payload: "furniture:" + item.type) {
                            FurnitureIcon(type: item.type)
                        }
                    }
                }
                .padding(.horizontal, 10).padding(.vertical, 6)
            case .devices:
                if devices.isEmpty {
                    Text("这个房间没有可在户型中显示的设备").font(.callout).foregroundStyle(.secondary)
                        .multilineTextAlignment(.center).frame(maxWidth: .infinity).padding(.top, 160).padding(.horizontal, 20)
                } else {
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 18) {
                        ForEach(devices) { d in
                            let isPlaced = floor.devices.contains { $0.did == d.id }
                            paletteItem(d.name, payload: "device:" + d.id, enabled: !isPlaced) {
                                DeviceIcon(category: store.profile(d)?.category ?? "", size: 30)
                            }
                            .help(isPlaced ? "已在户型中" : "拖到平面图上摆放\(d.name)")
                        }
                    }
                    .padding(.horizontal, 10).padding(.vertical, 6)
                }
            }
        }
    }

    private func shelfSegment(_ title: String, _ value: Shelf) -> some View {
        Button { shelf = value } label: {
            Text(title).foregroundStyle(shelf == value ? .primary : .secondary)
                .frame(maxWidth: .infinity).frame(height: 34)
                .background(shelf == value ? Color.white : .clear, in: .rect(cornerRadius: 10))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(shelf == value ? .isSelected : [])
    }

    /// 两种四座沙发同名，加上方向区分。
    static func furnitureName(_ type: String, _ name: String) -> String {
        type.hasSuffix("-left") ? name + "（左）" : type.hasSuffix("-right") ? name + "（右）" : name
    }

    /// 房间里能在户型中显示的设备：种类在米家户型支持的范围内。
    private func shelfDevices(_ roomId: String?) -> [Device] {
        guard let r = home.rooms.first(where: { $0.id == roomId }) else { return [] }
        return store.devices(in: r).filter { FloorPlan.PlacedDevice.placeTypes[store.profile($0)?.category ?? ""] != nil }
    }

    private func paletteItem(_ name: String, payload: String, enabled: Bool = true, @ViewBuilder icon: () -> some View) -> some View {
        let icon = icon()
        return VStack(spacing: 8) {
            icon.frame(width: 70, height: 62)
            Text(name).font(.callout).lineLimit(1).truncationMode(.tail)
        }
        .frame(maxWidth: .infinity)
        .opacity(enabled ? 1 : 0.35)
        .contentShape(.rect)
        .draggable(enabled ? payload : "") { icon.frame(width: 70, height: 62).background(.white.opacity(0.9), in: .rect(cornerRadius: 10)) }
        .help("拖到平面图上添加\(name)")
        .accessibilityElement(children: .combine)
        .accessibilityAction(named: "添加到平面图") {
            if enabled { _ = add(payload, at: nil, editing.plan.floors.first { $0.id == floorId } ?? editing.plan.floors[0]) }
        }
    }

    // MARK: 房间名称

    /// 房间名称。“房间”中选中的房间显示为按钮，可选择对应的米家房间；“设备”中当前房间以外的名称变灰。
    private func roomLabels(_ floor: FloorPlan.Floor, _ zones: [FloorPlan.Zone], _ layout: PlanLayout) -> some View {
        let used = Set(floor.rooms.map(\.id))
        return ForEach(floor.rooms) { room in
            let name = room.name.isEmpty ? "未命名" : room.name
            Group {
                if tab == .rooms, selection == .room(room.id) {
                    Menu {
                        ForEach(home.rooms) { r in
                            Button(r.name) {
                                editing.change { $0.linkRoom(room.id, to: r.id, name: r.name) }
                                selection = .room(r.id)
                            }
                            .disabled(used.contains(r.id) && r.id != room.id)
                        }
                    } label: { pickerLabel(name) }
                    .menuStyle(.button).buttonStyle(.plain).fixedSize()
                    .help("选择对应的米家房间")
                } else {
                    Text(name).font(.callout.weight(.semibold))
                        .foregroundStyle(tab == .devices && focusRoom != room.id ? Color.secondary.opacity(0.7) : .primary)
                        .allowsHitTesting(false)
                }
            }
            .position(layout.screen(room.labelPoint(avoiding: zones)))
        }
    }

    // MARK: 区域名称

    private func zoneName(_ zone: FloorPlan.Zone) -> String { store.room(for: zone, in: home)?.name ?? "未命名区域" }

    /// 区域名称，选中时可选择对应的米家房间。多个区域可以对应同一个房间。
    private func zoneLabels(_ zones: [FloorPlan.Zone], _ layout: PlanLayout) -> some View {
        ForEach(zones) { zone in
            Group {
                if tab == .rooms, selection == .zone(zone.id) {
                    Menu {
                        Button("不关联") { editing.change { $0.linkZone(zone.id, to: nil) } }
                        Divider()
                        ForEach(home.rooms) { r in
                            Button(r.name) { editing.change { $0.linkZone(zone.id, to: r.id) } }
                        }
                    } label: { pickerLabel(zoneName(zone)) }
                    .menuStyle(.button).buttonStyle(.plain).fixedSize()
                    .help("选择对应的米家房间")
                } else {
                    Text(zoneName(zone)).font(.callout.weight(.semibold))
                        .foregroundStyle(tab == .devices && focusRoom != zone.id ? Color.secondary.opacity(0.7) : PlanDrawing.zoneText)
                        .allowsHitTesting(false)
                }
            }
            .position(layout.screen(zone.center))
        }
    }

    /// 选中的房间或区域的名称，点按弹出菜单。
    private func pickerLabel(_ name: String) -> some View {
        HStack(spacing: 3) {
            Text(name)
            Image(systemName: "chevron.up.chevron.down").font(.caption2)
        }
        .font(.callout.weight(.semibold)).foregroundStyle(.primary)
        .padding(.horizontal, 12).padding(.vertical, 6)
        .background(.white, in: .capsule)
        .shadow(color: .black.opacity(0.1), radius: 4, y: 1)
    }

    // MARK: 设备图钉

    /// 摆在同一处的设备（如窗户上的布帘和纱帘）合成一个图钉。
    struct Pin: Identifiable {
        let center: FloorPlan.Point
        var devices: [FloorPlan.PlacedDevice]
        var id: String { devices[0].did }
        /// 晾衣架照米家画成俯视的两根横杆，不显示图钉。
        var isShape: Bool { devices.count == 1 && devices[0].type == "airer" }
        /// 窗帘、门锁跟着门窗，不能单独拖动。
        var movable: Bool { devices.allSatisfy { ![3, 4].contains(FloorPlan.PlacedDevice.placeTypes[$0.type]?.first ?? 0) } }
    }

    private func devicePins(_ floor: FloorPlan.Floor) -> [Pin] {
        var pins: [Pin] = []
        for d in floor.devices {
            if let i = pins.firstIndex(where: { $0.center.distance(to: d.center) < 0.05 }) { pins[i].devices.append(d) }
            else { pins.append(Pin(center: d.center, devices: [d])) }
        }
        return pins
    }

    /// 图钉的圆头在设备位置上方。
    static func pinHead(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x, y: p.y - 24) }

    private func pinViews(_ pins: [Pin], _ layout: PlanLayout) -> some View {
        ForEach(pins.filter { !$0.isShape }) { pin in
            let isSelected = selection.map { s in pin.devices.contains { .device($0.did) == s } } ?? false
            PinView(symbol: pin.devices.count > 1 ? nil : symbol(pin.devices[0]), count: pin.devices.count, isSelected: isSelected)
                .position(Self.pinHead(layout.screen(pin.center)).applying(.init(translationX: 0, y: 4)))
                .allowsHitTesting(false)
        }
    }

    private func category(_ d: FloorPlan.PlacedDevice) -> String {
        store.snapshot.devices.first { $0.id == d.did }.flatMap { store.profile($0)?.category } ?? d.type
    }

    private func symbol(_ d: FloorPlan.PlacedDevice) -> String { symbolName(category: category(d), isOn: true) }

    private func deviceName(_ d: FloorPlan.PlacedDevice) -> String {
        store.snapshot.devices.first { $0.id == d.did }?.name ?? d.type
    }

    // MARK: 选中对象的操作

    @ViewBuilder private func selectionControls(_ floor: FloorPlan.Floor, _ pins: [Pin], _ layout: PlanLayout) -> some View {
        switch selection {
        case .room(let id) where tab == .rooms:
            if let room = floor.rooms.first(where: { $0.id == id }) {
                DeleteButton(label: "删除房间") { delete(selection) }
                    .position(layout.screen(room.labelPoint(avoiding: zones(on: floor))).applying(.init(translationX: 0, y: -46)))
            }
        case .zone(let id):
            if let zone = zones(on: floor).first(where: { $0.id == id }) {
                // 区域可能很小，按钮放在上方，不挡住边上的拖动柄。
                let top = zone.area.outline.map { layout.screen($0).y }.min()!
                DeleteButton(label: "删除区域") { delete(selection) }
                    .position(x: layout.screen(zone.center).x, y: max(24, top - 36))
            }
        case .opening(let id):
            if let o = floor.openings.first(where: { $0.id == id }), let ends = layout.openingEnds(o, floor) {
                DeleteButton(label: o.isDoor ? "删除门" : "删除窗") { delete(selection) }
                    .position(beside(ends.0, ends.1, floor, layout))
            }
        case .partition(let id):
            if let w = partitions(on: floor).first(where: { $0.id == id }) {
                DeleteButton(label: "删除墙") { delete(selection) }
                    .position(beside(w.from, w.to, floor, layout))
            }
        case .furniture(let id):
            if let f = floor.furniture.first(where: { $0.id == id }) {
                let rect = layout.bounds(of: f)
                let fallback = FloorPlan.Furniture.catalog.first { $0.type == f.type }?.name ?? "家具"
                FurnitureCallout(type: f.type, name: Self.furnitureName(f.type, f.name.isEmpty ? fallback : f.name)) {
                    delete(selection)
                }
                .position(x: rect.midX, y: rect.minY - 46)
                Button { editing.change { $0.rotateFurniture(id, to: f.rotation + 90) } } label: {
                    Image(systemName: "rotate.right").font(.system(size: 16, weight: .medium)).foregroundStyle(.primary)
                        .frame(width: 38, height: 38).background(.white, in: .circle)
                        .shadow(color: .black.opacity(0.15), radius: 4, y: 1)
                }
                .buttonStyle(.plain).help("旋转 90°").accessibilityLabel("旋转 90°")
                .position(x: rect.midX, y: rect.maxY + 30)
            }
        case .device(let did):
            if let pin = pins.first(where: { $0.devices.contains { $0.did == did } }) {
                let head = pin.isShape ? CGPoint(x: layout.screen(pin.center).x, y: layout.screen(pin.center).y - 0.8 * layout.scale + 10)
                    : Self.pinHead(layout.screen(pin.center))
                HStack(spacing: 18) {
                    ForEach(pin.devices, id: \.did) { d in
                        VStack(spacing: 6) {
                            DeviceIcon(category: category(d), size: 24)
                                .frame(width: 44, height: 34)
                                .overlay(alignment: .topTrailing) {
                                    DeleteButton(label: "从户型中移除\(deviceName(d))", size: 20) {
                                        editing.change { $0.removeDevice(d.did) }
                                        selection = nil
                                    }
                                    .offset(x: 12, y: -8)
                                }
                            Text(deviceName(d)).font(.caption).lineLimit(1).frame(maxWidth: 90)
                        }
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 10)
                .background(.white, in: .rect(cornerRadius: 14))
                .shadow(color: .black.opacity(0.12), radius: 8, y: 2)
                .fixedSize()
                .position(x: head.x, y: head.y - 62)
            }
        default:
            EmptyView()
        }
    }

    /// 门窗或墙段中点旁边放删除按钮的位置，优先朝房间内的一侧。
    private func beside(_ a: FloorPlan.Point, _ b: FloorPlan.Point, _ floor: FloorPlan.Floor, _ layout: PlanLayout) -> CGPoint {
        let sa = layout.screen(a), sb = layout.screen(b), c = layout.edgeHandle((a, b))
        let l = max(1, sa.distance(to: sb)), nx = -(sb.y - sa.y) / l, ny = (sb.x - sa.x) / l
        let inside = floor.rooms.contains { $0.contains(layout.plan(CGPoint(x: c.x + nx * 40, y: c.y + ny * 40))) }
        let s: CGFloat = inside ? 46 : -46
        return CGPoint(x: c.x + nx * s, y: c.y + ny * s)
    }

    // MARK: 拖动

    private func drag(_ floor: FloorPlan.Floor, _ pins: [Pin], _ layout: PlanLayout) -> some Gesture {
        DragGesture(minimumDistance: 0).onChanged { g in
            let p = layout.plan(g.location), start = layout.plan(g.startLocation)
            if action == nil, let drawing {
                let id = UUID().uuidString.lowercased()
                action = drawing == .zone ? .drawZone(id) : .drawPartition(id)
            }
            if action == nil { action = .pending(hitTest(g.startLocation, floor, pins, layout)) }
            if case .pending(let hit) = action, hypot(g.translation.width, g.translation.height) > 3 {
                action = begin(hit, floor, pins)
            }
            guard let action else { return }
            var next = editing.draft
            switch action {
            case .pending: return
            case .pan(let s):
                pan = CGSize(width: s.width + g.translation.width, height: s.height + g.translation.height)
                return
            case .furniture(let id, let from): next.moveFurniture(id, to: snap(from.offset(by: start, p)))
            case .devices(let dids, let from):
                for did in dids { next.moveDevice(did, to: snap(from.offset(by: start, p))) }
            case .opening(let id, let from): next.moveOpening(id, to: from.offset(by: start, p))
            case .openingEnd(let id, let fixed): next.resizeOpening(id, keeping: fixed, dragTo: p)
            case .drawZone(let id): next.addZone(id: id, from: start, to: p, floor: floor.id)
            case .zone(let id): next.moveZone(id, by: p.x - start.x, p.z - start.z)
            case .zoneEdge(let id, let edge): next.resizeZone(id, edge, to: p)
            case .drawPartition(let id): next.addPartition(id: id, from: start, to: p, floor: floor.id)
            case .partition(let id): next.movePartition(id, by: p.x - start.x, p.z - start.z)
            case .partitionEnd(let id, let end, let from): next.resizePartition(id, end, to: from.offset(by: start, p))
            case .wall(let room, let a, let b):
                // 只沿墙的法线方向移动，对齐到 5 厘米。
                let l = a.distance(to: b), nx = -(b.z - a.z) / l, nz = (b.x - a.x) / l
                let d = (p.x - start.x) * nx + (p.z - start.z) * nz
                let snapped = (d * 20).rounded() / 20
                next.moveWall(from: a, to: b, by: nx * snapped, nz * snapped, room: room, floor: floor.id)
            }
            preview = next
        }
        .onEnded { _ in
            if case .pending(let hit) = action {
                tap(hit)
                if case .item(let s) = hit { focus(on: s, floor) }
            }
            if let preview { editing.commit(preview) }
            // 画得太小时没有加上，留在绘制状态。
            if case .drawZone(let id) = action, editing.draft.zones.contains(where: { $0.id == id }) {
                selection = .zone(id)
                drawing = nil
            }
            if case .drawPartition(let id) = action, editing.draft.partitions.contains(where: { $0.id == id }) {
                selection = .partition(id)
                drawing = nil
            }
            preview = nil
            action = nil
        }
    }

    private func tap(_ hit: Hit) {
        switch hit {
        case .none: selection = nil
        case .room(let id):
            if tab == .devices { focusRoom = id; selection = nil } else { selection = .room(id) }
        case .item(.zone(let id)) where tab == .devices: focusRoom = id; selection = nil
        case .item(let s): selection = s
        case .wall, .openingEnd, .zoneEdge, .partitionEnd: break
        }
    }

    /// “设备”中选中家具或设备时，左侧跟着切到它所在的房间。
    private func focus(on s: PlanSelection, _ floor: FloorPlan.Floor) {
        guard tab == .devices else { return }
        let spot: FloorPlan.Point? = switch s {
        case .furniture(let id): floor.furniture.first { $0.id == id }?.center
        case .device(let did): floor.devices.first { $0.did == did }?.center
        default: nil
        }
        if let spot, let id = area(at: spot, floor) ?? floor.rooms.first(where: { floor.rooms(around: spot).contains($0.id) })?.id {
            focusRoom = id
        }
    }

    private func begin(_ hit: Hit, _ floor: FloorPlan.Floor, _ pins: [Pin]) -> DragAction {
        switch hit {
        case .wall(let room, let a, let b): return .wall(room: room, a, b)
        case .openingEnd(let id, let fixed): return .openingEnd(id, fixed: fixed)
        case .zoneEdge(let id, let edge): return .zoneEdge(id, edge)
        case .partitionEnd(let id, let end):
            if let w = partitions(on: floor).first(where: { $0.id == id }) { return .partitionEnd(id, end, from: w.point(end)) }
        case .item(let s):
            switch s {
            case .furniture(let id):
                if let f = floor.furniture.first(where: { $0.id == id }) { selection = s; return .furniture(id, from: f.center) }
            case .device(let did):
                if let pin = pins.first(where: { $0.devices.contains { $0.did == did } }), pin.movable {
                    selection = s; return .devices(pin.devices.map(\.did), from: pin.center)
                }
            case .opening(let id):
                if let o = floor.openings.first(where: { $0.id == id }) { selection = s; return .opening(id, from: o.center) }
            case .zone(let id):
                // 选中后才能移动，否则拖动的是画面。
                if tab == .rooms, selection == s { return .zone(id) }
            case .partition(let id): selection = s; return .partition(id)
            case .room: break
            }
        default: break
        }
        return .pan(start: pan)
    }

    /// 按下的位置落在什么上。“房间”中依次是选中对象的拖动柄、门窗、独立墙段、区域、房间；“设备”中依次是设备、家具、已关联的区域、房间。
    private func hitTest(_ s: CGPoint, _ floor: FloorPlan.Floor, _ pins: [Pin], _ layout: PlanLayout) -> Hit {
        let p = layout.plan(s)
        let zones = zones(on: floor).filter { tab == .rooms || $0.roomId != nil }
        let room = zones.zone(at: p).map { Hit.item(.zone($0.id)) } ?? floor.rooms.first { $0.contains(p) }.map { Hit.room($0.id) } ?? .none
        switch tab {
        case .rooms:
            if case .opening(let id) = selection, let o = floor.openings.first(where: { $0.id == id }),
               let ends = layout.openingEnds(o, floor) {
                for (end, fixed) in [(ends.0, ends.1), (ends.1, ends.0)] where layout.endHandle(end, from: fixed).distance(to: s) < 14 {
                    return .openingEnd(id, fixed: fixed)
                }
            }
            if case .room(let id) = selection, let r = floor.rooms.first(where: { $0.id == id }),
               let e = r.edges.min(by: { layout.edgeHandle($0).distance(to: s) < layout.edgeHandle($1).distance(to: s) }),
               layout.edgeHandle(e).distance(to: s) < 16 {
                return .wall(room: id, e.0, e.1)
            }
            if case .zone(let id) = selection, let zone = zones.first(where: { $0.id == id }),
               let i = zone.area.edges.firstIndex(where: { layout.edgeHandle($0).distance(to: s) < 16 }) {
                return .zoneEdge(id, FloorPlan.Zone.Edge.allCases[i])
            }
            if case .partition(let id) = selection, let w = partitions(on: floor).first(where: { $0.id == id }),
               let end = FloorPlan.Partition.End.allCases.first(where: { layout.partitionHandle(w, $0).distance(to: s) < 14 }) {
                return .partitionEnd(id, end)
            }
            if let o = floor.openings.first(where: { o in
                layout.openingEnds(o, floor).map { segmentDistance(s, layout.screen($0.0), layout.screen($0.1)) < 9 } ?? false
            }) {
                return .item(.opening(o.id))
            }
            if let w = partitions(on: floor).first(where: { segmentDistance(s, layout.screen($0.from), layout.screen($0.to)) < 9 }) {
                return .item(.partition(w.id))
            }
            return room
        case .devices:
            if let pin = pins.first(where: { !$0.isShape && Self.pinHead(layout.screen($0.center)).distance(to: s) < 18 }) {
                return .item(.device(pin.devices[0].did))
            }
            if let airer = floor.devices.first(where: { $0.type == "airer" && PlanDrawing.airerCovers($0, p) }) {
                return .item(.device(airer.did))
            }
            let area = { (f: FloorPlan.Furniture) in
                let s = FloorPlan.Furniture.footprint(of: f.type); return s.width * s.depth * f.scaleX * f.scaleZ
            }
            if let f = floor.furniture.filter({ $0.covers(p, margin: 0.02) }).min(by: { area($0) < area($1) }) {
                return .item(.furniture(f.id))
            }
            return room
        }
    }

    private func snap(_ p: FloorPlan.Point) -> FloorPlan.Point { .init(x: (p.x * 20).rounded() / 20, z: (p.z * 20).rounded() / 20) }

    // MARK: 添加、删除、保存

    /// 从左侧拖入的组件。at 为 nil 时（读屏操作）放在当前房间或第一个房间的中间。返回是否加上了。
    private func add(_ payload: String, at p: FloorPlan.Point?, _ floor: FloorPlan.Floor) -> Bool {
        let spot = p ?? {
            let id: String? = if case .room(let id) = selection { id } else { focusRoom }
            return zones(on: floor).first { $0.id == id }?.center ?? (floor.rooms.first { $0.id == id } ?? floor.rooms[0]).labelPoint
        }()
        var added: PlanSelection?
        editing.change { draft in
            switch payload {
            case "room": added = .room(draft.addRoom(at: snap(spot), floor: floor.id))
            case "zone":
                let id = UUID().uuidString.lowercased()
                if draft.addZone(id: id, from: .init(x: spot.x - 1, z: spot.z - 1), to: .init(x: spot.x + 1, z: spot.z + 1), floor: floor.id) { added = .zone(id) }
            case "wall":
                let id = UUID().uuidString.lowercased()
                if draft.addPartition(id: id, from: .init(x: spot.x - 1, z: spot.z), to: .init(x: spot.x + 1, z: spot.z), floor: floor.id) { added = .partition(id) }
            case "door", "window": added = draft.addOpening(isDoor: payload == "door", at: spot, floor: floor.id).map(PlanSelection.opening)
            case let p where p.hasPrefix("furniture:"):
                let type = String(p.dropFirst("furniture:".count))
                let name = FloorPlan.Furniture.catalog.first { $0.type == type }?.name ?? ""
                added = .furniture(draft.addFurniture(type: type, name: name, at: snap(spot), floor: floor.id))
            case let p where p.hasPrefix("device:"):
                let did = String(p.dropFirst("device:".count))
                guard let d = store.snapshot.devices.first(where: { $0.id == did }), let type = store.profile(d)?.category else { return }
                if draft.addDevice(did: did, type: type, name: d.name, at: snap(spot), floor: floor.id) { added = .device(did) }
            default: break
            }
        }
        guard let added else { return false }
        selection = added
        if tab == .devices, let id = area(at: spot, floor) { focusRoom = id }
        return true
    }

    /// 按画面上的左右翻转当前楼层。编辑稿立即改变，画面从翻转前的样子过渡过来。
    private func mirror() {
        guard let floor = editing.plan.floors.first(where: { $0.id == floorId }) ?? editing.plan.floors.first else { return }
        // 中线与取景的中心一致，翻转后画面不会偏移。
        let center = PlanLayout.center(of: editing.base.floors.first { $0.id == floor.id } ?? floor)
        let sideways = Int((angle / 90).rounded()) % 2 != 0
        // 两处改动放在同一次更新里，过渡才会从翻转前的样子开始。
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.5)) {
            editing.change { $0.mirrorFloor(floor.id, axis: sideways ? .z : .x, around: sideways ? center.z : center.x) }
            flips += 1
        }
    }

    private func delete(_ selection: PlanSelection?) {
        switch selection {
        case .furniture(let id): editing.change { $0.deleteFurniture(id) }
        case .opening(let id): editing.change { $0.deleteOpening(id) }
        case .room(let id) where tab == .rooms: editing.change { $0.deleteRoom(id) }
        case .device(let did): editing.change { $0.removeDevice(did) }
        case .zone(let id): editing.change { $0.deleteZone(id) }
        case .partition(let id): editing.change { $0.deletePartition(id) }
        default: return
        }
        self.selection = nil
    }

    private func save(overwrite: Bool) {
        saving = true
        Task {
            defer { saving = false }
            do {
                // 区域和独立墙段只存本机；户型没有改动时不写米家云。
                if editing.planChanged {
                    try await store.saveFloorPlan(editing.draft.raw, base: editing.base, of: home, overwrite: overwrite)
                }
                store.setZones(editing.draft.zones, of: home)
                store.setPartitions(editing.draft.partitions, of: home)
                dismiss()
            } catch HomeStore.FloorPlanSaveError.changedElsewhere {
                conflict = true
            } catch {
                failure = error.localizedDescription
            }
        }
    }
}

private extension FloorPlan.Point {
    /// 按拖动的位移平移。
    func offset(by start: FloorPlan.Point, _ end: FloorPlan.Point) -> FloorPlan.Point {
        .init(x: x + end.x - start.x, z: z + end.z - start.z)
    }
}

private extension CGPoint {
    func distance(to p: CGPoint) -> CGFloat { hypot(x - p.x, y - p.y) }
}

private func segmentDistance(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
    let dx = b.x - a.x, dy = b.y - a.y, l = dx * dx + dy * dy
    let t = l == 0 ? 0 : max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / l))
    return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
}

extension FloorPlan.Room {
    /// 放名称的位置：外框中心落在房间内且离墙够远时用中心，否则在房间内找离墙最远的点。
    var labelPoint: FloorPlan.Point { labelPoint(avoiding: []) }

    /// 同时避开区域，以免与区域的名称重叠；整个房间都被区域盖住时不避开。
    func labelPoint(avoiding zones: [FloorPlan.Zone]) -> FloorPlan.Point {
        let xs = outline.map(\.x), zs = outline.map(\.z)
        func clearance(_ p: FloorPlan.Point) -> Double {
            guard contains(p), zones.zone(at: p) == nil else { return -1 }
            return zones.reduce(distanceToWall(from: p)) { min($0, $1.area.distanceToWall(from: p)) }
        }
        let center = FloorPlan.Point(x: (xs.min()! + xs.max()!) / 2, z: (zs.min()! + zs.max()!) / 2)
        if clearance(center) > 0.6 { return center }
        var best = center, distance = -1.0
        for i in 1..<12 { for j in 1..<12 {
            let p = FloorPlan.Point(x: xs.min()! + (xs.max()! - xs.min()!) * Double(i) / 12, z: zs.min()! + (zs.max()! - zs.min()!) * Double(j) / 12)
            let d = clearance(p)
            if d > distance { best = p; distance = d }
        } }
        return distance < 0 && !zones.isEmpty ? labelPoint : best
    }
}

/// 让取景的角度、缩放、平移和镜像翻转可以动画：过渡中逐帧用中间值重新换算内容。
/// 画布和各处的 position 都由换算结果决定，只有逐帧重算才能一起动。
private struct PlanCamera<Content: View>: View, Animatable {
    var angle: Double
    var zoom: Double
    var pan: CGSize
    var flips: Double
    /// flips 的终点，不参与动画。
    let flipsTarget: Double
    @ViewBuilder let content: (_ angle: Double, _ zoom: Double, _ pan: CGSize, _ flip: Double) -> Content

    nonisolated var animatableData: AnimatablePair<AnimatablePair<Double, Double>, AnimatablePair<CGSize.AnimatableData, Double>> {
        get { .init(.init(angle, zoom), .init(pan.animatableData, flips)) }
        set {
            angle = newValue.first.first; zoom = newValue.first.second
            pan.animatableData = newValue.second.first; flips = newValue.second.second
        }
    }

    /// 户型在过渡开始时就已翻转，所以从 -1（看起来还是翻转前）变到 1。
    var body: some View {
        content(angle, zoom, pan, cos((flipsTarget - flips) * .pi))
            // 每一帧的位置都已算好，名称和图钉不再各自叠加位移动画。
            .transaction { $0.animation = nil }
    }
}

/// 户型坐标与画面坐标的换算：x 向右，z 向上，再逆时针转 angle 度；整层放进左侧组件栏右边的区域。
/// flip 是镜像翻转过渡中的横向系数，以取景中心为轴，平时为 1。
struct PlanLayout {
    let scale: Double
    let origin: CGPoint
    let angle: Double
    /// 转向角的余弦和正弦。
    private let c: Double, s: Double
    private let flip: Double, flipX: Double

    init(floor: FloorPlan.Floor, size: CGSize, zoom: Double, pan: CGSize, angle: Double = 0, flip: Double = 1) {
        self.angle = angle
        // 不取 0，否则无法从画面换算回户型。
        self.flip = abs(flip) < 0.001 ? 0.001 : flip
        c = cos(angle * .pi / 180)
        s = sin(angle * .pi / 180)
        let box = Self.bounds(of: floor), mid = Self.center(of: floor)
        let left = 290.0, margin = 50.0
        let width = max(100, size.width - left - margin), height = max(100, size.height - margin * 2 - 30)
        // 转过之后的外框，转动途中也放得下。
        let planWidth = box.width * abs(c) + box.height * abs(s), planHeight = box.width * abs(s) + box.height * abs(c)
        scale = min(width / max(1, planWidth), height / max(1, planHeight)) * zoom
        let cx = left + width / 2 + pan.width, cy = margin + height / 2 + pan.height
        flipX = cx
        origin = CGPoint(x: cx - (mid.x * c - mid.z * s) * scale, y: cy + (mid.x * s + mid.z * c) * scale)
    }

    /// 一层的外框，高沿 z。
    private static func bounds(of floor: FloorPlan.Floor) -> CGRect {
        let points = floor.rooms.flatMap(\.outline)
        let minX = points.map(\.x).min()!, maxX = points.map(\.x).max()!, minZ = points.map(\.z).min()!, maxZ = points.map(\.z).max()!
        return CGRect(x: minX, y: minZ, width: maxX - minX, height: maxZ - minZ)
    }

    /// 一层外框的中心，也是取景的中心。
    static func center(of floor: FloorPlan.Floor) -> FloorPlan.Point {
        let box = bounds(of: floor)
        return .init(x: box.midX, z: box.midY)
    }

    func screen(_ p: FloorPlan.Point) -> CGPoint {
        let x = origin.x + (p.x * c - p.z * s) * scale
        return CGPoint(x: flipX + (x - flipX) * flip, y: origin.y - (p.x * s + p.z * c) * scale)
    }

    func plan(_ point: CGPoint) -> FloorPlan.Point {
        let x = (flipX + (point.x - flipX) / flip - origin.x) / scale, z = (origin.y - point.y) / scale
        return .init(x: x * c + z * s, z: z * c - x * s)
    }

    /// 物体自身坐标（米，正面朝 +z）到画面的变换。
    func transform(at center: FloorPlan.Point, rotation: Double) -> CGAffineTransform {
        // 物体朝向以顺时针为正，画面逆时针转，所以相减。
        let a = (rotation - angle) * .pi / 180, p = screen(center)
        return CGAffineTransform(a: scale * cos(a) * flip, b: scale * sin(a), c: scale * sin(a) * flip, d: -scale * cos(a), tx: p.x, ty: p.y)
    }

    /// 家具占地在画面上的外框。
    func bounds(of f: FloorPlan.Furniture) -> CGRect {
        let size = FloorPlan.Furniture.footprint(of: f.type), w = size.width * f.scaleX, d = size.depth * f.scaleZ
        return CGRect(x: -w / 2, y: -d / 2, width: w, height: d).applying(transform(at: f.center, rotation: f.rotation))
    }

    func openingEnds(_ o: FloorPlan.Opening, _ floor: FloorPlan.Floor) -> (FloorPlan.Point, FloorPlan.Point)? {
        guard let wall = floor.wallSegment(at: o.center) else { return nil }
        let (a, b) = wall
        let l = a.distance(to: b), ux = (b.x - a.x) / l, uz = (b.z - a.z) / l, h = o.width / 2
        return (.init(x: o.center.x - ux * h, z: o.center.z - uz * h), .init(x: o.center.x + ux * h, z: o.center.z + uz * h))
    }

    /// 墙中点的拖动柄。
    func edgeHandle(_ e: (FloorPlan.Point, FloorPlan.Point)) -> CGPoint {
        screen(.init(x: (e.0.x + e.1.x) / 2, z: (e.0.z + e.1.z) / 2))
    }

    /// 门窗一端的拖动柄，在端点外侧一点。
    func endHandle(_ end: FloorPlan.Point, from other: FloorPlan.Point) -> CGPoint {
        let a = screen(other), b = screen(end), l = max(1, a.distance(to: b))
        return CGPoint(x: b.x + (b.x - a.x) / l * 12, y: b.y + (b.y - a.y) / l * 12)
    }

    func partitionHandle(_ w: FloorPlan.Partition, _ end: FloorPlan.Partition.End) -> CGPoint {
        endHandle(w.point(end), from: w.point(end == .from ? .to : .from))
    }
}

/// 平面图：网格、房间、区域、墙和独立墙段、门窗、家具俯视图，以及选中对象的轮廓和拖动柄。
private struct PlanDrawing: View {
    let floor: FloorPlan.Floor
    let zones: [FloorPlan.Zone]
    let partitions: [FloorPlan.Partition]
    let layout: PlanLayout
    let tab: FloorPlanEditor.Tab
    let selection: PlanSelection?
    let focusRoom: String?
    let showsHandles: Bool

    static let wall = Color(red: 0.72, green: 0.77, blue: 0.89)
    static let roomFill = Color(red: 0.93, green: 0.945, blue: 0.99)
    static let door = Color(red: 0.70, green: 0.75, blue: 0.86)
    static let accent = Color(red: 0.23, green: 0.45, blue: 0.95)
    static let zoneFill = Color(red: 0.84, green: 0.93, blue: 0.90)
    static let zoneEdge = Color(red: 0.42, green: 0.68, blue: 0.60)
    static let zoneText = Color(red: 0.16, green: 0.42, blue: 0.35)

    var body: some View {
        Canvas { context, size in
            grid(&context, size)
            let s = layout.scale
            let focus: String? = tab == .devices ? focusRoom : { if case .room(let id) = selection { id } else { nil } }()
            for room in floor.rooms {
                var path = Path()
                path.addLines(room.outline.map(layout.screen)); path.closeSubpath()
                context.fill(path, with: .color(room.id == focus ? Color(red: 0.86, green: 0.91, blue: 1) : Self.roomFill))
            }
            // 区域没有墙，画成虚线框；大的在下，重叠时小的仍看得见。
            for zone in zones.sorted(by: { $0.width * $0.depth > $1.width * $1.depth }) {
                var path = Path()
                path.addLines(zone.area.outline.map(layout.screen)); path.closeSubpath()
                let isFocused = tab == .devices ? focusRoom == zone.id : selection == .zone(zone.id)
                context.fill(path, with: .color(isFocused ? Color(red: 0.80, green: 0.90, blue: 0.98) : Self.zoneFill))
                context.stroke(path, with: .color(isFocused ? Self.accent : Self.zoneEdge), style: .init(lineWidth: 2, dash: [7, 5]))
            }
            for f in floor.furniture { draw(f, &context) }
            for d in floor.devices where d.type == "airer" { drawAirer(d, &context) }
            var walls = Path()
            for (a, b) in floor.wallSegments { walls.move(to: layout.screen(a)); walls.addLine(to: layout.screen(b)) }
            for w in partitions { walls.move(to: layout.screen(w.from)); walls.addLine(to: layout.screen(w.to)) }
            context.stroke(walls, with: .color(Self.wall), style: .init(lineWidth: max(3, 0.09 * s), lineCap: .square))
            // 门为深一些的实心条，窗为白色描边条。
            for o in floor.openings {
                guard let ends = layout.openingEnds(o, floor) else { continue }
                let (a, b) = ends
                var bar = Path(); bar.move(to: layout.screen(a)); bar.addLine(to: layout.screen(b))
                let w = max(6, 0.13 * s), isSelected = selection == .opening(o.id)
                context.stroke(bar, with: .color(isSelected ? Self.accent : o.isDoor ? Self.door : Self.wall), style: .init(lineWidth: w + 3, lineCap: .round))
                context.stroke(bar, with: .color(isSelected || !o.isDoor ? .white : Self.door), style: .init(lineWidth: w, lineCap: .round))
                if isSelected, showsHandles {
                    for (end, other) in [(a, b), (b, a)] {
                        arrows(&context, at: layout.endHandle(end, from: other), along: layout.screen(end), layout.screen(other))
                    }
                }
            }
            // 当前房间的轮廓；“房间”中再加上每面墙中点的拖动柄。
            if let focus, let room = floor.rooms.first(where: { $0.id == focus }) {
                var path = Path()
                path.addLines(room.outline.map(layout.screen)); path.closeSubpath()
                context.stroke(path, with: .color(Self.accent), style: .init(lineWidth: 3, lineJoin: .miter))
                if tab == .rooms, showsHandles { edgeArrows(&context, room) }
            }
            if tab == .rooms, showsHandles, let zone = zones.first(where: { selection == .zone($0.id) }) { edgeArrows(&context, zone.area) }
            if let w = partitions.first(where: { selection == .partition($0.id) }) {
                var path = Path(); path.move(to: layout.screen(w.from)); path.addLine(to: layout.screen(w.to))
                context.stroke(path, with: .color(Self.accent), style: .init(lineWidth: max(3, 0.09 * s), lineCap: .square))
                // 两端可以往任意方向拖，用圆点而不是箭头。
                if showsHandles {
                    for end in FloorPlan.Partition.End.allCases {
                        let c = layout.partitionHandle(w, end)
                        let dot = Path(ellipseIn: CGRect(x: c.x - 6, y: c.y - 6, width: 12, height: 12))
                        context.fill(dot, with: .color(Self.accent))
                        context.stroke(dot, with: .color(.white), lineWidth: 2)
                    }
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("户型平面图")
    }

    /// 每条边中点的拖动柄，箭头垂直于边。
    private func edgeArrows(_ context: inout GraphicsContext, _ room: FloorPlan.Room) {
        for e in room.edges {
            let a = layout.screen(e.0), b = layout.screen(e.1), l = max(1, a.distance(to: b))
            let m = layout.edgeHandle(e)
            arrows(&context, at: m, along: CGPoint(x: m.x - (b.y - a.y) / l, y: m.y + (b.x - a.x) / l), m)
        }
    }

    /// 升降晾衣架的俯视：沿长边的两根横杆，与 3D 中的模型一致（长边沿自身 z）。
    static let airerRods: [CGRect] = [-0.15, 0.15].map { CGRect(x: $0 - 0.025, y: -0.75, width: 0.05, height: 1.5) }

    static func airerCovers(_ d: FloorPlan.PlacedDevice, _ p: FloorPlan.Point) -> Bool {
        let a = -d.rotation * .pi / 180, dx = p.x - d.center.x, dz = p.z - d.center.z
        let lx = dx * cos(a) + dz * sin(a), lz = -dx * sin(a) + dz * cos(a)
        return abs(lx) <= 0.25 && abs(lz) <= 0.8
    }

    private func drawAirer(_ d: FloorPlan.PlacedDevice, _ context: inout GraphicsContext) {
        let t = layout.transform(at: d.center, rotation: d.rotation)
        let isSelected = selection == .device(d.did)
        let color = isSelected ? Self.accent : Color(red: 0.74, green: 0.76, blue: 0.86)
        for rod in Self.airerRods {
            context.fill(Path(roundedRect: rod, cornerRadius: 0.02).applying(t), with: .color(color))
        }
    }

    /// 一对背向的蓝色三角箭头，中心在 c，指向 from→to 方向及其反方向。
    private func arrows(_ context: inout GraphicsContext, at c: CGPoint, along to: CGPoint, _ from: CGPoint) {
        let l = max(0.001, to.distance(to: from)), ux = (to.x - from.x) / l, uy = (to.y - from.y) / l
        var path = Path()
        for sign in [1.0, -1.0] {
            let tip = CGPoint(x: c.x + ux * 11 * sign, y: c.y + uy * 11 * sign), base = CGPoint(x: c.x + ux * 2 * sign, y: c.y + uy * 2 * sign)
            path.move(to: tip)
            path.addLine(to: CGPoint(x: base.x - uy * 7, y: base.y + ux * 7))
            path.addLine(to: CGPoint(x: base.x + uy * 7, y: base.y - ux * 7))
            path.closeSubpath()
        }
        context.stroke(path, with: .color(.white), style: .init(lineWidth: 3, lineJoin: .round))
        context.fill(path, with: .color(Self.accent))
    }

    private func grid(_ context: inout GraphicsContext, _ size: CGSize) {
        // 每格 0.5 米，跟着缩放、平移和转向。先在以原点为中心、没有转向的坐标里画，再转过去。
        let step = max(8, layout.scale * 0.5)
        let turn = CGAffineTransform(translationX: layout.origin.x, y: layout.origin.y).rotated(by: -layout.angle * .pi / 180)
        let area = CGRect(origin: .zero, size: size).applying(turn.inverted())
        var path = Path()
        var x = (area.minX / step).rounded(.up) * step
        while x < area.maxX { path.move(to: .init(x: x, y: area.minY)); path.addLine(to: .init(x: x, y: area.maxY)); x += step }
        var y = (area.minY / step).rounded(.up) * step
        while y < area.maxY { path.move(to: .init(x: area.minX, y: y)); path.addLine(to: .init(x: area.maxX, y: y)); y += step }
        path = path.applying(turn)
        context.stroke(path, with: .color(Color(red: 0.90, green: 0.91, blue: 0.95)), lineWidth: 1)
    }

    /// 家具俯视图，由几块圆角矩形组成，自身坐标以米为单位、正面朝 +z。
    private func draw(_ f: FloorPlan.Furniture, _ context: inout GraphicsContext) {
        let t = layout.transform(at: f.center, rotation: f.rotation).scaledBy(x: f.scaleX, y: f.scaleZ)
        let size = FloorPlan.Furniture.footprint(of: f.type), w = size.width, d = size.depth
        let isSelected = selection == .furniture(f.id)
        // “设备”中家具颜色深一些，选中的为蓝色。
        let strong = tab == .devices
        let light = isSelected ? Self.accent.opacity(0.75) : Color(white: strong ? 0.80 : 0.86)
        let dark = isSelected ? Self.accent : Color(red: strong ? 0.66 : 0.76, green: strong ? 0.68 : 0.78, blue: strong ? 0.75 : 0.83)
        let pale = isSelected ? Self.accent.opacity(0.55) : Color(white: strong ? 0.88 : 0.92)
        var parts: [(CGRect, Double, Color)] = []
        func part(_ x: Double, _ z: Double, _ width: Double, _ depth: Double, _ r: Double, _ c: Color) {
            parts.append((CGRect(x: x - width / 2, y: z - depth / 2, width: width, height: depth), r, c))
        }
        switch f.type {
        case let type where type.hasPrefix("four-seat-sofa"):
            // 三人位在后，贵妃位从一侧伸向前方。
            let side = type.hasSuffix("left") ? -1.0 : 1.0, sw = 2.16
            part(0, -0.35, w, 0.9, 0.06, dark)
            for i in 0..<3 { part(-sw / 2 + sw / 3 * (Double(i) + 0.5), -0.28, sw / 3 - 0.03, 0.6, 0.05, light) }
            part(side * (w / 2 - 0.36), 0.4, 0.72, 0.8, 0.06, dark)
            part(side * (w / 2 - 0.4), 0.42, 0.6, 0.7, 0.05, light)
        case let type where type.contains("sofa"):
            part(0, 0, w, d, 0.06, dark)
            let seats = type.contains("three") ? 3 : type.contains("single") ? 1 : 2, cw = (w - 0.32) / Double(seats)
            for i in 0..<seats { part(-(w - 0.32) / 2 + cw * (Double(i) + 0.5), 0.07, cw - 0.03, 0.6, 0.05, light) }
        case let type where type.contains("bed") && !type.contains("bedside"):
            part(0, 0, w, d, 0.04, dark)
            part(0, 0.3, w - 0.06, d * 0.64, 0.06, pale)
            for x in (w < 1.5 ? [0.0] : [-0.43, 0.43]) { part(x, -d / 2 + 0.27, 0.6, 0.3, 0.08, light) }
        case let type where type.contains("dinner"):
            let large = type == "dinner-table-6", tw = large ? 1.7 : 1.2
            for x in large ? [-0.55, 0, 0.55] : [-0.3, 0.3] { part(x, 0.62, 0.42, 0.42, 0.04, dark) }
            part(0, -0.56, tw - 0.1, 0.3, 0.04, dark)
            part(0, 0, tw, 0.8, 0.12, light)
        case "desk":
            part(0, 0.3, 0.46, 0.44, 0.08, dark)
            part(0, -0.15, 1.2, 0.6, 0.02, light)
        case "tea-table":
            part(0, 0, w, d, 0.08, light)
        case "TV-cabinet":
            part(0, 0, w, d, 0.02, light)
            part(0, -0.12, 1.45, 0.05, 0.01, dark)
        case "toilet":
            part(0, -0.27, 0.4, 0.17, 0.04, dark)
            part(0, 0.06, 0.36, 0.5, 0.17, light)
        case "sink":
            part(0, 0, w, d, 0.02, light)
            part(0, 0.04, 0.52, 0.36, 0.06, dark)
        case "cupboard-stove":
            part(0, 0, w, d, 0.02, light)
            for x in [-0.19, 0.19] { part(x, 0.02, 0.26, 0.26, 0.13, dark) }
        default:
            part(0, 0, w, d, 0.02, light)
            if w > 0.6 { part(0, d / 2 - 0.02, 0.01, 0.03, 0, dark) }
        }
        for (rect, r, color) in parts {
            let path = Path(roundedRect: rect, cornerRadius: r).applying(t)
            context.fill(path, with: .color(color))
            context.stroke(path, with: .color(dark.opacity(0.9)), lineWidth: 0.8)
        }
    }
}

// MARK: 小部件

/// 红色圆形删除按钮。
private struct DeleteButton: View {
    let label: String
    var size: CGFloat = 40
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle().fill(.white).frame(width: size, height: size)
                    .shadow(color: .black.opacity(size > 30 ? 0.15 : 0), radius: 4, y: 1)
                Circle().fill(Color(red: 0.92, green: 0.27, blue: 0.24)).frame(width: size * 0.62, height: size * 0.62)
                Capsule().fill(.white).frame(width: size * 0.3, height: max(2, size * 0.07))
            }
            .contentShape(.circle)
        }
        .buttonStyle(.plain).help(label).accessibilityLabel(label)
    }
}

/// 选中家具时上方的气泡：图标、名称和删除。
private struct FurnitureCallout: View {
    let type: String
    let name: String
    let delete: () -> Void

    var body: some View {
        VStack(spacing: 2) {
            FurnitureIcon(type: type).frame(width: 52, height: 40)
            Text(name).font(.caption).lineLimit(1)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .frame(minWidth: 88)
        .background(.white, in: .rect(cornerRadius: 12))
        .shadow(color: .black.opacity(0.12), radius: 8, y: 2)
        .overlay(alignment: .topTrailing) {
            DeleteButton(label: "删除\(name)", size: 24, action: delete).offset(x: 6, y: -6)
        }
        .fixedSize()
    }
}

/// 设备图钉：圆头里是设备图标，同一处有多台时显示数量。
private struct PinView: View {
    let symbol: String?
    let count: Int
    let isSelected: Bool

    var body: some View {
        VStack(spacing: -3) {
            ZStack {
                Circle().fill(isSelected ? PlanDrawing.accent : .white)
                Group {
                    if let symbol { Image(systemName: symbol).font(.system(size: 13)) } else { Text("\(count)").font(.callout.weight(.medium)) }
                }
                .foregroundStyle(isSelected ? .white : .secondary)
            }
            .frame(width: 30, height: 30)
            Image(systemName: "arrowtriangle.down.fill").font(.system(size: 9))
                .foregroundStyle(isSelected ? PlanDrawing.accent : .white)
        }
        .shadow(color: .black.opacity(0.15), radius: 3, y: 1)
    }
}

/// 设备图标。升降晾衣架照米家画出吸顶机身、吊绳和两根晾杆，其他设备用系统图标。
private struct DeviceIcon: View {
    let category: String
    let size: CGFloat

    var body: some View {
        if category == "airer" {
            Canvas { context, box in
                let w = box.width, h = box.height
                let body = CGRect(x: w * 0.1, y: h * 0.12, width: w * 0.8, height: h * 0.14)
                context.fill(Path(roundedRect: body, cornerRadius: h * 0.05), with: .color(Color(white: 0.78)))
                context.stroke(Path(roundedRect: body, cornerRadius: h * 0.05), with: .color(Color(white: 0.6)), lineWidth: 1)
                var wires = Path()
                for x in [0.22, 0.78] { wires.move(to: .init(x: w * x, y: body.maxY)); wires.addLine(to: .init(x: w * x, y: h * 0.72)) }
                context.stroke(wires, with: .color(Color(white: 0.6)), lineWidth: 1)
                // 两根晾杆，后面一根略高略短，显出前后。
                for (y, inset, shade) in [(0.64, 0.12, 0.7), (0.76, 0.02, 0.6)] {
                    let rod = CGRect(x: w * inset, y: h * y, width: w * (1 - inset * 2), height: max(2, h * 0.06))
                    context.fill(Path(roundedRect: rod, cornerRadius: 1), with: .color(Color(white: shade)))
                }
            }
            .frame(width: size * 1.7, height: size * 1.2)
        } else {
            Image(systemName: symbolName(category: category, isOn: true))
                .font(.system(size: size, weight: .light)).foregroundStyle(.secondary)
        }
    }
}

/// 米家提供的家具图标，加载不到时用系统图标。
private struct FurnitureIcon: View {
    let type: String

    var body: some View {
        AsyncImage(url: FloorPlan.Furniture.iconURL(of: type)) { phase in
            if let image = phase.image {
                image.resizable().scaledToFit()
            } else {
                Image(systemName: Self.symbol(type)).font(.system(size: 28, weight: .light)).foregroundStyle(.secondary)
            }
        }
    }

    static func symbol(_ type: String) -> String {
        switch type {
        case let t where t.contains("sofa"): t.contains("single") ? "chair.lounge" : "sofa"
        case let t where t.contains("bed") && !t.contains("bedside"): "bed.double"
        case let t where t.contains("dinner") || t.contains("table") || t == "desk": "table.furniture"
        case "TV-cabinet": "tv"
        case "sink": "sink"
        case "toilet": "toilet"
        case "cupboard-stove": "stove"
        default: "cabinet"
        }
    }
}

/// 组件栏中的空房间图标：浅色方块加墙。
private struct RoomIcon: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 2).fill(Color(white: 0.96))
            .overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(PlanDrawing.wall, lineWidth: 3))
            .frame(width: 44, height: 44)
    }
}

/// 组件栏中的门窗图标。
private struct OpeningIcon: View {
    let isDoor: Bool

    var body: some View {
        if isDoor {
            RoundedRectangle(cornerRadius: 2).fill(Color(white: 0.97))
                .overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(PlanDrawing.wall, lineWidth: 2))
                .overlay(alignment: .trailing) { Circle().fill(PlanDrawing.door).frame(width: 4).padding(.trailing, 6) }
                .frame(width: 28, height: 50)
        } else {
            HStack(spacing: 0) {
                ForEach(0..<2, id: \.self) { _ in
                    Rectangle().fill(Color(white: 0.97)).overlay(Rectangle().strokeBorder(PlanDrawing.wall, lineWidth: 2))
                }
            }
            .frame(width: 44, height: 46)
        }
    }
}

/// 底栏的圆形按钮，不可用时图标变灰。
private struct RoundButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    var capsule = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.title3)
            .opacity(isEnabled ? 1 : 0.25)
            .frame(width: 44, height: 44)
            .background(.white, in: capsule ? AnyShape(.capsule) : AnyShape(.circle))
            .shadow(color: .black.opacity(0.06), radius: 6, y: 1)
            .opacity(configuration.isPressed ? 0.6 : 1)
    }
}
