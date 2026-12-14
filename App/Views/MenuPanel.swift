import MiHomeKit
import SwiftUI

struct MenuPanel: View {
    static let width: CGFloat = 320
    private static let maxListHeight: CGFloat = 440

    @Environment(HomeStore.self) private var store
    let close: () -> Void
    /// 所需尺寸（含箭头和四周边距）变化时调用；展开动画期间逐帧调用，窗口据此同步调整。
    let onSizeChange: (CGSize) -> Void
    @State private var expanded: String?
    /// 已展开或正在收起的设备；收起动画结束后才移除内容，否则高度会一步跳到终点。
    @State private var mounted: Set<String> = []
    @State private var headerHeight: CGFloat = 0
    @State private var listHeight: CGFloat = 0
    @State private var footerHeight: CGFloat = 0
    @State private var insets = EdgeInsets()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header.fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self, of: \.size.height) { headerHeight = $0 }
            // 中间区域填满剩余空间并靠上排列：窗口高度变化只影响底部，上方内容不移动。
            ScrollView {
                list.onGeometryChange(for: CGFloat.self, of: \.size.height) { listHeight = $0 }
            }
            .scrollDisabled(listHeight <= Self.maxListHeight)
            .scrollIndicators(listHeight <= Self.maxListHeight ? .never : .automatic)
            .frame(maxHeight: .infinity)
            footer.fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self, of: \.size.height) { footerHeight = $0 }
        }
        // 不在这里固定宽度：超出窗口时会盖住边距，量到的安全区就成了零。
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onGeometryChange(for: EdgeInsets.self, of: \.safeAreaInsets) { insets = $0 }
        .onChange(of: requiredSize, initial: true) { _, size in if let size { onSizeChange(size) } }
    }

    /// 各部分都量到之后才有值：列表在滚动区域内，没有空间时不会布局，过早缩小窗口会使它一直为零。
    private var requiredSize: CGSize? {
        guard footerHeight > 0, store.session != .signedIn || listHeight > 0 else { return nil }
        let height = headerHeight + min(listHeight, Self.maxListHeight) + footerHeight
        return CGSize(width: Self.width + insets.leading + insets.trailing, height: height + insets.top + insets.bottom)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 0) {
            if store.session == .signedIn { summary } else {
                VStack(alignment: .leading, spacing: 8) {
                    Text(store.session == .signedOut(expired: true) ? "登录已失效" : "尚未登录").font(.headline)
                    Text("请在主窗口中用米家 App 扫码登录。").foregroundStyle(.secondary)
                }.padding(14)
            }
        }
    }

    private var list: some View {
        VStack(spacing: 0) {
            if store.session == .signedIn {
                VStack(spacing: 2) {
                    if store.favoriteDevices.isEmpty {
                        Text("在主窗口中右键点按设备并选择“收藏”，即可在这里快速控制。")
                            .font(.callout).foregroundStyle(.secondary).padding(12)
                    }
                    ForEach(store.favoriteDevices) { row($0) }
                    scenes
                }
                .padding(8)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 0) {
            if store.session == .signedIn, let e = store.syncError {
                Label("未能更新：\(e)", systemImage: "wifi.exclamationmark").font(.caption)
                    .foregroundStyle(.secondary).padding(.horizontal, 12).padding(.bottom, 6)
            }
            Divider()
            HStack {
                Button("打开主窗口", systemImage: "macwindow") { close(); StatusItemController.openMain?(); NSApp.activate() }
                    .labelStyle(.iconOnly).help("打开主窗口")
                Spacer()
                Button("设置", systemImage: "gearshape") { close(); StatusItemController.openSettings?(); NSApp.activate() }
                    .labelStyle(.iconOnly).help("设置")
                Button("退出", systemImage: "power") { NSApp.terminate(nil) }.labelStyle(.iconOnly).help("退出米家")
            }
            .buttonStyle(.borderless).padding(10)
        }
    }

    @ViewBuilder private var summary: some View {
        let readings = store.environmentReadings.filter { store.summaryKeys.contains($0.id) }
        if !readings.isEmpty {
            // 等宽排列；四项时排成两行，避免房间名被截断。
            let shown = readings.prefix(4), columns = shown.count == 4 ? 2 : shown.count
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: columns), spacing: 8) {
                ForEach(shown) { tile($0) }
            }
            .padding(.horizontal, 12).padding(.top, 12)
        }
    }

    private func tile(_ r: HomeStore.Reading) -> some View {
        let isAvailable = r.device.isOnline && !store.unreadable.contains(r.control.id)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Image(systemName: readingSymbol(r.control.key)).frame(width: 14).accessibilityHidden(true)
                Text(store.snapshot.roomName(of: r.device.id) ?? r.device.name).lineLimit(1)
            }
            .font(.caption).foregroundStyle(.secondary)
            Text(isAvailable ? r.control.text(for: store.values[r.control.id]) : "—")
                .font(.system(.title2, design: .rounded, weight: .semibold)).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.7)
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        // 面板本身已是玻璃，磁贴再叠一层玻璃会在深色背景上过亮；用随背景变化的填充色。
        .background(.fill.tertiary, in: .rect(cornerRadius: 12))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(store.snapshot.roomName(of: r.device.id) ?? r.device.name)\(r.control.title)")
        .accessibilityValue(isAvailable ? r.control.text(for: store.values[r.control.id]) : "不可用")
        .help("\(r.device.name) \(r.control.title)")
    }

    private func row(_ d: Device) -> some View {
        let p = store.profile(d)
        let keys = store.keys(of: d), isActive = store.isActive(d)
        let canExpand = !(p?.main.isEmpty ?? true) || !(p?.actions.isEmpty ?? true) || !keys.isEmpty
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Button { toggle(d) } label: {
                    HStack(spacing: 10) {
                        Image(systemName: symbolName(category: p?.category ?? "", isOn: isActive))
                            .frame(width: 22).foregroundStyle(isActive ? Color.accentColor : .secondary)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(d.name).lineLimit(1)
                            Text(store.statusText(d)).font(.caption).lineLimit(1)
                                .foregroundStyle(store.hasError(d) ? .red : Color.secondary)
                        }
                        Spacer(minLength: 0)
                        if canExpand {
                            Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
                                .rotationEffect(.degrees(expanded == d.id ? 90 : 0))
                        }
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain).allowsHitTesting(canExpand)
                PowerToggle(device: d).controlSize(.small)
            }
            Reveal(progress: expanded == d.id ? 1 : 0) {
                if mounted.contains(d.id), let p {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(keys) { KeyRow(key: $0) }
                        ForEach(p.main) { ControlRow(device: d, control: $0) }
                        if !p.actions.isEmpty { ActionButtons(device: d, actions: p.actions) }
                    }
                    .controlSize(.small).padding(.leading, 32).padding(.top, 10)
                    .transition(.identity)
                }
            }
            .clipped().opacity(expanded == d.id ? 1 : 0)
        }
        .padding(8)
        // 用同一种颜色只改透明度：在两种不同的样式之间切换无法插值，收起的第一帧会闪白。
        .background(Color.primary.opacity(expanded == d.id ? 0.05 : 0), in: .rect(cornerRadius: 12))
        .contextMenu {
            Button("上移") { move(d, by: -1) }.disabled(store.favorites.first == d.id)
            Button("下移") { move(d, by: 1) }.disabled(store.favorites.last == d.id)
            Button("取消收藏") { store.toggleFavorite(d) }
        }
    }

    private func toggle(_ d: Device) {
        let target = expanded == d.id ? nil : d.id
        if let target { mounted.insert(target) }
        withAnimation(.smooth(duration: 0.25)) { expanded = target } completion: {
            mounted = mounted.filter { $0 == expanded }
        }
    }

    private func move(_ d: Device, by offset: Int) {
        guard let i = store.favorites.firstIndex(of: d.id), store.favorites.indices.contains(i + offset) else { return }
        store.favorites.swapAt(i, i + offset)
    }

    @ViewBuilder private var scenes: some View {
        let scenes = store.snapshot.scenes.filter { $0.homeId == store.currentHome?.id }
        if !scenes.isEmpty || !store.presets.isEmpty {
            Divider().padding(.vertical, 6)
            GlassEffectContainer(spacing: 8) {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 130))], spacing: 8) {
                    ForEach(store.presets.prefix(6)) { p in
                        Button { store.run(p) } label: {
                            Label(p.name, systemImage: symbolName(category: p.category, isOn: true)).lineLimit(1).frame(maxWidth: .infinity)
                        }
                        .disabled(store.runningPreset != nil)
                    }
                    ForEach(scenes.prefix(6)) { s in
                        Button { store.run(s) } label: { Label(s.name, systemImage: "sparkles").lineLimit(1).frame(maxWidth: .infinity) }
                            .disabled(store.runningScene != nil)
                    }
                }
                .buttonStyle(.glass)
            }
            ForEach(store.presets.prefix(6).map { ($0.id.uuidString, $0.name) } + scenes.prefix(6).map { ($0.id, $0.name) }, id: \.0) { id, name in
                if let e = store.errors[id] {
                    Text("“\(name)”未完成：\(e)").font(.caption).foregroundStyle(.red).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }
}

/// 像抽屉一样从上往下展开：布局高度随进度逐帧变化，配合裁剪不会与下方内容重叠。
private struct Reveal: Layout {
    var progress: Double
    var animatableData: Double { get { progress } set { progress = newValue } }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let size = subviews.first?.sizeThatFits(.init(width: proposal.width, height: nil)) ?? .zero
        return CGSize(width: size.width, height: size.height * max(0, progress))
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: .init(width: bounds.width, height: nil))
    }
}
