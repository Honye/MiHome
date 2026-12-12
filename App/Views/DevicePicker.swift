import AppKit
import MiHomeKit
import SwiftUI

/// 表单中的一行：显示已选设备，点按后弹出可搜索、按房间分组的选择面板。
struct DevicePickerRow: View {
    @Environment(HomeStore.self) private var store
    let selection: String?
    let onSelect: (Device) -> Void
    @State private var isPresented = false

    var body: some View {
        LabeledContent("设备") {
            Button { isPresented = true } label: {
                HStack(spacing: 6) {
                    if let selection, let d = store.snapshot.devices.first(where: { $0.id == selection }) {
                        Image(systemName: symbolName(category: store.profile(d)?.category ?? ""))
                        Text(d.name).lineLimit(1)
                        Text([store.snapshot.roomName(of: d.id), deviceGroupName(store.profile(d)?.category)]
                            .compactMap(\.self).joined(separator: " · "))
                            .foregroundStyle(.secondary).lineLimit(1).layoutPriority(-1)
                    } else {
                        Text(selection == nil ? "选择设备…" : "设备已移除，请重新选择")
                    }
                    Image(systemName: "chevron.up.chevron.down").imageScale(.small).foregroundStyle(.secondary)
                }
            }
            .accessibilityLabel("选择设备")
            .popover(isPresented: $isPresented, arrowEdge: .bottom) {
                DevicePickerPanel(selection: selection) { onSelect($0); isPresented = false }
                    .environment(store)
            }
        }
    }
}

/// 选择面板中的类型名；各类传感器归为一类，没有专门名称的归为"其他"。
func deviceGroupName(_ category: String?) -> String {
    guard let category else { return "其他" }
    return category.hasSuffix("-sensor") ? "传感器" : categoryName(category) ?? "其他"
}

private struct DevicePickerPanel: View {
    @Environment(HomeStore.self) private var store
    let selection: String?
    let onSelect: (Device) -> Void
    @State private var query = ""
    @State private var type: String?
    @State private var homeId: String?
    @State private var highlighted: String?
    @FocusState private var isSearching: Bool

    private static let typeOrder = ["传感器", "灯具", "空调", "风扇", "窗帘", "晾衣机", "扫地机", "插座", "墙壁开关", "其他"]

    private struct Item: Identifiable {
        let device: Device
        let room: String?
        let type: String
        /// 同一房间内名称和类型都相同时，用所属面板或型号区分。
        var origin: String?
        var id: String { device.id }
    }
    private struct Group: Identifiable { let id: String; let title: String; let items: [Item] }

    private var home: Home? { store.snapshot.homes.first { $0.id == homeId } ?? store.currentHome }

    /// 当前家庭中可设置规则的设备，按房间顺序排列。
    private var items: [Item] {
        guard let home else { return [] }
        let devices = store.alertableDevices(in: home)
        var items: [Item] = []
        for room in home.rooms {
            items += devices.filter { room.deviceIds.contains($0.id) }
                .map { Item(device: $0, room: room.name, type: deviceGroupName(store.profile($0)?.category)) }
        }
        let placed = Set(items.map(\.id))
        items += devices.filter { !placed.contains($0.id) }
            .map { Item(device: $0, room: nil, type: deviceGroupName(store.profile($0)?.category)) }
        let sameLooking = Dictionary(grouping: items) { [$0.device.name, $0.room ?? "", $0.type] }
        for i in items.indices where sameLooking[[items[i].device.name, items[i].room ?? "", items[i].type]]!.count > 1 {
            let d = items[i].device
            items[i].origin = d.isGroup ? "灯组"
                : store.snapshot.devices.first { $0.id == d.channel?.parentId }?.name ?? d.model
        }
        return items
    }

    private func groups(_ items: [Item]) -> [Group] {
        let matching = items.filter { item in
            (type == nil || item.type == type)
                && matchesSearch(query, in: [item.device.name, item.room, item.type, item.origin].compactMap(\.self))
        }
        let favorites = store.favorites.compactMap { id in matching.first { $0.id == id } }
        var result = favorites.isEmpty ? [] : [Group(id: "favorites", title: "收藏", items: favorites)]
        let rest = matching.filter { !store.isFavorite($0.device) }
        for room in home?.rooms ?? [] {
            let inRoom = rest.filter { room.deviceIds.contains($0.id) }
            if !inRoom.isEmpty { result.append(Group(id: room.id, title: room.name, items: inRoom)) }
        }
        let unassigned = rest.filter { $0.room == nil }
        if !unassigned.isEmpty { result.append(Group(id: "unassigned", title: "未分配房间", items: unassigned)) }
        return result
    }

    var body: some View {
        let all = items, groups = groups(all), order = groups.flatMap(\.items)
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("搜索名称、房间或类型", text: $query)
                        .textFieldStyle(.plain).focused($isSearching)
                        .onKeyPress(.downArrow) { move(1, in: order) }
                        .onKeyPress(.upArrow) { move(-1, in: order) }
                        .onSubmit { if let item = order.first(where: { $0.id == highlighted }) { onSelect(item.device) } }
                    if !query.isEmpty {
                        Button("清除", systemImage: "xmark.circle.fill") { query = "" }
                            .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 8).padding(.vertical, 6)
                .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 8))
                if store.snapshot.homes.count > 1 {
                    Picker("家庭", selection: Binding { home?.id } set: { homeId = $0; type = nil }) {
                        ForEach(store.snapshot.homes) { Text($0.isShared ? "\($0.name)（共享）" : $0.name).tag(String?.some($0.id)) }
                    }
                }
                typeFilter(Set(all.map(\.type)))
            }
            .padding(12)
            Divider()
            if order.isEmpty {
                ContentUnavailableView("没有匹配的设备", systemImage: "magnifyingglass")
                    .frame(maxHeight: .infinity)
            } else {
                // 条件变化时重建列表，否则内容变短后仍停在原来的滚动位置，显示为空白。
                list(groups).id([query, type, homeId])
            }
        }
        .frame(width: 380, height: 440)
        // 弹出层会继承表单数值列的靠右对齐和次要颜色。
        .multilineTextAlignment(.leading).foregroundStyle(Color.primary)
        .onAppear {
            homeId = selection.flatMap { store.snapshot.home(of: $0)?.id } ?? store.currentHome?.id
            highlighted = selection
            isSearching = true
        }
        .onChange(of: [query, type, homeId]) {
            // 筛选条件变化后高亮第一项，回车即可选定。
            let visible = self.groups(items).flatMap(\.items)
            if query.isEmpty, visible.contains(where: { $0.id == selection }) { highlighted = selection }
            else { highlighted = visible.first?.id }
        }
    }

    private func typeFilter(_ available: Set<String>) -> some View {
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                ForEach([String?.none] + Self.typeOrder.filter(available.contains).map(Optional.some), id: \.self) { t in
                    Button(t ?? "全部") { type = t }
                        .buttonStyle(.plain).font(.callout)
                        .padding(.horizontal, 10).padding(.vertical, 4)
                        .foregroundStyle(type == t ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
                        .background(type == t ? AnyShapeStyle(.tint) : AnyShapeStyle(.quaternary.opacity(0.6)), in: .capsule)
                        .accessibilityAddTraits(type == t ? .isSelected : [])
                }
            }
        }
        .scrollIndicators(.never)
    }

    private func list(_ groups: [Group]) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(groups) { group in
                        Text(group.title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            .padding(.horizontal, 8).padding(.top, 10).padding(.bottom, 2)
                            .accessibilityAddTraits(.isHeader)
                        ForEach(group.items) { row($0, showsRoom: group.id == "favorites").id($0.id) }
                    }
                }
                .padding(.horizontal, 8).padding(.bottom, 8)
            }
            .onAppear { if let highlighted { proxy.scrollTo(highlighted, anchor: .center) } }
            .onChange(of: highlighted) { if let highlighted { proxy.scrollTo(highlighted) } }
        }
    }

    private func row(_ item: Item, showsRoom: Bool) -> some View {
        Button { onSelect(item.device) } label: {
            HStack(spacing: 8) {
                Image(systemName: symbolName(category: store.profile(item.device)?.category ?? "")).frame(width: 20)
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.device.name).lineLimit(1)
                    if let origin = item.origin { Text(origin).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                }
                Spacer(minLength: 8)
                Text([showsRoom ? item.room : nil, item.type].compactMap(\.self).joined(separator: " · "))
                    .font(.callout).foregroundStyle(.secondary).lineLimit(1).layoutPriority(1)
                Image(systemName: "checkmark").foregroundStyle(.tint).opacity(item.id == selection ? 1 : 0)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 8).padding(.vertical, 5)
            .background(item.id == highlighted ? AnyShapeStyle(.tint.opacity(0.18)) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 6))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(item.id == selection ? .isSelected : [])
    }

    private func move(_ step: Int, in order: [Item]) -> KeyPress.Result {
        // 输入法正在选字时，方向键留给候选窗口。
        if (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() == true { return .ignored }
        guard !order.isEmpty else { return .handled }
        let next = order.firstIndex { $0.id == highlighted }.map { $0 + step } ?? (step > 0 ? 0 : order.count - 1)
        highlighted = order[min(max(next, 0), order.count - 1)].id
        return .handled
    }
}
