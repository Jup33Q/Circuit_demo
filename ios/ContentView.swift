//
//  ContentView.swift
//  HelloRC
//
//  主界面（多 slot 版）：顶部 Mac 地址栏 + 上下等分的两大 UI 块。
//  每块带块头（slot 名 + 当前阶段/标题 + 命令回显），内容区只渲染该 slot
//  最后一次收到的 document，直到被下一次扫码覆盖或收到 cleared 空文档。
//  扫 A 码只刷新 A 块，扫 B 码只刷新 B 块（路由逻辑在 AppModel）。
//

import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                hostBar
                    .padding(.horizontal)
                    .padding(.vertical, 8)
                // 两大 UI 块：上下等分，各占一半高度
                ForEach(Array(model.slotOrder.enumerated()), id: \.element) { index, slot in
                    if index > 0 {
                        Divider()
                    }
                    SlotBlockView(slot: slot)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .navigationTitle("HelloRC")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    // MARK: - 顶部：Mac 地址 + 连接

    private var hostBar: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "network")
                    .foregroundStyle(.secondary)
                TextField("Mac 的局域网 IP，如 192.168.1.10", text: $model.macHost)
                    .textFieldStyle(.roundedBorder)
                    .keyboardType(.numbersAndPunctuation)
                    .textInputAutocapitalization(.never)
                    .disableAutocorrection(true)
                    .onSubmit { model.reconnect() }
                Button("连接") {
                    model.reconnect()
                }
                .buttonStyle(.bordered)
                .disabled(model.macHost.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
    }
}

// MARK: - 单个 slot 块（块头 + 内容区）

struct SlotBlockView: View {
    let slot: String
    @EnvironmentObject private var model: AppModel

    /// 阶段文案：1..4 = 阶段N；5 = cleared；无 phase = 不显示
    private var phaseLabel: String {
        guard let phase = model.state(for: slot).phase else { return "" }
        return phase == 5 ? "(cleared)" : "阶段\(phase)"
    }

    var body: some View {
        VStack(spacing: 0) {
            blockHeader
            Divider()
            blockContent
        }
        .background(Color(.systemGroupedBackground))
    }

    // MARK: 块头：slot 名 + 阶段/标题 + 命令回显

    private var blockHeader: some View {
        HStack(spacing: 8) {
            Text(slot)
                .font(.title3.bold())
                .foregroundStyle(Color.accentColor)
            if let state = model.slots[slot] {
                if let phase = state.phase {
                    Text(phaseLabel)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(phase == 5 ? Color.secondary : Color.primary)
                }
                if let title = state.document?.title {
                    Text(title)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer()
            if let echo = model.slots[slot]?.lastCommandEcho {
                Text(echo)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
    }

    // MARK: 内容区：加载 / 面板 / 等待扫码 / 错误

    @ViewBuilder
    private var blockContent: some View {
        let state = model.state(for: slot)
        if let error = state.errorMessage {
            blockError(error)
        } else if state.isLoading {
            Spacer()
            ProgressView("正在拉取面板…")
            Spacer()
        } else if let doc = state.document {
            panel(doc)
        } else {
            Spacer()
            waitingState
            Spacer()
        }
    }

    /// 按 document.layout 渲染：grid 双列卡片 / list 单列分组（渲染器不变）；
    /// nodes 为空的 cleared 文档先走块内占位。
    @ViewBuilder
    private func panel(_ doc: UIDocument) -> some View {
        if doc.nodes.isEmpty {
            // cleared 空文档（nodes: []）：块内占位提示
            Spacer()
            VStack(spacing: 8) {
                Image(systemName: "square.dashed")
                    .font(.system(size: 36))
                    .foregroundStyle(.secondary)
                Text("面板已清空")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Text("再扫一次 \(slot) 码进入下一阶段")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            Spacer()
        } else if doc.layout == "grid" {
            ScrollView {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())],
                          spacing: 12) {
                    ForEach(doc.nodes, id: \.id) { node in
                        NodeView(node: node, slot: slot)
                            .padding(12)
                            .background(Color(.secondarySystemGroupedBackground),
                                        in: RoundedRectangle(cornerRadius: 14))
                    }
                }
                .padding(12)
            }
        } else {
            // 默认 list 布局：单列分组列表（块内独立滚动，两块互不影响）
            List {
                ForEach(doc.nodes, id: \.id) { node in
                    NodeView(node: node, slot: slot)
                }
            }
            .listStyle(.insetGrouped)
        }
    }

    /// 等待扫码占位（只讲链接打开方式，不含任何扫码/相机元素）
    private var waitingState: some View {
        VStack(spacing: 10) {
            Image(systemName: "link")
                .font(.system(size: 36))
                .foregroundStyle(.secondary)
            Text("等待扫码：slot \(slot)")
                .font(.callout)
                .foregroundStyle(.secondary)
            Text("扫 \(slot) 码或点链接：\nhellorc://device/amp01?host=<MacIP>&slot=\(slot)")
                .font(.caption)
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
        }
    }

    private func blockError(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text(message)
                    .font(.footnote)
                Spacer()
                Button {
                    model.slots[slot]?.errorMessage = nil
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
            Spacer()
        }
        .padding(10)
    }
}
