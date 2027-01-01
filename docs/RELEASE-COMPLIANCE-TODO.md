# Axis 发布前许可证与协议待办

状态：2026-12-30 所有者明确要求列入待办，在研发空档处理；**正式对外发行前完成，不妨碍当前安全源代码开发**。本文件是工程合规工作清单，不是法律结论或已获批准的许可。2026-12-31 20:15 CST 所有者已明确选择自有代码MIT、署名Vguobing；根LICENSE已在20:35按批准范围公开，GitHub识别MIT。第三方、素材、权重及最终分发合规仍须核验。

- [x] 所有者明确选择自有代码MIT、2026 Vguobing署名，根LICENSE与README许可范围已公开（[决策备忘](LICENSE-DECISION.md)）。公开同步、贡献者权利及实际分发资产仍需核验。
- [ ] 生成依赖/SBOM（含直接与间接依赖、Flutter/Dart/Node/Swift、native libllama/GGML/OMP、不同平台构建包），逐项固定版本、来源、实际许可 SPDX、版权和复制/分发义务。对实际复用的 Orca 代码核实 MIT 归属、Gravitas 仅借鉴体验，不复制未经授权源码/品牌；其他参考逐项核准。
- [ ] 核查模型权重/GGUF、模型来源与分发许可；用户自行下载且仅开发测试的权重不进 Git，不默认随包分发。核查字体、图标、品牌、插图、测试数据与其他资产的授权证明。
- [ ] 完整保留第三方许可/归属/NOTICE、需要随包提供的文本与源码义务；合规未确认的组件隔离或替换，不能默认为可用。必要时由专业合规人员复核。
- [ ] 核查外部模型/API/CLI、登录、订阅额度与服务条款，官方认证与授权范围、使用/收费、速率限制、不得转发私人凭据和非公开 API；对每家记录当前第一手链接、版本/日期与功能边界。
- [ ] 草拟用户使用协议、隐私政策（本地/中继、采集/保留/删除与导出、授权撤销、第三方、费用与风险说明）、外部连接与数据处理披露；结合实际产品架构确认事实、承诺与适用地区，由所有者审阅。
- [ ] 核查 Mac/iOS/后续 Windows/Linux 的签名、公证、分发条件、版本号/更新、安装包与许可证对应；正式 release/tag/upload/deployment 不由开发 push 隐式授权。
- [ ] 在正式发行矩阵 A13/A14 列出明确未解决事项、证据及负责人；检查公开 main、历史、构建产物不包含用户私有数据、凭据、无权分发文件。最终一次性审阅后确认 `LICENSE`、`THIRD_PARTY_NOTICES`、协议、声明、依赖清单及安装包均一致。

涉及正式许可选择、商业条款承诺、对外发布和运营地点/用户范围，由所有者明确决定；不擅自签署或采用协议。

## 2026-12-31 0128 发行候选的首次实包盘点

独立只读复核基于公开 main `8e998d0` 和实际旧 Dock 安装包（不是 0128 候选）：实际是 arm64 Debug、临时 ad-hoc 签名、无 TeamIdentifier；父包 0.0.1/1，旧 helper 0.1/1。包内包含 Flutter App/FlutterMacOS framework、MaterialIcons OTF、项目 axis_mark、Flutter `NOTICES.Z` 和 Orca MIT 全文。Node host 脚本显式打包 21 个模块，无 Node 二进制、GGUF 模型权重、libllama、Sparkle 或新真实聊天接收端。运行时外置 Node 路径与 runtime 路径是开发机专用绝对路径，既不可移植又不适宜公开。不要把该包上传。

| 项目 | 实际状态 | 下一步 |
|---|---|---|
| Axis 自有代码与品牌素材 | 根 LICENSE 未定；图标来源待完整文件证据 | 所有者确认许可前不声明任何开源许可，完成素材及权利清单 |
| Orca 两项窄复用 | 固定上游 revision `392dfc48ba07cee8aadec3bd084bc99389529d92`，MIT 全文存在 | 核验最终 staged 包仍保留对应 notices |
| Gravitas / PCAK / Tabula UI | 仅参考；PCAK manifest 声明 ISC、完整 notice 未确认 | 非实际分发依赖，不计入包内清单、不擅自复制 |
| Flutter/Dart、MaterialIcons、material_ui 1.14.0、crypto 3.0.8 | framework/font/notices 实包可见；锁文件确认直接依赖 | 从最终 staging 生成完整直接/间接/SDK SBOM；分离测试依赖 |
| Node >=24 | 目前无 npm 第三方依赖；外置解释器不是便携发行物 | 固定已审核可分发 runtime、来源/哈希/NOTICE，使用私有 Application Support 而非开发机路径 |
| 本机模型与推理库、Sparkle | 当前实际安装包均未随包分发 | 若后续集成，分别审核来源、版本、许可和实际归档 |

## 0128 测试安装包决策

2026-12-31 14:25 CST 所有者表示手机端已连接，并同意测试跑通后考虑发布安装包，先列入待办。本次反馈不代表新版客户端或异网已验。先生成固定源的独立测试候选，不替换现有稳定安装、不把 ad-hoc/依赖本机路径的包作为公开发行；全量测试通过也不替代真实可访问 AX 树、用户可理解的实际场景、签名及安装升级回滚验收。正式对外发行需精确包身份/渠道、可移植 runtime、最低系统版本、完整许可和开发者签名公证均核验；iOS 用签名真机/正式 TestFlight，不公开任意安装 IPA。真实模型和远程功能若尚未通过须如实标注。

## 2026-12-31 19:14：账户登录与根许可证联动

官方供应商范围与额度的第一手核对见 [PROVIDER-LOGIN-PRODUCT-PLAN](PROVIDER-LOGIN-PRODUCT-PLAN.md)。尤其 OpenAI 官方开源本地授权路线必须在真实对外提供前核查许可证、适用条件与所需签名/loopback/Keychain，不能用公开仓或私有CLI凭据绕过。此刻仅文档与纯协议开发，不自动采用根许可证或签署供应商条款。


20:15 所有者明确同意在专业工程验收通过时直接公开安装包，并要求完善GitHub项目信息。公开仓库中英简介与10个技术主题已填写；正式官网未上线故 homepage 留空，旧开发预览 v0.0.0001 无安装包资产。当前0129双端候选/官方Node实证仍缺正式可移植封包/签名、AX验收、干净设备安装更新回滚及iOS签名，不公开上传现有候选。MIT已选、其他协议/SBOM按实际产品继续。

20:34 已在本地Git忽略的 `.axis-private/PRIVACY-TERMS-DRAFT.md` 准备隐私说明/使用条款内部草案（未生效、未获法律审核、不得公开），按实际数据类别、模型提供商、Apple/GitHub规则及Owner八项决策整理，22个官方来源/11内部链接。未填法定主体/联系人/地区/实际计费等未知内容，不承诺未实现的跨网/删除/授权。后续由工程拿真实最终包及数据流和运营者确认后审核、公开正式版本；根MIT只覆盖代码，不是服务协议。

## 2027-01-01：可复现源码依赖清单（部分完成）

`python3 -B scripts/source-dependency-inventory.py` 使用 Python 标准库仅从固定仓内源码清单和通知文件读取，输出确定性 JSON；不读取 pub cache、绝对路径、用户数据、不联网、不安装或执行 App。当前固定快照见 [SOURCE-DEPENDENCY-INVENTORY.json](SOURCE-DEPENDENCY-INVENTORY.json)：41 条 pub 锁记录（34 hosted、7 Flutter SDK；直接运行3、直接开发3、间接35）。SDK 锁记录的 `0.0.0` 不是实际 SDK 版本；记录的 SDK 约束亦非实际版本。host `package.json` 未声明 npm 第三方依赖，仅 Node 版本约束；固定 Node 官方原件及完整许可验签证据沿用 [RELEASE-PROCESS](RELEASE-PROCESS.md)，非当前包已嵌入证明。Orca/自有 MIT 为现有仓内声明；Gravitas/PCAK/Tabula UI 仅当确有实际分发证据才进入实际包清单。

清单包含相对证据文件 SHA-256、锁定来源/版本/内容 SHA、依赖角色及未知项。所有 pub 条目的实际授权许可证与包内包含情况均明确 `unverified` / `null`。间接依赖尚不能区分仅测试与运行分发；必须在最终固定平台产物中进一步验证 SDK 实际版本、资产/原生库、实际包含组件、许可证全文、版权和分发义务，并把未确认组件隔离/替换、完成正式签名/安装验收。脚本 `release_ready:false` 恒定，不代替最终 SBOM、发行预检或法律审核。遇新的锁文件来源/字段或新增 npm 依赖先拒绝生成并扩展证据语法，不阻断日常开发流程。快照为本次固定源证据，依赖或通知文件变化后重新运行脚本并核对差异；正式发行时必须生成最新快照，不把本快照当持续自动审核。离线验证：`python3 -B tests/source-dependency-inventory.test.py`。

复审补强：根 MIT/Orca MIT 只有实际完整字节 SHA 与已知固定文本一致才声明 MIT；任何变化标记 `null` 待复审，不从标题或文件名猜许可证。清单新增 `pubspec.yaml` 摘要，并对当前有限语法直接依赖名称、主/开发角色、来源及稳定数字 caret 约束与锁记录逐项匹配；不支持的直接依赖语法/漂移拒绝生成。这不验证完整依赖图或最终包达致关系，保留 `full_graph_unverified`。

源码清单测试已纳入 `scripts/verify.sh`，并比较当前确定性生成结果和已登记 JSON；若源码版本、依赖或被记录的证据文件更新而比对不一致，先审查实际差异，再执行 `python3 -B scripts/source-dependency-inventory.py > docs/SOURCE-DEPENDENCY-INVENTORY.json`，检查 `git diff` 后提交；verify 不自动修改源码快照。`dependency_overrides`、workspace/resolution、顶层 YAML merge 或旁置本地 `pubspec_overrides.yaml` 可能改变有效依赖，现拒绝生成而非误报匹配；不读取外部 override 内容。
