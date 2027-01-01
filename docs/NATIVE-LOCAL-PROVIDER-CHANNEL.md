# Mac 本地原生账户 · 签名预检和原生输入/元数据通道

本页记录实际 SDK 构建、源码与 fake presenter 验证。**Runner 已注册
默认关闭的 metadata MethodChannel，Xcode target 直接引用 native source；
尚无启用工厂/用户入口，没有启动窗口、真实 Keychain、实际 profile
内容、用户 Apple 账号或 provider query。**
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

`AxisNativeLocalProviderChannel.swift` 由 Mac Runner 的
`AxisNativeLocalProviderFlutterBridge.swift` 注册为
`axis/native-local-provider-v1`。Dispatcher 独立 @MainActor，可无 Flutter
编译测试；生产 bridge 只使用其默认 initializer，不构造实际
store/vault/broker，也不传入 presenter 或 trusted factory。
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
  触发 mutation。Runner bridge 已连接实际 app/window 活动、退出、最小化与关闭通知，
  同步 invalidation；每次 method call 再确认前台窗口状态。当前
  无启用 factory；未来实际已授权候选仍需锁屏及 lifecycle 验收。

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

## Runner inert registration 与 typed Dart boundary

- Xcode Runner target 引用现有九个 Native Swift 原文件及一个 bridge 文件，
  不复制源码、不修改 Info.plist、entitlements、签名设置或现有其他通道。
  在注册阶段只创建不可用的 dispatcher；真正只读 self preflight 仅
  在明确调用 `availability` 时执行。默认/未验证 profile 不触及 native
  ledger、vault、Keychain、sheet 或网络。没有 Flutter workbench 入口。
- `lib/native_local_provider_api.dart` 独立类型化封装，不参与生产 UI；
  明确 availability 给出 ready 的本地 scope 才允许后续单次显式调用，
  每次重新检查同一 scope，严格验证返回 version/source/scope、对象字段、
  UUID/epoch、历史 receipt 与原 action、精确金额字符串、固定来源/currency。
  不接 key/native ref/token，不以状态或列表推断执行成功，不自动重试/
  自动 refresh，错误读取返回 null、可能已执行的结果为 unknown。
- Fake Flutter channel 测试覆盖 default unavailable、scope 更换拒绝、
  malformed/foreign metadata、禁止额外 key/ref、精确余额、丢结果后显式
  read-only lookup、拒绝自动再提交、显式 refresh。实际 SDK Runner
  Swift source typecheck 及一次性 arm64 Mach-O 可执行链接使用现有
  FlutterMacOS.framework（未执行该产物），PBX lint/相对
  路径检查；不安装、不启动 app，不签名。独立 native 14 组测试仍使用
  temporary fixture/fake items/transport/presenter。实际 UI 跨进程/
  Window 交互和 signed profile factory、真实 OS group proof 等仍未验证。

## 普通模型设置已接通只读可用性（2027-01-01）

- `AxisPreferences._modelSettings` 新增「外部模型账户 / DeepSeek 官方 API」真实本机状态行：每次设置路由首次进入模型设置仅一次调用已有 `NativeLocalProviderApi.availability()`，不在打开其他设置时查询，不后台轮询、不调用 list/refresh/provider GET、不开安全输入界面。原生 `AxisNativeLocalProviderFlutterBridge` 的实际默认 unavailable 原因经既有严格 DTO 解析，映射到中文/英文「暂未开放 / 待安全验证 / 待系统权限验证 / 暂不可用」及说明；channel 缺失/坏响应/异常明确未知，不显示零额度、登录成功或假可用按钮。验证 ready 也只代表本机 native setup 能力，不证明已登录、余额或模型可用；本页持续只读，没有点击入口。原 provider factory、权限、Keychain、签名与模型状态均未改变。
- 9项状态展示/普通设置专项均通过，含只在进入模型设置时一次 `availability`、不轮询、无密钥字段、错误闭锁、原有窄窗/候选/目录展示回归。对应四文件 Dart analyze clean。未运行正式 native/签名QA，无真实 provider/账号/凭据/网络。
- 最短真实产品纵切仍按原生单一权威：S1 已存在独立签名 `providerSigningQA` 及实际 profile/组/硬化证明见 2027-01-01工作日志12:00，实际假 item增、独立重开读、删及不存在核验未执行（上次授权卡超时，不能绕过）；该独立不同组不等于正式Axis真实组。之后需实际正式签名/组授权证明、原生可信 factory 和安全 sheet/前后台/撤销/未知行为实机验收。随后本人在原生 NSSecureTextField 输入专用 API key，原生 vault 唯一持有密钥，Flutter/Node只传公开 scope/account metadata（不接触 key 或 native binding ref）；本人另行明确授权一次固定官方 DeepSeek balance GET，native broker 先核同 scope/epoch和授权，再消耗一次请求票据，结果只通过剥离私密信息的余额DTO进入UI。失败/取消/权限不足保持 unknown、不重复网络请求，未知余额不为零。不能以合成流程、只读UI或独立签名证据代替实际官方 GET 验收，也不把可调用 API key 虚称只能查余额。未达真实签名/owner授权仍保持 production gate closed。
