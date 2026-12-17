//
//  CircuitWire.swift
//  Circuit framework — 线协议定义（消息枚举 + NDJSON 分帧）。
//  HelloRC
//
//  线协议（对应 工作簿1.xlsx 的通讯方案），iOS 与 Mac 服务端共用：
//  Mac 端编译时把本文件与 ios/UIDocument.swift 一起带上（见 server/mac_server.swift 头部注释），
//  保证两端协议定义只有一份。
//  Circuit framework 三件套：CircuitWire（协议/分帧）+ CircuitTransport（客户端）
//  + CircuitListener（服务端）；标准化使用方案见 docs/CIRCUIT-USAGE.md。
//
//  消息（NDJSON 分帧：一条 JSON 一行，'\n' 结尾；分帧由 Transport 层负责）：
//    join  iphone→mac   握手：{iphoneId, qrId, countIdx, slot?}  （表格第 6 行）
//    ui    mac→iphone   面板载荷（第一部分 UIDocument schema）+ count 回显
//                       + {slot?, phase?}（块头显示 / 日志取证）
//    cmd   iphone→mac   控制上行：{action, value, slot?}         （原步骤 8）
//    ack   mac→iphone   命令/UI 回执（带 slot 回显，App 据此路由回正确的块）
//
//  slot 语义（多 slot 动态面板）：
//    - 一张 QR 码 = 一个 (qrId, slot)；同一 qrId 的不同 slot 各自独立计数、
//      独立走阶段循环（configs/<id>.<slot>.p<N>.json）。
//    - slot 缺省兼容策略（两端各有一条，均已实测）：
//      · 服务端：nil 归一化为 "default"（不拒绝）。理由：拒绝会让旧 QR /
//        手敲链接彻底失效且无反馈；归一化后计数仍按 (qrId, "default") 独立，
//        不污染 A/B；缺配置时回 ack(ok=false) 明示。App 实际总会填 slot，
//        此路径只是防御性兜底。
//      · App 端：URL 无 ?slot= 时填 "A"（首块）。理由：主界面固定 A/B 两块，
//        A 是第一块；旧二维码（无 slot 参数）扫了仍可用，落进 A 的阶段循环。
//

import Foundation

// MARK: - 消息枚举（类型安全）

enum WireMessage: Hashable {
    case join(iphoneId: String, qrId: String, countIdx: Int, slot: String?)
    case ui(qrId: String, countIdx: Int, document: UIDocument, slot: String?, phase: Int?)
    case cmd(qrId: String, action: String, value: NodeValue?, slot: String?)
    case ack(qrId: String, countIdx: Int, ok: Bool, action: String?, reason: String?, slot: String?)
}

// MARK: - Codable
//
// 带关联值的 enum 无法合成 Codable，用"扁平信封 + 手写 enum"：
// 线上格式仍是扁平 JSON 对象（{"type": "...", ...字段}），Swift 侧保持 enum。

extension WireMessage: Codable {

    private struct Envelope: Codable {
        var type: String = ""
        var iphoneId: String?
        var qrId: String?
        var countIdx: Int?
        var document: UIDocument?
        var action: String?
        var value: NodeValue?
        var ok: Bool?
        var reason: String?
        var slot: String?
        var phase: Int?
    }

    private enum CodingKeys: String, CodingKey {
        case type, iphoneId, qrId, countIdx, document, action, value, ok, reason, slot, phase
    }

    init(from decoder: Decoder) throws {
        let env = try Envelope(from: decoder)
        let container = try decoder.container(keyedBy: CodingKeys.self)
        switch env.type {
        case "join":
            guard let id = env.iphoneId, let qr = env.qrId, let n = env.countIdx else {
                throw DecodingError.dataCorruptedError(
                    forKey: .type, in: container, debugDescription: "join 缺字段")
            }
            self = .join(iphoneId: id, qrId: qr, countIdx: n, slot: env.slot)
        case "ui":
            guard let qr = env.qrId, let n = env.countIdx, let doc = env.document else {
                throw DecodingError.dataCorruptedError(
                    forKey: .type, in: container, debugDescription: "ui 缺字段")
            }
            self = .ui(qrId: qr, countIdx: n, document: doc, slot: env.slot, phase: env.phase)
        case "cmd":
            guard let qr = env.qrId, let action = env.action else {
                throw DecodingError.dataCorruptedError(
                    forKey: .type, in: container, debugDescription: "cmd 缺字段")
            }
            self = .cmd(qrId: qr, action: action, value: env.value, slot: env.slot)
        case "ack":
            guard let qr = env.qrId, let n = env.countIdx, let ok = env.ok else {
                throw DecodingError.dataCorruptedError(
                    forKey: .type, in: container, debugDescription: "ack 缺字段")
            }
            self = .ack(qrId: qr, countIdx: n, ok: ok, action: env.action,
                        reason: env.reason, slot: env.slot)
        default:
            throw DecodingError.dataCorruptedError(
                forKey: .type, in: container, debugDescription: "未知 type: \(env.type)")
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .join(let id, let qr, let n, let slot):
            try c.encode("join", forKey: .type)
            try c.encode(id, forKey: .iphoneId)
            try c.encode(qr, forKey: .qrId)
            try c.encode(n, forKey: .countIdx)
            if let slot { try c.encode(slot, forKey: .slot) }
        case .ui(let qr, let n, let doc, let slot, let phase):
            try c.encode("ui", forKey: .type)
            try c.encode(qr, forKey: .qrId)
            try c.encode(n, forKey: .countIdx)
            try c.encode(doc, forKey: .document)
            if let slot { try c.encode(slot, forKey: .slot) }
            if let phase { try c.encode(phase, forKey: .phase) }
        case .cmd(let qr, let action, let value, let slot):
            try c.encode("cmd", forKey: .type)
            try c.encode(qr, forKey: .qrId)
            try c.encode(action, forKey: .action)
            if let value {
                try c.encode(value, forKey: .value)
            } else {
                try c.encodeNil(forKey: .value)   // button 无 value，显式 null
            }
            if let slot { try c.encode(slot, forKey: .slot) }
        case .ack(let qr, let n, let ok, let action, let reason, let slot):
            try c.encode("ack", forKey: .type)
            try c.encode(qr, forKey: .qrId)
            try c.encode(n, forKey: .countIdx)
            try c.encode(ok, forKey: .ok)
            if let action { try c.encode(action, forKey: .action) }
            if let reason { try c.encode(reason, forKey: .reason) }
            if let slot { try c.encode(slot, forKey: .slot) }
        }
    }
}

// MARK: - NDJSON 分帧

enum NDJSON {

    /// 编码为"一行"字节（含结尾 '\n'）
    static func encodeLine(_ message: WireMessage) throws -> Data {
        var data = try JSONEncoder().encode(message)
        data.append(0x0A)
        return data
    }

    /// 增量解码：喂入累积缓冲，返回已解析完整的消息与剩余字节
    static func drain(_ buffer: inout Data) -> ([WireMessage], Data) {
        var messages: [WireMessage] = []
        let decoder = JSONDecoder()
        let bytes = [UInt8](buffer)
        var start = 0
        for (i, b) in bytes.enumerated() where b == 0x0A {
            guard start <= i else { continue }
            let line = Data(bytes[start..<i])
            if !line.isEmpty, let msg = try? decoder.decode(WireMessage.self, from: line) {
                messages.append(msg)
            }
            start = i + 1
        }
        buffer = start < bytes.count ? Data(bytes[start...]) : Data()
        return (messages, buffer)
    }
}
