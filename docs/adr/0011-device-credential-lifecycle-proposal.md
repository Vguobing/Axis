# ADR 0011 · 安装密钥续期与授权代次安全回收（提案）

日期：2026-12-30。状态：**待产品/安全负责人批准的设计提案，未实现、未接线、未实机验证。** 不改变现有 ADR0010 管理员邀请、V1 恢复及 V2 手动轮换，不授权修改真实钥匙串或清理现有设备。

## 1. 问题与推荐决策

V2 已将设备安装身份（每 journal 的 Secure Enclave P-256 私钥）与短期 bearer（24h）分开，同一 actor 轮换保留历史回执。但当前每次到期须管理员重新扫码，原生 vault 最多保留 8 个不可覆盖的 bearer 代次。这是安全的阶段性边界，不是正式产品的持续登录体验。

建议：**单独、可撤销的安装身份续期授权 + 一次性双挑战签名 + 同 actor 原子换发 + 明确同意后的旧代次定点回收**。短期 token 仍有期限；密钥不自动获得续期权限，不新增 actor，不恢复已经撤销的身份。安装密钥、bearer 保存同意、续期授权、旧 bearer 清理同意是四件不同的事。

- 初次配对或后续已有绑定设备，由 Mac 本机管理员明确确认某 actor、已绑定公钥指纹、精确 endpoint/TLS pin/runtime/journal，授予续期 grant；已有绑定默认未授予。独立记录 grant epoch、有效期、作用域、撤销状态，建议初期 90 天有效，最终期限需产品/安全确认。停用续期只禁止新 bearer；撤销设备必须立即使已有 bearer 和 grant 都无效。不得让旧 grant 在撤销后复活。
- 第一阶段仅在手机前台、用户主动点“重新连接 / 续期”时证明安装私钥，不必每天扫二维码。以后若需要“保持登录”，须管理员 grant + 手机用户独立、持续可撤销的明确授权；只允许前台可信恢复，不在后台静默签名、请求、生成新 key 或发送旧草稿。锁屏、离线、密钥丢失与身份变化给出明确原因。
- 未批准/过期 grant、换 journal/endpoint/pin、重装无原密钥、失效或撤销 actor，仍走 ADR0010 对应的明确管理员恢复/替换流程。不得按名称合并、不回落到 V1，也不把旧 outbox 迁移到新 actor。

## 2. 独立续期协议（待实现）

保持 V2 配对及手动 rotate/bind 路径不变；仅显式支持新 capability `credential-renewal-v1` 的 host/client 使用独立版本路径，不因 health 超时、未知 version 或拒绝而自动走旧配对。所有请求与结果均经同一严格内层 TLS pin、SAN、证书寿命、精确固定 scope；先核对公有 health/identity，再签名；每条 HTTPS 请求重新验证证书，无 redirect、代理绕过、重放 body 或降级。

| 具体步骤 | 必须满足的条件 |
|---|---|
| `POST /api/remote/renewal/challenge-v1` | 精确 journal header，无 bearer。native 用户动作授权签名 start：绑定版本、目的、actor、指纹、endpoint/pin/runtime/journal、客户端 32-byte 随机 nonce、短时到期；host 用已绑定公钥验签，验证当前 grant、actor 未撤销、scope、时钟及限流。不允许匿名查询或探测设备状态。 |
| host 返回挑战 | 精确 v1 schema：原 scope、actor、指纹、客户端 nonce、host 32-byte 随机 nonce、grant epoch、当前 credential generation、listener epoch、host expiry（建议 60 秒）。只对正确 start proof 发放；不泄露 bearer、其他设备或授权列表。 |
| `POST /api/remote/renewal/complete-v1` | 精确 journal header，无 bearer。客户端检查返回挑战与同一请求/已验证 pin、actor、grant 与时效绑定；用实际持久安装私钥签署挑战 transcript，并本地验签、再次确认密钥未替换。host 再验完整挑战、签名、grant/actor/scope/世代/时效。 |
| 领取新 bearer | 原子旋转同一 actor，generation 加一、签发时 `credentialIssuedAt` 更新、`expiresAt=credentialIssuedAt+24h`；旧 bearer 立即无效。保留 immutable `createdAt`、名称、scope、身份/审计和所有旧回执。返回严格且带 generation 的版本化 receipt；不得将其当成已连接或已保存。 |
| 验证并保存 | 以新 bearer 请求独立认证状态，校验 pinned scope、精确 actor、当前真实 generation、credentialIssuedAt/expiry；从真实持久密钥重新核对公钥指纹。用户允许保存才 add-only 写入新 generation，读回并核对，再安全切换选中 locator。 |

签名采用既有标准 NIST P-256 / SHA-256，原始 IEEE-P1363 64B 签名、X9.63 65B 公钥/base64url canonical。start transcript 域 `axis/remote-credential-renewal-start/v1`，字段顺序：actor、keyFingerprint、endpoint、tlsFingerprint、runtimeId、journalId、clientNonce、clientExpiresAt。finish 域 `axis/remote-credential-renewal-finish/v1`，字段顺序：actor、keyFingerprint、endpoint、tlsFingerprint、runtimeId、journalId、clientNonce、SHA256(hostNonce UTF-8 文本) 十六进制、grantEpoch、currentGeneration、listenerEpoch、expiresAt。固定 UTF-8 换行分隔无末尾换行，严格字段/整数/Unicode/b64url/JSON 重键检查；不同域不能替代 enrollment、admin、审批或普通请求签名。精确 wire/schema/golden vector 另经独立复审。

### Host 生命周期与故障边界

- 提案追加持久 grant/挑战 schema，真实 runtime OS lock、一致私有备份、校验 marker/table/foreign key；schema 失配/丢失或时钟低于持久高水位一律拒绝，不静默重建授权。listener epoch 随真实监听生命周期更换，关闭、重启、scope 变化销毁旧挑战可执行性，即使 journal ID 相同。
- 挑战状态按已绑定 actor/current generation/grant epoch/精确 scope/listener epoch、start nonce 摘要和 host nonce 摘要记录；禁止同一 signed start 反复发新挑战，最多一个未完成挑战/actor，严格 TTL、独立 per-source/per-actor/global 速率与容量/加密工作预算，与既有配对/传输总量限制共享，不得双路径绕过；达到上限拒绝，不挤掉有效挑战。未授权、未知 actor、错 key 与撤销统一粗粒度错误；防日志泄露、速率探测。
- 通过全部签名验证后，先在持久事务中以 CAS 烧掉该 nonce（唯一消费），再在另一写事务中重查 actor 未撤销、同 grant epoch、同 scope/pin、同 generation、有效时钟，原子替换 token hash 与更新 generation/issuedAt/expiry，追加无秘密审计。烧 nonce 后崩溃会浪费挑战，不能重放；转 token 事务失败不改变原有效 bearer。竞争挑战、管理员手动 rotate/撤销与续期由 generation/grant CAS 决定；一次最多一条变更。过期/已烧 nonce 只按确定 TTL 与持久时钟安全回收，不恢复可用性。禁止保留/重发明文 bearer receipt。
- 把 issuance `generation` 作为单调 CAS 身份，不能拿毫秒 `credentialIssuedAt` 代替（同毫秒轮换可能发生）。新增版本化 credential 状态查询（建议 `/api/remote/credential-v1`，仅普通已认证 V2 actor 可 GET，准确返回当前 generation/issuedAt/expiry/actor），或经协商的等价状态字段；既有 V2 严格响应 schema 不暗改。老 vault 未保存 generation 的记录不能凭时间伪造；通过明确的新换发/验证建立可信代次，再决定迁移/清理资格。
- 超时、丢回复、取消、host/DB/Keychain 故障后：**绝不自动重发这次 renew、旧消息、审批或另发新 actor**。若 token 已签发但没收到/存稳，新 bearer 不能由 host 重放；有明确用户动作时可先重新查看现状，使用仍持有的同一安装 key 在新 challenge 下恢复同 actor（可能再增加一代），不是自动重试旧 challenge。若旧 bearer 仍有效可继续它；若未知/已失效仅允许恢复、查证，不能显示已连接或放行业务写。outbox 保持相同 actor/journal/原请求身份，重新认证与查证后仍需原有明确的操作决策。

## 3. 有界凭据回收（客户端待实现）

当前 V2 bearer vault 为 8 个固定 account slots/actor/runtime/journal、独立 service、应用私有 group、非 sync、ThisDeviceOnly；硬件 key service 与 V1 service 完全隔离。保留这一硬上限。slot 索引不是授权或代次，复用 slot 后 locator 必须仍核对完整 scope/actor/key fingerprint/immutable createdAt/真实 generation/issuance，不能凭 slot 号找任意旧记录。

1. 续期前确认可容纳新 receipt；正常至少保留一个空 slot 作为下一轮写入空间。已有较新代次必须真实 host live + 已存稳，才允许回收它所替代的旧代次。不能先删当前唯一 bearer 腾地方，也不能因超限先盲目向 host 旋转。
2. 新 bearer 成功领取后，通过 pinned 认证状态验证它是当前真实 actor/generation，检查时效、同 journal 与安装 key，写入 exact record 并完整读回；将选择 locator 持久写入且重读一致，再由用户明确同意“只清理已失效的旧授权”，绑定本次新 generation 及逐条旧 locator。当前记录、未确定代次、其他 actor/journal、V1 item 和 Secure Enclave blob 一律不可删。建议目标为仅保留最新一代可靠记录，不因缓存方便积攒仍可能有效的秘密。
3. 逐条回收而非 service-wide delete：在受控单一 native 写队列内二次读取 current 和 exact old slot，核对 class/service/account/private group、ThisDeviceOnly、非 sync（数字零必须沿 V1 实机已验证的独立 sync=true 空/本地唯一证明）、记录 bytes/hash、persistent ref/真实 generation；再次确认当前 live verified receipt、选择指针、同一持久 key 与旧代次严格小于当前 host generation。删除 selector 绑定 exact record persistent ref + 同 class/service/account/group/protection，非 interactive、无 sync-any，参考已验证 V1 forget，**不调用 V1 forget**。不得用枚举名称、SQL 设备行或 Keychain service/account 宽删除。
4. 删除后再次查询该 slot 确认 absent，且最新 slot/locator/密钥仍精确存在，必要时重新认证 host generation；遇到锁屏、host 离线/状态改变、ref/metadata/数据不一致、未知 status 或已被其他进程改变，停止整批并显示待确认，不再删除任何项。Keychain 不提供跨进程按 secret data 原子 CAS delete；应用单写者、精确 ref、读前后检查是必要条件，不证明系统级事务。若无法验证单写者（例如扩展/旧版本并行写），不启用回收。`errSecItemNotFound` 只能在 exact post-check 后报告已不存在，不能宣称本次已删除。
5. 若异常/崩溃留下全部 8 格且没有一条较新的、仍有效且存稳的凭据可证明，自动回收失败关闭。不得删除记录以伪造空间、把 volatile token 当已保存或启用无界第九格。明确提示“本地授权保存空间需要恢复”；单独产品决策/用户明确许可的局部忘记/恢复方案另立安全契约（不在本提案批准范围）。这是需要故障实测的发布门，不能宣称当前上限永远无感。

## 4. 替代方案与权衡

- 永久 bearer／延长到数年：降低扫码频率，却延长盗用/备份泄漏窗口；拒绝。传统 refresh token：可做但又增加一个可复制持久秘密；已有硬件公钥身份方案，优先证明持有安装 key。每 24h 管理员扫码：保留为无 grant 的安全回退，不作为已授权设备常态。仅凭名称/手机型号/旧 bearer 无 key 续期：拒绝，可冒充或增加不受控 actor。
- 删除全部旧 token、直接覆盖当前 slot／用数据库事务类比 Keychain：缺乏原子比较更新保障；拒绝。完全不回收：安全初期可行，不适合长期产品。固定 slots + 可验证定点回收在可用性与秘密留存间更可控，不能取消异常停止条件。
- 仍存在已解锁设备或恶意同权限 native 进程调用 key 的风险；Secure Enclave 防私钥导出，不等于每次人类在场。明确 grant 期限、设备撤销、可信本机签名入口、前台用户许可、审计和可见设备管理是必要层级；若需要每次生物识别，应另行评测可用性与钥匙串 ACL，不偷偷降级或迁移既有密钥。远程中继本身不获得 grant、bearer 或签名权（ADR0009）。

## 5. 验收与实施顺序（尚无测试结果）

1. 独立协议/SQLite 模拟：start/finish 跨语言 golden vector；错 key/actor/endpoint/pin/runtime/journal、未知/禁用/过期 grant、错误/过期/重复/跨 listener nonce、错误 generation、撤销与并发、同毫秒签发、时钟回拨/重启、限流/容量、schema/backup 失败、烧 nonce 后崩溃、提交后丢回执；旧 bearer 拒绝且原 actor 审计/回执不变。真实 loopback TLS + disposable DB、跨进程竞争独立复审。
2. Native fake vault：保持 V1/硬件 key service 未触及；无 consent/无新 live record/错 generation/旧 locator/满容量/过期/锁屏/重复同步项/恶意 numeric metadata/密钥替换/跨进程 ref 竞态/删除未知与 post-readback 失败均停止；崩溃在 add、locator 持久化、删除前后及重启不回退/不重放。最多 8 slots，精确旧 slot 回收后可复用并拒绝旧 locator。测试脚本不得触发真实 Keychain。
3. 经批准才接实际 host/native UI/安全存储。实机验收：同一 iPhone 初次登录后跨 24h、退出重进/锁屏、续期失败/重试、关闭 grant、撤销、重装/丢密钥、同型号两个设备、网络切换及异网受信传输，精确 actor 不增行、旧 token 实际失效、A0/B1 与历史/回执连续、旧授权定点清理和保留策略可理解。未验证真实 Keychain 硬件及权限、发布/迁移/用户批准前不得启用。

本 ADR 为后续开发的决策依据，不意味着任何能力已上线。不会改变当前 V1 真实授权、用户设备、host 监听、外部网络或费用。
