import 'package:material_ui/material_ui.dart';

/// View preferences without destroying the current chat or mutating host state.
class AxisPreferences extends StatefulWidget {
  const AxisPreferences({
    super.key,
    required this.english,
    required this.mode,
    required this.onLanguage,
    required this.onTheme,
    required this.isMac,
  });
  final bool english, isMac;
  final ThemeMode mode;
  final VoidCallback onLanguage;
  final ValueChanged<ThemeMode> onTheme;

  @override
  State<AxisPreferences> createState() => _AxisPreferencesState();
}

class _AxisPreferencesState extends State<AxisPreferences> {
  late bool english = widget.english;
  late ThemeMode mode = widget.mode;
  String tr(String zh, String en) => english ? en : zh;
  Widget shortcut(String label, String keys) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 6),
    child: Row(
      children: [
        Expanded(child: Text(label)),
        const SizedBox(width: 12),
        Text(keys, style: Theme.of(context).textTheme.bodySmall),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final modifier = widget.isMac ? '⌘' : 'Ctrl+';
    return AlertDialog(
      key: const ValueKey('axis-preferences'),
      title: Row(
        children: [
          const Icon(Icons.settings_outlined, size: 22),
          const SizedBox(width: 10),
          Expanded(child: Text(tr('设置', 'Settings'))),
        ],
      ),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                tr('外观', 'Appearance'),
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 8),
              DropdownButtonFormField<ThemeMode>(
                initialValue: mode,
                decoration: InputDecoration(labelText: tr('主题', 'Theme')),
                items: [
                  DropdownMenuItem(
                    value: ThemeMode.dark,
                    child: Text(tr('深色', 'Dark')),
                  ),
                  DropdownMenuItem(
                    value: ThemeMode.light,
                    child: Text(tr('浅色', 'Light')),
                  ),
                  DropdownMenuItem(
                    value: ThemeMode.system,
                    child: Text(tr('跟随系统', 'System')),
                  ),
                ],
                onChanged: (value) {
                  if (value == null) return;
                  setState(() => mode = value);
                  widget.onTheme(value);
                },
              ),
              const SizedBox(height: 10),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(tr('使用英文界面', 'English interface')),
                value: english,
                onChanged: (value) {
                  setState(() => english = value);
                  widget.onLanguage();
                },
              ),
              Text(
                tr(
                  '外观与语言设置本次打开有效。',
                  'Appearance and language apply for this launch.',
                ),
                style: Theme.of(context).textTheme.bodySmall,
              ),
              const SizedBox(height: 16),
              const Divider(),
              const SizedBox(height: 16),
              Text(
                tr('键盘快捷键', 'Keyboard shortcuts'),
                style: Theme.of(context).textTheme.titleMedium,
              ),
              shortcut(
                tr('复制 / 粘贴 / 剪切', 'Copy / Paste / Cut'),
                '${modifier}C / ${modifier}V / ${modifier}X',
              ),
              shortcut(
                tr('全选 / 撤销', 'Select all / Undo'),
                '${modifier}A / ${modifier}Z',
              ),
              shortcut(tr('打开设置', 'Open settings'), '$modifier,'),
              if (widget.isMac) ...[
                shortcut(tr('搜索项目与会话', 'Search projects and chats'), '⌘F'),
                shortcut(tr('在输入框发送消息', 'Send from composer'), '⌘Enter'),
              ],
              if (widget.isMac)
                shortcut(
                  tr('退出客户端（不停止主机）', 'Quit client (host continues)'),
                  '⌘Q',
                ),
              shortcut(tr('关闭对话框', 'Close dialog'), 'Esc'),
              const SizedBox(height: 6),
              Text(
                tr(
                  'Ctrl+C 在终端中表示中断程序。天枢目前尚未接入终端，因此不绑定此操作。',
                  'Ctrl+C interrupts a terminal program. No terminal is integrated yet, so Axis does not bind it here.',
                ),
                style: Theme.of(context).textTheme.bodySmall,
              ),
              const SizedBox(height: 16),
              const Divider(),
              const SizedBox(height: 12),
              Text(
                tr('关于天枢', 'About Axis'),
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 6),
              Text(
                tr(
                  '本地演练版本 · 模型调用 0 · 不读取真实工程。不在此处配置账号和 API Key。',
                  'Local demo · 0 model calls · no real project access. No account or API key setup here.',
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        FilledButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(tr('完成', 'Done')),
        ),
      ],
    );
  }
}
