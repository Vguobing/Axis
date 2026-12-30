# 外部账户元数据台账 · 隔离契约（非生产接入）

- 现有正式 AxisHost、用户 SQLite、Flutter 和 native 凭据服务不接入本文模块。没有账户登录、服务商身份验证、真实额度查询、API key 读取或存储。
- **数据和认证不是一回事。** 账户标识是随机 `accountRef`，不是邮箱、显示名或 CLI 默认登录。当前仅 DeepSeek 有官方余额读取的独立合成契约；其他 provider 默认 unsupported，不能用空字段伪装登录成功。即使用户明确添加并完成本地 native 引用绑定，台账也只声明 `configured_not_verified`；真实身份、套餐、余额和 token 用量仍 unknown。
- **独立持久边界。** `createProviderAccountRegistry` 只接受可信调用者提供的私有、独立 SQLite 连接与显式 create/open；create 要求空数据库，open 精确校验表 schema 与版本及 runtime/journal marker，缺表不补建，不迁移 AxisStore。准入及每个事务前/事务开始后/提交前均要求真实常规文件的 `DatabaseSync` 主连接（无 memory/temp/attached DB）、`journal_mode=DELETE/WAL`、`synchronous>=FULL`（FULL/EXTRA）、`foreign_keys=ON`，只读检查，不替调用者设置 PRAGMA；运行中检测到弱配置或路径文件替换则当前实例永久失败关闭。所有者是经可信本地管理员认证的 actor，远端审批设备、请求字符串/角色和持有账户 ID 不构成授权。调用者必须保证私有文件权限、可信 native 接入、备份及实际文件身份；模块核对路径文件身份作为额外替换检查，不等同验证打开的文件描述符、文件系统/fsync 或断电保障，也无法识别物理 DB 克隆/历史备份回滚，生产上线前另做防回滚策略及独立复审。

## 状态与最小流程

1. `beginAdd`：明确允许指定 provider 和单次管理意图，创建短时 pending 尝试 ID、独立账户 Ref；不创建密钥、没有可用额度条。
2. `complete`：同一 owner 确认精确尝试、opaque native credential Ref、当地授权到期；可信 native 绑定校验返回完全一致的 runtime/journal、账户、owner、provider、尝试、epoch、Ref 和期限，才建立 configured 元数据。它不是 provider 验证。Ref 唯一，不能移给另一账户或替代旧代。
3. 已配置账户可明确 disable 或 local revoke；两者立即失去本地读取资格。revoke 保留唯一元数据 tombstone，不注销服务商、不吊销实际 key、不删除原 native 凭据。重新授权须明确选定旧账户和 epoch；开始即停用旧代，取消保持 disabled，成功才以新 ref/epoch 恢复配置。
4. `issueBalanceConsent`：实际有权的 owner 选择一个配置账户和当前 epoch，并批准一次余额查询。持久短时 consent ID 与账户、owner、epoch 绑定；`consumeBalanceConsent` 在同一 SQLite 事务原子使用一次。集成方先取 `authorizeBalance` 的私有 binding（只交给可信 host gate/native broker，不进 UI），后者再次检查当前授权、有效期及 scope；不要自动发出读取，也不能用余额授权调用推理。
5. `list/get` 仅 public metadata，无 native reference/密钥、金额或 provider 身份。台账错误不能被映射成可用/零余额。实际余额仍由 `deepseek_balance_contract.mjs` 的有界 schema 得到；公开视图不含 native reference。真正的 V2 native key/credential storage 另立授权边界。

**接线硬门：** 原生凭据创建/绑定/取消清理以及 provider 的真实身份/收费说明仍未接。管理 callback 必须把用户真实同意绑定 exact intent（不是任意 true）；native callback 不接受 renderer 自报绑定或 key，不输出 secret。提交后的 disable/revoke/reauthorize 必须把旧代的精确取消通知发给在飞的余额 gate（现有 gate 有 revoke 方法），另行中止 native task。台账自身仅停用授权，gate 在发布前再次授权查证会丢掉旧代结果；它并不证明已发外部请求可召回。未来服务商授权或本地文件锁失败时应标未知/不可用，不降级。现有 DeepSeek key 未证实具有 provider-level balance-only 权限，不能声称已授权推理或免费份额。

## 验证

`node --test tests/provider_account_registry.test.mjs tests/deepseek_balance_contract.test.mjs`

测试仅使用临时合成 SQLite、随机 metadata ID、合成授权和合成 native broker；覆盖 memory/temp/attached 和 weak durability 拒绝、WAL/FULL 与 DELETE/EXTRA、连接间 PRAGMA 隔离、运行中配置变弱及路径替换、空库拒误开、双 owner/同 provider 双账户隔离、错 native evidence/超期、取消后迟到回包、多连接 one-shot consent、重开 replay、撤销 tombstone、clock rollback、schema 损坏、实际与 DeepSeek 只读契约组合。没有真实 provider、UI、钥匙串、外部请求或运行库数据。
