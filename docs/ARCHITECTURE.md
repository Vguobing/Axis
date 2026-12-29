# 架构 / 核心不变量（M1 起，后续扩展见下文）

```text
Flutter 桌面端 / iOS 同源客户端
  ├─ 本地管理员：创建演练、签发一次性配对码、撤销
  └─ 配对设备：读状态、提交精确批准/拒绝
                  │ HTTP 127.0.0.1 only（无公网）
                  ▼
Node host / HTTP 路由
                  │ 每个授权请求重新鉴权
                  ▼
AxisStore / SQLite（唯一权威）
 sessions → actions → decisions → effects
             │             │
             └── events / 单调 seq
                  │
        两端轮询同一可观察快照
```

## 分工
- services/host/server.mjs：绑定本机、JSON 请求限制、授权、路由、结构化错误、私有运行目录；不执行任何 shell。
- services/host/store.mjs：角色、一次性高熵配对码、哈希 token、24h 设备令牌、撤销、事务、内容绑定、幂等记录、审计。
- apps/axis_client/lib/axis_api.dart：native HTTP 客户端（无浏览器、只允许 loopback、禁止跳转，不经过代理）；控制请求超时，令牌仅内存；macOS 通过 AppKit NSSecureTextField 原生弹窗获取凭据，避免 Flutter 安全文本编辑语义桥问题。
- apps/axis_client/lib/main.dart：展示主机数据、确认对话框、失败时显示未知、轮询、原决定键重试、双语控制、响应式桌面/窄屏。
- tests：实际 HTTP，实际 Dart 通信，Flutter fake API 交互是不同层证据。

## 状态机
```text
pending --拒绝(精确绑定)--> rejected  (effects=0)
pending --批准(精确绑定)--> succeeded (effects=1)
terminal + 同主体同键同内容 -> 返回原结果
terminal + 新决定 / 同键异内容 -> 409
失效/撤销令牌 -> 401
已批准事务成功但响应丢失 -> 刷新或同键重试
```

demo_marker 是同一事务内 INSERT，actions / decisions / effects / events 同步提交，重启后保持。两个不同客户端同一动作冲突由事务和 UNIQUE 限制处理，不允许翻转完成状态。客户端不是事实来源。

**边缘风险**：这不能保证真实外部副作用 exactly-once。下一阶段真实命令需要执行 claim、持久化请求与结果凭证、明确 running/failed/unknown 状态，崩溃未知不擅自重放；若效果不可核查，必须人工裁决。未来多主机部署禁止共享不协调的 SQLite 文件。

## 安全边界
127.0.0.1 唯一绑定，检查 Host 和 Origin，限制 16KiB 请求，独立随机管理员 token 文件 0600，runtime 目录 0700（POSIX），仅 token hash 和配对码 hash 入库。配对邀请5分钟一次性、签发新码使旧未用码失效；配对设备24小时到期/可撤销；权限由服务端判断。日志不保存 bearer。客户端不长期保存 token。当前没有 TLS，不支持跨网段、真实远程配对、公网、任意命令；未来需要受信任加密通道、设备端安全凭据、配对确认、速率限制、可观测的生命周期、网络威胁建模和独立审计。

## M2-demo 工作台扩展
原权限/审批内核不变。services/host/workbench.mjs 管理虚拟演练项目与会话、消息、幂等请求键；新项目不对应真实文件目录。
- projects → workspace_sessions → sessions（复用原会话ID）→ workspace_messages；有明确用户消息、脚本助手回执与主机系统事件类型。
- workspace_requests 对应主体、操作类型、目标与内容摘要；同 ID 重发返回相同结果，不重复造消息或审批。
- 工作台的审批仍由 actions → decisions → effects 处理。审批终态与系统消息在同一个事务；重发不增加 message 或 marker。
- GET /api/state?sessionId=... 为单个事务内的主机快照，包含所有演练项目/会话元数据及被选会话最近100条消息和最多50个动作；每会话消息历史仍保留在 DB。UI 不跨会话错放消息。项目50、会话100、每会话用户消息演练上限500条（审批系统消息另随任务记录）。
- Flutter workbench.dart 负责显示、导航、草稿与未知请求的显式重试；main.dart 保留安全连接、轮询、精确审批及开发者实验台。未接实际后台引擎；modelCalls=0 表示此演练协议无模型调用，外部额度未查询。
- Schema 从 v1 追加到 v2；迁移前 SQLite VACUUM INTO 一致备份；只在用户启动新版主机时迁移其运行库，本次开发使用临时数据库，未停止旧主机。

## M2.2 客户端边界及后续
共享主题 axis_theme.dart、设置 preferences.dart 与现有工作台分离。macOS 原生 App menu → axis/preferences → Flutter 非破坏性设置弹窗；保留原编辑/退出菜单。主机协议未变。后台只读 poll 与前台 guarded mutation 分离，通过代次及会话/客户端身份丢弃旧响应；设备列表由显式/前台同步更新。工程全景、已发现 P0/P1、下一步 controller/单实例/TLS/ACL 及运营方案见 ENGINEERING-REVIEW.md。

## M2.3a · 独立本地主机生命周期
Mac 沙箱 Flutter GUI → 固定经签名封装的独立 AxisHost.app（NSWorkspace）→ 现有 Node host-manager → 经实例 proof 验证的回环 host（或启动新 host）→ 独立 SQLite runtime lock → SQLite 业务记录。关闭 GUI 不停止 host，明确停止签名只绑定当前实例，禁止猜 PID。GUI 初次/再次管理员请求前先核验本地主机 HMAC；用户主动选择令牌文件时 PowerBox 提供仅本次访问，不自动保存。M3 加密与设备身份、M2.3b outbox/确定失败状态仍需实现。详见 ADR 0005。
