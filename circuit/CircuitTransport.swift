//
//  CircuitTransport.swift
//  Circuit framework — 客户端传输层。
//  HelloRC
//
//  Network framework（NWConnection）TCP 客户端：NDJSON 分帧、断线自动重连。
//  Mac 端对端是 server/mac_server.swift（NWListener），端口 8081。
//  与 circuit/CircuitListener.swift（服务端）+ circuit/CircuitWire.swift（协议）
//  共同构成 Circuit framework；使用方案见 docs/CIRCUIT-USAGE.md。
//

import Foundation
import Network

/// 传输层状态（断线重连期间会经过 connecting/failed）
enum CircuitState: Equatable {
    case disconnected
    case connecting
    case ready
    case failed(String)
}

/// Circuit framework 客户端：一条到服务端的 TCP 连接，NDJSON 收发 + 自动重连
final class CircuitClient {

    static let defaultPort: UInt16 = 8081

    /// 回调均在主线程触发
    var onMessage: ((WireMessage) -> Void)?
    var onState: ((CircuitState) -> Void)?

    private let queue = DispatchQueue(label: "hellorc.transport")
    private var connection: NWConnection?
    private var buffer = Data()
    private var host: String?
    private var port: UInt16 = defaultPort
    private var isConnected = false
    private var manuallyClosed = false
    private var reconnectWork: DispatchWorkItem?

    // MARK: - 公开接口

    func connect(host: String, port: UInt16 = defaultPort) {
        queue.async {
            self.host = host
            self.port = port
            self.manuallyClosed = false
            self.reconnectWork?.cancel()
            self.open()
        }
    }

    func send(_ message: WireMessage) {
        queue.async {
            guard self.isConnected, let connection = self.connection,
                  let line = try? NDJSON.encodeLine(message) else { return }
            connection.send(content: line, completion: .contentProcessed { _ in })
        }
    }

    func disconnect() {
        queue.async {
            self.manuallyClosed = true
            self.reconnectWork?.cancel()
            self.isConnected = false
            self.connection?.cancel()
            self.connection = nil
            self.buffer = Data()
            self.emit(.disconnected)
        }
    }

    // MARK: - 内部

    private func open() {
        guard let host, NWEndpoint.Port(rawValue: port) != nil else { return }
        connection?.cancel()
        buffer = Data()

        let endpoint = NWEndpoint.hostPort(
            host: NWEndpoint.Host(host),
            port: NWEndpoint.Port(rawValue: port)!
        )
        let conn = NWConnection(to: endpoint, using: .tcp)
        connection = conn
        emit(.connecting)

        conn.stateUpdateHandler = { [weak self, weak conn] state in
            self?.queue.async {
                guard let self, self.connection === conn else { return }  // 忽略旧连接的过期事件
                self.handleState(state)
            }
        }
        conn.start(queue: queue)
    }

    private func handleState(_ state: NWConnection.State) {
        switch state {
        case .ready:
            isConnected = true
            emit(.ready)
            receiveLoop()
        case .failed(let error):
            isConnected = false
            emit(.failed("连接失败：\(error.localizedDescription)"))
            scheduleReconnect()
        case .waiting(let error):
            isConnected = false
            emit(.failed("等待网络：\(error.localizedDescription)"))
            scheduleReconnect()
        case .cancelled, .setup, .preparing:
            break
        @unknown default:
            break
        }
    }

    private func receiveLoop() {
        guard let connection else { return }
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self, weak connection] data, _, isComplete, error in
            self?.queue.async {
                guard let self, self.connection === connection else { return }
                if let data, !data.isEmpty {
                    self.buffer.append(data)
                    let (messages, rest) = NDJSON.drain(&self.buffer)
                    self.buffer = rest
                    for msg in messages { self.emitMessage(msg) }
                }
                if isComplete || error != nil {
                    self.isConnected = false
                    self.emit(.failed(error?.localizedDescription ?? "连接被关闭"))
                    self.scheduleReconnect()
                    return
                }
                self.receiveLoop()
            }
        }
    }

    private func scheduleReconnect() {
        guard !manuallyClosed, host != nil else { return }
        reconnectWork?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.queue.async { self?.open() }
        }
        reconnectWork = item
        queue.asyncAfter(deadline: .now() + 2, execute: item)
    }

    private func emit(_ state: CircuitState) {
        DispatchQueue.main.async { self.onState?(state) }
    }

    private func emitMessage(_ message: WireMessage) {
        DispatchQueue.main.async { self.onMessage?(message) }
    }
}
