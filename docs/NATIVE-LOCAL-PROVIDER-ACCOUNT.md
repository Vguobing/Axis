# Mac 本地原生账户 · 单一账户权限源

本版是准备接入正式 app 的**真实 Swift 本地权限和元数据实现源码**，
目前没有注册 Runner / MethodChannel / UI，也没有配置签名或启用真钱包、
真实 provider、Keychain 或用户数据。当前 ad-hoc Debug app 仍不能接受
账户密钥。后续独立签名、用户授权和真实 native UI 验证不可跳过。

## 范围与身份

首次外部账户产品只面向 **Mac 前台、本地余额查询**。账户台账唯一权威
是 app-private native SQLite，Node host 不持有 provider key 或 opaque
native identifier，也不管理这个账户的状态。没有后台轮询、手机端公开、
模型选择或推理。此前验证过的 Node/Dart recovery-v2 fixture 是工程参考，
不是同一账户的第二权威，不启用其假数字或 HTTP 能力。未来宿主机执行、
跨设备或后台接入需要独立授权映射和可信 peer 设计。

- 原生 scope 明确标记 `mac-local-provider-registry-v1`，由本机私有
  installation ID、registry ID、实际 OS UID、本机签名 team/bundle 组成；
  不读取 Flutter 的 host claims，更不虚构 Node runtime/journal。
- 已有 Swift vault/broker 协议的旧有两个 scope 字段只通过明确的
  **私有域分离适配器**复用：从 local installation/registry ID 分别计算
  `axis/native-local-provider/install/v1` 与
  `axis/native-local-provider/registry/v1` 命名空间摘要。该摘要仅用于
  原生 vault 内部记录隔离，不是 Node host 身份，不出现在公开 DTO、
  host/手机/配对协议、日志或未来界面。原有 host fixture vault API、
  secure-entry coordinator 和 broker 源码均未修改。未来原生输入界面须
  改用本地账户 scope 标签，不能显示旧 fixture runtime/journal 标签。
- 纯 `AxisLocalProviderSigningFacts` eligibility gate 要求显式功能启用、
  真实有效签名、hardened runtime、无 debugger attach、exact TeamID、
  bundle/app ID 和 profile 授权的 app-private Keychain group。当前没有
  实际采集这些事实的正式工厂；普通 controller 默认 unavailable，
  查询可用性、前后台或关闭均不打开 DB、不读 Keychain、不调用网络。
  测试的 fake facts / fake item API 是受信注入，不是实际签名材料或
  用户资料。

## 原生私有登记库和恢复

`AxisNativeLocalProviderLedger.swift` 使用原生 SQLite3。明确授权 setup
后才在指定的、已经存在的 private directory 建立固定文件
`scope-v1` 和 `accounts.sqlite`；create 要求空目录。Exclusive creation、
600 files/700 directory、原始目录与 DB device+inode witness、
固定 marker/UID/team/bundle、文件和父目录 fsync。open 要求 exact
existing files、严格 schema/version/metadata、WAL/FULL 与 foreign keys，
不接受替换（即使字节一致）、缺失文件、旧版本迁移或其他任意 DB；
正常 SQLite WAL/SHM 辅助文件只允许在该私有目录。每个事务复验文件
身份、durability 和 schema，持久 clock high-water；查询回滚时钟失败
关闭但不写数据库，写操作检测回滚则持久 fault。该本机私有 witness +
SQLite FULL/WAL 证明受控 fixture 重开行为，不等同对物理备份、
同 UID 对手、OS 崩溃或电源丢失的完整 anti-rollback 保证。

- Exact typed intent（begin/bind/cancel/reauthorize/disable/revoke）在任何
  领域修改、原生输入存储前 durable claim。Bind 同一事务登记唯一
  attempt burn；不同 intent UUID 不能重复使用同一 attempt。
- SQLite 真正 commit 后才创建本进程内、对象身份绑定、不可序列化复原
  的 claim ticket。Bind 单独一次性 dispatch authorization 核实精确
  当前 pending、account/epoch/expiry；明确放弃只撤销进程内 ticket，
  durable claim 仍是 unknown。执行 ticket 在 DB 预检前即消耗；
  重启或异常不能再次使用。
- 账户、原生私有 binding ref、applied intent 和 historical receipt
  原子提交。运行真实业务结果保留 immutable public historical
  receipt；lookup 只读确切原始 binding/digest/applied/immutable anchors，
  不以现在的账户状态推断旧操作，也不会读取 native ref。纯本地状态、
  尝试或容量拒绝完整 savepoint rollback 后才记录 durable rejection；
  native bind 失败、权限或响应未知永不改成 definite rejected。
- 公开 DTO 和 pending/lookup 全部仅账户随机 ID/attempt/credential
  epoch/time/state，没有 key、内部 native credential identifier、
  provider response、余额或 model usage。原生私有 binding table 保留
  opaque identifier 以支持原生 broker，真正 key 只能留在授予的 native
  Keychain group。无账户全局注销/删除凭据副作用。历史启用成功可以与
  当前已撤销并存，不自动复活；取消、过期或撤销不证明未知 native
  保存未发生、不自动清理未知 orphan。
- 手动 refresh 另行持久化 exact account/credential epoch/intent
  消耗的一次性授权，和账户 mutation intent ID 隔离防重复；不保存
  service 金额、不宣称余额请求成功。当前仍有效的 native binding
  只交给 native-local policy / broker，旧代/失效一律不可见。

## 真实原生 controller 源码（尚未注册）

`AxisNativeLocalProviderController.swift` 是未来 Runner 调用的原生
前台协调器，复用已有 `AxisDeepSeekSecureEntryCoordinator` /
`AxisDeepSeekCredentialVault` / `AxisDeepSeekPrivateBalanceBroker`：

- 内部原生可信调用者确认，生成 claim、绑定 attempt/authorization
  期限，再由 secure-entry coordinator 管理原生输入和 exact handle。
  准备只产生原生 metadata；实际保存需要 NSSecureTextField 原生用户
  明确确认。未来 Flutter channel 只能要求原生呈现/取消或读 public
  状态，绝不能传 `manuallyEnteredKey`、本地签名事实或内部 credential
  ref。现有 source 不实例化窗口；实际呈现、清除、焦点、键盘、VoiceOver
  仍须实机验收。
- 独立线程安全 policy 在 detached vault worker 和 async broker 前后
  检查 native foreground、精确 ledger 当前权限与只此一次 active
  refresh。DB 锁内从不调用 vault，避免 policy 回调死锁。完成回执
  后原生 ledger 再核验 exact scope/attempt/epoch/expiry 并原子绑定。
- 退出前台/取消/撤销立刻使 policy 不再授权、取消 task、清除内存余额、
  放弃 exact ticket，迟到结果不发布、不补保存。退出请求同步使 ledger/
  native policy 不可用，vault 清理 off-main；OS 保存可能在取消/进程
  退出前提交，unknown 仍然保留。正式 app lifecycle 要对实际 native
  sheet、锁屏、退出等待与未知保存处理独立验证。
- `AxisNativeLocalProviderBalanceProjection.swift` 在原生进程内解析固定
  官方 GET 的有界 JSON，拒绝 decoded duplicate keys、未知字段、
  数字金额、超深/超大/malformed 响应。只投影 CNY/USD 精确十进制字符串，
  不跨币种合计、不计算 token 消耗或免费额度；空数据不是零。
  余额 snapshot 仅在当前账户授权、epoch、前台且观察时间五分钟内有效，
  不持久化，不因打开详情/应用启动/切换项目触发请求。
  Native broker 错误归类为固定安全状态，不返回服务商正文或 key。
  凭据可能有付费推理能力，余额查询许可不等于推理/充值许可。

## 验证与后续硬门

```sh
bash scripts/native-local-provider-test.sh
```

实际 macOS SDK Swift 编译/链接（warnings-as-errors）、真实临时 SQLite
数据库、多连接与子进程退出/重开、native binding durable burn、缺失/
替换 DB、弱 durability、跨 owner、corrupt receipt、clock rollback、
exact historical proof。Controller 使用真实已有 native coordinator/
vault/broker wrapper + fake memory items 和 fake fixed GET transport；
default unavailable 无 I/O、保存前零 native 存储、手动查询、精确十进制、
重复禁止、撤销/后台迟到结果。没有真实 Keychain item、provider 请求、
真实账号、生产 data、app 安装或 entitlements 更改。

下一步由负责人审核后接入正式 Mac Runner 源码（默认 unavailable），
实现可信 native signing preflight / app-private directory factory 和
真实 native sheet 生命周期 / metadata-only channel，与现有详情栏接线。
实际签名 TeamID/app ID/provisioning/Release 无 get-task-allow、必要
entitlements 必须独立确认；具体 Developer Program membership 状态未知。
另行明确授权使用真实签名候选的专用随机 dummy Keychain item 验证
add/read/relaunch/cancel/cleanup，不枚举现有 Keychain。最后用户本人新建
DeepSeek API key，只在 native secure field 输入并明确保存，再另行授权
一次固定余额 GET。之前不接真实数据、不调用推理、不自动刷新、不消费
Work/Codex 或购买额度。后续如果需要远端/后台，另行选择 mutually
authenticated signed native peer，不共享给 Node 或移动端 provider key。
