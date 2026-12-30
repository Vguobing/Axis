# 独立异网 scope v1 · 仅纯协议候选（不启用）

当前产品 V1 LAN 仍按已验证私网 IP / TLS pin / journal / actor 运行。新异网协议没有进入现有 listener、iOS scope parser、UI、Keychain 或用户数据库。本阶段不创建 DNS、证书、公网服务，也没有真实手机连接。真实网络、托管费用及运营者另行批准。

## 可信配置与路由

配置 `routeDomain`, `controlHost`, `outerTlsFingerprint` 只能来自未来本机和客户端的受信配置/签名发行，不接受二维码或普通请求自行改写。两个 DNS 名必须为独立命名空间：`controlHost` 不等于 routeDomain，也不处于其子域中。只允许小写 ASCII canonical DNS label，不使用 IP、wildcard、Unicode/IDNA、尾点、local/localhost/onion。示例全为预留 `.example`，不向网络解析。

scope exact `{v:1,routeId,endpoint,innerTlsFingerprint,runtimeId,journalId}`。routeId 为 128-bit 随机非零小写 hex，不是令牌、不授予访问权；endpoint 必须逐字为 `https://<routeId>.<trusted routeDomain>:443`，显式 443，不接受别名、通配、明文、userinfo、query、fragment、额外路径、URI 编码或缺省端口拼写。内层 leaf SHA256 pin 与外层控制 TLS pin 必须不同；`expectedWANInnerDNS` 导出唯一期望 DNS SAN。独立 Swift 候选现已在临时合成证书上验证 DER SAN/有效期/leaf pin 和私有 SecTrust；**未接实际 TLS 对端或生产证书管理**。内层证书由 Mac 所有，私钥不可交中继。

外层控制同样固定 `https://<trusted controlHost>:443`。下一步考虑 bounded ClientHello/SNI 直通：phone 用标准 TLS 到唯一 route DNS，relay 转发密文字节；host 先经独立 TLS 注册再附着专属 Mac loopback HTTPS bridge。relay 可观察 route/时间/大小，不能据此取得业务权限。不是以 route 字符串代替授权；DNS IP 变化不是身份变化，route/域名/inner certificate pin 变化必须显式重新确认。

## 两类绝不互换的证明

采用 UTF-8 compact JSON array 固定顺序，无多余字段。数组中字段全部固定 ASCII 或安全整数。这里只定义规范化 bytes，不是签名权限、nonce消费或生产身份验证。

| 证明 | 精确 transcript | 期限与角色 |
|---|---|---|
| 内层安装设备 | `["axis/wan-device-proof/v1",1,routeId,endpoint,innerTlsFingerprint,runtimeId,journalId,actorId,installationFingerprint,intent,nonce,issuedAt,expiresAt]` | `actorId` canonical remote UUID v4，installation fingerprint 和 challenge nonce 64 hex，intent 只能 authenticate/renew，最长60秒；未来持久 P-256 安装私钥签名并在 host 内层原子验签/烧 challenge，核查 actor 未撤销及 grant/generation。 |
| 外层中继注册 | `["axis/wan-relay-registration/v1",1,routeId,controlEndpoint,outerTlsFingerprint,registrationId,nonce,issuedAt,expiresAt]` | 独立 registrationId、nonce 64hex，最长30秒；使用独立 provisioned 32-byte hex key 做 HMAC-SHA256。不会纳入 inner runtime、journal、actor、安装 key fingerprint 或旧 bearer。 |

两类都要求 `issuedAt <= now < expiresAt`、正的安全整数毫秒、严格上限，不因时间过期而回退旧协议。外层 HMAC 是候选纯算法：必须在未来通过安全配置、短期 credential lifetime、单次 nonce、服务器绑定身份、轮换及撤销保证 key 独立；32-byte hex 格式不同于现有 bearer 不等于独立密钥得到证明。Dart HMAC 仅用于纯跨语言向量，不意味着 phone 应获得 host registration key。实际 raw JSON 入口仍须限长、拒重复 key/非法数字拼写、先固定 scope 后再证明，不将 Map parser 当作 wire gate。

当前 V2 registry 一个 actor 只有一条现有 endpoint/pin scope；不能把该 host 的临时 LAN scope、旧 token 或真实 DB 迁移到 WAN。先用 disposable V3 host 新 WAN scope；后续若同 actor 同时允许 LAN+WAN，需独立版本化授权模型及安全审查，保留原 journal/receipt/actor，不能静默改写现有授权。外层重连仅重建连接，未知业务请求用原键查证，绝不重发 mutation。

## 核验与参考

`services/relay/wan_scope_contract.mjs` + `apps/axis_client/lib/wan_scope_contract.dart` 是独立纯 contract；`node --test tests/wan_scope_contract.test.mjs` 通过实际 Dart CLI 与 Node 比较完整 transcript bytes、digest/MAC 及严格拒绝向量。没有使用真实 key、DNS、网络或 TLS；`AxisWANSyntheticScope.swift` 纯 Swift 候选及 `tests/native_wan_scope_contract.test.mjs` 通过 Node/Dart/Swift 同一字节/摘要/HMAC正反向一致性、真实临时自签DER证书正/反验收（exact唯一 DNS SAN、拒 CN fallback、wildcard、重复或额外 SAN、IP/URI、错误大小写、pin、有效期、CA、缺或不匹配 EKU、截断 DER）。严格 DER仅允许证书唯一 DNS SAN、显式 CA:false 和单一 serverAuth EKU，随后用独立 SecTrust SSL DNS policy/pinned leaf anchor/no network fetch，不更改系统信任。实际 iPhoneOS arm64 SDK typecheck 通过；该文件尚未注册 Runner target，非 iPhone runtime 或网络证明。native channel、真实 endpoint/cert 签发/轮换、TLS handshake、信任取消与实际部署仍为独立门。

仅设计参考：本机 Orca 源码 `stablyai/orca` revision `392dfc48ba07cee8aadec3bd084bc99389529d92`，MIT（Copyright 2026 Lovecast Inc.），核对根 LICENSE。`src/shared/remote-runtime/relay/client/relay-e2ee-link.ts` 内外层凭据分离；`paired-e2ee-v2-physical-channel.ts` 有界队列与状态；`cloud/packages/relay-contract/src/protocol-limits.ts` admission/TTL/heartbeat；`cloud/apps/relay-edge/src/splice-relay.ts` slot隔离。未复制源代码、品牌或服务地址、凭据。Orca 自身 WebSocket/E2EE、Cloudflare Durable Object/Postgres/JWT 等依赖与 Axis 标准 TLS/SQLite/Flutter 不兼容整体移植；其 pairing-ticket 失败回退旧 code 也不符合 Axis 失败关闭。故仅借鉴边界，不复用其云服务，不承诺同等实际网络能力。

## TLS ClientHello SNI 路由前置候选（不接监听）

`services/relay/wan_client_hello_route.mjs` 只接已拥有的 TCP 字节，使用可信 policy 及预配置 routeId set（最多 1024），不创建 socket、不终止 TLS、不返回证书、不解密，亦不读取/记录任何业务数据或凭据。32KiB 原始 prelude、24KiB ClientHello body、16KiB 单 TLS record、最多16个 record，两个固定有界缓冲区，支持 TCP/TLS record 分片。期限默认 1.5s、最大3s，单调时钟且回退失败关闭；未来 ingress 必须设置真正 socket 超时并在期限到期关闭，纯 parser 自身没有 timer 或网络副作用。

只接受首个 TLS ClientHello（TLS 1.2 legacy version 0x0303，兼容首 record 0x0301/0x0303；supported_versions 如存在仅 TLS1.2/1.3 和 GREASE），严格长度、null compression、唯一 extension；只接受唯一 server_name extension、唯一 ASCII DNS host_name 精确 `routeId.trustedDomain`，拒绝未知 route、别名/大小写/通配/额外 SNI、ECH/旧 ESNI codepoint 和 early_data。未经完整验证拒绝或等待；超量、超时、错误及读取中断应由上层关闭。完成 record 不接其他 handshake message；如果同一 TCP chunk 已含后续字节，保留但不解释。成功只返回 `{state:'route',routeId}` **路由提示，不是身份或授权**，随后一次 `takeReplay()` 取完全原始 bytes（包含已接收的后续字节）；重复提取、进一步调用 parser 或超期失败关闭。实际 SNI name 是公开路由 metadata，不能把随机 routeId 当 bearer 或加密。

`node --test tests/wan_client_hello_route.test.mjs` 通过实际 Node TLS1.2/1.3 client 对纯临时 literal127 TCP dummy 生成的 ClientHello（无 DNS lookup、无证书、无服务端握手），逐字节 TCP 分片、跨5个TLS record 分片、精确重放、恶意 SNI/ECH/early-data/版本/长度/记录/期限等负例。**没有实际 TLS passthrough、relay 控制注册、host 附着、网络部署或手机连接。** 下一步才在合成 ingress 接 per-source/global admission、route registration 高信任/撤销、独立 TLS 外层 host control、精确缓冲转发背压、真实连接关闭；内部 TLS 证书/SAN/pin、journal/actor/bearer 授权须由各自端点继续证明。拒绝 ECH/early-data 是本候选明确兼容性边界，未来真实系统应检测不支持并清楚失败；不能绕过浏览/系统网络策略。

## 两层真实 TLS 密文直通的回环夹具（未部署）

`tests/wan_passthrough_fixture.mjs` 与 `tests/wan_passthrough.test.mjs` 是**仅测试**的两类 literal127 临时 listener：外层 control/data TLS（独立 control DNS SAN/leaf pin、短期 HMAC 注册、唯一 nonce/registration/generation、最多15秒 lease）；内层为 TCP SNI ingress，使用已验 parser 精确一次重放，随后受限 byte pump。注册/attach 证据只含固定合成元数据，attach 独立 fixture HMAC domain、票据与当前 active control/expiry 强绑定、先烧票据再写 ACK/密文，丢失或断线不重放。原始内层 TLS leaf/key 只提供给 synthetic host component，不提供给 relay；phone 通过 **literal127 + explicit servername** 使用标准 TLS 和独立私有 leaf pin，与 host 的临时证书协商，只有 host 读取固定合成请求并返回固定合成响应。relay 只记录限定计数/固定 marker 是否出现，不输出原始包；测试无 marker 匹配是具体观测，不是所有流量永久无泄漏的承诺。组件处于同一测试进程，不能据此证明 OS 级密钥隔离。

夹具只允许可信预配置少量 route，2条/route、4条全局，最多16 socket；握手/预读/附着/流/lease有期，双向1MiB per stream、背压逐块当期 scope 复验，注销关闭本控制下 pending/active socket，其他 route仍能使用未占容量。真实公平性/多来源/IP轮换、大量并发、持久/多进程部署、生产 credential/OAuth/renew/grant、DNS、SNI共享443控制/phone demux、真实系统信任与 iOS 客户端均未验证。当前 outer control 与 ingress 使用两个独立回环随机端口，非公网443实现。真实服务器进程须另行安全审查、可信配置与费用/运营批准。

实际独立测试：真实 inner TLS 请求/响应一轮、错误内层信任/pin及未知 route 无业务请求；显式注册新连接后新请求，旧请求不自动重放；错误注册/同route重复/已用 nonce/错误 attach/其他route抢票/已用或已过期票据拒绝、route capacity/另一route保留容量、control关闭与lease过期清理、不自动注册。未读取现有用户凭据/模型/设备，也未改动实际 production LAN 或 WAN route。

## 可复用模块与三独立进程合成证明（仍默认关闭）

已从上述回环 fixture 提取 `services/relay/wan_relay_ingress.mjs`、`services/host/wan_outbound_service.mjs`、`services/relay/wan_outer_protocol.mjs`。两个服务构造无 I/O，无 CLI、普通 startup 引用或公网激活，仅 explicit `fixture-loopback-v1` / `fixtureOnly` 才可在127随机端口启动，其他 profile 拒绝。host 只接受自己拥有的已监听 `tls.Server` bridge object，重验 literal127 + 固定真实 port/当前control，非 caller-supplied任意 URI/target。外层使用精确独立 DNS SAN、leaf pin、CA:false、serverAuth，短期 HMAC 注册/一次attach。控制 heartbeat 在当前 generation/随机 challenge/expiry/外层pin/route/registrationId 上另域 HMAC，最多一项等待，超期/错回复/关闭清除原control和全部pending/active stream。这里200ms/500ms heartbeat、≤15秒 lease是**合成测试参数**，不是可部署 SLA；lease 另有单调期限与真实 timer，拒不回应即结束。结束不自动注册、不重连、不重新派发旧业务，关闭等待已知连接/attach。动态生产配置/长期密钥轮换/新 scope 迁移仍未提供。

`tests/wan_passthrough_process_fixture.mjs` / `tests/wan_passthrough_process.test.mjs` 用实际不同 Node 子进程（relay、host、phone），临时证书生成文件在启动前删除，各子进程仅从自己的 stdin 获取其角色的合成配置（relay：outer TLS key/registration key；host：outer public trust/registration key、inner TLS key和随机合成设备token；phone：inner public cert/pin及随机合成设备token），环境白名单不继承其他凭据。relay 不获得 inner key/设备token，host 不获得 outer private key，phone 不获得 registration key。固定合成端点在内层校验token；只有host看到并计数业务请求，relay只输出固定计数/合成marker匹配布尔，不输出明文/原始流/秘密。此为实际进程间 secret distribution 证据，但同OS用户并非强进程沙盒，不能声称恶意同UID进程不可读取。

测试实际 heartbeat≥3、空闲超过2秒仍在线、错误注册/内层token/pin拒绝、旧host进程关闭后清流；host实际收到一次合成业务但故意不返回，进程结束导致phone失败，relay无重发；下一显式新host初始化0次，用户模拟新请求1次。拒不回应heartbeat注销，原有同进程容量/票据/replay测试保留，并有默认关闭/公网profile硬拒和启动-关闭竞态回归。三进程仍全为同机literal127，无真实DNS、公网443共端口复用、生产主机journal、真实手机或费用。正式运营前须独立审查部署架构、长时heartbeat/重连及续期、真实公网来源公平/配额/异常、tenant metadata政策、设备权限和生产生命周期。

## 单入口端口 SNI 分流（回环证明，不是实际443）

独立 `services/relay/wan_one_port_ingress.mjs` 仍默认无 I/O、仅显式 `fixture-loopback-v1`，由自己创建并持有前述 outer TLS + inner route 两个独立私有 backend，不接收用户参数指定任意 backend 地址。front 只在 literal127 的随机端口绑定，实际三进程 host control/attach 与 phone inner TLS 都连接这个**同一端口**，各自发不同可信 DNS SNI，保持各自证书 pin 和 TLS 终点。纯 classifier `createWANIngressHelloClassifier` 仅 exact 配置 controlHost 或已知 route DNS 两种提示；旧 `createWANClientHelloRouteParser` 仍 route-only，拒绝 controlHost。原样字节只取一次，两个后端继续原来的 TLS、SNI、注册/attach HMAC、route/scope/内层设备token 验证；control SNI 不授予任何登记或管理权，route SNI 不授予业务权。front 不持有 inner key、不终止 TLS、不读取正文。

front 固定最多16 sockets、分类1秒/通向自己持有 backend 连接750ms/流18秒(测试配置)、双向≤2MiB，逐块背压/当前 scope 检查，启动关闭竞态拒迟到 listener，关闭前置与所有backend。未知/歧义/错误 SNI、ECH/ESNI、early-data、过期、超限均拒。真实多IP admission、公网可达性、实际443绑定/证书轮换/域名配置、长时间流量与稳定性、生产授权/journal 及手机仍未实现或验收。测试不修改系统DNS：literal127 dial + explicit SNI，只模拟稳定DNS路由。

`tests/wan_one_port_ingress.test.mjs` 实际生成 control/inner TLS ClientHello，逐字节分片验证完整重放，旧route-only control拒绝，alias/重复SNI/ECH/early-data/错误版本/迟到重放拒绝。原三进程 `tests/wan_passthrough_process.test.mjs` 的双端口完整场景保留，再运行单端口相同场景：确认 outerPort==ingressPort、各角色独立凭据/证书仍核对、heartbeat/空闲、wrong outer/inner token/pin、请求已到host但无响应时进程中断、显式新 host 不重播，silent heartbeat 和启动/关闭竞态。无公网、真实DNS、运营费用或用户设备。
