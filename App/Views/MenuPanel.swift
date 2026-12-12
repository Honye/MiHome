import MiHomeKit
import SwiftUI

struct MenuPanel: View {
    @Environment(HomeStore.self) private var store
    let close: () -> Void
    @State private var expanded: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if store.session == .signedIn {
                summary
                ScrollView {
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
                .frame(maxHeight: 440)
                .fixedSize(horizontal: false, vertical: true)
                if let e = store.syncError {
                    Label("未能更新：\(e)", systemImage: "wifi.exclamationmark").font(.caption)
                        .foregroundStyle(.secondary).padding(.horizontal, 12).padding(.bottom, 6)
                }
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    Text(store.session == .signedOut(expired: true) ? "登录已失效" : "尚未登录").font(.headline)
                    Text("请在主窗口中用米家 App 扫码登录。").foregroundStyle(.secondary)
                }.padding(14)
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
        .frame(width: 320)
        // 弹出层的材质会透出深色桌面，使文字发灰、主次颠倒；垫一层窗口底色保证可读，箭头一并覆盖。
        .background { Color(nsColor: .windowBackgroundColor).opacity(0.85).ignoresSafeArea() }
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
        .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 10))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(store.snapshot.roomName(of: r.device.id) ?? r.device.name)\(r.control.title)")
        .accessibilityValue(isAvailable ? r.control.text(for: store.values[r.control.id]) : "不可用")
        .help("\(r.device.name) \(r.control.title)")
    }

    private func row(_ d: Device) -> some View {
        let p = store.profile(d)
        let keys = store.keys(of: d), isActive = store.isActive(d)
        let canExpand = !(p?.main.isEmpty ?? true) || !(p?.actions.isEmpty ?? true) || !keys.isEmpty
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Button { withAnimation(.snappy) { expanded = expanded == d.id ? nil : d.id } } label: {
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
            if expanded == d.id, let p {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(keys) { KeyRow(key: $0) }
                    ForEach(p.main) { ControlRow(device: d, control: $0) }
                    if !p.actions.isEmpty { ActionButtons(device: d, actions: p.actions) }
                }
                .controlSize(.small).padding(.leading, 32)
            }
        }
        .padding(8)
        .background(expanded == d.id ? AnyShapeStyle(.quinary) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 8))
        .contextMenu {
            Button("上移") { move(d, by: -1) }.disabled(store.favorites.first == d.id)
            Button("下移") { move(d, by: 1) }.disabled(store.favorites.last == d.id)
            Button("取消收藏") { store.toggleFavorite(d) }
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
            ForEach(store.presets.prefix(6).map { ($0.id.uuidString, $0.name) } + scenes.prefix(6).map { ($0.id, $0.name) }, id: \.0) { id, name in
                if let e = store.errors[id] {
                    Text("“\(name)”未完成：\(e)").font(.caption).foregroundStyle(.red).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }
}
