import MiHomeKit
import SwiftUI

/// 设备电源开关；高风险设备打开前确认。
struct PowerToggle: View {
    @Environment(HomeStore.self) private var store
    let device: Device
    @State private var confirming = false

    var body: some View {
        if let p = store.profile(device), let power = p.power, !store.isWireless(device) {
            if store.busy.contains(power) { ProgressView().controlSize(.mini).accessibilityLabel("正在执行") }
            Toggle(device.name, isOn: Binding {
                store.values[power]?.boolValue ?? false
            } set: { on in
                if on && p.isHighRisk { confirming = true } else { store.set(power, to: .bool(on), on: device) }
            })
            .labelsHidden().toggleStyle(.power)
            .disabled(!device.isOnline || store.values[power] == nil)
            .confirmationDialog("确定打开“\(device.name)”？", isPresented: $confirming) {
                Button("打开") { store.set(power, to: true, on: device) }
            } message: { Text("请确认设备周围安全，且有人在家。") }
        }
    }
}

/// 圆形电源键样式的开关：打开时填充强调色，关闭时为浅灰底。
struct PowerToggleStyle: ToggleStyle {
    @Environment(\.controlSize) private var controlSize
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let size: CGFloat = switch controlSize { case .mini: 20; case .small: 26; default: 30 }
        Button { configuration.isOn.toggle() } label: {
            Image(systemName: "power")
                .font(.system(size: size * 0.46, weight: .semibold))
                .foregroundStyle(configuration.isOn ? AnyShapeStyle(.white) : AnyShapeStyle(.secondary))
                .frame(width: size, height: size)
                .background(configuration.isOn ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.quaternary), in: .circle)
                .opacity(isEnabled ? 1 : 0.5)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .animation(.easeOut(duration: 0.15), value: configuration.isOn)
        // 读屏仍按开关朗读名称和状态。
        .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label } }
        .help(configuration.isOn ? "关闭" : "打开")
    }
}

extension ToggleStyle where Self == PowerToggleStyle {
    static var power: PowerToggleStyle { .init() }
}

struct DeviceCard: View {
    @Environment(HomeStore.self) private var store
    let device: Device
    let isSelected: Bool
    let onSelect: () -> Void

    var body: some View {
        let isOn = store.isActive(device)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: symbolName(category: store.profile(device)?.category ?? "", isOn: isOn))
                    .font(.title2).foregroundStyle(isOn ? Color.accentColor : .secondary)
                    .accessibilityHidden(true)
                Spacer()
                PowerToggle(device: device).controlSize(.small)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(device.name).fontWeight(.medium).lineLimit(1)
                Text(store.statusText(device)).font(.caption).lineLimit(1)
                    .foregroundStyle(store.hasError(device) ? .red : Color.secondary)
            }
            // 旁白把名称和状态读作一个按钮，开关单独可操作。
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { onSelect() }
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 88, alignment: .leading)
        .background(.quinary, in: .rect(cornerRadius: 12))
        .overlay { if isSelected { RoundedRectangle(cornerRadius: 12).strokeBorder(Color.accentColor, lineWidth: 2) } }
        .opacity(device.isOnline ? 1 : 0.55)
        .contentShape(.rect)
        .onTapGesture(perform: onSelect)
        .focusable()
        .focusEffectDisabled(isSelected)
        .contentShape(.focusEffect, .rect(cornerRadius: 12))
        .onKeyPress(keys: [.return, .space]) { _ in onSelect(); return .handled }
    }
}

/// 根据控件模型生成的操作界面，详情页和菜单栏共用。
struct ControlRow: View {
    @Environment(HomeStore.self) private var store
    let device: Device
    let control: DeviceControl
    @State private var draft: Double?
    @State private var pendingValue: JSONValue?

    private var value: JSONValue? { store.values[control.id] }
    /// 高风险设备的操作先确认；关闭不需要。
    private func set(_ v: JSONValue) {
        if store.profile(device)?.isHighRisk == true, v != false { pendingValue = v }
        else { store.set(control.id, to: v, on: device) }
    }

    var body: some View {
        content.disabled(!device.isOnline)
            .confirmationDialog("确定更改“\(device.name)”的\(control.title)？",
                                isPresented: Binding { pendingValue != nil } set: { if !$0 { pendingValue = nil } },
                                presenting: pendingValue) { v in
                Button("更改") { store.set(control.id, to: v, on: device) }
            } message: { _ in Text("请确认设备周围安全，且有人在家。") }
    }

    @ViewBuilder private var content: some View {
        switch control.kind {
        case .toggle:
            Toggle(control.title, isOn: Binding { value?.boolValue ?? false } set: { set(.bool($0)) })
                .toggleStyle(.switch).disabled(value == nil)
        case .slider(let lo, let hi, let step):
            let current = min(hi, max(lo, draft ?? value?.doubleValue ?? lo))
            VStack(alignment: .leading, spacing: 4) {
                LabeledContent(control.title, value: draft.map { control.text(for: .double($0)) } ?? control.text(for: value))
                if control.key.hasSuffix("temperature") && hi - lo <= 40 {
                    Stepper("调节\(control.title)", value: Binding { current } set: { set(control.json($0)) },
                            in: lo...hi, step: step).labelsHidden()
                        .disabled(control.isReadable && value == nil)
                } else {
                    // 拖动时只改本地值，松手后才提交。
                    Slider(value: Binding { current } set: { draft = (($0 - lo) / step).rounded() * step + lo }, in: lo...hi) {
                        Text(control.title)
                    } onEditingChanged: { editing in
                        if !editing, let d = draft { set(control.json(d)); draft = nil }
                    }
                    .labelsHidden().disabled(value == nil)
                }
            }
        case .choice where !control.isReadable || (control.options.count <= 3 && control.isReadable == false):
            VStack(alignment: .leading, spacing: 6) {
                Text(control.title)
                HStack {
                    ForEach(control.options) { o in Button(o.title) { set(.int(Int64(o.value))) } }
                }
            }
        case .choice:
            Picker(control.title, selection: Binding { value?.intValue.map(Int.init) } set: {
                if let v = $0 { set(.int(Int64(v))) }
            }) {
                if !control.options.contains(where: { Int64($0.value) == value?.intValue }) { Text("—").tag(Int?.none) }
                ForEach(control.options) { Text($0.title).tag(Int?.some($0.value)) }
            }
        case .color:
            ColorRow(control: control, rgb: value?.intValue ?? 0xFFFFFF, set: set)
        case .reading:
            LabeledContent(control.title, value: control.text(for: value))
        }
    }
}

private struct ColorRow: View {
    let control: DeviceControl
    let rgb: Int64
    let set: (JSONValue) -> Void
    @State private var pending: Task<Void, Never>?

    var body: some View {
        ColorPicker(control.title, selection: Binding {
            Color(red: Double(rgb >> 16 & 255) / 255, green: Double(rgb >> 8 & 255) / 255, blue: Double(rgb & 255) / 255)
        } set: { color in
            guard let c = NSColor(color).usingColorSpace(.sRGB) else { return }
            func byte(_ v: CGFloat) -> Int64 { Int64((min(1, max(0, v)) * 255).rounded()) }
            let new = byte(c.redComponent) << 16 | byte(c.greenComponent) << 8 | byte(c.blueComponent)
            pending?.cancel()
            pending = Task {
                try? await Task.sleep(for: .milliseconds(400))
                if !Task.isCancelled { set(.int(new)) }
            }
        }, supportsOpacity: false)
    }
}

struct ActionButtons: View {
    @Environment(HomeStore.self) private var store
    let device: Device
    let actions: [DeviceAction]
    @State private var pending: DeviceAction?

    private func perform(_ a: DeviceAction) {
        let stops = ["off", "stop", "pause", "cancel"].contains { a.name.contains($0) }
        if store.profile(device)?.isHighRisk == true, !stops { pending = a } else { store.perform(a, on: device) }
    }

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 100))], spacing: 8) {
            ForEach(actions) { a in
                Button { perform(a) } label: { Text(a.title).frame(maxWidth: .infinity) }
            }
        }
        .disabled(!device.isOnline)
        .confirmationDialog("确定让“\(device.name)”执行操作？",
                            isPresented: Binding { pending != nil } set: { if !$0 { pending = nil } },
                            presenting: pending) { a in
            Button(a.title) { store.perform(a, on: device) }
        } message: { _ in Text("请确认设备周围安全，且有人在家。") }
    }
}

/// 面板上的一个按键：名称、状态和开关。
struct KeyRow: View {
    @Environment(HomeStore.self) private var store
    let key: Device
    /// 点按名称时打开该按键的详情；为 nil 时只显示。
    var open: ((String) -> Void)?

    var body: some View {
        HStack {
            if let open {
                Button { open(key.id) } label: {
                    HStack(spacing: 4) {
                        label
                        Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary).accessibilityHidden(true)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
            } else { label }
            Spacer()
            PowerToggle(device: key).controlSize(.small)
        }
    }

    private var label: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(store.snapshot.keyTitle(key)).lineLimit(1)
            let isWired = store.isOn(key) != nil && store.errors[key.id] == nil && key.isOnline
            if !isWired {
                Text(store.errors[key.id] ?? (!key.isOnline ? "离线" : store.isWireless(key) ? "已转无线" : "状态未知"))
                    .font(.caption).foregroundStyle(store.errors[key.id] == nil ? Color.secondary : .red)
            }
        }
    }
}

struct DeviceDetail: View {
    @Environment(HomeStore.self) private var store
    let device: Device
    /// 在详情栏中切换到另一台设备，用于面板与按键之间跳转。
    let open: (String) -> Void
    @State private var namingPreset = false
    @State private var presetName = ""
    @State private var newRule: AlertRule?

    var body: some View {
        Form {
            Section {
                HStack {
                    VStack(alignment: .leading) {
                        Text(device.name).font(.headline)
                        Text([store.snapshot.roomName(of: device.id), store.statusText(device)]
                            .compactMap(\.self).joined(separator: " · "))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(store.isFavorite(device) ? "取消收藏" : "收藏",
                           systemImage: store.isFavorite(device) ? "star.fill" : "star") { store.toggleFavorite(device) }
                        .labelStyle(.iconOnly).buttonStyle(.borderless)
                    PowerToggle(device: device)
                }
                if let error = store.errors[device.id] {
                    Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                }
            }
            if let panel = store.snapshot.panel(of: device) {
                LabeledContent("所属面板") { Button(panel.name) { open(panel.id) }.buttonStyle(.link).lineLimit(1) }
            }
            if store.isWireless(device) {
                Text("已转为无线开关：按键只用来触发自动化，不直接通断电路，所以这里不提供开关。").font(.callout).foregroundStyle(.secondary)
            }
            let keys = store.keys(of: device)
            if !keys.isEmpty {
                Section {
                    ForEach(keys) { KeyRow(key: $0, open: open) }
                } header: { Text("按键") } footer: {
                    if keys.contains(where: store.isWireless) { Text("已转无线的按键只用来触发自动化，不直接通断电路。") }
                }
            }
            if let p = store.profile(device) {
                if p.isStateless {
                    Text("通过红外遥控，只能发送指令，无法得知设备的实际状态。").font(.callout).foregroundStyle(.secondary)
                }
                if !p.main.isEmpty { Section("控制") { ForEach(p.main) { ControlRow(device: device, control: $0) } } }
                if !p.actions.isEmpty { Section("操作") { ActionButtons(device: device, actions: p.actions) } }
                if !p.readings.isEmpty { Section("状态") { ForEach(p.readings) { ControlRow(device: device, control: $0) } } }
                if !p.advanced.isEmpty {
                    Section { DisclosureGroup("更多设置") { ForEach(p.advanced) { ControlRow(device: device, control: $0) } } }
                }
                if canSavePreset(p) {
                    Section {
                        Button("将当前状态存为预设…") { presetName = ""; namingPreset = true }
                    } footer: {
                        Text("预设可一键恢复这台设备现在的开关、模式和数值，并能添加到控制中心。")
                    }
                }
                Section {
                    Button("添加提醒…") { newRule = AlertRule(deviceId: device.id, property: nil, trigger: .offline) }
                } footer: {
                    let count = store.alerts.rules.count { $0.deviceId == device.id }
                    Text(count == 0 ? "状态变化或设备离线时发送通知。" : "已有 \(count) 条提醒，可在“通知规则”中修改。")
                }
            } else {
                Text("没有找到这台设备的能力描述，暂时无法控制。").foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .task(id: device.id) { await store.loadDetails(of: device) }
        .sheet(item: $newRule) { RuleEditor(rule: $0) }
        .alert("存为预设", isPresented: $namingPreset) {
            TextField("名称，例如：睡前灯光", text: $presetName)
            Button("保存") { _ = store.savePreset(named: presetName.trimmingCharacters(in: .whitespaces), for: device) }
                .disabled(presetName.trimmingCharacters(in: .whitespaces).isEmpty)
            Button("取消", role: .cancel) {}
        }
    }

    private func canSavePreset(_ p: DeviceProfile) -> Bool {
        !store.isWireless(device) && DevicePreset(name: "", device: device, profile: p, values: store.values) != nil
    }
}
