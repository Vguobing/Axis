# 本机真实聊天的原生可信边界（2026-12-31）

本轮独立审查结论：现有 Node v6 journal / signed-control 文件协议只能验证合成适配、真实密码学和事务，不具备真实推理 provenance。即使所有 nonce、SHA256、私有目录权限与 Ed25519 控制签名正确，反向 helper 回执未受 OS 对端身份认证；同 UID 进程可伪造文件中的 RESULT。不能把检测到完整文件或可验签控制命令当作模型生成的证明。现开发机外部 Node 也不是已签名、固定依赖闭包的可信执行主体，不允许将 v6 工厂由字符串改成 real、双写、以 Renderer/argv/普通 PID/文件证明授权或回执。

## 决策：最短第一条独立真实聊天闭环

1. 独立 AppKit 本机预览（固定 LIGHT 权重、本人明确非私密短 prompt、无远端/工具/账号），内含独立原生签名 XPC receiver service。该服务持有本机唯一私有 SQLite 权威日志，不接正式 AxisStore/用户历史/远端；不与合成 Node v6 双写。预览的只读 History 获取同一 ledger。
2. 两端精确实际代码签名要求在连接 resume 前设置；固定 Team、完整 bundle identifier、可信 manifest / 精确包摘要、禁止 ad-hoc/debug 和任意配置来源。已签名 helper 的可变 UUID 必须来自精确受信一次启动的完整标识，不允许以任意前缀或全 Team 放行。无真实已配置签名能力时默认关闭。对端身份应绑定具体 XPC 连接上的每一消息，普通静态 bundle/PID/路径或同 UID 不是证据。
3. 受信 UI 显式 approve → receiver 创建同一 scope/request/approval/input digest，原子记录正文与事件；经一条已验 XPC 连接 challenge、冻结 prompt 及一次性持久 launch/dispatch gate；只读 PowerBox 确认固定模型哈希/资源、独立五项隔离探测与正对照；同一连接一次性 Run lease、完整 EOG/length 输出，receiver 独立检查 UTF8/UTF16/摘要及 exact scope 后一次原子记录 terminal/assistant/event/link。关闭、身份变化、错误、断线、重启时未派发记 not_dispatched、执行不确定记 unknown；不重连自动派发、不重播、无部分正文。Ed25519 临时公钥若用来证明附加协议，则只能通过已认证 XPC challenge 固定在内存（不能从 argv/环境/普通文件读取）。结果优先直接走 XPC；旧文件协议留作合成测试。
4. 优先 App 内嵌私有 XPC service（Contents/XPCServices），不增通用 mach/global-name、宽文件、网络权限或公开服务。是否能在实际沙盒合规获取服务、保存私有 ledger、完成双向代码签名检查，必须以独立签名的实际合成 APP 验证；若权限不成立保持关闭，不绕行。五项网络隔离正对照需要受审独立签名 harness 的固定回环监听；网络 entitlement 本身不证明仅回环，不加给模型 helper。
5. 未来若将现有 Node v6 变为真实权威，先独立决定受信打包 Node runtime 与固定只读、封包验证的 JS 依赖闭包、由受信原生进程绑定独占子进程通信/FD与真实 opaque capability，或明确迁移原生 journal；未证明这一边界不接正式工作台，不双写。

## SDK 已核对的事实与未验证边界

- 本机 MacOSX27.3 SDK 的 usr/include/xpc/connection.h 中公开 xpc_connection_set_peer_code_signing_requirement（macOS 12.0），逐消息校验并拒绝对端条件错误；每个 connection 仅设置一次，启动前配置。返回 XPC_ERROR_PEER_CODE_SIGNING_REQUIREMENT 必须中止。xpc_connection_create_mach_service 的 listener 需要 launchd 注册，不能任意动态注册。Foundation NSXPCConnection.h 的 setCodeSigningRequirement 为 macOS 13；项目最低 macOS12，优先 libxpc API，不能无声提高最低版本。
- Security SecCode.h 提供 kSecGuestAttributeAudit；仅在有受支持 API 真实得到 audit token 时可核对，不使用私有 API 或普通 PID fallback。Apple 已有开发者 Team / 签名角色、独立 signed app bundle/user input/服务注册尚未确认。上述是 SDK 命令接口证据和工程设计，并非实际 XPC 沙盒权限、peer 签名或模型运行验收。

## 下一阶段明确关卡

- 单独 native SQLite ledger 源文件、合成临时库及实际崩溃重启回归，真实入口默认禁用；审批→用户消息+event，持久一回 launch/dispatch burn，终态+助手+event+唯一链接，同一权威；拒错 scope、late、重放、失败回滚。
- 独立 native XPC receiver/self-check 与受限 typed wire、静态 SDK 检查；另经本人批准生成独立签名合成 app，无模型、实际双向 identity、同 Team 错 ID、未签名/错 manifest、同 UID 伪造文件、重连/中断等验收。未通过不得启用模型。
- 最后另取得用户实际单次非私密短 prompt 与固定模型只读权限，实机五项隔离、零外部连接、真实完整响应+唯一权威记录；失败保持未知，不称正式产品已打通。当前无需用户执行或分享密码/密钥；真实签名、测试主体、账户、安装和正式分发仍另门。


## 09:01 已完成的原生 ledger 源切片

- 新 services/host/native/AxisLocalChatReceiverLedger.swift、tests/native-local-chat-receiver-ledger-test.swift 和 scripts/native-local-chat-receiver-ledger-test.sh，编译无测试宏的真实SDK Werror 类型检查通过；openProduction() 恒拒，只有编译明确 AXIS_LOCAL_CHAT_RECEIVER_LEDGER_TEST 宏的 syntheticFixture 可用。源 label 为 synthetic_native_chat_receiver、独立 v6 合成 Node 之外的原生库。
- 固定合成私有临时目录、0700/0600、普通链接/FD/path/manifest身份、防并行 flock，实际 SQLite FULL / DELETE 事务。新唯一请求与审批；批准原子正文及事件，拒绝不保存prompt；独立 claim/burnRun 与一次不透明 ticket，审查固定模型/input/nonce/scope；仅完整合法 EOG/length/UTF8/16/hash synthetic result 一次原子 assistant/terminal/event/receipt。任何失败不重派；事务回滚不产幽灵正文。三个真实独立测试子进程 _exit / reopen 的 prepared/claimed/dispatch 各恢复 not_dispatched/not_dispatched/unknown；成功终态真实重开可读。根5组全部通过，纳入 verify.sh。目录检查非抗恶意同UID的真实身份。
- 当前仍未建立 XPC service、自身/对端签名/授权 capability、实际 model helper 执行入口或预览 UI 寻址；不得标记真实AI。下一关仍是最小原生XPC source wire + 真实签名隔离合成验证（须独立授权），再进行明确实际本机短文本单次验收。不向现有用户正式库迁移、不双写。

## 14:29 XPC 受信传输源码切片（尚未启用）

- `services/host/native/local_chat_xpc_transport.h` 精确 Apple anchor/Team OU/完整 ID/CDHash、禁 get-task-allow、macOS 12 逐消息 peer requirement 和真实 Security API self-check；配置来源不得由 argv/env/PID/普通文件代替，`axis_xpc_load_sealed_manifest` 恒拒。双方 CDHash 若互嵌会产生循环依赖，下一步采用受独立可信发布者验证的 detached manifest 精确固定双方签名及哈希，仍需实际签名验证。明确单次连接、串行处理、持久 burn 后才准 dispatch 与独立 monotonic deadline 责任；当前源码 validator 不是 authority 或实际身份认证结果。
- 7/8/12 键精确 typed XPC dictionary；nonce/binding/manifest/input/model 摘要、双向五阶段、输入 SHA/UTF-16/终态/输出、类型及体量严格校验；错序/错方向/断线/坏签名错误对象/重放失败关闭。根独立 `bash scripts/native-local-chat-xpc-test.sh` 四组通过，实际 SDK macOS12/Wextra/Werror 编译和 Security requirement 语法检查，未创建实际连接/服务、没有正式签名或连接 ledger、没有推理。
- 下一步：独立内嵌服务、可信 manifest 验签来源及真实同 Team 错 ID/未签名/错 CDHash 反例的原生隔离合成双向验收；完成且获得相应许可后才可运行实际模型。


## 14:44 独立内嵌 XPC 合成应用的源码接线

- `scripts/build-native-local-chat-xpc-fixture.sh` 构建 QA-only helper 与内嵌 XPC receiver，独立 ID `com.axis.local.chatXPCQA` / `.receiver`，macOS 12 SDK，最小 app-sandbox entitlement，默认全零 trust key。该脚本不签名、不安装、不注册、不启用模型。曾真正链接并运行两个独立二进制，默认退出 77、XPC 和 ledger 都未激活；不存在实际正向 peer 认证的结论。
- 可信源为编译时固定 Ed25519 公钥；同一签名 manifest 内容（两端 Team / 精确完整 ID / CDHash）应分别配置进双方实际 OS 管理的 QA sandbox 容器，协议严格校验相同摘要、0600 常规单链接文件、精确规范序列化及验签。两端启动前检查自己真实 Security requirement 与严格 entitlement allowlist；连接 activation 前配置每消息 OS peer requirement。非容器、错误签名、错误身份、任意 caller 路径皆拒绝，不增加 global Mach、网络或共享容器权限。
- `local_chat_xpc_fixture.m` 实际 service 入口（xpc_main）与连接代码：首个经过 OS 逐消息认证的 begin 才能创建 receiver 私有单 SQLite ledger，challenge/ack/ready 后一次持久 burn、发送固定合成 prompt、固定合成结果、原子 settle 并回读 terminal 后同连接返回最终 commit receipt；任何断线、坏消息、超时保持不确定而非重派。`AxisLocalChatXPCFixtureLedger.swift` 与 `AxisLocalChatXPCManifest.swift` 不携带产品用户数据、真实模型或文件回执；本轮测试中的直接适配器使用明确假身份，并真实 SQLite 验证一次派发、一次终态、重复和错误结果拒绝。生产 factory 仍恒拒。
- 实际仍需一次合并批准：以独立 QA 身份和仅 sandbox entitlement 签两个固定 ID 的新包（禁止 get-task-allow/ad-hoc），受信发布者生成一次专用 manifest key、固定编译公钥、签完包才获得 CDHash 并离线签 manifest，验证真实 OS 管理容器/两个副本配置及嵌套 service launch；正向两端真实逐消息身份、negative 错 Team/ID/CDHash/无签名/错 manifest、断线后的持久 unknown 和无重派，全部实机通过。若系统实际容器位置与假定不符，应验证 SDK 支持的私有路径方案，不能放宽安全边界。该门完成前，不接真实模型或正式工作台。现有独立签名 QA App 不等于本 fixture，未获真实启动授权，不复用其信任证据。
- 下一阶段不再加合成协议：实签 XPC admission 成立后才将固定模型的独立受信 helper 执行与 UI 显式批准接入同一权威日志，随后受审接入真实工作台（不双写 Node ledger）。目前正常工作台实际本机模型证明仍限于先前私有 candidate；不称产品生产功能完成。


## 实际独立签名验证与原生自身配置入口（2027-01-01）

- 本人单次明确同意使用现有 Apple Development 身份签新独立 QA helper 和内嵌 receiver，仅假数据。两个精确 bundle ID 的真实 strict signature 校验通过，最小 sandbox entitlement，离线 Ed25519 清单绑定实际双方 CDHash；一次专用私钥已清理。实际签名的两个进程分别无清单启动，均拒绝 XPC/ledger 并由 macOS 创建独立 exact QA 容器。宿主 shell 尝试打开其保护的 Data 目录时 EPERM，故在写入前中止；无有效清单、无真实 peer 认证、无通信尝试、无 ledger、无重派。没有追加 Full Disk Access、没有自行制作系统容器、没有改变正式 Axis 或用户账号/模型。保留的旧签名包仅供私有证据，不是后续新源码的签名。
- 源码改为由受信独立 QA 进程通过显式 `--provision-public-manifest-hex` 接收最多 1088 字节**公开签名数据**（小写 hex，非路径、密钥、授权、用户 prompt）；严格解析、编译时固定发布者 Ed25519 验签、检查真实自身 Apple anchor/Team/full ID/CDHash 和最小 sandbox entitlement 均通过后，才打开其自己精确 OS 管理的容器 Data。利用私有随机临时文件、0600、完整写 + fsync、macOS `renameatx_np(..., RENAME_EXCL)`、目录 fsync、严格同 inode/属主/权限/内容回读；既有 manifest（即使相同）、链接、错签名、错容器全部拒绝。不允许调用者指定路径，不写其他容器、不覆盖已有清单、无外部 shell 写保护目录、不添加权限。成功/拒绝/提交后不确定三态独立退出；提交后不确定不自动重试。显式配置模式无 XPC/ledger/model dispatch，常规无参数路径仍独立验证信任，生产入口仍恒拒。
- 实际 SDK 两端链接通过；单独私有随机临时目录假数据单元验证严格长度/hex、原子独占事务、完整回读、已有/链接拒绝、真实两个并发子进程只能一个提交且无残留临时文件。新增 regression 入口接入既有 fixture suite；本轮未启动任何新签名或旧 signed app、未访问现有 QA 容器、未签名。真实重新签名与原生自身配置仍需本人另一次明确批准：新一次专用 publisher key、两个 exact QA ID 现有签名身份、完整签名清单，分别运行两端独立自身配置，均显示成功且无通信后，仅一次嵌套 XPC 假数据 journey，验证真实 peer identity、同一连接持久 terminal 并拒重派。若自身容器权限/签名检查仍拒绝，停止，不回到宿主 shell 写保护目录。

## 实际本机工作台接线合同（2027-01-01 独立只读架构复审）

### 为什么继续硬拒真实 ledger factory，不提前加一个 `enabled/ready` 开关

- 当前 `AxisLocalChatReceiverLedger.swift` 的 `chatScopeKind`、`chatLedgerSource`、`settleSynthetic`、`createSignedXPCFixture` 都明确属于 synthetic 域。既有 `AxisNativeChatSyntheticResult` 可以由同进程 Swift/C 测试调用构造，**不携带 OS 对等进程的实际认证证明**；不能把它换名写入一个 real 日志。`openProduction()` 继续恒拒。当前真实签名的旧独立 app 两端无 manifest 拒绝已过；宿主保护目录拒绝后没有实际 XPC 正向认证。新原生自身配置源码通过 SDK/临时假数据写入验证，仍待独立实签启用验收，不是生产身份证明。
- `local_chat_xpc_fixture.m` 的 `begin/challenge/ack/ready/dispatch/result/commit` 在源码上接到了同一 XPC 连接、实际 Security API 检查和单 SQLite，但角色只是固定两个 QA ID，固定合成输入/输出，没有真实模型选择、PowerBox FD 或模型执行。真实生产 receiver 必须先验证自身及**实际收到当前请求的连接**的 OS peer requirement；固定字符串、普通 PID、静态验签文件、调用者传入的路径/Team/hash/bool/JS opaque token 都不是当前 peer 证明。实际正向签名门尚未过，不编写可被误用的生产构造开关。
- `apps/axis_client/macos/Runner/Release.entitlements` 持有 `com.apple.security.network.client`；`local_chat_inference.c::effective_policy()` 则要求无网络、无广域文件和确切用户选取只读文件权限。把 llama.cpp 接到有网络的 Runner/Flutter 或未受信 Node Host 会直接破坏既有隔离合同。必须保留独立受信推理进程；也不能把旧 `local_chat_qa_app.m` 的普通文件控制/结果回执重新接为真实 authority。

### 最短实际实现顺序（先独立单次，再正式工作台）

1. **原生信任门**：新独立 QA 签名包，两个固定 ID，经已审批准的现有 Apple Development 身份、编译固定离线 publisher key、包签名后真实 CDHash 清单、各自进程只配置公开签名数据。一次真实合成 XPC 正向通信必须得到对端身份/同连接终态 ACK 和同 ledger 回读；错签名/错 ID/CDHash、断线、无重复写、未派发/unknown 等逐项验收。若系统保护或签名门拒绝，停止，不加全盘权限/全局 Mach 例外；不再重复普通假模型演练。
2. **模型权重与原文授权**：先只服务已经审核固定 LIGHT profile（精确大小/SHA-256/CPU backend），复用 `local_chat_qa_app.m` 的 AppKit NSOpenPanel、原文字节展示、只读 FD/文件身份复查、隔离和预算护栏；废弃其文件控制/回执作为 authority。也可复用 `AxisLocalModelFileGrant.swift` 的原生 picker 结果授权、时限、FD nofollow/只读和一次转移机制，但不要把路径、bookmark 或 raw FD number 送 Flutter/Node。先让独立已签名推理 helper 自己持有 PowerBox FD，减少第一关的跨进程授权复制；`AxisLocalModelImportWire.swift` 和 `local_model_artifact_registry.mjs::importSelectedDescriptor` 的实际原生 peer/FD lane 现在仍硬拒，仅供后续真实模型注册设计。UI 目录列出可读模型不等于允许执行，固定权重只读授权不等于通用 GGUF 支持。
3. **真实 authority 和执行接线（签名门完成之后才实现）**：最终单独受信签名 receiver 进程的连接管理器，在 inactive connection 设置精确 OS code signing requirement，独占接收首次通过该 requirement 的真实 XPC 事件；由该私有 handler 生成只存在该进程内的 admission capability、绑定连接 instance/epoch、角色、签名 manifest、journal/project/session、scope/model digest，发放最多一次 one-shot peer lease。能力不可由 Renderer、Node、普通序列化 DTO、测试对象或外部调用者构造/还原；不要提供公共 `init` 或全局 bool 授权开关。helper 自己的受信 event handler 同样核验接收者身份、原文文本、精确模型 FD、同连接 challenge/nonce 与完整绑定，并且只有已持久 burn 后收到一次有效 `DISPATCH`，才调用 `local_chat_inference.h::axis_run_local_chat_fd`。复用实际原生 C 推理（需受信的固定 CPU backend 资源 manifest、严格签名、无代理/网络、隔离五项正对照、CPU 90s/硬墙钟120s、内存门、文件哈希复查、模型进程一回、输出 EOG/length）。`current_authority` 必须查询当前仍有效的该受信连接租约与取消状态，不是传入恒 true 的回调；断线/撤回/未知立刻拒绝进一步解码，绝不重派。真实 prompt/模型与推理操作另需明确当期批准，合成签名验收不含该批准。
4. **单一原生持久日志**：建立和 synthetic 完全隔离的真实 namespace/版本/源类型（建议独立 `AxisLocalChatRealReceiverLedger.swift`，抽取既有 ledger 中经过审查的事务/storage/strict text 验证而非改变 synthetic label）。真实 factory 只接受上述真实 receiver 私有 admission；由 receiver 自己打开固定 OS 私有持久路径，独占锁、不可由 UI 提供 DB 路径或借已有 synthetic DB。初次独立预览使用其独立真实 session；普通项目集成另须确定单一真实 project/session ID 权威，不盲信 renderer，也不偷偷迁移用户历史。批准原子记录原文 user/event（拒绝不存正文），claim+一次持久 burn 后才派发；仅当前同连接且真实 helper 的 typed 完整结果可经私有 settle entry 原子追加完整 assistant 正文 + terminal/event/receipt，精确 nonce/request/input/model/manifest/SHA-256/UTF8/UTF16/生成量/EOG/length 校验。禁止将 synthetic result DTO、文件输出或任意字符串作为真实 settle 能力；疑似完成但 ACK 丢失以同 ledger 只读查询为唯一准则。需稳定 journal identity，runtime instance/epoch 能区分重启，prepared/claimed→not_dispatched、burned→unknown，不能重新推理；源版本/manifest 变化（新 CDHash）须审查明确迁移/兼容，不自动重标旧记录或信任其他同名库。
5. **原生受控工作台桥接**：独立真实单次 AppKit 闭环先验收完成。再新增明确定义的 Runner→receiver 原生 channel，参考 `AxisNativeLocalProviderFlutterBridge.swift` 的 foreground/生命周期注册方式，而非把 `AxisNativeModelQAChannel` 的 QA profile 值改成生产 true。真实 Runner、receiver 与隔离推理 helper 三角色身份、私有 XPC discovery/实际嵌套 service 连接和权限仍需真实 SDK+签名实机证明，不假定不同 bundle 的私有 XPC 自动可见、不增加全局 Mach 服务权限。Dart 只提交明确目标与原文到可信原生入口（单一 authority 选择后独占分流），由原生审查/确认实际 scope；只读真实结果时验证同 journal/request/input digest/source/terminal，显示完整原始文字而不是预览截断或 UI 自产回答。`main.dart::sendWorkspaceMessage`／`sendCandidateMessage` 的 durable metadata outbox、一次 dispatch、明确 refused/unknown、只读 recovery 交互可复用；**不**继续调用 Node `candidateSubmit`/普通 Store 对同一会话写入。`workbench.dart` 既有原文显示/快捷键/禁用状态可复用；`local_model_status.dart` 只在确切授权+真实 native runtime readiness 成立时显示可选，本机用量/外部账号额度未知仍未知。多轮上下文、多模型、远端同会话、正式历史迁移和发行另设门；第一轮只证明真实单次闭环。

### 接口与验收边界

- 合同文件责任：`AxisLocalModelFileGrant.swift` 只提供原生文件授权、`local_chat_inference.c` 只执行真正的单次受信推理、最终独立 receiver/XPC handler 独占 admission/lease/settle 权限、真实 native ledger 独占持久化及恢复、Runner 原生桥只发送已确认输入/查询，Dart 只管理 metadata outbox 和表现层。现有 synthetic ledger、Node candidate ledger 与 production users' AxisStore 均不得混入真实 namespace。未能证明 actual admission 起源前，只保留上述合同和现有硬拒，不增可误用的真实工厂。
- 验收顺序：真实已签名双向同一 XPC 原生通信 → 真实固定模型 FD/隔离/授权 → 单次真实完整响应与唯一 SQLite 权威记录、原文回读、ACK 丢失/重启不能重复 → 集成真实正常 Workbench 发一次/只读恢复与本机真实身份显示 → 真用户项目 scope 与迁移/遥控/多轮另门。每次验收分别报告本机代码、签名、实际执行、真实数据与正式安装状态，不能把构建通过称作产品可用。

## 15:48 起的独立实签 XPC 正向验收（2027-01-01）

- 固定源码 `12259f3c71811de8be8c3dd46c97e823d113c556`（干净源码，原生自身配置实现 `c430dd9`）；本人新一次明确授权仅使用现有 Apple Development 证书进行独立假数据通信，不包括模型、账号、正式数据或新增证书/配置。独立 build 精确 `com.axis.local.chatXPCQA` 与其内嵌 `com.axis.local.chatXPCQA.receiver`；两个实签 bundle 的 strict/deep 验证通过，同一已有 Apple Development Team、完整固定 identifier，精确各自 CDHash 入新一次离线 publisher Ed25519 签名清单，entitlements 均仅有 `com.apple.security.app-sandbox=true`，未加 debug、网络、文件范围或 Mach 例外。编译固定新 publisher 公钥；私钥在签清单后已移除，身份明细/日志不入仓。
- 两端分别直接运行其独立自身配置模式，**各自实际成功**（exit 0，stdout 精确 `QA own signed manifest committed; communication not started`），说明各自进程已验发布者签名、真实自身 Apple identity/CDHash/entitlement、精确自身 OS 容器并独占原子写入、fsync 和回读；该步骤没有 XPC/ledger/模型。两个 marker 的 SHA256 均为 `3d3133952fe1a8f2d59ffb0fb80bb95830a263e83ecf411ff6ccf88119925e50`。
- 仅一次 LaunchServices 普通启动独立新 helper（事前本轮私有 attempt marker，防重派），实际得到 stdout **`QA synthetic XPC ledger commit confirmed`**，SHA256 `1e4b150ea887e9b0d49b6012916c9af098142d241aabb24b66d17fc8e416b2cd`。这不是静态 artifact 或合成 transport：`local_chat_xpc_fixture.m` 的真实内嵌 service / helper 两端在 activation 前设置 OS 每消息精确对端签名 requirement，首个经认证的 BEGIN 才创建 receiver 单 ledger；challenge/ack/ready→一次持久 burn→固定假数据 dispatch/result→原子 terminal 和同库 snapshot 回读后同连接 commit，helper 才打印这个 marker。实际流程完成，未第二次启动或重派。
- 唯一记录证据来源：独立 receiver fresh ledger factory、单 accepted peer/单 lease、持久 claim/burn，`settleSynthetic` consumes ticket，UNIQUE(request,role/kind)、单位 receipt link；`AxisLocalChatXPCFixtureLedger.swift::axisFixtureLedgerSettle` 必须得到 completed、第二次独立 snapshot 完全相等、严格 synthetic source、固定完整 assistant 原文、SHA 和 terminalEvent；`AxisLocalChatReceiverLedger.swift::snapshotInTransaction` 同库检查该 request 精确 user/assistant 基数、唯一 approval/claim/dispatch/terminal 事件、单 receipt 及链接/hash。**没有从宿主 shell 读取受保护容器内 DB，未获额外权限或自行查询跨重启全库行数；结论是本次实际同连接正向内生回读和单次派发，不声称已实测错签名对端/断线恢复的完整原生反例。** 上次真实 no-manifest 拒绝成立；本次无额外反例启动。
- 脱敏私有验收结果、固定已签名独立包和 public signed manifest 留作复核，未提交签名数据、证书个人标识或配置；私钥/身份 scratch 已清理。本次两端自己写入的 manifest、真实 synthetic ledger 不再改动；同 ID 下旧 manifest 不可覆盖，未来全新签名候选应使用独立已审精确新身份/另外明确的原生生命周期处理，不应从 shell 清除受保护容器。真实模型、普通工作台真实 provider、用户项目、账户、生产日志和发行仍未启用。

### 下一轮真实单次固定 LIGHT 最小实现交接（本轮未编码/未运行）

- `services/host/native/local_chat_xpc_transport.h`：复用本次实际 peer requirement/严格 typed 方向/序号/同连接 scope，必须升级到新的精确真实 preview helper/receiver 角色和 manifest；保持 synthetic 固定 wire 不变。已验真实同连接才可创建私有真实 admission/lease，发布者密钥和精确包 hash 不能来自 renderer 或普通文件 authority。
- `services/host/native/local_chat_qa_app.m` 与 `local_chat_inference.c/.h`、`local_chat_contract.c/.h`、`local_model_inference.c/.h`、`local_model_policy.h`：复用真实 AppKit 选择只读固定 LIGHT 权重、来源/身份/哈希、UTF8/UTF16 原文授权、资源/网络隔离、预算、冻结 prompt 与完整输出；删除真实路径对旧 file-receipt 协议的依赖。独立 helper 自己持有 PowerBox FD；新受信 XPC handler 的 current_authority 绑定准确同一连接、实时 lease/nonce/request/model/input 和取消，先收到持久 burn 的唯一 dispatch 再调用实际 C 推理。签名权重固定绑定和五项隔离正对照另验；无云、工具或外部网络；进程只允许一个模型尝试。
- 新独立真实 `AxisLocalChatRealReceiverLedger.swift`：复用已审查 native SQLite storage/事务/验证/epoch 一次派发恢复，不改 synthetic ledger label 或 factory；当前真实正向签名证据仅 QA 合成角色，真正真实角色的 private admission/settle capability 须由最终受信进程的实际 peer-authenticated handler 独占创建，不对 Node/Flutter/fixture 公开。不在本轮增加可达生产开关。真实 receiver 固定独立 OS 私有持久 journal、显式用户授权、精确模型输入、唯一 burn、同连接真实完整终态+日志一次原子提交；只读回查作为 ACK 丢失唯一恢复。
- 新独立真实 preview AppKit 界面/受信 native bundle 构建脚本应仅包含固定一次模型/手动同意原文、模型签名和独立核对 scope，无正式 Runner 安装或用户存量 DB。模型结果真实终态和原文回读通过后才启动前述 ordinary Workbench native bridge 的独立实现/授权。本轮不再重复合成运行、不动旧容器；下一轮具体签名/模型启动均需要范围明确的新批准。

## 真实固定 LIGHT 预览纵切第一阶段（源码，未签名/未启动）

- 新 `com.axis.local.chatRealPreview` / `.receiver` 角色与 `axis/native-local-chat-real-preview/v1` 签名清单域，不替换已验 synthetic IDs、容器或日志。`local_chat_real_manifest.h` 复用已验真实 OS code requirement/独占自身配置；helper 独立用户选取只读权限，receiver 只 sandbox，真实 bundle 嵌套资源 strict validation，默认零公钥拒绝。
- `local_chat_real_receiver.m` 真实 receiver：设置精确 OS 每消息 peer requirement 后，只有首个实际受信 BEGIN（原文和固定模型 digest 严格校验）所在 serial handler 才创建私有 admission 指针；真实 Swift ledger 的 begin/burn/settle 再检查当前 pointer + phase + dispatch queue + manifest，非 DTO、公用布尔值或测试白名单。持久 burn 后才 dispatch，真实 typed 完整结果后单 SQLite 事务+再次回读、同连接 commit；断线/超时取消、无重派。
- `AxisLocalChatRealReceiverLedger.swift` 真实预览独立 source/type/namespace、固定自己 receiver Data 中持久专用目录，独占 owner lock/文件身份/fsync、已有一回 journal 只恢复未终态而拒第二次执行。无 synthetic factory/测试 fallback 或调用者路径；真实 helper 结果只能由实际受信 receiver handler 的 private phase guard 入库。沿用审查过的事务/文本/唯一关系源码，不修改旧 synthetic ledger。尚未真实 signed peer/模型/真实 DB 验收。
- `scripts/native-local-chat-real-receiver-test.sh`：实际 SDK/Swift 链接真实 receiver+guard（排除 app main），测试合法-looking wire 仍不能构造 admission、nil/伪造 pointer 不能打开真实 ledger，wrong model/extra 字段拒绝；原有 schema 精确 parity、独立 in-memory schema duplicate-event 导致原子 rollback，非真实 DB 执行、非真实模型。第一阶段真实 receiver executable 同 SDK 链接通过；未启动新 app/签名/权重/真实账号或旧容器。

## 真实独立固定 LIGHT 第二阶段：实际 AppKit 与推理封包（未签名、未启动）

- `local_chat_real_helper.m` 的正常入口只允许独立本机五个测试端点参数（四个 bounded loopback port + 精确 `/private/tmp/axis-offline-probe.<6>/proxy.sock`；均非 prompt、模型路径、账户、密钥或 authority）。`--provision-public-manifest-hex` 是完全分离的已签公开数据自身配置模式，退出前无 UI/XPC/ledger/model。正常启动缺少编译固定 publisher 公钥、正确签名/manifest 或真实参数即拒绝，默认零公钥。
- **真实 helper 是信任边界，源码逐项复审**：AppKit 先显示新独立原生界面；必须实际五项 socket 源码检查都收到 EPERM/EACCES 才允许加载固定运行库/打开 picker，其他 errno 不能替代拒绝。受权实机时独立 QA harness 仍需先后验证五项可连正对照/零额外流量（本轮源码没有独立 harness 实机 evidence，也不将普通端点字符串当权威）。只有 native NSOpenPanel 明确选择固定文件名、只读 NOFOLLOW/NONBLOCK FD、owner/regular/shape/共享锁、内存、真实封包签名，随后完整 SHA-256 才开放原文确认；无路径/FD/模型输入 CLI/environment/API；模型权重不拷贝。文本由 AppKit 用户输入，无外部输入来源，完整 UTF8/UTF16 审查、拒绝保留标记/不可见方向覆盖；任何编辑自动撤回 checkbox；明确勾选+点击「运行一次」后锁定 UI、冻结 exact 字节+digest，唯一 XPC BEGIN（receiver 记录 explicit native owner decision 的前提）；失效/撤销/签名检查失败关闭，不伪造 BEGIN。
- **唯一实际推理与结果**：exact signed new helper↔receiver 每消息 OS code requirement；challenge/ACK/READY 严格方向/nonce/binding/manifest/input/model，receiver 必须真实持久 burn 后派发；helper 只接受与已冻结原文逐字节一致的 dispatch，后台真正调用既有 `axis_run_local_chat_fd`（实际 llama.cpp CPU、固定 FD 重哈希、预算/内存/无网络/无工具、每进程一次、EOG/length），实时 C guard 绑定当前 peer 生命周期、撤销与 deadline；没有生成假答或备用 model。只在实际 C 调用成功且当前授权有效才构造 RESULT，经严格 typed wire 与 receiver 私有 phase3 入真 namespace；仅同连接 commit 的完整结果 digest 相等才显示**完整**原文，未确认不展示部分正文、不重试。UI 关闭/应用终止立即 revoke + cancel；晚来的 worker 输出不发送。真实 preview 只证一回固定 LIGHT，不接正式工作台、真实用户项目或多轮上下文。
- **硬 deadline/关闭权限**：receiver 的 queue timer 仅额外取消，`CLOCK_MONOTONIC` ns 硬截止在每个事件、真实 admission/burn/settle 前、派发/终态 ACK 前复核；Swift 真实批准/claim/burn/settle 的事务开始及提交前同一 phase admission 复核，过期 rollback；已 burn 无终态则取消处理中或重开→unknown，不能重新推理；已真实终态提交但 ACK 丢失则 UI 仍显示未知，不凭猜测显示结果。关闭 lease 也只接受同私有指针/queue/manifest/phase4 才解引用，无测试 fallback。已有单独 journal 普通重开和不可重派不等于密码学防篡改、管理员删除/快照回滚防御；**真实受信只读 recovery API 目前未实现**，下一门单独处理，UI 不直接查真实原生 SQLite/Node 双写。
- **签名和 pre-main 加载收窄**：`local_chat_real_manifest.h` 用 Security `kSecCodeInfoFlags` 强制 `kSecCodeSignatureRuntime`、实际 dynamic self exact requirement、明确运行 bundle 的 strict/all arch/nested resource validation、最小精确 entitlement allowlist，拒 `DYLD_*` environment 及任何非允许 entitlement（包括 get-task-allow、disable-library-validation、allow-dyld-environment-variables），helper 仅 sandbox+user-selected read-only，receiver 仅 sandbox（签名附加身份字段仅精确自身值）。`build-native-local-chat-real-preview.sh` 将 actual native inference 封入固定 `libAxisLocalLightInference.dylib`、已安装 llama/ggml/libomp/CPU baseline plugin；**AppKit helper 和 receiver 的实际 `otool -L` 仅 OS 系统依赖，无 pre-main 模型运行库**。只有真实 helper self/manifest/封包签名和五项 probe 通过之后，验证固定 bundle 内 dylib regular canonical path、owner、same-Team Apple 签名/整个封包 strict+资源身份，再 `dlopen` 固定 path + 精确函数 symbols；禁止任意 plugin/path/env 和 fallback。封包依赖检查只允许 OS、固定 staged loader edges，移除外来 RPATH，全组件无 LC_RPATH。受权实际测试签名必须先逐个签所有 staged dylib/plugin（same Team/无权限扩大/hardened runtime），再内嵌 receiver、最后 AppKit helper；重新核对实际两包 identifier/CDHash/flags/entitlement，离线签真实新角色 manifest，分别自行配置，不覆盖旧 synthetic 容器。若实际资源签名、库加载或 sandbox 权限失败，停而非放宽 library validation。
- **实际验收范围**：真实 receiver/guard SDK链接、伪造/缺失 admission 拒绝、typed wire wrong model/extra 字段、严格 monotonic deadline 无效/相等/晚来拒绝、exact reviewed schema parity 与独立内存 duplicate-event 原子 rollback；脚本通过。完整独立 AppKit/actual C/Swift receiver/llama CPU staged build 与依赖/Info.plist/entitlement声明校验通过。真实本机已安装 runtime 的最大 `LC_BUILD_VERSION minos=27.2`，独立 preview 包据实声明 27.2/arm64（不是正式产品平台承诺，12.0 声明会虚报）；本机观察为 27.2.1。没有真正签名/启动这个新 real preview、读取/选择模型、调用模型、打开真实 ledger 或接触旧 QA 容器/正式应用/账号，不能声称真实 local model 闭环已验收。后续实际签名、原生 PowerBox 与一次由本人明确非私密文本运行需新授权，当前仅实际编译与源码/纯拒绝边界。
