# DeepSeek 原生安全输入 · 账户绑定（隔离源码）

本页及 services/host/native/AxisDeepSeekSecureEntry.swift 为独立 macOS AppKit 组件，**没有注册正式 app/host/helper、未展示窗口或启用真实输入/账户**。不需、也不应在聊天、Flutter、IPC、网页表单或日志里向用户索取 key。当前缺真实签名的 app-private 凭据组及可信 host→native attempt/receipt IPC；默认不能创建正式 vault。等待另行审查与用户明确授权，后续只让本人在 native 安全输入字段输入自己新建的 key。服务商 key 可能具有付费能力；保存和余额用途授权不等于模型调用、订阅额度、充值或费用授权。

## 未来显式使用流程

1. 经过本地管理员真实授权的 registry pending attempt 与当前 owner、随机账户 Ref、runtime/journal、credential epoch、attempt 到期、本地授权到期精确绑定。由 trusted native caller 传给已配置私有 vault；未配置/错误 scope/过期不展示输入。不得从打开详情、默认 provider 或历史 CLI 状态自动创建 attempt。
2. 用户显式打开原生 sheet（非 Flutter 通道），中/英文解释本次仅保管新 key，显示完整账户、owner、scope、代、尝试和期限。NSSecureTextField 隐蔽输入；程序不读剪贴板、不读取既有 CLI/keychain 项。确认按钮独立，无 Return 自动提交。取消不提交。
3. 明确点击确认后，安全字段提交当前值、立即清空 field editor 与 control，并禁用重复提交；私有 native worker 调用既有 vault 的 prepare 后 confirm → provision → verifyNativeBinding。原生临时 String/Data 不能声称已可证明 RAM 零化；不得记录、外传或保存到普通文件。
4. 成功回执仅为 exact native metadata（不含 key/digest/Keychain tag/引用/金额），可信 host registry 仍需核对 pending attempt 和真实 local consent。它不是 provider 登录或余额验证。另一次明确余额查询才允许私有 native broker 固定 GET。
5. 当前 sheet 仅一个不复用 handle。实际前台 app 退到非活动、父窗口关闭、应用退出、取消、明确到期或时钟异常均清空字段和取消精确当前尝试；main runloop common-mode timer 结合墙钟和单调时钟，提交前/回执后再检查。若已进入 native 保存阶段，取消/过期只能报告保存结果未确认；OS add 可能已提交。不自动重试、不更换账户、不删除或重新保存；迟到/异 scope receipt 不会回写。关闭后只清理该次 metadata，不能取消别的账户。后续 host 还须同步取消 registry attempt，并为未知保存提供专门的显式查证/清理流程。

## 证据和剩余门槛

bash scripts/native-deepseek-secure-entry-test.sh

测试使用 fake entry worker 和真实 vault wrapper + fake item API，编译/链接实际 AppKit 源码（warnings-as-errors）但从不实例化 AppKit sheet/NSApplication 或真实 Keychain。覆盖未启动无 I/O、准确 handle/确认、错 scope、超期和回拨、主动取消、提交进行中取消/超期结果未知、迟到/错 receipt、exact metadata 以及实际 vault wrapper 的 fake 保管闭环。仍需实际签名/私有组审查、native 安全窗口视觉/键盘/生命周期可访问性验证（尤其系统编辑器行为和实际输入/清除）、trusted IPC 及明确的个人真实授权，**不得据此宣称真实账户接入或余额可用**。
