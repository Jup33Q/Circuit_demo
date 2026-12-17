//
//  test_client.swift
//  HelloRC 线协议自测客户端（模拟 iPhone 端的 join / cmd），多 slot 走查版
//
//  编译运行（在 server/ 目录下）：
//    swiftc -O ../ios/UIDocument.swift ../ios/Wire.swift test_client.swift -o testclient
//
//    ./testclient                 # 多 slot 全走查（带断言）：
//                                 #   ① slot=A 连续 6 次 join，断言 阶段=1,2,3,4,cleared,1
//                                 #   ② A/B 交错走查，断言两 slot 计数/阶段互不影响
//                                 #   ③ cmd 带 slot，断言 ack 回显同一 slot
//                                 #   全部通过退出码 0，任一断言失败退出码 1
//    ./testclient <qrId> <slot>   # 单次 join+cmd 冒烟（手动探活用）
//
//  注意：阶段断言基于"连续 join 的相对推进"，不依赖服务端计数的绝对起点，
//  因此真机扫过码之后跑本走查依然有效；但全新走查前建议重启 hellorcd 观察干净日志。
//
//  用 class（而非 local func）承载连接逻辑：避免 local func 被推断为
//  MainActor 隔离后在 NWConnection 回调线程上产生 #ActorIsolatedCall 警告。
//

import Foundation
import Network

// MARK: - 走查步骤

enum Step {
    case join(slot: String, expectPhase: Int)
    case cmd(slot: String, action: String)
}

// MARK: - 走查运行器（单连接、顺序请求-响应）

final class Runner {
    let conn: NWConnection
    private var buffer = Data()
    private var steps: [Step] = []
    private var idx = 0
    private var checks = 0
    private var failures: [String] = []

    /// 当前等待的 join 期望（收到 ui 时断言）
    private var expectJoin: (slot: String, phase: Int)?

    init() {
        conn = NWConnection(
            to: NWEndpoint.hostPort(host: NWEndpoint.Host("127.0.0.1"),
                                    port: NWEndpoint.Port(rawValue: 8081)!),
            using: .tcp)
    }

    func run(_ steps: [Step]) {
        self.steps = steps
        conn.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                self.sendNext()
            case .failed(let e):
                self.fail("连接失败：\(e.localizedDescription)")
                self.finish()
            default:
                break
            }
        }
        conn.start(queue: .global())
        receive()
    }

    // MARK: 步骤推进

    private func sendNext() {
        guard idx < steps.count else {
            summary()
            return
        }
        let step = steps[idx]
        switch step {
        case .join(let slot, let phase):
            expectJoin = (slot, phase)
            print(String(repeating: "-", count: 60))
            print("[step \(idx + 1)/\(steps.count)] join qrId=amp01 slot=\(slot) 期望 phase=\(phase)")
            send(.join(iphoneId: "test-iphone", qrId: "amp01", countIdx: 0, slot: slot))
        case .cmd(let slot, let action):
            print(String(repeating: "-", count: 60))
            print("[step \(idx + 1)/\(steps.count)] cmd slot=\(slot) action=\(action)")
            send(.cmd(qrId: "amp01", action: action, value: nil, slot: slot))
        }
    }

    private func advance() {
        idx += 1
        sendNext()
    }

    private func send(_ m: WireMessage) {
        guard let line = try? NDJSON.encodeLine(m) else { return }
        conn.send(content: line, completion: .contentProcessed { _ in })
    }

    // MARK: 断言

    private func check(_ ok: Bool, _ what: String) {
        checks += 1
        if ok {
            print("[assert] ✓ \(what)")
        } else {
            print("[assert] ✗ \(what)")
            failures.append(what)
        }
    }

    // MARK: 接收

    private func receive() {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                self.buffer.append(data)
                let (messages, rest) = NDJSON.drain(&self.buffer)
                self.buffer = rest
                for msg in messages { self.onMessage(msg) }
            }
            if isComplete || error != nil {
                self.fail("连接提前结束（服务端还在跑吗？）")
                self.finish()
                return
            }
            self.receive()
        }
    }

    private func onMessage(_ msg: WireMessage) {
        switch msg {
        case .ui(let qrId, let count, let doc, let slot, let phase):
            guard let expect = expectJoin else {
                fail("收到意外的 ui：\(msg)")
                return
            }
            expectJoin = nil
            print("[server] ui slot=\(slot ?? "-") phase=\(phase ?? -1) serverCount=\(count) title=\(doc.title ?? "-") nodes=\(doc.nodes.map(\.id))")
            let phaseName = phase == 5 ? "cleared" : "阶段\(phase ?? -1)"
            check(qrId == "amp01", "ui.qrId == amp01")
            check(slot == expect.slot, "ui.slot == \(expect.slot)")
            check(phase == expect.phase, "ui.phase == \(expect.phase)")
            if let title = doc.title {
                if expect.phase == 5 {
                    check(title.contains("(cleared)"), "标题含 \"(cleared)\"（实际：\(title)）")
                    check(doc.nodes.isEmpty, "cleared 面板 nodes 为空")
                } else {
                    check(title.contains("阶段\(expect.phase)"), "标题含 \"阶段\(expect.phase)\"（实际：\(title)）")
                    check(!doc.nodes.isEmpty, "面板 nodes 非空")
                }
                check(title.contains(expect.slot), "标题含 slot 名 \(expect.slot)")
            } else {
                check(false, "ui 带 title")
            }
            _ = phaseName
            advance()

        case .ack(_, _, let ok, let action, let reason, let slot):
            guard case .cmd(let wantSlot, let wantAction) = steps[idx] else {
                fail("收到意外的 ack：\(msg)")
                return
            }
            print("[server] ack ok=\(ok) action=\(action ?? "-") slot=\(slot ?? "-") reason=\(reason ?? "-")")
            check(ok, "ack ok == true")
            check(action == wantAction, "ack.action == \(wantAction)")
            check(slot == wantSlot, "ack.slot 回显 == \(wantSlot)")
            advance()

        default:
            print("[server] 收到不该出现的消息：\(msg)")
            fail("消息方向错误：\(msg)")
        }
    }

    // MARK: 收尾

    private func fail(_ why: String) {
        print("[assert] ✗ \(why)")
        failures.append(why)
    }

    private func summary() {
        print(String(repeating: "=", count: 60))
        if failures.isEmpty {
            print("✅ 走查通过：\(checks) 项断言全部成立")
            finish()
        } else {
            print("❌ 走查失败：\(failures.count)/\(checks) 项断言不成立")
            for f in failures { print("   - \(f)") }
            failures.removeAll()
            exit(1)
        }
    }

    private func finish() {
        conn.cancel()
        exit(failures.isEmpty ? 0 : 1)
    }
}

// MARK: - 单次冒烟模式（./testclient <qrId> <slot>）

final class Smoke {
    let conn: NWConnection
    private var buffer = Data()
    private let qrId: String
    private let slot: String

    init(qrId: String, slot: String) {
        self.qrId = qrId
        self.slot = slot
        conn = NWConnection(
            to: NWEndpoint.hostPort(host: NWEndpoint.Host("127.0.0.1"),
                                    port: NWEndpoint.Port(rawValue: 8081)!),
            using: .tcp)
    }

    func start() {
        conn.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                print("[smoke] join qrId=\(self.qrId) slot=\(self.slot)")
                self.send(.join(iphoneId: "test-iphone", qrId: self.qrId, countIdx: 0, slot: self.slot))
            case .failed(let e):
                print("[smoke] 失败：\(e.localizedDescription)")
                self.finish(1)
            default:
                break
            }
        }
        conn.start(queue: .global())
        receive()
    }

    func send(_ m: WireMessage) {
        guard let line = try? NDJSON.encodeLine(m) else { return }
        conn.send(content: line, completion: .contentProcessed { _ in })
    }

    func finish(_ code: Int32) {
        conn.cancel()
        exit(code)
    }

    func receive() {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                self.buffer.append(data)
                let (messages, rest) = NDJSON.drain(&self.buffer)
                self.buffer = rest
                for msg in messages {
                    switch msg {
                    case .ui(_, let count, let doc, let slot, let phase):
                        print("[smoke] ui slot=\(slot ?? "-") phase=\(phase ?? -1) count=\(count) title=\(doc.title ?? "-") nodes=\(doc.nodes.map(\.id))")
                        self.send(.cmd(qrId: self.qrId, action: "amp.mute", value: nil, slot: self.slot))
                    case .ack(_, _, let ok, let action, let reason, let slot):
                        print("[smoke] ack ok=\(ok) action=\(action ?? "-") slot=\(slot ?? "-") reason=\(reason ?? "-")")
                        self.finish(ok ? 0 : 1)
                    default:
                        print("[smoke] 收到：\(msg)")
                    }
                }
            }
            if isComplete || error != nil {
                print("[smoke] 连接结束")
                self.finish(1)
            }
            self.receive()
        }
    }
}

// MARK: - 入口

@main
struct TestClient {
    static func main() {
        let args = CommandLine.arguments

        if args.count >= 3 {
            // 单次冒烟：./testclient <qrId> <slot>
            let run = Smoke(qrId: args[1], slot: args[2])
            DispatchQueue.global().asyncAfter(deadline: .now() + 6) {
                print("[smoke] 超时")
                run.finish(1)
            }
            run.start()
            dispatchMain()
        }

        // 多 slot 全走查
        var steps: [Step] = []

        // ① slot=A 连续 6 次：阶段 1,2,3,4,cleared,1（相对推进，不依赖绝对起点）
        for expectPhase in [1, 2, 3, 4, 5, 1] {
            steps.append(.join(slot: "A", expectPhase: expectPhase))
        }

        // ② A/B 交错：A 已走到下一相位（2），B 从头开始；两列各自独立推进
        steps.append(.join(slot: "A", expectPhase: 2))
        steps.append(.join(slot: "B", expectPhase: 1))
        steps.append(.join(slot: "A", expectPhase: 3))
        steps.append(.join(slot: "B", expectPhase: 2))
        steps.append(.join(slot: "B", expectPhase: 3))
        steps.append(.join(slot: "B", expectPhase: 4))
        steps.append(.join(slot: "B", expectPhase: 5))   // B 的 cleared
        steps.append(.join(slot: "A", expectPhase: 4))   // A 不受 B 的 5 次 join 影响

        // ③ cmd 带 slot → ack 回显同一 slot
        steps.append(.cmd(slot: "A", action: "amp.mute"))
        steps.append(.cmd(slot: "B", action: "amp.zero"))

        let runner = Runner()
        DispatchQueue.global().asyncAfter(deadline: .now() + 15) {
            print("[走查] 超时")
            exit(1)
        }
        runner.run(steps)
        dispatchMain()
    }
}
