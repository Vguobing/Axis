# Gravitas / PCAK 参考与复用决策（2026-12-29）

## 证据
- [官方发布仓库](https://github.com/xiaolai/gravitas-releases)：公开的是安装包、截图、文档及发布工作流；不是桌面、移动和 Go 守护进程完整源代码。用户提供的 v0.3.6/v0.3.7 发布文件及 main/tag 源码归档亦如此。
- [Legion 13 说明](https://github.com/xiaolai/gravitas-releases/blob/main/docs/LEGION_13.md)：任务内核与工作台侧栏的能力参考，非 Axis 已实现功能。
- 用户提供的 `pcak-plugin-0.3.7.zip`：SHA-256 `8e5d7c65c33dcbd41fb60fb3b0aebc231a0ab2ebf69a5e55b369b9385fbbe518`，与同目录发布校验文件一致；未独立认证发布签名。30 个 zip 条目，包含 Python、JavaScript、HTML/CSS、插件配置、测试和文档。`pcak/plugin.json` 声明版本 1.0.0、license `ISC`；README 称为开源。归档没有独立 LICENSE/COPYING/NOTICE，未找到明确的版权及许可正文。上游完整授权/归属尚待核实；暂不复制代码、资源或分发该 ZIP。
- 仅只读查看本地归档与公开文档，没有执行、安装插件或读取任何 Gravitas 用户配置。

## 可借鉴板块与推荐顺序
| 板块 | 参考能力 | Axis 决策 |
|---|---|---|
| UI | 聊天主区、可调辅助面板、原生设置、动态工作看板 | M2.5 以 Flutter 自有组件实现；自有品牌与视觉，不复制 SwiftUI、截图、资源或现有插件代码 |
| 任务内核 | SQLite 任务账本、并发资源锁、工作区隔离 | M6 规划任务生命周期与锁；单权威 Axis journal 不分裂；待核实许可证后评估适配，而不是直接另写一套主机 |
| 验证交付 | SHA 绑定验证证据、工作树与合并门 | 学习验证思路，Axis 必须记录真实命令、修订、结果、摘要；外部推送仍由当前审批授权 |
| 工作流 | DAG、有限重试、人工 gate、断点延续 | 真实单引擎闭环后再扩展；未知动作绝不自动重发，Gate 必须绑定主体/动作/摘要/修订 |
| 任务看板与 MCP | 独立 Web 侧栏、状态卡、任务详情 | 真实工作流数据后设计独立组件 API；评估可移植性、来源与隔离，不在 UI 放空壳按钮 |

## 集成门槛（未通过）
1. 核实完整 ISC 许可文本、版权归属及第三方资源（包括 UI tokens）的具体授权，保留必要声明；当前 Axis 本身公开仓库尚未选定许可证。
2. 先审核代码、接口、任意命令、资源锁、路径权限、迁移、日志隐私、网络与客户端授权。插件实现本身并不代表 Axis 的安全边界。
3. 不运行插件、第三方 AI CLI、付费服务，不接触用户正式项目或凭据。只在合成任务/临时目录进行隔离验证，得到明确授权后才进行真实适配。
4. 与 M3/M4/M5 现有纵向验收保持独立；不因可复用候选而打断手机/主机安全路线。已复用的是产品和工程思路，不是实现代码。

## 补充：可合法复用的 Tabula UI 上游
[Tabula UI 官方仓库](https://github.com/xiaolai/tabula-ui) 公开源代码与独立 MIT LICENSE；提供多主题语义 tokens、React AI 界面组件和可访问性自动检查。PCAK 的看板文档也说明使用 Tabula UI。它的 React 组件及 CSS 不能直接替换 Axis Flutter 原生控件；可参考设计 token 命名、对比度、键盘/触屏测试和未来真实 Web 侧栏组件（需要时按具体上游提交及 LICENSE 保留归属）。当前 UI 继续 Flutter 自有实现，不引入 Web 栈或依赖，只为少量界面组件迁移技术栈不划算。未下载或集成任何代码。

## 2026-12-29 M2.6 上游独立校验与 Orca 实际复用
- 官方 v0.3.7 PCAK 发布 ZIP 的 SHA-256 与本地和官方 `.sha256` 完全一致，确认是同一发布物；仍仅有 manifest ISC 声明，缺完整版权/许可 notice。内核含命令、工作树及第三方 AI CLI 执行，未来受控适配，未直接移植或运行。
- Orca 本地上游 `392dfc48ba07cee8aadec3bd084bc99389529d92`，1.4.214，根 MIT（Copyright (c) 2026 Lovecast Inc.）。实际移植 `src/shared/keybindings/text-input-shortcut-policy.ts` 中 `textInputOwnsComposition` 的组合输入优先策略到 Flutter，见根 THIRD_PARTY_NOTICES；仅复用相符规则，不移入平台依赖、字体/图标、Electron 组件或未实现功能。应用内附原始完整许可证。测试模拟输入法未完成的拼音/中文组合状态、正常发送和查找、Process/AltGraph；原生物理输入法尚待实机确认。
- 设置样式参考 Orca `src/renderer/src/components/settings/form-controls/SettingsFormControls.tsx` 的 SettingsRow、`appearance/AppearanceInterfaceSection.tsx` 与 `appearance/AppearanceLanguageSetting.tsx` 信息层级：只展示真实控件，单一左标签+右控件、说明按需，Axis 用自己的 Flutter 组件实现，不复用整个 React UI。
- 后续可逐项评估 `src/renderer/src/i18n/locales/zh.json` 的匹配术语及 `src/renderer/src/assets/main.css` 的语义令牌，保留来源/归属；不引入整套主题或整份翻译，避免未实现功能混入。`src/main/native-chat/agent-session-wire/providers/structured-agent-session-dispatch-outcome.ts` 区分 admitted/accepted/rejected/unknown，适合未来单引擎合约和合成测试；真实引擎接入前保留 Axis 主机权威、原键与不可自动重试原则。各资产单独查授权，Orca 部分独立第三方组件有不同许可证（如字体 OFL、heic-to GPL），不假定根 MIT 可覆盖所有资源。

## 2026-12-29 23:36 · 完整产品目标后的 Orca 精确复用候选
重新核对本地 Orca revision `392dfc48ba07cee8aadec3bd084bc99389529d92` 与根 MIT 许可；仅只读以下源码，不运行、不复制原代码或引用实际账号/会话。
| 上游文件（`src/main/native-chat/agent-session-wire/providers/`） | 对 Axis 的价值 | 采用条件 |
|---|---|---|
| `structured-agent-session-dispatch-outcome.ts` | 区分准入、提供商接受、拒绝、未知；运行选项要有实际证据 | M5 合约按 Axis runtime/journal、原键、动作摘要及真实适配证据设计；unknown 无自动重发 |
| `structured-agent-session-adapter.ts` | 主机是 journal/worker lease 权威，适配器不猜测结果；实际启动账户与选项需要证据 | M4 已有隔离合成只读契约，真实引擎前先实现经过授权的范围绑定，不复制整套依赖图 |
| `structured-agent-session-adapter-account.ts` | 账户变化、读取能力以及与执行会话绑定的分、合控制边界 | M6 先确定实际引擎能力，明确单次用户授权和本地凭据存储；不以账户显示名代替身份证据 |
| `structured-agent-session-adapter-stop.ts` | 取消、停止、退出和未能证实退出是不同状态；只针对捕获的真实会话/任务 | M5/M6 只停止 Axis 已验证持有的工作负载，命令准入/任务结束分开、取消与审批竞争独立回归 |

本轮仅评审候选，未将以上原代码纳入 Axis，现有第三方许可声明不需新增移植条目。实际复用时再查相关文件独立许可证、依赖版权、平台差异与安全范围，保留精确归属。
