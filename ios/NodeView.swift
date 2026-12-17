//
//  NodeView.swift
//  HelloRC
//
//  动态渲染核心：@ViewBuilder + switch 按 type 分发；
//  5 种控件类型互不同构，用 AnyView 在边界做类型擦除；
//  group 递归把 children 再交回 NodeView。
//

import SwiftUI

// MARK: - 节点强调色（node.color: #RRGGBB / #RRGGBBAA）

extension Color {
    init?(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6 || s.count == 8, let v = UInt64(s, radix: 16) else { return nil }
        let r, g, b, a: Double
        if s.count == 6 {
            r = Double((v >> 16) & 0xFF) / 255
            g = Double((v >> 8) & 0xFF) / 255
            b = Double(v & 0xFF) / 255
            a = 1
        } else {
            r = Double((v >> 24) & 0xFF) / 255
            g = Double((v >> 16) & 0xFF) / 255
            b = Double((v >> 8) & 0xFF) / 255
            a = Double(v & 0xFF) / 255
        }
        self.init(.sRGB, red: r, green: g, blue: b, opacity: a)
    }
}

extension UINode {
    /// 节点强调色；未配置或非法 hex 返回 nil（控件回落系统 accent）
    var accent: Color? { color.flatMap { Color(hex: $0) } }
}

// MARK: - 递归渲染入口

struct NodeView: View {
    let node: UINode
    /// 所属 slot：cmd 上行携带，ack 据此路由回正确的块
    let slot: String
    @EnvironmentObject private var model: AppModel

    // body 返回 AnyView：把下面 5 个不同构的分支统一类型擦除。
    var body: AnyView {
        AnyView(control)
    }

    @ViewBuilder
    private var control: some View {
        switch node.type {
        case .slider: SliderControl(node: node, slot: slot)
        case .button: ButtonControl(node: node, slot: slot)
        case .toggle: ToggleControl(node: node, slot: slot)
        case .text:   TextControl(node: node)
        case .group:  GroupControl(node: node, slot: slot)
        }
    }
}

// MARK: - slider

struct SliderControl: View {
    let node: UINode
    let slot: String
    @EnvironmentObject private var model: AppModel
    @State private var dragValue: Double = 0
    @State private var didInit = false

    private var range: ClosedRange<Double> {
        let lo = node.min ?? 0
        let hi = node.max ?? 100
        return lo <= hi ? lo...hi : hi...lo
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                if let label = node.label {
                    Text(label).font(.subheadline)
                }
                Spacer()
                Text(dragValue.formatted())
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Slider(value: $dragValue, in: range, onEditingChanged: { editing in
                // 松手才发命令，避免拖动过程中刷屏
                if !editing {
                    let value = dragValue
                    Task {
                        model.send(action: node.action ?? "set.\(node.id)",
                                   value: .number(value), slot: slot)
                    }
                }
            })
            .tint(node.accent ?? Color.accentColor)
        }
        .padding(.vertical, 4)
        .onAppear {
            guard !didInit else { return }
            didInit = true
            let initial = node.value?.doubleValue ?? range.lowerBound
            dragValue = min(max(initial, range.lowerBound), range.upperBound)
        }
    }
}

// MARK: - button

struct ButtonControl: View {
    let node: UINode
    let slot: String
    @EnvironmentObject private var model: AppModel
    @State private var isSending = false

    var body: some View {
        HStack {
            Spacer()
            Button {
                guard !isSending else { return }
                isSending = true
                Task {
                    model.send(action: node.action ?? "press.\(node.id)", value: nil,
                               slot: slot)
                    isSending = false
                }
            } label: {
                if isSending {
                    ProgressView()
                } else {
                    Text(node.label ?? node.action ?? node.id)
                }
            }
            .buttonStyle(.borderedProminent)
            .tint(node.accent ?? Color.accentColor)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 4)
    }
}

// MARK: - toggle

struct ToggleControl: View {
    let node: UINode
    let slot: String
    @EnvironmentObject private var model: AppModel
    @State private var isOn = false
    @State private var didInit = false

    var body: some View {
        HStack {
            if let label = node.label {
                Text(label).font(.subheadline)
            }
            Spacer()
            // 用自定义 Binding 在 set 时直接发命令，避开 onChange 的版本差异
            Toggle("", isOn: Binding(
                get: { isOn },
                set: { newValue in
                    isOn = newValue
                    Task {
                        model.send(action: node.action ?? "set.\(node.id)",
                                   value: .bool(newValue), slot: slot)
                    }
                }
            ))
            .labelsHidden()
            .tint(node.accent ?? Color.accentColor)
        }
        .padding(.vertical, 4)
        .onAppear {
            guard !didInit else { return }
            didInit = true
            isOn = node.value?.boolValue ?? false
        }
    }
}

// MARK: - text（只读）

struct TextControl: View {
    let node: UINode

    var body: some View {
        HStack {
            if let label = node.label {
                Text(label)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Text(node.value?.displayText ?? "—")
                .font(.subheadline)
                .foregroundStyle(node.accent ?? Color.primary)
        }
        .padding(.vertical, 4)
    }
}

// MARK: - group（递归容器）

struct GroupControl: View {
    let node: UINode
    let slot: String
    @State private var isExpanded = true

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            // 递归：children 再交给 NodeView（slot 一路透传）
            ForEach(node.children ?? [], id: \.id) { child in
                NodeView(node: child, slot: slot)
            }
        } label: {
            if let label = node.label, !label.isEmpty {
                Text(label)
                    .font(.headline)
                    .foregroundStyle(node.accent ?? Color.primary)
            }
        }
        .padding(.vertical, 4)
    }
}
