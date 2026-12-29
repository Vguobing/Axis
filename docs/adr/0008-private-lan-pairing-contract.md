# ADR 0008 · 最小真实手机连接：私有 LAN + 固定证书身份

日期：2026-12-29；状态：M3a–M3c 合成协议/加密通道/同库桥接已验证，**还没有可供真实手机连接的监听器**，客户端尚未接入。与 ADR 0004/0007 一致收窄首个安全闭环，而不是引入公网、云端中继或真实模型。

## 为什么
用户要求最快达到可用的最小版本：真实 Mac 与 iPhone 看同一会话、明确同意/拒绝、重连结果一致。现阶段只在同一私有网络跑通，外出跨网单独验收。既有 `127.0.0.1` 本机主机、SQLite journal、独立 helper、精确审批与 outbox 保持权威。不能把模拟器或 loopback 测试当成实际手机连接。

## M3a 已实现的纯合约
`services/host/remote_pairing.mjs`：严格标准形式的 `https://私有IPv4:端口`（RFC1918，显式1024–65535；拒绝域名、公共地址、通配、路径、query、fragment、账号、控制字符、替代 IP 编码；仅合成测试显式允许 127.0.0.1）。短期邀请 v1 数据绑定 endpoint、TLS DER SHA256 指纹、runtimeId、journalId，256位随机码，五分钟期限，内存仅存摘要，单实例同步一次消费、新邀请替换、重启/关闭/时钟回拨失效。拒绝错误绑定、过期、重放。邀请数据是短期凭据，不应通过 HTTP/URL 参数、日志或自动剪贴板传递；需要可信显示/扫码或用户主动安全交接。旧本机配对与远端邀请必须隔离。当前模块仅纯函数/内存，没有监听/创建设备权限；6项 Node 测试。

## 下一纵切 M3b–M3d
1. **M3b（隔离传输）**：合成自签证书和 loopback ephemeral HTTPS，预验证 TLS、SAN/期限及 exact DER SHA256，确保错误 pin 不发送邀请/令牌；无明文、代理、重定向或静默回退。远端 route allowlist；拒绝 admin token、停止/设备管理/主机管理接口，远端限流与并发限制。
2. **M3c（同权威状态）**：实际并行 HTTPS 入口默认不开，不改变现有 HTTP 本机端口；只在用户明确选定的真实私有接口监听，不绑定 0.0.0.0 或公开网络。短期邀请单消费与设备凭据发行原子边界，明确管理员同意；设备 actor/journal proof、iOS Keychain（this-device-only）及恢复 scope。写入现有同一 store 和锁，撤销即时有效；过期/重放/换库/换证拒绝，无自动重发。
3. **M3d（实体设备）**：用户明确授权真实 LAN、iOS 信任/开发签名/Local Network 权限后，实体手机进入同一 Mac 工作台；新会话消息同步、拒绝A=0、批准B=1、断线重连无重复、撤销失效，旧 Mac 正常不回退。真实 iPhone 未实测。不需要模型费用；M4 单引擎只读需明确实际引擎和账号范围，M5 真实动作需独立批准。

## 边界及来源
本批不打开公网端口，不运行第三方 AI/CLI，不读取实际 runtime/token/数据库，不更改真实网络/防火墙/设备设置，不自动新建设备授权。窄用 Orca MIT URL 校验规约（`src/shared/network/pairing-url.ts`, commit 392dfc48…），本项目限制更严格；见 THIRD_PARTY_NOTICES。不得直接把 Orca 的 ws/relay、多候选或 HTTP 转换规则移植为可远程授权的语义。

## M3b 已通过的隔离证据（20:02 CST）
`services/host/remote_transport.mjs` 新增 **未绑定** 的合成 HTTPS server 与 Node pin 验证客户端，不被正式 host import。证书采用临时 OpenSSL 私钥/证书及显式信任锚 + IP SAN/有效期原生校验 + DER SHA256 双核验，secureConnect 认证后才写入请求体；不复用连接/不跟随重定向、不走 HTTP fallback/代理。单元 fixture 只绑定随机 `127.0.0.1`，错误 pin、错误 CA、错误 SAN 三种情形对 TLS 对端实际到达的 HTTP 请求均为 0。远端白名单模拟健康/identity/remote pair/state/message/decision/recovery；Host/origin、错误 journal、旧路由及 admin 角色拒绝，体积/超时受限；在异步收到请求体后重新鉴权以检测撤销。邀请被消费只返回 `synthetic:true`，无真实设备发行。5/5 新 Node 测试通过，全量 Node/Dart 39/39 通过。尚未实现生产连接/设备发行、完整限流/连接耗尽上限、证书轮换、iOS pin 客户端、真正审计与同 journal 权威集成；这些是 M3c 门槛，不能声称手机已可连。

## iOS 客户端下一纵切（代码评审设计，未实现）
- 保留现有 AxisApi 的本机 HTTP/管理员 HMAC 线路，另建固定 HTTPS remote scope 与受控 transport。`apps/axis_client/lib/axis_api.dart` 当前只接受 127.0.0.1；不能仅把 URL 校验改宽。邀请只含公开证书指纹：可先无任何 HTTP 请求/秘密的 TLS discovery，获得公开 leaf DER、仅接受邀请指纹、严格验证 IP SAN/期限；之后每条实际连接使用显式私有 trust anchor 正常验证，并再次比对 peer DER SHA256、IP SAN/有效期，成功才将已认证 SecureSocket 交给 HTTP 客户端。Dart 当前 SDK `HttpClient.connectionFactory` / `ConnectionTask.fromSocket`、`SecureSocket.startConnect`、`SecurityContext.setTrustedCertificatesBytes` 支持这一设计；iOS 私有 DER trust anchor 必须经实际编译/模拟器/物理机验证。禁止宽松 badCertificateCallback、验证后明文降级、代理/重定向、凭据先发送后检查证书；连接超时真实取消底层任务/销毁 socket，非仅 Future.timeout。严格 IP SAN DER 解析须拒绝 CN fallback、DNSName代替IPv4、异常长度或重复；若 Flutter 方案实际不能成立，停在不可连接并评估原生 SecTrust，不降低安全。
- public `/api/remote/identity` 在带秘密请求前核对固定 pin/runtime/journal（不以 HTTP成功代替认证）；pair 只走远端入口，已授权 state 中设备角色和 `remote-<canonical lowercase UUID>` 精确一致，之后请求带 journal 并遵守远端 actor scope。401/409/换库/换证/撤销时断开、epoch失效，不自动换 token、重新配对或重放。单独的 remote 出站恢复 metadata 严格 actor/runtime/journal，保留旧unknown，不能迁移到新设备；approver只发送消息/审批及凭据查询允许范围。
- `apps/axis_client/ios/Runner/AppDelegate.swift` 增加原生 MethodChannel 权威持久化：iOS Keychain 单个版本化 generic-password 记录绑定 endpoint、DER pin、runtime、journal、actor、角色、到期及 token，`kSecAttrAccessibleWhenUnlockedThisDeviceOnly`、不同步、不备份；用户明确选择和实际配对/认证成功后才能保存，失败不伪装持久化；恢复仅显式连接并重新验身份；不要把邀请码、令牌、明文消息写 UserDefaults、日志、截图或 outbox。iOS outbox 严格固定位置、原子与 fsync、文件保护及备份排除，损坏/锁机 fail closed，未可验证存储不能创建新动作。`outbox.dart` 当前仅允许 host-admin，`main.dart` verifiedScope 和 NativeOutboxStore 仅 Mac；分别扩大**明确已验证**远端 actor，而非放宽所有身份。客户端未完成之前无真实手机操作。
- iOS Info.plist 中文 Local Network 用途说明，保持非广泛 ATS，不要求安装系统 CA 或全局开放；真实设备签名/信任、Developer Mode、局域网权限及指定私有接口由用户明确同意。先合成客户端错误 pin/CA/IP SAN/过期零 HTTP 测试，再实体设备：一次配对、重开安全记住，手机只读/发送/审批、同一日志、断线恢复和撤销；旧 token 不发送给新 scope。以上为只读架构审查，原生 iOS证书和真实设备均未运行或验证。

## M3c 同一日志真实合成闭环（2026-12-29 20:09 CST）
- `services/host/remote_store_bridge.mjs` 是未绑定、未被生产 host 导入的隔离桥接。实际开一个临时 AxisStore，从本机 HTTP 管理/消息路径与临时 loopback HTTPS 访问同一 SQLite，只有该 store 当前真实 admin bearer 才可通过桥的本地 `issueInvitation`（无远端发行邀请路由）。一次性邀请与旧本机 pair code 不互通；先核实严格 `{invitation,name}`，原 scope 下单次消耗才以事务发行 `remote-<canonical UUID>` approver。设备只持 token 摘要；同一事务在现有 axis_metadata 写 `remote_scope:<deviceId>` 域分隔的 SHA256 tuple（runtimeId、journalId、TLS fingerprint、endpoint）。不新增表/版本迁移；原有本机 token 和代码兼容，remote token 不能走 local，legacy approver token 不能走 remote，remote admin 始终拒绝。scope 缺失、损坏或变化拒绝旧 token，邀请被烧毁或响应丢失不自动重试，由管理员显式撤销可能残留的设备、新建邀请。重启相同四元组继续查原回执，端口/证书/运行身份/日志变化需明确重新配对；监听 scope 曾失效就不可恢复旧邀请，必须创建新的 bridge。
- 隔离验证了真正同库的本机发消息、手机角色读/发、服务端事务 A 拒绝=0、B 批准=1、重启查原回执/同原键重试=1、不同 actor 查不到原凭据且同键反向冲突、撤销/过期即时拒绝、旧码/管理员/错误 journal/同 token 新库拒绝；相同端口更换真实 TLS 证书、复制数据库而更换 admin-derived runtime、缺 remote_scope metadata 仍拒绝。5项 M3b TLS 及6项 M3a 邀请回归与6项 M3c bridge通过。隔离 bridge 的响应保留4xx已知状态、未知意图统一500；无真实命令、外部动作或真实设备。
- **风险未清零**：旧版本本机 host 不识别 remote 前缀和 scope metadata，若未来有真实远端设备，降级之前先显式撤销这些设备，永不将旧 host 暴露到网络；完整复制同一库、同一管理员、同一证书和地址与日志 ID 本质同一 scope，不能据此识别原样克隆/回滚。后续证书/密钥生命周期、限流/最大连接数、私有接口 OS 绑定、真实客户端和真实手机仍独立关卡。本轮无真实 LAN 运行。
- 打包风险被实际捕获：`store.mjs` 新依赖 remote_pairing，显式 Mac helper 复制清单增加该模块；未将 bridge/transport 进入生产 helper，避免虚报支持远端服务。临时生成 App 副本重新签名、strict verify、仅 import 实际打包 host，确认未创建 runtime；真实已安装 M2.6 应用不变。

## M3d-1 Dart 技术证据与生产阻断（20:24 CST）
- 独立 `remote_transport.dart` / `remote_der.dart`：严格 RFC1918 canonical HTTPS 字面地址/v1邀请/remote-UUID/时间与大小边界、严格 DER IP SAN（非 CN fallback）+ leaf exact SHA-256 + 日期；第一次 TLS-only discovery 不发送 HTTP 或秘密，获取公开 DER；其后每次以私有信任锚正常 TLS 并在 socket 返回 HttpClient 前再次验证精确 peer，关闭代理/重定向/连接池，不回退明文。Mac 实际 Dart `SecurityContext` 私有 anchor 接受 PEM，iOS SDK声明单 DER；真实 iOS 私有 anchor/SAN 未测试。Mac 合成证书明确 `serverAuth` EKU + IP SAN，缺 EKU 被正常 Apple trust 拒绝；生产证书必须满足实际系统策略。
- 公共 identity 验后才允许 pair/token，严格绑定 scope 和 remote actor+同 token 并要求认证 state 确认再允许 mutation/recovery；拒绝更换 actor/token、过期/重复配对、提前 mutation，冻结请求 payload 在异步 identity 验证前，避免异步间 caller mutable map 改变意图；错误身份/401/403/409 断开不自动重发。身份 GET 与之后 secret POST 为分别验证的 TLS 连接，仍非同连接内原子 journal proof；生产 scope/cert/监听器必须稳定，server 保留前置 scope/actor/journal/凭据绑定 gate。
- 实际 Node fixture + Dart 进程普通 7/7 PASS：同一临时 SQLite 真实消息/审批/回执；错误指纹、SAN、过期、缺 serverAuth EKU、分两次 TCP 对端换证均 0 HTTP；错误身份/重定向不发送秘密、原路径重定向不 follow，旧 token/不同 actor 未授权 mutation 拒绝，异步前冻结 payload。另 4项 Flutter parser/畸形 DER单元。
- **明确生产阻断：Dart 的 SecureSocket.startConnect ConnectionTask 在 TCP 已连接但 TLS 握手卡住时，取消不保证底层原生 FD及时释放。** 当前 deadline 禁止继续 HTTP、关闭已知 active socket、迟到 socket 一律销毁，敏感请求 fail closed，但严格 opt-in `AXIS_VERIFY_STALLED_TLS=1 node --test --test-name-pattern=stalled tests/remote-dart-transport.test.mjs` 两种停滞 discovery/anchor handshake 实验失败（都需要 20s 合成子进程硬超时，未接触真实程序）。独立 isolate kill 实验也失败（peer 约 1.6s 延后、与进程退出同时才关），已撤回该实验，恢复七项均通过的更简单基线。默认 suite 明确跳过两项已知阻断，不能称全绿无阻断；严格重现用例不删除、不将断言放宽。原始二维码/文本解析在 Map 前还需限长和重复 JSON key 防护。**未接入 AxisApi、正式客户端、iOS真机、真实 listener/凭据。**
- 接下来优先做真正可取消的原生 Apple `URLSession` 临时会话/Task.cancel+invalidateAndCancel + 精确 trust challenge（DER pin、明确 IPv4 SAN、SSL IP policy、私有 anchor、期限、不接受全局 CA 替代、禁止 redirect/代理/明文）并以临时合成 TLS 对端验证连接卡住也及时关闭且无敏感 HTTP；如 Apple API 无法满足某一门槛，停在隔离状态并评估 NWConnection 明确取消/直连，而不是宽松 certificate callback 或把测试变绿。先 macOS实际原生 fixture、iOS simulator编译及独立可信通道 test，再加入 Keychain、outbox、真实配对UI和设备信任。用户无需现在手机配合。
