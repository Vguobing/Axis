# 本机 Ollama 对话接入（0129 候选源码起点）

用户目标：不再停留在固定回执，应能选实际模型、发送真实问题、看到模型来源和记录。2026-12-31 16:10 独立只读盘点发现本机安装 Ollama.app，127.0.0.1:11434 有本地 daemon；本次未查询真实模型目录、访问权重、账户/密钥或执行推理。相比等待独立原生签名 helper，本机 Ollama 可作为首条真实服务接入候选。官方 [Ollama quickstart](https://docs.ollama.com/quickstart) 也支持云端模型，因此“本机端口”和本地 catalogue 不代表保证离线。官方 [FAQ](https://docs.ollama.com/faq) 描述 local-only 及 OLLAMA_NO_CLOUD=1；更改已有 daemon 配置或重启不属于本源码切片，且单独环境变量不是 OS 隔离的证明。外部登录及配额另门，不能自动路由付费。

本次 `services/host/local_ollama_chat_adapter.mjs` 仅新建自有随机回环合成服务器 fixture，生产 factory 始终抛出 `local_ollama_isolation_unverified`。复用既有 inventory parser，固定 `POST /api/chat`、nonstream、单个短 prompt、不带工具、私有短运行 scope+approval+request+模型 name/digest+新鲜观察+输入 SHA；一个 opaque ticket 一次尝试，刷新观察失效，拒外供 endpoint、重复 request/并发 ticket。响应严格限制 framing/JSON/UTF-8/体量/model/terminal/roles 和 max 128 tokens；发送后任何歧义、超时、重定向、错误模型、工具结果等均 unknown、不重发。输出明确 synthetic_loopback_service provenance，并非真实模型证据，内存 fixture 不是权威 journal。根 `node --test tests/local_ollama_chat_adapter.test.mjs` 11/11，使用自建回环合成测试；未连接现存 Ollama 权重或登录账户。

下一最短实际闭环：在单独受控的本机 Ollama runtime（已固定来源 executable/profile、无云回退/代理/密钥、可验证 egress 隔离及固定模型）上建立 native/local 受信 capability，先通过只读 inventory 身份门；严格独立持久 journal 的原子 approve→claim/burn→dispatch→terminal 与 unknown 恢复后，再加 UI 的本机 provider/test/明确选择/真实进度。最后以用户另行同意的非私密短 prompt 仅一次实测。不读取/更改现有 daemon 私有配置、不重启已有用户服务、不用本机端口当作授权、不双写或伪造权威历史。

## 2026-12-31 17:02 · 运行时、权威记录与模型 UI 并行验收

- 实机已安装 Ollama 0.40.26，独立读-only `codesign --verify --strict` CLI 与 app strict/deep 在实际权限环境均通过；CLI `ai.ollama.ollama` / Team `3MU9H2V9Y9` 与 Apple anchor + 精确 ID/Team requirement 相符。sandbox 内仅验证时报无效的假阴性已由真实核验排除。现有用户 daemon/配置/模型没有被更改或调用；查得 Docker CLI 但 daemon 未可用，也不启动容器或下载。真实防外连的临时运行环境尚未证明，`OLLAMA_NO_CLOUD=1` 是功能开关而非 OS egress proof。旧 AppKit 的严格 sandbox-exec 测试曾在 main 前 SIGABRT，不拿这一结果宣称可直接用作 Ollama。不得为追求速度隐式改全局网络/VPN、原服务/凭据或访问真实模型数据。
- `ollama_runtime_preflight.mjs`/`ollama_runtime_fixture_child.mjs`：独立新临时 HOME/models/tmp、固定 allowlist env（无用户凭据/代理）、loopback 子进程、bounded `/api/version` 与所有者生命周期/超时清理，根 3/3 合成通过。没有真实 Ollama 运行，production hard-deny。
- `local_ollama_chat_journal.mjs`：实际新私有临时 SQLite、精确 owner/read scope + approval/request/模型/输入/实例/观察绑定，单一 approve/user→claim→持久 burn→合成 adapter POST→终态与助手回复同事务。预备/claim重开为未派发、burned→unknown，真实在途合成 HTTP 重开拒迟到结果和重复执行，写助手失败回滚、只有 user，根6/6。仅 fixture 运行，持久 reopen 是本进程重开，不冒充实际进程恢复或正式权威；未来接主机唯一 journal 或清晰的单一独立预览 authority，不双写。
- 独立 QA 对照 [Ollama v0.40.26 API 类型](https://github.com/ollama/ollama/blob/v0.40.26/api/types.go)、[chat](https://docs.ollama.com/api/chat)、[thinking](https://docs.ollama.com/capabilities/thinking)，合成传输固定 num_ctx=1024、num_predict=128，精确支持可选 bounded prompt_eval_cached_count，拒远端 metadata/思考/tools/错模型、非终态。真实冷启动需独立90–120s明确时限，不能用合成 ms deadline。首个明确固定轻量非 thinking 模型需实际 tags/show 证据；`think:false` 并不普适。合成 adapter 15/15、journal6/6、runtime3/3、版本1/1共25根验证通过；实际未发 prompt。
- UI/UX 专责：macOS 底部本机状态 hover、目录页顶端、候选行均清楚表述「模型对话尚未接入 / 读取本机目录 / 未测试、暂不可选」，实际额度仍未知；无假按钮、无结构/焦点或 API 变更。根固定临时归档 targeted 14/14、analyze0；专员深浅色合成截图通过，这不是当前 0128 实装 UI 或实际模型接通。

### 反审查：下一真实阻塞而非更多无关 fixture

正式产品要区分本机服务模式（用户选择、官方 local-only 功能开关、精确由应用管理的独立 runtime/model/proof）与经过 OS 级出口隔离的高保障运行模式；后者不能凭 OLLAMA_NO_CLOUD 伪称已完成。若暂不能建立 OS egress 隔离，只有在用户明确批准**单次、非私密、无外部账号/额度的独立服务测试**且明确知晓此限制时，才能在已验证的模型及 official local-only 运行环境上提出该受限测试，不得强启现有 daemon 或将测试模式标为完全离线生产能力。先检查 exact owned daemon/version/本地-only 启动日志、仅该已审批模型的 model identity、独立单权威 journal 与 UI 真实状态；不满足即不发送。任何失败未知保持一次并停止，不另换模型或云端。下一次与所有者集中确认需要的最小权重访问、具体无隐私 prompt 及可信运行范围；不是账户密码或额外付费。若此路无法成立，继续原生签名无网络 helper 备选，并明确需 Apple 签名的实际阻塞。目标不是增加 fixture 数量，是尽快验证真实模型一次问答与历史重开。

## 18:14 · 实际非私密本机问答独立成功

已按用户明确许可完成一次真实本机 Ollama Qwen 0.5B 问答，已验证官方禁云运行日志/独立回环/从精确 SHA 的本地 GGUF 导入/一次请求及临时 SQLite 重开一致；无云账号、无付费/外部模型 fallback、不改现有 daemon。真实模型产生73 token、stop，技术运行已证，回答未严格一句话、质量仍需优化；尚未进入正式 Axis 工作台、OS级出口隔离未证。本次实际可复核记录及守护式手动测试脚本见 [LOCAL-OLLAMA-REAL-QA.md](LOCAL-OLLAMA-REAL-QA.md)；生产 factory 仍关闭，下一项是使用已验证的真实受控路径实现正常用户入口/唯一日志和清晰错误处理，不堆重复模拟。
