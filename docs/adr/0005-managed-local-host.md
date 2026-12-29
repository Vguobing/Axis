# ADR 0005 · 独立本地主机与安全一键启动

状态：M2.3a 本地启动与生命周期实施。M2.3b（持久化凭据和未知结果恢复）、M3 实体手机安全网络尚未完成。

## 决策与边界
- 保留 Flutter 沙箱客户端、Node/SQLite 唯一权威。程序坞打开固定安装的 Axis.app 时，请求启动其封装的独立 Host.app；Host.app 只执行封装的 host-manager.mjs 与现有 Node，固定项目根、运行目录、端口、无 shell、无任意命令和 PID 参数。Helper 是独立的产品后端承载者，不是通用沙箱绕过通道；不安装 LaunchAgent、登录项、系统服务、不提权。GUI App Sandbox 仍开启，已签名封装；本地 ad hoc 签名只能防止意外修改，正式发布应使用可信签名/验证要求。
- 主机独立于客户端生命周期：退出关闭客户端不停止主机，再次打开只 ensure 当前验证过的实例。明确的停止操作（「连接与开发者工具」停止按钮 → 独立确认，或 CLI 明确 stop）才会停止。禁用基于 PID/pgrep/killall 的接管与停止。
- 默认仍只能监听 127.0.0.1:8788。真实运行库还是项目的 `.axis-runtime`，首次新版主机启动按既有迁移协议先备份。开发/QA 不读取、打开、迁移该库或其令牌，而是随机端口+临时库+独立 QA bundle；安装之后不替用户自动打开。
- 先 bind，再校验/创建私有 runtime，防止占用端口触发数据库迁移; 再持有单独 `.host-lock.sqlite` 的 SQLite EXCLUSIVE 事务，才读/创建 token/开业务 DB。OS 在退出/崩溃时释放，锁文件持久保留，不依赖 PID 不清理旧锁。canonical 路径与 private regular file owner/link 检查；不跟随终端目录 symlink / 文件 symlink / hardlink。旧版不支持本锁，升级前旧主机需要正常退出，不能声称侦测任意旧版 nondefault port；不扫描系统进程或杀掉他人程序。
- HTTP health 仅公开能力，不证明身份。管理器挑战随机 nonce，主机用私有 admin token HMAC 返回固定 runtime 与启动 instance 标识/port/挑战签名；管理器本机读取自己的私有 token（不通过 argv/env/日志/网络传送）只发挑战、验证后返回非敏感状态。停止是独立 HMAC 域，绑定 runtime、instance、port、nonce，不发送 bearer；仅已认证的当前实例接受，响应丢失时标未知、查询再判断，绝不杀进程。
- 客户端本地管理员初次连接需要 token。**不会自动保存或读取用户令牌，也不办理账号、Keychain 共享或持久 bookmark。** 用户可以选择原生安全输入框或明确通过 NSOpenPanel 选择安装 runtime 下唯一 admin-token 文件，使用用户选择的只读文件访问；不自动选择、不记录、不共享，结束即停止 security scope。用户主动选择文件是授权点；首次安装/每次重新连接仍需要凭据（不是 API Key）。开发/正式签名之后可以设计经用户确认的安全存储方案，不制造无密码登录假象。
- 管理器不会向未知监听器发送令牌；正常客户端在初次和每次 managed admin bearer 前做随机 HMAC proof，不根据公开 health 盲发。端口被替代后 proof 失败，显示未知，返回后恢复逻辑以权威数据为准。**剩余边界**：本地明文回环 bearer，proof 与后续 HTTP 请求之间存在极小的端口切换竞态；本地同 UID 恶意代码可读可写自己拥有的私有目录，不声称抵御。M3 必须改为可信 TLS/公钥 pin、真正设备身份及 scoped auth；亦可在 M2.3b 完成每请求签名。物理手机回环仍不是 Mac 路径，禁用公网/局域网明文。
- UI 接到 OS 的 helper launch completion 只显示“已请求启动”而非已连主机。已有会话的主机掉线时可点「恢复本地主机」请求确保实例（保持草稿、审批绑定和未知请求键），后台 poll 从服务端重新同步；不自动重放可能已经发生的操作。当前 M2.3a 未充分区分所有确定拒绝与未知、未做安全持久化 outbox。

## 当前实现文件
- `services/host/lifecycle.mjs`：私有路径、独立进程锁、主机 proof 与 stop proof。
- `services/host/host-manager.mjs`：status/ensure/stop，无 PID 接管；固定 loopback，检查未知服务。
- `scripts/AxisHostLauncher.swift`、`scripts/package-host-helper.sh`：在 staged app 内生成、封装和验签独立 helper，保持 GUI 沙箱；安装脚本封装但不启动。
- MainFlutterWindow.swift：NSWorkspace 固定 helper、签名检查、用户主动选择令牌文件；Flutter axis_api、main、workbench：连接前验证、请求前复核及显式恢复。
- `scripts/macos-host-launcher-test.mjs`：真实隔离 QA Mac 打开→后台存在→正常退出 GUI→后台不变→重新打开复用→明确安全 stop; `tests/host-lifecycle.test.mjs` 6 组真实 Node 进程与 loopback; `tests/managed-dart-transport.test.mjs` 实际 Dart/Node 验证初始和替代伪服务无法获取 bearer。
- Apple 官方依据： [NSWorkspace openApplication](https://developer.apple.com/documentation/appkit/nsworkspace/openapplication(at:configuration:completionhandler:))；[Sandbox file access](https://developer.apple.com/documentation/security/accessing-files-from-the-macos-app-sandbox)；[Embed helper tool](https://developer.apple.com/documentation/xcode/embedding-a-helper-tool-in-a-sandboxed-app)；[code signing requirements](https://developer.apple.com/documentation/Technotes/tn3127-inside-code-signing-requirements)。保留官方资料供后续签名/安全评估。

## 下一阶段门
1. 可见的错误确定失败/未知分类与持久 outbox；受信任进程间认证/用户明确同意后的持久本机登录；不以自动填秘密牺牲安全。
2. 实际版本生产启动由用户直接点击程序坞验证；未访问真实用户库前不能宣称真实迁移完成。
3. M3 明确授权实机签名/信任、受控私网接口、TLS pin/撤销、端到端无害演练；不授权真实引擎或费用。
