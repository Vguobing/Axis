# 0129 · 一次已授权的 Ollama 实际本机问答

## 结论（2026-12-31 18:14 CST）

**真实模型运行路径已独立跑通，尚未连接正式天枢工作台。** 所有者明确同意本次非隐私问题并补充：本机模型可用于正常开发测试，未来各家云端账号登录由所有者亲自在对应界面处理。禁止把这解释为外部模型付费或账户操作的授权；不使用其 Work/Codex 额度、不隐式回退云端。

| 项目 | 实际证据 |
|---|---|
| 运行时 | 本机官方 Ollama 0.40.26，Apple anchor / `ai.ollama.ollama` / Team `3MU9H2V9Y9` strict 签名验证；单独拥有的进程和精确 127.0.0.1 动态端口 |
| 云关闭 | 独立空 HOME/models/tmp、明确 env `OLLAMA_NO_CLOUD=1`，实际启动日志 `Ollama cloud disabled: true`，现有 daemon 未触碰，无用户账号/凭据/代理配置继承。系统级 egress 证明仍未完成，不冒称绝对断网 |
| 选定模型 | 所有者此前下载的 Qwen2.5-Coder 0.5B Instruct Q4_K_M GGUF，491400064 字节，SHA256 `1d9614638d18024d0fbb36575a15f1302a3adf044df10345688ec4f6e1c4ff32`。仅从本机已批准文件复制至私有测试目录，导入独立 Ollama，未下载模型；实际 `show` 的 FROM 指向私有同 SHA blob；空模型目录到一个 local GGUF completion 模型，重新哈希验证 |
| 测试问题 | 仅一次「用一句话解释什么是 Git」；非私密、非工具/代码执行；无外部账户或实际云模型 |
| 技术结果 | HTTP 本机 `/api/chat` nonstream，一次请求，真实 assistant 非空回复，结束原因 stop，73生成token；在临时 SQLite 先持久 burn，再记录 completed，关闭重开同一条记录完全一致。不是工作台正式权威 SQLite |
| 内容质量 | 正确解释 Git 是分布式版本控制系统，但超过一句话且有不够准确的延展；技术闭环通过，模型质量部分通过，不拿一个结果替代通用质量评价 |
| 清理 | 只结束自己拥有的测试 daemon，移除私有临时权重/模型目录；现有 Ollama 服务与个人模型/账号不改。私有日志及非私密测试回执本地留存；不公开用户路径、运行日志、weights、临时 HOME 或凭据 |

实际第一次 preflight 也启动了独立本机服务、导入成功，但临时 manifest 文件数的假设与真实版本不符，明确 `dispatched=False`，没有执行问答；因此更换验证为实际 show FROM 路径与 SHA 固定 blob 的双重检查。第二次只发了这 **一次** 问题，成功后未重试。

## 可复核的手动 QA 入口

依据实际已运行脚本整理成 `scripts/ollama-real-once-qa.py`（将任意测试根参数换为内部新私有临时目录与显式手动执行选择；本次整理版本仅静态语法检查，没有重新执行实际问答）。它不是生产 capability 或正式隔离策略，不纳入自动 `verify.sh`，不得作为默认运行项。任何后续使用都需遵守本机模型授权、无隐私内容、一次请求/unknown 不自动重试和固定模型哈希，不更换外部 provider 或使用云模型。

```sh
# 仅明确开展本机真实QA时，选择用户已提供的固定SHA模型文件；不要用未知文件或用户业务 prompt。
python3 -B scripts/ollama-real-once-qa.py --model-file "$APPROVED_GGUF" --execute-approved-local-test
```

官方 [本机模式/禁云](https://docs.ollama.com/faq)、[GGUF 导入](https://docs.ollama.com/import)、[chat](https://docs.ollama.com/api/chat)。实际有意义的下一步是把受控 Ollama 路径和一次性权威记录接到正常 Axis 工作台及 capability→模型选择→实际问答→重开历史，整个用户场景实测。正式生产 sandbox egress、模型访问许可与错误恢复依旧需要验收；不能用该手动 QA 回执、synthetic journal 或布尔参数伪造真实生产能力，不能双写同一会话。

## 2026-12-31 18:25 CST：本机问答预览真实执行，但原生显示验收失败

- 公开主线：用户在 18:23 明确同意 15 次源码、测试、文档提交；已非强制推送并核验远端 main 为 `2b483fcad191359d148b07309694ebd27a193eef`。独立该快照全量 verify 退出 0：Node 408 PASS / 3 已知 SKIP / 0 FAIL，Flutter 399 PASS，静态分析 0，34 原生专项 PASS。未发布安装包。实际本机安装仍为 0128 / ac19566。
- 私有 0129 预览新源（尚未归入上述公开快照）：独立 owned Ollama runtime、严格回环响应协议、v8 隔离权威 SQLite preview host、独立 Flutter QA 页面。离线 host/runtime 10 项通过；Flutter 专项 3 项通过。普通正式 host 不打开该私有 v8 数据库。
- 独立 native Debug QA 只发送一次非隐私测试问题「用一句话解释什么是版本控制。」。真实模型 Qwen 0.5B 输出 32 tokens、stop；关闭并重开实际 SQLite 后，persisted=true，state=completed，userCount=1，assistantCount=1，dispatchCommits=1，completions=1，modelCalls=1，来源 local_ollama；owned host/runtime 已关闭。真实调用与记录通过。
- **原生 UI 验收失败，不能声称完整工作台已接通**：集成测试进程 exit 79，未完成；build 成功，但 Flutter run 报 foreground warning。独立 QA 崩溃记录确认主线程 SIGABRT，NSObject doesNotRecognizeSelector / AccessibilityBridgeMac::MacOSEventsFromAXEvent，未证实回复显示和刷新。不得重复上述已实际执行的逻辑请求。先以离线 fixture 或独立只读回执路径定位 AX 崩溃、验证原生显示，再进行新的受控测试，保留可访问性；不修改生产数据、安装或手机，也不声称 SDK 问题已全面修复。
- 下一步：专责 UI Agent 查明 crash 的最小复现与修复，根独立审查新源码与测试，继续接正式会话和可见模型选择。现有授权仅普通本机模型测试；真实云供应商登录由所有者本人集中处理。手机 1 月 1 日再调试。

## 2026-12-31 18:35 CST：原生预览 AX 修正与正式工作台接入路线

- UI 专责仅在独立预览改动：历史文字从 SelectableText 改为普通可访问 Text；发送前后保持 composer 可编辑 AX role 稳定，用冻结输入 formatter、原请求记录、发送门控而非反复切换 readOnly/disabled。无禁用系统/Flutter AX、无生产入口改动。三项离线回归及静态分析通过。
- 两轮无真实模型、无主机、无用户数据的独立合成 Flutter macOS QA：第一轮完成 65 秒原生语义渲染及主体断言，收尾因 SemanticsHandle 未及时释放失败；修复清理后二轮 180 秒超时，LiveTestWidgetsFlutterBinding.postTest !expectingFrame 断言。两轮没有新 AX 崩溃报告；共同出现 foreground warning。故原生 QA 仍 FAIL，并非证明崩溃已修复。仅保存最小修正、受控 fixture 与真实失败证据，不进入正式产品或新装机。此前实际本机回答及 SQLite reopen PASS 继续有效，不重复原请求。
- 下一步以真实正式工作台为核心，而非继续增加独立演练：先正常 UI 原生合成复验与帧交付诊断；必要时对已完成私有 QA 记录做严格只读回放，不启真实模型；新实际测试须新问题、独立一次请求。
- 正式路线（独立审查）：① 从单次 QA runtime 抽出新的受控本机多轮候选 adapter/controller，保留 no-cloud、签名/模型摘要、每请求独立 ticket、有限资源、超时/退出；不得把 QA 的 productionAllowed:false 直接改真。② 正式候选的唯一 Workbench SQLite journal：用户消息+burn 原子提交，回复+来源+事件+receipt 原子提交；审计迁移、备份、旧版兼容、远端 schema，私有 v8 不迁进正式库。现有 admin/session/project/model 实际授权，危险工具另审批。③ 复用正常 desktop composer、模型 picker、历史、provider usage；catalog 观察不代表可选；本机无额度显示未知。服务接口立即 accepted/pending、异步 refresh/recovery，不能等待 120 秒或 unknown 自动重试；先不开放远端真实写。④ 全新隔离正式候选正常 UI 实际至少两条不同 prompt、重连/重复 key/重启只执行一次、分页/来源一致、退出清理、旧库备份回滚；之后才考虑本机安装与逐家云登录、额度。所有真实登录由用户本人，手机明日集中。详主机、客户端相应源码，不因预览成功伪称正式接入。

## 2026-12-31 18:46 CST：正常工作台架构候选，两轮真实本机上下文成功

- 新独立候选 `local_ollama_candidate_runtime.mjs`、`workbench_local_candidate_journal.mjs`、`local_workbench_candidate_host.mjs`，仅显式使用固定本机模型文件启动。新 WorkbenchStore 复用权威 SQLite、候选 v9 单独 fresh project/session、普通正式 Store 拒绝；host proof+journal proof、精确本机 origin/actor/session、无远端/工具/账户/正式迁移入口。最多8轮、1/3/5/7条完整交替上下文、总上下文预算、单一票据单并发，超时或未知不重发；Runtime 仍 productionAllowed:false、OS出口和同UID peer隔离未证。独立根复验14项 PASS（7 runtime、5 journal、2 HTTP 路由）；新脚本 `scripts/local-workbench-candidate-smoke.mjs` 手动启用，不加入自动测试或生产。
- 实际运行新候选、固定已批准 Qwen 0.5B、官方 Ollama no-cloud、私有新实例与新库；HTTP HMAC/Journal proof、匿名拒绝、两次异步 accepted 均实测。第一问「请记住代号蓝星，回复收到。」→「收到。」3 tokens/stop；第二问「刚才约定的代号是什么？」→「刚才约定的代号是蓝星。」10 tokens/stop。每轮已明确完成后验证重复 POST 返回相同结算回执，modelCalls 与消息数没有增加；不是未知状态重试。
- **实际两问都完成，整体脚本退出1**：最后 readback 断言未通过，疑为 SQLite 行 null-prototype 与 HTTP JSON 普通对象严比较，已修为 JSON 值比较及阶段标志，未重复这两个已完成请求。独立关闭后 immutable 只读打开本次新库：v9 source=local_ollama、2 user/2 assistant、2 dispatch/2 completions、2 workspace message receipts、integrity_check=ok；每轮 input/output 摘要及 context_digest 均独立重算匹配（1/3 条消息）。因此真实多轮、实际上下文与关闭后持久记录 PASS；完整脚本及实际 HTTP 历史分页终点仍未 PASS，不声称独立进程异常恢复或正式工作台原生UI验收。自有服务已关闭，不动用户现有 Ollama daemon、安装或数据库。
- 普通桌面候选 UI 正在整合：候选 capability 通过显式测试构造与身份验证激活；旧产品默认拒、demo 不改语义；异步提交/读回+原请求元数据、真实来源验证、普通界面模型标签、无伪额度。用户 18:45 收到真实多轮进展；尚无登录或手机配合需要。下一步进行普通 UI 离线/原生非激活 QA，证据通过后用新的真实非隐私问题进行独立普通工作台端到端验证。不要重复已完成测试问题、不要把开发候选当作正式产品。

## 2026-12-31 18:53 CST：普通工作台候选 UI 与独立 Release 合成结果

- 在普通 `main.dart`、`axis_api.dart`、`workbench.dart`、provider status 增加默认关闭的候选路径；仅 macOS、显式构造开关、禁自动启动正式 host、注入隔离凭据/outbox、真实身份与 journal capability；原 demo 流保持。持久元数据先行一次 POST、异步 pending、GET/lookup 读回和来源摘要双验、未知不自动重发；同一消息相邻用户/回复、7字段/顺序/role、modelCalls 类型/计数严格校验。不将未接入的模型显示为可用/额度免费。
- 独立审查未见确认 P0；P1 两项（真实回复误用系统回执/缩写、确定发送前失败造成输入冻结）已修。真实回复明确 Qwen · 本机生成且保持原文；确定尚未提交且回读 outbox 无残留允许编辑，未知/有残留保留原意图。针对候选及原 demo 18 项通过，7文件 analyze clean（独立专责结果）。
- 独立非激活 LSUIElement 合成 Release（无 host、模型、网络或用户数据，AX 保持 enabled）在普通工作台完成两轮合成消息编辑/提交/读回，活跃73.2秒、33阶段、原生 updateSemantics 返回计数0→40、无新 SIGABRT；但 AX root=false、AXTree 报错、最终 exit7，故**原生无障碍门仍 FAIL**。后续仅解析严格性/测试增强的源码离线复验通过，未据此重建原生证据。正式安装不变。
- 下一步在独立非激活 Release 普通 UI 与实际已批准本机模型一次性执行新的两问，验证 UI 渲染真实原文、异步回执与只读重新连接；若失败保留真实结果，不重复。AX tree/VoiceOver 作为独立发布阻塞，不因聊天工作而宣称修复；无真实账户或手机操作。

## 2026-12-31 18:59 CST：普通工作台真实本机 UI 数据闭环通过，独立 AX 门未过

- 固定源码 59444ac，独立非激活 macOS Release QA（独立唯一 bundle、严格签名、app-sandbox+network.client 两项权限，实包摘要与构建模板双核验）；未安装/启动正式 Axis.app。用户已授权本机非隐私正常测试，实际临时 private candidate host、固定本机 Qwen 0.5B、官方禁云、独立新 v9 journal。令牌仅临时环境变量，未写入源码/日志/安装包。第一次 preflight 因抄写模板 SHA 不一致直接停止，未调用模型；独立 cmp 证明模板与构建副本一致，才开始真正测试。
- **真实普通工作台 UI_DATA_PATH_PASS**：两条不同逻辑问题（秋叶记忆、询问代号）各一次真实 POST；认证与 journal proof，两个用户输入与实际模型回复 MessageContent 原文、Qwen · 本机生成标签、确认回执和 outbox 清空均 true；第二次在真实 POST 返回后人为丢弃客户端回执（模拟，不是真实断网），仅通过 GET/lookup 确认；刷新和断开/重新连接均同 IDs、正文、输出摘要及渲染，posts 恒2、stateReads8、lookups5、outboxRemovals2。实测UI 10.069秒。
- 主机/数据库：实际关闭重开 audit persisted=true，completed、modelCalls/users/assistants/dispatches/completions 各2，tokens3/2、来源 local_ollama。关闭后的独立 immutable 只读 SQLite integrity_check=ok，重算每轮 input/output/context hash 均匹配，context_count 1/3；原有 Ollama daemon 未被本测试修改。两问的语义要求均未命中（first_ack=false、second_recall=false），说明该 0.5B 模型回答质量不稳定；数据链的真实传递和持久正确不等于模型答案正确。不能重发旧请求。
- **原生无障碍仍 FAIL**：实际 ui_pass=true、ax_pass=false、native exit9、wrapper exit2，AX启用/平台观察保持真，11阶段 native update-return 0→32，root=false；没有证明 VoiceOver、AXTree 完整性或真实用户环境无闪退。该结果与此前合成 73.2秒 exit7 是两个不同证据。正常用户 app 默认仍拒候选；已安装 0128 保持不动，0129 仍候选，不进行正式发版或云账号登录。
- 独立固定 59444ac 全量 verify.log：Node 435 total 432 PASS /3明确 SKIP/0 FAIL，Flutter409 PASS，静态 analyze 0，34 个原生专项脚本均到达最后一个 QR 脚本（末尾输出PASS）；外层 zsh 将 status 作为只读变量导致包装器 exit1，未记录原 verify.sh 退出码。单独复验最后纯合成 QR 脚本 exit0，其他步骤由 verify.sh set-e 串行到达最后项得到证实；不把包装器1描述为代码测试失败或整个包装器0。实际手机/VoiceOver不在这批自动测试范围。
- 下一步从已经跑通的正常界面真实能力抽出正式持久 runtime 配置、跨进程重启/退出、候选到正式库迁移备份（不直接打开用户数据），模型选择和能力/额度真实展示；AX专项独立修复与用户实际使用门槛，避免再以重复问答代替产品化。现有手机今日暂停，明天仅在构建/主机/联调条件准备好后集中请用户配合；登录各家模型本人处理。

## 2026-12-31 19:06 CST：持久候选 profile 跨进程只读恢复通过，模型设置真实只读切片

- 既有独立 v9 候选新增严格持久 profile：自建临时私有目录 0700、0600 token/descriptor/SQLite/锁，描述 HMAC 精确绑定原候选身份、scope、文件身份及模型权重；OS 跨进程锁和所有者 epoch；拒绝普通 v2 数据库、外来/篡改/符号链接、旧所有者清理、额外路径。候选 host 可显式传私有 profile reference（只 in-process owner handle，不出 HTTP），重启新 runtime 重新校验。关闭保留 profile，不承诺临时目录跨 OS 重启永久存在。无正式库迁移。
- 独立根复验 15 PASS，包括纯 model profile descriptor 5、精确 HTTP routes 2、journal 5、跨进程 fixture 3；实际子进程 fixture 中旧锁拒并发、精确 SIGKILL 未完成 burn 后恢复 unknown、原请求只读且不再执行、旧 owner 不删除新 owner、拒普通/伪造 profile。没有实际模型进程 SIGKILL；不能把合成崩溃恢复描述为实际模型崩溃恢复。
- **实际跨独立 Node 进程新本机问答+只读恢复 PASS**：用户授权固定本机 Qwen，新私有候选先提交一条新的非私密「海水通常是什么颜色？请用一个词回答。」完成，真实 modelCalls=1，旧 owned host 正常关闭；另一全新 Node 进程重新启动官方签名禁云 runtime、同 profile/token hash/journal/project/session、不同 instance，已存 message/provenance 摘要与历史分页一致、同旧回执。实际只读恢复后 modelCalls 仍1、没有新推理，两个 owned host 均正常关闭，整个 QA exit0；用户原有 Ollama listener PID1423 保留。脚本 `scripts/local-workbench-candidate-resume-qa.mjs` 手动明确 create/resume，不在 verify 自动运行。
- 独立模型描述合同新增精确权重 SHA+字节数/opaque reference/支持的签名 engine/资源约束；registry/catalog manifest digest 不等同权重身份，不授执行权/读取授权/额度。无路径、命令、URL、凭据、外部地址、生产旗标；目录仅观察；未添加实际文件选择/多模型/启停。生产网络出口、同UID无限制访问和子 runner 隔离仍待解决。
- UI 专责新增普通设置「模型与服务」：复用现有模型目录只读缓存、中文/英文、窄窗、键盘可达；真实候选明确 verified/pending/unknown 及来源；所连接身份不可核实则撤回 Qwen 名称，未测试不可选、未知额度不显示为0或免费；无虚假启停/添加按钮。26项候选/设置/widget回归、4文件 analyze 通过（专责证据）；未启动正式 UI、未连账号/模型，不代表原生 AX 新验收。后续根全量复验、可信原生文件选择/统一模型管理、正式用户数据备份迁移与真实账号登录仍独立门。

## 2026-12-31 19:11 CST：已登记真实 GGUF 到可信候选 runtime（无推理），下一步原生选择和账户

- 固定 ae721a6 独立完整 `scripts/verify.sh` 退出0：Node 443 total /440 PASS/3已知SKIP/0 FAIL；Flutter 414 PASS，analyze0，34个原生专项通过。此后未修改正式应用/用户数据。
- 独立 candidate registry 新源码：source regular owner、无符号/硬链接、GGUF magic/minimum header、8GiB上限/空间reserve、前后文件身份/大小/mtime/ctime、流式SHA256、私有0600/0700、无覆盖发布+SQLite index与OS锁、相同SHA去重/重开/防伪造；仅 owner in-process，非 HTTP/文件选择授权、非完整模型解析或执行。根九项合成/路由防伪测试 PASS；真实磁盘耗尽/变更竞争与硬链接发布中断恢复等仍未独立过。
- **实际用户已批准固定 Qwen 文件**流式复制/注册 SHA、491400064B 正确，registry 正常关闭重开，同 descriptor；通过内部可信 registry brand+profile ID/descriptorDigest 解析固定已核验权重，实际官方签名独立禁云运行时 ready，modelCalls=0、messages 0；整体脚本 exit0，随后自有runtime和registry关闭，源文件未修改。仅固定已测权重及资源界限可启动，其它导入资料保持 prepared_candidate、不授执行权限。手动脚本 `scripts/local-model-registry-ready-qa.mjs`，未开放真实 UI 选择/启动入口。
- 原生用户选文件的 app-scoped bookmark 不能授 Node 主机访问；下一关是用户明确 NSOpenPanel 只读选择、短租约、身份验证 broker/FD 受信传递（不把 path、bookmark、token 暴露给 Flutter/HTTP）；当前 XPC sealed loader 未接，功能入口继续不提供假按钮。
- [各家真实账户/额度实现路线](PROVIDER-LOGIN-PRODUCT-PLAN.md)：官方 SIWC 开源本地路径、DeepSeek余额、Claude身份登录与计费的区别、Gemini项目级限额，账号登录仍由用户本人，开发不使用其 Work/Codex/付费额度。正式前独立签名/Keychain与OAuth loopback gate，根 LICENSE及合规待本人必要时集中决策；不把仓库公开等同于已授权。

## 2026-12-31 19:18 CST：已登记本机模型实际启停、原生文件授权与OpenAI纯协议

- 新 `local_registered_model_supervisor.mjs` in-process candidate：仅 branded registry 与 exact profile/descriptor，独立自有运行时，status 只读、显式 start/stop intent一次回执、并发/重复不触发、启动未知不提供连接、idle stop 后同profile可明确重启；pending拒普通停止，明确 close 才收自有runtime、未知保留。已核实同历史 profile 的 terminal unknown 只允许 readOnly connection，底层 journal canSend=false，无重发。15min/8轮及固定已测权重与生产拒绝继续保留。根独立8项supervisor+6项registry合成通过。
- **真实启停/重启 QA exit0（零推理）**：复用上次已注册实际固定 Qwen 权重，受信启动 ready、同 intent 重复返回相同回执，HMAC/journal核验与 modelCalls=0；明确 idle stop、重复同 receipt、连接撤回；不同新明确 start，原 profile/journal/session/token identity、不同 instance 恢复、实际签名禁云runtime ready，modelCalls 仍0；明确 close 正常。未启动普通正式 App、未触碰现有 Ollama/实际账户或用户旧库。手动 `scripts/local-registered-model-supervisor-qa.mjs`，非自动 verify。
- `AxisLocalModelFileGrant.swift` 独立 native source-only：安全 scope/只读 FD nofollow/nonblock、owner regular单链接、大小/GGUF v2/3 header、文件身份变化复查、opaque 一次intent、墙钟/单调时限、闲置到期释放、取消与失败清理、固定安全显示，不返回路径/token/bookmark。macOS12目标编译/合成fixture通过；未弹 NSOpenPanel 或实际 PowerBox、未接 peer-authenticated XPC/FD handoff/registry，无法据此声明用户UI已能安全导入模型。
- `AxisOpenAIPlanSignInContract.swift` 官方本机 OAuth 纯协议：合法初始动态注册/返回账户绑定/PKCE、固定loopback、一次callback/state/nonce、时限取消与安全scope，pass只到 requiresVerifiedIDTokenAndIdentity，不授权真实账户。六组合成检查通过；无浏览器/监听/token exchange/JWT/JWKS/Keychain/实际账号或任何调用。签名/keychain与官方适用/根许可证门不变，provider路线另见 PROVIDER-LOGIN-PRODUCT-PLAN。所有者账号本人以后按明确能力集中登录。
- 两个新 native 合成脚本纳入自动verify做回归，手动实际QA不加入；根下一轮固定源码全量复验。新增根许可证决策备忘推荐MIT（未采用或授予，用户需以后明确选择）。仍未正式安装、发布、请求用户配合手机/外部登录。

19:56 更强候选准备：本机现存7B Q4_K_M，官方Apache2.0，独立固定7B实际owner注册入口与资源门源码/离线11项过，未读取整权重/启动/调用；内存观察约3.42GiB低于保守7.86GiB，必要时待用户空闲并复验。明确当前0.5B 数据路径真实但语义质量不保证，7B也未实测、保持不可选；下一真实验收需新问题/独立profile、不得重发旧请求。
