import MiHomeKit
import SwiftUI

struct AlertRulesView: View {
    @Environment(HomeStore.self) private var store
    @State private var editing: AlertRule?

    var body: some View {
        @Bindable var alerts = store.alerts
        Form {
            if alerts.isDenied {
                Section {
                    Label("系统已关闭“米家”的通知，请在“系统设置 → 通知”中打开。", systemImage: "bell.slash").foregroundStyle(.orange)
                }
            }
            Section("规则") {
                if alerts.rules.isEmpty { Text("还没有规则").foregroundStyle(.secondary) }
                ForEach($alerts.rules) { $rule in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(store.snapshot.devices.first { $0.id == rule.deviceId }?.name ?? "设备已移除")
                            Text(store.describe(rule)).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("编辑") { editing = rule }
                        Button("删除", systemImage: "trash", role: .destructive) { alerts.rules.removeAll { $0.id == rule.id } }
                            .labelStyle(.iconOnly).buttonStyle(.borderless)
                        Toggle("启用", isOn: $rule.isEnabled).labelsHidden().toggleStyle(.switch).controlSize(.small)
                    }
                }
                Button("添加规则…") {
                    if let d = candidates.first { editing = AlertRule(deviceId: d.id, property: nil, trigger: .offline) }
                }
                .disabled(candidates.isEmpty)
            }
            Section("免打扰") {
                Toggle("在指定时段不提醒", isOn: $alerts.quietHours.isEnabled)
                if alerts.quietHours.isEnabled {
                    DatePicker("开始", selection: time($alerts.quietHours.start), displayedComponents: .hourAndMinute)
                    DatePicker("结束", selection: time($alerts.quietHours.end), displayedComponents: .hourAndMinute)
                }
            }
            Section {
                Label("提醒依赖这台 Mac 保持唤醒且应用在运行，最多可能延迟约 1 分钟，短暂变化可能漏报。请勿用于安防、烟雾或燃气报警。",
                      systemImage: "info.circle").font(.callout).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .task { await alerts.refreshPermission() }
        .sheet(item: $editing) { rule in
            RuleEditor(rule: rule, devices: candidates) { saved in
                if let i = alerts.rules.firstIndex(where: { $0.id == saved.id }) { alerts.rules[i] = saved }
                else { alerts.rules.append(saved) }
                Task { await alerts.requestPermission() }
            }
        }
    }

    private var candidates: [Device] { store.snapshot.devices.filter { store.profile($0) != nil } }

    private func time(_ minutes: Binding<Int>) -> Binding<Date> {
        Binding {
            Calendar.current.date(bySettingHour: minutes.wrappedValue / 60, minute: minutes.wrappedValue % 60, second: 0, of: .now) ?? .now
        } set: {
            let c = Calendar.current.dateComponents([.hour, .minute], from: $0)
            minutes.wrappedValue = (c.hour ?? 0) * 60 + (c.minute ?? 0)
        }
    }
}

private struct RuleEditor: View {
    @Environment(HomeStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State var rule: AlertRule
    let devices: [Device]
    let onSave: (AlertRule) -> Void

    private var controls: [DeviceControl] {
        (store.snapshot.profiles[rule.deviceId]?.controls ?? []).filter { $0.isReadable && !$0.isAdvanced && $0.kind != .color }
    }
    private var control: DeviceControl? { rule.property.flatMap { store.control($0, of: rule.deviceId) } }

    private func isDiscrete(_ c: DeviceControl) -> Bool {
        if !c.options.isEmpty || c.kind == .toggle { return true }
        if case .bool = store.values[c.id] { return true }
        return false
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Picker("设备", selection: Binding { rule.deviceId } set: {
                    rule.deviceId = $0; rule.property = nil; rule.trigger = .offline
                }) {
                    ForEach(devices) { d in
                        Text([d.name, store.snapshot.roomName(of: d.id), categoryName(store.profile(d)?.category ?? "")]
                            .compactMap(\.self).joined(separator: " · ")).tag(d.id)
                    }
                }
                Picker("条件", selection: Binding { rule.property } set: { select($0) }) {
                    Text("设备离线").tag(PropertyID?.none)
                    ForEach(controls) { Text($0.title).tag(PropertyID?.some($0.id)) }
                }
                if let control { comparison(control) }
                Stepper("持续 \(rule.holdMinutes) 分钟后提醒", value: $rule.holdMinutes, in: 0...240)
                Picker("条件仍成立时", selection: $rule.repeatMinutes) {
                    Text("不重复").tag(0)
                    ForEach([10, 30, 60, 180], id: \.self) { Text("每 \($0) 分钟提醒").tag($0) }
                }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("取消", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") { onSave(rule); dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding()
        }
        .frame(width: 440, height: 380)
    }

    private func select(_ id: PropertyID?) {
        rule.property = id
        guard let c = control else { rule.trigger = .offline; return }
        let now = store.values[c.id]?.numericValue ?? 0
        rule.trigger = isDiscrete(c) ? .equals(c.options.first?.value ?? 1) : .above(now.rounded())
    }

    @ViewBuilder private func comparison(_ c: DeviceControl) -> some View {
        switch rule.trigger {
        case .equals(let x):
            Picker("状态为", selection: Binding { x } set: { rule.trigger = .equals($0) }) {
                if c.options.isEmpty {
                    Text(c.text(for: true)).tag(1)
                    Text(c.text(for: false)).tag(0)
                } else { ForEach(c.options) { Text($0.title).tag($0.value) } }
            }
        case .above(let x), .below(let x):
            let isAbove = if case .above = rule.trigger { true } else { false }
            Picker("比较", selection: Binding { isAbove } set: { rule.trigger = $0 ? .above(x) : .below(x) }) {
                Text("高于").tag(true); Text("低于").tag(false)
            }
            TextField("数值\(c.unit.map { "（\($0.trimmingCharacters(in: .whitespaces))）" } ?? "")",
                      value: Binding { x } set: { rule.trigger = isAbove ? .above($0) : .below($0) }, format: .number)
        case .offline: EmptyView()
        }
    }
}
