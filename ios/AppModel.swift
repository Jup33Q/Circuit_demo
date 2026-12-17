//
//  AppModel.swift
//  HelloRC
//
//  全局状态 + 三个 URL 入口（扫码 / onOpenURL / 冷启动）的汇聚点。
//  传输层：Circuit framework（circuit/ 目录：CircuitClient = NWConnection +
//  NDJSON over TCP，对端 server/mac_server.swift 用 CircuitListener），
//  不再依赖 HTTP / URLSession。
//
//  多 slot 版会话流程：
//    扫一张 QR = 打开一个 (qrId, slot)：handle(url:) 解析出 id/host/slot
//    → 对应 slot 的块置 joinPending（重连不重发）
//    → 连接就绪发 join{iphoneId, qrId, countIdx, slot}
//    → 收 ui{slot, phase, document} → 只刷新该 slot 的块（块头显示阶段/标题）
//    → 控件动作发 cmd{action, value, slot} → ack 按 slot 路由回正确的块。
//
//  每个 slot 独立持有 document / isLoading / errorMessage / lastCommandEcho /
//  joinPending，直到被下一次扫码覆盖或收到 cleared 空文档。
//
//  slot 缺省兼容：URL 无 ?slot= 时填 "A"（主界面首块）。理由见 ios/Wire.swift
//  头注释：旧二维码（无 slot 参数）扫了仍可用，落进 A 的阶段循环。
//

import Foundation

/// 单个 slot 块的全部易变状态（互相隔离，扫码互不污染）
struct SlotState: Equatable {
    var document: UIDocument?
    var phase: Int?                 // 1..4 = 阶段配置；5 = cleared（服务端定义）
    var isLoading = false
    var errorMessage: String?
    var lastCommandEcho: String?
}

@MainActor
final class AppModel: ObservableObject {

    static let shared = AppModel()

    /// 块显示顺序（上下等分）；默认 A/B 两块，扫到未知 slot 会追加
    @Published var slotOrder: [String] = ["A", "B"]

    /// per-slot 状态字典（缺项按 SlotState() 惰性生成）
    @Published var slots: [String: SlotState] = [:]

    /// Mac 服务的地址（不含端口）。持久化到 UserDefaults，下次打开仍在。
    @Published var macHost: String {
        didSet { UserDefaults.standard.set(macHost, forKey: Self.keyMacHost) }
    }

    private static let keyMacHost = "hellorc.macHost"
    private static let keyPhoneId = "hellorc.phoneId"

    /// slot 缺省值：URL 无 ?slot= 时落首块 A（理由见文件头注释）
    static let defaultSlot = "A"

    // MARK: - 传输层

    /// Circuit framework 客户端通道（NDJSON over TCP，端口 8081）
    private let transport = CircuitClient()

    /// 待发送的 join：slot → qrId。连接就绪时逐 slot 发出；
    /// 网络重连不重发（避免重连误触发服务端阶段循环）。
    private var pendingJoins: [String: String] = [:]

    /// 本机身份 ID，首次启动生成 UUID 并持久化
    private var phoneId: String {
        if let existing = UserDefaults.standard.string(forKey: Self.keyPhoneId) {
            return existing
        }
        let id = UUID().uuidString
        UserDefaults.standard.set(id, forKey: Self.keyPhoneId)
        return id
    }

    /// 冷启动时 launchOptions / onOpenURL / application(open:) 可能把同一个 URL
    /// 送进来多次，用"2 秒内同一 URL 只处理一次"去重，避免重复握手。
    private var lastHandledURL: URL?
    private var lastHandledAt = Date.distantPast

    init() {
        macHost = UserDefaults.standard.string(forKey: Self.keyMacHost) ?? ""
        transport.onMessage = { [weak self] msg in
            Task { @MainActor in self?.handle(msg) }
        }
        transport.onState = { [weak self] state in
            Task { @MainActor in self?.handle(state) }
        }
    }

    // MARK: - per-slot 状态访问

    func state(for slot: String) -> SlotState {
        slots[slot] ?? SlotState()
    }

    /// 保证 slot 有状态且有块位置（扫到未知 slot 时追加显示）
    private func ensureSlot(_ slot: String) {
        if slots[slot] == nil { slots[slot] = SlotState() }
        if !slotOrder.contains(slot) { slotOrder.append(slot) }
    }

    // MARK: - URL 入口（扫码 / onOpenURL / 冷启动共用）

    /// 统一入口：hellorc://device/<id>[?host=<mac-ip>][&slot=<slot>]
    func handle(url: URL) {
        guard url.scheme?.lowercased() == "hellorc" else {
            broadcastError("无法识别的链接：\(url.absoluteString)（应为 hellorc://device/<id>）")
            return
        }
        guard url.host?.lowercased() == "device" else {
            broadcastError("链接缺少 device 主机名：\(url.absoluteString)")
            return
        }
        let id = url.lastPathComponent
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !id.isEmpty else {
            broadcastError("链接缺少设备 ID：\(url.absoluteString)")
            return
        }

        // 去重：冷启动时同一 URL 可能被多路送进来，2 秒内只处理一次
        let now = Date()
        if url == lastHandledURL, now.timeIntervalSince(lastHandledAt) < 2 { return }
        lastHandledURL = url
        lastHandledAt = now

        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []

        // 可选 ?host= 参数：二维码可预置 Mac IP，扫完即可直连
        if let host = items.first(where: { $0.name == "host" })?.value,
           !host.trimmingCharacters(in: .whitespaces).isEmpty {
            macHost = host.trimmingCharacters(in: .whitespaces)
        }

        // 可选 &slot= 参数：缺省落首块 A（文件头注释有理由）
        let slotRaw = items.first(where: { $0.name == "slot" })?.value?
            .trimmingCharacters(in: .whitespaces)
        let slot = (slotRaw?.isEmpty == false) ? slotRaw! : Self.defaultSlot

        ensureSlot(slot)
        pendingJoins[slot] = id
        slots[slot]?.isLoading = true
        slots[slot]?.errorMessage = nil
        reconnect()
    }

    /// 建立/重建到 Mac 的连接（顶部"连接"按钮也走这里）
    func reconnect() {
        let host = macHost.trimmingCharacters(in: .whitespaces)
        guard !host.isEmpty else {
            for slot in slotOrder { slots[slot]?.isLoading = false }
            broadcastError("请先在顶部输入 Mac 的局域网 IP")
            return
        }
        transport.connect(host: host)
    }

    private func broadcastError(_ message: String) {
        for slot in slotOrder {
            slots[slot]?.errorMessage = message
        }
    }

    // MARK: - 传输层回调

    private func handle(_ state: CircuitState) {
        switch state {
        case .ready:
            // 只发"扫码触发"的 join；重连不重发（pendingJoins 发出即清空）
            let pending = pendingJoins
            pendingJoins = [:]
            for (slot, qrId) in pending {
                sendJoin(slot: slot, qrId: qrId)
            }
        case .connecting:
            break
        case .failed(let reason):
            // 未发出的 join 保留在 pendingJoins（重连成功后补发），
            // 已发出的等重连；块上只提示，不吞状态。
            for slot in pendingJoins.keys {
                slots[slot]?.isLoading = false
                slots[slot]?.errorMessage = reason + "（会自动重连）"
            }
            for slot in slotOrder where slots[slot]?.document != nil {
                slots[slot]?.isLoading = false
            }
        case .disconnected:
            for slot in slotOrder {
                guard slots[slot]?.document != nil else { continue }
                slots[slot]?.isLoading = false
                slots[slot]?.errorMessage = "与 Mac 的连接已断开"
            }
        }
    }

    private func handle(_ msg: WireMessage) {
        switch msg {
        case .ui(let qrId, let count, let doc, let slotRaw, let phase):
            // 服务端已把 nil 归一化为 "default"；这里再兜一层底
            let slot = (slotRaw?.isEmpty == false) ? slotRaw! : Self.defaultSlot
            ensureSlot(slot)
            slots[slot]?.document = doc
            slots[slot]?.phase = phase
            slots[slot]?.isLoading = false
            slots[slot]?.errorMessage = nil
            // 表格第 9 行：本地计数对齐 Mac 权威值（按 (qrId, slot) 独立）
            saveCount(count, for: qrId, slot: slot)

        case .ack(_, _, let ok, let action, let reason, let slotRaw):
            // ack 按 slot 路由回正确的块；缺 slot 的 ack 无处可路由，忽略
            guard let slotRaw, !slotRaw.isEmpty else { return }
            ensureSlot(slotRaw)
            if ok {
                slots[slotRaw]?.lastCommandEcho = action.map { "✓ \($0)" } ?? "✓"
                slots[slotRaw]?.errorMessage = nil
            } else {
                slots[slotRaw]?.lastCommandEcho = "✗"
                slots[slotRaw]?.errorMessage = reason ?? "服务端拒绝"
            }

        case .join, .cmd:
            break   // 这两个方向不会出现在 mac→iphone，收到即忽略
        }
    }

    /// 握手：join{iphoneId, qrId, countIdx, slot}（表格第 5/6 行 + slot 扩展）
    private func sendJoin(slot: String, qrId: String) {
        let host = macHost.trimmingCharacters(in: .whitespaces)
        guard !host.isEmpty else { return }
        slots[slot]?.isLoading = true
        var count = loadCount(for: qrId, slot: slot) + 1
        if count >= Int.max { count = 0 }   // 回绕（表格 "// mod"）
        saveCount(count, for: qrId, slot: slot)
        transport.send(.join(iphoneId: phoneId, qrId: qrId, countIdx: count, slot: slot))
    }

    // MARK: - 控制上行（原步骤 8；cmd 携带 slot 以便 ack 路由回正确的块）

    /// 发 cmd{action, value, slot}；qrId 取该 slot 当前 document 的设备号。
    /// 空块（无 document）上的控件不存在，天然不会走到这里。
    func send(action: String, value: NodeValue?, slot: String) {
        guard let qrId = slots[slot]?.document?.deviceId else { return }
        transport.send(.cmd(qrId: qrId, action: action, value: value, slot: slot))
    }

    // MARK: - 计数持久化（按 (qrId, slot) 独立）

    private func loadCount(for id: String, slot: String) -> Int {
        UserDefaults.standard.integer(forKey: "hellorc.count.\(id).\(slot)")
    }

    private func saveCount(_ n: Int, for id: String, slot: String) {
        UserDefaults.standard.set(n, forKey: "hellorc.count.\(id).\(slot)")
    }
}
