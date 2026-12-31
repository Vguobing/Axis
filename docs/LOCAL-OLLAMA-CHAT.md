# 本机 Ollama 对话接入（0129 候选源码起点）

用户目标：不再停留在固定回执，应能选实际模型、发送真实问题、看到模型来源和记录。2026-12-31 16:10 独立只读盘点发现本机安装 Ollama.app，127.0.0.1:11434 有本地 daemon；本次未查询真实模型目录、访问权重、账户/密钥或执行推理。相比等待独立原生签名 helper，本机 Ollama 可作为首条真实服务接入候选。官方 [Ollama quickstart](https://docs.ollama.com/quickstart) 也支持云端模型，因此“本机端口”和本地 catalogue 不代表保证离线。官方 [FAQ](https://docs.ollama.com/faq) 描述 local-only 及 OLLAMA_NO_CLOUD=1；更改已有 daemon 配置或重启不属于本源码切片，且单独环境变量不是 OS 隔离的证明。外部登录及配额另门，不能自动路由付费。

本次 `services/host/local_ollama_chat_adapter.mjs` 仅新建自有随机回环合成服务器 fixture，生产 factory 始终抛出 `local_ollama_isolation_unverified`。复用既有 inventory parser，固定 `POST /api/chat`、nonstream、单个短 prompt、不带工具、私有短运行 scope+approval+request+模型 name/digest+新鲜观察+输入 SHA；一个 opaque ticket 一次尝试，刷新观察失效，拒外供 endpoint、重复 request/并发 ticket。响应严格限制 framing/JSON/UTF-8/体量/model/terminal/roles 和 max 128 tokens；发送后任何歧义、超时、重定向、错误模型、工具结果等均 unknown、不重发。输出明确 synthetic_loopback_service provenance，并非真实模型证据，内存 fixture 不是权威 journal。根 `node --test tests/local_ollama_chat_adapter.test.mjs` 11/11，使用自建回环合成测试；未连接现存 Ollama 权重或登录账户。

下一最短实际闭环：在单独受控的本机 Ollama runtime（已固定来源 executable/profile、无云回退/代理/密钥、可验证 egress 隔离及固定模型）上建立 native/local 受信 capability，先通过只读 inventory 身份门；严格独立持久 journal 的原子 approve→claim/burn→dispatch→terminal 与 unknown 恢复后，再加 UI 的本机 provider/test/明确选择/真实进度。最后以用户另行同意的非私密短 prompt 仅一次实测。不读取/更改现有 daemon 私有配置、不重启已有用户服务、不用本机端口当作授权、不双写或伪造权威历史。
