# Provider account · disposable managed HTTP proof（非正式接入）

此垂直切片将独立持久账户 registry 与 DeepSeek 余额契约组合到 **真实 managed host 的隔离、默认关闭的本机 HTTP 验证路径**。只使用临时空白私有 runtime、合成 native 绑定回执和固定单币种合成余额；不是 DeepSeek 账户登录、原生钥匙串、实际 API、扣费或用户数据访问。

## 启用与身份硬门

- 正常 managed host、CLI、现有桌面和手机路径不创建 provider controller，不显示该 capability，不读取账户、不建立额外数据库或 provider 连接。打包仅复制纯 HMAC gate；fixture controller、registry、DeepSeek broker/native vault 不进入该 helper 的生产导入图。
- 隔离测试显式 in-process 注入 providerAccountController，指定预先创建的 0700、属于当前 uid 的命名临时空目录。server 独立核对实际 temp 根/目录身份/空目录，并要求 controller 同一原始目录验证；先验证再创建 token/SQLite。错误目录或非空目录拒绝，不打开既有库。仅由正规 start 创建的 exact server/store/identity 私有 latch 可以发布 provider-account-fixture-v1；直接向 createServer 注入对象不启用。普通 null controller 路径不受影响。
- 该 host 的真实 journal 仍为原既有 schema。账户台账只在首次经过门限的显式 fixture 请求后创建独立私有临时 SQLite，正常关闭时先取消/drain controller、关闭独立台账，再关闭主机 SQLite。临时路径身份检查不等同 OS anti-rollback 保证。
- 路由固定 POST /api/host/provider-accounts/{status|begin|add|cancel|reauthorize|disable|revoke|refresh}，仅确切 127.0.0.1 端口、本地管理员 bearer+当前 journal header、canonical compact JSON 和一次性带时限 HMAC。证明绑定 runtime/instance/port/journal/action 和 exact action-specific 参数；拒绝 browser、非规范 header、重复 nonce、query/编码或 traversal alias、其它角色及无关字段。手机 remote router 不接这些路径。

## Fixture 合成操作（非真实 provider/UI）

- status 返回当前 owner 的 public account metadata、pending/expired/cancelled/completed attempt，以及已发生的合成余额观察；不发现账号、不查询服务商、不含 native credential Ref 或 key。外层与余额数据都明确 synthetic。
- begin 仅支持 DeepSeek 合成登记，产生独立 account Ref 和 pending attempt；add 精确签名 account/attempt/epoch/授权到期/一次意图。HTTP 不接 renderer 提交的 key 或 credential Ref；由 trusted fixture callback 生成 opaque ref/evidence，等待回执后再次核对主机、请求、当前 owner、审批和 exact pending attempt，独立 registry 校验后原子提交。
- reauthorize、cancel、disable、revoke 为独立精确管理意图。开始 reauth 即停旧代；cancel/disable/revoke 禁止迟到 native 回执。纯合成 controller 不自动删除/注销真实 key。
- refresh 明确选 account/epoch 和一次 management intent，通过实际 registry 消耗持久单次余额 consent，然后调用固定假 broker（CNY 12.34、赠金 2.00、充值 10.34；**仅测试样本，无实际账户**）。不开其它网络请求，不推理，不读取 key。拒绝同意、错误代或 revocation 不能得到旧金额；在飞 callback 可被准确取消；HTTP 断开、host stop 或权限变化之后晚到结果不发布。提交后丢响应仅查 status，不自动重做。

## 真实接入仍需独立允许

真实 signed native vault 的安全输入/Keychain group 审查、authenticated private host↔native IPC、真实 provider key 的个人授权与费用/身份核实、实际 HTTPS 只读查询均未实现/未做。未来不能让 fixture capability 或合成数字进入正式账户 UI，也不能借此授权真实推理、付款、外部账号或远程手机查看账单。

## 证据

node --test tests/provider_account_admin.test.mjs：实际临时 loopback host HTTP、canonical HMAC/replay/浏览器/路径/错 scope、双账户与显式 refresh、native 回执取消、迟到、断线、撤销及 stop drain、拒绝既有/错误 runtime 和不合规 direct injection、打包 graph 约束。另与 registry、余额契约、原 host/workbench、native QA/inventory 和远程协议合成回归，不访问正式运行库。
