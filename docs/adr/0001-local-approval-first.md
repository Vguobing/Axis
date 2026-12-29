# ADR 0001 · 先本地审批协议，再接真实引擎

状态：采用；2026-12-29。

背景：历史需求考虑 Go/Node/Rust daemon，后续交接明确 Flutter + Dart 客户端。用户最重视两端会话和审批而非广泛功能。用户明确不走自己的 Work/Codex 额度，不调用真实引擎。Mac 本地已有 Node v26.13.1、Flutter 3.50.1 入口、Dart 3.14.0、Xcode 27.3；Node sqlite 内存验证通过。

决定：以 Node 原生 HTTP/crypto/node:sqlite 做跨平台主机原型，无 npm 第三方服务依赖；Flutter 同源 macOS/iOS 客户端，实际平台逐步生成；只承载 demo_marker。SQLite 同事务记录决定、marker 和日志；严格绑定 ID+revision+digest+decisionId+actor，重试幂等。仅 127.0.0.1。采用 SDK 及缓存中 Material UI 包（当前 SDK 将旧 material 导入标记 deprecated），提交 pubspec.lock。个人 Xcode Team 不写入源码。先验证协议，而不是为 UI 或远程连接牺牲真实性。

替代：Go/Rust 亦可，但需要新增构建或 SQLite 依赖；Python 也可但 Node 原生 SQLite 已证实，且原需求已考虑 Node。直接接 CLI 没有本轮授权/额度保障；PWA 与最新 Flutter 交接冲突；公开局域网 HTTP 不安全，不采用。

代价：这是演练协议，不是通用命令执行器。真实引擎、远端 TLS、安全凭据、iOS 签名与实机联调尚待实现/授权。未来需要先定义可验证的真实外部副作用语义与失败恢复、限流、多角色审计。不把 marker 的事务原子性用于真实命令“exactly once”宣称。
