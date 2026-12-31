# 天枢 Axis：真实多模型账户、用量与授权路线（2026-12-31）

## 当前事实与原则

本机真实普通工作台候选已完成对话、回执/显示、重连与跨主机进程历史恢复；不是已正式交付。Native 账户登记、Keychain、DeepSeek 安全输入/官方余额解析及底栏结构已有源码/合成测试，但安装版通道仍默认 unavailable，签名和真实 Keychain 门尚未满足；Node provider fixture 不是正式账户权限源。先复用 Native ledger 作为账号/凭据唯一权威；Host SQLite 仍是会话/任务/请求唯一日志，双方通过被验证的短授权 broker，而非把密钥暴露到 Flutter、普通 HTTP、手机、环境参数或日志。开发阶段不启动用户外部账号、Work/Codex 或收费 API；未来由所有者在合法官方安全界面亲自登录，余额查询/模型调用/费用各自明确授权。

## 逐家路线与可展示额度

| 供应商 | 第一条正式可落地路线 | 用量边界和用户可见信息 |
|---|---|---|
| DeepSeek | 原生安全输入本人API Key、私有Keychain与原生 broker；账户校验后独立只读账户余额。官方 GET /user/balance | 真实人民币/美元余额与赠金、充值余额，保留十进制字符串；不换算虚构 token、不同币种不混加，不把余额查询作为推理/充值授权。 |
| OpenAI | 官方 Sign in with ChatGPT 对符合条件开源/本地应用路线；用户自己系统浏览器授权，分别区分身份与方案使用。或以后明确使用 API key 路线 | 选定账户和工作区真实模型目录、实际授权/调用量；套餐用量由官方管理页和官方返回证据提供，不虚构剩余数量/百分比/倒计时。API key和订阅独立。 |
| Anthropic / Claude | 本产品直接 API 优先原生 Console API Key；若集成 Claude Code，遵守商业条款，使用官方未改二进制、用户本人在其内建认证，不拿私有订阅/CLI token代路由 | API请求/Token窗口（官方 headers/管理权限）与实际组织费用分开；无权访问时未知。新官方「Sign in with Claude」目前是身份登录 Beta，不授权推理；Linked Billing 是单独的符合资格 Claude API组织计费 Beta，纯消费订阅组织不具资格。 |
| Google Gemini | Google AI Studio API Key 对应项目；账户/模型/项目授权明确，后续按需单独授权 Cloud Monitoring 的只读 scopes+IAM | 官方 rate limits 面向项目/模型/时间窗口，不是单个 key 的固定额度；只有真实监控证据才能给准确值，说明更新时间/取样范围，否则官方用量页面。不要提取 CLI/Antigravity 私有 token。 |

官方一手资料（2026-12-31 核对）：

- [DeepSeek 查询余额](https://api-docs.deepseek.com/zh-cn/api/get-user-balance/)
- OpenAI [Quickstart](https://developers.openai.com/siwc/quickstart)、[注册与授权](https://developers.openai.com/siwc/token-sharing-open-source/sign-in)、[账户及会话](https://developers.openai.com/siwc/token-sharing-open-source/profiles-and-sessions)、[模型与推理](https://developers.openai.com/siwc/token-sharing-open-source/models-and-inference)、[预览限制](https://developers.openai.com/siwc/token-sharing-open-source/preview-limitations)
- Anthropic [Claude Code 使用条件](https://code.claude.com/docs/en/legal-and-compliance)、[API rate limits](https://platform.claude.com/docs/en/api/rate-limits)、[账户身份登录](https://platform.claude.com/docs/en/manage-claude/oauth-apps/sign-in-with-claude)、[Linked billing](https://platform.claude.com/docs/en/manage-claude/oauth-apps/linked-billing)
- Google [Gemini API rate limits](https://ai.google.dev/gemini-api/docs/rate-limits)、[API key](https://aistudio.google.com/docs/api-key)、[Cloud Monitoring](https://docs.cloud.google.com/monitoring/api/ref_v3/rest/v3/projects.timeSeries/list)
- Apple [macOS 网络监听 entitlement](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.security.network.server)、[Keychain](https://developer.apple.com/documentation/technotes/tn3137-on-mac-keychains)。

## OpenAI 官方账户授权流程（候选设计）

官方明示 eligible Plus/Pro 的 open-source plan usage，商业伙伴另有审核/适用条件。公开仓库不自动等于有开源许可证；在对外提供此能力前，需所有者明确 Axis 根许可证并核对第三方依赖、发布条款、商业/远程托管适用条件。不是新增免费额度、不是保证绕开 Work/Codex 限额。开发期只实现纯协议和离线证据，不使用真实用户登录。

1. 为安装持久化官方支持格式的独立 host ID；初始 client_id=dynamic_agent_client 与真实名称，系统浏览器 PKCE S256、随机 state/nonce、严格回调绑定；后续重登录使用账号专属签发 client_id，不重复动态注册。
2. 账户注册与账号/workspace/真实身份严格区分；UID/JWT signature、issuer、audience、nonce、expiry、scope 与已选工作区真实核验后才保存；未验 token 不是授权。凭据留在安全原生存储，支持撤销、取消与超时；真实新登录不影响仍在使用的另一账户。
3. 只请求已本人明确授权的必要 scope。身份使用 openid/profile/email；方案推理权限 offline_access/resource.invoke/chatgpt.tokens.use.direct 独立确认，不将身份登录当推理权限。只选择账号专属公共 /v1/models 列举的可见模型；官方 /v1/responses stream:true、store:false，终态 response.completed。无私有后端接口。
4. 官方管理用量链接；429 不推断具体全账户余额、重置时间或免费额度。未知/无权证据为未知；不自动重试或付费回退。
5. 当前已有原生 preflight 禁止 network.server，正式 OAuth loopback 回调需要最小可信独立 callback helper、签名与 IPC 验证，不放开旧 gate；真实 Keychain access group/profile/签名、撤销/过期/身份代理、防注入等独立 QA。现阶段无实际账号/令牌/模型调用。

## 最短工程推进

- 先独立正式签名候选（已有 Apple 账号/团队、无需先购买会员；所有者操作只集中在需要时），验证专属 Keychain dummy add/reopen/delete，无真实账户；之后 DeepSeek 安全 Key 登记、查询真实余额，再区分实际推理确认。相关已有 `AxisNativeLocalProviderLedger`、`AxisNativeLocalProviderController`、`AxisDeepSeekCredentialVault`、`AxisDeepSeekPrivateBalance`、`AxisNativeLocalProviderFlutterBridge`。
- OpenAI 本机官方授权纯协议与签名回调设计并行。其实际登录等安全门满足后再通知用户。Claude/Gemini 先做正式授权/额度类型与状态契约，不编造账号数据。
- 统一显示：未配置/已保存未测试/真实认证通过/实际可用/错误/已撤销/未知；余额、窗口限额、历史费用、套餐和本机计数分别建模，明确源与更新时间，绝不用 0/免费/无限替代未知。账户切换不篡改过去消息的模型来源；一次请求绑定 account generation/actor/project/session/model/requestId，未知原意图保持不重发。UI 使用设置“模型与服务”和底栏已有组件，实际能力开通前不显示假交互。

### 19:54 SIWC 身份真实性核验新增证据

官方公开 [discovery](https://auth.openai.com/.well-known/openid-configuration) 宣告 issuer `https://auth.openai.com`、JWKS `https://auth.openai.com/.well-known/jwks.json`、RS256。按 [官网集成验签示例](https://developers.openai.com/siwc/website) 实现独立 `AxisOpenAIPlanIDTokenVerifier.swift`，80项临时合成Security签名严格验签、claims/返回subject边界检查 PASS；无可信实际 native HTTPS JWKS loader 时 production_verify 硬拒。合成签名永不授权身份或推理，未请求真实JWKS、token、账号、计费；下一步受信加载器、持久一次attempt、原生签名与Keychain、由用户本人明确登录。

20:01 独立 native official HTTPS trust loader（固定前述 discovery 与JWKS，无任意caller URL/keys、OS TLS、bounded/no redirect/credentials/cache），专责进行一次公开无凭据实际GET：200、exact endpoint、RS256、3 valid public RSA keys、fresh；未访问实际账户/token。离线71+旧80检查通过。原生 opaque snapshot 60s，正式身份/授权硬拒直到 signed controller/one-use attempt/native credentials 完成，不把公开keys验证当登录授权。
