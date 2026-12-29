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
4. 实际已安装 App：用户主动选择本机令牌文件，再选择明确可见的「选择并记住文件」，建立连接；核对工作台保存授权提示。正常 Cmd+Q 退出 GUI，重新点击 Dock 并点连接，无需重输时验证书签生效；失效时回到明确选择。不得从用户库读取凭据或强制停止主机。旧库采用一致备份的 additive schema。此实际用户环节待用户亲自验收。
5. 发布：全部所需门通过后才允许 v0.0.0002；项目负责人授权对外上传，审查差异及版本映射。

## M2.4 柔性工作区验收
- 桌面左右分割器可拖拽、双击恢复，键盘可调且鼠标提示明确；左右宽度限制和中央最低空间，缩小窗口不能覆盖保存的宽度，放大恢复；左右独立开关。
- 专注模式退出后原面板和宽度不变，待审批入口可见且无快速隐式批准；恢复默认明确操作。
- 设置和布局不会改安全状态、未确认请求 key、主机或内容；普通草稿和历史滚动偏移在拖拽/折叠/尺寸变动中保持，不自动跳底；变宽长文本语义锚点尚待完善。真实新消息才按原规则跟随。
- 非敏感布局偏好存储异常、缺值、迟到加载、坏数据默认可用，不能自动读取其他应用数据；重开同 app 恢复。Mac实际渲染使用合成数据，不截图用户实际工作。
