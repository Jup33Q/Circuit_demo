//
//  CircuitListener.swift
//  Circuit framework — 服务端传输层。
//  HelloRC
//
//  Network framework（NWListener）TCP 服务端：监听端口、NDJSON 分帧、
//  会话生命周期（接入/断线清理）。业务层（mac_server.swift）只注册
//  onMessage / onClose 回调，专注消息语义（计数、阶段循环、配置路由）。
//
//  与 circuit/CircuitWire.swift（协议/分帧）+ circuit/CircuitTransport.swift
//  （客户端）共同构成 Circuit framework；标准化使用方案见 docs/CIRCUIT-USAGE.md。
//

import Foundation
import Network

// MARK: - 单连接封装

/// 一条客户端连接：NDJSON 编码发送 + 连接标识（供会话管理做 key）
final class CircuitConnection {
    let connection: NWConnection

    init(_ connection: NWConnection) {
        self.connection = connection
    }

    /// 发一条 WireMessage（NDJSON 单行）；失败打印不抛出（传输层不负责业务错误）
    func send(_ message: WireMessage) {
        guard let line = try? NDJSON.encodeLine(message) else { return }
        connection.send(content: line, completion: .contentProcessed { error in
            if let error { print("[circuit] send error: \(error.localizedDescription)") }
        })
    }
}

// MARK: - 监听器

/// Circuit framework 服务端：NWListener + NDJSON 分帧 + 会话清理。
/// 线程模型：NWListener/NWConnection 回调在 .global() 队列；per-connection
/// 接收缓冲加锁保护；业务 handler 需自行保证线程安全（参考 mac_server.swift 的 NSLock）。
final class CircuitListener {

    typealias OnMessage = (WireMessage, CircuitConnection) -> Void
    typealias OnClose = (CircuitConnection) -> Void

    private let port: UInt16
    private let onMessage: OnMessage
    private let onClose: OnClose

    private var listener: NWListener?
    /// per-connection 接收缓冲（NDJSON 分帧需要跨包累积）
    private var buffers: [ObjectIdentifier: Data] = [:]
    private let lock = NSLock()

    init(port: UInt16, onMessage: @escaping OnMessage, onClose: @escaping OnClose) {
        self.port = port
        self.onMessage = onMessage
        self.onClose = onClose
    }

    /// 开始监听；端口非法/被占用时抛出
    func start() throws {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            throw NSError(domain: "CircuitListener", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "非法端口：\(port)"])
        }
        let l = try NWListener(using: .tcp, on: nwPort)
        l.newConnectionHandler = { [weak self] connection in
            self?.accept(connection)
        }
        l.start(queue: .global())
        listener = l
    }

    func stop() {
        listener?.cancel()
        listener = nil
    }

    // MARK: 内部

    private func accept(_ connection: NWConnection) {
        let conn = CircuitConnection(connection)
        lock.lock()
        buffers[ObjectIdentifier(conn)] = Data()
        lock.unlock()
        print("[circuit] 客户端接入")
        connection.stateUpdateHandler = { [weak self] newState in
            guard let self else { return }
            switch newState {
            case .ready:
                self.receiveLoop(conn)
            case .failed(let error):
                print("[circuit] 失败：\(error.localizedDescription)")
                self.finish(conn)
            case .cancelled:
                print("[circuit] 断开")
                self.finish(conn)
            default:
                break
            }
        }
        connection.start(queue: .global())
    }

    private func receiveLoop(_ conn: CircuitConnection) {
        conn.connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) {
            [weak self, weak conn] data, _, isComplete, error in
            guard let self, let conn else { return }
            if let data, !data.isEmpty {
                self.lock.lock()
                var buffer = self.buffers[ObjectIdentifier(conn)] ?? Data()
                buffer.append(data)
                let (messages, rest) = NDJSON.drain(&buffer)
                self.buffers[ObjectIdentifier(conn)] = rest
                self.lock.unlock()
                for msg in messages { self.onMessage(msg, conn) }
            }
            if isComplete || error != nil {
                self.finish(conn)
                return
            }
            self.receiveLoop(conn)
        }
    }

    private func finish(_ conn: CircuitConnection) {
        lock.lock()
        buffers.removeValue(forKey: ObjectIdentifier(conn))
        lock.unlock()
        onClose(conn)
        conn.connection.cancel()
    }
}
