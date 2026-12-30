# Local chat preview · 本机单轮生产意向（未注册或启用）

这是独立 C API 的第一阶段，不是正式聊天入口、不是另一次固定答案实验。用户已明确不重复先前 QA，因此没有实际调用模型、用户 prompt、读取权重、启动 helper 或修改应用。旧 `local_model_inference.c` / `local_model_policy.h` / 固定42 QA 及两次真实质量失败记录完全不改。现有 Ollama `tags` 仍只作目录观察；可变名称 API、云端或外部额度不作为本路线或 fallback。

## 固定身份、输入与文字输出

新 `services/host/native/local_chat_contract.{h,c}` 只接受显式 `AXIS_CHAT_PROFILE_LIGHT`、官方 GGUF 491,400,064 bytes / SHA256 `1d9614638d18024d0fbb36575a15f1302a3adf044df10345688ec4f6e1c4ff32`。不接受 Ollama name、7B、任意路径、自动选择或下载。`input_digest` 必须是精确 64 lower hex，实际 native 调用会冻结 prompt bytes 并重算 SHA256，确认与本次批准 digest 一致。上层将 request/approval/project/session/actor/journal/modelDigest/inputDigest 和 signed manifest 作为同一授权绑定，不允许透传 renderer 的信任布尔值。

- 单条非空 UTF-8：≤1024 bytes 且≤512 UTF-16 units（覆盖多字节/emoji），拒绝 malformed/overlong/surrogate/NUL、C0/C1（普通制表/换行例外）、bidi override/isolate、BOM、纯空白和 `<|`/`|>` 保留角色标记。没有文件/上下文/历史自动读取、工具调用、命令、附件、URL访问或模型运行时选择参数。
- Qwen ChatML 固定前缀和后缀分别 tokenized `parse_special=true`；**用户 segment 独立 tokenized `parse_special=false`**，再由真实 vocabulary 拒 control/EOG/reserved/user-defined/unknown/unused token；不把原始 user text 拼进 Jinja/模板。先用旧固定合成字符串核对已知 Qwen exact template（不生成、不是将实际 QA 判为通过），再由三个明确 segment 构造一次 bounded context。固定 prefix/suffix 与 literal segment 的分段 tokenizer 可能比整串 tokenization产生不同边界；测试确保边界不跨权限，真实模型表现仍待本人批准的部署验收。
- 最多256输入 tokens（含模板），512 context，2 CPU threads，batch≤128（按片 decode），128输出 tokens、8192 bytes及2000 UTF-16 units。后者与当前真实 Dart history 的单消息长度一致。输出只在完整 UTF-8、非空、无保留控制、当前授权与资源/FD仍确认时给出，附 SHA256。只两种真实终态：提前实际 EOG 或完整达到 token limit 的 `AXIS_CHAT_LENGTH`（明确截断，不能伪装 EOG）。零 token、非 EOG 提前停止、矛盾 EOG、超字节/字符、非法UTF8/控制或任何未知失败均清空输出为 `AXIS_CHAT_UNKNOWN`，不返回部分笔记或伪答案。C 输出是可记录的纯数据，不自动执行生成文本中的内容。

## 实际 native API 与批准边界

`local_chat_inference.{h,c}` 是生产意向的实际 llama.cpp C API，暂不链接任何 App/host/worker。仅编译 LIGHT profile，默认7B编译拒绝；复用保持不变的 `axis_available_memory` / `axis_hash_model_fd`（须同一 LIGHT build）。调用方必须是新独立签名无网络 helper、由可信 launcher 核验固定完整 bundle manifest、本人明确一次 run、可信原生单文件选择、独立 receiver 五项实际拒绝和零额外流量，设置自己进程 CPU soft≤90/hard≤100及实际120秒单次 SIGALRM，提供同步可信 current_authority 回调（精确 request/digest/receipt/heartbeat；不得使用 renderer bool、不能重派）。没有这些条件 API 拒绝，不把 fake guard 当授权。

函数再次核验实际进程 sandbox true、user-selected read-only、拒 network/client/server/inherit、宽文件权限、部分 Mach/AppleEvents exceptions 和代理环境；无真实网络 probe 在 C 中启动，不能用 entitlement 检查替代实际 receiver 或证明所有IPC均隔离。固定 CPU plugin 从自己的 CFBundle `Contents/Resources/CPU/libggml-cpu-apple_m1.so` 资源派生，检查 canonical path/owner/regular/nlink，签名manifest由可信 launcher 另行核实；不接 caller backend path。只 CPU、无工具、无子进程、无 GPU 或 load-all backend。任何预检或已进入一次 model-load 流程后的失败不重试；原生 process single-use，保留只读 FD、同 owner/dev/ino/size/mode/nlink/mtime/ctime，shared non-blocking lock，full hash before/after non-mmap/non-lazy load。再次检验 raw weight + runtime/OS reserve，逐 decode callback 检查硬 alarm/CPU、资源和当前 receiver/FD，进程 CPU/wall cap 依赖上述 dedicated helper 正确安装。资源估计、保守 footprint 和 advisory lock不能证明硬OS内存上限，也不能对抗恶意同UID写者。日志回调 silent，无prompt/answer/路径/权重数据打印。清空临时prompt/token/piece与失败result；不宣称清除所有引擎内部缓存或OS交换文件。

## 核验与下一真实交付门

`node --test tests/native_local_chat_contract.test.mjs` 使用纯 fake tokenizer/固定非私密字符串验证 prefix/user/suffix flags、保留控制、边界、UTF16/UTF8、分片、EOG vs length、超限清空；实际 C 源对现有本机精确 llama/ggml headers `clang -fsyntax-only`，7B默认编译失败符合设计。**没有链接、运行模型或实际Qwen tokenizer/输出验证。**

下一步应是生产意向独立 local-only 权威 journal/host adapter 和 native signed launcher 的一次完整用户旅程，而非再增加假模型：精确一次授权、同一 SQLite user/assistant/receipt/event 原子日志、崩溃/未知不自动重发、固定模型/manifest/digest、权限与隔离 runtime 最终核验。当前正式 V1 远端 demo 尚可读所有演练项目，真实 prompt 不得写入该开放范围；独立 local-only preview runtime 禁用一切远端路由，正式项目 ACL/迁移另行决定。实际新单轮使用本人明确批准的非私密短文本、模型身份/资源/无网运行态/签名/receiver全部通过后才运行。旧固定42失败不可重写为成功，也不因新聊天测试降格原验收。现阶段不承诺用户能直接使用产品聊天。

## 第二阶段：独立真实 SQLite 本机聊天权威日志（合成 adapter 尚未接原生）

`services/host/native_local_chat_journal.mjs` 是显式 `previewOnly` 新 private runtime（0700 / DB 0600，canonical path、owner、dev/ino/nlink、持久 journal/runtime/manifest 一致核对），没有接收已有用户 DB/path 或远端网络/文件/工具权限。使用普通 AxisStore 创建新私有 v2 seed（唯一预览 project/session），随后在**该新库**单事务写 v6 `local_chat_preview_v1` marker 及记录表；普通 AxisStore 明确拒 v6。独立 SQLite adapter 复用实际 WorkbenchStore message/capacity/keyset history 规则，只接受可信进程内 owner/read capability，同库权威数据。初始演练 greeting 在这个新预览会话中明确改标 `system`，不是AI。当前工厂只允许 `evidenceMode=synthetic_local_chat_adapter`；不能由字符串切成 real engine/真实已验签运行。实际服务源码需后续接既有 native 签名/权限/接收器证明，不能将此工厂凭据用于生产。

- 批准绑定精确 runtime/instance/journal/actor/project/session/requestId/approvalId/固定模型profile+id+size+digest/manifestDigest/inputDigest；input 与第一阶段 C 同类 Unicode/长度/保留标记限制，且 hash 必须一致。明确 approve 时一次事务保存原 prompt user message、事件、唯一 approval/request和seq link；明确 reject 只记元数据 terminal，不存 prompt 或创建 assistant。拒绝重复/错scope/额外对象。不向 remote bridge 暴露，不给 phone token，原 V1 用户工作台不受影响。
- 持久 `prepared → dispatch_committed` claim + 随机 nonce，先提交再给不可重用的进程内 capability；随后单次持久 ticket burn，只有可信 adapter ticket 取得精确已批准 prompt。重新打开 journal 使旧 capability/instance 失效；已claim未确认变 `unknown`，未claim变 `not_dispatched`，原 key 只读核对，不重派、不自动重播。
- terminal 在同一个 `BEGIN IMMEDIATE` 中核对 exact scope/ticket/generation/nonce/receipt 元数据、output digest/UTF8/UTF16/字节、EOG或length/token数。合法的**合成适配器**输出作为实际同库 assistant message 保存，同时提交终态、事件及唯一 message/event seq link。事件/回执只存metadata/digest，不含输出正文；历史读取时验证同一message及link/digest，返回有界 exact session page。无效/取消/未知只写固定 system 状态，不写原始错误或候选生成内容。末尾link trigger失败整事务回滚；持久结果无法返回时报告unknown不假认提交、原claim留待重新打开查证。500条会话预留每个已批准 user+terminal，另1000请求上限（拒绝也计），不吞已有终态。
- `node --test tests/native_local_chat_journal.test.mjs` 实际临时SQLite覆盖合法合成回应、EOG/length、跨scope/拒绝/late/重复、输入及输出形状/摘要、准备和末尾link故障整事务回滚、重新开库未知恢复、105消息分页及硬容量预留。当前 `reopen` 是同一私有工厂模拟 host instance 重开（实际 SQLite close/open、instance/epoch 变更），并非进程崩溃后通过正式 manifest 查找运行库；factory close 清理自己的临时库。后续 production-intended preview launcher 需实际独占锁/私有运行目录身份与跨进程 restart/recovery、真实 native adapter/HMAC/API 和桌面UI，批准后才可真实本机短文本验收。未调用实际模型、读取真实聊天或修改用户运行库。
