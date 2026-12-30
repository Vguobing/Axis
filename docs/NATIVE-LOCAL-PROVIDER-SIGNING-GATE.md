# Mac 本地账户 · 下一道实机签名门

**状态：方案，未执行。** 不检查现有 Apple 账号、会员、证书、钥匙串、实际
profile 内容；不签名、不申请证书、不登陆、不启动、不安装、不购买。
当前 Axis 的 macOS 原生账户通道已经注册但保持 unavailable；没有生产
可用工厂。本文不批准实际操作，签名及独立的 OS 测试须另行得到用户同意。

## 给用户的操作清单（待集中验收时使用）

目的：只让 macOS 确认可由自己签名的 Axis 使用它专属的系统安全存储。
此时不需要 DeepSeek 密钥，也不会调用模型、充值或读取你已有的密码。

1. 在 Mac 打开 Xcode → Settings（设置）→ Apple Accounts（Apple 账户）。
   如果已登录，无需重复登录；若未登录，可由你在 Xcode 自己填写 Apple
   账号和验证码。不要给 Agent 发送 Apple 密码、验证码、签名私钥、
   证书导出文件或 profile。
2. 看是否有已有的 Team（开发团队）或 Personal Team（个人团队）。只告诉
   我属于哪一种即可，选择团队时由你确认是自己的／已授权的团队。
3. 暂时不用购买 Apple Developer Program，也不要随意创建、删除或撤销
   证书。我们先用现有的授权，检查隔离候选是否具备所需能力；如需注册
   App ID、设备、创建证书或 provisioning profile，先说明具体变化，再
   让你决定，不能自动申请或收费。
4. 如果团队和 profile 条件满足，批准一次明确的 Keychain 假数据测试：
   保存一条刚生成的测试数据，退出、重新打开隔离测试程序，确认可读，
   再删除同一条测试数据并确认已删除。不是扫描密码库，不读取既有密钥，
   也不是连接真实账户。测试结束再决定是否启用真实账户能力。

[Apple 账户与 Personal Team](https://developer.apple.com/help/account/basics/about-your-developer-account)
说明个人账户可在 Xcode 进行本机设备测试，有定期重新配置的限制（该页列出
7 天期限等限制）；实际 macOS 隔离候选的 capability 和 profile 是否符合
要求仍需确认。[macOS capabilities](https://developer.apple.com/help/account/reference/supported-capabilities-macos)
按会员和证书类型区分 capability。本方案不预先保证 Personal Team 可
取得所需 profile，也不假定用户已经付费入会。

## 工程阶段 S0：当前差距

检查的仅是项目源码：

- Runner 的 AppInfo.xcconfig 固定 `com.axis.local.axisClient`；当前工程设置
  仍存在 ad-hoc `CODE_SIGN_IDENTITY = "-"`、Automatic signing 和空的
  provisioning profile specifier。
- Release entitlements 有 sandbox、用户选择文件只读、app-scoped bookmark
  和 network.client，没有受 profile 授权的 app ID / keychain group。
  Debug/Profile 另有 JIT 和 network.server，不符合本账户功能安全门。
- 当前代码的 self-only preflight 只读自己签名及 entitlement claims。
  即使完美签名元数据、embedded profile 文件存在，也返回
  `profileUnverified`；无生产 ready 分支，不构造 ledger/vault/broker。
- Apple 的 [TN3137](https://developer.apple.com/documentation/technotes/tn3137-on-mac-keychains)
  和 [TN3125](https://developer.apple.com/documentation/technotes/tn3125-inside-code-signing-provisioning-profiles)
  说明使用 data-protection Keychain 的 access group 受 entitlement
  和 provisioning profile 限制；仅显示签名 claims 不能代替实际授权。

## S1：隔离的签名开发候选（owner 授权以后）

选择已有 Apple Development 团队，避免为本阶段立即付费或将实际 Axis
覆盖为新签名版本。先在独立临时工程/候选产物目录做最小 native app，
不带 Flutter、host、插件、用户 DB、provider 客户端或真实账户入口。
候选代码仅有自签名检查、唯一假数据测试和清除测试项。显示为明确 QA
名称，绝不安装到 Applications/Dock，也不通过已安装产品的名称启动。

针对 **实际生产组** 的证明要求隔离候选的 signed bundle id 精确等于
`com.axis.local.axisClient`，app-specific access group 精确等于
`TEAM.com.axis.local.axisClient`。必须让 owner 确认同一身份的候选用途；
最小 QA 代码无 Application Support / user DB 读取逻辑，同宿主只触碰自己的
唯一测试项。同 bundle id 可能引起系统 app/container 识别冲突，因此首选先采用另一个
专用 QA bundle/profile（只验证机制；绝不据此声称已证明实际生产
group）；实际同组测试须另外明确授权、不带 ledger/DB 路径访问，或另行
批准隔离 macOS 用户。实际同 id 候选不要由
LaunchServices 按名称打开，使用明确路径和经过审核的测试运行方式。
若团队无法合法使用该 App ID、或 Xcode 试图产生冲突，则停；不自动改
生产 bundle id、不撤销任何已有签名身份和权限。

| Xcode Build Settings / capability | 隔离候选的目标 |
| --- | --- |
| Configuration | Release（非 Debug/Profile；不附加 debugger） |
| SDK / deployment | macOS SDK；沿用项目最低 macOS 12.0 |
| CODE_SIGN_IDENTITY | Apple Development（不是 "-" 或 ad-hoc） |
| DEVELOPMENT_TEAM | 用户明确选择的已有 Team；不写死私人 Team 到公开仓库 |
| CODE_SIGN_STYLE | Manual + 现有可用的准确 PROVISIONING_PROFILE_SPECIFIER；若只支持 Automatic，须用户明确批准所需创建/更新，不能自动执行 |
| ENABLE_HARDENED_RUNTIME | YES |
| CODE_SIGN_INJECT_BASE_ENTITLEMENTS | NO；避免被 Xcode 注入 debugger entitlement |
| CODE_SIGN_ENTITLEMENTS | 独立 QA entitlements 文件；不改 Runner Release/Debug 文件 |
| PRODUCT_BUNDLE_IDENTIFIER | 真实组测试时精确 `com.axis.local.axisClient` |
| app identifier | `com.apple.application-identifier=TEAM.com.axis.local.axisClient` |
| keychain-access-groups | 单一 `TEAM.com.axis.local.axisClient`；使用 Xcode 展开时须核对真实 AppIdentifierPrefix 与 TEAM 完全一致 |
| Team entitlement | 如有，必须与签名 Team 完全一致 |
| Sandbox / network.client | true（现有 shared preflight 要求；QA 源码没有网络实现） |
| 附加权限 | 无 network.server、get-task-allow、JIT、allow-unsigned-executable-memory、disable-library-validation、DYLD 环境或 debugger entitlement |
| Signed Info.plist | 仅在隔离候选中明确设置 `AxisNativeLocalProviderEnabled=true`、`AxisNativeLocalProviderTeamID=TEAM`；实际生产仍关闭 |

如 Xcode 生成 profile 与签名 app identifier 或 access group 不匹配、
AppIdentifierPrefix 与 TEAM 不同、自动注入调试权限、profile 过期/未授权、
或没有 profile，保持失败关闭，不隐藏错误或通过改 preflight 使其成功。
不要执行带 `-allowProvisioningUpdates` 的 unattended 命令，不自动创建
开发证书、设备、App ID、profile。可检查 Xcode 生成产物的代码签名与
entitlement metadata，输出固定结果类别，不记录实名证书、Team、
profile 内容或设备标识；现有已安装产品不重新签名。生产签名开发计划
及签名后 Flutter Release runtime 兼容性是另一步，不以此小程序替代。

官方依据：
[Build Settings](https://developer.apple.com/documentation/xcode/build-settings-reference)、
[配置 Keychain Sharing](https://developer.apple.com/documentation/xcode/configuring-keychain-sharing)、
[配置 Hardened Runtime](https://developer.apple.com/documentation/xcode/configuring-the-hardened-runtime)、
[诊断 entitlements](https://developer.apple.com/documentation/bundleresources/diagnosing-issues-with-entitlements)、
[禁止 debug entitlement 的说明](https://developer.apple.com/documentation/security/resolving-common-notarization-issues)。

## S2：实际 OS 私有组授权（另外授权具体测试，不读取真实密码）

Apple 提供的可依赖接口分成两层：

1. 本进程自证：`SecCodeCopySelf`、`SecCodeCheckValidity`、`SecCodeCopyStaticCode`、
   `SecCodeCopySigningInformation`、`SecStaticCodeCheckValidity`、`SecTaskCreateFromSelf`、
   `SecTaskCopyValueForEntitlement`。验证自己实际签名、Team/app identifier、
   code requirement、实际 task entitlement 与 exact group；验证 embedded
   profile 存在；不接受 Dart/Node 提供的身份信息。核对 staged artifact 的
   exact code identity 和 profile 适配，不使用其他 app 的证明。
2. OS 授权实证：在通过元数据门且用户批准一次有限假数据测试后，
   `SecItemAdd`、`SecItemCopyMatching`、`SecItemDelete` 仅对新建的唯一
   dummy 运行。Apple 说明 access group 不属于 app 时，明确 add 会拒绝
   （[errSecMissingEntitlement](https://developer.apple.com/documentation/security/errsecmissingentitlement)）。
   `SecTask` claims、CMS 解码、profile 文件存在、候选启动或 code signature
   单独通过都不是该行为的证明；不依赖不稳定的 DER 解析实现 profile
   授权判断。当前 preflight 保持失败关闭，开发 QA 与生产授权判定须分离。

唯一假数据测试采用固定专用测试 service，例如
`com.axis.local.provider-signing-qa.v1`，与实际 vault service 不同。
account 是本次本机生成且提前持久化 exact recovery metadata 的随机 UUID，
data 只使用本次随机测试 bytes（不是真实 key）；跨重启只保留数据的
SHA256 比对值、exact dummy selector、候选身份见证及测试阶段，不保留
raw data、任何用户凭据、profile 原文、证书或画像。测试选择器严格不可
由 renderer/命令行传入任意 service/group/account：

- class = generic password，`kSecUseDataProtectionKeychain=true`，
  `kSecAttrAccessGroup=TEAM.com.axis.local.axisClient`，
  `kSecAttrSynchronizable=false`，
  `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`（add），固定 service + 唯一 account。
- 先生成并持久化本次 exact marker，再 add-only；如果 duplicate、权限拒绝、
  locked、其他 OS 错误或结果未知，绝不覆盖、更新、枚举或尝试默认组。
  同一次试验不自动重新 add。对正面结果，用 exact class/service/account/
  group/synchronizable/data-protection query 和 match-limit-one 返回
  本测试项属性与数据，由 native 比对精确条件和 hash，不输出 data。
- 明确确认后退出候选并从同一审核过的 staged executable 重新启动，再
  运行同一 exact read，确认可恢复及属性正确；不重建实际数据库或查询
  既有账户。测试取消/关闭后的迟到结果不成为生产授权。
- revoke/cleanup 仅删除本次 exact selector。删除前验证是已确认创建的
  本测试项或按恢复 marker 核对该项 exact 属性及 digest。绝不因为
  duplicate、名称前缀或 uncertain add 直接宽泛删除；不执行 all/search
  或 fallback。重复 exact read 必须明确返回 item-not-found 才标记清理
  完成；如权限/锁屏/进程取消导致未知，保留可恢复的本测试 marker，
  报告待用户确认清理，不允许自动重试或制造第二个测试项。
- 可在隔离试验中确认负面结果：无上述证明的 ad-hoc/错误 group/
  debugger/锁屏／失焦取消 -> fail closed；测试不能通过其他真实 group
  搜索来验证权限，也不能模拟生产设备上的外部认证。
- QA 只输出阶段、固定 verdict 和 scrubbed OS error 类别（如
  missing entitlement / item unavailable / unknown / cleanup verified），
  不把 raw OS exception、实际 private group、signed profile 或秘密发到
  Dart、host、聊天、公开 Git。

参考
[Data Protection Keychain](https://developer.apple.com/documentation/security/ksecusedataprotectionkeychain)、
[明确 access group](https://developer.apple.com/documentation/security/ksecattraccessgroup)、
[Keychain 可访问性](https://developer.apple.com/documentation/security/restricting-keychain-item-accessibility)、
[WhenUnlockedThisDeviceOnly](https://developer.apple.com/documentation/security/ksecattraccessiblewhenunlockedthisdeviceonly)、
[SecItemCopyMatching](https://developer.apple.com/documentation/security/secitemcopymatching(_:_:_:))。
app-specific group 不是防止同一签名团队有意将其他 app 加入该组的保证，
也不抵御签名私钥被攻破；本方案只给当前 app 这一组，不给 Node/手机/其他
helper，且不能用开发证书测试结果替代分发签名的验证。

## S3：随后实现什么（目前仍未批准启用）

本轮已补齐专用 profile/OS proof QA 源码、fake tests 和真实 SDK
编译验证（未签名、未运行真实候选）：
- 保留现有 `AxisNativeLocalProviderPreflight` 的实际 metadata 抽取和 strict
  检查，但生产 `profileUnverified` 不变；新增 `AxisProviderSigningQA.swift` 与
  `AxisProviderSigningQACandidate.swift`，精确 selector/持久 marker/recovery。
  没有 profile CMS parser、生产权限 bypass 或 Runner source 注入。
- 后续需要审核过的 dedicated fixture/签名 target 才允许上述真实 OS
  dummy 操作；不能把 fake result、已重启 QA 的成功布尔值、普通文件、
  Flutter 参数、某个签名证书指纹或 profile 解析结果作为 production
  owner 授权。QA proof 不可移植到另一 artifact/team/user/群组。未来
  production factory 须绑定当前运行进程、明确签名/profile 和前台；
  在独立审批后，仅从实际被批准的 exact protected OS operation 形成
  本进程的 native evidence。没有已验证 evidence 前仍 unavailable，
  不自动在启动时创建/扫描 dummy 或访问真正 vault。
- 签名后的正式 Runner 另做无真实数据的启动/secure sheet/用户确认、
  AppKit 生命周期、锁屏/失焦、恢复与退出验收；不能从单一 QA 应用结论
  推断整个成品可以运行。之后再让用户自己在原生安全框内输入专用
  DeepSeek key，另行明确授权一次官方 balance GET；不发送到聊天，
  不执行推理，不购买、不自动刷新。API key 不能被虚称为只读额度 key。

## S4：公开分发是不同事项

本机 Apple Development 验证不等于公开发布签名或 notarization。
面向外部 macOS 直接下载分发，应重新核验 Developer ID Application、
相应 profile、hardened runtime、完整嵌套签名、notarization 和 Gatekeeper；
经 Mac App Store 的审核/分发是另一条路径。Developer ID profile 对
restricted entitlement 仍有独立授权要求，不能拿开发 profile 偷换。
官方 [Developer ID certificates](https://developer.apple.com/help/account/certificates/create-developer-id-certificates)、
[分发签名](https://developer.apple.com/documentation/xcode/creating-distribution-signed-code-for-the-mac/)、
[notarization](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution)。
Apple [会员费用](https://developer.apple.com/help/account/membership/program-enrollment)
目前列明 Apple Developer Program 为每年 US$99（当地货币有差异）。
用户有无现有会员未查；没有授权购买、自动续费、申请 Developer ID 或
公开发布，本阶段不要触发任何一项。

项目现有相关工程记录：
[NATIVE-LOCAL-PROVIDER-CHANNEL.md](NATIVE-LOCAL-PROVIDER-CHANNEL.md)、
[NATIVE-LOCAL-PROVIDER-ACCOUNT.md](NATIVE-LOCAL-PROVIDER-ACCOUNT.md)。

## S1-A：专用不同 identity QA 候选源码已备好（尚未签名）

当前可复用的候选固定 **`com.axis.local.providerSigningQA`**，只接收从
self SecCode/签名 Info/实际 task 取得的 Team 与 code hash，scope 为
`TEAM.com.axis.local.providerSigningQA`。它没有生产 bundle id/group
开关。上述 S1 表是实际最终同组 proof 的目标；本阶段不同 identity 候选
还要更窄：只允许 exact application identifier / 单一 group /
sandbox / 如存在的 exact team entitlement，**明确无 network.client 或
network.server、文件选择、bookmark、app group 及其他权限。** 没有
网络、Flutter、Node、provider、生产数据、任何账户读取逻辑。

- `AxisProviderSigningQA.swift` 可不带实际 SecItem 实现直接编译测试。
- `AxisProviderSigningQACandidate.swift` 在普通构建完全为空。仅将来
  独立 QA target 明确编译定义 `AXIS_PROVIDER_SIGNING_QA_CANDIDATE`、
  签名 Info 内 `AxisProviderSigningQAEnabled=true`、
  `AxisProviderSigningQATeamID=TEAM`，精确非 ad-hoc Apple anchor +
  Team/identifier、hardened、实际签名/task entitlement、合法用户
  context、embedded profile 存在均通过时，才可进入一阶段 native
  NSAlert。实际 group 授权仍由那一次明确批准的 fake item OS operation
  验证，不从 Info/profile 存在推出授权。无 argv/env/renderer/group
  override、无需真实 API key、无生产 ready factory。
- 每次显式启动最多进行一个 native consent stage（取消默认；确定按钮
  无 Return shortcut），必须退出再打开独立候选。精确 QA sandbox
  Application Support 下固定专用叶目录；只在首次 consent 后创建，
  不读取生产数据路径。持久 marker 文件 0600、directory 0700、
  physical path + descriptor + owner + directory device/inode + exact
  code/Team/UID digest、目录 flock；canonical marker 日期无关，独立
  run UUID 证明后续 read 不是同一候选 invocation。进程级 crash
  recovery 使用写前 claim、exclusive initial file publication/atomic
  replace、fsync file+directory，不声称抵御恶意同 UID rollback、
  完全断电或签名私钥盗用。单一 marker tombstone 不自动删除重建。
- `addClaimed` 先持久化新随机 selector 和 synthetic bytes digest，
  然后调用一次 add（add-only）。`added` 或加后未知仅允许明确、不同
  run 的 exact read；检查当前 digest、service/account/group、
  non-sync、device-only 属性。明确 duplicate 终止，不 lookup 或
  删除。删除前重新 exact read 再确认相同 digest/属性，写
  `deleteClaimed` 才调用一次 delete；delete 报告成功或未知之后均
  只允许显式 exact read-not-found。未证明 absent 仍 unknown，禁止
  自动重复删除/重建、枚举或 fallback；不能清理的 marker 保留。
- 实际 adapter 附非交互 `LAContext`，group 非空且每个操作 exact
  service + UUID + class + Data Protection + non-sync。读限制为 one，
  仅返回本次 fake item attributes/data，比较后不输出 raw。未来真实
  signed QA 仍需验证 macOS Security 回传属性形态、NSAlert 激活/取消、
  lock/quit 等实际平台行为；目前无法保证候选已获实际 profile 授权。

验证命令（只运行 fake executable 与临时 marker，候选宏只 typecheck）：

```sh
bash scripts/native-provider-signing-qa-test.sh
```

实际 SDK warnings-as-errors 编译链接 fake tests、7 组 PASS，包括真实
子进程在 add/delete dispatch 后退出并由另一进程重新打开 marker，
拒绝重放、独立 read/cleanup 凭证、no duplicate cleanup、损坏/缺失/
copy/竞争/symlink 拒绝，以及 pre-dispatch marker 干扰零 add。
另用 macOS 12 SDK minimum target 对候选宏真实 Security/AppKit API
typecheck PASS（不生成或运行真实候选 executable，不签名）。
没有 stager 自动生成签名配置或申请 profile；后续在 owner 选择已有
团队且明确授权后才搭建隔离 Xcode target。真实生产 group 验证是后续
独立 gate，不能把此不同 identity QA 结果当作真实组 proof。
