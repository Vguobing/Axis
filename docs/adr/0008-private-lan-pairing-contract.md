# ADR 0008 · 最小真实手机连接：私有 LAN + 固定证书身份

日期：2026-12-29；状态：M3a 合成协议已验证，**还没有可供真实手机连接的监听器**。与 ADR 0004/0007 一致收窄首个安全闭环，而不是引入公网、云端中继或真实模型。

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
