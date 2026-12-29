# ADR 0006 · 权威回执恢复与用户自愿的本机文件授权

状态：M2.3b-1 源码和隔离测试；实际 PowerBox、退出重开、ad hoc 签名升级持久性及跨进程 outbox 待验收。现有 v0.0.0001 安装不替换，不调用真实模型。

## 原则
- 沿用既有 SQLite 请求/决定事务，不另造队列或重复执行系统。查证仅 actor+key+完整原绑定，无写入，不返回其他 actor 的记录。缺失不代表请求永久未执行。不得自动重发。客户端一旦取得精确结果，后续刷新失败不能倒退为变更未知。
- 结果三态：当前尝试明确拒绝、已确认、未知。首次明确拒绝释放编辑锁保留草稿；前序未知后任何明确拒绝仍保留原键与目标。响应无法证明目标、空标识、异常/超时均非确认。陈旧快照仍为 pending 时不得删除原决策键并启用相反意图。
- 登录仅允许安装包自身和嵌入 helper 的签名及固定 bundle/端口经检查后使用精确 runtime/admin-token。原生 NSOpenPanel 默认不勾选记住，用户主动选定。打开文件仅允许普通文件、相同 UID、0600、单链接、精确 canonical path、O_NOFOLLOW、长度及格式校验。只保存 security-scoped read-only app-scope bookmark 于 app sandbox 私有目录；用户文字令牌本体不落客户端磁盘。成功认证并完成同步后才提交暂存书签；失败或取消清除暂存。失效安全回退。忘记只撤销本地书签，永不删除主机 token。
- 新 entitlement 仅 app-scope file bookmarks，保留 App Sandbox、user-selected read-only；不增加全盘/账号访问，不安装登录项。保存书签需真实用户明确选择，开发测试不触碰用户正式 token。ad hoc 不保证升级保持授权。
- 下一版持久 outbox 只保存 version、经验证的 stable runtime/journal/actor 标识、原 key/目标/type/digest/时间及审批绑定；不写原令牌、配对码或聊天明文。必须先可靠写入再发动作；重启只查，必要时用户输入同一 payload 与 digest 匹配才原键显式重试。无可靠身份时禁用跨进程恢复。完整 outbox 尚未实现，不承诺退出后保留未知请求，也不把本机回环 bearer 当作远程 TLS。

## 测试与交接
`tests/recovery.test.mjs`、`tests/managed-dart-transport.test.mjs`、`test/mutation_recovery_test.dart`、`test/mutation_transport_ui_test.dart`、`test/remembered_login_test.dart`、`test/workbench_ux_test.dart`、`scripts/macos-credential-scope-test.sh`。macOS 原生选择文件授权需实际用户入口且隔离 QA/明确同意后验证，构建/合成测试不等于实际实机授权。

## 实机反馈 2026-12-29 18:29 / 交互修订
用户报告真实退出重开后要重新选令牌，随后确认没有看到旧 NSOpenPanel 选记住的附件控件。实际只检查专用沙箱目录元数据：outbox 目录存在，credentials 目录及书签不存在（未读任何书签/令牌/DB 内容）。这验证旧交互未完成可见的主动授权，不能据此声称保存机制失败或成功。
修订：授权在 PowerBox 之前给出显式可见的「仅本次连接」「选择并记住文件」，默认本次。提交后显示授权保存成功/失败，有限阶段原因不含路径与秘密；读取失败仍保留书签，需用户明确忘记/重授权；消除初始异步状态查询阻挡恢复的竞态，仅用户显式点击连接且主机健康/精确身份通过才读取并认证。正式同签名重开仍须实际用户验收。
