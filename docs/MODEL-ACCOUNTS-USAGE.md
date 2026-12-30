# 天枢 Axis · 模型账户与用量状态栏

日期：2026-12-30。**产品设计提案，未实现、未接真实外部账户。** 用户已明确：允许现有本机模型测试，并希望将来能添加各家模型服务的账户，在类似 Orca 的左下角一排看到近期用量/剩余额度，点击可查看详情。本机测试授权不是外部账户登录、网络轮询、第三方推理、付费、购买积分或切换用户 Work/Codex 额度的授权。此页补充 [产品验收矩阵 A09/A10](PRODUCT-ACCEPTANCE.md)，不改变实际首个引擎、真实项目权限、V2 手机与异网的验收顺序。

## 1. 产品心智：四个不同的东西

| 对象 | 是什么 | 在 Axis 中能做什么 |
|---|---|---|
| 引擎（Engine） | 实际执行 AI 工作的工具/运行时，例如本地推理 helper、官方编程 CLI 或 API adapter；不是某个模型的名字。 | 明确可用能力、运行主机、版本、接入方式、实际可维护接口。 |
| 模型（Model） | 引擎实际调用的推理模型。一个引擎可支持多个模型，多个模型可能共用同一配额池。 | 按真实可用清单选择；推理档位/工具支持由具体引擎+模型能力验证，不能统一伪造。 |
| 账户（Account） | 谁在服务商处有权使用，及具体组织、工作区、API 项目、登录方式和付款主体。不是显示昵称，也不是 Axis 手机配对身份。 | 明确添加、验证、重新授权、切换及断开；同一家可有多个独立账户。 |
| 套餐/计量（Plan / Meter） | 账户对应的订阅、速率窗口、共享模型组、余额、单次计费或资源限制。 | 只显示来源证实的值、范围和更新时间；没有数据就说没有，不猜免费。 |

例如同一个服务商的普通 API 密钥、订阅账户、组织账户、第三方兼容 API，可能对应完全不同的权限与付费来源。上下文窗口“已用 40%”只表示当前会话上下文空间；不等于账户 5 小时配额已用 40%，也不等于本月费用。OpenAI 的订阅和 API Platform 计费通常分开，可能存在明确授予的关联 API credits，但不能据此假定任何订阅都自带 API 余额：[官方说明](https://help.openai.com/en/articles/9039756-managing-billing-for-chatgpt-and-the-api-platform)、[独立 API credits 说明](https://help.openai.com/en/articles/20001626-api-credits-benefit-for-eligible-chatgpt-subscriptions)。

## 2. 界面：看一眼状态，点一下细节

延续 Axis 石墨/星轨蓝、连续窗口表面、原生交互与现有 [DESIGN](../DESIGN.md)。不为这项功能创建厚重卡片墙，不在主聊天区堆账户管理、用量图或假的登录状态。

**Mac：单一细状态栏，靠底部左侧。** 推荐高度 28–32pt，整行与工作台边界相容，横向可分配空间优先留给当前聊天和操作。只显示已获授权配置且实际可读/有明确状态的条目。默认统一显示“剩余”，选择显示“已用”是全局外观偏好（不会改变查询授权）。以下是**纯布局示意，数字并非任何账户实测**：

```text
剩余  · 本机  就绪    Codex  ▰▰▰  62%    AGY  ▰▱▱  18% !    DeepSeek  ¥36.20    +2
```

- 本机模型 chip 不带虚假套餐百分比；显示“本机 · 未测试 / 就绪 / 运行中 / 内存紧张”，仅在真实测得时显示内存、模型是否装载、队列或任务级 tokens，详情中注明资源范围。外部账户 chip 的百分比来自已确认窗口，不在每个模型上重复同一共享池。金额用货币符号和单位，不和百分比/积分混在一根条上。
- 条目顺序按用户固定的可见账户或服务商顺序稳定；无需每轮读取重排导致 UI 闪动。最紧限制/当前账户及有告警的条目优先保留。窄窗先减去 mini bar 与次级标识，再仅显示服务名+单一有效数字/短状态，最后显示 `+N`；点击始终打开完整列表，不裁掉仍不可见的账户权限提示。真实状态变化局部替换不跳布局、不抢键盘、不影响草稿。
- 点击某个 chip 打开左下锚点轻量详情；点击 `+N` 打开全部 roster。每行：服务名、当前账户别名与认证态、套餐（若有证据）、数据来源/时间、多窗口及重置、余额/估算（独立）、明确刷新按钮。展开后才显示多个已添加账户及“设置 → 模型与账户”。打开/hover、切换布局或手机连接本身不触发外部查询。已允许的后台刷新会独立维护快照，未授权仅打开详情。
- 色彩不喧闹：正常主色用中性文字、短低饱和进度线；不足阈值（如剩余≤20%，仅真实百分比）用 amber+“不足”，已确认耗尽用 error+“已达上限”；未知/过期为中性色 `—` 与短文字，不画 0% 红条。不要用绿灯代替身份验证。百分比、余额、告警、刷新均有独立可读文本，支持 Tab/Enter/Esc、鼠标 hover/VoiceOver 与弹层焦点恢复；4.5:1 正文等可访问性对比度，并保留动态文字/缩放、双语短标签。
- iPhone 不把桌面底栏挤进软键盘上方；现有底部导航保留，从“更多/账户与用量”进入同一可信 host 的只读账户摘要 sheet，触控目标至少 44pt、列表可滚动。是否允许显示组织用量由 Mac 管理权限决定，默认不给普通远端审批角色公开所有模型账户、邮箱、配额或账单。手机不持有 provider 密钥，不代替 host 请求外部数据。

参考 Orca 本地 MIT revision `392dfc48ba07cee8aadec3bd084bc99389529d92`（[上游仓库](https://github.com/stablyai/orca)，本次只读）：`src/renderer/src/components/status-bar/StatusBarUsageArea.tsx` 确实实现紧凑 chip/usage popover；`composition/status-bar-usage-collapse.ts` 先逐层压缩、保留告警、再 `+N`；`src/shared/agent-usage/rate-limits/rate-limit-types.ts` 区分窗口、余额、account scope、来源、失败类型。上游 [usage-tracking.mdx](https://github.com/stablyai/orca/blob/392dfc48ba07cee8aadec3bd084bc99389529d92/docs/site/content/docs/agents/usage-tracking.mdx) 也描述移动端账户页、provider-specific 来源及估算费用。借鉴结构，不复制 Electron/React、品牌、图标、字体、截图、第三方认证实现或未经授权账户。MIT 是 Orca 源码许可，**不是服务商账号/API/OAuth 使用许可**；Axis 官方支持能力逐家审查。

## 3. 账户管理：真正的身份与授权，不做展示按钮

- **未接入**：只有文字“尚不支持该接入方式”或能力表；不放能点却不工作/引导输入密码的登录按钮。已实现服务商 adapter 后，设置中的「添加账户」明确列 provider、运行主机、官方登录方式（provider 自己的浏览器/设备授权/已发布 CLI 管理认证）或用户专门提供的 API key、作用域、所需权限、可能费用。用户只在官方页面完成账号、密码/MFA；Axis不采集密码或截取 cookie。支持可撤销的登录尝试 ID、有效期、真实回调及身份核对，取消/过期/旧 callback 不激活账户。不要未经同意启动现有 CLI、篡改其默认配置、扫描 home、导入环境变量/浏览器会话或读取别的账号凭据。
- **账户台账**：内部随机 `accountRef` + provider + engine/backend + host/runtime + 授权作用域（组织/workspace/API project、必要时模型组）+ 经官方方式返回且可核实的 subject/账户身份 + 凭据世代。别名/邮箱只用于人识别，隐藏敏感部分；没有身份字段的 API key 可标“密钥已验证，身份未返回”，不能声称知道邮箱或套餐。已配置 ≠ 已验证认证 ≠ 已验证会话/模型能力 ≠ 已做真实推理；认证、能力测试、用量三个状态独立。若只存在会收费的认证测试，停在“已配置，未测试”，用户明确批准才测试。
- **多账号**：同一 provider 的 A/B 属于独立 credentials/profile/scope，只有 provider 正式支持隔离时才提供多账户；不读写原有系统 default home、不共享缓存、不把两账户用量按别名合并。每次任务在提交时绑定确切 provider/accountRef/credential generation/组织项目/engine/model/授权及费用来源，切换默认仅影响新任务；运行中的任务保持原授权，不能绕过用量限制自动换账号/更贵模型续跑。现有会话若必须重启换账号，要明确同意，保留原审计和未知回执，未经授权不重发。
- **重新授权、退出、移除**：失效/拒绝由可信证据区分（401/无订阅、scope 缺失、网络断线、服务限流不是同一个错误）。重新授权是新尝试/世代，并在精确账户身份验证后替换绑定，不默认把另一账户当原账户。撤销授权立即取消待查询、丢弃旧代回包、禁止新任务；在飞任务停止不等于已停止真实外部效果。局部断开 Axis 使用权（及明确是否清理本地 token、相应缓存）与 provider 全局注销/吊销凭据或删除真实账号分别说明，后者绝不作为移除列表的副作用；若官方撤销支持，单独明确授权处理，保留必要脱敏任务审计，不保存旧密钥。密码、OAuth refresh/access token、API key 不进入 SQLite journal、日志、截图、聊天、手机/relay/导出或通用进程 env。native 私有 Keychain/官方认证组件持有凭据，host 任务只通过最小可信适配接口绑定它。查阅管理用量权限与实际推理权限隔离，默认不要求组织 admin key。

## 4. 用量数据契约与策略（建议）

```
provider 官方已授权读接口 / 官方会话事件 / 独立本机计量
        ↓  明确 account + org/project + credential epoch + meter scope
host 可信 Usage adapter → schema/范围/时钟校验 → 私有有界脱敏快照
        ↓  已授权、只读、版本化向客户端发布（不含秘密）
       Mac 左下状态栏 / 详情    ·    iPhone 指定范围的摘要
```

保留现有 `services/host/engine_read_contract.mjs` 的 `usage.status=unknown`、`used=null`、`limit=null` 诚实边界；目前它只是合成只读 contract，不能从 `modelCalls=0` 推出账户/套餐剩余。新契约须覆盖真实 adapter 能力，而不是把所有 provider 扁平成一个 %。

| 类型 | 必须保留的字段、推导规则 |
|---|---|
| 配额/速率窗口 | `meterId`/模型共享组、作用域（account/org/project/modelGroup）、unit（requests/tokens/credits 等）、provider 原生 used/limit/remaining/百分比的意义、周期、`resetAt` 或明确未知。只有同一非零有效分母与周期，或 provider 明确给出的比例才推导。多个共享窗口独立展示，绝不相加；紧窄摘要用最紧的可比较已验证窗口并标时段，个别窗口耗尽不推断所有模型耗尽。允许 provider 明确报告超额用量，同时剩余不能写负数；异常数值或缺字段不默认为0。 |
| 余额/消费 | 真实 prepaid balance、已授予积分、付费 overage、实际账单 vs 本地估算分列；货币 ISO code 和精确十进制表示，跨币种不相加/换汇。provider 无余额字段＝未知，不是0、不意味着免费/不收费；实际0必须来自有效读数。局部已观测任务 token × 当期可追溯价表只算估算、注明价格版本与缺价/不完整，不冒充全账户账单或剩余。 |
| 本地资源/单会话 | 实际已验证模型/权重标识、安装与加载状态、可观测 CPU/GPU/内存/队列、已完成任务的 input/output token/时延/上下文。只显示有证据字段；内存大小/上下文窗口不当配额，不承诺“无限/免费”。首轮授权的现有模型测试仅此本地范围，不扫描外部账户、不查询云额度。 |
| 时效和状态 | 每条 reading 带 `schemaVersion`、`provider`、确切 scope/accountRef/credentialEpoch、来源种类、版本、原始提供者时间（若提供）、`observedAt`、`fetchedAt`、`validUntil` 或未知、固定脱敏失败码。认证状态与读取状态独立：disabled/未授权、未查询、loading、fresh、stale、error、unsupported、no-data/unknown。旧有效读取可标“上次更新 HH:mm · 过期”并降色，不能冒充当前可用；401/撤销/账户切换立即隔离旧快照。重置倒计时用 provider 明确时间和时区（界面转换本地时间，保留原解释），到点只变“待刷新/已过期”，不自行填满；时钟异常停止将数据认作 fresh。 |

**轮询许可独立于登录和推理权限。** 默认不开外部轮询；用户可明确授权某个账户仅用量读取，以及是否在 host 前台持续刷新。点击详情只是显示已有数据；点击刷新仅对已授权账户、固定合法 endpoint/官方只读 method 做一次有界查询；全部刷新需选择所涉账户，不能一个 chip 动作偷偷启动其他 CLI。建议前台 5–15 分钟缓存策略（各 provider 限流/文档实际决定）、单账号单飞、有界全局并发/期限，尊重 Retry-After，不为刷新发模型 prompt。关闭授权/隐藏按明确配置立即阻止后续轮询，不因启动、切换账户、配对手机或打开设置绕过；已发出的请求无法召回，不接纳迟到响应。远端只有数据所属账户和 actor 明确可读才返回；高权限来源数据按授权字段最小过滤，不共享组织所有成员详情。

## 5. 服务商接入与来源选择

以下是 2026-12-30 查阅官方文档后的**候选方案和边界—not supported yet**，未执行任何 provider 查询、登录、读取实际账户或 CLI；每一项真实验证均须分别确认用户允许的账号、接口/命令、读取 scope、费用和隐私范围，再查当期官方许可、版本及实际可维护性，不能用 MIT 许可绕过平台条款。优先官方公开读接口/已授权会话事件，其次本机实际任务计量（必须标估算或本地观测），最后只提供官方账户页面的明确链接与未知状态。

| Provider / 第一手来源 | 合法优先路径与不允许推断 |
|---|---|
| 本机模型（已获准测试；[Ollama 本机运行列表](https://docs.ollama.com/api/ps)、[Local FAQ](https://docs.ollama.com/faq)） | 如经现有 A09 隔离/版本/本地模型身份和资源验收，以可信 helper 测量或明确授权的本地只读接口取得加载/内存，不读 Ollama 云用量/credits、不开远程请求、不拉模型。权重列出/loaded≠成功推理，loopback≠必然无云；无真实测量时显示“本机模型已发现 / 尚未实测”。现有用户许可不授权其他引擎。 |
| OpenAI Codex · [官方 App Server](https://developers.openai.com/codex/app-server) | 文档支持 provider-managed browser/device-code 登录、取消/退出和 `account/read`、`account/rateLimits/read`/更新通知、用量汇总。精确 `limitId`/窗口/重置与当前认证方式，API key 登录不冒充订阅配额。需具体授权才可启动独立受限官方 app-server、登入和查询；当前严禁使用用户 Work/Codex 额度，且不采用私有网页端点/抽取 token、自动消耗 reset credit、寄购买额度通知。 |
| OpenAI API · [Usage](https://platform.openai.com/docs/api-reference/usage) | 独立 API project/key 认证；组织 Usage/Costs 为具权限的组织统计，不等同个人 ChatGPT 套餐额度。使用最小可授权读权限，无法合法取得相应组织管理权限就标不可支持/提供官方 Usage 页面，不为底栏强行要求 admin key。 |
| Anthropic · [Claude Code 合规](https://code.claude.com/docs/en/legal-and-compliance)、[status line](https://code.claude.com/docs/en/statusline)、[Usage/Cost Analytics](https://platform.claude.com/docs/en/manage-claude/usage-cost-analytics-api) | Axis 原生推理采用 Console API key/支持的云认证，服务商合规明确不允许第三方 app 提供 Claude.ai 登录/代理用户订阅凭据；预装或执行原版 Claude Code 有单独合同与不修改 binary/认证、用户自己付费条件，须再审。仅对获准且符合条件的原版会话，可评估官方 status-line 结构化用量（字段可能缺省，不能诱发推理或修改用户 statusline）；组织分析使用有权的独立凭据，不冒充个人订阅。禁止复制 Orca 的非公开 OAuth usage 路线、读取其他 CLI token 或启动账号查询来“试余额”。 |
| Google Antigravity · [官方 usage 命令](https://antigravity.google/docs/cli/commands/usage/)、[套餐](https://antigravity.google/docs/plans/) | 当期官方文档给出 `agy usage`/`--json` 与模型群组配额、重置及支持的余额；优先受权、固定真实版本的非交互官方只读命令（不执行聊天 prompt），具体账户/版本仍需验证。Gemini API key 或部分 Cloud/企业登录方式不提供个人 quota summary，按真实能力显示。不得自动开启付费 overage 或积分购买。 |
| Gemini CLI / Gemini API · [官方认证](https://geminicli.com/docs/get-started/authentication/)、[Gemini CLI 条款](https://geminicli.com/docs/resources/tos-privacy/)、[API limits](https://ai.google.dev/gemini-api/docs/rate-limits) | 官方条款限制第三方直接使用 CLI OAuth 访问 Code Assist 后端；不复制 Orca 的 OAuth 提取/内部 quota 请求。Axis 原生使用用户明确授予的 AI Studio API key 或 Vertex AI 合法范围；RPM/TPM/RPD 是项目+模型的多维速率窗，不把每个 key 当独立额度，官方项目级 Dashboard 和真实可访问计量才是凭据。不抓静态套餐表猜实时剩余。 |
| DeepSeek · [官方余额 API](https://api-docs.deepseek.com/zh-cn/api/get-user-balance/) | 独立用户明确授权的 API key 可验证（官方未证实能发行余额查询专用 key；仅 Axis 受限操作边界） `GET /user/balance`，按真实返回币种/总余额/赠送和充值部分展示；用途仅余额的读取授权不意味着推理或充值授权。该响应是 API 预付余额，不推导模型订阅配额。对字段缺失/账户不允许/限流区别提示。 |
| 其它 CLI/套餐（OpenCode、Kimi、MiniMax、Cursor、Qwen、Copilot、GLM 等） | 产品支持可逐步扩展；本轮没有逐家验证官方可用权限，无法承诺具体登录/余额。Orca 有相应实现，也有本地日志、CLI、web session 等来源；其中 cookie 导入、读取已登录凭据或未公开 endpoint **不作为 Axis 默认合规方式**。逐家确认正式 OAuth/SDK/CLI、可读字段、认证与费用政策后才启用。 |

Orca 来源代码 `src/main/rate-limits/providers/codex/codex-fetcher.ts` 确认通过 App Server probe，也含 backend fallback；`.../providers/deepseek/deepseek-fetcher.ts` 确认单独读取余额类型，`src/main/providers/accounts/provider-usage-policy.ts` 以 agent/可见栏调度轮询（不能直接照搬默认策略）。我们选明确获权的官方接口，不做 Orca 的私人 endpoint/凭据导入、默认广泛刷新、自动切账户或 reset credit 购买。基于用户的开发工作方式，先本机真实引擎→一个获权官方账户/只读用量→多账户与真实任务绑定→多 provider，不阻塞现有手机/项目/权威日志硬门。

## 6. 验收与发布门槛

1. 首批真实本机模型通过 A09 并以可观察的本地资源/模型运行证据进入 status chip；无账户时外部用量不发请求、不显示假 provider 卡。离线 fixture/UI 可以展示明确“示例”数字，仅在测试场景，不能进入正式界面。
2. 用两个同 provider/不同 account 的受控 fixture 和真实获权账号分别验证：添加→取消→重新授权→切换→断开，旧 callback/轮询/跨 host/同名账号不串数据；已登录但无用量、余额实际0、无订阅、计划/币种/共享窗口、过期及重置、403/429/超时/解析错误、旧账单/局部成本估算都如实呈现。实际 provider 查询先验权限/费用及来源，仅已批准测试范围，不拿估算冒充剩余。
3. 双端真实验证 920/720/窄桌面、390/320 手机、深浅中英、动态字、键盘和触控：稳定单行 `+N`、完整详情、零截断主操作；切账户不触发旧请求/切换在飞任务、不丢草稿，手机无授权看不到账单或秘密。后台许可关闭/登出后新外部请求为0；验明取消不能召回已发请求，迟到结果不回写。正式支持清单明确列每家认证、实际已测通能力、可读配额范围、来源/版本和限制，不因显示商标宣称合作或授权。

本页只提供实现方向与验收约束；未运行 Model/CLI、未接触真实凭据、未查询/消费外部额度，也未改任何用户配置或源代码。后续真实用户测试由负责人按 [现有产品验收](PRODUCT-ACCEPTANCE.md) 集中安排。

## 实测补充 15:25
新严格本机目录读取层最初排除实际4行，依真实字段形状完善有界白名单。19项相关回归独立通过，第二次真实只读刷新有4行、3本地模型目录候选、1未确认，所有额度/账户/运行状态仍明确未知或未测试。未调用模型或外部账号。后续接正式本机管理员刷新及底栏，不把本机模型目录当账户余额。

## 15:32 本机管理接线
真实 managed host source 签名 scope/status 与显式 refresh 接口已接入，隔离临时 managed host验证及根独立73项回归通过；默认 managed host启动/status/普通工作台对本机daemon零访问，显式刷新才有界GET。尚未安装/restart现有 host，Dart组件和真实设备界面待验，外部账号仍不接。

## 15:36 界面接线
首个本机目录条目已经接入真实 Mac 工作台左下状态栏、账号额度明确未知、可点击范围详情和明确刷新确认。真实新主机/客户端运行态尚未更新；定向85项及负责人全量541项/23原生脚本与实际Mac候选构建通过。合成截图使用虚拟模型标识，绝非用户模型或真实余额。外部账户登入与用量仍未接。

## 15:53 DeepSeek 首个外部只读适配候选
独立 `deepseek_balance_contract.mjs`、`AxisDeepSeekPrivateBalance.swift` 与回归：Node 6/6、原生3组实际在macOS编译运行通过。可信授权/一次性consent/opaque ref、固定合法 GET、系统证书校验（仅编译，未实际公网验证）、无重定向和自动刷新、错误不传原文。官方 API key 可能同样能够付费推理，现无余额-only key 的官方证据；Axis仅计划通过私有、显式授权的 resolver 实施这个余额操作，UI/IPC不接触秘密。真实 resolver、实际 endpoint/TLS和凭据授权均未接，不应显示已登录、已支持额度或已测试真实余额。
