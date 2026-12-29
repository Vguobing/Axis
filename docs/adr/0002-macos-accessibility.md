# ADR 0002 · Mac 原生凭据输入及只读文本语义

状态：采用；2026-12-29。

实际原生连接时多次在主机成功配对后 FlutterMacOS AccessibilityBridgeMac 中 startEditing 抛出 NSInvalidArgumentException，导致 SIGABRT。焦点切换及保留安全文本框未能解决。改用原生 AppKit NSSecureTextField 的 MethodChannel，临时测试码在 AX 中显示为 secure text；不存磁盘、不改 SDK。不直接禁用无障碍。进一步将审批动作 UUID、确认摘要和配对码只读 SelectableText 改成普通 Text（SelectableText 内部为 EditableText，避免只读内容走编辑桥）。Mac 实际窗口的配对、显示、拒绝 A=0、批准 B=1、同步及断开已通过；原生自动化还未在最终修复后复跑。详见 work-log/2026-12-29.md。

注意这并非证明所有 Flutter Mac 无障碍问题都被消除。不要恢复会触发该崩溃的只读编辑控件而不做实机回归。iOS 凭据输入仍使用 Flutter 表单，已编译未运行模拟器。适配层只在 macOS；共享 HTTP 与审批逻辑不变。\n