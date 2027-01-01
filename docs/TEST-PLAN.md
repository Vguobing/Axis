# M1 验收卡

## 自动化
1. node --test tests/host.test.mjs：5组实际本地 HTTP/SQLite，未认证、配对/权限/撤销过期、准确绑定冲突、并发、主机重启和重复键。
2. node --test tests/dart-transport.test.mjs：实际 Dart HTTP 客户端和 Node 主机启动，配对/拒绝/批准/断连重建 transport/相同 key；A=0 B=1 replay=1，序号一致。仅本机，不是手机实机。
3. Flutter analyze --no-pub：静态分析。
4. Flutter test --no-pub：3组组件/输入测试（fake API，手机版宽度渲染、语言切换及桌面审批确认/结果）。不是实际 GUI/E2E。
5. Flutter build macos --debug --no-pub；Flutter build ios --simulator --debug --no-pub --no-codesign；构建结果见最新日志。无签名发布。
6. scripts/verify.sh 为前四项统一入口（需要已缓存 SDK/依赖，离线），第5项单独执行。
7. node scripts/native-macos-test.mjs：Mac 原生测试窗口连接真实临时主机（非用户实际运行库）。首次尝试未通过：Flutter 返回 Failed to foreground app; open returned 1，测试未完成（exit 79）。最终修复后尚未复跑自动化原生 GUI；已用实际 Mac 窗口进行人工测试，通过 A=0 B=1 和 seq=6，证据见工作日志。

## 手动真机（Mac 本地 marker 已实际通过，iOS 模拟器启动/物理手机未验证）
- 启动本机服务，确认只绑定 loopback，健康返回 protocol=1、local-demo-marker。
- Mac 应用连接管理员；生成 A/B；另一个受控客户端用一次性码连接，不能创建 demo 或生成配对码。
- 配对设备拒绝 A，主机看到 rejected / 0；批准 B，主机看到 succeeded / 1；关闭网络/断连/恢复同一会话后刷新，核对 A=0、B=1、事件序号一致，无重复。
- 同一配对码不可再次使用；撤销后原设备请求401，界面提示过期/未知，不允许继续批准；过期令牌、陈旧摘要亦拒绝。
- 记录真实可见的 UI 画面、系统版本、APP 构建和主机日志（遮蔽 token/配对码，不拍用户其他窗口）。
- 物理 iPhone 独立阶段：先受控加密连接，再实机签名/信任/开发者模式。手机无法通过其自己的 127.0.0.1 访问 Mac，故当前协议明确不作为物理手机联调手段。不得用开放公网端口绕过；详细方案未实现。
- 真实 AI 引擎不同阶段，本轮未调用。避免额度消耗；未来单独获用户明确授权后再设计真实请求和审批映射。

## 验收结果
最新实测与未实测见 docs/work-log/2026-12-29.md 与 CURRENT.md 最后记录。编译、组件、通信、真实设备、真实AI分别记录，禁止互相替代。

## M2-demo 验收
- node --test tests/workbench.test.mjs：v1->v2 一致备份/保留旧记录、会话与消息跨客户端一致性、重启与幂等重试、精确会话所属审批以及角色/无效输入/撤销。每次均使用临时数据库。
- Flutter widget：桌面项目/会话、消息、审批和开发者入口；窄屏项目/会话/审批导航；消息未知后同键重试；新建虚拟项目会话。组件 fake API，不替代真实设备。
- 原生实际 UI：scripts/workbench-device-test.mjs 在独立临时 QA 构建与测试库执行。Mac 发消息/创建模拟审批；iPhone 模拟器读同一消息，回复并审批；Mac 再读同一消息和 marker 数。设置 AXIS_SIMULATOR_ID 为已启动的 iPhone 模拟器 UUID，使用当前安装 Flutter。QA bundle ID 与生产不同且无用户凭据；仅测试注入临时凭据，不能当作正式登录验证；最终 normal app 不包含这些测试定义。
- 手工验收：启动新版主机并打开 Mac 客户端；点击连接，通过本地令牌进入。新建项目/会话或用默认演练会话，发送文本，看固定回执；创建一次演练审批并在右栏/「审批」核验。用户旧版主机若尚在运行，需在旧启动终端输入 q 停止（不要强杀），退出旧版客户端，再启新版。新主机第一次升级 v1 DB 自动备份；未进行实际用户储存库迁移测试。
- 物理手机远程及真实引擎未授权，不执行。实际测试结果见当天日志，不凭代码或编译结果声称已通过。

### 最终 M2-demo 业务与测试框架记录
Mac 发消息/创建审批、iPhone 模拟器实际读取、回复并批准、Mac 重新读取同一会话和执行次数1，三段 UI 业务断言及 SQLite 独立核验通过。iOS test 完整通过；两段 Mac 在业务断言后测试框架 SemanticsHandle 收尾检查异常，脚本 exit 2（BUSINESS_FLOW_PASS / TEST_TEARDOWN_FAIL），不能称所有原生自动化通过。保留失败与测试脚本供重现，不禁用无障碍。组件/UI 键盘回归及真实 iOS 本轮通过。


## M2.2 产品体验与原生菜单验收

- 新增测试：workbench_ux_test.dart（左右栏独立收起且审批计数、项目/会话搜索和 ⌘F、实际消息复制、⌘Enter 输入框唯一发送、空白禁用、手机键盘下仍可触达）；preferences_and_sync_test.dart（⌘, 设置、切换浅色保留未发送草稿，迟滞后台轮询不锁前台发送、旧快照不覆盖新消息、模拟手机长会话与键盘尺寸变化后主动发送可滚动到新消息且仅写一次）。组件测试不等同物理快捷键。
- Mac 原生 Settings… 菜单 ⌘, 绑定 AppDelegate→axis/preferences channel，AppKit 凭据 sheet 打开时不强行切换；原 Edit 菜单（⌘C/V/X/A/Z/⌘⇧Z）和 ⌘Q 均保留。menu XML 绑定、Swift typecheck/ibtool 与编译、Flutter 键盘事件分层；物理键盘/输入法实际验收另列。
- 原生 QA：启动已安装 iPhone 模拟器，执行 `AXIS_SIMULATOR_ID=<模拟器 ID> AXIS_QA_VISUAL_DIR="$PWD/dist/qa-m2.2-final" node scripts/workbench-device-test.mjs`。输出真实 native Flutter engine 的合成演练工作台/设置/手机聊天和审批 PNG；不捕获输入凭据或桌面其他窗口。Mac QA 应用只能写自己的临时目录，iOS runner 可能卸载 QA 后清理 sandbox，因此截图用测试结果导出；实际 App 不增加图像导出代码或权限。必须区分原生业务断言、截图、框架清理异常和真实物理手机。
- 视觉复检参考 DESIGN.md、真实截图路径和当天 work-log。宽屏三栏与移动输入的可用性分别验证；无数据/未知请求/审批安全边界不得被美化隐藏。


## M2.3a 主机生命周期验收卡
- tests/host-lifecycle.test.mjs：真实同进程与跨进程同运行库不同端口互斥、正常停止重启、SIGKILL 回收、伪造公开 health、不存在运行目录不创建、签名 proof 和 replay/旧实例 stop 拒绝、symlink 文件/目录拒绝；测试信号仅作用自己启动的临时子进程。
- tests/managed-dart-transport.test.mjs：真实 Dart 与 Node 主机的管理员身份挑战、伪服务拒绝、已验证了正确主机后同端口被其他服务替代，发送下一次请求前重新校验，未知服务没收到 bearer。
- scripts/macos-host-launcher-test.mjs：独立签名 Mac QA 应用在临时目录+随机回环端口打开，真实 sandbox GUI 调 NSWorkspace 启动固定 helper；验证后台身份，正常关闭 GUI 后仍运行，再开沿用相同 instanceId，最后签名 stop 且仅本测试进程。无登录项、无用户库。
- 安装包保留沙盒与签名；用户选定文件一次性 PowerBox 和 Native 停止确认编译验证（尚未使用真实令牌或物理按键操作），初次实际运行由用户主动打开，测试不触碰正式库。物理 iPhone 加密通道未实现。详见当天独立记录。

## M2.3b-2 验收卡（隔离源码候选版）
1. 真实 Node/Dart：同一库重启 ID 稳定；同 token 换新库时原 Dart 连接禁止发送 bearer，错误日志头拒读拒写，v2备份含 WAL 数据、已有损坏 ID fail closed。
2. 原生 Swift：严格形状、权限、无链接、原子文件与目录同步、独立进程竞争、损坏/孤儿不删除、128条容量。不是硬件断电测试。
3. Flutter：持久写失败 0 次发送；丢回执后重建应用只查不发；暂缺回执输入原文并核对同一个 key 显式重试；不同日志不查旧记录；旧 pending 卡面对可信终态回执不允许反向操作；小屏软键盘可继续恢复。
4. 实际已安装 App：用户主动选择本机令牌文件，再选择明确可见的「选择并记住文件」，建立连接；核对工作台保存授权提示。连续两次 Cmd+Q 退出 GUI，重新点击 Dock 并点连接，无需重输时验证书签生效；失效时回到明确选择。不得从用户库读取凭据或强制停止主机。旧库采用一致备份的 additive schema。此实际用户环节待用户亲自验收。
5. 发布：全部所需门通过后才允许 v0.0.0002；项目负责人授权对外上传，审查差异及版本映射。

## M2.4 柔性工作区验收
- 桌面左右分割器可拖拽、双击恢复，键盘可调且鼠标提示明确；左右宽度限制和中央最低空间，缩小窗口不能覆盖保存的宽度，放大恢复；左右独立开关。
- 专注模式退出后原面板和宽度不变，待审批入口可见且无快速隐式批准；恢复默认明确操作。
- 设置和布局不会改安全状态、未确认请求 key、主机或内容；普通草稿和历史滚动偏移在拖拽/折叠/尺寸变动中保持，不自动跳底；变宽长文本语义锚点尚待完善。真实新消息才按原规则跟随。
- 非敏感布局偏好存储异常、缺值、迟到加载、坏数据默认可用，不能自动读取其他应用数据；重开同 app 恢复。Mac实际渲染使用合成数据，不截图用户实际工作。

## M2.5 产品体验验收
- 视觉：统一淡边界、集中主操作和清晰状态；桌面宽窄、手机键盘、浅色与深色、中英、长消息和无数据；截图只显示合成样本。
- 工作台：紧凑实际导航加号、项目与会话作用范围、搜索与清除、新建，复制真实消息、输入焦点及快捷发送，真实全部/待处理过滤、明确无数据和待确认错误状态；调整侧栏不破坏原绑定和草稿。
- 登录：记住授权提示不消失，连接选项明显可进入，配对或测试输入继续可达，不读取令牌给测试工具，不改主机proof或outbox语义。
- 设置：外观/快捷键/指南内容真实，主题语言可操作；独立非敏感偏好，迟到load不覆盖用户选择、连续save有序、坏数据默认、重开恢复（实际Mac用户确认另记）。

### M2.6 留给实际用户的三个轻量验收
1. 设置打开后只需一眼定位主题、语言；切浅色后退出重开保持所选，再切英文，能在 Language · 语言 找到简体中文并切回。测试保存失败仍保持本次选择。
2. 同一工作台中真实 macOS 中文拼音候选尚在组合时按 Cmd+Enter 和 Shift+Enter 均不发送（主机请求数0）、Cmd+F 不跳焦；候选确认后，以所测发送快捷键在当前合成会话发送一次完整中英混合消息，核对真实像素、AX值与持久化UTF-8原文、一个请求和一条固定回执。普通 Enter、复制粘贴照系统。分别记录各快捷键的验收；实际输入法未驱动时必须标注 NOT RUN，粘贴、AX注入或Flutter test text input不等于真实拼音候选；上一轮用户点击发送测试不代表Shift+Enter已经验收。
3. 记住登录仍有效时直接连接，否则按明确授权提示重选；同一会话与草稿不因设置来回而丢。折叠、专注、更多操作、未知审批恢复保持可达。新签名可能需一次性重授权；旧安装备份可回退。

### M2.7 Mac 一体化入口
- `scripts/macos-window-chrome-test.sh` 构造未显示的独立 NSWindow，使用真实产品 chrome policy，核实 transparent/full-size、hide title/no separator、原生三按钮在78×44pt安全范围、深浅主题色与跟随系统；不控制实际用户窗口。
- Flutter `workbench_ux_test.dart` 检查 1250/720/390宽窄、≤44pt 顶栏、无点击区覆盖、更多/恢复/设置/布局/审批可达，非 Mac 无占位，既有动作锁和输入恢复保持。合成图仅组件像素；必须与实际 macOS 窗口显示区别开，不声称实际窗口已看见无断层。

## M2.7a 双按退出防误触
- 原生隔离测试：精确 ⌘Q 第一次仅进入确认状态；同一按键须先释放，2秒内第二次才正常 AppKit terminate；自动重复、重复 keyDown、错误 keyUp、超时、非匹配快捷键或失焦不能确认；菜单明确单次退出路径保留，系统生命周期仍走原路径。
- 实际 Mac：一体化标题栏无色带，首次 ⌘Q 显示底部提示、不退出；长按不退出，等2秒再按需重新确认；正常连续两次退出；重开后后台连续性及原凭据授权实际验收。不得读取正式数据来代替用户操作。

## M3d-3 iPhone 原生安全通道 / 会话（开发验收门）
- 传输边界：模拟 Flutter MethodChannel 严格四元组 scope、opaque UUID handle、固定 verb/path、nullable typed bytes/bearer、整数 deadline；拒绝空/多余字段、类型混淆、错误或过期 handle、并发第二请求、旧代完成；关闭取消操作。没有真实 LAN、真实凭据、真实 UI 触发。原生合成 CLI 仍应独立复测 TLS 错 pin/SAN/EKU 和四种 stall 真正释放。
- 会话边界：每个敏感请求前重新核对公开 identity，身份/证书/session 错配时零带秘密请求；配对单次且过期拒绝、绑定唯一 approver actor/token，首次认证 state 精确匹配才允许 message/decision/recovery；请求原始字节在异步前冻结；旧代结果不得回写；拒绝重定向、管理路由、超限/错误回应，失败或未知不自动重放。模拟通道只证明分层逻辑。
- 工程门：iOS Runner 实际 target membership 与 Flutter channel 注册、iOS simulator SDK/Debug 编译，运行时未实际调用则标 NOT RUN。Mac 仍使用原本地入口，不能在旧 Dart io 技术阻断或没有真实 Keychain/outbox 之前启用远端 UI。

## M3d-4 到真机的最短路径（尚待实施）
1. 手机凭据：用户主动保存已证实 actor 绑定的 Keychain 记录，仅此设备、锁屏不可读、不得同步，记录删/忘记与 Mac 管理员撤销是不同动作；失效不自动重新配对。用合成存储测试，不访问用户实际 Keychain。
2. 手机恢复：只写同 runtime/journal/remote actor 的原请求元数据，允许的 kind 限制为消息/决策；本机 host-admin 策略不放宽。锁机/损坏/容量/异 actor 必须拒绝新写入；恢复只查权威回执，绝不自动重发或丢弃未知；确认文件保护、原子落盘及排除备份。
3. 主机：默认无 LAN listener；只在用户明确同意特定 RFC1918 接口后开启，证书精确 IP SAN、serverAuth、权限及时限，界面明确显示配对邀请/设备撤销，连接/握手/请求大小与速率有界，不能以手机连接便利换取公网暴露、广泛 ATS、全局信任。
4. 真机验收：实际 Apple 签名、开发者模式、本地网络权限由负责人同意后才安装与连接；同一临时演练会话 Mac→iPhone→Mac、拒绝A=0、批准B=1、断网恢复原键无重复、撤销失效、后台独立。再准备一个经授权的实际引擎；真实模型费用、外部动作另行批准。

### M3d-4 隔离证据补充
- Swift `native-remote-credentials-test.sh` 使用假的 SecItem API 校验查询与安全属性、期限、冲突、重复、腐坏/锁机错误、显式删除 ref/竞态；`ios-remote-outbox-test.sh` 在临时目录使用策略 stub，严格格式、权限/硬链接/软链接/orphan、容量、同target排他、原键幂等/canonical remove、保护失败零payload写入、engine lifetime。不能以这些合成证据宣称真实设备 Keychain 或 APFS 锁屏已实测。
- Dart `remote_credentials_test.dart` 完整记录、fresh state与显式许可、restore身份/期限/异常、迟到结果拒绝；`remote_outbox_test.dart` Node独立摘要fixture、写前零mutation、拒假记录/存储挂起、异身份、丢回执后只读恢复、明确同原key重试、已确认清理异常、首次明确拒绝与旧未知/lookup拒绝区分。继续禁止旧 Dart不可及时取消网络技术进生产；actual simulator Debug编译另证，不启真实网络。

## M3e 主机生命周期及容量验收（仅合成回环）
- `remote_certificate.test.mjs`：真实生成P-256 leaf、Node pinnedTLS及实际Mac Swift SecTrust probe、稳定 reload、错pin零HTTP、不同地址/到期/坏文件/替换/权限/并发拒绝、仅temp证书。`remote_listener.test.mjs`：默认无I/O、admin唯一接口列表、显式回环start/stop/同库A0B1/同scope重连、防接口变化/pending start/stall/证书/占用端口；真实生产接口不bind。
- `remote_transport_limits.test.mjs`：静默握手/滴灌头体/不读响应关闭、并发/global/source/pair桶恢复、拒绝公开/非规范来源（纯validator）、重复安全头/转义别名重复JSON/异常数字/UTF8、管线第二请求禁止mutation、选择性释放本remote连接。Native Swift与Dart实际loopback仍普通通过（旧Dart2阻断保留SKIP），多真实源及iPhone真实测试尚无。
- `remote_control.test.mjs`：actual POSIX loopback HTTP、合成SQLite和管理proof、精确当前admin/journal/instance/actions/参数/HMAC/nonce、拒重放/过期/时钟回退/容量/浏览器/tamper；普通生产host启动和status无证书/远端监听；fixture真实local proof发行/撤销/停远端而本地健康，另有本机host停止时慢HTTP仍在drain但远端已关闭。正式start拒loopback而测试回环fixture单独显式启动。真实私网必须用户许可；Mac helper只临时生成包验签/验证import依赖。

## M3f 双端实际入口及真机联调前置
- `remote_admin_api_test.dart` 实际回环HTTP新proof/instance/capability/nonce/Content-Type、未授权/旧主机和异常回执、无重试；`remote_devices_dialog_test.dart` 合成显式确认/邀请隐藏与fresh copy/过期冲突/停止/撤销/执行中防误关闭；`remote_axis_home_test.dart` 390窄屏，明确配对、保存及restore/session+durable wrappers、结果未知原键lookup及明确retry、cleanup失败、系统inactive vs hidden。`remote_mobile_entry_test` 无自动原生调用、workbench菜单仅正确入口；视觉test可选PNG只合成数据。实际本机/手机构建与UI测试不代替真实设备运行。
- 实际用户测试：先核对安装版、同一私有Wi-Fi、明确设备信任与开发签名/本地网络用途；Mac手选私网、主动开/发行一次邀请，手机可信复制粘贴并可选择记住，进入同一个无害会话，消息双向、A拒0 B批1、掉线与重连查同原键不重复、撤销后旧凭据拒绝，结束关闭临时私网入口。若签名/权限/绑定阻塞，不关闭防火墙或扩大ATS，不捏造通过；后续真实引擎另行授权。

### M2 容量 / M4 只读引擎合成契约
- 合成回环新测试：实际 248 次双消息写入、已有 pending 审批预留审计消息、临界新请求拒绝且原键回放/重启仍有效；模拟历史超限仍能准确拒绝既有审批并生成审计，不能以容量为由卡住终态。没有真实数据。
- 只读引擎契约 6 项：synthetic/not_connected、unknown/null、范围精确拒绝、不可变、分页/游标/限额、无正文凭据与执行方法。仅内部纯模块，不是实际工程、模型、任务状态或 UI。

### 本机历史分页（完整产品的会话管理）
- 4 个真实本地 HTTP/SQLite 隔离测试：112 条合成消息、跨会话全局 seq 空档、actionId、旧快照100条、历史 page 拼接、并发 append、不重复/不漏项、不改变状态/时间，空/终页、不存在及遗留 M1 session；匿名/过期/撤销/remote-only actor、journal pin、浏览器来源、重复参数和非法 cursor、远端路由拒绝。与已有 workbench/recovery/journal 回归一起运行。
- 客户端验收：显式更早消息、旧 host 不显示可用入口，分页期间同一会话的新消息和旧窗口的交叠、切换及断连丢弃迟到结果，响应和缓存容量、滚动阅读位置、中文英文与失败提示，远端未扩展时诚实提示。不将组件测试或编译当成真实手机验收。

### M4 授权门与工作台代表页精修
- 独立合成授权门 7 项：两个可信 opaque 主体、明确批准+当前政策、精确项目/会话/引擎、ID+游标隔离、过期/撤销/政策恢复不复活、时钟回退、容量、同步回调契约与无真实调用。与原合成 adapter 6 项共13通过，仍未接真实 host 权限。
- 工作台精修：4 个新增定向用例 +26 已有工作台/历史/UX 定向回归；5张真实生成的隔离组件截图分别检验 920×760浅色英文、1050×800深色英文错误、1250×850深色中文、390×844浅色中文会话/搜索，完整可读、窄栏占位与可访问名称、窄主栏错误换行。真实设备未验。

### M3g QR 配对入口（无实际相机/手机）
- Mac CoreImage→Vision 对固定过期合成完整 JSON 解码逐字节相等、四 module 静区和大小边界；11 个常规 Flutter 设备面板用例（含新增5个）+2 个 opt-in 合成可视 fixture：默认隐藏、fresh 状态、scope/期限变化、复制失败兜底、退出/失活、旧回包不可见；FlutterMacOS 真 framework Swift typecheck。
- iOS 新7 mock +9既有相关 widget，验证按用户点击扫码、邀请严格解析、可信 endpoint、禁止自动配对、拒绝/取消、失活权限通知与真实后台 epoch、迟到结果、超时取消有界、过期隐藏字段和手工输入替代。独立 Swift operation/文本/预览可见性 gate、PBX 与双语言 plist、实际 arm64 iOS15 Simulator SDK typecheck；相机权限、真实扫描与锁屏/切应用系统截图还未实测。独立 source review 未发现明确 P0，inactive 预览遮蔽 P1 建议已实现但仍须实际系统验。

### M3h 手机历史只读链路（隔离）
- Node 60 定向回归：实际合成 HTTPS 与本机回环同一临时 SQLite journal 的精确112条会话分页，跨会话 seq 空档、append不重叠、空页/未知 session、无状态变更；remote actor/journal/过期/撤销/旧凭据/管理/路径与浏览器拒绝，旧 generic route 默认关闭且旧 health 不改变。保持原 listener/证书/限流/包装回归。
- Apple 原生 Swift schema + raw NativeRemoteWire 每个 limit=1..50、最大最小 cursor 与ID、无请求体/正确 bearer、拒绝14类歧义与非history route；实际 macOS Apple TLS CLI 对隔离 Node store 113条历史交错记录、分段分页、404空页、无 mutation；既有 A0B1 继续通过。实际 arm64 iOS15 Simulator SDK typecheck，非真机网络运行。
- 高层 Dart 会话能力发现、旧主机、严格分页、选中 scope/actor、撤销/断线/迟到结果及界面99+消息滚动；测试里使用合成状态和 mock channel，实际手机权限/网络/速度/视觉与真实旧安装版本更新后验收。
