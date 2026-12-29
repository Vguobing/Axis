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

  String tr(String zh, String en) => english ? en : zh;

  String _sectionLabel(_SettingsSection value) => switch (value) {
    _SettingsSection.appearance => tr('外观', 'Appearance'),
    _SettingsSection.keyboard => tr('快捷键', 'Keyboard'),
    _SettingsSection.guide => tr('关于与指南', 'About & guide'),
  };

  IconData _sectionIcon(_SettingsSection value) => switch (value) {
    _SettingsSection.appearance => Icons.palette_outlined,
    _SettingsSection.keyboard => Icons.keyboard_outlined,
    _SettingsSection.guide => Icons.help_outline_rounded,
  };

  Widget _heading(String title, String detail) {
    final type = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title, style: type.titleLarge),
        const SizedBox(height: 5),
        Text(detail, style: type.bodySmall),
      ],
    );
  }

  Widget _appearance() {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final type = theme.textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _heading(
          tr('外观', 'Appearance'),
          tr(
            '让天枢适合自己的阅读习惯。更改立即生效。',
            'Make Axis comfortable to read. Changes apply immediately.',
          ),
        ),
        const SizedBox(height: 24),
        Text(tr('界面主题', 'Interface theme'), style: type.titleSmall),
        const SizedBox(height: 8),
        // DropdownButtonFormField owns its initial value internally. A late
        // startup read must remount this field with the live selected mode.
        KeyedSubtree(
          key: ValueKey(mode),
          child: DropdownButtonFormField<ThemeMode>(
            key: const ValueKey('axis-settings-theme'),
            initialValue: mode,
            isExpanded: true,
            decoration: InputDecoration(
              prefixIcon: const Icon(Icons.contrast_outlined),
              labelText: tr('主题', 'Theme'),
            ),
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
              if (value == null || value == mode) return;
              if (widget.appearanceListenable == null) {
                setState(() => _local = _local.copyWith(themeMode: value));
              }
              widget.onTheme(value);
            },
          ),
        ),
        const SizedBox(height: 24),
        Text(tr('界面语言', 'Interface language'), style: type.titleSmall),
        const SizedBox(height: 4),
        SwitchListTile(
          key: const ValueKey('axis-settings-language'),
          contentPadding: EdgeInsets.zero,
          title: Text(tr('使用英文界面', 'English interface')),
          subtitle: Text(
            tr(
              '仅改变界面文字，不修改会话内容。',
              'Only changes interface text, not your conversations.',
            ),
          ),
          value: english,
          onChanged: (value) {
            if (value == english) return;
            if (widget.appearanceListenable == null) {
              setState(() => _local = _local.copyWith(english: value));
            }
            widget.onLanguage(value);
          },
        ),
        const SizedBox(height: 18),
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: colors.surfaceContainerLow,
            borderRadius: BorderRadius.circular(10),
          ),
          child: Text(
            storageFailed
                ? tr(
                    '偏好未保存；本次更改仍然有效。',
                    'Preferences were not saved; changes still apply for this launch.',
                  )
                : widget.isMac
                ? tr(
                    'Mac 可以记住本机的外观和语言，不影响主机和其他设备。存储不可用时，本次偏好仍然有效。',
                    'Mac can remember appearance and language on this device. The host and other devices are unaffected. If storage is unavailable, changes still apply for this launch.',
                  )
                : tr(
                    '当前设备的外观更改在本次打开时有效。',
                    'Appearance changes apply for this launch on this device.',
                  ),
            style: type.bodySmall,
          ),
        ),
      ],
    );
  }

  Widget _keycaps(List<String> keys) {
    final colors = Theme.of(context).colorScheme;
    final type = Theme.of(context).textTheme;
    return Wrap(
      alignment: WrapAlignment.end,
      spacing: 5,
      runSpacing: 5,
      children: [
        for (final key in keys)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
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
    padding: const EdgeInsets.symmetric(vertical: 8),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Expanded(child: Text(label)),
        const SizedBox(width: 10),
        Flexible(child: _keycaps(keys)),
      ],
    ),
  );

  Widget _keyboard() {
    final modifier = widget.isMac ? '⌘' : 'Ctrl+';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _heading(
          tr('键盘快捷键', 'Keyboard shortcuts'),
          tr(
            '使用实体键盘时，可以直接完成常见操作。',
            'Use a physical keyboard for common actions.',
          ),
        ),
        const SizedBox(height: 16),
        _shortcut(tr('复制 / 粘贴 / 剪切', 'Copy / Paste / Cut'), [
          '${modifier}C',
          '${modifier}V',
          '${modifier}X',
        ]),
        _shortcut(tr('全选 / 撤销', 'Select all / Undo'), [
          '${modifier}A',
          '${modifier}Z',
        ]),
        const Divider(),
        _shortcut(tr('打开设置', 'Open settings'), ['$modifier,']),
        if (widget.isMac) ...[
          _shortcut(tr('搜索项目与会话', 'Search projects and chats'), ['⌘F']),
          _shortcut(tr('在输入框发送消息', 'Send from composer'), ['⌘Enter']),
          _shortcut(tr('退出客户端（主机继续运行）', 'Quit client (host continues)'), [
            '⌘Q',
          ]),
        ],
        _shortcut(tr('关闭对话框', 'Close dialog'), ['Esc']),
        const SizedBox(height: 14),
        Text(
          tr(
            '天枢没有接入真实终端，因此不会把 Ctrl+C 绑定成中断任务。',
            'Axis has no integrated real terminal, so Ctrl+C is not bound to stop a task.',
          ),
          style: Theme.of(context).textTheme.bodySmall,
        ),
      ],
    );
  }

  Widget _helpItem(IconData icon, String title, String detail) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 19, color: theme.colorScheme.primary),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: theme.textTheme.titleSmall),
                const SizedBox(height: 4),
                Text(detail, style: theme.textTheme.bodySmall),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _guide() {
    final type = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _heading(
          tr('关于天枢', 'About Axis'),
          tr('个人 AI 工作台 · 本地演练阶段', 'Personal AI workspace · local demo'),
        ),
        const SizedBox(height: 18),
        Text(tr('使用工作区', 'Using the workspace'), style: type.titleSmall),
        _helpItem(
          Icons.view_sidebar_outlined,
          tr('调整布局', 'Adjust the layout'),
          tr(
            '桌面宽屏拖动分隔线、双击还原，或对分隔线使用左右方向键微调。专注模式临时隐藏辅助区域。',
            'On a wide desktop, drag a divider, double-click to reset, or use its arrow keys. Focus mode temporarily hides auxiliary areas.',
          ),
        ),
        _helpItem(
          Icons.phone_iphone,
          tr('项目、会话与审批', 'Projects, chats and approvals'),
          tr(
            '选择项目和会话继续沟通；审批仅记录演练结果。窄屏可切换这些区域。',
            'Select a project and chat to continue. Approvals record demo results. Switch between these areas on narrow screens.',
          ),
        ),
        _helpItem(
          Icons.link_outlined,
          tr('连接与主机', 'Connection and host'),
          tr(
            '客户端关闭不等于停止本地主机；不确定的请求以主机记录核实，不会自动重发。',
            'Closing the client does not stop the local host; uncertain requests are checked against the host, not automatically replayed.',
          ),
        ),
        const Divider(),
        const SizedBox(height: 8),
        Text(
          tr(
            '当前未接入真实模型或工程文件，不在此配置账号和 API Key。',
            'No real model or project-file access is connected. No account or API key setup here.',
          ),
          style: type.bodySmall,
        ),
      ],
    );
  }

  Widget _content(_SettingsSection current) => switch (current) {
    _SettingsSection.appearance => _appearance(),
    _SettingsSection.keyboard => _keyboard(),
    _SettingsSection.guide => _guide(),
  };

  Widget _sideNavigation() {
    final colors = Theme.of(context).colorScheme;
    // A real Material surface allows the selected tile and ink feedback
    // to render above the sidebar background (instead of being obscured by
    // an intermediate DecoratedBox).
    return SizedBox(
      width: 164,
      child: Material(
        color: colors.surfaceContainerLow,
        borderRadius: BorderRadius.circular(10),
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(5, 7, 5, 7),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final value in _SettingsSection.values)
                ListTile(
                  key: ValueKey('axis-settings-section-${value.name}'),
                  leading: Icon(_sectionIcon(value), size: 19),
                  title: Text(_sectionLabel(value)),
                  selected: section == value,
                  selectedTileColor: colors.surfaceContainerHighest,
                  selectedColor: colors.primary,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(8),
                  ),
                  dense: true,
                  contentPadding: const EdgeInsets.symmetric(horizontal: 8),
                  horizontalTitleGap: 9,
                  onTap: () => setState(() => section = value),
                ),
              const Spacer(),
              Padding(
                padding: const EdgeInsets.all(8),
                child: Text(
                  tr('客户端偏好', 'Client preferences'),
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
            ],
          ),
        ),
      ),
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
    final available = MediaQuery.sizeOf(context);
    final contentHeight =
        (available.height - MediaQuery.viewInsetsOf(context).bottom - 160)
            .clamp(80.0, 460.0)
            .toDouble();
    final wide = available.width >= 740 && contentHeight >= 240;
    return AlertDialog(
      key: const ValueKey('axis-preferences'),
      insetPadding: EdgeInsets.symmetric(
        horizontal: wide ? 40 : 14,
        vertical: 18,
      ),
      title: Row(
        children: [
          const Icon(Icons.settings_outlined, size: 22),
          const SizedBox(width: 10),
          Expanded(child: Text(tr('设置', 'Settings'))),
        ],
      ),
      contentPadding: const EdgeInsets.fromLTRB(20, 14, 20, 10),
      content: SizedBox(
        width: wide ? 680 : 440,
        height: contentHeight,
        child: wide
            ? Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _sideNavigation(),
                  const SizedBox(width: 22),
                  Expanded(
                    child: SingleChildScrollView(
                      key: ValueKey('axis-settings-page-${section.name}'),
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(0, 6, 5, 8),
                        child: _content(section),
                      ),
                    ),
                  ),
                ],
              )
            : SingleChildScrollView(
                key: const ValueKey('axis-settings-mobile-scroll'),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _appearance(),
                    const SizedBox(height: 24),
                    const Divider(),
                    const SizedBox(height: 24),
                    _keyboard(),
                    const SizedBox(height: 24),
                    const Divider(),
                    const SizedBox(height: 24),
                    _guide(),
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
