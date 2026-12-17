# 摄提格 · Circuit_demo — 扫码动态组织 UI 的局域网遥控器（最小工程）

> **中文名：摄提格（shè tí gé）**，取《尔雅·释天》岁星（太岁）纪年诸名之一："太岁在寅曰摄提格"。
> 岁星纪年以木星所在方位记年、周而复始；摄提格为岁星行至寅位之年（年名序列第一），取"纪岁循环"之意，
> 呼应本项目"扫码驱动面板按阶段循环切换"的语义。**英文名：Circuit_demo**（仓库与 README 主标识；
> 与传输层名 Circuit 读音相近，一中一英互注）。App 内链接 scheme 仍为历史标识 `hellorc://`、
> bundle id `com.example.hellorc` 不变。

iPhone 扫设备二维码 → 从 Mac 局域网服务拉取 JSON → SwiftUI 动态渲染控制面板 →
控件操作发回 Mac。零付费、不碰 App Store Connect、局域网直连、全程原生
（SwiftUI + Network framework + AVFoundation + Core Image，主路径零 Python、零第三方依赖）。

## Circuit framework（通讯传输层，MIT 开源）

项目中**偏向通讯传输**的那一层独立命名为 **Circuit framework**，落在 `circuit/` 目录，
可单独复用于任何"两端自定义 Codable 消息 + TCP 长连接"的项目：

- `circuit/CircuitWire.swift` —— 线协议 `WireMessage`（Codable enum）+ NDJSON 分帧；
- `circuit/CircuitTransport.swift` —— 客户端（NWConnection，断线自动重连）；
- `circuit/CircuitListener.swift` —— 服务端（NWListener + 会话清理）。

规格、接入步骤、扩展坑与验收清单见 **[docs/CIRCUIT-USAGE.md](docs/CIRCUIT-USAGE.md)**（标准化使用方案）。
协议定义只有一份文件，iOS 与 Mac 同编译共用；改协议后**两端必须重编**（Codable 静默丢未知字段）。

## 多 slot 动态面板（A/B 双码 + 双 UI 块 + 五阶段循环）

一台设备可以出**多张二维码**，每张带 `slot` 参数（如 `slot=A` / `slot=B`）：

- **一张 QR = 一个 (qrId, slot)**。服务端按 `(qrId, slot)` **独立计数**，两 slot 互不干扰。
- **主界面拆成上下等分的两大 UI 块**（默认 A、B 两块，扫到未知 slot 追加）。
  每块带块头（slot 名 + 当前阶段/标题 + 命令回显）；**扫 A 码只刷新 A 块，扫 B 码只刷新 B 块**；
  每块保留自己最后一次 document，直到被覆盖或收到 cleared 空文档。
- **每 slot 按扫码次数循环五阶段**：`ui1 → ui2 → ui3 → ui4 → 清空 → ui1 …`
  - 第 1..4 次扫码 → `configs/<id>.<slot>.p1..p4.json`（四个阶段用 color/layout/顺序做明显视觉区分）
  - 第 5 次扫码 → 服务端内置空文档（`nodes: []`，标题带 `(cleared)` 占位，块内显示"面板已清空"）
  - 第 6 次扫码 → 回 p1，依此循环；`phase = (count-1) % 5 + 1`（5 = cleared）
  - **取代**旧的 per-QR 奇偶 base/alt 切换（`configs/<id>.json` / `<id>.alt.json` 已移除）。

## 通讯方案（对应 工作簿1.xlsx）

- **传输层**：Network framework。Mac 端 `NWListener`（TCP），iPhone 端 `NWConnection`，
  端口 **8081**；分帧用 **NDJSON**（一条 JSON 一行，`\n` 结尾）。
- **消息层**：Codable enum `WireMessage`（`ios/Wire.swift`，两端共用同一份定义）：
  - `join`  iphone→mac：握手 `{iphoneId, qrId, countIdx, slot?}`（表格第 6 行 + slot 扩展）
  - `ui`    mac→iphone：面板载荷 = 第一部分 `UIDocument` schema + count 回显 + `{slot?, phase?}`
  - `cmd`   iphone→mac：控制上行 `{action, value, slot?}`（slot 用于 ack 路由回正确的块）
  - `ack`   mac→iphone：命令/UI 回执（带 slot 回显）
- **count 语义**（表格第 5/9 行）：iPhone 扫码本地计数 +1（回绕）并随 join 上行；
  Mac 维护 per-(qrId, slot) **权威扫描计数**，join 时 +1 并随 ui 回显；iPhone 收到后对齐。
  本地计数持久化 key 也按 slot 独立（`hellorc.count.<qrId>.<slot>`）。
- **slot 缺省兼容策略**（两端各一条，理由写在 `ios/Wire.swift` 头注释）：
  - 服务端：`slot=nil` 归一化为 `"default"`（**不拒绝**）。拒绝会让旧 QR/手敲链接彻底失效且无反馈；
    归一化后计数仍独立、不污染 A/B；缺配置时回 `ack(ok=false, reason=...)` 明示。
    App 实际总会填 slot，此路径只是防御性兜底。
  - App 端：URL 无 `?slot=` 时填 `"A"`（主界面首块）。旧二维码（无 slot 参数）扫了仍可用，
    落进 A 的阶段循环。
- **joinPending 守卫**：join 只在"一次链接打开"后发（冷/热双路 + 2 秒同 URL 去重），
  **网络重连不重发**，避免重连误触发服务端阶段循环。
- **视觉区分字段**：节点可选 `color`（`#RRGGBB` / `#RRGGBBAA` 强调色：slider 轨道、
  button 背景、toggle 开关、text 值、group 标题）；文档可选 `layout`
  （`list` 默认单列分组列表 / `grid` 双列卡片网格）；`nodes` 顺序即渲染顺序。
  四个阶段配置 = 不同色系 + 不同布局 + 不同顺序，切换一眼可辨；**未新增渲染能力**。

## 目录

| 路径 | 说明 |
| --- | --- |
| `circuit/` | **Circuit framework**：线协议 + NDJSON 分帧 + 双端传输（MIT，见 docs/CIRCUIT-USAGE.md） |
| `docs/CIRCUIT-USAGE.md` | Circuit framework 标准化使用方案（规格 / 接入 / 扩展 / 验收） |
| `LICENSE` | MIT |
| `server/mac_server.swift` | **Mac 主服务**（NWListener，TCP/NDJSON，零 Python）；per-(qrId, slot) 计数 + 五阶段循环 |
| `server/test_client.swift` | 线协议自测客户端；默认跑**多 slot 全走查**（A 连续 6 次 + A/B 交错 + cmd slot 回显，带断言） |
| `server/configs/<id>.<slot>.p<N>.json` | 阶段配置（N=1..4）；amp01 有 A/B 各 4 份 |
| `server/server.py` | 可选遗留：HTTP 版服务（8080），仅 curl/浏览器调试兜底，主路径不需要 |
| `tools/make_qr_pair.swift` | **一次生成 A/B 两张带标题的 QR**（标题画进 PNG；输出 qr-A.png / qr-B.png，再左右拼接成 qr-pair.png 并 open） |
| `tools/make_qr.swift` | 单张二维码生成（系统 Core Image：放大 + 白底 + 4 模块静区） |
| `tools/verify_qr.swift` | 二维码解码自检（系统 Vision 框架） |
| `circuit/CircuitWire.swift` | 线协议 Codable enum + NDJSON 分帧（**与 Mac 端共用**；slot/phase 扩展） |
| `circuit/CircuitTransport.swift` | NWConnection TCP 客户端（断线自动重连） |
| `circuit/CircuitListener.swift` | NWListener TCP 服务端（会话清理） |
| `ios/AppModel.swift` | 状态（**per-slot**：document/phase/isLoading/errorMessage/lastCommandEcho/joinPending）+ URL 入口汇聚 |
| `ios/UIDocument.swift` | 第一部分 JSON UI schema 的 Codable 模型（**与 Mac 端共用**） |
| `ios/ContentView.swift` / `NodeView.swift` | 主界面（**两大等分 UI 块**）+ 递归渲染器（NodeView 携带 slot 透传） |
| `ios/HelloRCApp.swift` | App 入口（冷/热启动 URL 双路入口；扫码交给系统相机） |
| `ios/Info-reference.plist` | Info.plist 关键项等价参考（URL scheme / 相机 / ATS 已不需要，见下） |

## 快速开始

```bash
# 1. Mac 启动服务（监听 0.0.0.0:8081，读 configs/）
cd server
swiftc -O ../ios/UIDocument.swift ../circuit/CircuitWire.swift \
        ../circuit/CircuitListener.swift mac_server.swift -o hellorcd
./hellorcd

# 2. 多 slot 协议自测（带断言；全部通过退出码 0）
swiftc -O ../ios/UIDocument.swift ../circuit/CircuitWire.swift test_client.swift -o testclient
./testclient                  # A 连续 6 次 + A/B 交错 + cmd slot 回显
./testclient amp01 A           # 单次冒烟（join + cmd），手动探活用

# 3. 生成 A/B 两张二维码（?host= 预置 Mac IP，扫完免手输；标题 A/B 画进图；
#    另拼接成 qr-pair.png 一起打开，单张 qr-A.png / qr-B.png 保留在磁盘供单独扫）
cd ../tools
swift make_qr_pair.swift amp01 <MacIP>

# 4. Xcode 工程同步：cp ios/*.swift circuit/*.swift Projects/HelloRC/HelloRC/
#    （增删/移动文件才 xcodegen generate；移动文件记得删工程里旧副本）
#    真机一键：Projects/HelloRC/build-device.sh（无签构建 → 签嵌套 → 签外层 → 安装启动）

# 5. 手机用系统相机扫 qr-A.png / qr-B.png → 点弹出链接 → 对应块刷新 →
#    操作控件 → 服务端终端打印 [JOIN]（带 slot/phase）/[CMD]（带 slot）
```

注：传输层为 NF/TCP，**不需要 ATS 例外**；扫码使用系统相机 App（识别 QR 后点链接条拉起 App），
App 内**无**扫码器/相机权限；Info.plist 只需 URL scheme 一项（见 `ios/Info-reference.plist`）。
链接单入口不变：`hellorc://device/<id>[?host=<macip>][&slot=<slot>]`。

## 验证状态（本机已测）

- **多 slot 走查**（`hellorcd` + `testclient`）：slot=A 连续 6 次 join 断言
  阶段/标题 = 阶段1,阶段2,阶段3,阶段4,(cleared),阶段1；A/B 交错走查两 slot 计数/阶段
  互不影响（B 的 5 次 join 不推进 A）；cmd 带 slot → ack 回显同一 slot；
  **90 项断言全部成立，退出码 0**。
- **slot 缺省兜底**：`./testclient amp01 ""` → 服务端归一化 `default`，缺配置回
  `ack(ok=false, reason=no config for 'amp01' slot 'default')`；未知 slot `C` 同理明示。
- 服务端日志：`[JOIN] … slot=A serverCount=9 phase=4 config=amp01.A.p4.json`、
  `[CMD] device=amp01 slot=A action=amp.mute …` 实时打印。
- `tools/make_qr_pair.swift`：生成 qr-A.png / qr-B.png（430×502 px，标题 A/B 在顶部），
  `verify_qr.swift` Vision 解码 round-trip 成功，内容含 `&slot=A` / `&slot=B`。
- `ios/*.swift`：`swiftc -typecheck -target arm64-apple-ios16.0-simulator` 通过
  （宏插件需沙箱升级，见 skill 坑清单）。
- 真机：`build-device.sh` BUILD SUCCEEDED → 签名 → 安装 → 启动（Gao's iPhone）。
- 遗留 `server.py`（HTTP 8080）此前已全端点 curl 验证。
- **Circuit 抽取后复验**：`circuit/` 三文件编译的服务端 + 测试客户端重跑多 slot 走查
  90 断言通过；iOS + circuit typecheck 零错误；真机重建安装启动通过（含 circuit 源码入 target）。

## 许可

MIT，见 [LICENSE](LICENSE)。Circuit framework 可独立复用，规格见
[docs/CIRCUIT-USAGE.md](docs/CIRCUIT-USAGE.md)。
