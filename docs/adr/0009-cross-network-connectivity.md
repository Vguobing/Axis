# ADR 0009 · 异网手机连接是正式产品的必验能力

日期：2026-12-30。状态：产品要求已确认，传输架构提案，尚未实现或部署。

## 决策背景

用户明确提出：手机外出使用蜂窝网络、Mac 使用另一网络、两端 VPN 状态不同，也应能安全连接，不要求同一 Wi-Fi、不要求用户维持同一个 VPN。物理手机已验证扫码能打开并识别，但配对尚未成功。当前 ADR 0008 的 RFC1918 私网 TLS 是局部诊断通道，不是异地产品方案；本 ADR 修订 ADR 0004 的网络选择建议，不废弃已验证的身份、日志、撤销、审批及错误恢复契约。

## 推荐架构（待合成验证及独立安全复审）

```mermaid
flowchart LR
    M["Mac 独立主机 / SQLite 权威日志"] -->|"主动出站 TLS 443 控制/数据隧道"| R["受信配置的公网中继 / 仅转发密文字节"]
    P["iPhone / 蜂窝或其他 Wi-Fi"] -->|"HTTPS 443，经中继路由"| R
    P -. "逻辑连接：内层 TLS，仅两端解密" .-> M
```

- Mac 主动向中继建立经认证的出站隧道，避免路由器端口映射、公网入站监听或全局 VPN 依赖。中继按随机稳定主机路由标识转发受限连接至 Mac 专用 loopback HTTPS bridge，不能代理管理接口、任意 TCP、文件系统或命令。中继本身仍需可达公网；电脑关机/休眠或 VPN 完全阻断出站时显示离线，绝不承诺无互联网远程控制。
- 采用标准内层 TLS 端到端认证加密及精确证书 pin，而不是新造加密算法。中继看不到明文消息、审批、设备 bearer 或管理员凭据；可能看到路由标识、流量时间与大小，必须制定最少日志、限制及保留政策。外层主机注册使用独立短期凭据/双向认证，不能以路由 ID 代替权限。
- 保持现有 LAN v1 精确 RFC1918 parser 与证书 pin；异网新增明确版本的协议和独立批准的中继域名规则（稳定 host ID / DNS SAN / 内层 cert pin / runtime / journal / actor），不扩大旧方案的地址范围。一次性邀请显式授予，手机安全存储，旧 device/outbox 不自动迁移/删除；相同稳定身份且仅网络 IP 改变可恢复，身份/域名/证书变化需明确重新确认。
- 真实数据及审批仍只有 Mac journal 权威。中继不持业务状态、不缓存或重发 mutation；世代隔离、限流、连接/帧/缓冲上限、超时与断线均 fail closed。撤销以 store 授权即时生效；结果未知先按原键查证，不自动重发或降级明文。
- LAN 继续作为用户主动选择的本地诊断/可选直连通道，不以 LAN 结果证明异地能力。

## 纵向交付和硬验收

1. 离线三进程合成测试（host / relay / mobile），使用临时证书与假项目，Mac 主动出站，受限中继不解密。验证伪造 host、 wrong pin/SAN、错误 journal、恶意中继/重放、非授权管理路径、限额、滞留连接均失败。
2. 复用原审批/日志：A拒绝=0、B批准=1，断线、重复、竞争、主机重启、中继重启、撤销、未知提交原键查证；同一会话序号无重复、无自动重放。先完成纯合成接口/客户端错误 UX，再考虑实际部署。
3. 正式中继域名、运营方、费用、日志/隐私与证书生命周期分别明确授权后才部署；不私自开公网端口、安装 VPN、购买服务或传输真实资料。
4. 实体 iPhone 关闭 Wi-Fi 使用蜂窝，与 Mac 有线/不同 Wi-Fi；轮流改变双方 VPN 状态（用户主动选择），切换 Wi-Fi/蜂窝、主机休眠/离线/恢复、撤销、历史增量、双向演练和审批。独立确认 Mac 无公网 inbound 暴露，TLS 端到端且中继不能读取正文。如果网络策略阻断服务，准确报告原因及未知状态。真实验收成功才称跨网可用；不涉及真实 AI、用户额度。

## 参考与迁移

Orca 本地 MIT 源码 revision 392dfc48：relay-e2ee-link（外层 relay credential 与内层 pinned identity 区分）、paired-e2ee-v2-physical-channel（有界物理通道）、relay-contract protocol-limits（握手/连接/idle/邀请上限）、pairing-ticket-exchange（配对交接）。借鉴边界，不复制整套 TypeScript/React Native/云服务或假定相同基础设施。实现前核实具体源码版本、许可和安全性并留归属。现有 Node/SQLite 与 Flutter 保留。

本 ADR 只是技术选择提案，不表示代码、联网服务或异网实机测试已完成。

## 2026-12-30 11:09：离线技术证明 v0（非生产实现）

独立 `services/relay/local_splice.mjs` + `tests/relay_local_splice.test.mjs`。执行 `node --test tests/relay_local_splice.test.mjs`，5/5 通过（独立 Agent 与负责人分别运行）。三方角色当前同一 Node 测试进程内，以 ephemeral 回环 socket/TLS 分离（**不是三独立进程或真实异网**）：模拟 Mac 通过外层固定证书 TLS 出站注册并逐流附着，模拟手机向 relay 发明确局部路由 selector 后打开内层标准 TLS 与精确 host pin；relay 仅 splice 密文字节，测试内层收发合成正文、relay 观察字节不含原正文或回执。错 host ID、外层凭据、内层 pin/证书、异 host 抢占有效票据、重复票据、容量/待连接期限、控制连接中断均拒绝或关闭。

复盘限制：显式 selector 与两个本地端口不是生产 DNS/SNI/443，合成 secret 预置不是真实账号和证书管理；仅回环 TLS、单进程内存路由（不能证明隔离进程无法访问 host key），未验证真实代理/VPN/NAT、限流/并发所有边缘、长连接保活、跨进程故障、真实 journal 请求幂等或 Flutter/iOS 原生接入。绝不把测试捕获密文字节的 hook 接入真实日志；实际中继必须隔离密钥进程、限制握手/流速/缓存与托管元数据。下一步：独立进程验证、路由协议/身份与 key rotation 显式契约、真实 journal 与审批的失联回归；真实部署/域名/成本另行决定。

### 11:16 隔离进程技术证明

新增 tests/relay_process_fixture.mjs、tests/relay_process_isolation.test.mjs，原先单进程5项加跨进程5项，根独立合计10/10 PASS。独立子进程分别接收仅自身需要的合成证书/密钥（临时生成文件在子进程启动前清理）：relay 外层 TLS 私钥和路由凭据，host 内层 TLS 私钥及外层公开信任，phone 内层公开证书/pin；合成正文在 phone 进程内部生成，仅交换 SHA256 摘要与验证结果、计数，不向 relay 或测试 IPC 输出正文。测试错 route/secret/内层 CA/pin、kill relay 或 host 后断开且不重连、不重放、明确重新注册不恢复旧动作，真实接收但丢回执后旧手机不自动重试。只是信任进程边界，并非对同 OS 用户恶意进程隔离或真实公网/443/SNI/Flutter/SQLite exactly-once 认证；relay restart 使用新的临时端口，same-port fault 尚待测。
