# Mac 本地原生账户 · 签名预检和原生输入/元数据通道

本页记录实际 SDK 构建、源码与 fake presenter 验证。**尚未注册
Flutter MethodChannel / Runner / Xcode target；没有启动窗口、真实
Keychain、实际 profile 内容、用户 Apple 账号或 provider query。**
没有修改现有签名或权限配置。当前 ad-hoc Debug 不能启用。

## 真实运行进程签名预检（只读 metadata）

`AxisNativeLocalProviderPreflight.swift` 只检查运行中的本进程：
`SecCodeCopySelf`、实际 code validity、从 self code 得到的 static
签名信息及 strict nested/all-architecture signature 验证，然后 Apple
anchor + 准确 bundle/签名 identifier/leaf TeamID requirement。
不允许从 renderer 接收签名材料、bundle/path/team/flag 或任意身份。
`SecTaskCopyValueForEntitlement` 核实签名 claims 与本进程的 exact app ID、
app-specific private group（仅自身组）、sandbox/network.client、
TeamID（有值时）一致，且 hardened runtime，拒绝 ad-hoc、debug attach、
JIT、unsigned executable memory、disable-library-validation、DYLD 环境
和 network.server 等不必要权限。实际启用旗标及选定 TeamID 仅来自已经
验签的原生 bundle Info.plist，默认没有启用配置。错误只返回固定 reason，
没有实际 Team/profile 路径、签名材料、证书数据或 entitlement dump。

**看到合法签名和 restricted entitlement 不等于证实 Keychain group
已经受 profile 授权。** 按 Apple
[TN3125](https://developer.apple.com/documentation/technotes/tn3125-inside-code-signing-provisioning-profiles)、
[TN3137](https://developer.apple.com/documentation/technotes/tn3137-on-mac-keychains)
约束，不自行把解码 CMS/plist 或不稳定 DER 结构伪装成授权证明。这里只看
exact bundle 的 embedded profile 文件是否存在，不读任何 profile 内容；
完美签名 metadata 仍返回 `profileUnverified`，没有 production-ready
分支或制造实际 owner 的工厂。纯 fake snapshot 测试同样不会启用。
实际签名 Release candidate、profile 合法授权与另行批准的专用 dummy
Keychain item OS 验证仍是硬门。Apple
[SecTask](https://developer.apple.com/documentation/security/sectaskcopyvalueforentitlement(_:_:_:))、
[SecCode metadata](https://developer.apple.com/documentation/security/seccodecopysigninginformation(_:_:_:))
支持所使用的只读运行进程/签名 metadata API。

## 真实 native-local metadata dispatcher 源码

`AxisNativeLocalProviderChannel.swift` 未来由 Mac Runner 注册为
`axis/native-local-provider-v1`。本次只是独立 @MainActor dispatcher，
不依赖 Flutter/native app target，也不构造实际 store/vault/broker。
默认 availability 为 unavailable（固定 reason），其他调用全部拒绝，
包括启动、前后台和关闭，均无 DB/Keychain/provider I/O。测试只显式
注入前一阶段真实 controller + 临时 SQLite/fake items/fake transport。

- 唯一 scope 从 native controller 的拥有者 ledger 内部读取，不由
  renderer/host 提供新 authority；公开仅本地 scope kind、installation
  ID 和 registry ID（opaque 本地恢复标识），不返回 OS UID、TeamID、
  private group、旧 vault namespace 或 Node runtime/journal。请求
  带当前确切公开 scope 只做比较，不是授权凭据。
- 方法 whitelist：`availability`、`list`、`pending`、`lookup`、
  `begin`、`bind`、`cancel`、`reauthorize`、`disable`、
  `revoke`、`refresh`。严格 exact object/field 集合、固定 operation、
  UUID/账号 ID、整数代际/授权到期；不接受 key、token、ref、余额值、
  renderer confirm、路径、host scope 或任意 provider。列表只给当前
  public account metadata 和已经在 native 进程内验证、仍 fresh 的
  脱敏余额观察；打开详情/status/list/pending/lookup 不发 provider
  请求。历史 receipt 与当前账户状态分开，unknown 不被状态推断。
- 每个 mutation 或 refresh 都须实际 native presenter 明确确认，
  不接受 Flutter 的 bool。确认后再次核对 foreground generation；
  失去前台、窗口关闭、取消或实例关闭废止 outstanding consent，
  无迟到提交。可能已执行的业务失败只返回 unknown，不能从 generic
  error 推断确定拒绝；明确 lookup 才出具 exact historical receipt。
  Bind 还需要独立原生安全输入的 Save 操作，refresh 是单独一次官方
  balance GET consent，不授权推理、账号切换或付费。
- Fake presenter 回调忽略 invalidation 时，旧 generation 确认仍不能
  触发 mutation。正式接入必须在实际 app/窗口 lifecycle 调用
  `foregroundChanged` / `close`；不能仅靠 JS/Dart 页面生命周期。

## 原生 secure sheet（编译，未实际打开）

`AxisNativeLocalProviderSheet.swift` 是独立 AppKit presenter 和
`NSSecureTextField` sheet。仅显式、当前活动/可见 native window +
native alert 确认后才创建绑定会话和 sheet。标签明确为 Mac 本地
账户 scope，显示选中账户、credential generation、申请/意图和授权
期限（不是 Node runtime/journal/项目）。取消、重新授权、停用/撤销
分别解释局部效果及 unknown orphan 不自动删除；余额查询单独说明
仅一次官方 GET、密钥可能有付费能力、不查询其他账号/推理/购买。

显式点击 Save 才可将 native field 在本进程内直接交给 controller
已有 secure-entry coordinator；没有默认 Return 保存、没有读取
剪贴板或 raw key callback/IPC。清空 backing field 与 field editor、
禁用 undo、取消时同样清理；exact handle/timer 检查 expiry，失焦、
窗口关闭/应用退出、lifecycle generation 或当前 scope 变化均令
旧会话失效。实际 OS 可能提交已经发出的保存，unknown 持续保留；
不承诺 RAM 可证明零化，不重试、不自动删除。实际窗口视觉、
键盘/无障碍、锁屏及 platform input 行为需签名候选实机验收。

## 证据与硬门

```sh
bash scripts/native-local-provider-test.sh
```

实际 macOS SDK Swift 编译/链接 warnings-as-errors，10 组 ledger/
controller 旧回归 + 2 组签名预检（perfect fake 尚未授权、实际
self-only disposable CLI bundle 拒绝 ad-hoc/no identity，未调用
codesign，也不启动 AppKit）+ 2 组真实 controller + fake item/transport/
presenter 的 native 元数据 dispatcher。覆盖精确 scope、额外 secret/ref/
确认字段拒绝、native decline、native secure-entry metadata-only
receipt、独立单次查询、撤销历史、失活后旧确认失效、默认关闭和
关闭态。原生实际 sheet 只编译，未实例化。没有真实 provider 或 Keychain。

后续实际签名候选的 native factory：验证 Xcode 生成的真实
TeamID/app ID/profile 授权 app-private group 和 nondebug/hardened Release；
独立用户确认后只验证专用随机 dummy item exact add/read/relaunch/
cleanup（不枚举其它凭据），实际 native UI 与生命周期。只有确认
平台与签名边界后才考虑启用实际 app-private ledger/vault/broker。
真实 DeepSeek key 必须本人新建、在 native secure field 输入并明确
保存；另行明确授权一次官方 balance GET，不调用推理、不自动刷新、
不消费 Work/Codex 额度。Developer Program membership 实际状态未知，
不查询用户账户或证书，不自动购买。
