# DeepSeek · 私有原生凭据保管与单次查询（隔离源码）

**未接入正式应用、私有 helper、服务商或真实钥匙串。** 用户尚未提供或授权任何真实 DeepSeek key。禁止把 key 发到聊天、Flutter 表单/IPC、Node host、journal、命令行参数、环境变量、日志或手机。后续仅由本人在独立、明确的 native 安全输入界面输入自己新建且授权的 key，界面和 native helper 需单独审核。官方仅明确支持 API key 的 Bearer 认证和余额查询，并未证明可发行服务商侧 balance-only key；Axis 本身查询授权不代表推理或付费资格。参考 [余额 API](https://api-docs.deepseek.com/zh-cn/api/get-user-balance/) 和 [开发者条款](https://cdn.deepseek.com/policies/en-US/deepseek-open-platform-terms-of-service.html)。

## 私有契约

- `AxisDeepSeekCredentialVault` 只接受可信、签名配置的精确 app-private Keychain access group。未配置/不匹配默认失败，不能读系统既有 key 或回退通用服务。当前没有经过验证的生产签名组；真正签名主体、私有 entitlement/Data Protection Keychain 可用性、OS 返回属性及实际运行边界，必须另验。
- 明确的本地管理员账户 registry attempt 绑定 provider、owner、runtime/journal、account Ref、credential epoch、attempt ID、attempt 期限及用户选择的本地授权到期。vault 生成 opaque nativecred Ref；原生 UI 只可对当下准确的 attempt、范围、期限和输入的那个 key 明确确认。旧确认、拒绝或取消不能再用于写入；任何注册流程无默认 I/O。
- 使用专用 service 的单项 Data Protection Keychain generic-password，明确 private group、WhenUnlockedThisDeviceOnly、非同步、非交互 LAContext。只对该次随机 attempt 的确定 SHA256 account slot 查询/添加，不扫描现有系统/CLI 或其他账户。原子 add-only，同一次 host attempt 跨进程重开也只有一个 slot；不同 nativecred Ref 不能生成第二项。读取必须为唯一非同步记录，精确组/类/账号/service/访问策略，二次核对数据和 persistent ref。原记录从不 update 或自动删除。
- 不确定 add、读回不一致、取消或权限变化一律不确认成功、不自动重试或替换。丢失进程后的不确定 item 保留在私有隔离存储，不能自动绑定；日后需专门明确复核/清理流程。native key 的 String/Data 内存不保证可证明零化；避免复制，在未来安全输入界面完成/取消后立即清空输入，不记录或截图。
- Registry 的 `verifyNativeBinding` 仅在明确成功保存且尝试仍有效、精确读回时获得 **metadata**（attempt/account/owner/provider/runtime/journal/epoch/native ref/授权到期）；不含 key、key digest、slot/persistent ref 或 group。凭据成功保存仍不是 provider 登录/身份/余额成功。
- 真正查询时，可信 registry private callback 必须按当前选中账户、最新代和生效范围返回同一完整 native metadata；vault 先验权限、读取唯一项，后验完全一致当前 policy、期限和本地撤销，才将 key 交给同一个**私有 native HTTPS broker 内存**。broker 只允许固定官方余额 GET，再验授权前后；不把 key 交给 Node/Flutter。当前 registry/broker IPC 尚未接线。
- 明确的 disable/revoke/reauth 提交后，正式 host 必须停用旧代查询权限并通知 vault invalidation + 取消在飞 broker Task。native invalidate 不接触实际 Keychain，也不会注销/吊销服务商或物理删除 key；已发请求无法保证召回，结果仍须在发布前检查当前授权。真正清理 key 是独立明确操作。

## 验证

`bash scripts/native-deepseek-credential-vault-test.sh`

测试使用 fake item API、fake HTTPS transport、合成 key；实际 macOS Swift SDK 编译/链接，warnings-as-errors。覆盖缺 profile/未确认无 I/O、精确 key/attempt/epoch/owner/期限、旧确认失效、取消、未知 add、同 attempt 重启仍只有一项、非同步/ThisDeviceOnly profile 与读回、同 provider 多账户隔离、重开只查主动选择、晚期撤销和 broker 不发布数据。实际签名 group、Keychain/OS 属性、secure native UI、真实 provider 认证/余额查询、最终 IPC 与清理均未执行。
