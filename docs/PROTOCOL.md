# 本地 HTTP 协议 v1

Base: http://127.0.0.1:8788（仅本机），JSON / UTF-8。不得通过未授权代理、公网反代或故障时切换到其它网络。所有 POST Content-Type: application/json。非 health/pair 请求需要 Authorization: Bearer <token>。此文档不保存真实令牌。

| 方法 / 路径 | 权限 | 输入 | 返回 |
|---|---|---|---|
| GET /api/health | 无 | 无 | ok, protocol=1, mode=local-demo-marker |
| GET /api/state | admin/approver | 无 | device,sessions,actions,events,sequence,serverTime |
| POST /api/demo | admin | {} | sessionId, actions（只造无害 A/B 请求） |
| POST /api/pair-codes | admin | {} | one-time code, expiresAt |
| POST /api/pair | code | code,name | device, token（只此一次） |
| GET /api/devices | admin | 无 | devices（无 token hash） |
| POST /api/devices/:id/revoke | admin | {} | device |
| POST /api/actions/:id/decisions | admin/approver | decisionId, revision, digest, choice | action, effectCount, replayed |

action 包含 id,sessionId,kind,title,description,revision,digest,status,createdAt,decidedAt,decidedBy。state 的动作另含 effectCount。时间为 epoch 毫秒；events 有严格递增 seq，界面显示最多近期30条，API最近200条。DB保留历史；分页与增量同步后续开发。摘要为服务端对动作 id/session/kind/title/description/revision 的 UTF-8 JSON 数组算 SHA-256 hex。客户端提交显示时得到的摘要和 revision，不能重新算新动作替代。

## 失败处理
401 未授权、设备到期/撤销、配对码错误；403 角色不允许、非指定 Host/浏览器来源；400 无效字段；409 版本/摘要过期、同键冲突或已经决定；415 非 JSON；413 请求过大；500 状态未知。错误包含 error/message。断网、超时、5xx 不代表未执行：先同步，若确需重试仅同一身份+原 action ID+原 revision/hash+原决定+原 key；严禁换个 key 重放真实动作。GET state 为本机当前快照。M1 effect 不是外部执行，不误称真正运行了命令。

## 兼容
协议版本不一致，客户端拒绝连接。平台扩展、修改状态机或 schema 需新增 ADR、迁移和回归测试。需要真实远端连接时设计 TLS/可信隧道与安全存储，不放宽当前 loopback 限制来代替正确实现。

## M2-demo 新增接口（保持 v1 health 与旧审批路由兼容）
/api/health 新增 capabilities:["workbench-v1"]。/api/state 可选查询 sessionId（由服务端选择有效演练会话，否则返回最近会话）；返回 workbench 对象：mode=scripted-demo, modelCalls=0, projects, sessions, selectedSessionId, messages, actions。messages 只返回所选会话近100条并按顺序排序；sessions 包含 projectId, updatedAt, messageCount, pendingCount。actions 只返回所选会话对应审批。原 state.actions / sessions 继续提供开发实验所需的快照。

| 方法 / 路径 | 权限 | JSON（requestId 稳定键） | 返回 |
|---|---|---|---|
| POST /api/projects | admin | requestId,name | projectId,replayed |
| POST /api/projects/:id/sessions | admin | requestId,title | sessionId,replayed |
| POST /api/sessions/:id/messages | admin/approver | requestId,body | sessionId,messageId,replyId,replayed |
| POST /api/sessions/:id/demo-approval | admin | requestId | sessionId,actionId,replayed |

body 最多2000字符，允许正常换行、不允许空消息或非文本类型。项目和标题仅普通名称/虚拟标签；不创建真实目录。requestId 16–128字符（英数、下划线、连字符），重复请求的主体/目标/类型/内容摘要必须一致，冲突409。同一请求以事务追加用户文字与固定助手回执；审批使用原 /api/actions/:id/decisions，终态写系统消息。同 key 重发不重复。未知时先刷新，重试原请求，禁止自动换 key。设备撤销/到期依然401。


## M2.3a 本地管理能力（可选 capability host-proof-v1）
只有由 start() 独立锁定运行库并通过启动的主机公布该能力；现有隔离 createServer fixture / 旧版不假装拥有它。公开健康不作为身份依据。GET /api/host/identity?challenge=<64 hex> 无 bearer，返回 runtimeId、instanceId、port、nonce、proof；HMAC-SHA256(admin-token, `axis/runtime-identity/v1`) 为 runtimeId；proof 使用 `axis/host-proof/v1`、runtimeId、instanceId、port、nonce 以换行连接。校验必须恒时比较，挑战每次重新随机，不把 admin token传给尚未验证主机。POST /api/host/stop application/json 仅本机管理签名，字段 runtimeId、instanceId、port、nonce、proof，HMAC 域 `axis/host-stop/v1` 使用同样固定顺序。不同实例/签名/旧请求拒绝，合法停止只关闭该实例并释放 OS 锁；响应丢失按未知处理。CLI管理器不发送 bearer，不发系统进程信号。用户授权的 admin 客户端先校验并每个请求再复核；仍为回环协议，证明与后续 bearer 之间并非完整 TLS 身份绑定，不能在 M3 直接开放到局域网。

## M2.3b-1 请求回执查询（`request-recovery-v1`）

`POST /api/recovery/lookup` 为认证后的**只读**查询（POST 避免 opaque key/digest 在 URL 日志出现，不会新增事件、消息、动作或效果）。

- workbench：`{type:"workspace",requestId,kind,target,digest}`，kind 为 project/session/message/demo_approval；project target 为空，其他是原项目/会话 ID；digest 为服务端规范化的 payload 的 `SHA256(UTF8(JSON.stringify(payload)))`；demo_approval payload 固定 `demo_marker`。
- decision：`{type:"decision",decisionId,actionId,revision,digest,choice}`。
- 身份由当前认证的 actor 决定；不接受客户端 actor 字段。外人 ID 或无记录均为 `{state:"not_recorded"}`，不能证明晚到请求必未提交，也不是许可生成新 key。本人绑定不符为 `{state:"conflict"}`，不能改绑定或盲重试。精确匹配返回 `{state:"committed",result:{…}}`，仅根据事务中已保存的原始结果。
- 真实收到确切回执后，不再发送该变更；即使随后同步失败，仍需明确显示提交已确认而非未知。第一尝试已知拒绝允许改正，若先前结果未知，后一次拒绝不消除先前不确定性。
- 审批回执与 SQLite 终态/执行次数核对；旧快照仍显示待审批不能重新打开反向按钮。后台查询也必须保证同一连接、代次和会话；不自动发送操作。当前仅模拟数据库操作，真实引擎须有独立 claim/receipt/unknown 规则。

## M2.3b-2 日志身份与 outbox
- 正常 managed host health 声明 `journal-proof-v1`；原挑战响应额外 `journalId`（64hex）与 `journalProof`（HMAC SHA256，域和顺序见 ADR0007），旧字段与 stop 协议不变。可信客户端每次验证已固定的 runtime/journal；在 authenticated 业务请求上携带 `X-Axis-Journal-Id`，不匹配在业务读写前响应 409 `journal_mismatch`。旧客户端不带头仍演练兼容，禁止宣称其持久恢复能力。
- 前端私有 outbox 仅保存固定 schema v1：runtimeId/journalId/actorId(kind scope)/kind/target/digest/requestId/createdAt；decision 另 revision/choice。持久写入后才发；重启只查凭据验证后的原 scope，缺记录不自动发。UI 恢复面板在已查证 not_recorded、目标可核实且用户主动确认原内容/原决定后才同键重试。

## M3a–M3c 私有 HTTPS 远端角色合约（隔离验证，未开放生产端点）
- 远端邀请 v1 `{v,endpoint,tlsFingerprint,runtimeId,journalId,code,expiresAt}`，仅可信本机管理员可从 bridge 的本地 `issueInvitation(adminBearer)` 创建，256位随机码、5分钟有效、严格 HTTPS 私有 IPv4；短期 code 只保留哈希，单次消费，配对 `POST /api/remote/pair` `{invitation,name}`（只在可信 TLS 上）。先查公开 `GET /api/remote/identity` 核对 pin/runtime/journal，禁止明文/重定向/代理，秘密只在每条证书校验通过的连接发送。bridge 目前仅临时 fixture 未与正式 host 绑定。
- `POST /api/remote/pair` 成功 201 `{device,token}`；`device.id=remote-<canonical lowercase UUID>`、role=approver，令牌 24h，SQLite 仅 token hash；`axis_metadata['remote_scope:'+device.id] = SHA256(JSON.stringify(['axis/remote-device-scope/v1',runtimeId,journalId,tlsFingerprint,endpoint]))` 与设备发行同事务。旧 `/api/pair` UUID 和 token 不能远端使用，remote token 也不可走正常本机 HTTP。严格 tuple 不匹配、缺/损 scope、失效/撤销、重放拒绝；失去发行响应或插入失败会烧掉邀请，不自动重发/再注册（用户显式重置/撤销）。
- 远端只允许 GET `/api/health`, `/api/remote/identity`, `/api/state`（可选严格 sessionId）、POST `/api/remote/pair`, `/api/sessions/{id}/messages`, `/api/actions/{id}/decisions`, `/api/recovery/lookup`。公开 health、identity 和 remote pair 请求不带 bearer；state 和业务/回执要求 remote approver bearer 与精确 `X-Axis-Journal-Id`。主机停止、设备管理、管理员、旧配对、创建项目/审批禁止。body/response 有界，已知拒绝保留精确业务 HTTP 状态，未知错误500，拒绝在提交之前判定；恢复沿用同一 actor/key/目标/摘要和 SQLite终态，不盲目重发。正式 throttle/证书与接口生命周期、真实客户端存储/配对和手机验收见 ADR0008，不意味现有 app 可远端连接。

### 当前生产远端传输选择与取消验收（2026-12-30 独立复核）
- 当前 iPhone 入口是 `RemoteAxisHome` → `RemoteSession` → `NativeRemoteWire` → iOS `axis/remote-transport` / `AxisRemoteChannelSession` → `AxisPinnedRemoteTransport.swift`（V1）。V2 独立 enrollment 和 authenticated-read 也复用该 Swift transport，不代表 V2 已正式启用。旧 `remote_transport.dart` / `remote_der.dart` 不在产品远端入口或其依赖图；仅保留合成试验及失败复现。`tests/remote_production_transport_boundary.test.mjs` 在普通 Node 回归中检查 app library 的旧依赖及实际 native 默认链路。
- 当前原生取消复测 `node --test --test-name-pattern='TLS stall' tests/native-remote-transport.test.mjs`：4/4，初始及公开 identity 后新的 TLS 握手各测 deadline/close，真实临时回环对端在 1/3/0/3ms 关闭；测试进程仍存活 1610–1712ms，无敏感 HTTP。执行的是 iOS Swift 源码在 **macOS CLI** 的 URLSession/Security，非 iPhone/iOS runtime。原生每次请求保持既有 exact pin、身份与期限门，关闭摘除旧 handle/epoch，不自动重发；超时仍不能证明已发变更未提交。
- 旧 Dart SecureSocket 的两条默认 SKIP 是真实已知 FD 取消失败，不能标记 PASS，亦不能为测试或生产重新启用它。真实 iPhone最终候选仍须独立验收实际 iOS 超时、关闭/后台取消、断网与恢复、旧 handle/迟到回包无效、原键查证不重送，以及实际信任、本地网络权限与系统网络/代理变化；已有真实 V1 基础连接/A0/B1 不证明所有这些边界。

### M3d-1 隔离 Dart 客户端限制（历史记录）
`remote_transport.dart`/`remote_der.dart` 目前未被正式客户端引用。精确 RemoteScope/RemoteInvitation、public identity、远端 actor+same token 与已确认 state、冻结 payload 的模型与 TLS 白名单经过实际 Mac Dart/Node fixture 验证；错误 pin/SAN/expiry/换证行为 fail closed。但底层停滞 TCP/TLS 的连接取消尚存在可重现缺陷：默认测试两项明确 SKIP，启用 `AXIS_VERIFY_STALLED_TLS=1` 严格重现失败。旧 Dart 路线继续禁止在正式 iOS 远端传输中使用；随后采用独立 Swift transport（见上方当前状态），其真实 iOS验收仍为发行门。见 ADR0008。

### M3d-2 原生 Apple 传输技术门（当时仅隔离证明）
独立 `AxisPinnedRemoteTransport.swift` 在实际 Mac native URLSession fixture 中通过11项真实 TLS、同日志角色/消息/审批、拒绝换证与代理、无重放；四个停滞 TLS 握手取消时对端在1–8ms内实际释放连接且测试进程继续存活。旧 Dart SecureSocket 取消用例保持真实 FAIL/默认 SKIP。该阶段原生 primitive 尚未注册 Flutter bridge/未加入正式 target；其后已接入（见当前状态）。高层仍需强制 identity/actor/token gate、原始请求键及 payload 绑定、安全存储/epoch、真实 iOS运行验收，禁止把本次 Mac 原生技术证明当成 iPhone已连接或允许实际 LAN 监听。

### M3d-3 iOS 原生 wire 与独立会话门（历史阶段，当前见上）
- `axis/remote-transport` 原生 Flutter MethodChannel：`open` 精确 `{scope:{endpoint,tlsFingerprint,runtimeId,journalId}}` 返回 `{handle}`（随机小写 UUID）；`request` 精确 `{handle,method,path,body,bearer,timeoutMs}`，body 为 `Uint8List` 或 null、bearer canonical 32-byte base64url 或 null、整数 1–30000ms、返回 `{status,body:Uint8List}`；`close` 精确 `{handle}` 返回 null。白名单及固定原点、防代理/重定向/重发、响应上限和 TLS 校验仍由 Swift transport 双重执行。不允许实际通道使用合成 loopback。原生通道仅服务可信 app 内部，不是任意脚本/插件网络 API。
- iOS `AxisRemoteChannelSession` 主线程隔离持有单 scope/单 handle/单飞请求，关闭先摘除当前 ownership 再取消传输及完成等待；旧 handle/epoch、迟到结果、第二条请求拒绝。engine reinitialization dispose 原实例；仅固定错误标签，不带 token/body/原生错误原文。注册/打开 scope 本身无网络请求。
- Dart `remote_contract.dart` 纯 scope/invitation 类型共用，旧不可可靠取消的 Dart io 实验仍保留及 re-export 兼容；新 `NativeRemoteWire` 与 `RemoteSession` 不 import 旧网络实现。每条 sensitive pair/state/业务/回执前独立公开 identity 校验；identity 和 pair 成功回包按当前 host 紧凑 JSON.stringify 规范拒绝重复 key。pair exact 201、approver、canonical UUID、same name、24h 到期、no revoked、canonical token，首个认证 state 还需精确 actor/id/role 和快照类型。restore 需要原已知 actor/token；令牌和角色绑定后调用方不再逐请求传 token，管理员路由不存在。时钟不一致导致 pair createdAt 未来时 fail closed，未来不得在 UI 误称配对成功。
- 单飞、epoch/每次等待 deadline、close 取消原生 handle、晚到 open 主动释放；异步前冻结 UI 提供的数据字节，严格 message/decision/recovery binding、期望 HTTP 状态、回执结果/决定人/执行次数。结果未知时 Session 关闭，**在发出 mutation 后的一切 transport/timeout/close/格式异常均须上层视为未知，未读到精确权威回执前不得生成新 key；不要把错误标签当成未提交证明**。合法 4xx 仅固定拒绝码，401/403/409 断开；5xx 视为未知。没有自动重试、重新配对或换身份。不以未被验证的快照替代动作回执。
- 此轮未接实际 AxisApi/UI、Keychain/outbox、生产 host 或 LAN。真实 Mac Native Swift fixture 和独立 fake MethodChannel/session 单元分别证明传输/会话，Simulator Debug build 和符号链接证明编译，不证明已在 iOS runtime 连接或用户实体设备已可用。

### M3d-4 私有凭据及原请求恢复（隔离模块，未接真实 UI/设备）
- `axis/remote-credentials`：`load` 参数 null，返回 null 或 exact `{version:1,endpoint,tlsFingerprint,runtimeId,journalId,actorId,role:'approver',createdAt,expiresAt,token}`；`save` `{record}` 返回 null，现有完全相同才幂等，不覆盖不同/过期/损坏；`forget` `{confirm:true}` 返回 null，仅明确选择忘记，不代表主机撤销。固定服务及账户 generic password、WhenUnlockedThisDeviceOnly、synchronizable false、无扩大 access group；查询检查实际属性/唯一项/ref，读回比对，显式忘记绑定 ref 二次核对，无 broad update/delete、无自动清理。错误固定 `invalid_input|expired|corrupt|conflict|locked|unavailable|storage_denied`，不携带内容。注册不读 Keychain；真实 iOS Keychain API 与锁屏行为需真机实际验证，假 SecItem 测试只能证明查询和状态契约。
- `RemoteSession.saveCredentials(store,consent:true)` 仅此前配对/恢复有完整时限与已验证 actor，保存前 fresh identity/state，明确同意；raw legacy restore 不可保存。`restoreCredentials(store)` 是明确调用，仅同 scope+24h有效原记录，通过经认证 state 重新核对 actor，secret 操作前后核时效，失败不自动换 token、删除或重配；close/timeout 的本机写结果未知时只接受之后明确核对，不自动再次写。设备时间回退错配 fail closed。
- `axis/remote-outbox`：`list` `{scope:{endpoint,tlsFingerprint,runtimeId,journalId,actorId}}` 返回该唯一范围的严格数组，其他 scope/损坏全部阻断。`put`/`remove` `{entry}` 返回 null；entry exact flat `{version:1,...scope,kind,target,digest,requestId,createdAt}`，decision 加 `{revision,choice}`，只接受 message/decision，48hex 原 key、64hex 摘要，目标/选择/版本严格，不含 token/邀请/文本。相同逻辑绑定幂等保留原时间、不同key同kind/target原请求未确认时阻断；remove 仅完整 canonical metadata（含时间）匹配，调用方必须持已验证的结果。原生文件固定应用私有目录，权限700/600、保护Complete、排除备份、descriptor relative nofollow/单硬链接、bounded flock、fsync+RENAME_EXCL且验证读回；损坏/文件类型异常/orphan/容量拒绝，不自动淘汰。测试采用独立临时目录和假文件保护，真实 iOS 锁机、防备份、断电/目录同步仍须验收。
- `RemoteDurableSession` 独立未来 UI 的唯一远端 mutation 入口（未接 UI）。消息规范化匹配 JS trim/JSON.stringify SHA-256，拒畸形 UTF-16；持久写成功且 verified actor scope 仍匹配才发；失败/挂起/换身份零 mutation，已发出但不确定保留原记录。已确认 commit 后仅删除完全匹配的元数据；本机清理失败仍报已确认+pendingMetadata。首次确定合法4xx拒绝可清除本次新条目，曾未知的原键重试被拒绝仍未知；恢复查询被拒绝绝不是原 mutation 拒绝。`recover` 仅显式权威 lookup，`retryOriginal` 必须明确同意、原内容哈希相同、fresh lookup not_recorded 后同原key单次发送；已提交/冲突/未知不发送，所有仓储调用有界且错误脱敏。未来 UI 必须以共享串行入口协调 state polling/凭据与 durable 写，不从 raw session 绕过；当前并发有界且失败关闭。
- 24h 手机令牌过期后不能凭新 actor 检索旧 actor 的未知回执；旧 outbox 原数据保留且禁止自动迁移。后续管理员专门恢复/可审计处置，不能通过重配或删除旧记录绕开。真实主机默认关闭 LAN 的控制、用户实际私有接口和 iPhone 安装/信任/锁屏测试仍独立关卡。

### M3e 私网主机显式生命周期（源码已接入，实际 LAN 尚未开启）
- 旧 127.0.0.1 HTTP 保持默认，启动/health/旧本地配对不会创建远端管理器、枚举接口、生成证书或开远端 listener。仅经精确本机管理调用才 lazily 创建 manager。`POST /api/host/remote/{status,interfaces,start,stop,invite,revoke}`，raw path 无 query/别名、实际 socket 两端为 127.0.0.1、Host 精确当前端口、无浏览器 Origin/Sec-Fetch-Site、唯一授权与 journal 头、`Content-Type: application/json`、紧凑规范 JSON（重复键/转义歧义/多余字段拒绝）。本机管理员 bearer 必须是当前 runtime 的 canonical 32-byte secret，验证同一 SQLite journal、同实例，再验证动作 HMAC；不是远端 route。状态/接口查询也经同一证明。
- 请求 envelope 精确 `{runtimeId,instanceId,port,journalId,nonce,issuedAt,action,params,proof}`；nonce 64hex 随机，issuedAt 本机毫秒且30秒以内（未来最多5秒），1024活跃 nonce 有界、拒重放/时钟回退。`proof=HMAC-SHA256(UTF8(adminToken), UTF8(JSON.stringify(['axis/host-remote-control/v1',runtimeId,instanceId,port,journalId,nonce,issuedAt,action,binding])))` 小写hex，binding: status/interfaces=`[]` params=`{}`；start=`[interfaceName,address,port,true]` params=`{interfaceName,address,port,confirm:true}`；stop/invite=`[true]` params=`{confirm:true}`；revoke=`[deviceId,true]` params=`{deviceId,confirm:true}`。只允许 `[A-Za-z0-9_.:-]{1,32}` 接口名、canonical RFC1918、显式端口1024–65535、canonical remote device ID。先消耗 nonce 再调用管理器，丢回执先重新查 status/设备列表；绝不盲重放 start/invite/revoke。接口列表只显示可选择的唯一私网 interfaceName/address，不返回 MAC；状态只含 lifecycle/scope/原因，不含私钥/邀请码/令牌。invite 单次明确调用才返回短时邀请，不能记录日志。revoke 针对远端设备，可在 listener 关闭时执行；stop 只停止远端入口。现阶段 UI 尚未接入控制接口，首次实际私网启用必须由用户批准并明确选择。
- 管理器实际 bind 只接指定存在且唯一的 OS RFC1918 IPv4 接口（无通配、公网、域名，生产无 test-loopback/ephemeral 选项）。scope tuple 冻结；请求和周期检查接口地址/MAC/子网 metadata、公认日志和证书有效期变化，立即永久关闭本实例 scope/邀请和自己所有socket，不自动重绑。启动/停止同scope一飞；证书provider超时或停止期间 迟到结果不能 bind，未settle阻止并发 issuance。已验本地 host stop 在 drain 之前即关闭远端；SQLite和 runtime锁在远端/本地关闭后才释放。非本 scope/占端口服务永不接管。
- Node内置 EC P-256 自签 90天 leaf、SHA256/CA:false/digitalSignature/serverAuth/唯一 exact IP SAN、Node验签及私钥对应；固定私密 runtime `remote-tls-v1` 目录0700、key/cert/manifest 0600。有界无symlink/硬链接、原子排他发布和fsync、manifest最后；已有坏/过期/IP变更/半成品拒绝、不自动覆盖/删除/换证。真正轮换须管理员明确撤销旧 scope/备份处置，重配。完全同UID替换全部 key/cert/manifest 无独立锚不能识别，但旧设备固定pin和scope会拒绝；不把本地私有材料上传。
- 远端 TLS listener 限制 canonical RFC1918 来源（测试仅显式127.0.0.1；路由器NAT/被欺骗的私网来源仍须真实网络条件和 pin/token，不能声称一定无端口转发）。默认最多48 TCP、每来源8、来源bucket 256不驱逐活跃；单 socket 1 请求、Connection close；绝对握手4s/头5s/请求+响应10s，global/source和独立pair桶，拒非法/半包/慢流/重复安全头/chunked/Expect/有歧义JSON，UTF8严格、重复decoded key（含转义别名）/非规范数字/畸形surrogate/深度拒绝，兼容实际Swift的合法 slash escaping。关闭仅自己的 raw TCP+TLS/socket，不关闭原本地 host。速率阈值是 MVP防滥用，不代表互联网防DDoS或真正跨设备来源测试。

### M3f 实际客户端入口与能力提示（源码候选）
- 当前支持管理的 local host 健康 capabilities 增 `remote-control-v1`。仅签名身份/日志仍不是功能可用证明；`AxisApi`先核对已认证管理员及当前instance绑定的实际健康能力，新实例需明确重新核验，旧主机缺少能力或404给固定升级/重连提示。每个按钮调用新鲜 local proof 后签 M3e HMAC，专用 direct HTTP client 精确 application/json、无重定向或盲重试、限制响应体与时限，错实例/日志禁止发送。注意本地 HTTP 证明到随后发送仍不是 TLS 原子握手；既有本机信任边界与签名 action server 校验保持，不夸大对已受控本机恶意进程的防护。
- Mac 管理弹窗仅显式管理员操作，初始读取 status/interfaces/devices，操作前说明真实私网入口需用户同意、选择接口/端口；邀请 scope 必须与已核实active status完全匹配、复制时再次查询且未过期。生成/复制 invite 不日志、不自动开始连接，不把外部聊天当安全凭据传递工具。未知结果重新查证，不自动重复。旧主机需明确升级并重新连接。
- iOS `RemoteAxisHome` 是实际 iPhone 正式入口；旧 `AxisApp` 测试/回环合成入口保持独立。严格规范完整邀请/明确 saved restore/remember，可恢复的凭据只来自设备专属存储或显式临时同actor内存；fresh public identity+state后才能进入真实工作台，动态状态轮询与耐久 mutation 共享一个 serial/epoch gate，禁旧 Dart io/管理路由/直接 raw writes。真实待确认record先 lookup，只在明确原内容/决定+同 key 时显式重试，不自动重发。实际 iOS本地网络用途中文说明已入 Info.plist，未扩大 ATS。真实网络/手机签名、系统权限及客户端运行验收仍需用户授权。

### 工作台演练容量边界（M2 维护）
- 每次演练聊天写入用户消息及固定回执两条；创建演练审批写入一条申请并预留一条未来决定系统消息。事务内只有当前消息条数 + pending 审批数 + 新任务需要的两条不超过 500 才接收新任务；超限返回 409 capacity，不写入新请求回执。原键已提交回放不受新容量限制。
- 历史版本若已超过容量，不能拒绝已有 pending 审批的终态决定/审计，不自动清除历史。禁止新聊天、新审批直至后续独立容量管理；建议新建演练会话。

### M4 只读引擎合成契约（隔离，不是 HTTP 接口）
- `services/host/engine_read_contract.mjs` 提供 `createSyntheticEngineReadAdapter(grantedScope)`，scope 精确绑定 synthetic-engine、projectId 和 sessionId；`readSession`、`readEvents` 无 mutation 入口，事件逐页有界 1–100、游标区分适配器实例，旧实例游标拒绝。scope 和 cursor 不是授权凭据；未来真实接口必须由已认证 host 派生真实权限与引擎绑定。
- 仅固定合成状态；source=synthetic、integrationStatus=not_connected、模型/实际用量 unknown/null，不能假称外部配额为 0。事件无真实会话正文/命令/凭据；不接真实主机/HTTP、客户端、打包、外部模型。

### 本机历史分页 history-v1（工作台）
- 本机 health 新增 `history-v1`；远端 health/白名单不新增该能力。经既有本机 admin/approver 鉴权与 journal 绑定规则，`GET /api/sessions/{sessionId}/history?beforeSeq=123&limit=50`，参数严格顺序/ASCII 十进制，beforeSeq=1…Number.MAX_SAFE_INTEGER，limit=1…50。不接受重复/额外/编码别名/小数/负数，未知或仅遗留 M1 session 返回404而非默认选择其它会话。旧主机缺能力时仍可看最近100条。
- 返回固定 `{sessionId,messages,hasMore,nextBeforeSeq}`；message 同已有工作台快照字段，按 seq 升序、严格小于 cursor 且仅属于指定会话。跨会话全局 seq 可有空档；按主键 seek，fetch limit+1 确认是否还有更早的消息。hasMore=true 时 nextBeforeSeq=本页最早 seq，否则 null；空页不伪造 cursor。只读不添加消息/事件/审批、不改变会话时间，不使用真实引擎或正文外传。R0 本机演练角色边界保持现状，不能冒充真实项目前的逐项目 ACL。
- 正式远端设备无该路由；未来接手机前需单独扩展严格 HTTPS、原生 MethodChannel/path contract、客户端状态 gate、容量、权限和重连回归。真实工程的 project ACL 同样独立验收。

### M4 第二层：只读授权范围核验（独立合成门，未连生产）
- `createSyntheticEngineReadGate({resolveActor, approveGrant, isGrantAllowed, now})` 为内部同步 fixture。由受信 host 注入 opaque context 的实际主体解析器、明确发行政策及当前权限复核；请求里声明 actor、scope、grant ID 或 cursor 均不能代替真实身份和授权。只接受 synthetic-engine，对 actor/project/session/engine 完全绑定。
- 每个 grant 独立随机 ID、不可变 scope、最多 5 分钟、最多 128 活跃项；只读 session/events，独立事件 cursor。每次读及撤销重查当前授权、身份和时间；观察到权限拒绝/异常永久删除该 grant，恢复政策不能使它复活；旧主体认证失效直接拒绝，时钟回退保护使该门全部失效。异步 policy 不是此实现支持的契约；不让迟到 Promise 成为 grant。
- 这不是可部署真实 ACL，也不是 HTTP API。尚未接实际 host-auth/runtime/journal、真实项目路径/用户授权流程、管理员设备撤销、持久策略或真实引擎；凭据、使用费与实际模型状态仍未知。M4 先把这些真实绑定设计/验收清楚才开放入口，不能用合成 grant 访问用户历史。

### M3g QR 安全传递（仅替代输入方式，不改变协议）
- Mac 管理弹窗生成邀请仍为显式管理员操作。默认隐藏 QR，用户主动点「显示二维码」才经 fresh verified remote status 确认同 active scope、原邀请对象与 5 分钟时效。通过 `axis/remote-qr-render` 方法 render 发送原先 clipboard 使用的 **同一紧凑完整 JSON**，Swift CoreImage 仅进行有界本机内存 PNG 生成（修正级别 M、4 module 白色静区），Dart 像素尺寸/响应上限、RawImage 不走全局 ImageCache；不新增网络/配对/令牌/剪贴板操作。刷新、失焦/离开、关闭、新邀请、状态变化、过期隐藏，显示期间约5秒核验同 scope；不自动重新揭示。管理状态只能验证 scope，不证明邀请码在其他管理员并发操作下尚未消费；主机一次性校验仍为最终权威。
- iOS `axis/remote-qr-scan` 的 scan 参数仅 english 布尔；仅显式点击扫码进入 UIKit/AVFoundation QR metadata 视图，并由系统请求相机权限（中文英语 localizations）；无相册/麦克风、无存储帧/网络/日志。一次 operation，最多90秒，Dart等待95秒、best-effort cancel 2秒；多码不猜、过长或错误文本拒绝，后台、取消、engine 更换、超时及不再持有的 callback 均拒。失去活动状态遮蔽 preview，恢复只限 active app+scene+有效操作；真正后台停止。权限弹窗 inactive 不误把本人操作当离开。原生启动与取消交错时 AVFoundation 可能短暂返回启动完成，串行队列立即停止，物理运行时序仍需验。
- 扫到的候选字符串走与手动粘贴相同的严格 `parseRemoteInvitation`，显示可信 Mac 私网 endpoint 供本人比对，秘密只存在原隐藏输入框，过期、手动更改/退出及迟到结果处理；**没有自动配对/发网络请求**，用户仍必须按「配对并连接」，既有 TLS pin、scope、单次邀请、actor、Keychain/outbox 全不变。保留复制/粘贴兜底；不将邀请码发给聊天或第三方。
- 本轮仅源码、合成 Mac QR 编码→Vision 解码/静区、Dart mock 及原生 iOS gate、SDK/构建验证。不能称真实相机权限/镜头取景、App Switcher/锁屏隐私或实体 LAN A0/B1 已验证。实际用户邀请不要截图、录屏、公开共享。

### M3h 手机端只读历史分页（源代码候选）
- 仅实际 AxisStore remote bridge 显式 opt-in historyEnabled；通用/旧 remote transport 默认关闭且旧 health 保持原两个字段。支持的新 bridge 在既有 pinned public GET /api/health 原 `{ok:true,transport:'synthetic-remote-tls-v1'}` 增 `capabilities:['history-v1']`；identity/state 原严格 schema 不改，旧客户端不因新字段断开。
- 新的唯一只读边为 `GET /api/sessions/{sessionId}/history?beforeSeq=<1..9007199254740991>&limit=<1..50>`，严格 raw path、顺序、ASCII规范整数、长度与无 body；不存在 encoded alias、重复参数、其它 GET/POST/管理 route 授权。Node transport+bridge、原生 Apple URLSession+MethodChannel、Dart raw wire 独立验证。沿用固定私网 endpoint、TLS pin、fresh identity、remote approver bearer 与精确 journal、自身 scope 活性、撤销/过期、容量/期限。匿名、admin/legacy actor、其它 journal/变更 scope、浏览器来源均拒绝。Node bridge 复用同一 `workbench.history` 的指定会话选择（404 不回落）、不可变 keyset 页、limit+1、升序、hasMore/nextBeforeSeq、严格响应上限。读取不写事件、消息、审批、会话时间或 outbox。现有 demo actor 仍只限当前 journal 的演练工作台（可读其已有会话及旧历史）；真正文件工程的逐项目 ACL 未实现，不能借此接真实引擎/客户数据。
- Dart 高层会话只有在已验证 actor+state 后，经 pinned public health 发现确切能力才提供 history；旧/不支持 host 不显示新按钮。每次只读前复核身份/时间/当前选中会话及 actor，复用单飞和取消；返回严格 `AxisHistoryPage`，没有自动发送或重发，拒绝/过期/网络错误与未决 mutation 区分。工作台仍以最新 state 为权威，加载更早消息保留滚动锚，连续轮询/会话与 scope/epoch 变化安全丢弃不连续或迟到页，最大500已显示缓存，不删除主机原记录。真实新App/真手机联动另行验收。
