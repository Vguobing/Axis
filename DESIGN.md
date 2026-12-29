# 天枢 Axis · 产品体验规范

版本 0.2（2026-12-29，M2.2）。用户确认的方向：像成熟的开发工具一样自然、可视、灵活；借鉴 Orca 与系统习惯，不照搬品牌和功能，不为了技术结构牺牲人的操作。本规范的具体颜色、间距和布局由本轮团队提出并落地，仍接受用户试用反馈。以代表性工作台的真实代码为准，不随页面随意重造。

## 本质与对象

人来这里不是为了看服务器状态，而是为了找到一个项目，知道正在发生什么，继续沟通，处理需要自己的决定。一次任务只做一件主要事情。主机是事实来源，界面是它的观察与操作窗口。

| 语义区域 | 主任务 | 不放什么 |
|---|---|---|
| 左侧项目/会话 | 搜索、定位、切换、创建 | 系统调试日志、冗余指标 |
| 中间会话 | 阅读进展、发送、复制、检查结果 | 一堆重复卡片和状态 Chip |
| 右侧详情/审批 | 待决定、结果及证据；可收起 | 无关任务、假造终端或文件 |
| 全局标题/设置 | App 身份、外观、快捷键；连接状态 | 技术实验的 A/B 作为默认入口 |
| 手机 | 项目 → 会话 → 审批，一手可达 | 挤缩三栏、悬浮操作遮住键盘 |

## 样板与设计令牌

样板：`apps/axis_client/lib/workbench.dart`；共享主题唯一源 `lib/axis_theme.dart`；设置 `lib/preferences.dart`；图标 `品牌/第一轮原稿.png` AX-01 星轨。图标资源由 `scripts/generate-app-icons.swift` 生成，不直接分散重画。

- 主色为星轨蓝（深色 #91C9F0 / 浅色 #2369A5），用于主动作、选择和焦点。保留品牌深蓝，工作面使用石墨中性色，不将所有区域刷成蓝色。
- 深色：surface #17191D、low #1B1E23、container #202329、边线 #353B44、文字 #E9ECF0、次文字 #AEB6C1；对应浅色表面和文字由同一主题语义定义。错误单独使用 error；待审批数量暖色（深色 #493B24 / #F0C995）表示需要注意，不冒充执行结果。成功/待审批/失败/未知用文字+图标，不用颜色作为唯一信号。
- 正文 14（行高约 1.45），主标题 20，区标题 15，次说明 12。系统字体与中文 fallback；不强制外部字体、不缩小文本补布局。
- 间距以 4/8/12/16/24 为主要节奏；平面工作台优先轻隔线而非卡片套卡片，输入区/对话框适量圆角（8–15）。桌面可紧凑；移动端控件保持足够触达面积，滚动独立且不遮挡主操作。
- 1050+ 三栏，720–1049 左栏+可切换中心/审批，<720 单栏底部导航；宽屏左右面板可独立收展。不要为每个尺寸复制一份业务逻辑。
- 消息正文优先；助手连续阅读，用户轻量气泡，系统事件单独标注。默认从上阅读，跟随新消息时不强拉正在阅读历史的人。消息复制只复制实际显示内容；暂不重引入旧 Flutter Mac 崩溃路径 SelectableText。
- 对话框聚焦、可取消、关闭后保留当前聊天与草稿。审批必须有明确范围与确认。高风险不可绑定快捷批准，批准不是默认自动选择，拒绝同等易达；无支持的操作不放装饰性按钮。
- 设置支持深色/浅色/跟随系统与中英界面；目前仅本次打开有效，后续持久化非敏感偏好。设备身份、令牌与安全策略另行管理，不能混入普通偏好。

## 平台习惯

| 操作 | Mac | Windows/Linux 目标 | 当前 |
|---|---|---|---|
| 复制／粘贴／剪切／全选／撤销 | ⌘C/V/X/A/Z、⌘⇧Z | Ctrl+C/V/X/A/Z 等平台约定 | Native Edit 菜单和 Flutter 编辑控件，不接管焦点动作；真实物理键盘复核待做 |
| 退出客户端 | ⌘Q | Alt+F4 等原生约定 | 原生菜单已有，不能代替停止后台任务 |
| 设置 | ⌘, | Ctrl+, | Mac 原生 Settings 菜单 + Flutter fallback + 显式入口；非 Mac 实际平台需验证 |
| 搜索项目与会话 | ⌘F | Ctrl+F（目标） | 本轮 Mac 工作台搜索可聚焦并筛选 |
| 发送消息 | ⌘Enter（仅输入框有焦点） | Ctrl+Enter（目标） | 组件测试验证只发一次；Enter 普通输入不得误发 |
| 终端中断 | Ctrl+C（仅终端上下文） | Ctrl+C | 尚无终端，不实现假终端、不全局拦截 |
| 关闭弹窗 | Esc | Esc | 原生/Flutter 标准，未来逐一验收 |

标准菜单优先，设置常规使用 App 菜单或 ⌘,；当前界面保留显式入口以便新手发现，后续产品壳可精简。上下文菜单、焦点、键盘 Tab、屏幕阅读器及输入法必须随每个新模块验收；不因美观关闭无障碍。

## 交互状态、边缘情况与验收

- 已连接/最新同步、离线/未知、后台静默同步、主动请求中是不同状态；正常后台读不应锁操作。旧响应不得覆盖新会话。没有主机凭据时清楚提示连接而非空白仪表盘。
- 发送结果未知保留消息与原请求键，不自动重复；主机确定拒绝（401/400/409/上限）与未知传输错误需要在 M2.3 进一步分离，并给用户保留草稿、重连、查询结果的真实恢复路径。
- 左栏搜索无结果明确给清除入口；空会话引导创建；审批空态说明，而不是假数据；待审批计数在侧栏关闭时仍可见。审批历史与当前上下文不可混用。
- 中/英文、390px 手机及键盘占 420px、桌面窄/宽屏、长标题、长消息、折叠、慢同步、未知/撤销、真实 Mac 与模拟器各验。使用真实引擎、真实账号或物理手机必须单独验，不用模拟成功替代。
- 只有通过实际图、可用性和状态断言后才允许把样板推广；测试失败记录证据和阻塞。禁止为了通过截图关闭安全门或删除异常状态。
- 后续把重复出现的导航行、消息行、状态条和审批卡抽成相同语义共享组件，只有出现真实第二处复用时才抽；保持主题/业务/运输分离。

## 标杆与一手来源

- 本地只读参考 `工具试用/orca`（提交 392dfc48）README 自带 `docs/assets/readme-hero.jpg`、`docs/assets/readme-features/chat-or-terminal.poster.jpg`、`docs/site/public/docs/ways-to-run-local-sidebar.png`。从图中借鉴面板连续感、左侧紧凑导航、聊天为主、右侧上下文与可折叠设计；**没有使用其代码/品牌素材，也没有伪造 Git diff/终端/Bots 或模型额度**。在线来源：[Orca 源码](https://github.com/stablyai/orca)。
- [Apple HIG Keyboards](https://developer.apple.com/design/human-interface-guidelines/keyboards/)；[Settings](https://developer.apple.com/design/human-interface-guidelines/settings)；[Edit menus](https://developer.apple.com/design/human-interface-guidelines/edit-menus)；[Focus and selection](https://developer.apple.com/design/human-interface-guidelines/focus-and-selection/)；[Apple Mac 键盘快捷键](https://support.apple.com/guide/mac-help/keyboard-shortcuts-mchlgtd_kbd01/mac)。原生语义、焦点和习惯优先。
- Microsoft VS Code 官方参考：[工作区布局](https://code.visualstudio.com/docs/configure/custom-layout)、[User interface](https://code.visualstudio.com/docs/editing/getting-started/userinterface)、[键盘绑定](https://code.visualstudio.com/docs/configure/keybindings)、[设置](https://code.visualstudio.com/docs/configure/settings)。借鉴可隐藏边栏、保持主要编辑/会话空间、上下文敏感快捷键；后续再做布局偏好保存及按需命令面板，不提前显示无真实功能的按钮。
