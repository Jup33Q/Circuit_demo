# Circuit Framework — 标准化使用方案

> Circuit_demo 项目（中文名：**摄提格**，取《尔雅·释天》岁星纪年"太岁在寅曰摄提格"）中
> **偏向通讯传输**的那一层，独立命名为 **Circuit framework**：
> 线协议定义（Codable 消息枚举 + NDJSON 分帧）+ Network framework 双端传输
> （客户端 NWConnection / 服务端 NWListener）。本文是它的规格与标准化接入方案。
> 许可：MIT（见仓库根 `LICENSE`）。参考实现：本项目 Circuit_demo 自身（扫码动态面板遥控；
> App 内标识为历史沿革：链接 scheme `hellorc://`、bundle id `com.example.hellorc`）。

---

## 1. 定位与边界

Circuit 只管"**消息怎么在线上传**"，不管"**消息内容是什么业务**"：

| 层 | 归属 | 内容 |
| --- | --- | --- |
| **Circuit framework**（本框架） | `circuit/` | 消息枚举 `WireMessage`、NDJSON 分帧、TCP 客户端/服务端传输、会话生命周期 |
| 载荷 schema（项目层） | 如 `ios/UIDocument.swift` | 面板 JSON 结构（节点/布局/颜色），由业务定义；Circuit 只把它当不透明 Codable 载荷 |
| 业务语义（项目层） | 如 `server/mac_server.swift` | 计数、阶段循环、配置路由、硬件转发 |
| 渲染（项目层） | 如 `ios/ContentView.swift` | SwiftUI 递归渲染 |

**设计原则**：协议定义只有一份文件，iOS 与 Mac（或任意两端）**同编译**共用，
杜绝两端 schema 漂移。

## 2. 组件清单

| 文件 | 职责 | 谁编译它 |
| --- | --- | --- |
| `circuit/CircuitWire.swift` | `WireMessage` Codable enum + `NDJSON` 分帧（encodeLine / drain） | **两端都要** |
| `circuit/CircuitTransport.swift` | `CircuitClient`：NWConnection TCP 客户端，NDJSON 收发 + 断线自动重连（2s） | 客户端 |
| `circuit/CircuitListener.swift` | `CircuitListener`：NWListener TCP 服务端 + per-connection NDJSON 缓冲 + 会话清理；`CircuitConnection.send()` | 服务端 |

编译矩阵（零第三方依赖，仅系统框架）：

```bash
# 服务端（macOS / 任意 Darwin）
swiftc -O <载荷schema>.swift ../circuit/CircuitWire.swift \
        ../circuit/CircuitListener.swift your_server.swift -o yourserver

# 客户端（iOS / macOS 同源码）
swiftc -O <载荷schema>.swift ../circuit/CircuitWire.swift \
        ../circuit/CircuitTransport.swift your_app.swift -o yourapp
```

## 3. 传输语义（规格）

1. **承载**：TCP；默认端口 **8081**（`CircuitClient.defaultPort` / `CircuitListener(port:)` 可改）。
   绑定 0.0.0.0。**不走 HTTP/URLSession**，因此无 ATS 问题。
2. **分帧**：NDJSON —— 一条 JSON 一行，`0x0A` 结尾。TCP 是字节流，
   接收侧必须跨包累积缓冲再 `NDJSON.drain(&buffer)`（增量解码，返回完整消息与剩余字节）。
   单包读取上限 64 KiB；**单条消息不要超过 64 KiB**（分帧无长度头，超大消息靠 drain 累积，
   但请自行约束业务载荷尺寸）。
3. **重连**：客户端 `CircuitClient` 失败/等待后 2s 自动重连；状态经 `onState` 回调
   （`CircuitState.ready/connecting/failed/disconnected`，主线程）。服务端无状态连接、
   断线即清理缓冲。
4. **握手守卫模式（重要约定）**：业务层"一次用户动作 = 一次 join"，
   **网络重连不重发 join**。HelloRC 用 `joinPending` 实现：join 只挂在 URL 入口上，
   `.ready` 时把 pending 的 join 发出并清空。重连若重发 join，会误触发服务端的循环计数。
5. **线程模型**：Circuit 回调跑在 `.global()` 队列；`CircuitListener` 的 per-connection
   缓冲加 `NSLock`。业务 handler 自行保证线程安全（参考 `ServerState` 的 NSLock）。
   客户端 `CircuitClient.onMessage/onState` 已派发到主线程。
6. **日志实时性**：常驻服务端 `setbuf(stdout, nil)`（重定向到文件/管道时 print 默认全缓冲）。

## 4. 消息 schema（HelloRC 参考实现，可扩展）

扁平 JSON 对象 + `type` 判别（`Wire.swift` 内手写 Codable，线上格式与 enum 解耦）：

| type | 方向 | 字段 | 说明 |
| --- | --- | --- | --- |
| `join` | client→server | `iphoneId, qrId, countIdx, slot?` | 一次"链接打开"= 一次 join；slot 标识同一设备的第几张 QR |
| `ui`   | server→client | `qrId, countIdx, document, slot?, phase?` | 载荷 + 权威计数回显 + 路由/取证字段 |
| `cmd`  | client→server | `qrId, action, value, slot?` | `value: null` 表示按钮；slot 供 ack 路由 |
| `ack`  | server→client | `qrId, countIdx, ok, action?, reason?, slot?` | 回执；slot 回显 |

**多 slot / 阶段循环模型**（HelloRC 语义，可整体复用或替换）：

- 服务端按 `(qrId, slot)` 维护权威扫描计数；join 时 +1 并随 `ui.countIdx` 回显，客户端对齐。
- 每 slot 按计数循环五阶段：`phase = (count-1) % 5 + 1`；1..4 读
  `configs/<id>.<slot>.p<N>.json`，5 为服务端内置 cleared 空文档（`nodes: []`）。
- **slot 缺省兼容**：服务端 `nil → "default"`（不拒绝，缺配置回 `ack(ok=false)` 明示）；
  客户端 URL 无 `?slot=` → 填首块（HelloRC 为 `"A"`）。两端策略都写死在代码注释里。

## 5. 服务端接入步骤

1. 把 `circuit/CircuitWire.swift` + `circuit/CircuitListener.swift` 加入编译。
2. 定义你的载荷 Codable 模型（不透明即可，如 `UIDocument`）。
3. 写业务 handler：`switch msg { case .join: …; case .cmd: … }`，用
   `CircuitConnection.send(...)` 回消息；**不要**在 handler 里碰 NWConnection 细节。
4. 起监听：

```swift
let listener = CircuitListener(
    port: 8081,
    onMessage: { msg, conn in handle(msg, on: conn) },
    onClose:   { _ in /* 可选：业务侧会话清理 */ })
setbuf(stdout, nil)
try listener.start()
dispatchMain()
```

5. 自测：写一个最小 NDJSON 客户端（参考 `server/test_client.swift`：连上发 join、
   收 ui、发 cmd、收 ack、断言、退出码），**每次改协议两端都要重编**（见坑 7）。

## 6. 客户端接入步骤（iOS 参考）

1. 把 `circuit/CircuitWire.swift` + `circuit/CircuitTransport.swift` 加入 target。
2. 状态建模：**per-业务实体**（HelloRC 为 per-slot）独立持有
   `document / isLoading / errorMessage / 命令回显 / joinPending`，避免串扰。
3. URL/深链入口做幂等去重（HelloRC：2 秒同 URL 去重），解析出业务参数后
   置 `joinPending`，`.ready` 时发 join。
4. 消息路由：`ui/ack` 按 `slot`（或你的路由键）分发到对应块；`cmd` 上行携带同一路由键。
5. 本地计数持久化 key 带上路由键（`hellorc.count.<qrId>.<slot>`）。

## 7. 扩展与坑（实测闭环）

1. **加字段/加消息类型**：`Envelope` 加可选属性 + `CodingKeys` + encode/decode 三处同步；
   **改完两端都必须重编**——Swift Codable 解码**静默丢弃**未知字段，旧二进制服务会
   "丢"新字段且无任何报错。
2. **带关联值 enum 合成 Hashable** 要求所有载荷 Hashable（载荷结构体记得补 `Hashable`）。
3. `NWListener(using:on:)` 要 `NWEndpoint.Port` 不是 `UInt16`；`start(queue:)` 必须带队列。
4. `NWConnection.State` 非冻结枚举 → switch 补 `@unknown default`。
5. 常驻服务重定向日志时 `print` 全缓冲 → `setbuf(stdout, nil)`。
6. swiftc 模块缓存被沙箱挡 → `-module-cache-path <workspace 内目录>`；
   `swift script.swift` 解释器模式同理加 `CLANG_MODULE_CACHE_PATH`；
   Xcode 工具链不匹配 → `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`；
   SwiftUI 宏插件子进程需嵌套 sandbox-exec → 构建/typecheck 要在沙箱外跑。
7. 移动/重命名共用文件时，**删掉各端工程里的旧副本**（否则重复定义），
   XcodeGen 工程增删文件后重新 `xcodegen generate`。

## 8. 安全与适用边界

- **局域网信任模型**：Circuit 无认证、无加密、无 TLS；假设同局域网内对端可信。
  暴露到公网前必须自行加认证/加密层（或换承载）。
- 无扫码器/相机权限：链接拉起由系统相机/备忘录完成（HelloRC 约定）。
- 载荷尺寸自律（§3.2）；服务端配置路径做白名单（HelloRC：只读 `configs/` 下固定命名）。

## 9. 验收清单（复用 HelloRC 的闭环）

- [ ] 协议走查客户端：连续 join 断言阶段序列、交错走查断言独立性、cmd/ack 路由键回显；
      全断言通过退出码 0。
- [ ] 缺省/未知路由键 → 明确 `ack(ok=false, reason=…)`。
- [ ] 服务端日志带路由键与阶段字段（`[JOIN] … slot=… phase=… config=…`）。
- [ ] 客户端 typecheck 零错误；真机构建-签名-安装-启动全链路通过。
