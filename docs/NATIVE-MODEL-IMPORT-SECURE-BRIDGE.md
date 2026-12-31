# Model & Services：真实选文件到登记/启停的受信原生桥

## 当前状态（2026-12-31，候选）

普通工作台真实模型显示、回执恢复、候选 profile 跨进程读回、固定已批准模型注册与真实自有服务启停均实测。设置“模型与服务”只读、目录未测试不可选、额度未知；不显示未接的按钮。实际生产 App 尚无模型导入/启停通道。安全文件授权、wire、同行 seal、registry 的真实 FD lane 按以下边界保持关闭，合成通过不等于授权。

## 用户流程（能力经过真实核验后）

1. 用户点“添加模型文件”，原生 NSOpenPanel 仅选择一个 GGUF 普通文件。确认显示安全名称、字节数和将复制到 Axis 私库；原文件只读、导入不启动。用户取消则无外部 mutation。
2. 原生读权限仅在短 lease 内，校验 owner/单链接/类型/尺寸/格式头，前后精确文件身份；后台流式复制/哈希/空间检查，取消、超时、源变化必须明确结果，未知只查询原 receipt；不假造加载百分比或内存/模型可用。
3. 已准备好的模型仅登记为未测试，不因为模型目录、manifest digest 或 GGUF header 等于真实能力。启动独立动作：固定签名 runtime 验证真实 weight SHA/size/资源，真实 ready 后选该模型，未测不能选。后续正常桌面会话继续唯一权威 journal。
4. 停止本机服务只停止 Axis 自己管理的实例，不杀其他 Ollama；待生成或未知阶段不得用停止服务冒充单次取消。真实取消要精确绑定原 request 和持久回执。关闭窗口不等于停止后台工作；再次启动恢复既有已验证 profile、会话、身份，未知结果不重发。

## 工程连接和验证顺序

- 原生 `AxisLocalModelFileGrant.swift`：短期一次性 scope、只读 FD + CLOEXEC、精确到期/cancel/变化，固定安全返回。无 UI 入口或真实 OS picker 激活。
- `AxisLocalModelImportWire.swift`：有界 canonical ASCII wire、固定 register-local-gguf、actor/host/runtime/instance/journal/registry/intent/nonce/时限/摘要；传递 FD 元数据而非 path、bookmark、token；接收端独立 F_GETFL 只读及 fstat/hashes；accepted/postvalidate/commit，未知终态无重发。wire摘要非签名或授权。生产 begin 仍 peerNotVerified。
- `AxisNativePeerSealContract.swift`：与更新签名 trust domain 不混用；独立 publisher 公钥信任根，签署 canonical detached manifest（用途/协议摘要/构建/Team/bundle ID/CDHash/角色/时限/平台）；避免双方互嵌 CDHash 的循环依赖。生产不可提供 caller key，当前恒 publisherUnavailable；真实信任应绑定签名实包、安全发布者、macOS 原生同行 identity。不能只凭 PID、同 UID、路径或布尔值判定。
- `local_model_artifact_registry.mjs`：owner 一次明确 filePath QA 与合成 descriptor transfer 共用核心；真实 descriptor lane 当前默认拒，合成 registry 独立 schema/brand、不得走实际模型执行。已确认 native broker、独立只读访问模式和文件身份后，才能在受信 in-process owner 层移交 FD 并复用该核心。
- **集成关**：先完成独立签名最小 callback/owner-broker fixture；OS code signing requirement 在 inactive XPC 连接生效，封装 private endpoint，不开放 public Mach/普通同 UID socket；双方严格绑定签名清单摘要。Native 选择器 scope内以 XPC FD/私有继承管道将只读 descriptor交给经过认证 owner；owner 再独立校验，流式哈希、写入已授权私库、最终原子注册/receipt。未验证的身份、端点、签名、权限、nonce、expiry 或无完整文件证据均 fail closed。不能共享凭据/文件路径或临时将旧签名 gate 打开。
- 实际验收四级：source/typecheck → 合成文件与密码学 wire → 真实签名 OS XPC/FD 转交（无实际用户模型）→ 用户实际选择文件/入库与启停。最后才让普通设置展示有真实作用的入口；生产数据与正式应用仍需独立迁移、签名、公证、AX、系统隔离和用户审批。

## 所有者配合（集中，不催）

准备好独立签名试验后，需所有者在 Xcode 确认已有合法 Team/Personal Team并同意固定 scope 的签名测试，不能索取 Apple 密码/验证码、证书私钥或自行购买；具体 profile、publisher公钥及签名能力需实证。此门与外部账户、手机及许可证选择分开判断，就绪后再合并请本人处理；参见 [签名清单](NATIVE-LOCAL-PROVIDER-SIGNING-GATE.md)。正式许可还须 [根 LICENSE](LICENSE-DECISION.md) 本人决定。现阶段继续不使用 Work/Codex 或外部付费 API。
