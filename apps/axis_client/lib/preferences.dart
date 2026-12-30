import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

/// Non-sensitive client appearance. Never contains host/session settings.
class AxisAppearance {
  const AxisAppearance({this.themeMode = ThemeMode.dark, this.english = false});

  final ThemeMode themeMode;
  final bool english;

  AxisAppearance copyWith({ThemeMode? themeMode, bool? english}) =>
      AxisAppearance(
        themeMode: themeMode ?? this.themeMode,
        english: english ?? this.english,
      );

  Map<String, Object> toMap() => {
    'version': 1,
    'theme': themeMode.name,
    'english': english,
  };

  static AxisAppearance? fromMap(Object? raw) {
    if (raw is! Map ||
        raw.length != 3 ||
        raw['version'] is! int ||
        raw['version'] != 1 ||
        raw['english'] is! bool ||
        raw['theme'] is! String) {
      return null;
    }
    final mode = switch (raw['theme']) {
      'dark' => ThemeMode.dark,
      'light' => ThemeMode.light,
      'system' => ThemeMode.system,
      _ => null,
    };
    if (mode == null) return null;
    return AxisAppearance(themeMode: mode, english: raw['english'] as bool);
  }

  @override
  bool operator ==(Object other) =>
      other is AxisAppearance &&
      other.themeMode == themeMode &&
      other.english == english;

  @override
  int get hashCode => Object.hash(themeMode, english);
}

abstract interface class AppearanceStore {
  Future<AxisAppearance?> load();
  Future<bool> save(AxisAppearance value);
}

/// macOS app-local preferences, not authoritative state or durable outbox.
class NativeAppearanceStore implements AppearanceStore {
  const NativeAppearanceStore();
  static const _channel = MethodChannel('axis/appearance');

  @override
  Future<AxisAppearance?> load() async {
    try {
      return AxisAppearance.fromMap(
        await _channel.invokeMethod<Object?>('load'),
      );
    } catch (_) {
      // An old/unsupported app or malformed visual preference is harmless.
      return null;
    }
  }

  @override
  Future<bool> save(AxisAppearance value) async {
    try {
      return await _channel.invokeMethod<bool>('save', value.toMap()) == true;
    } catch (_) {
      return false;
    }
  }
}

enum _SettingsSection { appearance, keyboard, guide }

/// View preferences without destroying the current chat or mutating host state.
class AxisPreferences extends StatefulWidget {
  const AxisPreferences({
    super.key,
    required this.english,
    required this.mode,
    required this.onLanguage,
    required this.onTheme,
    required this.isMac,
    this.storageFailed = false,
    this.appearanceListenable,
    this.appearanceFailureListenable,
  });
  final bool english, isMac, storageFailed;
  final ThemeMode mode;
  final ValueChanged<bool> onLanguage;
  final ValueListenable<AxisAppearance>? appearanceListenable;
  final ValueListenable<bool>? appearanceFailureListenable;
  final ValueChanged<ThemeMode> onTheme;

  @override
  State<AxisPreferences> createState() => _AxisPreferencesState();
}

class _AxisPreferencesState extends State<AxisPreferences> {
  // A standalone settings dialog (tests or another host) can still use
  // local state. In the product, the app-owned notifiers are the authority,
  // including a load or storage result arriving while this route is open.
  late AxisAppearance _local = AxisAppearance(
    themeMode: widget.mode,
    english: widget.english,
  );
  AxisAppearance get appearance => widget.appearanceListenable?.value ?? _local;
  bool get english => appearance.english;
  ThemeMode get mode => appearance.themeMode;
  bool get storageFailed =>
      widget.appearanceFailureListenable?.value ?? widget.storageFailed;
  _SettingsSection section = _SettingsSection.appearance;
  final _themeFocus = FocusNode(debugLabel: 'Settings theme');
  final _languageFocus = FocusNode(debugLabel: 'Settings language');

  @override
  void dispose() {
    _themeFocus.dispose();
    _languageFocus.dispose();
    super.dispose();
  }

  String tr(String zh, String en) => english ? en : zh;

  String _sectionLabel(_SettingsSection value) => switch (value) {
    _SettingsSection.appearance => tr('通用', 'General'),
    _SettingsSection.keyboard => tr('快捷键', 'Shortcuts'),
    _SettingsSection.guide => tr('帮助', 'Help'),
  };

  String _themeLabel(ThemeMode value) => switch (value) {
    ThemeMode.dark => tr('深色', 'Dark'),
    ThemeMode.light => tr('浅色', 'Light'),
    ThemeMode.system => tr('跟随系统', 'System'),
  };

  String _languageLabel(bool value) => value ? 'English' : '简体中文';

  // One visible label and one real control in each row. This avoids
  // repeating a page heading, subtitle and input-decoration label for a
  // setting the person can understand from two words.
  Widget _settingRow(String title, Widget control) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
    child: LayoutBuilder(
      builder: (context, constraints) => Row(
        children: [
          Expanded(child: Text(title)),
          const SizedBox(width: 8),
          SizedBox(
            width: (constraints.maxWidth * 0.48).clamp(0.0, 154.0),
            child: control,
          ),
        ],
      ),
    ),
  );

  Widget _group(List<Widget> rows) {
    final colors = Theme.of(context).colorScheme;
    return Material(
      color: colors.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(color: colors.outlineVariant),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < rows.length; i++) ...[
            if (i > 0) const Divider(height: 1, indent: 12, endIndent: 12),
            rows[i],
          ],
        ],
      ),
    );
  }

  Widget _select<T>({
    required Key key,
    required FocusNode focusNode,
    required String label,
    required String Function(T) text,
    required T value,
    required List<T> values,
    required ValueChanged<T> onChanged,
  }) {
    final colors = Theme.of(context).colorScheme;
    // Controlled value: if persisted preferences arrive after this dialog
    // opens, the selected value updates without relying on FormField's
    // one-time initialValue.
    return Semantics(
      label: label,
      value: text(value),
      child: Material(
        color: colors.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(6),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10),
          child: SizedBox(
            height: 36,
            child: DropdownButtonHideUnderline(
              child: DropdownButton<T>(
                key: key,
                focusNode: focusNode,
                value: value,
                isExpanded: true,
                isDense: true,
                icon: const Icon(Icons.keyboard_arrow_down_rounded, size: 18),
                style: Theme.of(context).textTheme.bodyMedium,
                dropdownColor: colors.surfaceContainerHigh,
                borderRadius: BorderRadius.circular(8),
                items: [
                  for (final choice in values)
                    DropdownMenuItem<T>(
                      value: choice,
                      child: Text(
                        text(choice),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
                onChanged: (next) {
                  if (next != null) onChanged(next);
                },
              ),
            ),
          ),
        ),
      ),
    );
  }

  void _selectTheme(ThemeMode value) {
    if (value == mode) return;
    if (widget.appearanceListenable == null) {
      setState(() => _local = _local.copyWith(themeMode: value));
    }
    widget.onTheme(value);
  }

  void _selectLanguage(bool value) {
    if (value == english) return;
    if (widget.appearanceListenable == null) {
      setState(() => _local = _local.copyWith(english: value));
    }
    widget.onLanguage(value);
  }

  Widget _appearance() {
    final type = Theme.of(context).textTheme;
    final colors = Theme.of(context).colorScheme;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _group([
          _settingRow(
            tr('主题', 'Theme'),
            _select(
              key: const ValueKey('axis-settings-theme'),
              focusNode: _themeFocus,
              label: tr('主题', 'Theme'),
              text: _themeLabel,
              value: mode,
              values: ThemeMode.values,
              onChanged: _selectTheme,
            ),
          ),
          _settingRow(
            tr('语言', 'Language · 语言'),
            _select(
              key: const ValueKey('axis-settings-language'),
              focusNode: _languageFocus,
              label: tr('语言', 'Language · 语言'),
              text: _languageLabel,
              value: english,
              values: const [false, true],
              onChanged: _selectLanguage,
            ),
          ),
        ]),
        const SizedBox(height: 11),
        if (storageFailed)
          Text(
            tr(
              '偏好未保存；本次更改仍然有效。',
              'Preferences were not saved; changes still apply for this launch.',
            ),
            style: type.bodySmall?.copyWith(color: colors.error),
          )
        else
          Text(
            widget.isMac
                ? tr('立即生效 · 仅本机偏好', 'Applies immediately · This device only')
                : tr('立即生效 · 本次打开有效', 'Applies immediately · This launch only'),
            style: type.bodySmall,
          ),
      ],
    );
  }

  Widget _keycaps(List<String> keys) {
    final colors = Theme.of(context).colorScheme;
    final type = Theme.of(context).textTheme;
    return Wrap(
      alignment: WrapAlignment.end,
      spacing: 4,
      runSpacing: 4,
      children: [
        for (final key in keys)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
            decoration: BoxDecoration(
              color: colors.surfaceContainerHighest,
              border: Border.all(color: colors.outlineVariant),
              borderRadius: BorderRadius.circular(5),
            ),
            child: Text(key, style: type.labelMedium),
          ),
      ],
    );
  }

  Widget _shortcut(String label, List<String> keys) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
    child: Row(
      children: [
        Expanded(child: Text(label)),
        const SizedBox(width: 8),
        Flexible(child: _keycaps(keys)),
      ],
    ),
  );

  Widget _keyboard() {
    if (!widget.isMac) {
      return _group([
        Padding(
          padding: const EdgeInsets.all(12),
          child: Text(
            tr(
              '当前设备使用屏幕操作。Mac 快捷键在 Mac 上查看。',
              'Use on-screen controls on this device. Mac shortcuts are shown on Mac.',
            ),
          ),
        ),
      ]);
    }
    return _group([
      _shortcut(tr('复制 / 粘贴 / 剪切', 'Copy / Paste / Cut'), [
        'Cmd+C',
        'Cmd+V',
        'Cmd+X',
      ]),
      _shortcut(tr('全选 / 撤销', 'Select all / Undo'), ['Cmd+A', 'Cmd+Z']),
      _shortcut(tr('搜索项目与会话', 'Search projects and chats'), ['Cmd+F']),
      _shortcut(tr('在输入框发送消息', 'Send from composer'), [
        'Cmd+Enter',
        'Shift+Enter',
      ]),
      _shortcut(tr('在输入框换行', 'New line in composer'), ['Enter']),
      _shortcut(tr('打开设置', 'Open settings'), ['Cmd+,']),
      _shortcut(tr('关闭对话框', 'Close dialog'), ['Esc']),
      _shortcut(tr('连续按两次退出（主机继续运行）', 'Press twice to quit (host continues)'), [
        'Cmd+Q',
      ]),
    ]);
  }

  Widget _guideItem(String title, String detail) {
    final type = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.only(top: 9, bottom: 9),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(title, style: type.titleSmall),
          const SizedBox(height: 3),
          Text(detail, style: type.bodySmall),
        ],
      ),
    );
  }

  Widget _guide() {
    final type = Theme.of(context).textTheme;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _group([
          Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              children: [
                Expanded(child: Text(tr('关于天枢', 'About Axis'))),
                const SizedBox(width: 10),
                Flexible(
                  child: Text(tr('本地演练', 'Local demo'), style: type.bodySmall),
                ),
              ],
            ),
          ),
          ExpansionTile(
            key: const ValueKey('axis-settings-guide-disclosure'),
            tilePadding: const EdgeInsets.symmetric(horizontal: 12),
            childrenPadding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
            title: Text(tr('工作区操作', 'Workspace guide')),
            children: [
              _guideItem(
                tr('调整布局', 'Adjust the layout'),
                tr(
                  '拖动分隔线，双击还原。方向键微调，专注模式临时隐藏侧栏。',
                  'Drag dividers; double-click to reset. Arrow keys adjust width, and focus hides sidebars temporarily.',
                ),
              ),
              _guideItem(
                tr('项目与审批', 'Projects and approvals'),
                tr(
                  '项目中选择会话；审批只保存无害的演练标记。狭窄窗口可切换区域。',
                  'Pick a chat in its project. Approvals save only harmless demo markers. Switch areas on narrow screens.',
                ),
              ),
              _guideItem(
                tr('连接与主机', 'Connection and host'),
                tr(
                  '关闭客户端不会停止主机；不确定的请求只核实，不自动重发。',
                  'Closing the client leaves the host running. Uncertain requests are verified, not automatically replayed.',
                ),
              ),
              _guideItem(
                tr('终端', 'Terminal'),
                tr(
                  '当前没有真实终端，Ctrl+C 不用于中断任务。',
                  'No real terminal is connected. Ctrl+C is not bound to interrupt tasks.',
                ),
              ),
            ],
          ),
        ]),
        const SizedBox(height: 11),
        Text(
          tr(
            '未接入真实模型或工程文件。不在这里配置账号和 API Key。',
            'No real model or project files are connected. No account or API key setup here.',
          ),
          style: type.bodySmall,
        ),
      ],
    );
  }

  Widget _content() => switch (section) {
    _SettingsSection.appearance => _appearance(),
    _SettingsSection.keyboard => _keyboard(),
    _SettingsSection.guide => _guide(),
  };

  Widget _navigation() {
    final colors = Theme.of(context).colorScheme;
    return Row(
      children: [
        for (final value in _SettingsSection.values)
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 2),
              child: Semantics(
                selected: value == section,
                button: true,
                child: TextButton(
                  key: ValueKey('axis-settings-section-${value.name}'),
                  onPressed: () => setState(() => section = value),
                  style: TextButton.styleFrom(
                    minimumSize: const Size(0, 34),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 7,
                    ),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(7),
                    ),
                    foregroundColor: value == section
                        ? colors.primary
                        : colors.onSurfaceVariant,
                    backgroundColor: value == section
                        ? colors.surfaceContainerHighest
                        : Colors.transparent,
                  ),
                  child: Text(
                    _sectionLabel(value),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([
      widget.appearanceListenable,
      widget.appearanceFailureListenable,
    ]),
    builder: (context, _) => _buildDialog(context),
  );

  Widget _buildDialog(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final availableHeight =
        (size.height - MediaQuery.viewInsetsOf(context).bottom - 36)
            .clamp(100.0, 450.0)
            .toDouble();
    final type = Theme.of(context).textTheme;
    return Dialog(
      key: const ValueKey('axis-preferences'),
      insetPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 18),
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: 544, maxHeight: availableHeight),
        child: SizedBox(
          width: 544,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(tr('设置', 'Settings'), style: type.titleLarge),
                    ),
                    FilledButton.tonal(
                      onPressed: () => Navigator.of(context).pop(),
                      style: FilledButton.styleFrom(
                        minimumSize: const Size(58, 32),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 5,
                        ),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      child: Text(tr('完成', 'Done')),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                _navigation(),
                const SizedBox(height: 12),
                Flexible(
                  child: SingleChildScrollView(
                    key: ValueKey('axis-settings-page-${section.name}'),
                    child: _content(),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
