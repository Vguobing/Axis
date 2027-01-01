# 天枢 Axis

**本地优先的个人 AI 工作台** · Local-first personal AI workbench

把项目、会话、模型、工具和审批放在统一的工作空间里。Mac 与手机协同，个人主机保有同一份权威记录，不让跨设备断线、重试或 AI 自动执行造成重复操作。

> **开发预览 · Development preview.** 当前源码开发候选为 `v0.0.0130`；实际个人测试安装仍为 Mac 0128、iPhone 0129，尚未作为正式安装包发布。历史公开 [v0.0.0001](https://github.com/Vguobing/Axis/releases/tag/v0.0.0001) 为早期预览、无安装包资源。不要将开发候选当作已经具备全部模型、远程或工具能力的稳定产品。

## 为什么做天枢

- **统一工作空间**：管理项目和会话，可调节窗口与布局，支持中文/English、深浅色与熟悉的快捷键。
- **先保留控制权**：主机是权威记录源，危险操作必须明确绑定并审批；结果未知时读取原回执，不盲目重复执行。
- **模型及工具透明**：优先本机可验证模型，外部模型账户由用户自己授权；未验证的模型、额度和能力不会假称可用。
- **多设备目标**：在手机上查看同一工作进度、历史及审批；异网安全中继是开发目标，不依赖 Mac 对公网开放入站端口。
- **可接手、可维护**：完整工程手册、设计规范、变更与测试记录均在仓库中，不依赖某个 AI 的聊天窗口。

## 当前开发状态

| 板块 | 已有真实或明确隔离证据 | 尚未开放或仍须验收 |
| --- | --- | --- |
| 桌面工作台 | 项目/会话/审批、双语主题、快捷键、可变布局；普通候选 UI 真实本机多轮数据路径及独立持久恢复 | 正式入口、原生可访问性/VoiceOver 与完整安装后体验 |
| 本机模型 | 轻量 Qwen 独立真实推理、来源/历史/丢回执恢复；固定模型登记启停；更强候选资源门 | 正式可选模型、稳定语义质量与实际安全的原生文件授权 |
| 外部账号与额度 | 官方登录协议与公开 HTTPS 信任元数据核验、合成签名与授权边界 | 本人实际登录、真正可选模型、推理与真实剩余额度 |
| 手机与异网 | 新版 iPhone 实装打开；旧版物理局域网配对、隔离真实 Swift↔Node 续期/持久主机恢复、双端候选入口 | 真实手机长期登录、工作台接线、蜂窝/不同网络、正式中继与跨网审批 |
| 项目与工具 | 项目元数据、权限设计、独立合成仓库真实 MCP stdio / 受限 Git 只读 | 真实用户目录及 ACL、MCP/CLI/连接器和多 Agent 的生产执行 |
| 分发与更新 | Mac/iOS 固定候选实际编译；官方便携 Node 原件、独立主机及暂存闭包验收 | 完整自包含正式包、开发者签名/公证、干净设备安装/更新/回滚、iOS 签名 |

详细证据、固定提交编号及未完成条件：[全局产品进度与后续版本路线](docs/PROJECT-STATUS.md) · [最新事实](CURRENT.md) · [产品验收矩阵](docs/PRODUCT-ACCEPTANCE.md) · [交付清单](docs/NEXT-DELIVERY-PLAN.md)。测试通过不等于正式发行；当前仓库可供开发者阅读与验证，普通用户暂时不要下载历史预览当正式产品使用。

## 架构一览

```text
macOS / iOS     Flutter + Dart 客户端（UI、会话、审批）
       │       本地回环 / 经验证、受限的加密传输
       ▼
本地主机       Node.js / SQLite（唯一权威记录、授权、审计、恢复）
       │       精确模型/工具身份、一次授权、只读确认及安全边界
       ▼
模型与工具     逐个接入本机模型、官方模型服务、CLI、MCP 与连接器
```

异网中继独立开发，公网服务未启用；不以云转发替代端到端的身份和数据保护。详见 [架构](docs/ARCHITECTURE.md) 与 [协议](docs/PROTOCOL.md)。

## 开发与测试（不是公开安装说明）

当前针对 macOS 与 iOS 开发。开发环境需 Node.js 24+（内置 SQLite）、与锁文件兼容的 Flutter/Dart SDK、macOS Xcode 开发工具；正式便携主机以已核验的官方 Node 24 ARM64 候选为基础，最低主机 OS 13.5，不要求最终用户自行配置 Homebrew。

```bash
git clone https://github.com/Vguobing/Axis.git
cd Axis
# 固定开发环境下的独立测试；需要缓存中已有 Flutter 依赖。
bash scripts/verify.sh
```

有授权的开发者可在阅读 [用户体验指南](docs/USER-GUIDE.md) / [工作手册](docs/WORKING-MANUAL.md) 后运行本地开发预览：一终端 `./scripts/start-host.sh`，另一终端 `./scripts/run-macos.sh`。默认为本机回环，不打开公网端口；不要将本机令牌、配对码、API Key 或 `.axis-runtime/` 上传到 GitHub。普通默认工作台的演练回执不是 AI 答案，真实模型独立 QA 只在明确授权时进行，不自动调用付费服务。

## 开发文档与贡献

| 文档 | 用途 |
| --- | --- |
| [PROJECT-STATUS](docs/PROJECT-STATUS.md) | 全局产品进度、当前实装与下一批交付目标 |
| [HANDOFF](HANDOFF.md) | 人或 Agent 接手先读：实际状态、阻塞和下一步 |
| [WORKING-MANUAL](docs/WORKING-MANUAL.md) | 工程约定、验证和交接流程 |
| [DESIGN](DESIGN.md) | 界面设计、视觉系统、交互规范 |
| [PRODUCT-RELEASE-CRITERIA](docs/PRODUCT-RELEASE-CRITERIA.md) | 完整产品及发行标准 |
| [RELEASE-PROCESS](docs/RELEASE-PROCESS.md) | 版本、发布、安全检查、迁移与回滚 |
| [PROVIDER-LOGIN-PRODUCT-PLAN](docs/PROVIDER-LOGIN-PRODUCT-PLAN.md) | 各家官方模型认证与额度路线 |
| [WAN-PUBLIC-PILOT-RUNBOOK](docs/WAN-PUBLIC-PILOT-RUNBOOK.md) | 异网访问试运行安全与运维门槛 |
| [工作日志](docs/work-log/) | 日期化的验证记录与变更 |

可通过 [Issues](https://github.com/Vguobing/Axis/issues) 提交可复现的问题。请注明源码提交、平台、预期、实际现象；不要提交个人账号、令牌、私有项目或日志中的敏感信息。形式化的支持与发行渠道以正式发布时的说明为准。

## License / 许可

Axis 自有源代码与随代码的自有工程文档按 [MIT](LICENSE) 许可，Copyright (c) 2026 Vguobing。第三方代码和相关资源继续遵循其原始许可及通知（如 Orca），详见 [THIRD_PARTY_NOTICES](THIRD_PARTY_NOTICES.md)。Axis 名称、商标、品牌图形及非自有资料不因根代码许可自动授予独立使用权。私有数据、访问凭据、第三方模型权重和外部模型服务使用权均不包含在该许可内。正式发行还需完整依赖与素材合规核验。

---

**English summary:** Axis is a local-first AI workbench for projects, conversations, human approvals and coordinated devices. This repository is a development preview: independent local model and secure protocol paths have been tested, while production model login, cross-network mobile access and signed installable packages remain under development. See [HANDOFF](HANDOFF.md) and the release criteria before testing or distributing a build.
