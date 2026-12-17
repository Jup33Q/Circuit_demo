//
//  mac_server.swift
//  HelloRC Mac 端服务：Network framework NWListener（TCP + NDJSON），零 Python 依赖。
//
//  编译运行（在 server/ 目录下）：
//    swiftc -O ../ios/UIDocument.swift ../circuit/CircuitWire.swift \
//            ../circuit/CircuitListener.swift mac_server.swift -o hellorcd
//    ./hellorcd        # 监听 0.0.0.0:8081，读 configs/<id>.json
//
//  传输层 = Circuit framework（circuit/ 目录）：CircuitWire（协议/分帧）
//  + CircuitListener（服务端）；协议载荷与 iOS 端共用 ios/UIDocument.swift。
//  本文件只写业务语义（计数、阶段循环、配置路由），不碰 NWListener 细节：
//    join → ui（配置命中）/ ack(ok=false)（未命中或 JSON 非法）
//    cmd  → ack(ok=true)，并打印 [CMD]
//  计数与循环语义（多 slot 版）：Mac 维护 per-(qrId, slot) 权威扫描计数；
//  join 时 +1 并随 ui 回显；iPhone 端对齐到该值。
//  每 (qrId, slot) 按扫码次数循环五阶段：
//    第 1..4 次 → configs/<id>.<slot>.p1..p4.json
//    第 5 次    → 内置空文档（nodes: []，标题带 "(cleared)"）
//    第 6 次    → 回 p1，依此循环（phase = (count-1) % 5 + 1，5 = cleared）
//  取代了旧的 per-QR 奇偶 base/alt 切换。
//  slot 缺省兼容：nil 归一化为 "default"（不拒绝，理由见 ios/Wire.swift 头注释）；
//  缺配置时回 ack(ok=false, reason=...) 明示。
//

import Foundation

#if canImport(Darwin)
import Darwin
#endif

let listenPort: UInt16 = 8081

let configsDir: URL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    .appendingPathComponent("configs", isDirectory: true)

/// 每个 slot 的阶段循环长度：p1..p4 + cleared = 5
let phaseCycleLength = 5

/// slot 缺省归一化值（服务端防御性兜底；App 端总会填 slot）
let defaultSlot = "default"

// MARK: - 服务端状态

final class ServerState {
    /// per-(qrId, slot) 权威扫描计数；两 slot 互不干扰
    private var searchCounts: [String: Int] = [:]   // key = "\(qrId)\u{1}\(slot)"
    let lock = NSLock()

    func nextCount(for qrId: String, slot: String) -> Int {
        lock.lock(); defer { lock.unlock() }
        let key = "\(qrId)\u{1}\(slot)"
        let n = (searchCounts[key] ?? 0) + 1
        searchCounts[key] = n
        return n
    }
}

let serverState = ServerState()

// MARK: - 消息处理

func valueSummary(_ v: NodeValue?) -> String {
    guard let v else { return "null" }
    switch v {
    case .number(let n): return String(n)
    case .string(let s): return s
    case .bool(let b):   return b ? "true" : "false"
    }
}

func handle(_ msg: WireMessage, on connection: CircuitConnection) {
    switch msg {
    case .join(let iphoneId, let qrId, let clientCount, let rawSlot):
        let slot = (rawSlot?.isEmpty == false) ? rawSlot! : defaultSlot
        let authoritative = serverState.nextCount(for: qrId, slot: slot)
        // 五阶段循环：phase = (count-1) % 5 + 1；1..4 → p1..p4 配置文件，
        // 5 → 内置 cleared 空文档（nodes: []，标题带 "(cleared)" 占位）。
        let phase = (authoritative - 1) % phaseCycleLength + 1
        var doc: UIDocument
        var configName: String
        if phase == phaseCycleLength {
            // 清空阶段：服务端内置，不需要配置文件
            doc = UIDocument(deviceId: qrId,
                             title: "\(qrId) · \(slot) (cleared)",
                             nodes: [], layout: nil)
            configName = "(cleared)"
        } else {
            let url = configsDir.appendingPathComponent("\(qrId).\(slot).p\(phase).json")
            configName = url.lastPathComponent
            guard let data = try? Data(contentsOf: url),
                  let parsed = try? JSONDecoder().decode(UIDocument.self, from: data) else {
                print("[MISS] \(configName) 不存在或 JSON 非法（slot=\(slot)）")
                connection.send(.ack(qrId: qrId, countIdx: authoritative, ok: false,
                                     action: nil, reason: "no config for '\(qrId)' slot '\(slot)'",
                                     slot: slot))
                return
            }
            doc = parsed
        }
        print("[JOIN] iphone=\(iphoneId) qrId=\(qrId) slot=\(slot) clientCount=\(clientCount) serverCount=\(authoritative) phase=\(phase) config=\(configName)")
        connection.send(.ui(qrId: qrId, countIdx: authoritative, document: doc,
                            slot: slot, phase: phase))

    case .cmd(let qrId, let action, let value, let slot):
        print("[CMD] device=\(qrId) slot=\(slot ?? "-") action=\(action) value=\(valueSummary(value))")
        // ==== 在这里把命令转发到真实硬件 ====
        // 例：Process() 调 ampcli / 写串口 / MQTT ...
        connection.send(.ack(qrId: qrId, countIdx: 0, ok: true, action: action,
                             reason: nil, slot: slot))

    case .ui, .ack:
        print("[warn] 收到不该来自 iPhone 的消息：\(msg)")
    }
}

// MARK: - 启动

func lanIP() -> String {
    #if canImport(Darwin)
    let s = socket(AF_INET, SOCK_DGRAM, 0)
    defer { close(s) }
    var addr = sockaddr_in()
    addr.sin_family = sa_family_t(AF_INET)
    addr.sin_port = UInt16(80).bigEndian            // 网络字节序
    addr.sin_addr = in_addr(s_addr: inet_addr("8.8.8.8"))
    let result = withUnsafePointer(to: &addr) { ptr in
        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            connect(s, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
        }
    }
    guard result == 0 else { return "127.0.0.1" }
    var name = sockaddr_in()
    var len = socklen_t(MemoryLayout<sockaddr_in>.size)
    guard getsockname(s, withUnsafeMutablePointer(to: &name) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { $0 } }, &len) == 0 else {
        return "127.0.0.1"
    }
    var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
    guard inet_ntop(AF_INET, &name.sin_addr, &buf, socklen_t(INET_ADDRSTRLEN)) != nil else {
        return "127.0.0.1"
    }
    return String(cString: buf)
    #else
    return "127.0.0.1"
    #endif
}

@main
struct HelloRCDaemon {
    static func main() {
        // 常驻服务：stdout 不缓冲，保证 [JOIN]/[CMD] 日志实时可见
        //（重定向到文件/管道时 print 默认全缓冲，会被攒住）
        setbuf(stdout, nil)

        let listener = CircuitListener(
            port: listenPort,
            onMessage: { msg, connection in handle(msg, on: connection) },
            onClose: { _ in }   // 会话缓冲由 CircuitListener 自行清理
        )
        do {
            try listener.start()
        } catch {
            print("❌ 无法监听 \(listenPort)（端口被占用？）")
            exit(1)
        }

        print(String(repeating: "=", count: 56))
        print("HelloRC Mac 服务已启动（Circuit framework：NWListener + NDJSON）")
        print("  监听:   0.0.0.0:\(listenPort)  TCP/NDJSON")
        print("  配置:   \(configsDir.path)")
        print("  局域网: \(lanIP()):\(listenPort)")
        print("  Ctrl+C 停止")
        print(String(repeating: "=", count: 56))
        dispatchMain()
    }
}
