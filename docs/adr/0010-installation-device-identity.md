# ADR 0010 · 安装级设备身份、授权恢复与可辨识机型

日期：2026-12-30。状态：正式产品要求已确认，设计/合成验证阶段，生产迁移未实现。

## 事实与问题

用户指出同一部 iPhone 退出重开后无法进入、Mac 显示同名三个设备、希望显示完整产品型号。可信管理员统计证实三条仍有效同名远程授权；镜像亲自点击已保存授权复现一般连接错误，尚不知 Keychain 返回/恢复预检哪一阶段失败。v1 每次有效新邀请均创建新随机 actor，24 小时 bearer，安装级身份不在协议内；短期二维码不是持久设备身份。同名授权既可能来自一台多次配对，也可能是两部同型号手机，不能凭名字证明相同。不能删除审计历史或使真实不同设备互相冒充，不能以成功扫码代替重新登录验收。

## 角色分离与用户体验

- 设备型号/自定义名称仅用于展示（例如 iPhone 15 Pro Max），来自设备官方已知 hardware model 映射，未知只显示系统通用机型，绝不伪造。禁止序列号/UDID/IDFV作为授权或网络标识。Mac 列表在 v1 明确称授权记录，展示状态、登记与到期时间、仅在需要的辨别信息；同名非同一身份；精确记录撤销仍由本人明确。
- 手机已有授权优先恢复，并以最短清楚的文案区分：无保存、已过期、存储不可读/冲突、加密主机身份不匹配、连接超时、原设备被拒绝；不重复扫描、没有真实确认时不显示成功。真实授权保存必须安全存储且重开可读，不把程序前台内存配对视为持久授权。
- v2 身份采用每个受信 host journal 对应安装实例 P-256 私钥（native Keychain ThisDeviceOnly，优先系统硬件保护；不可导出/非同步，可用性另验），65 字节 X9.63 public key＋SHA256 fingerprint，标准签名（协议明确固定编码），用于签名 host-issued 新随机 challenge 和完整域隔离绑定。签名/挑战绑定实际 scope、过期、目的、待操作 actor、邀请摘要，禁止重放、跨 journal/host/用途。
- 新安装首配对必须显式受信管理员邀请和用户确认；唯一 installation fingerprint 绑定 active actor。重复持有同密钥且已有有效授权应提示已登记并使用现有授权，不自动创建第二 actor/返回 bearer；必要时管理员明确发起精确轮换，证明同一私钥且旧 actor 未撤销、journal 身份匹配，则原子旋转 bearer、保持同 actor/idempotency receipts，旧 bearer 立即无效。任何不确定提交先查证，不自动重试。
- 丢失私钥/重新安装/撤销旧 actor：不允许名称或新密钥证明旧身份。只能明确受信管理员授权新身份/替换、旧记录保留审计，旧 outbox scope 独立，禁止把未知外部动作归属于新 actor 或自动重发。
- 旧 v1 记录没有 installation 证明。仅当原 v1 bearer 经当前 host 验证且同时证明新安装私钥、管理员明确批准指定一条旧 actor，才添加绑定；否则保留独立历史，后续由用户确认精确废弃哪条授权。不能批量自动撤销或按名称合并。新增 registry/迁移持久化事务及反回拨；失效、撤销、重复并发、丢响应、替换/轮换均失败关闭。

## 验收与实施顺序

1. 原生安全凭据存取/恢复诊断（无需记录真实 token）、设备模型映射与清楚的桌面授权记录，客户端同一授权重开实测。现有设备不擅自撤销；无效授权只给新的精确操作说明。
2. 隔离合成协议：新/原 actor、同名不同 key、同 key 并发、过期/错 scope/签名/重放、明确轮换及旧 bearer 无效、丢密钥、旧 v1 指定绑定、旧 outbox 原 actor 不改变等门槛；跨进程/事务和 SQLite schema 迁移另外测试。保持 v1 LAN 与 v2 路径明确分离，默认拒绝未知版本。
3. 经独立安全审查才集成 host 与 iOS native 生成/签名、真实 Keychain、pin 及持久 registry；同一 iPhone 退出/重开、网络切换、非同型号两台、同型号两台、解除/重新配对、续期/轮换及后台状态均真实验证。若原生权限或无法恢复需要人类授权，集中验收，不让用户反复扫码操作。
4. 正式异网应使用相同的身份、日志和审批契约（见 ADR0009），与当前 LAN-only 诊断独立，不开放 Mac 公网入站。

此 ADR 没有引入真实权限扩张、修改 Keychain、重置现有账号、部署或真实引擎调用。架构需与后续协议实现和独立复审对齐。

## 11:20 隔离协议证明（不接产品）
新文件 services/host/remote_device_identity_contract.mjs、tests/remote_device_identity_contract.test.mjs 使用内存 SQLite 和真实标准 P-256 签名验证（raw IEEE-P1363 64 bytes），7/7 独立复跑通过。当前证明以随机短时一次性邀请作为签名 challenge；精确签名 transcript 使用 domain、mode/target、endpoint、TLS pin、runtime/journal、邀请哈希/过期、公钥和展示名换行分隔 UTF-8、无末尾换行。证明同 key generic duplicate 拒绝、相同展示名不同 key 仍分别登记、显式 rotate 同 actor 旧 bearer 失效且回执保留、同 journal 换 endpoint/pin 需要重新确认证明、撤销 tombstone、v1 指定有效 bearer+key+管理员 bind、过期及回拨失败关闭。区分 immutable device.createdAt 与 credentialIssuedAt，后者和 expiresAt 是新一轮24小时授权，绝不能继续用 v1 授权记录的创建时刻规则。
未做生产持久数据库 migration、实际 iPhone 安装私钥/签名、公开 challenge 路径/限流/admin 证明接入、丢失私钥的新 actor 原子替换、多进程并发、真实钥匙串复启、实际旧设备清理或旧 outbox 迁移。先独立交付可验证的协议证明，再按照威胁模型和 native/host 精确兼容测试整合。

### 11:25 持久 registry 边界验证

新增 `services/host/remote_device_identity_registry.mjs` + 两个独立测试/worker 文件，沿用真实 AxisStore 已有设备、metadata scope 和工作台回执结构。先由可信调用者确认一致私有备份再添加收敛的身份表/持久 schema marker；打开已迁移库校验表/marker与行，缺失/损坏失败关闭，不静默重建 tombstone。独立两个 SQLite 连接并发同 key 登记只一条 actor；竞争同 generation 的 rotate 仅一条成功；旧 bearer、旧 scope 拒绝，原 actor 回执可通过新 bearer查证，触发器故障回滚不留幽灵记录、不消耗旧 bearer。遗留同名绑定必须指定有效旧 bearer + 管理授权 + key proof。根复跑3套共24/24（新增8持久、7前述合成、9既有隔离 bridge）通过。
未接真实 host route、锁/备份调用/生产迁移、native 私钥和证明。明确旧 v1 路由仍可创建独立 actor，说明**还没有实际消除重复配对**；未来需明确协议广告/拒降级兼容策略、已绑定原 actor 的凭据轮换与存储、故障边缘及实际实机验收，不能靠隐藏旧记录声称完成。

### 11:33 v2-only 真实回环 HTTPS 隔离桥接

独立 opt-in `pairingVersion:2` lane，`POST /api/remote/pair-v2` 仅 enroll/rotate，无 Authorization；`POST /api/remote/bind-legacy-v2` 专门用于当前 v1 bearer 与管理员指定目标，在事务内再次核对；两者要求正确 X-Axis-Journal-Id/frozen scope。public health 标记 synthetic-remote-tls-v2、history-v1 + enrollment-v2；v2 拒绝旧 pair 路径、未绑定 v1 bearer 普通业务及未知版本，默认 v1 不接受 v2。所有新配对共享限流容量、不能用另一条路绕过；固定拒绝代码不泄露真实异常。现有 v1 默认未改变。根独立复跑54/54（7新增 v2 HTTPS、持久/合成身份和既有 v1/transport/limits/bridge/pairing）。真实 loopback TLS + 临时 SQLite 的原 actor/回执连续、错误身份/证书/模式/版本/过期/限流、数据库故障均验证。未在实际 listener/admin/helper/default runtime 接入，未给手机 v2 credential schema/握手、备份与实际授权确认，未修改现网三条 v1 授权。不宣称正式去重已修完。

### 11:34 iOS 原生签名契约与跨语言证明

新增独立 AxisRemoteInstallationProof.swift、原生 Swift fixture、Swift↔Node crosscheck 和 verify hook，未注册到正式 app target/channel。严格 v2 invitation map、公钥 X9.63、P1363 原始签名、精确 Unicode/UTF-8 transcript，无隐式规范化。显式已核实 host scope+邀请+名称+新 key 许可绑定，注入可信存储：确凿 absent 才可创建，已存在/读取失败/不确定/重复 add/rotate 缺 key 一律不覆盖、不创建替代，签名前后读取同持久公钥并本地验证签名；时效及回拨拒绝。生产默认要求 Secure Enclave ThisDeviceOnly 保护的可信 adapter，不允许 synthetic software 作为实际 fallback。根独立复跑2类 Swift合成+Node3/3：实际 CryptoKit 验证 Node proof、Swift 发出证明被现有 Node registry 消费、错 scope/target/mode/name/key/expiry/replay 拒绝。iPhoneOS arm64 iOS15 SDK 类型检查通过。
仍须实际设备安全存储 adapter（非同步、不可导出、精确权限及真实重启验证）、raw JSON duplicate/noncanonical intake、可信 UI 确认、native channel/transport、Dart v2 credential auth/store及 Mac admin 路由提供。纯合成证明不代表已有手机身份或旧记录迁移完成。

### 11:38 安全硬件密钥存储 adapter（独立，真实硬件待验）

采用 CryptoKit SecureEnclave.P256.Signing.PrivateKey 的不透明加密 representation（非原始私钥，不可移到别的 Secure Enclave 解密），通过单一 Generic Password Keychain item 的 service+journal哈希 account+app私有 access group+non-sync 唯一键实现原子 add-only，ThisDeviceOnly/when-unlocked。裸永久 SecKey 的 applicationTag 不能单独确保原子唯一，故不采用易重复项的写法。不触及真实钥匙串。新文件 AxisSecureInstallationKeyStorage.swift、独立 fake API/ephemeral P256 测试和 verify hook。根独立3组测试和 iPhoneOS SDK typecheck PASS，验证精确属性、错 namespace、不透明记录/公钥核对、已锁/不支持/未知结果不放宽、不可软件降级、add重复及不确定保留原项、读回与替换竞态。参考 Apple [Storing CryptoKit keys in the Keychain](https://developer.apple.com/documentation/cryptokit/storing-cryptokit-keys-in-the-keychain) 与 [kSecClassGenericPassword](https://developer.apple.com/documentation/security/ksecclassgenericpassword)。实际返回属性（例如 non-sync Boolean 及可能由系统带来的 accessControl 表示）、签名 app 私有 access group、protectedDataAvailable 正确时序，仍需真实设备验证。未接 app target/channel 或在真实机器生成/读取密钥。

### 11:40 主机 opt-in 生命周期与管理员 proof

真实 disposable host 验证通过：默认 `enableEnrollmentV2:false`（实际 CLI、旧启动路径未启用），显式可信配置才能宣告 remote-control-v2。本机 HMAC proof 仍绑定 runtime/journal/instance/nonce/action/params；prepare-v2 [true,2] 必须已关闭远程监听、当期 admin 确认、实际 runtime OS lock 和一致私有 VACUUM INTO 0600备份、fsync 文件/目录后才迁移；start v2 [interface,address,port,true,2]、invite v2 [true,2,mode,target] 精确绑定。迁移/备份失败不生成 marker/table，已消费 proof 不能重用；已迁移 journal 拒绝退回 v1，即使下次 default-disabled 也不隐式降级。真正回滚只能受控使用预迁移备份，已在独立副本证明旧 v1 仍可用；旧二进制降级防护、真正迁移/回滚批准和生产发布待验。默认 v1 请求/状态和常规首启不变，helper 显式依赖清单增加必要模块，未实际重新安装或开真实 v2 listener。根复跑75/75相关 Node tests（6新 lifecycle/control + 前述 durable/pair/transport/旧 v1/packaging）。

### 11:41 Dart 版本/设备签发时间严格契约

新独立 remote_enrollment_v2.dart + test：严格 compact JSON（roundtrip 拒绝重键、精确字段/版本/类型与合法 v4 actor/base64url）、显式 v2 capability/已核验 native pin scope、先已知身份/一次性显式请求、旧 bearer 仅 exact legacy bind path、同 actor rotate/bind 保持创建时间，credentialIssuedAt+24h 分开、scope/原生公钥指纹/凭据记录核对；拒绝未知/降级/自动重新配对。负责人复跑6/6 PASS，Node 固定向量与 Dart digest/fingerprint 一致。未替代真实 native P-256 验证/TLS attestation、实际已认证 actor snapshot、持久化/UI，未接 production wire。

### 11:50 原生 v2-only pinned HTTPS enrollment session

原生 AxisPinnedRemoteTransport 新增 immutable opt-in enrollmentV2 lane，existing Flutter channel 仍固定 default .legacyV1，不引入旧通道降级。新版 lane 仅 public health/identity 与精确 pair-v2 / bind-legacy-v2，无普通工作台业务路径；两者 journal header、先公有 preflight 无秘密、确认前后 pinned scope/health、sign proof/旧 bearer 必须针对原 scope 和 actor、单次提交，POST 后任何不确定不自动重复、无 HTTP/redirect/fallback；receipt 与实际 actor state/安全存储分开。新 typed native enrollment session 未注册 app；严格原始 JSON escaped/duplicate 解析及回执绑定、整体 deadline/close/late 处理。根复跑 Swift3合成、真实 iPhoneOS SDK typecheck、实际 disposable v2 HTTPS fixture3/3；独立 Agent 既有 v1 native channel/scope 与真实 v1 TLS 12/12 PASS。现有实机恢复 A0/B1 v1 亦已过。正式 v2 仍需实际受控持久凭据的读取/签发后保存、native proof/channel可信UI、v2 普通 authenticated workspace route lane & actor-state verification、Mac 版本门与真实设备绑定迁移；不能把当前 enrollment-only session 直接当完整客户端发布。

### 2026-12-30 12:00 · 防旧二进制降级与独立认证只读通道

显式 `prepare-v2` 备份后同事务设置 `PRAGMA user_version=3` 和精确身份表、marker；普通 V1 / 预迁移备份留在2。三者不一致拒绝打开、不自动重建。上一版提交的实际 Host 在独立临时库测试确拒3、打开备份2；新版重开3。旧 V1 remote issuance/bridge 也拒绝3，真实运行库未动。恢复旧版只能由所有者明确选择恢复预迁移备份并承担迁移后新增数据损失，不自动回滚。

`remote-device-list-v2` 独立本机 HMAC `[2]` 只读，必须已准备3；`createdAt` 与 `credentialIssuedAt` 分离，按主机观测时间显示 active/expired/revoked 授权状态，不是在线；不传输密钥/凭据，历史同名不合并。原生 authenticatedReadV2 lane 仅允许精确已验证 GET state，独立于 enrollmentV2 和 V1；真实合成 TLS + Swift 原始 state 到 Dart parser 互操作通过。Dart 管理/读取契约、隔离安全 vault（8代只增记录、同 actor 与 key、v1 从不读取或覆盖）测试通过。未接入真实 UI/Flutter channel，不启用 v2。24 小时 bearer 与长期安装授权/安全续期/有限代际回收是后续明确产品设计门。
