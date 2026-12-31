# Axis 异网试用部署路线（未启用）

目标：手机使用蜂窝网络或其他 Wi-Fi 时，安全读取自己 Mac 上同一会话；Mac 不开公网入站端口，不要求同一个局域网，不要求用户安装 VPN。先读后写。本机 V1/V2 LAN 原有功能保持独立。本文件不创建服务、账户、域名、证书、DNS 或费用，不代表已经批准部署。

## 已有证据（df120f6）

| 层 | 已验证 | 未验证 |
|---|---|---|
| scope 与凭据 | Node/Dart transcript 字节一致；Swift 独立 DER DNS SAN/pin 及纯签名输入向量 | Swift 候选未编入 Runner；实际手机 WAN Keychain/认证 |
| 中继路由 | 回环真实 TLS ClientHello/SNI；单端口前置、两层 TLS、三独立 Node 进程、不同角色凭据、心跳、清流、拒重放 | 真正公网 DNS/443、长时间/多源并发、公网证书及轮换 |
| 主机 | 真实临时 Node 出站到回环中继、拥有 loopback TLS bridge | 正常桌面启动、候选真实 journal 只读桥、重连和睡眠 |
| 手机 | 原有 LAN 连接曾验证，不等于 WAN；iOS Swift WAN contract 合成证书验证 | 蜂窝/外网实机、签名发行配置、原生 WAN URLSession、授权恢复 |
| 运营 | 尚无 | 域名/服务运营者、配额与成本、告警、发布审查 |

证据文件：`docs/WAN-SCOPE-V1.md`；`tests/wan_scope_contract.test.mjs`、`tests/native_wan_scope_contract.test.mjs`、`tests/wan_client_hello_route.test.mjs`、`tests/wan_one_port_ingress.test.mjs`、`tests/wan_passthrough_process.test.mjs`。当前 `wan_outer_protocol.pinned()` 固定 127.0.0.1 随机端口，三个 service 仅接受 fixture-loopback-v1；15s lease、5s stream、1MiB、16 sockets，64 nonce 的试验上限不得用于公网。V2 bridge history/snapshot 仍是旧 demo 权限，不能当实际项目 ACL。

## 19:33 更新：合成只读桥纵切已通过

`wan_readonly_candidate_bridge.mjs` 与 `wan_readonly_candidate_bridge.test.mjs` 已新增，专责及独立复验均 2/2 PASS。真实临时回环贯通单入口 relay/outbound 与内层 TLS，state/history 读同一固定合成 journal，P-256 安装签名、绑定目标及 nonce 原子消耗、撤销与拒绝测试通过。数据与权限为合成，bridge 不接真实用户 DB。临时账本不延续授权，同 UID 竞争不能宣称已防御；已知 actor 元数据可以占用有限挑战槽，生产必须增加认证或无状态挑战与公网限流。尚未启用 WAN 原生 transport、公网服务或手机真实验收。

## 最短用户路径

1. 运营者先选择受信配置：独立 control DNS、route 子域命名空间，明确运营成本；发行签名配置固定域名、外层证书 pin，二维码不能改写配置。
2. Mac 选择“允许异网访问”，主动拨出外层 TLS 到 controlHost:443；注册凭据独立，绑定 route/registration/generation，不公开 Mac 入站端口。relay 对 route DNS 的 SNI 只做密文字节直通，绝不持有内层私钥或业务凭据。
3. 预先可信配对且明确同意后，手机用蜂窝或其他 Wi-Fi 连接 routeId.routeDomain:443。内层 TLS 验证 exact DNS SAN、leaf pin、时间、用途；新 V3 actor/P-256 安装设备身份、runtime/journal、明确 session ACL、一次 nonce。旧 LAN bearer 与旧二维码不得升级为 WAN 授权。
4. 手机从该 session 读取状态/历史；关闭再打开，核验激活的 journal、actor 和设备身份后才恢复。撤销时主机原子禁用 actor 和未消费 nonce，切断现有连接；中继独立注销 route credential。手机网络中断时只重建连接、只读补页，禁止重复提交旧业务。
5. Mac 断电、离线、睡眠并无已验证远程唤醒能力，明确显示离线；主机恢复在线后退避重连和重新验证身份/journal。iOS 切后台可能挂起，回前台重建连接，不靠无限后台运行。

## 最小下一纵切与责任

- 新 V3 独立 scope-bound read-only bridge/ledger：新建隔离 profile，只允许授权 session state/history，校验 native P-256 transcript，nonce 原子消耗、过期/撤销即拒绝；先真实临时 TLS 回环，不打开用户 DB。合成 authority 必须明确标注，不能包装成真实本机模型/项目。若需真实候选 journal，接其 owner-bound read-only handle 并另行验证 ACL 和 scope。
- 新 iOS V3 原生 transport：复用审查后的 `AxisWANSyntheticScope.swift` contract，`AxisPinnedRemoteTransport.swift` 原 LAN IP 规则不宽化；独立 DNS SAN、pin 验证、Keychain 设备证明，Dart/Channel 明确区分 LAN/WAN。
- 外层 `services/host/wan_outbound_service.mjs` 及 `services/relay/wan_{outer_protocol,relay_ingress,one_port_ingress}.mjs`：保留 fixture 原有硬拒；另建审查通过的独立生产 profile、凭据 provision/renew/revoke/轮换、重连接退避、有限 nonce 缓存和每 route/IP 配额、长期稳定。
- 产品设置与运维：只显示已证实的连接状态、设备全名、断开/撤销；日志仅汇总状态/错误码/转发字节，不保存内层内容或凭据，不保留 fixture 的 marker 嗅探。

### V3 回环只读纵切完成后的证据边界

`services/host/wan_readonly_candidate_bridge.mjs`（独立临时 profile）与 `tests/wan_readonly_candidate_bridge.test.mjs` 连接现有单入口 relay/outbound，实际 HTTPS 往返。内部创建独立 synthetic candidate journal，仅固定两条合成消息、不调用模型；state 与 history 核对同一 journal/session。新 actor 与 P256 安装 key 验证、exact raw route/path 和身份 header、nonce SQLite 原子消费、错 proof/path/身份、重放、过期、注销、失联不重发均验证。仅本机回环，生产服务、手机和用户数据库不接入。

Nonce ledger 位于自建 0700 临时目录；0600 文件 O_EXCL/O_NOFOLLOW 创建、检查 owner/dev/inode/链接数及事务前后身份。仍不证明同 UID 恶意进程、SQLite 文件/路径替换的无竞态隔离；生命周期结束销毁，不提供跨重启授权续存。已知身份元数据的调用者可能耗尽短期挑战配额，同目标复用 pending nonce 但不等于强公网防滥用；正式需 stateless challenge 或已认证请求/运营限流。现阶段不作为真实候选授权。

## 公网前必须确认的负责人事项

- 域名及 DNS 控制方；relay 公网服务运营者、地域、IPv4/IPv6 可达性；不部署未经明确批准的服务。
- 控制 DNS TLS SAN/可信链和 pin 轮换；内层每 route exact DNS SAN 和独立私钥，可信配对与端到端证书更新；不使用全局 ATS 绕过、信任任意自签名证书或暴露 Mac 入站。
- Relay 支持 TCP SNI passthrough；为这一命名空间避免发布 ECH 配置并在真实客户端验证。ECH/GREASE、网络代理、TLS 检查、DNS 劫持均可能导致失败，不承诺所有网络必达。
- 费用预算：实例、域名、DNS、TLS 管理、监控、备份、relay 总出站 GB（双方方向转发均产生出站）；设置月流量/费用硬限、告警、超限明确停用，不隐藏账单、不无限自动续费。尚未选服务，不估价格。
- 真实设备验收：手机蜂窝和独立 Wi-Fi、Mac 无公开入站监听、合法授权读取同一 session/journal；错 route/pin/actor/nonce/跨 session/撤销即拒；断主机、睡眠/唤醒、后台/前台、换网络恢复安全且不会自动重复业务。先只读，之后才允许审查业务写入。

## 参考（官方）

- [RFC 9849 — TLS Encrypted Client Hello](https://www.rfc-editor.org/rfc/rfc9849.html)：可隐藏 SNI，SNI 路由不可盲目假定可用。
- [Apple — Performing manual server trust authentication](https://developer.apple.com/documentation/Foundation/performing-manual-server-trust-authentication)：URLSession 自定义 server trust 验证仍需考虑 ATS。
- [Apple — About the background execution sequence](https://developer.apple.com/documentation/UIKit/about-the-background-execution-sequence)：app 可被系统 suspend，不能保证后台常驻。

部署决策、真实签名/网络/费用、手机实测未批准或未完成时，保持 WAN 默认关闭。
