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
