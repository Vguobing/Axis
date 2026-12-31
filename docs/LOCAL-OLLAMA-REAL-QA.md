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
