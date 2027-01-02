# 客户端项目交接

**2027-01-02 19:37 CST · 当前交付与下一步（以此为准）：** 正式 Mac 实装 v0.0.0135/e30e1bee、iPhone v0.0.0133，真正普通Mac自动进入仍待实际首次绑定后重开验证。手机独立 QA 曾因免费profile三App限制，按明确授权仅卸 Cueline 测试 Runner，保留两款普通App；无线安装实证。真机 iOS 27.3.1 旧生命周期崩溃修复，build2 正常启动但一次 CREATE 为 UNKNOWN，禁止重放或清理；build3 真机只读环境五项READY不证明过去；新build4仅专属合成metadata存在/缺失/未知、一次显式读取，source-only未签装。用户19:34已可断开手机/镜像，下一轮集中批准真机只读验收；长期授权、正式V2、LAN/WAN未通过。已暂缓苹果开发者年费（中国大陆个人¥688/年），接近可用商业化再决策。桌面恢复并行：Provider独立新UUID QA source-only 1513461 合成8组+Python3/3及SDK pass，旧S2仍UNKNOWN，需独立签装假数据验收；新测本机内存瞬时4,797,382,656B高于固定4,249,496,448B门槛，仍需当时重验并另批签名/单次真实推理，未运行模型。可信项目/文件、UI/UX继续，下一普通交付预留0136。详见[今日工作记录](docs/work-log/2027-01-02.md)。

- 2026-12-28 12:08:01 CST｜Codex 接手｜准备开发入口。采用 Flutter + Dart 编写桌面与手机客户端。桌面本地服务运行编程助手和保存会话，手机连接同一会话。
- 2026-12-28 12:08:01 CST｜需求书保存在 本地历史需求原件（不公开）。Orca 源码位于 本地独立 Orca 参考工程，作为只读参考。
- 2026-12-28 12:08:01 CST｜已创建项目空目录和交接记录。待完成 Gravitas 会话登记；之后第一项开发验收是 Mac 和手机运行同一个 Flutter 客户端，并借 Codex 验证两端会话同步。尚未开始编写代码。
- 2026-12-28 12:08:01 CST｜已登记 Gravitas 项目 #client，其他项目登记未变。接下来创建并核查专用 Codex 会话。
- 12:13:45｜Gravitas 的「客户端」专用会话已打开。后台确认工作目录和 GPT-5.3 Codex 模型。未生成 Flutter 代码，下一步等用户交开发任务。
- 2026-12-28 12:33:28 CST｜开始整理天枢 Axis 品牌选稿，并准备改项目名。
- 2026-12-28 12:33:28 CST｜已保存 品牌/第一轮原稿.png，和生成原稿逐字节一致。
- 2026-12-28 12:33:28 CST｜已保存 品牌/第二轮原稿.png，和生成原稿逐字节一致。
- 2026-12-28 12:33:28 CST｜设计说明已写入 品牌/图标与设计含义.md。等概率抽选结果 AX-01 星轨；两份原稿及四款都保留。
- 2026-12-28 12:34:01 CST｜项目目录改名为「天枢 Axis」，品牌原稿和交接记录一同移动，未覆盖同名目录。
- 2026-12-28 12:34:01 CST｜已验证 Gravitas 的 #client 项目登记显示「天枢 Axis」且路径正确。待核对会话工作目录。
- 12:35:19｜新专用会话已绑定此目录，Codex gpt-5.3-codex / medium。旧空会话已单独标记，未删除。
- 2026-12-28 12:35:54 CST｜收工复核：两张原稿逐字节匹配，保留四个候选的说明，抽选 AX-01 星轨。窗口已实际点击并停留在「天枢 Axis」，未显示会话错误，后台确认新路径和 GPT-5.3 Codex Medium，其他项目登记没变。

## 2026-12-29 · Dot M1 本地审批协议验收 / 最新
- 当前项目唯一主目录：~/Projects/Axis（用户移动，英文路径）。初始品牌及上方历史记录均保留。根目录现有独立「工具试用」参考文件夹不纳入 Git，不要移动或删除。
- 运行入口 README.md；接手先读 AGENTS.md、docs/PRODUCT.md、docs/WORKING-MANUAL.md、docs/adr/0001-local-approval-first.md、docs/ARCHITECTURE.md、docs/PROTOCOL.md、docs/TEST-PLAN.md 与 docs/work-log/2026-12-29.md。
- Node SQLite 本地主机 + Flutter 双语 Mac/iOS 客户端均已实现。只监听 127.0.0.1，演练 SQLite 固定无害 marker，未接任何真实 AI/CLI、未执行真实命令、未发布、未调用 Work/Codex 任务。
- 最终：6/6 实际主机/通信测试、3/3 Flutter 组件测试、静态分析无问题，Mac Debug 编译；iOS 模拟器 Debug 无签名编译成功。
- Mac 原生实际窗口连接/配对/拒绝 A/批准 B 通过（2026-12-29 13:43，主机记录 seq=6，A=0、B=1，一条 B marker 事件）。曾发生 FlutterMacOS AX startEditing 崩溃；详细修复与复测已记录。重启/重复审批由自动化证明，未用真实 AI 或物理手机测试。临时测试主机已停止，连接已断开。日志记录结果，Git 标签只表示 M1 本地协议+Mac GUI，不表示完整产品。
- 未完成：最终修复后 native-macos-test 自动化 GUI 复跑；iOS 模拟器实际运行（已编译）、真实手机加密连接与签名/设备信任、实际引擎、外部副作用恢复、额度与编排、跨平台实机。
- 下一步：由用户运行 scripts/launch-local-demo.command 本机体验，实测正常 runtime 启动；再复跑自动化 native GUI/iOS 模拟器。真实手机和真实引擎须另立任务与明确授权，不消耗用户 Work/Codex 或其他 API 额度。

## 2026-12-29 · M2-demo 产品工作台 / 最新
- 用户 14:21 批准第二阶段；14:40 表示开发完全交给 Dot，一般工程问题自行处理。保留原约束：不启动 Work/Codex/其他真实模型，不进行未经确认的外部连接、付费、数据删除或对外发布。
- 唯一项目主目录 ~/Projects/Axis。正常路径 README.md、docs/USER-GUIDE.md（五分钟体验）、AGENTS.md、docs/WORKING-MANUAL.md、docs/ROADMAP.md、docs/PRODUCT.md、docs/PROTOCOL.md、docs/ARCHITECTURE.md、docs/TEST-PLAN.md、docs/adr/0003-workbench-demo.md、docs/adr/0004-secure-device-connection-proposal.md 和 docs/work-log/2026-12-29.md。
- 默认界面已从 M1 技术实验台升级为项目/会话/聊天/审批工作台，窄屏三导航；连接、设备、A/B 技术台可从开发者工具进。项目是虚拟标签；助手固定回执、实际模型调用0、外部额度未查询；尚未接真实引擎。消息/审批按会话绑定、主机 SQLite 唯一权威，重复请求按 ID 幂等，不自动重发未知请求。Schema v2 升级 v1 之前先一致备份；端口占用不触碰 DB。
- 最终 12/12 主机及真实 Dart HTTP、7/7 Flutter组件、静态分析无问题。实际临时 QA Mac → iPhone 18 Pro 模拟器 → Mac 的三段 UI 业务断言及独立主机记录通过：同一会话手机见 Mac 消息，手机回复并批准，Mac见手机回复及执行次数1，modelCalls=0。Mac 两段原生测试收尾有 Flutter SemanticsHandle 异常，脚本 exit2（BUSINESS_FLOW_PASS / TEST_TEARDOWN_FAIL）；iOS 原生测试完整通过。实际修复手机键盘溢出后复测通过。不称全部原生测试全绿，不声称物理手机连接。
- 正常构建产物 apps/axis_client/build/macos/Build/Products/Debug/Axis.app 与 iOS Runner.app 模拟器构建均成功。旧版仍可能在运行，未停止/未读取用户 token/未迁移正式 DB；升级时正常退出旧客户端并停止旧主机后双击 scripts/launch-local-demo.command，新版自动安全备份迁移。QA 临时主机和测试库清理，不发布远端。
- 里程碑标签 m2-workbench-demo（代表本地业务闭环，Mac 测试框架收尾异常已记）。下一步 M2.1 处理原生 QA 收尾及用户正式升级体验；M3 已给安全实体手机连接提案，真实网络监听、物理手机签名/联调需用户当期授权；真实 AI/Work/Codex/付费不调用。

## 2026-12-29 · M2.1 品牌图标与程序坞入口 / 最新
- 用户明确要求使用现有图标并固定程序坞，询问手机是否需配合。AX-01 星轨（第一轮原稿左上）保留原稿，生成 Mac 7 个、iOS 15 个图标 PNG，29 条原生目录尺寸/透明度断言通过；实际查看渲染图。Mac 与 iOS 模拟器离线编译成功，Mac 安装签名检查通过，启动 `dist/Axis.app` 进程已确认。
- 程序坞持久入口已固定，重载后验证唯一 Axis 路径，所有原固定条目逐项不变。Dock UI 自动化超时，因此未完成真实截图核对；程序坞偏好数据已核实。稳定安装目录 dist/ 不进 Git；更新用 scripts/install-macos.sh（已备份旧构建的机制）。旧 runtime 未启动、未迁移。用程序坞打开客户端；首次仍由 launch-local-demo.command 启动主机，下一阶段改善一键启动。
- scripts/verify.sh：12/12 Node/Dart 通信，7/7 Flutter 组件，静态分析无问题。物理 iPhone 15 Pro Max 由 Xcode devicectl 发现且状态 connected，未安装、未签名、未开放网络。后续按 ADR 0004 安全通道开发，真正实机签名/设备信任/私有网络联调再确认；无真实模型或 Work/Codex 调用。

## 2026-12-29 · M2.2 产品体验、原生习惯与工程审查 / 最新
- 用户要求总体工程梳理与对标 Orca；主负责人组织 3 个原生子 Agent（架构只读审查、工作台、原生快捷键/视觉独立验收），统一整合并实际验证。保留 Flutter/Dart + Node + SQLite、回环协议和原审批安全不变量。不启动其他 Work/Codex/模型、不开真实网络。
- 最新设计规范根 DESIGN.md（Orca 原图、Apple HIG、Microsoft VS Code 官方来源）；工程全景及 P0/P1 风险/决策 docs/ENGINEERING-REVIEW.md；当前阶段路线 docs/ROADMAP.md。采用前后端围绕一个完整场景纵向同步，避免推倒重来或添加假功能。下一阶段 M2.3 独立主机一键启动/单实例/可靠故障恢复，再 M3 实际手机加密配对，后续真引擎必须明确授权。
- UI：统一石墨/星轨蓝深浅主题、紧凑单工具栏、左右侧栏独立收起/搜索/分组、清晰会话与消息复制、审批数量/详情、空白禁用发送、移动单栏及键盘适配、主动发送后滚至新消息；首次连接首屏简化。设置弹层保留草稿，⌘, 原生菜单与 Flutter shortcuts、⌘F / ⌘Enter；保留系统原生复制粘贴退出，Ctrl+C 不全局抢占。偏好仅当前打开有效。后台只读同步不再锁前台动作，旧快照不覆盖新状态。
- 最终 scripts/verify.sh：12/12 主机及实际 Dart HTTP + 13/13 Flutter 组件、静态分析无问题。真实 Mac→iPhone 模拟器→Mac 同会话消息与审批次数 1 业务断言/独立主机记录全部通过，iOS native 完整 PASS；Mac 两段业务断言后仍有 Flutter SemanticsHandle 清理失败（exit 2），非原生全绿。修复并复验 iOS 主动发送后跟随最新消息边缘问题。四张实际 native 合成视图经查看及独立视觉复核：dist/qa-m2.2-final/axis-qa-{mac-workbench,mac-settings,ios-chat,ios-approval}.png（dist 忽略，非用户数据）。
- 正常 Mac/iOS 模拟器编译通过。Mac 正常 dist/Axis.app 已验签、替换安装并实际后台打开；保留上一版生成应用备份，Dock 持久路径不变。用户已有正式运行库未读取、未迁移，8788 主机未启动；目前首次仍由 scripts/launch-local-demo.command 启动，只打开 App 不会自动启动主机。真实手机、物理快捷键细验、持久设置、真实 AI/额度、Mac teardown 原因均未声称完成。详见当天工作记录。

## 2026-12-29 · M2.3a 本地主机一键启动与安全生命周期 / 最新
- 已完成回环 Node 主机的同 runtime 独立 SQLite OS 锁、身份挑战/实例 HMAC 停止、host-manager ensure/status/stop。不接管未知端口、不同端口不重复打开同库、崩溃自动释放锁但不盲执行请求。固定独立 Host.app 已封装到保持 sandbox 的 Mac Axis.app；真实 QA 启动、正常退出 GUI 后后台存活、重开复用同实例、明确停止实例全部 PASS。新客户端管理员身份初次与每次请求前复核，端口被假服务替代时测试未发送 bearer。仅本地回环，proof 和后续 bearer 间仍有小竞态，不当作远程 TLS。
- 正常 Mac/iOS 模拟器构建通过，32组自动化（19实际 Node/Dart，13 Flutter，静态分析0 issues），真实隔离 Mac 生命周期4项通过；正常 dist/Axis.app 安装、签名和程序坞原路径核实，保留上一版生成包。正式用户程序及主机未自动打开/迁移，8788 无 listener。用户下一次主动点击程序坞启动新版将请求主机，必要时既有 v1 一致备份再升级。
- 初次连接使用原生输入或主动通过 NSOpenPanel 选择本安装的 admin-token（本次选定文件的只读访问，不保存/自动读取）；实际用户文件选择未执行，编译通过。停止按钮要求 helper 原生确认，核心签名 stop 实测见 QA；图形确认未操作用户实机。新名词和旧脚本 q/s 变化已写 USER-GUIDE/README。
- 下一步 M2.3b：明确确定拒绝/未知请求、持久 outbox/安全登录偏好及完整恢复，不自动转发真实令牌；M3 可信 TLS、设备角色、实际手机联调。物理手机/真实引擎/外部网络/额度未调用，Mac 旧 M2 UI 框架 teardown 问题尚遗留。详见 docs/adr/0005-managed-local-host.md 与当天工作日志。
- 2026-12-29 16:21 CST 用户主动测试新版程序坞入口及本机连接后报告「可以进去了」：真实用户侧进入工作台验收通过（用户报告，未读取其令牌或 DB，未独立检查迁移内容）。Git remote 空，暂未建立 GitHub 远端；Flutter 版本 0.1.0+1，历史里程碑标签保留。用户询问 v0.0.0001 版本命名，已说明当前尚未采用；当时尚未确认编号与远端可见性。

## 2026-12-29 · 首次公开源码发布准备
- 用户明确批准公开 Axis 仓库和 v0.0.0001 命名。首版以当前 M2.3a 为基础，内部 Flutter/Node 源码版本规范为 0.0.1+1 / 0.0.1。保留本地原始历史及资料，公开首版以独立脱敏快照为根。只发布源码，不包含真实运行数据、令牌、独立参考项目或未签名安装包。后续路线见 ROADMAP，发布规则见 RELEASE-PROCESS。

- 公开源码仓库已核验： https://github.com/Vguobing/Axis （PUBLIC，main）；首个开发预览 https://github.com/Vguobing/Axis/releases/tag/v0.0.0001 ，标签指向 f1eeee6。仅公开独立脱敏根及该标签，原本地历史分支/旧里程碑仍仅本地；发布未附安装包，当前打开的 Mac 应用未替换。下一步 M2.3b。

## 2026-12-29 · M2.3b-1 登录便利性与进程内权威恢复 / 最新本地开发
- 在本地 v0.0.0001 公开预览基础上继续使用 Dot 原生团队：后端查证、原生 macOS 文件授权、工作台恢复三方并行及根集成/独立审查。新增请求回执只读接口，精确 actor/key/target/digest，缺失≠未提交。三态控制、旧快照不重开反向审批，提交已确认但刷新失败明确提示，同键恢复工具不自动重发。无真实 AI、真实 shell 或用户费用。
- Mac 用户主动选择本安装的令牌文件且自愿勾选记住时，仅保存沙箱只读 app-scoped 书签；连接真实 host proof、authenticated state 成功后才保存可恢复授权。未读取任何真实 token 或正式 DB，选择/书签真实重启及签名升级尚未验收。用户当前已安装版本保持原状；未安装、未关闭正式应用。
- 最终 scripts/verify.sh：22/22 Node/Dart 实际主机与传输测试、26/26 Flutter 组件与单元、静态分析无问题；独立 Swift 安全文件/书签存储合成脚本 PASS；Mac Debug 编译+严格签名验证、iOS Simulator 编译 PASS。修正了首次回归中 fake 不完整审批回执、lint 以及测试夹具单次陈旧快照被后台轮询提前消费的三个问题；最终全量复验通过。
- 此批仅可恢复进程内原意图，退出后持久 outbox 尚未完成；普通未提交草稿跨开发者工具整个工作台卸载仍需改善。物理手机、用户 PowerBox、一键重开实际授权、跨签名持久性、真实 AI 未实测。下一步 M2.3b-2 先构建经验证的 runtime/journal/actor 绑定及安全最小持久 outbox，完成真实本机授权验收，才创建新发布序号。Git 本地提交，不推送/不打新 tag，公开仍 v0.0.0001。详见 ADR0006 及工作日志。

## 2026-12-29 · M2.3b-2 持久请求恢复 / 本地测试候选版
- 真实主机 SQLite v2 additive journalId、旧v2首次变更前一致备份（原v1迁移保留）、新增 journal proof/请求头、同 token 换新库拒绝旧连接。客户端 scope 绑定经验证 runtime/journal/host-admin。私有本机原子 outbox 仅保存严格校验的绑定/摘要/原 key，不写原文或凭据；写入成功后才发出工作台/决定请求。退出重开查询已提交回执，缺失只允许用户明确核对同一原内容/原键重试；不同 scope、未知或损坏 fail closed，无自动重发；陈旧待审批卡不启用相反动作。详见 ADR0007。
- `scripts/verify.sh` 最终 28/28 Node及实际 Dart 通信、41/41 Flutter（包括拆应用重建、缺失显式原键恢复、同token异库、旧审批卡、小屏键盘），静态检查无问题；Swift 安全凭据及文件 outbox 测试脚本全部 PASS（跨独立进程竞争/原子写、权限、损坏保留、上限）。Mac Debug 严格 codesign、iOS Simulator 构建 PASS。独立真实 Mac QA 程序启动→退出不停止后台→重开复用→签名停止四项 PASS；没有触碰正式运行库。实际断电、精准回滚同ID、真实手机、真实AI尚未验证。
- 已确认正式客户端未运行且8788无监听，使用可回滚 install-macos.sh 在稳定程序坞 `dist/Axis.app` 安装**本地测试候选版**，备份上一生成包；新安装 bundle ID/内嵌helper/strict signature核实。未自动启动、未读取实际令牌或 DB，用户首次启动时才自动一致备份与兼容新增 identity。已请用户主动选令牌文件、勾选记住、进工作台后 Cmd+Q 再重开点连接，反馈无需重选令牌是否成功（尚待用户验收）。公开仍 v0.0.0001；不推送、不提前打新标签。下一步根据实机反馈验证/修复后再进入发布门，继而 M3 安全真实手机和 M4 只读引擎并行准备。

## 2026-12-29 · 本机登录真实反馈修复 / 候选补丁
- 用户18:26报告重开仍需重新选择令牌；18:29明确说未看到记住选项。仅检查 Axis 专用沙箱固定目录元数据：已有 outbox 目录，凭据子目录及书签不存在。旧 NSOpenPanel accessory 的选项可发现性不足致未发生明确授权；尚不能据此证明系统书签持久化成功或失败。未读取令牌、书签或实际运行库。
- 原生文件选择前新增独立三按钮「仅本次连接」（默认）/「选择并记住文件」/「取消」，移除隐藏附件复选框；保留 exact sealed path、read-only scope、私有存储。保存/复原阶段有限脱敏原因与持久提示，失败不自动删除旧授权。Dart 每次显式点击合格本机连接（健康检查后）尝试恢复，不再依赖尚未返回的初始状态；认证同步后才提交。忘记仍为明确用户操作。
- `scripts/verify.sh` 最终28/28 Node/Dart、43/43 Flutter，分析无问题；Swift确切选择映射、凭据恢复失败保留/显式忘记及 outbox 五组安全测试 PASS；Mac debug严格签名、iOS模拟器编译 PASS。正式真实书签授权及重启仍需用户复验。用户正式GUI正常退出后，用 install-macos.sh 替换候选包，保留上一版本；未停止已有主机、不打开App。已请用户按新明确选项测试，不创建版本标签或推送。公开仍v0.0.0001。
- 用户同时反馈工作台固定不灵活并提供 Orca 与另一标杆界面图。下一步独立推进 M2.4 工作区布局：可拖动、收展、专注模式和记住非敏感布局；不把用户截图内容或私有文字提交。登录实机验证仍独立跟踪。

## 2026-12-29 · M2.4 柔性工作台 / 本地候选
- 用户18:32反馈固定 UI 不灵活，提供两个成熟工作区截图。接受共同原则：中央工作内容主导，左右辅助区按需使用，紧凑全局操作。未读取或提交截图里的私密文字/其他项目，未复制品牌、未伪造尚未实现的标签/插件/模型。当前实际实现拖动左右分割器（可键盘步进 / 双击还原），独立收展，中央占剩余空间，专注模式（不覆盖原偏好），恢复默认，Mac布局非敏感 UserDefaults（严格5字段验证，跨实例串行读写，不阻断业务）。Mac可缩至390×500可读单栏；缩窗临时压缩不改偏好。普通草稿和当前像素滚动偏移保留；长文本重新折行后的精确消息锚点待后续。详见 DESIGN/USER-GUIDE。
- 原生三个角色分工后独立交叉审查；共享队列跨State、实际宽度约束、迟到load+专注、无障碍增减值、分隔器键盘聚焦及窄屏边界修正。最终 `scripts/verify.sh` 28/28实际Node/Dart主机+55/55 Flutter（合计83），analyze无问题，三个Swift隔离测试脚本PASS（凭据、outbox、布局偏好），Mac debug 严格签名及 iOS Simulator构建PASS。独立 Flutter 离屏渲染脚本 `test_support/render_workspace_preview_test.dart` 单项 PASS，合成演练的默认/拖宽/专注3张图已目视检查布局空间与主要操作；使用系统/应用已有测试字体，仅导出忽略目录像素，不是实际原生窗口截图。
- 本轮尝试 `scripts/workbench-device-test.mjs` 实际Mac/iOS多端测试，隔离QA包成功编译，但 `Failed to foreground app; open returned 1`；约2分钟独立测试库仍只有初始合成种子、无消息/审批。只结束明确 QA 进程，runner exit79/未完成；不可认定实际UI或iOS业务通过。测试模拟器恢复此前Shutdown。未通过的不是上一轮已观察到的业务后teardown失败而是本轮前台激活/执行受阻；需后续真实视口验收。
- 复核正式GUI未运行、新书签尚未出现，使用原 install-macos.sh 安装含登录修复与柔性工作台的本地候选到原程序坞，保留之前生成版，strict signature通过。未停止已有后台、未读取真实运行库或令牌、未自动打开App。已请用户下次打开同时尝试明确的「选择并记住文件」和可拖动/专注布局；等待用户实际反馈。Git本地提交、公开仍v0.0.0001，未推送或提前发v0.0.0002。下一步收到登录与UI反馈再修验收；精确阅读锚点、实际Mac/iOS运行、正式签名升级与真实设备/引擎仍排期。

- 2026-12-29 18:56 CST 用户对新版登录与布局测试请求反馈「这次可以了」。结合前序重开测试，记录登录实机用户报告通过；独立只检查本应用专用书签元数据，授权文件已存在、0600，未打开或读取内容/实际令牌/数据库。尚待用户明确确认左右拖动及专注布局体验；软件未被我们打开或停止，未打v0.0.0002标签/推送。

## 2026-12-29 · M2.5 UI 产品视觉第一轮 / 本地测试候选
- 工作台整体重构：石墨色/品牌蓝与自有图标、项目会话导航、简化聊天输入和消息层级、审批全部/待处理、独立分组设置、外观与语言本机持久。继续保留柔性布局、专注、草稿和主机安全恢复。独立复审后修复迟到偏好读取、待确认终态过滤/锁、小屏原审批重试、配对提示与表单边界，未加入任何虚假引擎/插件/额度页面。
- `scripts/verify.sh` 最终 28 Node/Dart + 70 Flutter（98/98），analyze 无问题，4个原生隔离脚本 PASS；7张真实 Flutter 组件离屏合成图完成视觉复核。UI 实际窗口与实体手机仍须验收。详见当日 work-log。用户原有程序坞版与已确认令牌书签不动，升级可能引发 macOS 一次性重新授权；准备构建候选后请用户正常退出并明确同意更新。未 push/打 tag，公开 v0.0.0001 不变。
- Gravitas 主程序无完整公开源代码；PCAK 插件配置声明 ISC，含代码与测试，许可正文/归属待核实；Tabula UI 官方 MIT 源码可作为未来 Web 侧栏/设计系统候选。复用策略及证据见 [docs/research/GRAVITAS-PCAK.md](docs/research/GRAVITAS-PCAK.md)。不复制或执行参考代码，不改变主机安全路线；下一步 M3 实际手机安全链路与 M4 单引擎只读接口按既定门槛。
- 最终 Mac Debug（生成包增量签名重新密封，原 entitlements 完全一致、strict verify PASS）及 iOS Simulator Debug 构建 PASS。现有安装、真实 host/书签不变；实际客户端试用和正式发版仍未完成。
- 19:49 CST：用户明确同意升级 M2.5，已确认 Axis 正常退出；通过 install-macos.sh 更新原程序坞路径 dist/Axis.app，上一生成包保留；helper 独立打包，app sandbox 权限保持、strict 签名复验及 bundle ID 通过。没有打开 App、停止既有 host、读写正式凭据或数据库。请求用户实际体验、如需重新授权按原明确选项。用户指出设置仍不够简洁，要求持续优化并充分合法复用 Orca/Gravitas 等开源组件，中国用户默认中文。M2.6 优先设置和工作台减法、可用性/视觉复审；不换 Flutter 或增加未实现模块，不提前发布。
- 19:55 CST：用户进一步要求自主持续开发，视觉审美为第零要求，尽快实现最小可用版本；授权经测试和安全审核的 Axis 源码/交接文档直接推送到现有公开 origin/main（不限于一次，但不自动标签/发版、部署或推送其他分支/数据）。真实体验报告：Cmd+Q 无法退出软件，优先修复 Mac 原生退出（只退出客户端、后台 host 不动）；M3 安全手机同步、M4 单引擎闭环为最小可用主线。
- M3a 首个安全远程配对纯合约并行准备已完成：明确同一私有 LAN 的最简加密链路，默认关闭；邀请严格 HTTPS 私网字面地址、256 位随机一次性码、5分钟有效、TLS 指纹/runtime/journal 同 scope、过期重放拒绝。独立 Node 模块6项测试通过，未启动远端服务，未发行真实凭据/设备。见 ADR0008；下一步隔离 TLS/route gate，再实际设备信任与用户授权。

## 2026-12-29 20:00 CST · M2.6 已安装候选
- 实现更精简设置（主题/语言两行，通用/快捷键/帮助独立，英文可找 Language · 语言切回简体中文），工作台低频更多菜单；首次实用 Orca MIT 组合输入保护在 Flutter，未完成文字不误接管快捷键，版权许可随包。修复用户反馈 Cmd+Q 原生退出不响应：明确 AppDelegate 单次 app-local 键位与菜单正常 NSApp.terminate，后台不停止，系统原始退出流程保持；原生和物理键盘验收有别。
- 实际最终验证 34 Node/Dart +74 Flutter =108/108，analyze 无问题，5原生脚本 PASS；10张离屏合成图检查、Mac/iOS模拟器构建、Mac严格验签及 app 内 MIT 声明比对 PASS。20:00 按授权安装至原程序坞候选路径、保留上一生成包，不启动/停止既有主机、不读用户实际凭据。已请用户正常连接后单按 Cmd+Q，实际反馈待确认；升级可能需重新授权，普通未发送草稿仍仅内存。详见当日日志。
- 真实手机/真实模型还没有完成；M3a 严格远程邀请合同已添加，只有隔离测试无实际网络；M3b 合成 TLS 安全通道与权限路由为下一独立验收。不改先前安全边界。公开源代码 main 按已明确授权做单独审核与推送，不自动发布版本或上传构建与真实资料。
- 20:01 CST 经用户授权的源码推送已核验公开 main 指向 `630d6bedd4be69299b67ec99cb4b15bc96b4e0b1`，未经强推/标签/发布/上传生成包，只审核过的源码及文档，历史差异敏感键与本机路径检查0命中。公开 v0.0.0001 安装发布仍不变。
- M3b 随后完成合成 TLS 与路由门槛：正确 pin 成功，错指纹/CA/IP SAN 三类未发出 HTTP 请求，禁止重定向/明文、拒绝 admin/错 journal/撤销、邀请一次性消费和过期。5项新增测试及全量 Node/Dart 39/39 PASS。只在临时回环端口、本地合成证书，不集成生产 listener/发行真实设备；M3c 实现受控共享 store 与同一日志的闭环，实际 iPhone/入网授权后验收。详见 ADR0008。

## 2026-12-29 20:10 CST · M3c 同一日志隔离远程闭环（源码，非正式监听）
- `remote_store_bridge.mjs` 在实际临时 AxisStore 与两端回环 HTTP/HTTPS fixture 实现管理员明确发行一次性邀请、远端设备事务签发、复用同一日志与权限校验、消息/决策/回执，角色/地址/TLS/运行身份/日志 scope 精确绑定并存摘要。远端与旧本机设备认证、旧码及 admin 权限隔离，过期/撤销/错 scope/错 journal 拒绝，已消费邀请及未知响应不自动重发。真实合成同库验证 A拒绝0 B批准1、重启查原回执和同键1、异 actor及复制库换 runtime 拒绝；证书/端口变化必须显式重配，失效 scope 不可恢复旧邀请。独立同伴审查未发现未处理 P0/P1；回滚/同scope克隆风险留 ADR0008，不启用远端生产功能。
- 真实检查：`scripts/verify.sh` 46/46 Node及真实Dart +74/74 Flutter 共120项，analyze 0，5独立原生脚本 PASS；另在私有临时复制调试 App 的 helper 打包 strict codesign 并 import 真实打包模块图，通过、未创建 runtime。只增加 remote_pairing 依赖进入 helper copy list，无 remote bridge/transport；未安装或打开应用、未触及实际用户日志、真实手机、真实网络、AI。公开源码后续按明确授权审核推送。
- 下一个最小技术门 M3d 客户端：隔离 Dart TLS 先无秘钥发现公开 DER 后以私有信任锚、固定 pin/IP SAN/期限及身份严格校验才送请求；iOS Keychain/outbox exact role/actor/scope 与错误断线；证书生命周期/真实私有接口安全控制，实机签名、授权和 UI 操作再请用户。详见 ADR0008。当前 Dock 候选 M2.6 Cmd+Q 及实际记住登录用户反馈仍未确认，绝不以测试替代。

## 2026-12-29 20:24 CST · M2.7 Mac 一体化顶部（生成待安装）
- 用户 20:14 明确指出原生窗口栏和工作台工具栏叠加、颜色断层，给出成熟参考图。只读观察截图，不复制、不记录其中私人项目/对话/链接。原生 `AxisWindowChrome` full-size content view、透明 titlebar、隐藏重复标题、取消分隔线、保持真正三色原生按钮/系统退出；与 Flutter sidebar 表面色一致，原生本窗口主题同步；Flutter 单层紧凑工具栏、安全78pt保留，宽/窄/非 Mac分别约束，菜单、状态、布局、审批、恢复保持可达。连接/技术页占位同步，成功授权提示不再错误红色。实际工作台/主题合成图检查，不等同真实 macOS 窗口截图；测试生成目录已忽略。
- 工作台定向36项 PASS；隔离 AppKit 未显示测试窗使用真实 chrome policy，fullsize/透明/隐藏标题、原生三按钮78×44pt内、深浅色/系统模式均 PASS。Mac Debug 编译 strict codesign PASS，iOS Simulator Debug编译 PASS。普通用户当前 Axis 仍运行，未替换或关闭、后台 host/凭据/正式库不动；已请用户按一次 Cmd+Q 正常退出后更新新生成版（保留旧版）。真正窗体视觉、拖动、三色按钮/快捷键仍需实际体验。用户上次真实截图含记住授权成功提示，但未独立确认本次重开或 Cmd+Q。

## 2026-12-29 20:24 CST · M3d-1 隔离 Dart 传输证据（有明确生产阻断）
- 独立 `remote_transport.dart`/`remote_der.dart` 严格 private HTTPS、v1邀请、leaf DER pin、IP SAN、期限、双阶段先公开 TLS discovery 后每条固定证书认证连接；绑定远端 actor/token、认证 state 后才允许 mutation、异步前固定 payload、无重定向/代理/明文回退。实际 Node fixture 与 Mac Dart 7项普通测试通过，含同SQLite、邀请/审批/回执、错 pin/ SAN/过期/换证、缺 serverAuth EKU 不发 HTTP、错误身份不带凭据、两 actor 与 immutable intent。iOS实际 TLS信任 anchor未实测，模块未被正式 AxisApi/用户界面引用。
- **生产阻断：Dart 底层 TCP 已连而 TLS 握手停滞时，不保证及时取消 native FD。** 两项 strict opt-in `AXIS_VERIFY_STALLED_TLS=1 node --test --test-name-pattern=stalled tests/remote-dart-transport.test.mjs` 实际失败（仅独立测试子进程20s硬超时清理）；fallback isolate kill 实验也失败已撤，恢复7项普通通过基线。默认两项明确 SKIP 不宣称全通过，严格失败复现保留。此阶段仍安全 fail closed，不接入正式 LAN/客户端。下一步原生 Apple URLSession（task cancel+invalidate、严格信任 challenge）先实际隔离证书与 peer close验证，之后 iOS 客户端/keychain/outbox、设备信任。见 ADR0008。
- 合并回归脚本最终53/53普通 Node/真实Dart、2明确已知阻塞 SKIP、80/80 Flutter（133项普通通过）、analyze无问题、6个独立 Swift脚本 PASS。Mac M2.7和iOS模拟器编译及严格签名此前已验证（新增隔离 Dart模块并无正式 app import）。没有真实模型、真实手机、真实网络、实际日志、用户凭据访问；源码按明确授权经敏感路径扫描后推送。

## 2026-12-29 20:40 CST · M3d-2 原生 Apple TLS 取消技术门（独立合成已验证）
- 旧 Dart 底层 stalled TLS 取消阻断保留严格 opt-in FAIL 与默认2 SKIP，不使用旧实现做正式网络。新 `AxisPinnedRemoteTransport.swift` 仅独立 primitive（未注册 Flutter、未进 Xcode target）：单操作 ephemeral URLSession，固定私有 HTTPS / leaf DER pin + 显式 IP SAN/EKU/有效期 + 私有 anchor/正常 SSL policy/关闭 networkfetch+exceptions，禁 fallback/redirect/非信任challenge、无 cookie/cache/credential store、one-use body stream无替换、大小/超时有界，deadline/close 正常 task.cancel+invalidateAndCancel。真实合成 Mac native 11/11、无跳过，通过错 pin/SAN/证书/过期/错误EKU zero HTTP、同SQLite消息/审批/回执、丢失完整 POST响应不重复请求、环境代理trap、四个初始/身份后停滞 TLS deadline/cancel 均 1–8ms peer关闭且 probe随后仍活1.65–1.70s。独立复审无未处理P0/P1；原生 Mac技术门解决之前资源泄漏阻断，不等同 iOS runtime 或完整 session安全。
- 最终 `./scripts/verify.sh` 64/64普通 Node及真实Dart/Swift +80/80 Flutter 共144普通 PASS、旧 Dart2 SKIP（已知缺陷严格测试仍留）、analyze 0、7个独立原生脚本PASS；arm64 iOS15 Simulator SDK typecheck PASS（未启动模拟器或真实设备）。M2.7 生成 Mac包仍 strict可验，用户已安装旧客户端仍运行，未关闭/覆盖或修改正式 host；等待正常退出后按原授权更新。同一日志/证书 scope/actor 还需在正式 iOS client 实现安全通道、Keychain和outbox，实际系统代理/手机证书/取消/权限真实测试独立关卡。详 ADR0008 及工作日志。

## 2026-12-29 · M2.7a 防误触及候选更新
- 20:44 用户再次截图确认仍显示旧双层顶栏，根核实实际 Dock 安装包 20:00、合并标题栏候选 20:19，未把候选编译误当安装。用户要求必须连续两次 Cmd+Q 防误触。原生团队实现首次短提示、Q 释放后 2 秒内第二次才终止，自动重复、不同修饰、其他键、失焦和超时均不确认；显式点击退出菜单保留，独立后台不停止。设置说明同步。
- 隔离 Swift 双按/XIB、AppDelegate 对实际 FlutterMacOS framework 类型检查、原生一体式窗口及深浅色、Flutter 设置4项、静态分析均通过。实际物理键盘与窗口仍须用户验收。安装脚本增加运行进程双重检查，安装前需确认无客户端进程，上一生成包保留。
- 20:47 新 Mac Debug 构建成功；确认应用未运行后，安装至原 Dock 路径并保留前一生成包。安装包 strict 验签和 bundle ID 验证通过；重签后 Mach-O 的 __TEXT/__text 代码段与生成候选一致，App.framework 主文件 SHA-256 一致。未启动/关闭正式应用、未访问实际运行数据。已告知用户开启并体验顶部和双按操作。

## 2026-12-29 · M3d-3 iPhone 原生通道及会话门（隔离验证完成）
- 在 20:47 实际安装顶部和双按退出后，继续独立 M3d-3：native `AxisRemoteTransportChannel.swift` + 实际 Runner membership/AppDelegate 注册，精确 scope/opaque UUID/单飞/typed bytes/strict deadline；close detach 再取消，旧回包拒绝，固定脱敏错误。Dart pure `remote_contract.dart` 保留原接口兼容，`native_remote_wire.dart`+`remote_session.dart` 独立严格 identity/actor/token、单次配对、认证 state 前不允许 mutation/recovery、freeze payload 与回执/原键绑定、未知不自动重发。独立评审修复 open handle 微任务竞争、int modelCalls、重复身份 JSON、per-await 取消 signal 长期积累风险。原生网络层旧 Dart 不可靠取消仍不进入新正式模块。
- 实际分段全量验证：Node/真实 Dart/Swift TLS 64普通 PASS、旧 Dart 2 已知失败默认 SKIP；Flutter 全量108 PASS（新增28合成通道/会话），合计172普通 PASS、analyze 0、8独立 Swift脚本PASS。iOS simulator SDK 类型检查与 Xcode Debug 构建 PASS，actual debug dylib 链接两类；没有启动模拟器运行原生通道或接真实手机。未启用实际连接 UI/Keychain/outbox/正式 host LAN/真实 AI或用户数据。下一最小门：手机固定安全存储及原请求恢复、主机默认关闭的私有监听控制，之后请用户真机权限/签名与 A0/B1。详 ADR0008/PROTOCOL/TEST-PLAN 及当日日志。

## 2026-12-29 · M3d-4 手机凭据与恢复门（隔离验证完成）
- 21:07 用户实际反馈顶部双层和 Cmd+Q 防误触已处理，认为视觉仍可逐步向成熟参考改进；问关闭后后台状态及需要配合事项。经授权只检查 GUI/AxisHost 进程和回环监听元数据，21:08当时两者未运行/8788无监听，不停止任何进程，Dock 固定图标不等同运行。正常GUI关闭不要求停止独立后台，具体运行以连接状态为准；手机联动/首个真实引擎优先，视觉继续迭代。已回复等安全连接可测试再请实体机配合。
- `AxisRemoteCredentials.swift` 与 `AxisRemoteOutbox.swift` 实际 iOS Runner 注册与 PBX Sources；固定 Keychain generic password设备独享/WhenUnlocked/非同步，精确 schema/同记录幂等、不同/损坏/过期不自动更新删除，明确忘记指定ref；手机 outbox 单 scope/remote actor，message/decision 原键摘要，不写消息/令牌，私有目录和文件保护Complete/排除backup、flock/原子/fsync、异常 fail closed，same target+kind pending排他/精确删除。`RemoteCredentialRecord`/`NativeRemoteCredentials`/`RemoteSession` 显式保存且fresh验证、restore同scope原actor；`RemoteDurableSession` 持久先于 mutation、确认后精确清理/失败保持确认，首次确定4xx与原未知区分，查询拒绝仍未知，明确原内容/原key lookup后重试（无自动），Node摘要一致性、storage deadline/错误脱敏。原生注册无自动读取/联网，未来 UI 要统一串行状态轮询和耐久操作，不能 raw 网络绕过。
- 实际分段全量：Node/真实 Mac TLS/Dart64普通通过 +旧Dart2已知SKIP，Flutter132全通过（新增凭据10、outbox14），合计196普通测试；analyze 0、10个独立Swift脚本PASS。实际 iOS Simulator SDK adapter typecheck / Debug Xcode编译成功，debug dylib 有两新原生通道符号；未运行或安装 iPhone、未运行真实 Keychain adapter、假文件保护不证明真机锁机/排除备份实际效果。用户数据、真实网络、模型费用未访问。下一关：默认关闭的 Host 私网监听/证书和限速，明确本机管理员发行/撤销；实际UI入口/串行调度集成和实体设备同日志联调仍需用户授权。过期原actor的unknown不能自动迁移或丢弃，见ADR0008/PROTOCOL。

## 2026-12-29 · M3e 主机私网生命期与本机管理门（默认关闭，隔离验证完成）
- 三个独立原生Agent完成受限证书生成和存储、精确接口/lifecycle manager、TLS admission/容量/限流/慢流和畸形解析；根接本机显式 admin HMAC+instance/journal/nonce/参数，所有变更明确 confirm，status/interfaces也需证明，远端无管理路由。Node内置EC P-256 leaf、90天IP SAN/serverAuth/KU/CA:false、私有0700/0600证书材料及 manifest 排他fsync，已有错/坏/过期/IP变更不自动换证；Node与实际Mac native Swift SSL回环均接受生成leaf，用户实际证书未创建。实际 listener 仅显式命令后绑定唯一选定 RFC1918 OS接口，生产不允许loopback/wildcard/public；scope不可变，接口/identity/期限变化永久失效、自己连接关闭、无自动重配。独立检查修复本机stop需在HTTP drain之前close remote、统一interface grammar；TLS绝对deadline/并发/来源桶/限pair/单连接一次，非私网来源纯拒绝、重复敏感头及decoded JSON key、数字/UTF8/SAN边界；原生兼容Swift escaped slash，旧Dart阻断保留。真实局域网或公网均未绑定。
- 实际 `scripts/verify.sh` 98普通Node/真实Dart及Swift PASS、旧Dart2已知SKIP；Flutter132 PASS（230普通通过）、analyze0，10独立Swift脚本PASS。新增34 Node测试中证书9、lifecycle8、control6、capacity11均PASS，含真实同日志A0B1/重连、合成慢连接、默认普通host启动/status无远端证书/监听、拒滥权/重放、真实本机proof→隔离remote invite/revoke/stop、local host stop在慢请求drain时remote已关闭；真实生成证书Mac Swift一次public identity零秘密。Mac生成包临时副本helper模块依赖、实际strict签名和仅import测试，未安装或启动正式软件。多真实来源/路由、实际iPhone/Keychain/私网权限仍未验。
- 下一步是**把已完成底层接入实际 Mac 管理界面及 iPhone 界面**：Mac明确用户选择接口/开始、一次邀请/停/撤销；iPhone显式 pair/restore、共用serial gate、原请求耐久/回执恢复、复用现有工作台窄屏布局，禁止 raw io/远端 admin。之后才请用户数据线、明确真实私网入口/Apple签名信任/本地网络许可，真正同一会话两端闭环。首真实AI仍单独授权。本轮无真实用户数据/实际LAN/模型/安装；用户当前Dock版M2.7a不变。详 PROTOCOL、ADR0008、TEST-PLAN 及 work-log。

## 2026-12-29 · M3f Mac/iPhone 实际配对入口和工作台（合成验收完成；真机准备中）
- 本机 `AxisApi` 新实际 remote controls，签名管理员当前runtime/journal/instance/shortnonce/action/params，fresh proof+专用直接loopback HTTP，无盲重试；host capability `remote-control-v1` 仅当前支持实例，旧/重启变化明确重新验能力。Mac `remote_devices_dialog.dart` 已接工作台更多「手机与设备」，默认关闭、手选私网和可改建议端口、确认启停和撤销；短时邀请仅明确生成，隐藏、copy前再核同scope/期限、未知须刷新，无自动打开LAN。执行中防误关闭dialog，App Cmd+Q仍正常。iOS正式 `RemoteAxisHome` 作为main入口，旧合成AxisApp默认local兼容；明确粘贴邀请/remember可选/显式saved restore/forget、设备离开断开，临时inactive权限弹层不误取消；共享serial gate/epoch/monotonic snapshot，真实同scope耐久消息/决定、exact title/description/id/rev/digest/choice/retry binding、原请求明确lookup/重试而非自动，known commit+cleanup pending分离。不支持管理员或旧Dart io；仅复用窄屏AxisWorkbench。补中文Local Network用途，未扩大ATS。
- `scripts/verify.sh` 实际98 Node/真实Swift/Dart普通 PASS、旧Dart2已知SKIP、Flutter156 PASS（新增24：真实localhost admin API8/设备panel6/手机UI6/菜单1/启动1/合成视觉2），合计254普通，analyze0/10独立Swift scripts PASS。独立审查修正能力marker、模态执行/复制状态过时、手机暂时inactive/真离开/慢存储/审批重试上下文/已确认清理未知/旧序号，合成1000×760 Mac对话框和390×844 iPhone登录页面渲染并目视复查（不是实际用户屏幕）。实际Mac Debug/iOS Simulator Debug/unsigned iOS Device Debug编译成功；Mac增量外层签名失效但子framework单独有效，重新seal生成候选保留原identifier/entitlements/flags及严格验签。21:43用户明确授权后确认GUI未运行，安装至原Dock路径且保留旧生成包，strict及实际host源码一致验证通过，不由助手自动启动。真实iPhone通过有线识别/paired/开发者模式已启；用户已授权临时指定LAN及测试安装，**尚未安装/实际启LAN或访问用户运行库**。实际Apple签名发现没有匹配Axis/设备的现有描述文件，已请用户明确授权Xcode使用现有团队必要登记；不得把Apple ID/UDID/team/证书密钥写项目或公开。
- 下一步：取得签名许可后实际本机开发签名（无付费、不开其他账户），只安装本次候选到已明确有线设备；由用户在系统需要时处理信任/网络权限。实际临时私网前确认同WiFi用户选定接口，使用无害演练验证Mac→手机→Mac A0/B1、断线查询原键/撤销，完成后关闭临时监听；不调用真实AI。若实际设备/账号需用户动作须明确报告。之后再单独获首个真实引擎授权。

## 2026-12-29 21:51 CST · M3f 真机安装完成，双端真实联调待验
- iOS Device Release 无签名编译通过；用户明确同意使用既有 Apple 开发团队为 Axis 和唯一有线测试设备办理必要开发授权。经 Xcode 自动签名 Release 构建成功；严格验签、应用 bundle、描述文件与签名 entitlement 匹配、有效期限和目标设备授权均通过。安装命令成功，真机应用清单中确认 Axis 已安装。没有切换开发账户或购买会员，团队与设备标识、签名材料、系统安装包不进入仓库。
- Mac 原 Dock 版已更新；手机安装不等于应用启动、配对或联调成功。请用户启动手机端确认连接页，随后按明确选定的私网接口及短时邀请做无害同步、A0/B1、断线恢复和撤销/关闭测试。真实连接尚未开启，无真实 AI 调用。

## 2026-12-29 23:02 CST · M3f 实机联调暂停，配对体验阻断
- 使用真实 iPhone 安装版与 Mac Dock 版，用户确认手机连接页面；实际 Mac 登录保留原授权，独立无害演练会话成功创建、手机与设备界面及显式私网启动成功。iPhone 镜像能够打开 Axis，但将 Mac 的一次性邀请复制后，镜像快捷键粘贴未把邀请传到 iOS 隐藏输入框、编辑菜单粘贴不可用；实体手机使用与镜像切换亦增加摩擦。不能断言为 TLS 或网络失败，未开始真正配对、消息/审批/重连测试。
- 用户明确本晚不再测手机端。镜像实际已退出；Mac 当前临时网络监听已使用精确身份验证的本机 remote-stop 请求关闭，控制面复查 closed、系统端口无监听，本地主机 health 正常。未保存手机凭据，无真实模型调用。
- 下一步先优化配对体验：考虑 Mac 显式显示短时一次邀请二维码（不进入日志/截图/系统剪贴板）、iPhone 主动扫码并确认，保留粘贴备选；先用合成资料及隔离平台验证，不将真实配对码用于测试日志。再实测同一会话消息、A0/B1 与断线恢复/撤销。真实一引擎仍在该闭环后，另行明确授权。

## 2026-12-29 23:32 CST · 夜间自主开发与剩余板块盘点
- 用户明确要求夜间继续其他板块，配合明天集中处理。新增 [MVP-STATUS](docs/MVP-STATUS.md) 的全模块实际状态/剩余范围/验收顺序、集中审核清单。手机及临时网络未操作，保持 23:02 已验证的关闭结果。
- M4 独立合成只读适配器（6测试），项目/会话精确范围、事件有界分页与游标、真实模型及用量明确未知，无真实引擎、用户历史、生产 HTTP/UI 或执行。工作台容量修复（2新增测试）：新任务预留双写/既有审批审计，超限不新增，旧任务原键/终态仍可完成。全量 106普通 Node/真实Dart/Swift +156 Flutter=262普通 PASS，旧Dart2 SKIP，analyze0、10独立Swift脚本PASS。
- 真实手机配对尚未成功，优先简化邀请后实机双端验收；真实单引擎需明确选择/范围/额度，M5真实动作、M6多引擎编排、M7正式发布仍未完成。本次无安装、正式网络/用户DB/真实模型或付费；最新工作见当天日志。

## 2026-12-29 23:47 CST · 完整产品目标与实际本机历史功能
- 用户 23:36 明确最终目标完整可公开产品、23:42 强调 UI 品味；[PRODUCT-RELEASE-CRITERIA](docs/PRODUCT-RELEASE-CRITERIA.md) 列十大正式产品系统与发布验收，M1–M7 仅中间阶段。DESIGN 继续第零要求，合法复用 Orca/适当独立组件，未获许可的 Gravitas 应用代码不复制。源码须与真实测试/设计/安全/运维交付同步。
- 本机 `history-v1` 精确会话分页（4后端、1真实Dart→Node、7Flutter新增测试）、主机最新100条兼容、客户端点击一次最多50/保持滚动位置、同日志连续接续/过期丢弃/明确500缓存上限，旧主机/手机暂时不支持分页且诚实标注。实际合成桌面截图检查、274普通回归 PASS（旧Dart2 SKIP）、静态分析0、10独立Swift脚本PASS；Mac/iOS模拟器编译过，生成Mac候选 ad hoc 外层保持原权限后严格验签。未安装或打开实际应用、未测试手机、未接真实 AI。继续全产品路线，明早集中汇报需用户亲自配合项。

## 2026-12-30 00:11 CST · 四路原生并行、扫码与工作台体验候选
- 用户前日23:58提出并行。四个原生子 Agent 同步完成不同文件：Mac二维码显式显示、iOS主动扫码与严格原邀请 parser/确认、工作台窄/宽双语深浅的视觉精修、M4独立合成只读授权 gate。负责人整合、实际视觉检查及统一全量；独立 review 指出相机失焦可能系统截图 P1，已实现 active scene 才显示 preview、inactive遮蔽和真实后台取消，实际 OS 照片/权限/锁屏仍须实机。
- Mac QR 仅本机 5min 一次邀请，精确 scope fresh 校验、可隐藏/过期/刷新清理，无额外网络协议或自动连接；手机主动点击才请求相机权限、扫描后显示可信 Mac 地址再显式配对，复制粘贴兜底仍在。M4 合成 scope/actor/grant/current policy/过期/撤销与独立 cursor，未进入真实引擎。用户原本要求完整公开产品及 UI 品味持续执行。
- 实际全量118 Node/真实Dart/Swift普通 +179 Flutter =297普通 PASS，旧Dart2已知SKIP，analyze0、12独立原生脚本PASS（含 CoreImage→Vision固定合成码与iOS gate）。5张工作台、2张Mac码面板、2张扫码/设备入口离屏图查看；Mac Debug strict 和 iOS Simulator Debug 编译均PASS，二进制及相机权限本地化资源验证。未安装或启动正式 App/手机/相机，不启真实 LAN，不读用户 DB/真实引擎、不消费用户模型额度。
- 实际安装仍上一版 M3f，下一次用户方便再更新候选（现有 Apple开发团队同一设备授权适用范围内）及验收实际扫码→可信配对→Mac/iPhone同会话/拒绝A0批准B1→重连/撤销→关闭临时监听。真实引擎选择、是否耗额度及范围集中审核，其他产品开发并行推进。[最新工作日志](docs/work-log/2026-12-30.md)。

## 2026-12-30 00:35 CST · 手机端远端只读历史链路
- 三路原生子 Agent 完成实际远端 Store Bridge history-v1、Apple native/Dart wire精确只读 route、RemoteSession + RemoteAxisHome 受信能力发现和滚动锚历史 UI。另一原生独立审查无明确 P0/P1；旧 host/identity/state 兼容，真实 demo同journal已有权限、真实项目ACL与真实引擎尚未实现。附实际 Apple TLS 到临时同 SQLite113条全历史的无mutation验证、14类拒绝及1..50 cursor上限。
- 实际完整123普通 Node/真实Dart/Swift +188 Flutter=311普通 PASS，旧Dart2 SKIP，analyze0、12独立Swift脚本 PASS；Mac/iOS模拟器编译 PASS（Mac 生成候选外层 ad hoc重新封签，原 entitlement字节一致 strict PASS）。390×844合成手机图目视，150/200且原消息101锚保持；绝不称实际手机可用。本晚未安装/启App、手机、实际相机/网络/数据或模型。产品仍朝完整公开版推进。
- 白天集中处理：更新实际 Mac/iPhone（本人方便时确认设备信任/扫码相机/本地网络及临时私网安全），真实手机同会话双向 A0/B1、旧记录、重连/撤销，结束关监听；明确选定实际只读引擎/作用域/是否耗额度，随后才接实事。仍待完整检索/归档/实际项目授权、真实执行、多引擎编排/额度、正式发行及跨平台实机等。见 [最新日志](docs/work-log/2026-12-30.md)。

## 2026-12-30 09:15 CST · 最新 M3h 实机版已更新
- 用户确认已接线；最新 iPhone Release 使用已授权同一开发团队/有效设备描述文件建成、验签、保持原 entitlement、双语相机用途资源核验；实际安装并按 bundle ID 验证。Mac 旧 GUI 正常退出、本机主机身份验证后安全停止，原 Dock 路径安装最新候选并保留备份，strict签名/实际 helper历史源码一致；真实打开连接并已同步。
- 实际设备、扫码入口源代码已到实体设备；真实私网仍未开启/待用户明确确认，扫码配对、A0/B1、真实双向聊天/历史/重连均尚未验证。避免手机镜像；次步本人在可信私网确认开启，再扫码。无真实AI/费用或正式发行。

## 2026-12-30 09:34 CST · 实体 iPhone 扫码立即退回修复
- 用户实际点击扫码后黑屏立即返回，Mac 临时私网监听已实际开启（未证明配对成功）。独立原生复查确认 Flutter iOS engine 的 presenting controller `viewDidDisappear` 发 paused，Dart 正确将真实后台当离开并取消扫码；原 `.fullScreen` 误触发该链。改 `.overFullScreen` 仍保持全屏不透明相机页，保留真实 app/scene 后台取消、失焦掩蔽、权限及一次性邀请确认；实机修复结果仍待用户重新打开扫码页验证。
- 扫码入口旁新增正在打开、相机权限/中断/无法展示/无效 QR 四类本地化可见反馈；不打印原生私密错误详情或邀请，不自动重试/配对。Flutter 静态分析无问题，17 项相关组件回归通过（含 390×844 可见错误及旧真后台迟到丢弃），Swift QR gate/preview/text 与 plist 检查通过。
- 最新 iOS Release 编译、原已授权设备/原 profile 签名、strict 校验、同原 entitlement/bundle/相机资源验证均成功；已按同一 bundle ID 原位更新此前有线实体 iPhone，并过滤应用清单确认安装成功，保留旧候选，未镜像或读取手机其他内容。Mac 安装不变。先验收相机页稳定，再使用新一次性二维码；双向消息、A0/B1、历史/重连与临时监听安全关闭仍未完成。

## 2026-12-30 09:44–09:51 CST · 实际扫码通过，配对预检诊断
- 用户确认修复版实体 iPhone 真实扫码已 OK；点击配对并连接后得到泛化「无法确认主机状态」。本机管理 proof + journal 验证通过，私网监听仍 active，授权设备清单过滤 remote=0，未看到新配对成功。独立直连 TCP 与使用原公开证书/精确 pin 的 Node HTTPS health=200；同 iOS Swift 源码编译的 Mac CLI 对该实际私网健康读取却 deadline（Mac CLI 环境，不代表手机），因此不能宣称是路由/权限/证书任一已确诊。让用户确认 iPhone 本地网络权限及同一 Wi-Fi。未重发 POST 或生成/读取真实邀请、未修改网络。
- Apple TN3179（https://developer.apple.com/documentation/technotes/tn3179-understanding-local-network-privacy）说明首次本地网络权限可能在用户回应前失败；独立原生复查建议只对公开 identity/health GET 允许 waitsForConnectivity，保留原 deadline、TLS pin/SAN/EKU/身份和不重放 POST；实际权限弹窗/原因仍需真机验证。Dart 显示明确预检、未知配对提交、已接受但同步未完成的不同提示；只在确定从未尝试配对 POST、网络失败/超时且邀请仍有效的情况下保留原遮挡字段及到期清理，必须用户主动再次点击。真实后台清理、未知提交不保留/不自动重试、原凭据安全不变。
- 39项 Flutter 相关回归通过（3新增覆盖第二次身份预检、POST不确定、已配对但同步失败），静态分析无问题；12项独立真实 Apple TLS 合成回环全部通过（包含失联/取消迅速关闭、错 pin/SAN/EKU、数据不重放），原生 channel/scope脚本通过。待重新编译签名与实体 iPhone 更新；扫码已验，配对及真实同步未验。

- 09:53 补充：用新只读等待策略的同一 Swift 实现临时诊断副本访问实际已授权 Mac 私网身份 GET，看到 TLS challenge、pin 和系统信任通过，HTTP 响应及一次交易，无敏感内容输出，精确 identity 验证通过；与此前 Mac Swift deadline 不同，但不能仅凭前后两次断定原因。实际新 iOS Release/Xcode 原签名/strict/原 profile 和 entitlement/bundle 检查通过，同一有线 iPhone 原位安装并核实应用清单；原版保留。待用户明确确认本地网络权限与真实配对。

## 2026-12-30 10:36 CST · 实体手机配对通过，持久授权待复验 / 最新
- 用户报告扫码后配对成功、无法确认授权保存；真实 Mac 可信管理状态确认新增有效设备1台，私网 listener active。该提示在201及初次认证 state 接受后才出现；未证明钥匙串保存或实际双向会话。指定无害演练会话 Mac 测试标记已确认入日志一次，未调用 AI，等待手机看见及回复。保留现场，不重配、不撤销、不退出当前设备。
- 发现 Security.framework generic password 查询 MatchLimitAll 与 ReturnData 组合不受支持，合成 mock 原来放行。修复为只枚举安全属性，再 MatchLimitOne 本机非同步精确读取属性/数据/持久引用，前后校验唯一同安全属性、access group/可用日期；禁止覆盖或自动清除。显式返回 sync=false 仍必须验证，真实 iPhone Keychain 返回形状及错误码未核实。新增 failure/冲突/已提交但 readback 失败/迟到重复等合成回归；原生3套 PASS、真实 iPhoneOS ARM64 SDK 类型检查 PASS、23 Dart/Flutter 相关用例 PASS、analyze 无问题。用户指导：前台点击「重新连接（本次授权）」复用原 actor，不重扫。修复尚未安装到正在使用的手机。
- 正式异网要求已按用户确认纳入 ADR0009/路线/发布门槛（f3cdd5b）；本次局域网成功不表示蜂窝网络、中继或外出连接已实现。

- 10:47 后续：用户确认自主实机联调；af52fc5 同 profile/entitlement/strict 签名核实后原位更新到同一 iPhone，安装及启动请求成功。原已配对记录保留，当前手机真实持久授权恢复与双向会话尚待确认；不自动删除/撤销/重配。

- 11:05 用户确认新修复版手机连接 OK，但界面反复闪烁；Mac 确认新有效设备记录（总有效2条），不推断持久授权恢复方式，不撤销旧记录。指定演练 Mac 标记存在，尚无后续手机消息；双向/审批/重启核验待进行。手机后台获取快照不应出现反复进度条、恢复栏或布局挪动；原生 Agent 独立处理，异网 relay 另做隔离合成基线，尚未集成。

- 11:11 M4 纯合成项目注册关系/访问策略接入已有只读引擎授权门，5新增集成用例、18相关测试独立 PASS；无实际目录、账号、引擎、数据库或生产 route。维护正式 ACL 仍需可信主体/registry/journal 持久集成。

- 11:13 手机轮询闪烁代码修复：静默单飞读、snapshot/outbox 原子发布、真实错误、前台用户操作原范围/代际/摘要复验后再执行。74相关 Flutter、全量 verify.sh exit0（203 Flutter PASS、12原生脚本，旧 Dart stalled TLS 已知 opt-in 跳过）、iOS 无签名 Release 候选构建成功。未安装或关闭当前实体连接，下一轮集中真机复验。异网 relay proof 5/5 是同进程回环，尚未跨进程或部署；最新合成项目权限契约18项通过。真实引擎尚未启动。

- 11:16 用户反馈退出后无法恢复、3条同名设备及请求完整机型。管理员可信统计确为3条有效同名授权；授权镜像实际点击「使用已保存授权」复现通用错误，未读实际凭据/再次配对/撤销。已退出镜像。v1 新邀请生成新 actor；ADR0010 设计安装级 P-256 proof、明确同身份轮换、v1 不按姓名合并；分别开发 iOS 恢复/全机型、桌面授权清单和合成身份协议。异网跨独立进程证明10/10通过，main 76c6962，仍无部署。

- 11:28 设备身份 durable additive 隔离 SQLite 测试24/24（生产未接入、v1仍可重复）；Mac 授权记录优化 222f207 已推送，13常规+2合成视觉通过。手机候选加入优先使用已有授权、真实机型新配对名称、可核对尾号、分类错误/白名单诊断阶段；79相关Flutter及native测试通过；同原签名候选实际原位安装并启动。镜像暂提示手机使用中，后续实测恢复定位；不重复配对/删除。

- 11:28 Mac 新版实际构建、干净退出/原路径安装、重开使用已记住本机授权、真机 UI 授权列表3条独立状态、返回工作台全部核实；本机主机 proof/journal 与原3条授权不变。iPhone 新版已安装，镜像等待手机锁屏，暂未定位该 Keychain/身份具体阶段。等本人空闲锁屏，继续仅旧授权恢复读测试，不发出新配对。

- 11:33 隔离真实 loopback TLS/SQLite v2-only bridge 源码与7新用例，相关54/54独立回归通过，协议能力、固定路径、旧 bearer 指定 bind、拒绝降级、same actor 轮换/回执、共享限流。尚未接真实 listener/control/helper/app，存量3条不变。手机镜像仍显示使用中，保存授权具体诊断等本人空闲锁屏。

- 11:34 Swift↔Node P-256 exact v2 proof 互操作合成通过，实际 iPhoneOS SDK typecheck PASS；verify 已纳入原生脚本。正式 native Secure Enclave/Keychain adapter、channel 和 route/UI 未接。既有 iPhone 恢复诊断等锁屏，旧授权不动。

- 11:38 安装级 Secure Enclave 不透明密钥封装、独立加法 Keychain slot adapter 合成3套及实际 iPhoneOS SDK typecheck PASS，verify 纳入。未注册实际 app/channel 或访问真实 Keychain；需可信 app group、真实硬件/保护属性复验。

- 11:40 关键真实证据：iPhone 新版已实际显示完整型号 iPhone 15 Pro Max，旧授权恢复报固定 sync_invalid（Keychain 返回同步属性类型异常），确认此调用尚未连接 Mac，保持原3条授权。独立修复需证明精确非同步项及无同步变体，不凭类型猜测。主机 opt-in v2 admin/lifecycle 源码75相关隔离 PASS，默认不启用，真实 DB 无迁移；原生/Dart 客户端继续独立开发。

- 11:46–11:49 **首次物理 iPhone 局域网恢复、双向消息、A0/B1 与断开重连完整演练通过**。真实 sync_invalid 针对性兼容仍坚持 exact非同步属性和无同步项双检，native fake 与 SDK、Dart10、同签名实际更新通过。镜像亲自恢复第一条原授权，无新配对；完整型号真实展示；手机收到 Mac 测试并回发一次；真实手机拒绝A=0、批准B=1，断开重连同 actor 历史保持，Mac可信实际日志复核同3条旧记录、效果0/1、无模型。镜像已关闭。未做真实撤销、24h后的长期续期、异网或正式引擎，重复设备身份v2仍待端到端集成。

- 11:50 原生 v2 enrollment-only typed TLS lane 真实隔离3/3、Swift3组合成、SDK typecheck PASS，旧 V1 12/12原生TLS回归；当前 Flutter channel仍legacyV1（真实闭环已验）。需接 v2 authenticated workspace/state、native 安全 credential 持久化、可信 UI/原生channel和 Mac 明确 opt-in；禁止自动切真实host或去重。

- 11:58–12:00 V2 长期身份安全边界继续收敛：显式准备事务同时将 SQLite user_version 从2升至3，私有备份仍为2；表/marker/版本不一致拒绝打开，不静默修复。实际上一版已提交 Host 仅在临时源码副本上验证拒绝新V3；新版可重开，上一版可读独立预迁移备份。旧 V1 remote issuance/bridge 自身也拒绝已准备 V3。保留真实现有 V1 数据/运行/连接，不执行生产迁移。新增专属 V2 本机 HMAC 授权清单，明确首次建立与凭据签发时间、同名历史，不等同在线。Swift 分离 authenticatedReadV2 lane（仅 GET state）与 enrollment-only、legacyV1；实际临时 Node SQLite+TLS 3/3、Swift 原始中英文/emoji 消息经 Dart 合成 wire 解析成功。V2 独立安全钥匙串 vault 合成3组和真实 SDK typecheck，数字0必须再证非同步，8个只增槽位、同身份轮换、不覆盖/删除V1，仍需正式生命周期设计。独立 Dart V2 admin、list、auth read及 enrollment 21/21，另会话完整导出纯模块6/6，共27，静态分析无问题。根复跑相关主机25/25、原生三组测试脚本及跨语言重放通过。尚未注册真实客户端 V2 native/PBX/channel、写路由/恢复/撤销 UI；真实 iPhone V1 完整闭环保留，真实 V2、异网、真实引擎与正式发布未完成。

## 2026-12-30 12:16 CST · 工作台/真实目录/进程监管/保存边界
- 工作台跨项目搜索实际组件：当前已授权快照全局匹配会话，重复标题附项目名，点击匹配项目进入真正匹配的会话；Esc 清除保留 IME，Mac⌘F 发现性；合成中英文深浅稿目视，39项相关组件测试 PASS。普通 app 不显示未接通功能。导出菜单可注入，绑定打开时的精确会话/范围；完整 JSON 摘要/完整历史分页、只导出选定时点消息（不含内部ID或凭据字段；原文可能含私人信息）、500条/8MiB上限、不输出不完整文件；用户明确选择后重新验证主机/原日志/会话再提交一次，迟到/更换/取消不写，不确定不重试。主界面实际路径用合成会话/假保存 panel 12/12 PASS，未启用生产导出。
- 实际 macOS 沙盒 QA：独立唯一签名 QA bundle，只含 app-sandbox 与 user-selected.read-write，明确点击真实原生面板，选择专用临时目录内新合成文件。返回 `unsafe_destination`，确认目标文件未生成，独立程序已按精确进程路径结束。不是用户真实文件；不得将合成文件系统测试的成功视作 PowerBox 成功。失败可能是仅文件 grant 不允许打开父目录 descriptor，具体失败点尚未证实；不降低权限/覆盖/原子发布保护。继续独立验收用户明确选择导出目录的授权方式（只处理生成的文件）；保留默认隐藏，当前 macOS entitlement / 已安装 app / 运行 host 均未改。
- 项目注册：独立私有 SQLite 元数据、明确可信本机管理授权、精确 POSIX canonical path 和 inode/出生时间/祖先身份校验、拒绝 symlink/重复/嵌套、明确 stale/revoked tombstone，旧 ID 不自动恢复；10新+18原有28/28通过。不读取目录内容、不授予 cwd/文件或实际引擎权限；未来真实文件访问需要独立 descriptor-boundary。合成 subprocess supervisor（固定测试程序、有限输入、无 shell/stdin/网络、单次派发、有限输出、取消/超时/未知、迟到输出拒绝）9新+18原有27/27通过；不是实际 AI/进程树 containment，进程崩溃后的持久调度待实现。
- V2 native typed actor-state verifier（真实隔离 TLS 4/4、fake 3组/SDK PASS）、one-shot enrollment coordinator 4组/SDK PASS，确认邀请、原 key、精确 actor-state 后才生成 vault evidence，另行明确保存同意；纯原生源未注册真实 app 或 channel。Mac AxisApi 新 V2 只读授权清单使用同一单飞/匿名 fresh HMAC 双 proof，不迁移/启用；真实临时 host/Dart CLI 已验证，修复 pure Dart CLI 引入 dart:ui 的传递依赖。新增 ADR0011 长期前台续期和旧代凭据回收仅提案，待审，不改变实际V1授权、更不清理旧记录。

- 12:20 完整 `scripts/verify.sh` exit0：Node 主套 197 PASS / 2 已知显式 opt-in 旧 Dart TLS stall 路线 SKIP（原生通道对应真实隔离已过）、Flutter 259 PASS、静态分析零问题、19个原生隔离验证脚本均成功。前两轮发现旧合成用例还在 V3 准备后创建 V1 actor、旧移动入口断言不允许第11:40实际机型显示，修正为迁移前建遗留记录、只允许无凭据且无参数的型号显示，仍拒绝自动配对/保存授权访问。macOS Debug 真实候选构建成功，未替换现有安装或运行主机。导出生产默认隐藏，目录选择替代方案已在隔离代码/测试中推进，待真正 sandbox 验收，未扩大实际应用权限。第一条真实 AI 路径优先考虑已确认存在的本地模型服务；本机服务仅只读目录检查，未运行任何模型、拉取、改变设置或发出公网请求。正式试验必须证明具体本地模型、服务拒绝 cloud 路由、资源/数据范围及授权；官方资料：https://docs.ollama.com/quickstart、https://docs.ollama.com/faq 。不得将 loopback 等同无云或承诺没有第三方额度风险。

- 12:38 后续独立验收：目录授权替代方案通过 Swift 6 临时文件系统回归（目录身份、一次性句柄/期限/摘要、祖先及暂存符号链接、并发目标碰撞），私有 0700 staging 目录、0600 payload、校验后同卷独占原子 rename，禁止覆盖；未知身份/结果禁止自动清理或重试，崩溃可能留独立私有临时目录。独立新签名沙盒 QA 候选只含 sandbox 与明确选择的目录读写权限，成功构建并验证签名；本轮尚未打开真实 PowerBox 面板，不能宣称保存已可用；正式 app entitlement、UI 开关、真实项目文件均未改。新增脚本纳入 verify。
- 本地模型候选 Ollama API 严格合成适配器 11/11 root 独立验证通过：固定高端口回环模拟服务、唯一明确 model/digest、前后 catalog 检查、显式 scope/单次短文本、限制资源/响应、拒绝云标志/DNS/代理/跳转/工具/自动重试，已派发后的任何不确定不出结果。该适配器故意拒绝实际服务端口，模型名称在真实 API 不能保证派发时 immutable digest，回环不保证不走云。真实服务/模型/用户项目/付费 API 从未调用，真实 no-cloud/egress、模型身份固定与持久执行授权仍为正式接入门。下一步优先独立执行台账与可验证纯本地短文本试验方案，而不是仅增加模拟功能。

- 12:43 本地引擎执行安全闭环：新增隔离元数据执行账本（同 journal、actor/project/session/engine、唯一审批和请求、固定模型与精确输入 SHA256），SQLite durable claim 后才产生一次性 permit；重启未 claim 确定未派发，claim 后 unknown，取消不证明停止，拒绝晚结果/同审批重派；异步授权/thenable 不放行，显式可信模型摘要及引擎 allowlist。固定 Ollama 合成 runner 按 exact UTF-8 摘要和显式 fixture mapping，prepare→claim→consume→同步 adapter.start，只有持久完成回执匹配 output digest 后才暂时交付文本；撤权/超时/丢回执/取消/失主均不发布且不重试。真实子进程 SIGKILL 恢复台账，root 复跑 48/48 相关 PASS（账本13、runner7、协议11、目录10、只读引擎门7）。隔离台账未接真实 DB、任务/会话日志、生产 route；只保存摘要不保存文本，完成后丢失交付不能恢复正文，正式执行须额外解决同一权威日志输出原子提交、进程生命周期与真正无网。
- 真实路线调查：已安装 llama.cpp CLI 链接网络相关库，Ollama loopback/no-cloud 开关本身不证明 OS 无公网。首选独立原生 app/helper、固定只读模型权重和硬性资源界限；官方 https://docs.ollama.com/faq 及 https://developer.apple.com/documentation/xcode/configuring-the-macos-app-sandbox 。独立 ad-hoc signed CLI（仅 app-sandbox entitlement）真实运行在 main 之前 SIGTRAP；显式附加 deny-default Seatbelt 合成试验亦在 main 之前 SIGABRT，dummy 仅有正向基线，无运行态网络拒绝证明。停止两条路线，不放宽或绕过，不启真实模型/下载或修改系统/现有服务；构建独立 signed AppKit QA 候选，待实际用户授权启动及无网证据。所有真实连接保持。

- 12:47 桌面/手机共用工作台长聊天优化：距底部超过阈值才浮现「回到最新」，滞后防闪；阅读旧消息时新消息不强制拉动，返回后保留原草稿/键盘焦点，分页历史锚点、连接范围与会话切换保护，用户主动滚动取消后续定位，窄屏/键盘过小时隐藏，不请求主机或捏造未读数。独立84项定向 PASS（4新增）与三组中英/深浅/窄屏合成截图目视；负责人查看全部三图。Mac Debug 候选实际构建成功，尚未安装/重启真实客户端。
- 12:47 独立 AppKit 无网合成 QA 源码/receiver/诊断记录加入 repository；ad-hoc strict/deep 验签及 entitlement 仅 sandbox=true，本次仅构建，禁止视为运行态 PASS。另两条已失败 CLI 路线保留 opt-in 诊断，普通套件明确 skip；没有真实模型、下载、用户数据或全机网络变更。两个独立沙盒 QA（目录保存、无网 helper）已一次性向用户请求临时运行/合成验证批准，未实际启动，不影响现存手机连接；参见 services/host/native/NO_NETWORK_QA.md。
- 最新全量 scripts/verify.sh exit0：Node 228 PASS/3 SKIP（两个已知旧 Dart TLS opt-in 与本轮未完成无网 opt-in），Flutter 263 PASS、analyze 无问题、20个原生脚本全过；合计491普通通过，Mac候选实际构建通过。仅已妥善验证的源代码进入 main，现有真实手机本地 V1 运行未改。

- 12:54 V2 正式源目标接入：iOS Runner 注册独立 native enrollment-only 通道，并编入7个此前隔离的 V2 实现；仅明确 prepare/confirm/save/close，严格原始 JSON、字段/类型/版本/模式，精确可信 scope 与 opaque handle，保存另行同意，不通过 Flutter 传原 bearer/private key/group、无 V1 回退，rotation/bind-legacy/restore 暂不暴露（缺精确原授权选择与续期链）。当前签名 bundle 信息没有明确 app-private access-group，前台调用也在构造存储、密钥、网络之前明确 storage_profile_unavailable；注册完全惰性，UI未调用、未改实际签名/Info.plist/权限。同一台账前台与 protected data 双门，后台/锁机同步 latch+作废当前，阻止排队迟到开启/保存/重试，异步仅清理旧 coordinator。根复跑8组纯隔离 PASS、iPhoneOS SDK typecheck 和 plutil PASS；独立 Agent 普通非测试宏 unsigned generic iOS Simulator Debug arm64+x86_64 实际 target build PASS（含真实 bridge SwiftCompile）。未安装/启动应用，真实通知/Keychain/证书 actor/设备 migration/续期和 WAN 尚未验，现存 V1 三条历史未改；真正启用需经过签名组、独立本人确认和完整验收。

- 13:00 异网实际接入准备：新增可信 opt-in 出站生命周期模块，仅显式本机管理授权、创建 module-owned 专用临时 HTTPS 回环 bridge（绝不能转发管理接口），运行时 outer TLS exact DNS/证书 pin、短 route credential、inner pin/runtime/journal、限时/限量/单次 ticket，真实 fixture phone 仍见固定内层密文与身份，错误 journal/管理接口被拒绝；撤权/异常/关机同步停泵、终止专属 socket、unknown shutdown 永不复开，不自动重连/重放。根审查发现同一 data event 的 sibling pipe 即使 destroy 也不能证明拒绝 chunk 未传，改成单一双向 gated 写入泵，逐块前置检查身份、当前权限/总额度、背压与停止，测试直接观察拒绝数据对端 write=0，撤权后 drain 不恢复。已被 TLS/kernel 缓冲接受的数据不能撤回，停止不等于外部效果停止。根独立 16/16 回环与跨进程相关 PASS（新6+既有10）。正式公网 profile 仅静态验证，激活硬拒绝，未接现有 host lifecycle、当前真实 LAN/V1、实际 DNS/公网/真实凭据/部署，无用户数据。真实异网仍必须独立稳定 route/DNS/SNI scope（不能放宽旧 V1 私网规则）、可信专用生产 bridge、控制 heartbeat/凭据轮换/Linux中继运维、手机端独立 transport/恢复及真实蜂窝端到端；用户无需同网是发布硬门槛，尚未满足。

- 13:05 真实目录元数据后端接入（默认关闭）：新独立私有 sidecar registry（0700 目录/0600数据库，普通 host 不创建，拒绝不安全文件、无关既有库及 journal mismatch，不修权限/版本或读取目录内容）和仅本地 HMAC 管理 POST status/register 路由，绑定 exact runtime/instance/journal/nonce/project UUID/request/opaque one-use choice digest/确认，现有权威项目表核对、远端/假路径/旧nonce拒绝。只有 trusted host-side native chooser broker 注入才会声明登记能力；HTTP不接收实际路径/身份，也不允许自称同意代替可信选择。status可单独 opt-in，返回 metadataOnly、bindingDigest和状态，不回传路径、不授权文件/模型/目录遍历/cwd；替换后耐久 stale，不自动恢复。生产 start/CLI 仍无 controller/broker，普通健康声明及 V1/现有数据库不变，helper copy list包含新增模块。待真实 PowerBox+可信IPC及重启跨进程选择消费证明，登记功能尚未实际提供。根独立39/39（5新增真实临时 HTTP+SQLite、目录10、host+lifecycle、V1/V2 control、packaging）通过，包含 accepted stop 在读取中请求未完全传完时立即关闭 sidecar、后续拒绝、broker 0调用；用户真实目录/主机/设备未触及。

- 13:07 完整产品反审查收口：[PRODUCT-ACCEPTANCE](docs/PRODUCT-ACCEPTANCE.md) 为14个产品系统的统一事实/验收/依赖索引（拟议阈值与实际 PASS 明确区分），入口导向 README/AGENTS，并纠正 README 仍称真机尚未双端验收的过时信息。优先破除两项已集中请求的真实沙盒 QA 门，再以一个真实限定引擎结果→权威 journal 原子提交→实体手机同会话查证与审批为退出条件；不把测试数量、模块名称或合成演练视为产品结果。V2续期、异网、项目目录权限、UI第零要求与正式发行仍是完整目标。文档-only，无真实用户数据或行为变化。

- 13:22 A03/A09 权威会话结果原子接线：仅 factory 自建临时私有真实 AxisStore journal 的显式 v4 synthetic_fixture 隔离标记，禁止传入任意已有 DB 路径，普通与旧 host（v2/v3默认）拒绝打开 v4，显式 v4 store 的普通 auth/snapshot 同样拒绝，无生产迁移/新路由。独立真实 workspace project/session/精确 actor+request+approval+digest 绑定，固定合成适配器成功结果在同一 BEGIN IMMEDIATE 提交 ledger completed、assistant正文、workbench message seq、event seq与外键 link；reopen 验证 exact 内容/摘要/事件/审批并恢复同一正文。末尾 publication INSERT 注入 SQLITE ABORT 回滚所有结果和事件，重开 unknown 0正文0额外事件不重派；取消、撤权、重启 in-flight、超时、错 scope/重复/拒绝均验证。默认真实 start 对临时 v4 实际 ready=false / unsupported_database_version / closed=true。合成正文不是真实推理；尚未连接实际模型、正式审批/手机、真实 rollout/备份抗回滚与 SIGKILL 正文发布。
- 本轮诚实失败与反审查：最初联合间歇 unknown；保留原500ms超时后第4轮三HTTP成功、19.069ms reason=receipt_unconfirmed、receiptConfirmed=false确认不是 deadline；第11轮20.002ms精确记录均匹配，唯 message.created_at 与 event.at 跨不同毫秒。原先错误用墙钟相等代表同一事务，修正以独立合法时间、精确联系项/外键、event/message seq、正文digest和同一SQLite提交证明；新增 deterministic stepping clock 强制相差1ms（旧逻辑必失败），保留原500ms时限。独立Agent新8/8、同一联合10轮各76/76合计760测试通过（不是760新增用例）；根最新全量 scripts/verify.sh exit0：Node 247 PASS / 3 明示 SKIP、Flutter 263 PASS、静态分析零问题，20个原生脚本均成功。共510普通通过，仍不代表真实产品完成。

- 15:14 实际独立目录保存 QA **PASS**：用户明确同意两项合成验证；自动 Computer Use 的独立授权卡两次未通过/用户界面未显示，本人亲自打开此前严格验签的 hardened 独立 app 并在真实 PowerBox 中选择指定一次性测试目录。根在选择前确认目标未存在，选择后独立 stat/compare/SHA256 证实新合成 JSON 完整 213 bytes、与 expected byte-for-byte 相等、0600、单链接；没有访问真实用户项目或覆盖已有文件。这是明确目录授权实测成功，与先前文件-target unsafe_destination 区分。真实 Axis 的导出 channel、菜单、签名 feature flag/最小 entitlement 与正式安装仍未启用；下一步实现默认关闭的真实入口，待独立产品权限批准后验收。
- 15:16 实际独立 AppKit 无网 QA **未通过**：五个临时本机 TCP4/TCP6、UDP4/UDP6、Unix proxy receiver 正向基线就绪后，用户亲自用明确本地参数启动已验签 QA 并点击一次，窗口截图真实显示「未通过：继承了代理环境」。按 source 此诊断位于有效 runtime entitlement 检查之后、任何负向 socket probe 之前；不能称网络阻断成功。根以 stop 取消 receiver，返回 RECEIVER_CANCELLED（不以零流量当通过）。没有实际模型/云端请求或改 VPN/系统代理，修复只清理独立 QA 进程自己的代理环境并严格验证，重新验签/运行前仍禁止主机和模型实际接入。两项 QA 都是在用户独立亲自操作下完成或失败，不绕过 Computer Use 授权。

- 15:19 第二次真实无网 QA **定义内双证 PASS**：独立签名 AppKit 新版仅自身进程入口清理22个固定已知代理变量名，不读取/打印值、不改系统/VPN/父终端，点击再检查，纯合成父/子环境独立回归 root PASS。用户手动启动后截图明确 runtime sandbox 真、过程清理完成、TCP4/TCP6/UDP4/UDP6/Unix 代理五项全部 EPERM、合成 model FD 写拒绝/提示精确；独立 receiver 五项正向基线后根视觉核对再输入 done，RECEIVER_ONLY_PASS exit0、零额外连接或数据。终于真实运行态双证，不等于任意公网/间接 DNS/Mach/XPC 全封锁或真实模型已跑通。仍需可信实际 helper 文件只读授权、固定本地模型字节/资源上限及真实证明，不接现有 daemon 推理、不自动下载。
- 15:19 新用户明确要求：可测试现有本机模型，最终支持登录各家模型/账号管理、参考 Orca 左下角一排显示各家额度使用情况、剩余额度/重置时间与详情。保存 scope：优先无外部额度的已安装本地 Qwen 短文本测试，只读/固定已知模型权重、非用户私人项目、不通过外部付费/云回退；不擅自使用 Work/Codex/外部账户或真实登录。模型目录、账号登录、已配置、实际测试、使用和配额是不同证据，数字缺失保持 unknown/local not applicable，不能显示0、免费或已登录。并行推进真实本地目录读取与紧凑账号额度栏设计，完整验收加对应要求。

- 15:24 真实目录QA后正式 macOS 入口源码接线完成：native Runner 中新增 axis/conversation-export-save exact typed availability/select/commit/cancel/cancelAll、UInt8/UUID/byte digest 一次性、签名 Info.plist 明确 feature true 且 running task sandbox & user-selected.read-write 真布尔双门，实际两门均未设置，保留旧凭据只读/书签；窗口关闭/最小化/app失焦撤销 pending handle，迟到/unknown不重试。Flutter 仅经过真实 Mac 平台、本机可信管理员、fresh scope/runt/journal/项目与会话精确 gate 且 native availability true 显示菜单；异常、旧响应、超时保持隐藏，连接/范围变更主动取消。用户明确选择可信文件夹后仍须 reproof，非自动授权。定向 14/14，较大相关83/83，根全量 Node247+Flutter271 =518 PASS，3明示 opt-in SKIP，22个原生脚本成功，静态分析清洁，实际 macOS Debug 默认关闭候选构建成功；尚未变更真实 Info.plist/entitlement、安装、实际数据或端到端正式导出。
- 用户新增模型账号/额度产品要求已写独立 [MODEL-ACCOUNTS-USAGE](docs/MODEL-ACCOUNTS-USAGE.md)，参考 Orca 有许可的紧凑左下栏及官方 provider 文档；账号合法授权/多账号隔离、余额与速率/模型上下文不同、来源和时效、真实数字与未知/过期、无自动外部/付费查询。正式 UI 细节需接真实可核验数据才显示，不读取既有账号凭据或自动切换套餐。

- 15:25 用户已授权现有本地模型测试，新本机 model inventory 真实只读刷新：固定 literal loopback 11434 GET /api/tags（仅显式 owner refresh），单次有界、严格 UTF8/重复字段/响应边界、无代理/DNS/redirect/POST/pull/credential；返回 source/observedAt/列出数、可信候选ID/大小、排除数、授权与执行未验、额度/账户/计费/重置 unknown/null，异常保持最后准确时间的 stale，撤权不回传。首次真实只读返回4行但全部被新严格 parser 排除，检查仅字段形状定位当前 tags 返回额外 capabilities/context_length/embedding_length/runner。补 exact 已见类型及 token 的白名单、limits、runner=ggml，拒绝未知/云/非空parent等；新增真实形状合成与对抗回归，root 独立19/19相关通过。再次真实只读得到4列出、3符合本地目录候选、1排除、usage=unknown、execution not_tested。观测目录不等于运行/云隔离或模型配额。当前 module 尚未接生产 host/GUI，后续只接明确本机管理 refresh/lifecycle。
- 本地首批候选已有权重只读校验（固定 Qwen2.5-Coder 7B GGUF manifest 及 blob 的字节大小/摘要稳定、单链接，不输出实际路径/用户目录或權重）。Mac总内存16GiB，当前保守可用不满足权重+运行+系统安全余量；没有真实load、推理、下载、改daemon或系统网络。后续独立 helper 保持明确 Model FD、resource preflight 与批准范围。

- 15:28 独立真实本地模型候选 source 已编译、链接私有签名 CPU-only libllama/GGML/OMP（无 CLI/server 或 Homebrew 可变依赖）、strict deep 验签，唯一 App Sandbox + user-selected.read-only 权限（不是实际 Axis 权限），root 独立合成模型大小/身份/资源阈值/答案判定 PASS 并复核候选验签。首次真实权重候选为现有 7B GGUF，固定权重 digest/size实查通过；仅明确单文件 PowerBox/只读 FD/文件身份稳定与同FD前后hash、禁 mmap/lazy、只读 cooperative lock、只允许唯一 CPU backend；需对这一个实际helper重新取得五项EPERM+receiver证据，用户明确选择/批准才运行固定无害问答（512 context/32生成token/2线程/CPU限制/实际运行120s alarm），内存运行期检查不等于硬上限。实际 Mac 16GiB；预检保守可用约3.1–3.6GiB（free+inactive），低于7.86GiB门，不加载或初始化引擎。已集中提供用户选择：待空闲已有7B，或明确批准一次性下载官方约491MB轻量 Qwen 测试权重（未下载）。不占用用户外部额度、未实际执行候选/真实模型、未修改系统代理、Ollama daemon或用户目录。候选详情 services/host/native/LOCAL_MODEL_QA.md。

- 15:32 本机模型状态真实 managed host source 接入：独立 local-model-inventory-v1 capability，exact 本机 admin status/refresh HMAC 绑定 runtime/instance/port/journal/nonce/time、动作与空参数或 confirm=true。启动、health、普通工作台、status 均不访问 daemon；只有明确 refresh 单次固定 GET。拒绝远程/普通 device、HTTP browser/代理/重复头与body key、过期重放/错身份/跨域 proof；单飞、结尾重新检查实际 DB journal、admin、连接、stop，任何变化拒绝结果，已开始的有界GET不能撤回但迟到不发布或重试。缓存只含目录事实/时效/未知额度与模型未测条件，scope echo 不另称响应加密证明。现有真实 host 未重启，临时 managed fixture 端到端验证、新8个用例、根独立73/73相关 PASS（Agent75/75较广），实际默认 managed startup/status 在真实11434 socket trap下零请求。helper copy graph包含新增模块，正式 Dart 界面待接；不接账号、推理或外部API。

- 15:36 模型用量左下角第一条真实产品界面接线：真实 Mac Flutter host-admin + 本机 verified instance/runtime/journal、明确 health capability，只读取一次 cache status；界面主动点击详情、取消不触发真实目录读取，明确确认 refresh 才发 canonical scoped HMAC POST，非本机/旧 host/权限/断开隐藏或废弃迟到，1秒仅本地过期展示时钟非网络轮询；无手机暴露、没有外部账户假入口或额度百分比。横排32px compact 状态栏、点击锚点详情显示真实目录候选/排除、模型名称大小/未测试、来源及观测时间、过期/unknown/错误，不把候选当可运行。独立定向85/85 与真实工作台合成中英深浅窄宽截图，root查看3图，最新完整 verify.sh exit0（Node263、Flutter278=541普通通过，3明示 opt-in SKIP、23组原生脚本全过、analyze无问题），实际 Mac Debug 新候选构建成功；未安装/restart真实host，实际账号未登录、实际推理未执行。
- 15:35 用户明确选择、再次同意一次性下载官方 0.5B轻量权重；固定官方版本、精确摘要、文件大小与许可证已确认，将在独立候选仅用于有界无网本地测试。Mac本机直连HTTPS返回 Connection refused，未取得权重，正常的用户现有网络下载路径需单独验证，绝不修改VPN/系统、不走第三方镜像/付费推理，源权重不进Git。真实模型及手机同会话任务链仍未通过。

- 15:40 用户已明确选官方 0.5B轻量测试模型。核对官方 Qwen repo Apache-2.0 固定上传 revision、Q4_K_M 文件 SHA256 与精确491400064 bytes：[官方LFS pointer](https://huggingface.co/Qwen/Qwen2.5-Coder-0.5B-Instruct-GGUF/raw/main/qwen2.5-coder-0.5b-instruct-q4_k_m.gguf)。独立轻量 compile-time profile 只允许这一 exact filename/size/digest，默认7B profile保留，禁止任意运行时模型和 prompt；两档策略 root PASS、新轻量候选实际编译链接/strict deep验签，未启动/未加载。用户允许公共资产下载；首次HTTPS直连 Connection refused；第二次用既有正常无凭据本机 HTTPS代理按固定官方URL，初始HTTPS到达，但redirect超出严格已批准host名单即拒绝，不跟随、不读取权重内容、不发布、不重试，不改代理/VPN。用户已获官方 pinned 直接下载链接，等待本人浏览器完成并由根独立校验 exact文件；当前free+inactive约3.18GiB<轻量保守3.96GiB门限，仍禁止 load。详见 services/host/native/LOCAL_MODEL_QA.md；不修改任何用户原模型、运行主机、数据库或外部账号，实际推理仍0次。

- 15:45 用户完成官方轻量权重手动下载。负责人只读实际文件：regular file、单链接、精确491400064字节，SHA256与官方固定profile完全一致；真实轻量App候选重新strict/deep验签与可执行摘要确认。当前16GiB Mac free+inactive约3.10GiB < 3.96GiB保守门；不得初始化或加载。已请用户方便时关闭不使用的大程序，不关ChatGPT、不终止任何自有进程。待资源达标后，仅用该候选完成独立运行态五项拒绝及接收器零流量检查，再经明确单文件只读选择及一次固定合成问答；真实推理仍0次。

- 15:53 首个外部账号 DeepSeek 仅正式接口候选：独立 Node balance contract + Swift 私有原生代理已实现，负责人独立重跑6项和原生3组全部PASS，macOS SDK实际编译；确切 opaque native credentialRef/当前 account/runtime/epoch、一次性明确许可、固定官方 GET /user/balance、限时/16KiB严格响应、CNY/USD精确十进制、未知/失效/0各自区分、拒绝旧回包/重放/超时/重定向/error body。余额不等同token配额，官方API key未证实可限制为余额-only；Axis固定操作路径，不声称官方key权限或费用保证。真实 native credential resolver/IPC/授权UI与官方网络/TLS运行态均未验证，正式功能不启用。无账户访问、密钥读取、实际API调用/付费。新增脚本入verify。
- 15:52 本机用户关闭闲置程序后内存约4.56GiB达标；已签名轻量候选人工截图流程两次没能验收（第一次超时；第二次选择已取消，未运行模型，负责人停止receiver）。改为独立候选自动生成本机固定合成QA证据，保持明确文件选择和运行同意，未验收时不解锁下一步；不借此访问用户界面或数据。

- 16:04 真正独立无模型 App Sandbox 容器回执 smoke 通过：用户手动一次点击，真实接收器正向基线各1、五项系统拒绝与零新增回环流量，nonce绑定grant及ACK，`RECEIVER_CONTAINER_SMOKE_PASS` / NO MODEL / exit0。此前人工回执和继承FD线路实际失败，保留失败而未放宽门限。
- 16:12 首次真实 Qwen 0.5B 推理已实际发生：新严格签名的 light候选自身独立五项隔离、零额外流量GRANT；用户明确选择权重，同FD精确SHA256/491400064bytes与资源预检（6177832960可用/4249496448最低）通过，receiver READY；用户明确点击运行一次，receiver RUN_GRANT，随后真实生成分支返回 `output_not_exact`，receiver exit1。确知实际模型生成，但42/EOG/精确完整答案未达验收反向证明，不接受为成功会话，不传任意生成内容；未观察到额外测试流量、不代表全部OS IPC/网络已数学证明。无云API、用户项目数据、现有主机日志或生产路由。未重试；下一步审查输入模板/真实模型质量，固定无害诊断，不降低答案标准。根独立Node6及native C容器/FIFO/两档policy回归PASS、签名/可执行摘要复核。

- 16:12 用户明确要求专职 UI/UX Agent 以 Orca、Gravitas 参考进行持续升级。第一轮：统一工作台顶栏与辅助面板连续色阶、项目/会话不同主次选中、会话标题与正文和输入统一水平轴、8px可拖拽热区按相邻色面精确填充只显1px线、审批及全局操作分组；保留真实状态/焦点/输入草稿/历史定位/权限与快捷键。专员32项相关回归通过，负责人实际查看四组 before/after 及两栏预览，独立完整工作台/布局/本机状态相关64项全通过、analyze无问题；未安装或重启真实应用。下一轮针对默认空审批栏占空间：只有可信确认首次无保存偏好且无pending/unknown才建议自适应两栏；不覆盖已保存或用户交互，不隐匿待审，不自动导航、抢焦点或静默重写偏好。仍需独立验收。

- 16:18 首次真实输出未达标后只读诊断：已安装公开 libllama 1.0.0 formatter 独立无模型单元测试证明旧 user-only ChatML 确实遗漏官方默认 system，修正为 Qwen 官方 no-tools system/user/assistant 结构并严格断言字节；不声称遗漏为唯一原因，0.5B量化质量仍可能不满足固定42/EOG。新增 running-only、精确nonce/digest 的类别化失败终态（token数/EOG/UTF8/固定answer类别），拒绝矛盾、重放、任意内容，receiver final settle后仍exit1，不降低验收标准。根独立实际formatter（NO MODEL）、两档policy、C容器及Node8/8全部PASS，签名/可执行摘要已复核，新的轻量候选未启动。用户已询问新的明确单次运行许可，等本人方便再测。

- 16:17 第二次真实、用户明确再次同意的独立本地固定问答：新享沙盒候选真实五项拒绝、独立接收器基线/GRANT，精确权重摘要/491400064 bytes及资源预检5766660096可用/4249496448门限与READY通过；本人选择文件及明确点击运行，receiver RUN_GRANT。实际返回 terminal diagnostic `generated_tokens=10; eog=1; utf8=1; answer_class=contains42; zero extra traffic; exact answer NOT confirmed`，receiver exit1。已证明该固定模型的真实完整生成和受限隔离执行路径（正向技术证据），但不声称仅返回42或质量合格，保留严格失败；原文未保存/传递，不污染真实Axis日志，未访问真实项目或付费模型。确认模板修复不是足够质量保证。下一步分离技术执行证据与输出验收、不降低原测试标准，优先隔离测试主机桥接和权威日志事务；不再自动重试真实模型。

- 16:24 本机原生执行技术与回答质量分离的隔离主机桥接：新增独立 disposable SQLite v5 fixture（不接受外部路径，普通 AxisStore 拒绝V5），精确固定0.5B真实模型标识/hash/size/prompt digest及journal/actor/project/session/request/approval、持久单次claim后才产nonce capability，复用实际helper receipt parser的合成帧/基线；technical completed 与 quality pass/fail 分开，失败保留生成类别元数据不发布正文，成功fixture也不发布任何消息。原子terminal metadata与audit event，注入末尾event失败→rollback保守unknown；cancel/revoke/reopen旧capability/迟到均拒绝，无自动重跑。根33/33相关独立通过（7新，含原账本、publication及回执）。新fixture仅同进程close/reopen，未声称新桥跨进程崩溃验收，未来生产真实native launcher、权威会话同事务、真实端到端及用户同意独立硬门；未修改实际主机/DB/权限或运行新模型。

- 16:24 专职UI第二轮：只在已核实Mac integrated、本机可变更、真实native Reader evidence明确absent、500ms内无用户操作/已核实全部待审批为0时默认收右栏（仅内存，不写偏好）；saved合法恢复，corrupt/unavailable/legacy nil 保守保持，未知/待审/交互不自动抢焦点、导航、改变草稿或覆盖选择。新pending真实计数/项目徽标、暖色可访问入口；用户显式开关/拖动后才持久化，缩窗/focus不改偏好，旧方法兼容。负责人与代理实际视觉检查四组合成截图首次两栏、输入中收到审批、保存三栏、旧未知三栏；负责人静态分析、独立临时Swift UserDefaults证据及91项工作台/布局/状态相关测试全PASS。未运行/安装真实应用或改真实偏好。下一轮更通透的会话阅读和编辑。

- 16:26 多模型账号元数据生命周期：新增独立SQLite registry只接可信主机本地管理员、明确单次管理意图、随机account/opaque native ref/epoch及runtime/journal，支持同服务商多账号、pending add/confirm/cancel、重新授权先失效旧代、停用、撤销本地tombstone、时间回滚锁、过期与旧回包拒绝；单次持久read consent 与DeepSeek余额contract合成组合，跨连接/重开不得重复消费。真实身份/套餐/余额/token仍unknown，configured≠verified，其他服务商不冒充支持。根审核后加固实际SQLite文件身份、仅主库/WAL或DELETE/FULL或EXTRA/foreign_keys，拒绝内存、attached、弱配置、路径替换，逐事务验证且不修改连接设置。17/17根独立全过（11 registry+6 DeepSeek），真实Keychain/account/API/生产DB未接；物理备份/克隆抗回滚、真实native provisioning及撤权gate cancel接线保留硬门。
- 16:25 真实Mac自适应布局Debug候选已构建成功，未安装/重启；后续会话阅读、输入与Markdown安全显示完成后集中升级。

- 16:33 受限原生模型启动监督源码：已验证私有QA bundle固定 trusted manifest 八叶hash、canonical owner/inode/权限、Apple strict/deep签名及exact双entitlement（上轮实际候选只读复验，无启动）；真实5种回环/Unix正向接收器、持久claim成功后一次launch ticket，专用容器精确nonce/init握手/heartbeat、时钟回拨/阶段deadline/撤销/异常流量一律unknown/关门，不发kill或重试。负责人发现原始 supervisor Unix path和真实签名helper C ABI不同，改为既有exact `/private/tmp/axis-offline-probe.XXXXXX/proxy.sock`、不放宽helper；新实际C guard fixture接受生成参数拒绝旧路径，增强回执目录身份及race，根19/19独立回归PASS（7新）。默认off、不触 server/Main/现有host或用户DB、不执行真实App。仍待可信桌面原生启动路由、真实host HMAC/精确权威journal/真实受控旅程，不能视为正式产品已接。

- 16:35 专职UI第三轮：受限本地静态Markdown（标题/平面列表/引用/粗体/行内及围栏代码），保留精确全文原始copy、代码内容显式copy，不识别链接/图片/HTML/JS/网络或执行；超界、CRLF、未闭围栏/歧义全条原文回退，系统/审批状态保持原样。英语固定demo仅确切文案才翻译、可另复制主机原文；320px窄屏状态tooltip/语义、长代码折行与输入区主次优化。中英深浅5视口实际组件合成图审阅；专员136相关测试、根全量Flutter321/321与analyze无问题。真实Mac Debug构建成功，nested App.framework本身strict验证通过、裸父包因Flutter增量资源签名未重封未能strict/deep，按既有 staged package helper重封再验证后才允许安装。现用户真实客户端仍运行，不覆盖，不重启或改偏好；配合集中升级。

- 16:38 原生DeepSeek私有凭据隔离源码：可信声明app-private Data Protection Keychain group严格验证；只在明确native安全输入的后续接线才允许新key，独立随机native ref及exact attempt/account/owner/runtime/journal/epoch/expiry/consent绑定，add-only同attempt单槽、精确读回/non-sync/ThisDeviceOnly、取消/撤销/未知不重试或删真实key、只给private broker，不把key/digest持久化到host/Flutter/日志。根独立Fake Keychain4+broker3组macOS SDK编译链接和Node17/17全部PASS；实际签名group、原生安全输入与可信IPC未启用，未查/写真实Keychain、外部账号、付费或API。新增验证入verify。
- 16:37 Mac第三轮UI真实构建由固定提交0ea05a1源的独立staged helper包装、保留原sandbox entitlements并strict/deep验签成功（不覆盖真实app）。用户已获正常退出客户端后升级的集中请求，现有host和手机连接暂不重启；待确认退出、备份旧安装并替换验签候选。

- 16:40 本机引擎受限监督首次接入实际 managed host HTTP 源码：默认off，生产不import supervisor/fixture/scripts、helper copy图仅side-effect-free gate。唯一 canonical POST status/prepare/start/ticket/cancel 基于host-admin/token、HMAC action/runtime/instance/port/journal/actor/project/session/request/approval/manifest及一次nonce；校验真实项目与会话对应，浏览器/非回环/remote/重复/旧scope拒绝。只有 trusted injected disposable controller + 独立fixture approval 可以开始，明确私有空临时runtime inode/path绑定及每次DB身份复核，误注入其他主机不宣告/404。持久claim先于启动票据、start不回票据、ticket只一次、cancel/异常未知、不重试；actual临时HTTP/回环/stub及C ABI验证7新，专员52项，负责人全量Node309 PASS/3已明示SKIP、0fail。生产无默认controller、真实模型结果/用户工作台/手机journal、正式native NSWorkspace激活/生产迁移均未接入，本轮未运行真实模型或改现有host。

- 16:43 DeepSeek原生安全输入独立源码：AppKit NSSecureTextField中英sheet要求显式前台选择、精确账户/owner/runtime/journal/attempt/epoch/期限，明确本人确认保管才交私有vault，默认Return不自动提交，无剪贴板读取、原始key不通过Flutter/host/日志。单次main-actor coordinator与detached native存储，取消/超期/关闭/失焦清空字段；已派发存储取消为saveUnconfirmed，不自动重试或删key，迟到/错receipt拒绝；返回opaque metadata。根Fake entry+vault各4组PASS及实际macOS SDK编译，无真实UI实例、账号/签名group/Keychain或provider操作；正式原生UI注册/安全签名组/可信IPC与实际用户授权仍未接。
- 16:42 用户补充 Shift+回车发送需求（参考Gravitas），保留⌘+回车、普通Return与IME安全，交专职UI专员。用户已重新打开原Axis客户端，暂不覆盖旧安装；本轮新快捷键与状态栏迭代完成后再统一更新。

- 16:47 Mac独立原生模型loader launch适配：默认disabled/未编入Xcode目标。独立Swift验证可信固定QA bundle Darwin canonical path、owner/inode/时间戳、8叶摘要和manifest、Security.framework strict nested签名/identifier/exact2 entitlement，精确host scope+TTL/单次ticket/6参数真实C ABI及临时socket身份；人工NSAlert后复验，唯一 `NSWorkspace.openApplication` 固定URL与参数，回调pinned bundle ID/canonical URL，取消/过期/撤销/迟回/timeout未知不重试不kill，启动请求≠推理。实际Swift SDK Werror编译、签名synthetic stub和fake opener，根15/15相关及最终原生1/1通过；未注册真实channel、运行App/模型/生产host，正式可信manifest packaging、native channel/current scope仍未接。

- 16:47 用户再次强调独立 Agent 交接必须随开发更新。新增根 HANDOFF.md 精简快照（产品目标、5分钟进入、代码地图、真实/隔离/未接、三线下一步、许可证与验证、安全授权）；README/AGENTS/WORKING-MANUAL 明确首读入口、维护约定并修复历史状态歧义。CURRENT与日期work-log仍追加真实证据，本页快照覆盖事实而非取代历史。

- 16:52 用户Shift+Return发送偏好实现：主Return/数字键盘Enter焦点内send一次，Cmd+Return仍在、普通Return换行、中文IME composition/repeat/未知请求和禁用/移动端不误发，设置快捷键/提示/tooltip同步。Gravitas发布说明未能核实其实际绑定，不宣称一致。第四轮左下用量栏可扩展typed presentation、目录/本机执行/余额/窗口分别显示，币种精确十进制、窗口重置与未知/过期/实际0不同；宽显/窄屏+N详情、账号ref/epoch/旧scope拒绝、明确用户读取不切会话路由，不自动poll。生产仅现有Verified Mac本机目录与确切真实本地演练route、无外部余额/账号fake卡，测试合成示例明确标；专员17/157、负责人独立10文件静态分析和157项相关测试全过，实际五组中英深浅生产组件与测试fixture截图目视。Mac物理键盘与安装尚待验收。

- 16:59 Native QA实际Mac Runner注册默认关闭channel、签名dedicated QA config与可信native verifier gate（当前Main明确nil，无法启动；不读取既有用户token/bookmark），Dart精确typed协议、fresh匿名health/identity+journal reproof、本机admin HMAC exact scope/nonce、单飞+生命周期失效后原scope精确cancel、late response/replay/未知不自动重试。真实disposable Node与native fake channel、6新Dart+4原库存相关PASS、恶意字段/过期/错会话与默认不开；实际Runner 8 Swift文件SDK Werror typecheck/pbx lint及独立签名stub通过。负责人整仓 `scripts/verify.sh` exit0：Node310 PASS/3已明示SKIP、Flutter341 PASS、analyze零问题、28 native脚本成功（651普通项），实际Mac Debug新综合候选构建通过。默认无实际verifier/真实scope配置/生产迁移或模型启动、未读用户凭据/实际Keychain/真实host。新版含Shift+Return和额度栏架构（外部账号合成不入生产），运行客户端仍旧版，签名stage后才集中换包。

- 17:08 用户截图确认旧版界面，明确表示退出客户端；负责人exact进程名/路径确认无运行Axis，回环旧服务不可达。经已授权升级，使用来自1579ca1构建的独立已验签staged候选，复制到同卷临时stage、再次strict/deep验签、两次无运行检查、旧版完整保留备份、原dist/Axis.app替换、最终签名及可执行摘要与stage一致；不删除备份、不操作运行DB。按本人要求正常打开新版，已实际确认稳定路径进程运行、回环health真、workbench/history/journal/remote V1/local-model-inventory-v1 capability，未宣告native QA或外部账号 capability；既有只读host-manager身份校验 ready/8788。本轮未读取个人会话、实际账号或模型；未复验本人物理快捷键、真实手机复连和目录刷新，用户新的Orca设置位置及演练提示去重另在进行中。

- 17:10 外部账户独立真实managed HTTP gate新增（default null/off）：仅constructor可信、精确private empty fixture runtime root/inode、server端独立startup latch绑定创建的实际store/identity；wrong/nonempty/直接createServer误注入不打开/迁移真实DB，不宣告capability。canonical本机admin HMAC、runtime/instance/port/journal/action+依具体account/attempt/epoch/intent与nonce、拒绝browser/remote/traversal/renderer key-ref；受权真实临时HTTP通过begin/cancel/reauth/disable/revoke/fake trusted native completion（不从renderer收key/ref）、手动余额假broker标合成（CNY固定样例）、status不隐式query。撤权/断开/approval loss使迟到结果不可见，verified stop drain独立controller再释放store。根96/96相关回归通过，package仅inertgate，正式默认不构造/导入fixture/外部broker，无真实provider/账户/Keychain/当前主机/用户数据访问。

- 17:11 真实原生可信验证器独立源：只接受未来明确专用signed fixture profile及用户原生只读单选的exact private temp runtime admin-token，owner/0700 root inode+birth、0600/单链接、O_NOFOLLOW/stable FD/44字节format/HMAC匹配pinned scope；Main仍不接真实verifier。BSD AF_INET direct literal127.0.0.1同一连接匿名health→fresh identity challenge HMAC/runtime/instance/journal→精确signed只读scope status（availability vs dispatch已claim）；不上代理/redirect/DNS，不重连发bearer；有界HTTP单chunk或CL、拒重复headers/JSON/歧义/超时/取消/foreign scope。真实独立Node fixture+随机synthetic token、malformed12类+symlink/hardlink反例，root native5/5通过，未触真实token/Keychain/当前host，未启动App/model。未来dedicated config及显式确切文件选择/原生channel phase验证仍需接；正式默认不可用。

- 17:12 UI设置与用户截图反馈：桌面稳定双栏设置（通用/快捷键/使用帮助左184px导航，按消息/窗口层级分组，真实主题/语言值及保存状态），窄屏/手机紧凑页签和独立滚动/固定完成，320大字体/延迟保存/失效回归。参考本地已核实Orca MIT `SidebarSettingsHelpMenu.tsx`/`AppRail.tsx` 的ghost gear与底部位置，仅体验借鉴；桌面左下统一设置入口+真实本机目录同色面，缩窄/专注可达，手机44pt顶栏不丢，保留⌘,。减少演练重复：宽会话只保留输入旁准确route/非会话与窄区域保留简洁状态，固定3条已知完整脚本才缩略且可显式复制原文，无未知/用户/审批内容改变、未改历史/项目名或生产mode；不虚构真实AI。专员169广回归，负责人164项相关全过、analyze clean；实际settings/gear多视口深浅/中英合成图目视，设置打开/关闭不引发新增目录请求；当前17:08已安装版本不含本轮，下一次build/集中升级。

- 17:14 用户进一步明确设置中心设计：按 Orca 分组，布局（含快捷键）、手机连接与开发工具归入设置；主工作台移除冗余演示标签，正常产品措辞仍必须准确说明未接入AI的当前能力，不把固定脚本、合成数据或未知状态伪装为真实业务。专职UI Agent 已优先承接，待真实路径、合成截图、回归与集中安装验收。

- 17:19 独立Dart账户夹具客户端：显式scope/临时admin key，本地runtime校验、单TCP匿名health与host+journal HMAC后才POST，禁止代理/重连/redirect；typed action、account/epoch/attempt/过期撤销（过期不准完成）、金额字符串/币种/时效/合成标记、拒绝未知字段与重复身份。已尝试写但无确证锁住新变更、只读可查，不重试；仅内存锁，正式持久账户变更恢复仍是发布门。根6/6独立复验和targeted Flutter analyze clean，实际临时managed HTTP与断线假peer/默认关闭host；无真实账户/Keychain/外部API或生产UI使用。下一步独立trusted native IPC与持久恢复边界方案。

- 17:21 原生独立签名QA配置/显式选择接线：Verifier进入Runner目标；只有确切专用bundle ID、严格嵌套签名与sealed manifest/scope/runtime配置才可显式NSOpenPanel选择同一私有临时admin-token（不接受正式用户凭据、不记忆）。选择前availability不读文件/联网；旧picker完成先重验generation/foreground/config；5分钟wall+monotonic lease、失焦/关闭/撤销/expired失效，独立launch phase和人工NSAlert前后复验。Dart显式authorize→prepare→start→ticket→独立launch，取消先清本地，主机取消无确证不重试。合成签名outer profile接受、ordinary同flags/wrong runtime/tampered拒绝；负责人native5/5、Dart7/7与targeted analyze clean，专员实际Runner 9 Swift SDK Werror typecheck/pbx lint通过。未运行真实Picker/app/model，生产Info.plist/entitlements未改且默认不可用。下一步可复现专用夹具安全打包，仍不打开/运行模型。

- 17:24 外部账户线真实隔离签名 IPC：实际 disposable HTTP→专用私有临时签名子进程→复用Swift安全输入协调器+内存fake vault→host registry。匿名继承管道、独立一次性随机MAC、canonical有界帧、确切runtime/instance/port/journal/owner/account/attempt/epoch/期限/intent/nonce，启动前/回执后二次签名/摘要/owner/inode校验；仅opaque nativecred引用留host内部，renderer仍metadata。开始spawn之前burn attempt，签名不合/错scope/过期/取消/关闭/迟到或丢回执均不commit、不自动补发；已写假凭据但未绑定是未知orphan，显式取消不复活。专员合计97/97相关+4组native secure entry，根实际签名IPC1/1独立通过；ad-hoc只证明夹具artifact/session，不是正式双方身份，fake内存不是持久Keychain；正式TeamID/指定签名要求/audit token、真实用户独立授权和持久未知恢复仍是发布门。无生产启用、真实Keychain/外部API/账号/当前host。

- 17:28 用户指定Orca式设置归类已实现：左下齿轮打开通用/布局/快捷键/连接与设备/帮助；项目与审批侧栏、专注模式、恢复默认是真实布局偏好，Cmd+Option+1/2/3仅工作台非文本焦点，弹窗与IME不抢键。设置后一次性owner/scope/当前锁复验，手动打开原设备/开发者功能，不自动启监听/授予权限；顶部保留任务必要动作/审批计数/刷新/真实导出，底部真实本机模型状态。固定内置项目/会话与精确脚本只显示自然别名，系统回执、本机记录、审批标记准确不冒充AI；未知/用户历史与原文复制、实际审批绑定不改，帮助明确当前未接真实AI。普通工作台0重复演示提示，真实脚本文件名与原协议不替换。专员187广回归、另11专项（有重叠）和静态分析clean；根52/52设置/本机目录/布局/手机/未知恢复独立通过，1250中文/720英文/390窄窗及底部模型状态合成截图已目视。源代码冻结，待独立固定提交全量测试与签名打包；当前安装仍1579ca1。

- 17:31 账户持久变更恢复独立v2 SQLite契约（新空fixture schema；v1/default不升级不迁移）：准确owner/runtime/journal/operation/intent+account/attempt/epoch期限和digest先持久claim；native attempt一次性burn与claim同事务，内存one-shot ticket只在确认提交后授予，独立现时授权检查才可dispatch，重启只能lookup不能造票/重发。纯本地域操作+历史receipt+applied intent原子事务，只有确证savepoint rollback且仍当前权限的窄拒绝可保存rejected；native/DB/late IPC/absent/claimed均unknown。历史回执与当前撤销分离；严格read-only lookup无域或clock写、同runtime/journal新认证owner，锚点交叉校验，无密钥/原生引用/余额或当前状态推断。根v2+v1 20/20，专员106/106相关通过，真实子进程claim后退出/独立connection含native burn；仅source fixture，无HTTP/Dart持久outbox接线、真实账号或现有DB读取；物理DB备份/克隆回滚保护仍是发布门。

- 17:34 固定提交07bf90a独立私有git archive（不受并行工作区修改影响）整套 `scripts/verify.sh` exit0：Node323 PASS/3明示SKIP、Flutter362 PASS（合计685）、analyze无问题、28原生脚本成功；实际Mac Debug build、独立helper重封及strict/deep验签通过。确认Axis和AxisHost GUI/helper均未运行，候选独立验签+精确摘要、同卷临时复制后二次检查，保留完整旧版本备份替换dist/Axis.app，不动现有运行库。按用户此前授权正常打开，稳定路径进程实际存在、回环实际health ok，既有host-manager身份核实ready/8788，仅公开workbench/history/journal/remote V1/local-model-inventory等cap，无QA/账号能力。五类设置/快捷键/真实用量栏/产品文案已实际安装；尚不宣称个人实机新设置导航、物理键盘、实际模型目录刷新或远端手机复验。

- 17:35 只读原生QA可用性独立签名profile源码与固定提交隔离打包脚本：单独三动作Dart入口，无普通AxisApp/AxisApi/自动主机/真实token/launch。原生exact signed mode=availability-only先拒绝任何launch，profile只回scope/port；明确native单文件选择需真实OS read-only scope成功，后验canonical私人临时root/文件inode/O_NOFOLLOW，返回只保留该精确文件lease，失败不扩大权限。打包脚本固定完整review commit→私有archive/cache离线Release build后才开独立temp host，inert signed stub真实小claim/ticket纯C验证→取消unknown，主申请not_recorded且清除所有approval，窄权限子集、无自动打开/Picker/model，五分钟独立host和精确目录清理。根Node7/7（签名/临时HTTP/路径/清理）、Dart3/3与analyze clean、专员9原生Runner SDK Werror；**完整stager/Release构建未实际跑，OS沙盒单文件grant/真实App可用性未验证**。普通已装07bf90a与正式profile未启用、未运行模型/真实用户token。

- 17:36 实际执行独立availability stager首轮在build前安全拒绝 `unsafe_owned_root`：BSD mktemp生成dot前缀而JS要求dash；无host/模型/真实令牌访问。已核实当次独立临时副本owner0700+inode+commit marker后仅删除该临时副本。修复统一dot命名、bootstrap精确dev:ino交给预检，失败仅清理证明属于该次stage的目录、错误identity保留；真实BSD mktemp/stat新增正反回归，根3/3 pass及shell/Node syntax。待再次实际运行固定提交stager；不打开应用或模型。

- 17:39 实际重新运行固定d167875完整只读QA stager成功：离线Release alternate Runner构建，实际独立临时host与惰性签名stub的smoke claim、ticket C-ABI守卫、取消unknown、另primary未记录且清全部approval，外部模型未运行。根独立strict/deep验签与bundle `com.axis.local.nativeModelQAClient`、signed mode `availability-only`、exact3 sandbox/read-only user-selected/network.client权限确认。候选未打开、未触OS Picker、未向用户要求再次验证模型；显式stop返回0，临时主机监听关闭、临时凭据/运行目录删除、已签名候选标EXPIRED保留；普通8788 health仍真。完整stager已真实通过，实际沙盒单文件用户操作与模型会话端到端仍未验证。

- 17:40 账户恢复v2独立实际managed HTTP：单独capability/strict canonical route+HMAC域，fresh instance/port验证同原runtime/journal，exact lookup不审批/claim/原生/provider操作；实际独立fixture startup与普通start分离、parent in-memory root/host/provider SQLite/token身份见证+预开只读schema/journal核验/lock，拒错身份缺文件、置换inode不重建。真实私有签名IPC假vault，实际子进程SIGKILL在commit丢回包、claim后、fake native receipt后未提交三类；新进程实例/端口/原权威journal+registry查询历史confirmed或unknown，不重复launch；取消/撤销与历史独立，read-only lookup域/claim快照不变，v1/default无cap、package不包含夹具。根3/3实际重启回归，专员109/109相关；SQLite只读预检可能产生WAL/SHM辅助文件（非域状态改变），未证明物理rollback或杀in-flight native子进程；fake内存不是Keychain，正式签名双方身份仍未启用。无实际用户库/账号/外部API；Dart元数据outbox接线下一个独立切片。

- 17:42 桌面连接与授权首屏（未安装）：单张清晰连接面板，真实启动请求≠主机已验证，书签存在≠恢复；初次解释admin-token仅天枢本机授权、不是电脑密码/API Key，旧native无文件选择则核对安装。唯一连接动作、窄窗固定底部，错误自动揭示，连接前分阶段health/credential/identity等固定双语提示，未知配对不得盲重试，已接受但同步失败不误示重配；记住/临时授权/移除只读记录与实际登录结果分离，不改真实native/host、原请求恢复或手机现有流程。专员208广/48专项（重叠）+analyze过，根32/32与analyze clean，1250中文/720英文/390/320窄图已目视。17:41用户确认已看见刚安装的设置中心并再次提供Orca参考，明确已有清晰图标时不重复旁边文字，鼠标悬停显示名称及真实快捷键；保留必要状态/审批计数、无障碍与移动触达，专员下一轮专题打磨。

- 17:44 权威会话结果发布独立夹具（未触共享生产store/server）：普通新v2 AxisStore创建私有合成project/session后原子写单独主库v5 marker/table，普通AxisStore拒绝v5；新独立adapter确切root/DB inode owner/0700/0600与journal/project/session验证，复用真实WorkbenchStore message/capacity/history。确切一次approval/claim/ticket，原子terminal规范化状态+固定合成system消息+event+唯一sequence/link；仅exact42固定结果、质量失败独立，不存原始生成文本；取消/重开unknown、late/foreign/7B/矛盾拒绝、不重复派发，末尾link故障整事务rollback后仅unknown。两种独立reader capability准确scope与实际50条keyset分页，107条跨3页一致无重复；根5/5独立复验。仍是合成私有adapter，无actual transport/真实手机/模型/生产权威日志发布路径；下一步独立实际HTTP/移动读取验证。

- 17:47 原生结果会话隔离传输真实验收：独立literal回环只读HTTP套现有Dart AxisApi HMAC host+journal proof/history，另一独立临时HTTPS套真实remote_transport与实际iOS AxisPinnedRemoteTransport Swift源码在Mac CLI编译运行（已有test-only loopback授权，未改正式限制）。随机一次夹具凭据、exact项目/会话/journal、证书pin、actor；只GET state/history，拒绝错proof/pin/交叉凭据/外scope/origin/POST/配对。真实同私有SQLite两端独立连接→109条同ID/seq/内容→日志重开追加→111一致，原序、无重复、读前后无域侧变更，关闭监听后读失败。根6/6+probe Dart analyze clean。未用RemoteSession/Flutter iOS UI/实体iPhone、未运行真实模型，既有stalled TLS timeout blocker保留，正式发布接线尚未启用。

- 17:49 账户恢复v2独立Dart typed client与持久元数据outbox：同一TCP匿名health+host/journal HMAC后才POST/只读lookup，strict v2 source/scope/intent/receipt/期限、禁止重连/redirect/自动重试。独立实际临时SQLite子进程WAL/FULL、fresh file+directory fsync、exact reopen witness及schema、原意图digest/metadata先durable put才可能发请求；只有显式exact历史confirmed/窄durable rejected可持久tombstone，status/过期/当前撤销不可当曾提交证明；unknown阻塞下一mutation且跨重启保存，不存host token/真实密钥/nativecred/余额。实际host和独立client store kill/reopen、同runtime/journal fresh instance proof、commit lost lookup可认、claim lost/expired/malformed/wrong receipt未知、socket断开无新bearer、put失效无HTTP、终结落盘失败留pending、已确认tombstone跨重启。根Flutter11/11及targeted analyze clean。无生产outbox/native schema/UI或真实账号/keychain/API，真实持久权限边界/签名身份和用户自主动议仍发布门。

- 17:51 桌面图标化精简（用户17:41 Orca实际参考）：设置齿轮/发送上箭头/已验证审批切换图标-only，真实非零待处理计数保留徽记、未知状态文字+上次值仍明显；hover/focus本地化准确功能和已存在快捷键（Cmd+, / Cmd+Option+1/2 / Cmd或Shift+Enter），未新增虚假快捷键，键盘语义可用/选中/禁用合并与焦点、手机44pt触达保留文字。未知/重试、审批创建、安全提示、项目名称与额度保持必要文字，不改变后端和权限。专员186广回归、19张中英深浅/窄窗/手机/unknown截图，根64/64及analyze clean，目视工具提示和状态。DESIGN持久规则，源码待综合打包（现装07bf90a）。
- 17:51 TLS实际路径复审：旧Dart TLS remote_transport known stall 2项SKIP/实际失败不抹；正式Flutter RemoteAxisHome→RemoteSession NativeRemoteWire→Swift AxisPinnedRemoteTransport，原生真实临时loopback CLI四场景（初次/identity后×timeout/主动cancel）根4/4复验，对端检测后2–6ms关闭，probe仍活1.606–1.702s，无敏感请求；非实体iPhone/iOS runtime验收。新生产源码静态守卫根3/3防误导入/RemoteTransport.open，普通生产路由/传输源未改；PROTOCOL/ADR/验收矩阵已纠正历史分类，旧Dart失败不计通过，实体取消/背景切换/异网仍发行硬门。

- 17:56 固定02e7f98独立私有archive全套verify exit0：Node347 PASS/3已知SKIP、Flutter386 PASS（合计733）、analyze clean、28原生脚本通过；实际Mac Debug build/独立host helper重封/strict-deep签名。无Axis/AxisHosthelper进程时精确签名+摘要、同卷stage后二次确认、保留旧版备份，替换稳定dist/Axis.app，不改用户runtime；按既有授权open -g，实际稳定路径进程运行、回环health真，host-manager身份ready/8788，新production capability仍仅workbench/history/journal/remote V1/local inventory，无provider/nativeQA实际功能。首次连接新首屏与图标化、hover快捷键已安装；个人真实GUI/物理快捷键/手机未复验。

- 17:57 异网路线独立WAN v1 scope合同：保留LAN不修改，借鉴本地Orca MIT exact revision的内外层身份/背压/限额边界，非整体移植其云和自定义密码协议；推荐后续标准TLS SNI稳定route DNS/443、Mac出站、relay只转内层密文。独立可信routeDomain/controlHost及outer pin配置、非零128bit随机小写route、exact hostname/443/inner pin与runtime/journal，设备actor v4 UUID+installationFingerprint+intent/nonce/≤60s独立设备签名transcript；relay registration ID/nonce/≤30s及独立key HMAC不含内层actor/bearer/journal等。严格拒绝IP/URI别名/域错/跨层pin/旧LAN/错角色/时效，Node与实际Dart CLI canonical bytes/digest/MAC正反一致，根3/3+analyze clean；纯合同未实现设备签名/nonce消费/native DNS SAN/实际TLS或公网部署。真实异网仍需公有域名/可信服务/地区/成本/部署审批与手机蜂窝，当前LAN可用不迁移。

- 17:58 实际安装回归发现阻塞：用户提交macOS Axis意外退出截图，新02e7f98 17:56:38/47及17:57:02三次真实崩溃，同为SIGABRT NSInvalidArgumentException `startEditing` unrecognized selector，FlutterMacOS AccessibilityBridgeMac::MacOSEventsFromAXEvent/CommitUpdates/updateSemantics；先前733套件/首个进程+health检查并不足以覆盖原生无障碍运行时。根核验无当前GUI/helper进程，从完整签名07bf90a旧备份同卷复制/严格验签/摘要复验，二次检查idle、保留故障包与旧备份，回退稳定安装路径并open -g，连续三次间隔3秒进程存在、health真、host-manager ready/8788；未改真实运行DB、未上传报告或接触其他隐私。用户已告知回退，待确认触发路径，图标/连接源码仍在main但**实际已回退，不再声称安装**。官方Flutter #196761与embedder同startEditing路径可参照；专职UI手机切片冻结保留，优先隔离真实原生启动+语义回归定位修复，不能以禁用AX为捷径。后续任何候选需实际可持续运行和AX端到端验证，不能用合成测试代替真实GUI。

- 18:03 WAN v1独立原生Swift scope与DNS SAN/pin验收：Node/Dart/Swift CryptoKit exact canonical bytes/SHA/HMAC一致，角色/域/期限/身份/pin拒错；实际合成临时EC自签cert有界DER检查exact唯一DNS SAN、禁止CN fallback/wildcard/额外/重复SAN/IP/URI/大写、有效期/CA:false/单serverAuth/SecTrust SSL DNS policy+private exact leaf anchor、禁止network fetch，错pin/过期/CA/EKU/截断拒绝。根4/4合并独立过，专员实际Swift Mac CLI+iPhoneOS arm64 SDK Werror；独立源未进PBX/Channel，未连接socket/真实DNS/修改系统trust/签发真实证书。正式LAN路径与用户数据保持不变，未来actual WAN transport/部署/手机验收未完成。

- 18:04 账户产品路径决定Mac本机前台原生唯一native-local权威（不与Node v2 fixture双写，不把账户凭据/原生引用给Flutter/Node，未来异网后台另受权迁移）。实际已装debug app ad-hoc/no TeamID/no profile/no group/get-task-allow，不能启真实Keychain；是否用户已具Apple开发team/cert未知，正式签名/受权profile/用户真实key和独立GET许可另门。新增实际可复用原生Swift本机ledger/controller/精确余额projection，OS owner+installation/registry独立scope，私有domain-separated vault namespace非Node identity；SQLite exact private marker/schema/init/reopen+WAL/FULL、durable claim/attempt burn、内存一次ticket、原子receipt、只读历史unknown、撤销/epoch/clock/重启；前台显式安全入口/一回读取同generation，关闭/迟到/撤销丢弃，不自动保存或请求，严格币种小数字符串。默认构造不可用0 I/O，实际SDK Werror编译，根10组真实临时SQLite/子进程退出/假vault+假broker通过，新增script进全量verify。未接MainFlutterWindow/PBX或正式签名factory/真实Keychain/provider/API/账号，实际可用性开关保持关，下一步签名入口与native channel架构。

- 18:07 WAN有界TLS ClientHello SNI路由解析独立源：只可信预配route集合，32KiB原始/24KiB握手/16KiB record/16 records/≤3s单调期限，增量tcp与record分片，严格TLS1.2/1.3、exact唯一ASCII SNI、拒重复extension/unknown alias/早期数据/ECH/错版本/长度/容量/回退；仅返回route hint非权限，原始收到的所有字节（包括同chunk后续bytes）一次exact replay，不解密、不终止、不记录凭据/应用正文。真实Node TLS1.2/1.3客户端在独立literal127 dummy TCP捕获ClientHello（未完成服务器握手，不用真实DNS），逐字和跨5records/原样重放、拒绝回归根7/7（含Swift/Dart scope）。尚未接入实际relay splice/public ingress，真实计时/admission/外层认证及生命周期是下一步；现有LAN未改。

- 18:11 双层TLS中继真实隔离回环烟测：独立literal127入口SNI parser→外层临时TLS control/data专属DNS SAN/pin注册HMAC/nonce/registration/generation短租→一次active control attach票据独立HMAC先burn→现成逐块current/backpressure/bytes gate透传内层TLS密文；Mac端模拟出站附着固定自持证书/key/inner endpoint，无generic target，relay组件同进程逻辑隔离不获inner key，仅固定计数与marker匹配bool，不宣称OS边界。实际Node TLS client explicit servername+认证pin不走DNS，经透传endpoint才见固定合成请求/响应；错inner pin/route/注册/票据/nonce/跨route夺票/超期/重复/每route容量与另一route、detach/lease关闭及显式重连新请求无旧重播。根6/6独立回归，两个临时回环随机端口，非公网443复用/真实DNS/正式认证/实际iPhone/长时heartbeat，现有LAN不动。

- 18:14 隔离原生AX A/B结论与源码回退：真实独立Release test Runner sandbox无network entitlement、独立bundle/合成证据，强制仅该engine semantics+test-only计数原生updateSemantics原IMP成功返回，不动系统AX。02e7f98新main高级连接(fake地址/health/取消)真SIGSEGV `CreateRemoveReparentedNodesUpdate`；07bf90a旧main同动作15次原生回调通过；旧workbench强制焦点亦可诱发同reparent问题。旧main+新workbench A/B三进程均exit0（连接7.44s/15、互动6.94s/18、被动31.63s/17），合计46.01秒50次、非60s连续、AX root未直接证实；用户原先startEditing没有精准复现。核实正确官方issue [#196761](https://github.com/flutter/flutter/issues/196761)（原工作日志195963引用号映射错误），[PR #198980](https://github.com/flutter/flutter/pull/198980)仍Open/in review；持续监测官方稳定SDK修复，不擅自修改/升级全局SDK。main仅恢复07bf90a稳定连接+workbench文件与对应测试，新设计保留历史a132edc/02e7f98，后端/协议/guard及其他Agent成果不回退。实装已是稳定07bf90a，无再更新/用户动作；后续需真实可持续AX门。手机旅程在制源原样保留。

- 18:15 原生AX可交接复现材料保留 `docs/MACOS-AX-REGRESSION.md` 与 `test_support/native_qa/` 四份不进生产编译的Dart/Swift .txt模板；独立私有archive/Release/不同bundle/无网络权限、仅固定合成状态与原IMP完成回调计数、bound own process，记录两类AX错误、基线/A-B及不确定性。用户当前07bf90a确认打开；上游official #196761/#198980仍在review，保留设计目标、先不重新安装。
- 18:15 原生本机账户实际签名预检+metadata channel+安全sheet源码：self SecCode/strict nested/all arch + Apple anchor/Team/id/hardened/实际entitlement与app-private group/no get-task-allow等预验；当前ad-hoc无资格，甚至理想假签名metadata在真实profile权威证据未验时仍profileUnverified，fail closed，无I/O。单权威controller内部scope，固定metadata命令和真实native confirmation，迟到生成/foreground不提交；AppKit本地scope secure sheet NSSecureTextField独立明确保存/余额GET授权，原生源实际SDK编译未打开。根14/14组（前10 + self metadata/preflight2 + fake channel2），脚本已纳入verify；未接Main/PBX或签名factory/实际UI/Keychain/账号/API、当前正式功能仍关闭。

- 18:17 WAN已跑通双层回环fixture提取为独立可复用relay ingress/outer protocol/host outbound service（默认构造无I/O、explicit fixture-loopback-v1且公有profile硬拒、无CLI或生产import），原测试改薄包装。exact outer DNS SAN/pin+HMAC注册、active generation随机challenge及单调短租heartbeat、attach一次性独立scope、逐块gate/backpressure/容量、close/start race收口；host只现时自持fixed127 inner TLS server，不接受任意target。真实3独立Node子进程角色凭据各自private stdin、临时证书文件启动前删除（relay不获inner私钥/设备bearer，host不获outer私钥，phone不获登记key），双层TLS真实通信、heartbeat≥3/空闲2.1s保持，错登记/pin/token拒；host一次收业务却无响应后SIGTERM、phone失败/relay清流、下一host初始0、新显式请求=1无自动重播，silent heartbeat失效、close race以及旧容量回归。根9/9独立通过。仍同机器同OS用户隔离，不是恶意同UID沙盒、非公有443复用/域名/真实设备/长期运维，后续接正式设备身份与部署审批。

- 18:21 WAN单端口SNI前置独立module：原route-only API严格不变，新classifier仅exact可信controlHost或known inner route提示（非权限），原字节一次replay；单literal127临时front私有双backend固定目标、16socket/1s分类/750ms连接/18s流/2MiB逐块gate/排队关闭，默认off/public profile hard deny，无TLS终止。三独立进程实际同一临时端口control与inner不同SNI/独立pin/身份，旧双端口完整场景一同复验，错SNI/重复、ECH/earlydata、错凭据、心跳、丢回包/kill后无重放。根12/12独立通过，非真实443/DNS/部署/手机。
- 18:21 正式Mac Runner源中新增惰性原生本机账户metadata channel及PBX 10 source refs、独立Dart typed API，默认无依赖controller，只有明确availability才自检；任何其他动作unavailable、当前无生产ready factory/profile proof，不触发ledger/vault/Keychain/provider；关闭与前台失效，exact metadata/scope/epoch/intent/receipt/金额字符串，错误或未知不自动retry/refresh。根native14+Dart5及analyze、PBX lint过，专员实际完整Runner SDK macOS12 Swift5 typecheck+arm64 Mach-O编译链接过（未启动签名/安装）。当前稳定安装未含此变更，不开放账户UI或真实登录。
- 18:21 iPhone独立手机旅程源码与既有真实连接门不变（未安装）：已有授权默认显式读取/恢复，首次配对分流，扫码主动作、手工展开备选，候选地址与真实设备名称/default不记忆、再独立确认；失败保守核对Mac原授权，临时reconnect不重复配对，可信LAN可网线+WiFi不称公网。根39/39专项与analyze clean，12张合成320/390中英深浅图已目视；专员广182含两端，真实物理手机/签名/异网未验。Mac设备对话框独立候选22项合成过，暂不合并稳定主线或安装（原生AX回归门），保留独立源。

- 18:22 Mac设备对话框候选4文件单独保存在公开仓库 `candidate/macos-device-journey` commit `9ed63a0`，源widget专项22/22与10张合成图（已有记录/新增设备分流、完整名称和各独立授权记录、不按名字去重、切页不发邀请、固定端口父节点）完成；尚未原生AX验收，未合入main或安装。push确认后逐文件hash与候选匹配，移回稳定main源码并只移除两份已保留候选新文件，工作树干净。当前main安全桌面源码完整固定校验与07bf90a字节相同，私有固定c189b1c archive targeted Flutter36/36及analyze clean，旧版实际用户已确认打开；不宣称修复上游崩溃。

- 18:26 本机原生账户签名实机门形成项目手册 `docs/NATIVE-LOCAL-PROVIDER-SIGNING-GATE.md`，以Apple一手文档溯源：当前工程ad-hoc/profile/group不足，用户现有Team/Personal Team/cert未知；先由本人Xcode Apple Accounts私下确认已有授权（不送密码/验证码/私钥），不自动付费/创建证书/App ID/profile/装设备。首先独立QA bundle/group，实际精确生产组需另批准且不带账本/用户DB/Flutter/provider、注意OS container冲突；Release/hardened/no-debug/no JIT exact Team/app group/受权profile，真实自验与唯一假datum add/read/重启/删除明示审批，不扫描Keychain，不用假profile verdict放开生产。真实新provider key本地安全输入和单次余额GET另批准；公开发行Developer ID/notarization是独立门。全文是待集中验收计划，未查实际Apple账号或证书、未执行签名/购买/模型/API。

- 18:29 实际本机AI路线决定：首个本机单轮真实聊天用已实证生成的官方固定light GGUF+llama.cpp独立签名helper，不把Ollama name/catalogue当权重身份、不切收费/外部模型，不降低此前fixed42严格失败。新可复用local-chat C API/纯contract（legacy fixed42不改）：fixed 491400064/hash1d9614… model profile、同FD只读owner/lock/hash前后/nonmmap、固定bundle CPU/no caller plugin path、实际sandbox network/IPC deny/proxy、hard CPU/120s alarm/内存+authority逐段、process单用；冻结短UTF8 prompt+input SHA，固定system/prefix/suffix分段，用户parse_special=false并拒控制/保留token，≤1024 bytes/512 UTF16/256 input/512ctx/2CPU/128 output tokens、8192 bytes/2000 UTF16，实际EOG/length区分、非法/超限清空未知、输出digest；无工具/shell/远程。根2/2 pure fake tokenizer/output contract+实际installed exact SDK syntax compile拒默认7B，专员旧policy/formatter仍pass。未链接运行模型/读权重/用户DB，真实tokenizer/安全helper/可信native用户确认与原子权威日志仍需接。首pilot仅独立本机非私密短文本且另显式一次授权，用户此前说无需重复测试。

## 2026-12-30 18:35 · 本机聊天与原生签名门
- 新独立本机聊天私有v6日志合成adapter原子记录/不重放，C+SQLite 7/7；实际签名QA候选7组假适配器通过。真实聊天/签名/钥匙串未启，当前实装仍07bf90a。见 HANDOFF 和当日工作记录。

## 2026-12-30 18:37 · 手机审批旅程
- 独立手机审批证据、确认、处理结果界面；根42/42专项，通过静态分析。190项专员广回归，14合成图；当前真机未安装。

## 2026-12-30 18:39 · 软件版本与更新中心
- 设置→帮助→关于天枢源码候选读取实装0.0.N+N并显示v0.0.NNNN；手动检查状态、签名更新说明/最低OS、同版本修订一致性、版本脚本。根Node1、Swift签名和Flutter13/13 + analyze + PBX lint；生产更新渠道未配，实际安装07bf90a的0.0.1(1)不变，下一候选实机通过后递增，不发布未验包。

- 18:40 补充：Host helper 打包前严格继承父应用版本并与Node版本核对；根5/5合成测试，实际安装未改。

## 2026-12-30 18:45 · 历史版本号校准
- 用户明确要求历史提交纳入编号；冻结公开 main/origin/main b21efdd 128次提交（含首个快照，非128次正式发版），当前源码候选号v0.0.0128 / 0.0.128+128，下一产品更新v0.0.0129。见 docs/VERSION-LEDGER.md。实装07bf90a / 0.0.1不变。

## 2026-12-30 23:25 · 0128全量复验与恢复研发
- 固定6eb0f51 Node375/3跳过、原Flutter389/5失败（测试mock缺失），独立续跑31 native全通过；补2份测试及超时/销毁两用例后根完整归档+单独待审齿轮源398/398、analyze无问题。当前实装仍07bf90a，真实原生齿轮及本机真实聊天helper研发进行中。

- 23:27 本机聊天helper第三阶段源码与专属wire已静态/合成9/9通过；实际受信receiver、签名manifest、opaque v6 bridge 未接，默认硬拒，尚不能用户真实聊天。见 docs/LOCAL_CHAT_PREVIEW.md。

## 2026-12-31 08:58 · 真实聊天接收端与可信边界
- 固定公开efdd2ac Node377/3已知SKIP；新增接收端真实Node/CryptoKit Ed25519跨语言/原子合成v6回执阶段机，根15/15。真实签名/原生权威未启用。独立安全审查否决普通同UID文件证明真实生成，最短真实验收路径为独立签名App+内嵌XPC+唯一原生SQLite，见 docs/LOCAL_CHAT_NATIVE_TRUST.md。

- 09:01 原生唯一SQLite ledger源码5组合成根复验通过，包括3真实测试子进程中断/reopen、原子rollback/不重放；生产入口关闭，下一步XPC peer trust与独立签名合成实机，才可实际本机非私密聊天。

- 2026-12-31 14:29 CST：本机真实 AI 的 XPC 边界源切片已新增，严格身份需求和 4 组 typed wire/重放回归通过；未激活签名或连接，真实模型未调用。当前已审核版本仍 0128，真实安装包发布依据独立原生稳定性、签名、可移植运行时、合规及升级回滚验收；旧安装保持。详 LOCAL_CHAT_NATIVE_TRUST、RELEASE-COMPLIANCE-TODO。

- 2026-12-31 14:30 CST：发行候选隔离真实 Release 测试出现 SIGSEGV(-11)，未证明原 AX 崩溃已修复，安装包暂缓。完成便携主机元数据源切片及 Werror native 测试，正式 factory 恒拒；无真实打包、签名或迁移。用户当前稳定安装及已连接手机不变。

- 2026-12-31 14:32 CST：固定已推送 8e998d0 全量复验通过（781 普通通过、3 已知跳过、32 原生专项、analyze 0），隔离 Release 实际崩溃仍阻塞安装发行。随后两项本地源专项独立通过，未全量复验或公开推送。

- 2026-12-31 14:41 CST：所有者暂不用软件，允许测试。完成普通发送焦点与只读时序源码修复（399 Flutter PASS、analyze0）、开发构建精确源码标识工具；实际独立普通 Mac Debug 连接/发送阶段验收仍未完整退出，不能宣称原生稳定。更新用例和合成日志核验，待精确 ac19566 独立 Release 编译与实际原生复验。保留现有安装，未经确认不发布。

- 2026-12-31 14:43 CST：固定 ac19566 真实独立 Mac Release 编译完成、实际版号/源码元数据及 strict/deep ad-hoc 已核验（未运行/安装）。独立普通 Debug 客户端经实际真实合成 host 连接、发信一次/固定回执、草稿恢复、当前设置、A0/B1 与收尾全通过，实际 DB 验证 modelCalls=0。Release 崩溃回归尚无证据，不替换原安装、不对外发布。详 work-log。

- 2026-12-31 16:12 CST：用户本人在独立真实 Release 合成 QA 发送一次、固定回执及设置正常无闪退；实际临时 DB modelCalls=0。用户授权本机开发版升级，精确原主机正常停止且空闲完成后，已备份并替换 Dock 安装包为 v0.0.0128 / ac19566 local-development Release，父子版本一致，strict/deep及主文件hash核验。未启动或改数据，正式公开发布与真实模型仍待验；下一新交付版本0129。真实现状见 VERSION-LEDGER、HANDOFF、work-log。

- 2026-12-31 16:13 CST：本地开发源从已实际交付用户的0128递增下一候选0129。响应用户真实模型需求，新增 Ollama 隔离合成本机对话 adapter、11项实际回环 fixture PASS，production硬拒；未真实运行模型、未读权重/账户。仍需独立可信 daemon/持久 journal/UI/真实明确测试。用户 Dock 实装仍0128。

- 2026-12-31 17:02 CST：开发0129，Ollama 实机签名与官方版本核验；根合成 runtime、adapter、journal及版本25项，UI14项通过/analyze0。真实模型服务和账户未启，production拒绝，签名不代表网络隔离。明确下一实际端到端验收及需集中用户确认的信任范围，详 LOCAL-OLLAMA-CHAT、工作日志和 HANDOFF。实际 Dock 0128保持，今天不测试实体手机。

- 2026-12-31 18:15 CST：真实本机 Ollama Qwen2.5-Coder 0.5B 单次非私密 Git 问答独立通过，模型精确 SHA、official local-only、own loopback、临时 SQLite 完成记录重开均核验；73 token/stop，内容质量部分通过。未进正式工作台，OS级出口隔离未证，旧 daemon/实装0128未动。用户允许本机模型正常测试，外部各家账号本人登录；手册、执行清单与 QA 复盘同步，详 LOCAL-OLLAMA-REAL-QA。

## 2026-12-31 18:25 CST：本机问答预览真实执行，但原生显示验收失败

- 公开主线：用户在 18:23 明确同意 15 次源码、测试、文档提交；已非强制推送并核验远端 main 为 `2b483fcad191359d148b07309694ebd27a193eef`。独立该快照全量 verify 退出 0：Node 408 PASS / 3 已知 SKIP / 0 FAIL，Flutter 399 PASS，静态分析 0，34 原生专项 PASS。未发布安装包。实际本机安装仍为 0128 / ac19566。
- 私有 0129 预览新源（尚未归入上述公开快照）：独立 owned Ollama runtime、严格回环响应协议、v8 隔离权威 SQLite preview host、独立 Flutter QA 页面。离线 host/runtime 10 项通过；Flutter 专项 3 项通过。普通正式 host 不打开该私有 v8 数据库。
- 独立 native Debug QA 只发送一次非隐私测试问题「用一句话解释什么是版本控制。」。真实模型 Qwen 0.5B 输出 32 tokens、stop；关闭并重开实际 SQLite 后，persisted=true，state=completed，userCount=1，assistantCount=1，dispatchCommits=1，completions=1，modelCalls=1，来源 local_ollama；owned host/runtime 已关闭。真实调用与记录通过。
- **原生 UI 验收失败，不能声称完整工作台已接通**：集成测试进程 exit 79，未完成；build 成功，但 Flutter run 报 foreground warning。独立 QA 崩溃记录确认主线程 SIGABRT，NSObject doesNotRecognizeSelector / AccessibilityBridgeMac::MacOSEventsFromAXEvent，未证实回复显示和刷新。不得重复上述已实际执行的逻辑请求。先以离线 fixture 或独立只读回执路径定位 AX 崩溃、验证原生显示，再进行新的受控测试，保留可访问性；不修改生产数据、安装或手机，也不声称 SDK 问题已全面修复。
- 下一步：专责 UI Agent 查明 crash 的最小复现与修复，根独立审查新源码与测试，继续接正式会话和可见模型选择。现有授权仅普通本机模型测试；真实云供应商登录由所有者本人集中处理。手机 1 月 1 日再调试。

## 2026-12-31 18:35 CST：原生预览 AX 修正与正式工作台接入路线

- UI 专责仅在独立预览改动：历史文字从 SelectableText 改为普通可访问 Text；发送前后保持 composer 可编辑 AX role 稳定，用冻结输入 formatter、原请求记录、发送门控而非反复切换 readOnly/disabled。无禁用系统/Flutter AX、无生产入口改动。三项离线回归及静态分析通过。
- 两轮无真实模型、无主机、无用户数据的独立合成 Flutter macOS QA：第一轮完成 65 秒原生语义渲染及主体断言，收尾因 SemanticsHandle 未及时释放失败；修复清理后二轮 180 秒超时，LiveTestWidgetsFlutterBinding.postTest !expectingFrame 断言。两轮没有新 AX 崩溃报告；共同出现 foreground warning。故原生 QA 仍 FAIL，并非证明崩溃已修复。仅保存最小修正、受控 fixture 与真实失败证据，不进入正式产品或新装机。此前实际本机回答及 SQLite reopen PASS 继续有效，不重复原请求。
- 下一步以真实正式工作台为核心，而非继续增加独立演练：先正常 UI 原生合成复验与帧交付诊断；必要时对已完成私有 QA 记录做严格只读回放，不启真实模型；新实际测试须新问题、独立一次请求。
- 正式路线（独立审查）：① 从单次 QA runtime 抽出新的受控本机多轮候选 adapter/controller，保留 no-cloud、签名/模型摘要、每请求独立 ticket、有限资源、超时/退出；不得把 QA 的 productionAllowed:false 直接改真。② 正式候选的唯一 Workbench SQLite journal：用户消息+burn 原子提交，回复+来源+事件+receipt 原子提交；审计迁移、备份、旧版兼容、远端 schema，私有 v8 不迁进正式库。现有 admin/session/project/model 实际授权，危险工具另审批。③ 复用正常 desktop composer、模型 picker、历史、provider usage；catalog 观察不代表可选；本机无额度显示未知。服务接口立即 accepted/pending、异步 refresh/recovery，不能等待 120 秒或 unknown 自动重试；先不开放远端真实写。④ 全新隔离正式候选正常 UI 实际至少两条不同 prompt、重连/重复 key/重启只执行一次、分页/来源一致、退出清理、旧库备份回滚；之后才考虑本机安装与逐家云登录、额度。所有真实登录由用户本人，手机明日集中。详主机、客户端相应源码，不因预览成功伪称正式接入。

## 2026-12-31 18:46 CST：正常工作台架构候选，两轮真实本机上下文成功

- 新独立候选 `local_ollama_candidate_runtime.mjs`、`workbench_local_candidate_journal.mjs`、`local_workbench_candidate_host.mjs`，仅显式使用固定本机模型文件启动。新 WorkbenchStore 复用权威 SQLite、候选 v9 单独 fresh project/session、普通正式 Store 拒绝；host proof+journal proof、精确本机 origin/actor/session、无远端/工具/账户/正式迁移入口。最多8轮、1/3/5/7条完整交替上下文、总上下文预算、单一票据单并发，超时或未知不重发；Runtime 仍 productionAllowed:false、OS出口和同UID peer隔离未证。独立根复验14项 PASS（7 runtime、5 journal、2 HTTP 路由）；新脚本 `scripts/local-workbench-candidate-smoke.mjs` 手动启用，不加入自动测试或生产。
- 实际运行新候选、固定已批准 Qwen 0.5B、官方 Ollama no-cloud、私有新实例与新库；HTTP HMAC/Journal proof、匿名拒绝、两次异步 accepted 均实测。第一问「请记住代号蓝星，回复收到。」→「收到。」3 tokens/stop；第二问「刚才约定的代号是什么？」→「刚才约定的代号是蓝星。」10 tokens/stop。每轮已明确完成后验证重复 POST 返回相同结算回执，modelCalls 与消息数没有增加；不是未知状态重试。
- **实际两问都完成，整体脚本退出1**：最后 readback 断言未通过，疑为 SQLite 行 null-prototype 与 HTTP JSON 普通对象严比较，已修为 JSON 值比较及阶段标志，未重复这两个已完成请求。独立关闭后 immutable 只读打开本次新库：v9 source=local_ollama、2 user/2 assistant、2 dispatch/2 completions、2 workspace message receipts、integrity_check=ok；每轮 input/output 摘要及 context_digest 均独立重算匹配（1/3 条消息）。因此真实多轮、实际上下文与关闭后持久记录 PASS；完整脚本及实际 HTTP 历史分页终点仍未 PASS，不声称独立进程异常恢复或正式工作台原生UI验收。自有服务已关闭，不动用户现有 Ollama daemon、安装或数据库。
- 普通桌面候选 UI 正在整合：候选 capability 通过显式测试构造与身份验证激活；旧产品默认拒、demo 不改语义；异步提交/读回+原请求元数据、真实来源验证、普通界面模型标签、无伪额度。用户 18:45 收到真实多轮进展；尚无登录或手机配合需要。下一步进行普通 UI 离线/原生非激活 QA，证据通过后用新的真实非隐私问题进行独立普通工作台端到端验证。不要重复已完成测试问题、不要把开发候选当作正式产品。

## 2026-12-31 18:53 CST：普通工作台候选 UI 与独立 Release 合成结果

- 在普通 `main.dart`、`axis_api.dart`、`workbench.dart`、provider status 增加默认关闭的候选路径；仅 macOS、显式构造开关、禁自动启动正式 host、注入隔离凭据/outbox、真实身份与 journal capability；原 demo 流保持。持久元数据先行一次 POST、异步 pending、GET/lookup 读回和来源摘要双验、未知不自动重发；同一消息相邻用户/回复、7字段/顺序/role、modelCalls 类型/计数严格校验。不将未接入的模型显示为可用/额度免费。
- 独立审查未见确认 P0；P1 两项（真实回复误用系统回执/缩写、确定发送前失败造成输入冻结）已修。真实回复明确 Qwen · 本机生成且保持原文；确定尚未提交且回读 outbox 无残留允许编辑，未知/有残留保留原意图。针对候选及原 demo 18 项通过，7文件 analyze clean（独立专责结果）。
- 独立非激活 LSUIElement 合成 Release（无 host、模型、网络或用户数据，AX 保持 enabled）在普通工作台完成两轮合成消息编辑/提交/读回，活跃73.2秒、33阶段、原生 updateSemantics 返回计数0→40、无新 SIGABRT；但 AX root=false、AXTree 报错、最终 exit7，故**原生无障碍门仍 FAIL**。后续仅解析严格性/测试增强的源码离线复验通过，未据此重建原生证据。正式安装不变。
- 下一步在独立非激活 Release 普通 UI 与实际已批准本机模型一次性执行新的两问，验证 UI 渲染真实原文、异步回执与只读重新连接；若失败保留真实结果，不重复。AX tree/VoiceOver 作为独立发布阻塞，不因聊天工作而宣称修复；无真实账户或手机操作。

## 2026-12-31 18:59 CST：普通工作台真实本机 UI 数据闭环通过，独立 AX 门未过

- 固定源码 59444ac，独立非激活 macOS Release QA（独立唯一 bundle、严格签名、app-sandbox+network.client 两项权限，实包摘要与构建模板双核验）；未安装/启动正式 Axis.app。用户已授权本机非隐私正常测试，实际临时 private candidate host、固定本机 Qwen 0.5B、官方禁云、独立新 v9 journal。令牌仅临时环境变量，未写入源码/日志/安装包。第一次 preflight 因抄写模板 SHA 不一致直接停止，未调用模型；独立 cmp 证明模板与构建副本一致，才开始真正测试。
- **真实普通工作台 UI_DATA_PATH_PASS**：两条不同逻辑问题（秋叶记忆、询问代号）各一次真实 POST；认证与 journal proof，两个用户输入与实际模型回复 MessageContent 原文、Qwen · 本机生成标签、确认回执和 outbox 清空均 true；第二次在真实 POST 返回后人为丢弃客户端回执（模拟，不是真实断网），仅通过 GET/lookup 确认；刷新和断开/重新连接均同 IDs、正文、输出摘要及渲染，posts 恒2、stateReads8、lookups5、outboxRemovals2。实测UI 10.069秒。
- 主机/数据库：实际关闭重开 audit persisted=true，completed、modelCalls/users/assistants/dispatches/completions 各2，tokens3/2、来源 local_ollama。关闭后的独立 immutable 只读 SQLite integrity_check=ok，重算每轮 input/output/context hash 均匹配，context_count 1/3；原有 Ollama daemon 未被本测试修改。两问的语义要求均未命中（first_ack=false、second_recall=false），说明该 0.5B 模型回答质量不稳定；数据链的真实传递和持久正确不等于模型答案正确。不能重发旧请求。
- **原生无障碍仍 FAIL**：实际 ui_pass=true、ax_pass=false、native exit9、wrapper exit2，AX启用/平台观察保持真，11阶段 native update-return 0→32，root=false；没有证明 VoiceOver、AXTree 完整性或真实用户环境无闪退。该结果与此前合成 73.2秒 exit7 是两个不同证据。正常用户 app 默认仍拒候选；已安装 0128 保持不动，0129 仍候选，不进行正式发版或云账号登录。
- 独立固定 59444ac 全量 verify.log：Node 435 total 432 PASS /3明确 SKIP/0 FAIL，Flutter409 PASS，静态 analyze 0，34 个原生专项脚本均到达最后一个 QR 脚本（末尾输出PASS）；外层 zsh 将 status 作为只读变量导致包装器 exit1，未记录原 verify.sh 退出码。单独复验最后纯合成 QR 脚本 exit0，其他步骤由 verify.sh set-e 串行到达最后项得到证实；不把包装器1描述为代码测试失败或整个包装器0。实际手机/VoiceOver不在这批自动测试范围。
- 下一步从已经跑通的正常界面真实能力抽出正式持久 runtime 配置、跨进程重启/退出、候选到正式库迁移备份（不直接打开用户数据），模型选择和能力/额度真实展示；AX专项独立修复与用户实际使用门槛，避免再以重复问答代替产品化。现有手机今日暂停，明天仅在构建/主机/联调条件准备好后集中请用户配合；登录各家模型本人处理。

## 2026-12-31 19:06 CST：持久候选 profile 跨进程只读恢复通过，模型设置真实只读切片

- 既有独立 v9 候选新增严格持久 profile：自建临时私有目录 0700、0600 token/descriptor/SQLite/锁，描述 HMAC 精确绑定原候选身份、scope、文件身份及模型权重；OS 跨进程锁和所有者 epoch；拒绝普通 v2 数据库、外来/篡改/符号链接、旧所有者清理、额外路径。候选 host 可显式传私有 profile reference（只 in-process owner handle，不出 HTTP），重启新 runtime 重新校验。关闭保留 profile，不承诺临时目录跨 OS 重启永久存在。无正式库迁移。
- 独立根复验 15 PASS，包括纯 model profile descriptor 5、精确 HTTP routes 2、journal 5、跨进程 fixture 3；实际子进程 fixture 中旧锁拒并发、精确 SIGKILL 未完成 burn 后恢复 unknown、原请求只读且不再执行、旧 owner 不删除新 owner、拒普通/伪造 profile。没有实际模型进程 SIGKILL；不能把合成崩溃恢复描述为实际模型崩溃恢复。
- **实际跨独立 Node 进程新本机问答+只读恢复 PASS**：用户授权固定本机 Qwen，新私有候选先提交一条新的非私密「海水通常是什么颜色？请用一个词回答。」完成，真实 modelCalls=1，旧 owned host 正常关闭；另一全新 Node 进程重新启动官方签名禁云 runtime、同 profile/token hash/journal/project/session、不同 instance，已存 message/provenance 摘要与历史分页一致、同旧回执。实际只读恢复后 modelCalls 仍1、没有新推理，两个 owned host 均正常关闭，整个 QA exit0；用户原有 Ollama listener PID1423 保留。脚本 `scripts/local-workbench-candidate-resume-qa.mjs` 手动明确 create/resume，不在 verify 自动运行。
- 独立模型描述合同新增精确权重 SHA+字节数/opaque reference/支持的签名 engine/资源约束；registry/catalog manifest digest 不等同权重身份，不授执行权/读取授权/额度。无路径、命令、URL、凭据、外部地址、生产旗标；目录仅观察；未添加实际文件选择/多模型/启停。生产网络出口、同UID无限制访问和子 runner 隔离仍待解决。
- UI 专责新增普通设置「模型与服务」：复用现有模型目录只读缓存、中文/英文、窄窗、键盘可达；真实候选明确 verified/pending/unknown 及来源；所连接身份不可核实则撤回 Qwen 名称，未测试不可选、未知额度不显示为0或免费；无虚假启停/添加按钮。26项候选/设置/widget回归、4文件 analyze 通过（专责证据）；未启动正式 UI、未连账号/模型，不代表原生 AX 新验收。后续根全量复验、可信原生文件选择/统一模型管理、正式用户数据备份迁移与真实账号登录仍独立门。

## 2026-12-31 19:11 CST：已登记真实 GGUF 到可信候选 runtime（无推理），下一步原生选择和账户

- 固定 ae721a6 独立完整 `scripts/verify.sh` 退出0：Node 443 total /440 PASS/3已知SKIP/0 FAIL；Flutter 414 PASS，analyze0，34个原生专项通过。此后未修改正式应用/用户数据。
- 独立 candidate registry 新源码：source regular owner、无符号/硬链接、GGUF magic/minimum header、8GiB上限/空间reserve、前后文件身份/大小/mtime/ctime、流式SHA256、私有0600/0700、无覆盖发布+SQLite index与OS锁、相同SHA去重/重开/防伪造；仅 owner in-process，非 HTTP/文件选择授权、非完整模型解析或执行。根九项合成/路由防伪测试 PASS；真实磁盘耗尽/变更竞争与硬链接发布中断恢复等仍未独立过。
- **实际用户已批准固定 Qwen 文件**流式复制/注册 SHA、491400064B 正确，registry 正常关闭重开，同 descriptor；通过内部可信 registry brand+profile ID/descriptorDigest 解析固定已核验权重，实际官方签名独立禁云运行时 ready，modelCalls=0、messages 0；整体脚本 exit0，随后自有runtime和registry关闭，源文件未修改。仅固定已测权重及资源界限可启动，其它导入资料保持 prepared_candidate、不授执行权限。手动脚本 `scripts/local-model-registry-ready-qa.mjs`，未开放真实 UI 选择/启动入口。
- 原生用户选文件的 app-scoped bookmark 不能授 Node 主机访问；下一关是用户明确 NSOpenPanel 只读选择、短租约、身份验证 broker/FD 受信传递（不把 path、bookmark、token 暴露给 Flutter/HTTP）；当前 XPC sealed loader 未接，功能入口继续不提供假按钮。
- [各家真实账户/额度实现路线](PROVIDER-LOGIN-PRODUCT-PLAN.md)：官方 SIWC 开源本地路径、DeepSeek余额、Claude身份登录与计费的区别、Gemini项目级限额，账号登录仍由用户本人，开发不使用其 Work/Codex/付费额度。正式前独立签名/Keychain与OAuth loopback gate，根 LICENSE及合规待本人必要时集中决策；不把仓库公开等同于已授权。

## 2026-12-31 19:18 CST：已登记本机模型实际启停、原生文件授权与OpenAI纯协议

- 新 `local_registered_model_supervisor.mjs` in-process candidate：仅 branded registry 与 exact profile/descriptor，独立自有运行时，status 只读、显式 start/stop intent一次回执、并发/重复不触发、启动未知不提供连接、idle stop 后同profile可明确重启；pending拒普通停止，明确 close 才收自有runtime、未知保留。已核实同历史 profile 的 terminal unknown 只允许 readOnly connection，底层 journal canSend=false，无重发。15min/8轮及固定已测权重与生产拒绝继续保留。根独立8项supervisor+6项registry合成通过。
- **真实启停/重启 QA exit0（零推理）**：复用上次已注册实际固定 Qwen 权重，受信启动 ready、同 intent 重复返回相同回执，HMAC/journal核验与 modelCalls=0；明确 idle stop、重复同 receipt、连接撤回；不同新明确 start，原 profile/journal/session/token identity、不同 instance 恢复、实际签名禁云runtime ready，modelCalls 仍0；明确 close 正常。未启动普通正式 App、未触碰现有 Ollama/实际账户或用户旧库。手动 `scripts/local-registered-model-supervisor-qa.mjs`，非自动 verify。
- `AxisLocalModelFileGrant.swift` 独立 native source-only：安全 scope/只读 FD nofollow/nonblock、owner regular单链接、大小/GGUF v2/3 header、文件身份变化复查、opaque 一次intent、墙钟/单调时限、闲置到期释放、取消与失败清理、固定安全显示，不返回路径/token/bookmark。macOS12目标编译/合成fixture通过；未弹 NSOpenPanel 或实际 PowerBox、未接 peer-authenticated XPC/FD handoff/registry，无法据此声明用户UI已能安全导入模型。
- `AxisOpenAIPlanSignInContract.swift` 官方本机 OAuth 纯协议：合法初始动态注册/返回账户绑定/PKCE、固定loopback、一次callback/state/nonce、时限取消与安全scope，pass只到 requiresVerifiedIDTokenAndIdentity，不授权真实账户。六组合成检查通过；无浏览器/监听/token exchange/JWT/JWKS/Keychain/实际账号或任何调用。签名/keychain与官方适用/根许可证门不变，provider路线另见 PROVIDER-LOGIN-PRODUCT-PLAN。所有者账号本人以后按明确能力集中登录。
- 两个新 native 合成脚本纳入自动verify做回归，手动实际QA不加入；根下一轮固定源码全量复验。新增根许可证决策备忘推荐MIT（未采用或授予，用户需以后明确选择）。仍未正式安装、发布、请求用户配合手机/外部登录。

## 2026-12-31 19:25 CST：原生受信文件桥的离线低层、仍待真实签名

- 固定 ec7628a 独立完整 `verify.sh` exit0：Node 458 total /455 PASS /3已知SKIP /0 FAIL；Flutter414 PASS，静态0；36个原生专项脚本通过。尚不是实际 AX/手机/账号验收。
- 新安全低层三项根独立复验：registry/owner supervisor 17 项普通离线PASS（含新增 descriptor fixture 3），Native import wire 72 checks，detached peer seal 六组合成Ed25519验证通过。wire 是完整性绑定而非签名授权，需真实OS同行验签；合成 registry/transfer与实际 registry分开命名和品牌，实际 FD lane硬拒。真实生产 peer manifest 无可信发布者key入口而默认拒绝；不允许 test key 或私有凭据降级。无新真实模型调用。
- [Native 文件/受信桥路线](NATIVE-MODEL-IMPORT-SECURE-BRIDGE.md) 说明实际文件选择→可信FD传递→注册→启动/停止四个验证级别、如实开放设置入口以及下一步签名配合。新 native 合成测试纳入verify，真实用户数据、实际App、账户、手机仍未启。明日已有集中联调准备任务，按候选实际可验条件再邀请所有者。
- UI 独立视觉审查用 ec7628a 合成图1250/1050/760/600和 Gravitas真发布图；不宣称 Orca 同尺寸已证。默认空审批栏策略已存在，保留被保存的人工布局和待审批可达性；普通输入区/模型设置状态行的减法打磨由独立UI专责进行，待截图/回归及最终源码验收，不改核心模型/审批逻辑。

## 2026-12-31 19:27 CST：独立截图审查与普通桌面 UI 精简

- 专责以原生Dot Agent、隔离 ec7628a 合成fixture 实际生成/审看1250暗zh、1050亮en、760亮zh、600暗en工作台及桌面模型设置图；参考 Gravitas 发布仓真实设置图，未取得同尺寸 Orca 实图，不声称追平。初始1050三栏空审批是明确保存三栏偏好，不是默认。现有首次确证空审批自动隐藏/待审批出现与人工开关保留，保持可靠不重写。
- 普通整合桌面聊天空输入区域缩至约84px，原1250/1050/760约109/147/147px；多行自然增长、普通审批动作改图标+完整hover，待核实重试仍明确文字，不丢原有键盘/IME/密钥警告/真实路由、候选与移动路径不改，不动态切换AX editable角色。顶部连续表面、底栏齿轮仅图标保持。
- 模型设置桌面高度自适应（最高700px），非交互状态从假按钮灰色块改为对齐文本，1250/1050三模型可见且尾部来源说明清晰、760真实滚动末行可达；unknown不可选维持、不增加未接通入口。真实首次无保存两栏、保存三栏及新审批合成fixture均检查。用户已收两张合成开发候选预览，不是实际安装版。截图暂保留在QA，不上传源码仓内。
- 专责隔离现有专项74/74、增强视觉9/9（净79个不同测试）、4文件analyze0；根亲自审阅三张代表性截图与代码diff。实际系统字体/原生AX及安装仍未验，不凭合成照片表示正式体验或完全追平标杆。根下一轮固定提交执行全量回归。
- 19:25的Native wire源码后追加窄化：拒事件时间倒退，重复 offer/accept permanently fence；专责最终78 checks PASS（之前根独立72项证据，下一轮全量包含78）。生产签名同行与真实FD不放开。

## 2026-12-31 19:30 CST：固定 df120f6 全量复验通过，进入双端实编译候选

- 以独立 git archive 固定 df120f65a8f3b55b909521592d0a60e7a2751e60 验证，`scripts/verify.sh` 退出0；Node461总计、458 PASS、3已知SKIP、0 FAIL；Flutter415 PASS，analyze0；38项原生专项脚本通过（含78项 wire 检查、六组 peer seal）。合计873项普通PASS。
- 专责已获准按该固定提交顺序编译 macOS Release客户端、iOS Release无签名候选，不覆盖安装、不访问手机或账号、不打包为正式发布。实际 AX gate、签名、可移植主机及真实设备验收仍独立未通过。实装0128、源码0129；不将候选编译等同于升级。

## 2026-12-31 19:32 CST：异网只读候选真实临时TLS联通，仍未公网启用

- 独立新 V3 试验桥只自建全新合成问答 journal 和0700/0600临时 SQLite nonce账本；不接受外部DB、身份、路径、旧LAN bearer或任何写操作。单入口 relay/outbound 实际双层TLS与固定内层pin、P-256安装身份、actor/route/runtime/journal/session/path scope、一次nonce事务与撤销均实测；相同合成会话state/history两次读取内容一致。
- 专责及根分别实际 `node --test tests/wan_readonly_candidate_bridge.test.mjs` 2/2，根exit0约2.49s。错误签名、scope/actor/journal/host/重复header、非规范原始query、nonce过期与重放、跨session、撤销及断线不自动重发均拒。临时账本路径身份校验≠同UID抗并发替换；无跨重启授权连续性，已知身份元数据可占有限挑战槽，公网前必须解决已认证或无状态挑战/限流；未执行模型、访问用户数据、部署公网或操作实际手机。
- [异网试运行操作与待决策](docs/WAN-PUBLIC-PILOT-RUNBOOK.md)：运营/域名、证书轮换、限额预算、真实蜂窝/独立Wi-Fi、退避、睡眠/唤醒以及iOS原生签名为待过门；不需要要求同一网络或开放Mac公网端口，不代表已可异网使用。LAN v1/v2未改。

## 2026-12-31 19:34 CST：0129 双端真实编译成功，依赖可移植性硬阻塞明确

- 固定 df120f65a8f3b55b909521592d0a60e7a2751e60 独立归档，Mac Release和 iOS Release --no-codesign均exit0。Mac 48.8MB、universal x86_64/arm64、最低系统12.0、ad-hoc strict/deep验证0、无嵌入 AxisHost。iOS 18.6MB、实际iPhoneOS arm64、最低15.0、明确未签名/无 embedded.mobileprovision。两者0.0.129/129、bundle com.axis.local.axisClient、local-development、完整revision一致，根独立读取真实产物 plist/arch/签名再次确认。未启动/安装/覆盖/上传，也不表示手机或AX通过。
- 实装0128不变。独立发布 Agent 核验当前 Homebrew Node26 loader直接99项依赖、93项 Homebrew；不可直接复制。官方 Node24 macOS13.5+，纯portable manifest之前12.0错误，已修正为13.5并保留旧GUI/mac12调试独立门，真正 host/发布入口仍拒绝。详 [发行流程](docs/RELEASE-PROCESS.md)。官方24.24.0的精确来源/完整许可/签名及封包审计待取证；独立获取仅在固定指纹/授权允许下进行，不安装、运行外来代码或操作账号。

## 2026-12-31 19:37 CST：官方便携 Node 运行库实际来源验收通过

- 固定官方 Node 24.24.0 arm64 原档从发行者 PGP 全指纹/签名正文独立验证后取得，实际归档SHA/长度、提取可执行与完整许可证SHA、Apple Team精确验签以及minOS13.5/4个系统dylib实际核验皆通过，非Homebrew依赖。根独立复核全部三个哈希、PGP VALID SIG 指纹和 Apple requirement；原件仍0400且未运行/安装。
- 发现官方原件有较宽entitlements，正式Axis签名不得直接复制：最小JIT配置、可信签名/签后SHA、公证和完整主机/GUI启动/停止、私有runtime迁移依旧独立门。下一步仅独立已验签副本执行合成 host lifecycle、SQLite，用全新HOME/runtime，零用户数据/模型/账户。详 [发行流程](docs/RELEASE-PROCESS.md)。

## 2026-12-31 19:38 CST：官方 Node 副本执行与最新固定源码回归通过

- 固定 `9b6f7563ad8b0df414e5571735fc97d55cbb1efc` 独立 archive 完整 `scripts/verify.sh` exit0：Node 463总计/460 PASS/3已知SKIP/0 FAIL，Flutter415 PASS，analyze0，38个原生专项脚本通过（便携清单29个 malformed、6 mismatch、5 encoding/shape均符合预期）；共875普通PASS。异网新增测试在全量并发下亦通过。
- 官方已验签24.24.0 arm64原件不动；独立0700目录验签副本、前后SHA/Apple Team相符，执行 `--version` 得 v24.24.0、实际SQLite3.54.1；内存回滚、私有合成SQLite写入/关闭/只读重开/integrity_check均真。固定9b6f756仅运行 host-manager真实生命周期+macOS封包模块闭包两项，2/2 PASS，实际独立127.0.0.1 host启动/受信复用/重启/停止，不依赖系统Homebrew Node、不访问真实数据/模型。仅清理自有 fixture，临时HOME/TMP空，副本恢复0400，精确副本进程0。当前macOS27.2.1实测；最低13.5为Mach-O及官方声明，非13.5实机验收。
- 下一步新离线便携 staging：固定官方批准的签名/字节/版本、只取21生产模块完整闭包及官方LICENSE，明确源提交/源与最终签名哈希分离，不启动任何主机、不猜测Team/不生成伪生产授权。正式签名、最小entitlements、全包resolver/GUI、同一用户库无损迁移与AX/真实安装门仍未过。

## 2026-12-31 19:44 CST：官方可移植主机的独立只读构建输入实际生成

- 新 `scripts/prepare-portable-host-stage.py`：只接受明确官方24.24.0 arm64原档、签名清单、固定公共发行 keyring和完整commit；固定长度SHA、owner regular/nlink=1/no-follow，gpgv与独立gpg校验提取唯一目标正文，固定Git blob SHA1验证防相同长度export-subst，严格21项静态生产闭包/版本，拒非系统依赖/错误minOS/架构、官方Apple Team严格验签。只生成0700新暂存根及0400不可执行文件，明确拒绝生产权限、签后SHA/发布Team/manifest为null，不生成或启动安装包。GPG/GPGV为本地开发工具依赖、脚本当前arm64 macOS；实际运行包不得依赖Homebrew。静态闭包是保守字面import核验，不替代实际生产运行。
- 专责和根各实际用已验签官方原档构建固定9b6f756，最终脚本root exit0、同 closure SHA `41464c40c5e8871b1e0564d21cfe7d0d8c71d08e3f726f8f86206579368bb7c4`。根独立逐21个 git show实际字节、摘要/长度核对，25文件均0400；不含动态测试fixture/launcher/Info.plist/用户data/token，不执行、签名或安装。5项聚焦回归root exit0；独立无.git归档测试也通过（自建真实fixture Git，防同长替换，去历史SHA依赖）。
- 当前可移植原始配置和代码必须继续明确区分：真正用户安装还缺可信身份的 native resolver、最小权限签名后实际运行、真正受信用户库无损迁移及签名公证。此阶段能重现已核验依赖和精确源码输入，不意味着已经完成正式发行。

## 2026-12-31 19:49 CST：OpenAI官方身份令牌验证底层与最新全量复验

- 固定9709c4619fa8200c5e65cb803e2b2f661f859638完整独立归档 `verify.sh` exit0：468 Node总计/465 PASS/3已知SKIP/0 FAIL，Flutter415 PASS、静态0、38个原生专项；880普通PASS（含无.git独立构建输入新5项）。实际产品AX/签名/装机与手机验收仍独立未过。
- 官方公开 discovery 实际说明 issuer `https://auth.openai.com`、JWKS exact `https://auth.openai.com/.well-known/jwks.json`、RS256，参见 [SIWC sign-in](https://developers.openai.com/siwc/token-sharing-open-source/sign-in)、[OpenAI discovery](https://auth.openai.com/.well-known/openid-configuration)、[官方验证示例](https://developers.openai.com/siwc/website)。仅核对公开文档，不取实际JWKS/token、不登陆。
- 新 native `AxisOpenAIPlanIDTokenVerifier.swift` 受限JSON/重复key/CB64 canonical、RS256+kid固定header、禁止token控制key source、精确issuer/audience/azp/nonce/iat/exp/nbf/returning subject，严格RSA公钥2048–4096及实际Security签名验证；80项临时合成签名检查独立通过、macOS12无test宏typecheck通过。实际账号trust仍硬拒，唯一synthetic接口仅test宏。不得以JWT通过即认定推理/账户授权；真实原生HTTPS/JWKS信任加载、attempt一次性授权、token exchange/Keychain/native signed broker后才有实际用户登录。已纳入下一全量回归，不改账号入口、不碰API额度。

## 2026-12-31 19:50 CST：已有更强本机模型的可信候选路线，未运行

- 专责只读核对实际本机 MacBookPro18,3 Apple M1 Pro/16GiB（非此前未验证M3），当时保守free+inactive约3.42GiB、磁盘可用约36GiB。现有Ollama catalogue有已下载 Qwen2.5-Coder 7B Q4_K_M (4,683,074,048B; catalogue weight SHA `60e05f2100071479f596b964f89f510f057ce397ea22f2833a0cfe029bfc2463`)；之前项目记录有同FD哈希，本轮未重新读整权重，不能把目录摘要当实际授权。官方 [Ollama model tag](https://ollama.com/library/qwen2.5-coder:7b) / [Qwen模型卡](https://huggingface.co/Qwen/Qwen2.5-Coder-7B-Instruct-GGUF) Apache-2.0；不另下载，不需关其他用户软件。实际保守7B内存门8,441,170,432B（7.86GiB），当前观察明显不足，暂不启动。
- 新独立 `local_ollama_candidate_model_policy.mjs` 与7B owner-only显式候选入口：真实branded registry、重构canonical descriptor/固定sha/size/Ollama0.40.26/limits，独立只读same FD前后身份/regular UID/nlink/GGUF2/3和完整SHA；仅己方私有副本和导入blob；固定真实 `vm_stat` clean env+totalmem，disk reserve、启动前/导入前/每次run资源门，无注入/布尔/路径/自动fallback；实际Ollama show qwen2/Q4_K_M和exact FROM，原0.5B默认/原journal/host/Dart pin不改。没有可靠resident proof，保守每轮完整资源门可能拒绝第二轮；不承诺7B质量/交互，`qualityNotTested`、`productionAllowed:false`，UI不可选。
- 专责及根分别离线11/11 PASS（新4+旧7）；无真实7B权重哈希、daemon、调用或用户数据操作。下一步资源充足时明确仅单一自有7B测试，实际登记/验签/质量和稳定多轮后才扩展工作台journal/host/UI；旧Qwen0.5B可用于真实链路验证而非产品质量。

## 2026-12-31 19:53 CST：OpenAI 官方公开信任元数据实际HTTPS通过，尚未登录

- 新 `AxisOpenAIPlanPublicTrustLoader.swift` 原生无凭据固定 GET discovery/JWKS（两个明确URL），URLSession ephemeral/OS默认TLS trust、拒redirect/非serverTrust auth challenge、无cookie/credential/cache、8s/10s单次deadline、stream bound、HTTP200/effective URL/mime/encoding/length，严格JSON及全部RSA公共key结构；不接 caller URL/keys，opaque only snapshot构造受限且60秒单调与wall freshness，未接 identity controller、生产仍硬拒。URLSession 抽象负责原始 HTTP header/framing，源码验证其已暴露信息，不声称原始wire审计。
- 专责及根独立离线71项PASS，原ID token80合成回归PASS，无test宏Mac12 warnings-as-errors compile。专责获准一次实际官方公开HTTPS读取 `OFFICIAL_PUBLIC_METADATA_OK HTTPS_OS_TRUST=true endpoint_exact=true status=200 mime_valid=true discovery_RS256=true valid_RSA_keys=3 fresh=true account=0 token=0`；无key正文输出、无持久/账户/登录/计费/推理、不访问Keychain或用户数据；非身份认证。实际官方响应可达与公钥结构已验，正式 signed controller/attempt/secure credential storage 仍需完整连接；不提前请求用户登录。
- 本轮开发侯选继续0129，实装0128不变。

- 19:54 根补充公开信任读取取消门：预取消不建URLSession，取消后不启动第二次读取或返回信任；在途公开GET仍由既有10秒deadline收尾，非即时取消承诺。自动离线72项PASS，未重新联网。

## 2026-12-31 19:55 CST：固定 bb6e04c 全量独立验证

- 固定 bb6e04c 独立归档 `verify.sh` exit0：472 Node total /469 PASS/3已知SKIP/0 FAIL、Flutter415 PASS、analyze0，39项原生专项（加入ID token 80签名合成），884普通PASS。随后公开信任loader新72和原80专项已独立验，下一固定全量包含新loader。仍不可视作设备、AX或生产发布验证。
- 工作日志时间戳校正：最近条目按本地 Git 提交实际时间记录（分钟），不修改旧历史的时间；原数据、提交顺序和证据不变。

## 2026-12-31 20:01 CST：本轮固定集成验证与下一项实际所有者验收

- 固定 `94962f84f22c4527202b3f67837dae0845402f67` 独立 `scripts/verify.sh` 完整 exit0：472 Node total,469 PASS,3已知SKIP,0 FAIL；Flutter415 PASS/analyze0；40个原生专项（含最新SIWC公开trust loader72+ID token80）；合计884普通PASS。实际公开HTTPS与官方Node独立原件/host、真实Qwen0.5B候选与UI数据路径证据分别见前述，不将测试数当产品成熟度。
- 实装仍0128、开发0129；当前Mac/iOS实际候选编译来自df120f6（源码后来包含主机/签名候选改进，不自动替换）。公开 main 仅已批准范围2b483fc。新增提交/手册本地保存，待明确公开范围，不包含私有文件/运行库/安装包。
- 当前最重要的真实产品关卡：①所有者方便时选择已有Apple Xcode团队，先隔离假数据签名/系统专属安全存储，再受信FD/XPC及账户正式入口；不购买、不索密码或证书私钥，不登录外部各家直至正式安全路径可用；②实际7B资源充足方可登记/质量验证，以原0.5B实测链为基础，不抢占用户内存；③明日集中核对新版手机签名与配对准备，有条件才接线/解锁/信任，不重复已经成功的旧链路；④根许可和正式分发签名另需明确决定。现阶段不替换现有应用，不擅自部署WAN或公开安装包；普通研发仍可以继续。

## 2026-12-31 20:04 CST：所有者确认七次源码同步已完成

- 20:03 CST 所有者明确选择「同意同步7次提交」，只允许此前提出的 `2b483fcad191359d148b07309694ebd27a193eef` → `f197756c4bf67bf0fe4ca4b90f4c37c963f9e942`。根核验7次、origin确为 Vguobing/Axis、diff check及敏感匹配统计0，非强制精确提交推送，独立 ls-remote 验证公网 main `f197756c4bf67bf0fe4ca4b90f4c37c963f9e942`。只源码、测试、手册，不发布安装包、权重、私有数据、令牌或较新本地提交。
- 后续本地开发提交与更新交接继续累积，不视为本次公开批准范围。实装0128、开发0129不变。

## 2026-12-31 20:06 CST：首条实际只读 Git CLI 工具候选

- A04/A12 已有目录登记/engine-read仍仅metadata/synthetic权限，不能当用户真实 cwd/文件授权。新增 `git_status_readonly_candidate.mjs` 独立显式fixture-only、只由模块自建0700合成repo，无caller path/command/tool/env。固定开发Xcode Apple Git实际严格codesign anchor+identifier、Team/CDHash、whole SHA及canonical root-owned lineage验证。固定argv/env/无shell、关闭hooks/filters/外部helper/网络协议、无配置fallback/optional locks；真实 [Git status](https://git-scm.com/docs/git/status) porcelain NUL只接受三固定合成文件，返回 staged/modified/untracked各1，不返回路径或原始stdout。
- 专责和根各实际 opt-in `AXIS_RUN_REAL_GIT_FIXTURE=1 node --test tests/git_status_readonly_candidate.test.mjs` 5/5 PASS，根exit0约3.05s；默认纯offline 2PASS/3explicit skip（新的机器固定身份真实专项，区别原3已知skip）。真实 status 前后完整私有root/.git index/config/文件摘要和身份校验不变；复制scope、过期、撤销before/active、重放、恶意config、symlink/hardlink、alternate、submodule与修改内容均拒，失败也检查不变。清理仅自建根及正确identity。
- 该证据是实际CLI读合成仓库、不是用户目录、未证明同UID路径竞态/OS沙盒与出网隔离。固定Xcode身份只为开发验证，不是分发依赖。无模型/账号/网络、真实项目数据、正式UI或任意命令；下一关原生用户选择目录→可信签名 broker/只读scope/真正OS限制和用户批准的Git status→工具面板真实可用状态。

## 2026-12-31 20:07 CST：桌面项目/会话导航在大量项目下真正可达

- UI专责以固定5365556独立合成26项目截图确认原左栏单滚动于1250/1050/760大小均将会话区及新建+挤出首屏。新桌面左栏双区独立有界滚动：项目按内容紧凑并最多40%可用高度、会话占余量，固定两标题/创建+；各细滚动条预留5px不压徽标，极短/大字号/手机继续连续滚动，原搜索权限、跨项目归属、unknown重试、审批状态、草稿/快捷/输入语义不变。
- 独立最终84/84合成专项与两文件analyze0，新增26项目/26会话测试三尺寸，实际双栏独立到末项、固定+位置、Tab/Space触发/取消、新建归属、Cmd+F/Esc搜索、短窗fallback及草稿保留。根实看1250暗zh、760亮zh、1050亮en少项目、滚动末项四张实际候选合成图：有大量项目仍保有可见会话标题与创建操作，少列表不占空白，滚到底无截断。不是原生VoiceOver实机验收、无实际用户App/数据库/模型或安装。
- 保留Orca/Gravitas的干净交互目标，不复制品牌或造未联通真实工具入口；新源码只改workbench和独立压力测试供全量回归。

## 2026-12-31 20:12 CST：全量回归发现并修正异网关闭事件观察竞态

- 固定444981a独立全量首次 exit1，Node477 total/470 PASS/1 FAIL/6 SKIP（3已知+3新真实CLI opt-in），Flutter/原生未执行。唯一FAIL `wan_passthrough_process.test.mjs` single-port的 `controls===0` 后立即断言客户端 `silent.socket.destroyed`，未等独立进程前端TCP转发与本端TLS close事件。原始专项隔离4/4通过；分析明确中继同步map删除与IPC返回可能早于本端网络关闭，尚无实际泄漏证据。
- 仅测试修正 `untilSilentClosed`：先注册实际close监听，单调2s共享原绝对期限内同时等真实close/destroyed、relay controls/pending/active清零，单入口还需frontClients=0，严守不放宽heartbeat、lease或生产协议；超时fail，清理timer/listener。专责两轮4/4、并发11/11，根独立四个WAN测试并发11/11 exit0（10.88s），不隐瞒首次全量失败。下一固定全量正在复验新的导航/工具与修正后的旧WAN断网门；不视合成通过为真实公网/手机验收。

## 2026-12-31 20:15 CST：所有者选择MIT并完善GitHub展示

- 20:12 CST 所有者明确批准由主负责人在实际产品验收就绪时直接发布安装包，并要求GitHub资料整理。根实际更新公开 Vguobing/Axis 简介中英双语及10个相关技术topic，回读已核验；真实正式官网未上线，homepage 留空。旧v0.0.0001开发预览仍无安装包资产。现阶段0129双端实编译、官方Node受控实测，但正式Mac自包含封包/签名、AX/干净装机升级回滚、iOS签名真机等未验，故不上传不合格包。
- 20:15 CST 所有者明确同意 [MIT](https://opensource.org/license/mit)，Copyright (c) 2026 Vguobing，仅自有代码与自有工程文档；第三方/品牌/外部资料/权重各自权利单列。根标准LICENSE本地新增，README 公共首页重写，真实开发状态/架构/试用限制/手册/许可清楚，第三方Orca许可保持原文。保留正式SBOM/素材、隐私、协议、供应商及签名发包待验。用户同意许可发布，其他当前本地新增源码仍需明确公开同步范围，暂无新push。

## 2026-12-31 20:16 CST：导航和Git候选集成全量复验通过

- 固定 `7989d44f98c80befa8f0b8370715137d331e57ce` 完整独立 `verify.sh` exit0：Node477 total/471 PASS/0 FAIL/6 SKIP（3已知、3本机固定Apple Git真实专项仅显式opt-in，专责和根实际5/5已过）；Flutter418 PASS/analyze0；40个原生专项PASS。合计889普通PASS；原有WAN观察竞态修正后全量通过，新导航压力测试进入正常回归。随后README/标准MIT及手册变更仅文档，根已核路径与标准文本。实际安装0128，开发0129固定编译和正式权限/手机/签名仍分别验收，未发布安装包。

## 2026-12-31 20:25 CST：真实只读发行预检，三个实际包均硬拒发布

- 新 `scripts/audit-release-artifact.py` / `tests/audit-release-artifact.test.py`。明确选定规范绝对 .app、platform/期待version-build/source/channel/team（未提供团队则拒），只读固定 plist/Mach-O headers/embedded helper+Node与实际源闭包、签名、原MIT/Node完整许可及第三方notice/SBOM存在性；拒旧 developer path keys、危险树/link/重复字段/不符最低OS或架构/非系统Node依赖；Apple固定codesign bounded capture、无路径/敏感输出，不读取用户运行数据、钥匙串、设备清单或密钥。鉴于正式可信生产resolver、完整来源/合规、真正签名公证、安装升级回滚/iOS provisioning与TestFlight证据未接通，始终明确 `ready:false`，预检不能成为发行授权。
- 专责及根独立合成10/10 PASS。根实对已有三个固定包以期待0129/preview作预检：df120 Mac 13个阻断码（adhoc、无Team/host、macOS12低于便携13.5、许可/notices/正式来源等），df120 iOS 11个（unsigned、无profile/Team/真机签名、许可等），实装旧0128 27个（额外版本/来源、legacy path、host/Node/manifest等）。全部exit1且不会启动/安装/发布。数量是预检代码，不是27个独立用户Bug。
- 用户已允许达标直接发安装包，此时三个实际候选都不达门。许可证选择与源码README另行公开同步（此前明确范围待用户确认），不代替最终包合规；将新10项纯fixture纳入正常回归。

## 2026-12-31 20:31 CST：便携主机共享签名解析器正式信任默认拒绝

- 固定43884c2 完整独立 `verify.sh` exit0：Node471 PASS/6已知或显式opt-in SKIP/0 FAIL，Flutter418 PASS/analyze0，40原生专项，新增正式发行预检Python10/10；普通Node+Dart 889 PASS、独立Python10 PASS。实际已验证可用的仍为独立候选，正式发布不由这些数字决定。
- 新 `AxisPortableHostResolver.swift` 共享源代码，保留旧GUI12调试路径；production factory第一步固定releaseTrust=nil拒绝（不读包、home、用户runtime或路径），不允许callerTeam/key/path/flag或外置PATH fallback。未来配置须真实Apple Team/publisher固定公钥，再验arm64/macOS13.5、canonical parent/helper、Apple strict+nested trusted seal+exactIDs、detached Ed25519 manifest/最终签名Node24.24.0 SHA+length、21模块canonical closure、fixed路径/无链接与前后身份、父子版本/source/channel/minOS一致；真实UID home仅计算私有runtime后缀，绝不读取token/DB、建立或迁移。
- 专责及根独立正常类型检查和17项合成拒绝+有效签名闭包通过，旧portable-config专项亦pass；test宏不能产生产授权，真正签名/Team、公钥、最终签后来源/OS sandbox/启动/迁移/actual package audit还未接。解析返回URL不是对同UID恶意并发替换的OS隔离保证；实际launcher须紧贴验证、不能降级。此切片明确不接真实GUI/helper（旧包不变）；新增专项纳入全量。

## 2026-12-31 20:35 CST：26次公开同步、MIT正式识别及最新全量验证

- 20:34 所有者明确同意此前展示的26次源码/测试/文档提交 `f197756c4bf67bf0fe4ca4b90f4c37c963f9e942` → `2b323273f6e914105853fb2517209e61cf3a6c42`。完整历史新增敏感模式/本机路径/生成文件匹配0，diff check过，非强推精确目标、独立ls-remote确认公开 main `2b323273f6e914105853fb2517209e61cf3a6c42`，GitHub repo view实际识别 MIT License。新版README、根LICENSE及手册已到位，不含后续本地提交/私有草稿/安装包/模型。
- 固定 cfb3ba7 独立全量 `verify.sh` exit0，Node471 PASS/6已知或显式手动SKIP，Flutter418 PASS/analyze0，Python10 PASS，41项原生专项通过；其中新增便携resolver17拒绝证据与生产hard closed正常。合计899普通（889 Node+Dart＋10 Python）；当前实装0128、开发0129，公开仅源码。
- 另隐私/使用协议内部草稿保存在项目Git忽略目录，仅供未来真实数据流、运营主体与专业法律审核；不发到公开仓库/商店、不签署任何协议。当前owner条件性正式发包授权在案，但实际3包预检拒发，真实Apple Team/publisher信任、native GUI/helper接线、正式自包含签名/迁移/AX/手机/账号仍需逐门。

## 2026-12-31 20:40 CST：便携正式运行目录只读分类、不可自动接管旧库

- 独立 `AxisPortableRuntimeGuard.swift` 首先调用真实 `AxisPortableHostResolver.openProduction()`（当前固定trust=nil，在访问任何真实home/runtime之前拒绝）；只返回安全状态，不接caller path/uid/flag，不创建/修改/读取现有用户runtime任何内容。未来已验签后，仅固定真实uid home+Library/Application Support/com.axis.local.hostHelper/runtime，祖先owner/no symlink/同设备、0700 app parent/runtime、0600 canonical marker及dev/ino/owner/app/helper绑定；仅查元数据token/DB/lock成对存在、明确allowlist、remote子目录、已有精确命名备份。迁移必须另做，不依目录名猜测。
- 分为 `newInstallationConsentRequired`（新且未建）、`unknownExisting`、`preparedNeedsRecovery`、`unsafeExisting`、`boundMetadataOnly`；无任何授权使用、自动恢复、变更或重发。marker不是安全边界，同UID并发/同目录替换仍需后续真实 Node 在现有唯一 `.host-lock.sqlite`/HMAC 下复核精确token derived runtimeId/journalId/schema/目标身份，拒旧库/未知绑定或新库未明确owner同意，prepared落半不自动重试。
- 专责及根独立严格正常Swift typecheck与28/28自建私有fixture测试PASS、每个fixture清理确认；异常目录、权限、link、marker重放/duplicate/格式、缺配对文件、remote不全拒绝。未读用户token/DB、未打开生产/启动服务/签名、未修改现有安装。新增独立原生专项，下一步只在真实已签名authority、明确创建独立新库并同锁验证后才接正式主机。

## 2026-12-31 20:47 CST：真实官方便携Node与同锁只读数据库身份门复验通过

- 固定bf8240592d26c139fe97f34ded5598e2e11488da 独立完整verify exit0，Node471 PASS/6明示skip/0 FAIL、Flutter418 PASS/analyze0、Python10及42原生专项通过（含28 guard fixture）。
- 新 `portable_runtime_admission.mjs` 与 `lifecycle.mjs` additive真实 `BEGIN EXCLUSIVE` lock WeakMap witness：核当前canonical root/lock dev+ino、active `db.isTransaction`、release同步失效，不新建平行的锁/改变旧生命周期。native attestation absent生产无参数硬拒，scope/lease仅内部合成fixture。prepared仅显式一次opaque synthetic lease+本次真实锁、库空（不初始化/写token/DB或重派）；bound核canonical marker与UID/dev/ino、token nofollow canonical base64url32字节和原runtimeIdentity HMAC、同锁实际 SQLite readOnly URI immutable/query_only、v2/v3固定schema fingerprint+真实journalId+quick_check，任意WAL/SHM/journal先recovery-required不打开/删除，不迁移旧0/1/缺项/未知。真正用户授权+签名native同行前不能把fixture打进生产闭包。
- 专责Node26 6/6新专项+23旧合计29/29 pass，根独立admission及host-lifecycle 12/12 pass；真实官方24.24.0 ARM64签名副本、固定源+3精确修改、全新HOME/TMP实际SQLite3.54.1，8/8（6admission、2真实生命周期）exit0，同两版schema指纹，immutable无sidecar/DB与token/marker SHA不变，跨进程锁/SIGKILL及已有host stop实测；清理仅自有fixture，无进程、原件0400和hash不变、副本恢复0400。不是实际生产用户DB或最终签名包验收。
- 生产仍须 signed native resolver/peer与明确新库owner consent，现有唯一Node锁内再核真实身份/版本后才可初始化/启动；避免拷贝旧库、自动恢复未知、同UID外部writer欺骗，正式库大小/完整性检查资源边界需依实际设计补足。新模块未接server/manager/正式包装，无真实账户/推理/手机。

## 2026-12-31 20:53 CST：首条真实现代 MCP stdio 只读工具发现

- 固定672d87a 全量独立verify exit0：Node483总计477 PASS/6明示SKIP/0FAIL，Flutter418 PASS/analyze0，Python10 PASS、42原生专项PASS，895 Node+Dart +10 Python普通PASS。
- 核查官方 [MCP 2026-07-28 changelog](https://modelcontextprotocol.io/specification/2026-07-28/changelog)／[Basic protocol](https://modelcontextprotocol.io/specification/2026-07-28/basic)／[Tools](https://modelcontextprotocol.io/specification/2026-07-28/server/tools)：新版现代协议用 `server/discover`、每请求 `_meta` version/capabilities，旧2025-11-25握手不自动降级。新 `mcp_discovery_candidate.mjs` 固定当前本机开发Node及libnode实际摘要（非正式portable签名/完整OS依赖验证）、固定合成源码、0700临时owner cwd、0600module、空env/shell=false、不接user command/path/credentials/network/模型/用户服务器。一次owner scope/TTL，真实 stdio discovery+两页tools/list（空cursor合法），固定安全名称/execute:false；不返回description/instructions/raw结果、不启 tools/call 或授予工具执行权、不缓存。
- 专责与根各默认离线2PASS/3明确真实opt-in skip；实际 `AXIS_RUN_REAL_MCP_FIXTURE=1 node --test tests/mcp_discovery_candidate.test.mjs` 5/5 PASS，根exit0约10.75s。18种枚举故障、重复键/ID/name/cursor、版本/能力扩张/server发起roots/sampling/elicitation/tools/call、恶意schema、超限/partial/timeout、撤销前/执行中均拒、无重发；真实child close与私有文件清理确认，未知退出不强行清理。
- 仅真实进程验证合成server的目录发现，不是泛用MCP客户端/生产权限/连接器或现有用户MCP；下一关可信owner注册实际服务器及独立审批/OS sandbox/受信scope、适配旧协议显式路由。

## 2026-12-31 20:55 CST：设置新增清晰「关于与更新」独立入口

- UI专责固定672d87a独立实际合成6尺寸前图，确认旧Help第三组遮住版本更新、1050首屏无版本，560窄窗只露下边。新增真实独立导航『关于与更新 / About & updates』，原已安装版本/构建/渠道、检查按钮/可信更新结果状态原封实际逻辑迁移，Help保留能力边界/连接恢复与真实跳转。常规桌面一键直接可见，手机4项可达、窄短/大字单排有界滚动且tooltip/Tab/Enter，普通窄窗两排；不变更真实更新验证、签名或网络，不新增虚假下载/自动更新。
- 专责原设置/新合成专项32/32，新增4项大字/短窗/手机键盘/五种状态/重复检查/导航晚返回；四Dart文件analyze0。根实看1250暗zh、560暗zh、320暗en真实合成图，入口与按钮清楚直达。截图版本0128为合成fixture示例，未安装新版。原生QA探针仅两处导航从guide迁移about，未启动原生App，不宣称AX或实际更新渠道验收。
- 准确可见已有版本/可信状态，不把源码/候选当作已安装版本。此次只偏好界面/相关测试，不自动发布或连接外部服务。

## 2026-12-31 21:00 CST：MCP目录与独立更新页固定全量通过

- 固定 edc9aa1 完整独立 `verify.sh` exit0，Node488总计/479 PASS/9明示SKIP/0 FAIL（历史3+本机真实Git opt-in3+MCP opt-in3，后两组专责与根各实际5/5）；Flutter423 PASS/analyze0，Python10 PASS，42原生专项。合计912普通PASS（902 Node+Dart +10 Python）。版本页真实安全检查逻辑与MCP目录安全边界均纳入回归；关于与更新的合成截图已给用户查看并说明未安装。正式AX、账户、手机、包签名与安装验收仍独立未过。

## 2026-12-31 21:04 CST：包含最新导航与About页的双端实编译

- 固定 `2e18c71ed35d929c79939fea83d79f38572a6578`（edc9aa1全量PASS后的文档提交）独立Git archive，来源SHA `d4b86b6878f011e051af051ea0d3a8107808cee6eadc3dd6f0a3adfce4a6bda4`，离线pubget及锁哈希核对，先macOS Release再iOS --no-codesign Release均实际exit0。根独立再读真实产物plist、lipo及codesign状态：两者0.0.129/129、exact revision、local-development、com.axis.local.axisClient；Mac48.8MB universal x86_64/arm64/minOS12.0/ad-hoc strict/deep0，无嵌入host；iOS18.6MB arm64/minOS15.0/iPhoneOS/unsigned/no embedded mobile provisioning。
- 专责actual bundle内容清单摘要（相对path/type/mode/普通文件长度与SHA256或内部link目标，非发布包archive hash）：Mac55 entries/48,840,978 bytes SHA `00aff92015a80dddf36bec8bcbe5c8345e5a2d84ace821f802d35086646504cc`，iOS73 entries/18,593,088 B SHA `011429755701e7ce07e507b2ec6f38e5fbec1345c9b5415cbbfaee9f3233523b`。源码及私有构建日志留Git外。
- 新发行预检根独立实际二包按期望preview均 `ready:false`（Mac13、iOS11阻断码），因为正式签名/完整可移植主机/最终许可notice/SBOM/AX/真实安装及真机未验；不发布安装包、不覆盖本机0128、不启动实际应用或连接iPhone/账号。真实源码编译可继续，不混同可安装发行。

## 2026-12-31 21:05 CST：首个真实受限 MCP→主机 Git 只读动作闭环

- 新独立 `mcp_git_status_action_candidate.mjs` 与专项测试：现代官方MCP 2026-07-28真实stdio `tools/call` 固定 `fixture.status` 无参schema，MCP child仅固定私有IPC request，主机持有既有Apple Git合成repo、同一个actor/project/session/journal及opaque owner grant，exact action/input/output digest/intent/request/expiry，先burn单次，真实Git只读状态1 staged /1 modified/1 untracked，child无Git路径/命令/密钥、无法独立遗留Git进程；host独立HMAC绑定result/intent，严格逐项核structuredContent/text与可信实测结果/receipt SHA，一次只返回3数字。原目录discovery lane依旧 execute:false；无任意工具/用户MCP、模型、账号、网络或正式工作台授权。
- 专责及根默认2离线PASS/4明确手动opt-in SKIP；实际 `AXIS_RUN_REAL_MCP_GIT_FIXTURE=1 node --test tests/mcp_git_status_action_candidate.test.mjs` 双6/6 PASS，根exit0约14.44秒。错tool/scope/id/schema/extra path/server发起请求/丢burn前皆not_dispatched/0 Git；burn后丢响应、伪造数值/文本/收据/额外字段、重复IPC/超限/异常、active revoke未知一律不再跑/不返回成功，证实唯一执行及真实host子进程关闭、私有fixture清理。开发Node/ad-hoc依赖及同UID/OS sandbox仍未证，不能作为用户项目权限。
- 这是第一条实际MCP工具动作闭环，但仅本模块自建合成项目，无模型调用，正式工具列表仍不能假称可执行。下一步 owner授权实际项目与受信native目录/OS沙盒、持久业务回执及风险审批接入，不能直接把 fixture 态当产品生产权限。

## 2026-12-31 21:10 CST：最新固定源码全量复验与收工交接

- 固定 `954850ccc8fad8a2318e498cdf0f242ca30f4285` 实际 `scripts/verify.sh` exit 0：Node 494 总计、481 PASS、13 明示 SKIP、0 FAIL；Flutter 423 PASS、analyze 0；Python 10 PASS；42 原生专项全部执行通过。普通测试合计914 PASS。13项跳过为历史3项及真实Git/MCP目录/动作独立opt-in共10项，后三组实际根复验分别5/5、5/5、6/6。
- 实装仍0128，已实际编译的0129候选版本对应2e18c71；本次954850c增加受限MCP工具动作，尚非签名/安装或正式用户工作台验收。公开main仍2b32327，后续提交暂存本地。
- 下一关优先受信原生签名与实体端到端联调：正式Mac主机/运行时闭环、AX验收、真实账户安全登录、手机明日连接、可移植签名包及升级回滚。不要为了增加测试数而重复已通过的fixture，不发布未通过发行门的包。所有者协作集中、只在具体安全入口就绪后提出。

## 2026-12-31 22:24 CST：研发经验产品化需求与上下文交接规划

- 用户提出完整交付 Axis 后提炼研发 Skill / 研发 Agent / 可选择的内置研发工作流与产品原生用户助手，尤其担心不同 Agent 上下文断层。新文档 [研发经验产品化与跨 Agent 交接](docs/ENGINEERING-KNOWLEDGE-PRODUCTIZATION.md) 记录目标、六项自我质询、证据记录模板、候选案例索引、先本产品完成后再独立新项目盲测的阶段门。HANDOFF 与 WORKING-MANUAL 增加直达入口，原验收事实、当前任务优先级和授权不变。这里只新增文档，没有实现或宣称完成研发工厂、没有新增产品运行时，也没有安装或发布。

## 2027-01-01 15:29 CST：Mac 0130 实际交付及下一候选

- 用户亲自用独立假数据普通工作台输入完整中英测试句，真实临时SQLite新用户1、系统固定回执1、request1、正文SHA完全匹配、模型0；此前自动化AX/像素分叉不是已证应用丢字。真窗/设置分组/双⌘Q正常退出也实际证明；完整AX/VoiceOver未全面验收。
- 根本机版本、strict/deep与旧/新父子摘要、运行进程为0、8788空闲两次核对；保留0128原包、原位替换并验证0130/build130及067e11c签名，实际安装已完成，未打开用户App或运行库。iPhone0129仍不变，未发正式包。下一候选0131。
- 最新后续源码：设置搜索 e367b73、如实模型状态6bd28c6、可信原生本机对话合同 a8d5dcc、隔离V2消息原子与一次性防重复73212f6；详 [全局路线](docs/PROJECT-STATUS.md) 与 [工作日志](docs/work-log/2027-01-01.md)。

## 2027-01-01 15:57 CST：Mac 0131 实际交付

- 用户批准独立0131真实UI QA；精确固定eeaa59b三项真实窗口全部通过：未知模型导航、设置搜索定位不改值、审批跨窄宽连续，关闭不复活。无审批执行、消息、请求或模型调用。双⌘Q自然exit0；真实Pinyin未提交候选+Shift+Enter NOT RUN，不借粘贴或AX代替。
- 总计456项全量、static 0及12专项；根双重idle/端口、父/Host签名及精确摘要验证，保留原0130完整备份后安全原位更新0131，并复核实装版本、签名、未自动启动。iPhone0129不变；下一候选0132。实际模型系统级合成通信已通过，真实推理源继续实现，尚无真实模型接入。
