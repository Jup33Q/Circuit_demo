//
//  UIDocument.swift
//  HelloRC
//
//  第一部分定义的 JSON UI 协议在这里落地为 Codable 模型。
//  节点类型：slider / button / toggle / text / group（group 递归 children）。
//

import Foundation

// MARK: - 节点类型

enum NodeType: String, Codable {
    case slider
    case button
    case toggle
    case text
    case group
}

// MARK: - 多态 value
//
// 协议里 value 在不同节点类型下类型不同：
//   slider -> number，toggle -> bool，text -> string。
// 用枚举做"宽松解码"：按 number / string / bool 依次尝试。

enum NodeValue: Hashable {
    case number(Double)
    case string(String)
    case bool(Bool)
}

extension NodeValue: Codable {
    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let n = try? c.decode(Double.self) { self = .number(n); return }
        if let s = try? c.decode(String.self)  { self = .string(s); return }
        if let b = try? c.decode(Bool.self)    { self = .bool(b); return }
        throw DecodingError.dataCorruptedError(
            in: c,
            debugDescription: "value 类型不支持（需为 number/string/bool）"
        )
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .number(let n): try c.encode(n)
        case .string(let s): try c.encode(s)
        case .bool(let b):   try c.encode(b)
        }
    }
}

extension NodeValue {
    var doubleValue: Double? { if case .number(let n) = self { return n }; return nil }
    var boolValue: Bool?    { if case .bool(let b) = self { return b }; return nil }
    var stringValue: String? { if case .string(let s) = self { return s }; return nil }

    /// 只读展示用文本
    var displayText: String {
        switch self {
        case .number(let n): return n.formatted()
        case .string(let s): return s
        case .bool(let b):   return b ? "开" : "关"
        }
    }
}

// MARK: - UI 节点（递归）

struct UINode: Identifiable, Codable, Hashable {
    let id: String            // 稳定标识，ForEach 用它
    let type: NodeType
    var label: String? = nil
    var min: Double? = nil       // slider
    var max: Double? = nil       // slider
    var value: NodeValue? = nil  // slider=数字 / toggle=布尔 / text=字符串
    var action: String? = nil    // button / toggle（slider 可选，缺省 set.<id>）
    var children: [UINode]? = nil // group 专用，递归
    var color: String? = nil     // 强调色 #RRGGBB / #RRGGBBAA（可选）
}

// MARK: - 整份面板文档（GET /api/ui/<id> 的返回体）

struct UIDocument: Codable, Hashable {
    var deviceId: String
    var title: String? = nil
    var nodes: [UINode]
    var layout: String? = nil    // "list"（默认单列）/ "grid"（双列卡片）
}

// MARK: - 发回服务端的命令（POST /api/cmd/<id> 的 body）

/// JSON null 的占位编码（button 无 value 时显式发 null）
private struct JSONNull: Encodable {
    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encodeNil()
    }
}

struct Command: Encodable {
    let action: String
    let value: NodeValue?

    private enum CodingKeys: String, CodingKey { case action, value }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(action, forKey: .action)
        if let value {
            try c.encode(value, forKey: .value)
        } else {
            try c.encode(JSONNull(), forKey: .value)
        }
    }
}
