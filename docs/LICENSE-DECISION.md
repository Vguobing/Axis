# Axis 根许可证决策备忘（所有者已选择 MIT）

2026-12-31 20:15 CST，所有者确认采用 MIT，版权署名 Vguobing（2026）。20:35 按所有者批准范围已同步公开根 LICENSE，GitHub识别MIT；其下保留历史决策记录，不代表法律意见。当前公开仓源代码不等于已授予开源再利用权；已明示 Orca MIT 第三方归属，其他来源与分发文件仍受各自条款约束。参见 [发布合规清单](RELEASE-COMPLIANCE-TODO.md)、[第三方声明](../THIRD_PARTY_NOTICES.md)。

## 推荐

若天枢接下来的目标仍是公开可使用的开源软件、方便其他工程师/Agent 维护、允许合法商业二次开发和贡献，我建议自有代码采用 **MIT**。它简洁、易理解、与已经窄范围复用的 MIT 组件的归属管理相协调。采用 MIT 不保证任何供应商的合作资格；OpenAI 的官方开源本地账户授权路线仍须满足其具体条款。公开开放源码不必等于免费运营服务、免费模型调用，品牌、权重、账户授权也不是自动一并授予。

| 路线 | 适用情况与代价 |
|---|---|
| MIT（建议） | 允许广泛使用、修改与再分发，通常需要随分发保留版权和许可通知；没有强制第三方公开自己的独立修改。 |
| Apache-2.0 | 同为宽松开源路线，额外明示贡献中的特定专利许可、再分发通知及专利终止条件；文件和遵从义务相对更详细。 |
| 暂不选 | 默认版权限制保留，公开只表示可浏览及 GitHub 允许的 fork；不能把它当正式开源许可或向用户承诺再分发权。 |
| 需要强 copyleft 或商业限制 | 先澄清是否要求衍生修改开源、保护独立品牌、或限制特定商业模式；若限制使用领域/商业使用，并不当然属于标准开源许可。另行专业复核，不临时编造混合许可。 |

一次性由所有者明确：

1. 自有源码是否希望允许再分发、修改、商业使用；版权权利主体/年份怎样准确署名。
2. 是否将模型权重、品牌图形、课程材料或外部资源排除于根代码许可之外（本项目当前不分发用户下载模型及课程文件；核实项目自有资产和引用的来源）。不得擅自许可未经授权的第三方内容。
3. 选择根 LICENSE 后保留现有所有第三方须附许可/NOTICE；在 README 明确许可适用范围，并同步构建产物 SBOM、隐私政策、用户协议。项目尚有供应商账户、第三方费率/额度、签名公证等独立发布门。

官方一手资料：
- [GitHub：仓库许可证](https://docs.github.com/en/repositories/managing-your-repositorys-settings-and-features/customizing-your-repository/licensing-a-repository)
- [OSI：MIT License](https://opensource.org/license/mit)
- [Apache Software Foundation：Apache-2.0](https://www.apache.org/licenses/LICENSE-2.0)
- [OpenAI：Sign in with ChatGPT Quickstart](https://developers.openai.com/siwc/quickstart)（开源/本地客户端适用须核验，商务合作另有门槛）


## 2026-12-31 20:15 CST 所有者决定

明确同意根自有代码 MIT，署名 Vguobing (2026)，允许修改、再分发、商用并保留版权及许可声明；第三方内容、模型权重、品牌和外部资料独立。仅采用标准 MIT 文本，不变更 Orca 等第三方许可。README 说明适用范围；完整实际发布产物版权/SBOM/隐私和使用协议、签名与供应商条款仍需核验。本地根文件不等于已同步 GitHub。

20:35 GitHub公开 main `2b323273f6e914105853fb2517209e61cf3a6c42` 已核，licenseInfo key=mit，标准根LICENSE与第三方归属、README已公开。其他正式政策/实际分发仍独立门。
