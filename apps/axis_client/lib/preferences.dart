import 'build_info.dart';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'workspace_settings.dart';
import 'local_model_status.dart';
import 'local_model_settings_presentation.dart';
import 'native_local_provider_api.dart';
import 'native_provider_availability_presentation.dart';
import 'text_input_shortcut_policy.dart';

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

enum _SettingsSection {
  appearance,
  layout,
  keyboard,
  connection,
  models,
  guide,
  about,
}

typedef _SettingsSearchItem = ({
  String id,
  _SettingsSection section,
  String zh,
  String en,
  String terms,
});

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
    this.initialModels = false,
    this.appearanceListenable,
    this.appearanceFailureListenable,
    this.workspaceSettings,
    this.localModelStatus,
    this.candidateModelStatus,
  });
  final bool english, isMac, storageFailed, initialModels;
  final WorkspaceSettingsController? workspaceSettings;
  final LocalModelStatusController? localModelStatus;
  final ValueListenable<CandidateModelSettingsState>? candidateModelStatus;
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
  late final Future<AxisBuildInfo> _buildInfo = const NativeBuildInfo().load();
  // Lazy, one read-only native availability observation per settings route.
  // No account list, credential input, provider query, polling or retry.
  late final Future<NativeProviderAvailability> _nativeProviderAvailability =
      NativeLocalProviderApi().availability();
  bool _checkingUpdate = false;
  AxisUpdateCheck? _updateState;
  Future<void> _checkUpdate() async {
    if (_checkingUpdate) return;
    setState(() => _checkingUpdate = true);
    final result = await const NativeBuildInfo().checkUpdate();
    if (!mounted) return;
    setState(() {
      _checkingUpdate = false;
      _updateState = result;
    });
  }

  late _SettingsSection section = widget.initialModels
      ? _SettingsSection.models
      : _SettingsSection.appearance;
  List<_SettingsSection> get _sections => [
    _SettingsSection.appearance,
    if (widget.workspaceSettings?.snapshot?.layoutAvailable == true)
      _SettingsSection.layout,
    _SettingsSection.keyboard,
    if (widget.workspaceSettings?.snapshot case final current?)
      if (current.devicesVisible || current.developerVisible)
        _SettingsSection.connection,
    if (widget.isMac &&
        (widget.localModelStatus != null ||
            widget.candidateModelStatus != null))
      _SettingsSection.models,
    _SettingsSection.guide,
    _SettingsSection.about,
  ];
  _SettingsSection get _activeSection =>
      _sections.contains(section) ? section : _SettingsSection.appearance;
  final _search = TextEditingController();
  final _searchFocus = FocusNode(debugLabel: 'Settings search');
  final _searchTriggerFocus = FocusNode(debugLabel: 'Open settings search');
  final _searchAnchors = <String, GlobalKey>{};
  bool _searchOpen = false;
  int _searchNavigationEpoch = 0;

  List<_SettingsSearchItem> get _searchItems {
    final state = widget.workspaceSettings?.snapshot;
    return [
      (
        id: 'theme',
        section: _SettingsSection.appearance,
        zh: '主题',
        en: 'Theme',
        terms: '外观 深色 浅色 跟随系统 dark light appearance system',
      ),
      (
        id: 'language',
        section: _SettingsSection.appearance,
        zh: '语言',
        en: 'Language',
        terms: '简体中文 英文 english chinese',
      ),
      if (state?.layoutAvailable == true) ...[
        if (state!.sidebarsAvailable) ...[
          (
            id: 'projects',
            section: _SettingsSection.layout,
            zh: '项目与会话侧栏',
            en: 'Projects & chats sidebar',
            terms: '布局 左栏 cmd+option+1 ⌥⌘1',
          ),
          (
            id: 'approvals',
            section: _SettingsSection.layout,
            zh: '审批面板',
            en: 'Approval panel',
            terms: '布局 右栏 cmd+option+2 ⌥⌘2',
          ),
        ],
        (
          id: 'focus',
          section: _SettingsSection.layout,
          zh: '专注模式',
          en: 'Focus mode',
          terms: '布局 隐藏侧栏 cmd+option+3 ⌥⌘3',
        ),
        (
          id: 'reset',
          section: _SettingsSection.layout,
          zh: '恢复默认布局',
          en: 'Restore default layout',
          terms: '重置 面板 reset',
        ),
      ],
      if (state?.devicesVisible == true)
        (
          id: 'devices',
          section: _SettingsSection.connection,
          zh: '手机与设备',
          en: 'Phone & devices',
          terms: '配对 授权 iphone pairing mobile',
        ),
      if (state?.developerVisible == true)
        (
          id: 'developer',
          section: _SettingsSection.connection,
          zh: '连接与开发者工具',
          en: 'Connection & developer tools',
          terms: '主机 审计 令牌 host audit token',
        ),
      if (_sections.contains(_SettingsSection.models)) ...[
        (
          id: 'runtime',
          section: _SettingsSection.models,
          zh: '当前运行',
          en: 'Current runtime',
          terms: '本机模型 Ollama local model 状态',
        ),
        (
          id: 'quota',
          section: _SettingsSection.models,
          zh: '剩余额度',
          en: 'Remaining quota',
          terms: '用量 usage limits balance',
        ),
        (
          id: 'catalogue',
          section: _SettingsSection.models,
          zh: '本机模型目录',
          en: 'Local model catalogue',
          terms: '目录状态 model inventory',
        ),
      ],
      (
        id: 'send',
        section: _SettingsSection.keyboard,
        zh: '在输入框发送消息',
        en: 'Send from composer',
        terms: '快捷键 shift+enter cmd+enter 回车',
      ),
      (
        id: 'edit',
        section: _SettingsSection.keyboard,
        zh: '复制 / 粘贴 / 剪切',
        en: 'Copy / Paste / Cut',
        terms: '快捷键 cmd+c cmd+v cmd+x',
      ),
      (
        id: 'quit',
        section: _SettingsSection.keyboard,
        zh: '连续按两次退出（主机继续运行）',
        en: 'Press twice to quit (host continues)',
        terms: '快捷键 cmd+q command+q 退出',
      ),
      (
        id: 'help',
        section: _SettingsSection.guide,
        zh: '使用指南',
        en: 'Workspace guide',
        terms: '帮助 操作 help',
      ),
      (
        id: 'version',
        section: _SettingsSection.about,
        zh: '版本',
        en: 'Version',
        terms: '构建 build 关于',
      ),
      (
        id: 'update',
        section: _SettingsSection.about,
        zh: '检查更新',
        en: 'Check for updates',
        terms: '升级 新版 update',
      ),
    ];
  }

  String _sectionSearchTerms(_SettingsSection value) => switch (value) {
    _SettingsSection.appearance => '通用 General',
    _SettingsSection.layout => '布局 Layout',
    _SettingsSection.connection => '连接与设备 Connections',
    _SettingsSection.models => '模型与服务 Models services',
    _SettingsSection.keyboard => '快捷键 Shortcuts',
    _SettingsSection.guide => '帮助 Help',
    _SettingsSection.about => '关于与更新 About updates',
  };

  List<_SettingsSearchItem> get _searchMatches {
    final query = _search.text.trim().toLowerCase();
    if (query.isEmpty) return const [];
    final words = query.split(RegExp(r'\s+'));
    return [
      for (final item in _searchItems)
        if (words.every(
          (word) =>
              '${item.zh} ${item.en} ${item.terms} ${_sectionSearchTerms(item.section)}'
                  .toLowerCase()
                  .contains(word),
        ))
          item,
    ];
  }

  Widget _at(String id, Widget child) => KeyedSubtree(
    key: _searchAnchors.putIfAbsent(id, GlobalKey.new),
    child: child,
  );

  void _openSearch() {
    _searchNavigationEpoch++;
    setState(() => _searchOpen = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _searchOpen) _searchFocus.requestFocus();
    });
  }

  void _closeSearch({_SettingsSearchItem? target}) {
    final current =
        target != null && _searchItems.any((item) => item.id == target.id);
    if (target != null && !current) return;
    final epoch = ++_searchNavigationEpoch;
    _searchFocus.unfocus();
    _search.clear();
    setState(() {
      _searchOpen = false;
      if (target != null) section = target.section;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _searchOpen || epoch != _searchNavigationEpoch) return;
      if (target == null) {
        _searchTriggerFocus.requestFocus();
        return;
      }
      if (_activeSection != target.section ||
          !_searchItems.any((item) => item.id == target.id)) {
        return;
      }
      final targetContext = _searchAnchors[target.id]?.currentContext;
      if (targetContext != null) {
        Scrollable.ensureVisible(targetContext, alignment: 0.10);
      }
    });
  }

  Widget _searchInput() {
    final label = tr('搜索设置', 'Search settings');
    return TextField(
      key: const ValueKey('axis-settings-search-input'),
      controller: _search,
      focusNode: _searchFocus,
      decoration: InputDecoration(
        prefixIcon: const Icon(Icons.search, size: 18),
        prefixIconConstraints: const BoxConstraints(
          minWidth: 32,
          minHeight: 36,
        ),
        hintText: label,
        labelText: label,
        floatingLabelBehavior: FloatingLabelBehavior.never,
        isDense: true,
        suffixIconConstraints: const BoxConstraints(
          minWidth: 32,
          minHeight: 36,
        ),
        suffixIcon: IconButton(
          tooltip: tr('关闭搜索', 'Close search'),
          onPressed: _closeSearch,
          icon: const Icon(Icons.close, size: 18),
        ),
        border: const OutlineInputBorder(),
      ),
      onChanged: (_) => setState(() {}),
      // EditableText's default completion clears composing before onSubmitted.
      // Leave IME candidate acceptance to the text input system.
      onEditingComplete: () {
        final composing = _search.value.composing;
        if (composing.isValid && !composing.isCollapsed) return;
        _searchFocus.unfocus();
      },
      onSubmitted: (_) {
        final composing = _search.value.composing;
        if (composing.isValid && !composing.isCollapsed) return;
        final matches = _searchMatches;
        if (matches.isNotEmpty) _closeSearch(target: matches.first);
      },
    );
  }

  Widget _searchResults() {
    final matches = _searchMatches;
    final type = Theme.of(context).textTheme;
    return ListView(
      key: const ValueKey('axis-settings-search-results'),
      padding: const EdgeInsets.all(16),
      children: [
        Text(
          _search.text.trim().isEmpty
              ? tr(
                  '搜索主题、快捷键、连接等设置。',
                  'Search themes, shortcuts, connections and more.',
                )
              : matches.isEmpty
              ? tr('没有找到相关设置', 'No matching settings')
              : tr(
                  '找到 ${matches.length} 项设置',
                  '${matches.length} matching settings',
                ),
          style: type.bodySmall,
        ),
        if (matches.isNotEmpty)
          Text(
            tr(
              '回车打开首项 · Tab 选择结果',
              'Enter opens the first result · Tab to choose',
            ),
            style: type.bodySmall,
          ),
        const SizedBox(height: 10),
        for (final item in matches)
          ListTile(
            key: ValueKey('axis-settings-search-result-${item.id}'),
            leading: Icon(_sectionIcon(item.section), size: 18),
            title: Text(tr(item.zh, item.en)),
            subtitle: Text(_sectionLabel(item.section)),
            trailing: const Icon(Icons.chevron_right_rounded, size: 18),
            onTap: () => _closeSearch(target: item),
          ),
      ],
    );
  }

  final _themeFocus = FocusNode(debugLabel: 'Settings theme');
  final _languageFocus = FocusNode(debugLabel: 'Settings language');
  final _contentScroll = ScrollController();
  final _navigationScroll = ScrollController();
  final _navigationHorizontalScroll = ScrollController();
  final _navigationFocus = {
    for (final section in _SettingsSection.values)
      section: FocusNode(debugLabel: 'Settings ${section.name}'),
  };

  @override
  void dispose() {
    _search.dispose();
    _searchFocus.dispose();
    _searchTriggerFocus.dispose();
    _themeFocus.dispose();
    _languageFocus.dispose();
    _contentScroll.dispose();
    _navigationScroll.dispose();
    _navigationHorizontalScroll.dispose();
    for (final node in _navigationFocus.values) {
      node.dispose();
    }
    super.dispose();
  }

  String tr(String zh, String en) => english ? en : zh;

  String _sectionLabel(_SettingsSection value) => switch (value) {
    _SettingsSection.appearance => tr('通用', 'General'),
    _SettingsSection.layout => tr('布局', 'Layout'),
    _SettingsSection.connection => tr('连接与设备', 'Connections'),
    _SettingsSection.models => tr('模型与服务', 'Models & services'),
    _SettingsSection.keyboard => tr('快捷键', 'Shortcuts'),
    _SettingsSection.guide => tr('帮助', 'Help'),
    _SettingsSection.about => tr('关于与更新', 'About & updates'),
  };

  String _themeLabel(ThemeMode value) => switch (value) {
    ThemeMode.dark => tr('深色', 'Dark'),
    ThemeMode.light => tr('浅色', 'Light'),
    ThemeMode.system => tr('跟随系统', 'System'),
  };

  String _languageLabel(bool value) => value ? 'English' : '简体中文';

  IconData _sectionIcon(_SettingsSection value) => switch (value) {
    _SettingsSection.appearance => Icons.tune_rounded,
    _SettingsSection.layout => Icons.dashboard_customize_outlined,
    _SettingsSection.connection => Icons.devices_outlined,
    _SettingsSection.models => Icons.memory_outlined,
    _SettingsSection.keyboard => Icons.keyboard_outlined,
    _SettingsSection.guide => Icons.help_outline_rounded,
    _SettingsSection.about => Icons.info_outline,
  };

  Widget _heading(String title, String detail) {
    final type = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(title, style: type.titleLarge),
        const SizedBox(height: 4),
        Text(detail, style: type.bodySmall),
        const SizedBox(height: 20),
      ],
    );
  }

  Widget _groupLabel(String text) => Padding(
    padding: const EdgeInsets.only(bottom: 7),
    child: Text(text, style: Theme.of(context).textTheme.titleSmall),
  );

  // Labels, descriptions, and live values align. At narrow widths, the real
  // control becomes a full-width second line instead of hiding its value.
  Widget _settingRow(String title, String detail, Widget control) {
    final type = Theme.of(context).textTheme;
    final label = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(title, style: type.bodyMedium),
        const SizedBox(height: 3),
        Text(detail, style: type.bodySmall),
      ],
    );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      child: LayoutBuilder(
        builder: (context, constraints) {
          if (constraints.maxWidth < 340 ||
              MediaQuery.textScalerOf(context).scale(14) > 18) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [label, const SizedBox(height: 8), control],
            );
          }
          return Row(
            children: [
              Expanded(child: label),
              const SizedBox(width: 16),
              SizedBox(width: 154, child: control),
            ],
          );
        },
      ),
    );
  }

  Widget _group(List<Widget> rows) {
    final colors = Theme.of(context).colorScheme;
    return Material(
      color: colors.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(9),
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
            height: 44,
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
        _heading(
          tr('外观与语言', 'Appearance & language'),
          tr('让工作区以你习惯的方式显示。', 'Make the workspace feel familiar.'),
        ),
        _groupLabel(tr('界面偏好', 'Interface')),
        _group([
          _at(
            'theme',
            _settingRow(
              tr('主题', 'Theme'),
              tr('深浅色可随系统变化。', 'Choose light, dark or follow the system.'),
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
          ),
          _at(
            'language',
            _settingRow(
              tr('语言', 'Language · 语言'),
              tr(
                '只改变界面，不改变消息原文。',
                'Changes the interface, not message contents.',
              ),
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
          ),
        ]),
        const SizedBox(height: 12),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              storageFailed
                  ? Icons.error_outline_rounded
                  : Icons.info_outline_rounded,
              size: 16,
              color: storageFailed ? colors.error : colors.onSurfaceVariant,
            ),
            const SizedBox(width: 7),
            Expanded(
              child: Text(
                storageFailed
                    ? tr(
                        '偏好未保存；本次更改仍然有效。',
                        'Preferences were not saved; changes still apply for this launch.',
                      )
                    : widget.isMac
                    ? tr(
                        '立即生效 · 仅本机偏好',
                        'Applies immediately · This device only',
                      )
                    : tr(
                        '立即生效 · 本次打开有效',
                        'Applies immediately · This launch only',
                      ),
                style: type.bodySmall?.copyWith(
                  color: storageFailed ? colors.error : colors.onSurfaceVariant,
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _layoutSettings() {
    final state = widget.workspaceSettings?.snapshot;
    final controller = widget.workspaceSettings;
    if (state == null || controller == null || !state.layoutAvailable) {
      return _appearance();
    }
    final type = Theme.of(context).textTheme;
    final colors = Theme.of(context).colorScheme;
    Widget toggle(
      String key,
      String label,
      String shortcut,
      bool value,
      WorkspaceLayoutSetting action,
    ) => _at(
      action.name,
      SwitchListTile(
        key: ValueKey(key),
        contentPadding: const EdgeInsets.symmetric(horizontal: 12),
        title: Text(label),
        subtitle: Text(shortcut, style: type.bodySmall),
        value: value,
        onChanged: (_) => controller.layout(action),
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        _heading(
          tr('工作区布局', 'Workspace layout'),
          tr(
            '按你的工作习惯调整面板，窗口大小变化不会覆盖已保存偏好。',
            'Arrange panels without losing your saved preferences when the window changes.',
          ),
        ),
        _groupLabel(tr('面板与专注', 'Panels & focus')),
        _group([
          if (state.sidebarsAvailable) ...[
            toggle(
              'axis-settings-layout-projects',
              tr('项目与会话侧栏', 'Projects & chats sidebar'),
              'Cmd+Option+1',
              state.projectsVisible,
              WorkspaceLayoutSetting.projects,
            ),
            toggle(
              'axis-settings-layout-approvals',
              tr('审批面板', 'Approval panel'),
              'Cmd+Option+2',
              state.approvalsVisible,
              WorkspaceLayoutSetting.approvals,
            ),
          ] else
            Padding(
              padding: const EdgeInsets.all(12),
              child: Text(
                tr(
                  '窄窗口使用底部导航；侧栏偏好在宽窗口生效。',
                  'Use bottom navigation in narrow windows; sidebar preferences apply when wider.',
                ),
              ),
            ),
          toggle(
            'axis-settings-layout-focus',
            tr('专注模式', 'Focus mode'),
            'Cmd+Option+3',
            state.focusActive,
            WorkspaceLayoutSetting.focus,
          ),
          _at(
            'reset',
            ListTile(
              key: const ValueKey('axis-settings-layout-reset'),
              title: Text(tr('恢复默认布局', 'Restore default layout')),
              trailing: const Icon(Icons.restore),
              onTap: () => controller.layout(WorkspaceLayoutSetting.reset),
            ),
          ),
        ]),
        const SizedBox(height: 12),
        Text(
          tr(
            '拖动分隔线调整面板；选中分隔线后方向键微调，双击还原宽度。布局组合键在文本输入框外生效。',
            'Drag dividers, focus one and use arrow keys to fine-tune, or double-click to reset width. Layout shortcuts work outside text fields.',
          ),
          style: type.bodySmall,
        ),
        if (state.layoutStorageFailed)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              tr('布局偏好暂无法保存', 'Layout preferences unavailable'),
              style: type.bodySmall?.copyWith(color: colors.error),
            ),
          ),
      ],
    );
  }

  Widget _connectionSettings() {
    final state = widget.workspaceSettings?.snapshot;
    if (state == null) return _appearance();
    final type = Theme.of(context).textTheme;
    Widget destination({
      required String key,
      required String label,
      required String detail,
      required bool enabled,
      required WorkspaceSettingsDestination target,
    }) => _at(
      target.name,
      ListTile(
        key: ValueKey(key),
        enabled: enabled,
        title: Text(label),
        subtitle: Text(detail),
        trailing: const Icon(Icons.chevron_right_rounded),
        onTap: enabled
            ? () {
                final ticket = widget.workspaceSettings?.prepare(target);
                if (ticket != null) Navigator.of(context).pop(ticket);
              }
            : null,
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        _heading(
          tr('连接与设备', 'Connections & devices'),
          tr(
            '管理本机连接与已授权设备。',
            'Manage local connections and authorized devices.',
          ),
        ),
        _group([
          if (state.devicesVisible)
            destination(
              key: 'axis-settings-phone-devices',
              label: tr('手机与设备', 'Phone & devices'),
              detail: tr(
                '查看授权记录及配对设置',
                'View authorization records and pairing settings',
              ),
              enabled: state.devicesEnabled,
              target: WorkspaceSettingsDestination.devices,
            ),
          if (state.developerVisible)
            destination(
              key: 'axis-settings-developer',
              label: tr('连接与开发者工具', 'Connection & developer tools'),
              detail: tr(
                '查看主机状态、连接和审计记录',
                'Inspect host status, connections and audit records',
              ),
              enabled: state.developerEnabled,
              target: WorkspaceSettingsDestination.developer,
            ),
        ]),
        const SizedBox(height: 12),
        if ((state.devicesVisible && !state.devicesEnabled) ||
            (state.developerVisible && !state.developerEnabled))
          Text(
            tr(
              '请先核实连接或处理原请求，再进入对应工具。',
              'Verify the connection or resolve the retained request before opening the affected tool.',
            ),
            style: type.bodySmall,
          ),
      ],
    );
  }

  Widget _modelStatusChip(String text, {bool warning = false}) {
    final colors = Theme.of(context).colorScheme;
    // Read-only status values must not resemble a selectable control.
    return Align(
      alignment: AlignmentDirectional.centerEnd,
      child: Text(
        text,
        textAlign: TextAlign.end,
        style: Theme.of(context).textTheme.labelMedium?.copyWith(
          color: warning ? colors.onSurfaceVariant : colors.onSurface,
        ),
      ),
    );
  }

  Widget _modelSettings() {
    final controller = widget.localModelStatus;
    final bound = controller?.isCurrent(controller.identity) == true;
    final inventory = bound ? controller?.inventory : null;
    final now = DateTime.now();
    final stale = inventory?.expiredAt(now) == true;
    final models = inventory?.models;
    final candidate =
        widget.candidateModelStatus?.value ?? CandidateModelSettingsState.none;
    final candidateLabel = switch (candidate) {
      CandidateModelSettingsState.none => tr('未连接', 'Not connected'),
      CandidateModelSettingsState.connectionUnconfirmed => tr(
        '连接待核实',
        'Connection unconfirmed',
      ),
      CandidateModelSettingsState.ready => tr('运行已核实', 'Runtime verified'),
      CandidateModelSettingsState.pending => tr('生成中', 'Generating'),
      CandidateModelSettingsState.recoveryUnconfirmed => tr(
        '恢复状态待核实',
        'Recovery unconfirmed',
      ),
      CandidateModelSettingsState.unknown => tr('结果待核实', 'Outcome unconfirmed'),
      CandidateModelSettingsState.completed => tr('回复已核实', 'Reply verified'),
      CandidateModelSettingsState.exhausted => tr(
        '验证次数已用完',
        'Verification limit reached',
      ),
    };
    final catalogueLabel = !bound
        ? tr('未连接目录', 'Catalogue not connected')
        : controller!.loading || inventory?.refreshing == true
        ? tr('读取中', 'Reading')
        : controller.failed
        ? tr('读取待核实', 'Read unconfirmed')
        : stale
        ? tr('目录已过期', 'Catalogue stale')
        : models == null
        ? tr('未读取', 'Not observed')
        : tr('已读取 ${models.length} 项', 'Read ${models.length} entries');
    final type = Theme.of(context).textTheme;
    final colors = Theme.of(context).colorScheme;
    String modelSize(int bytes) {
      final gib = bytes / (1024 * 1024 * 1024);
      return gib >= 1
          ? '${gib.toStringAsFixed(1)} GiB'
          : '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MiB';
    }

    return Column(
      key: const ValueKey('axis-model-services-content'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        _heading(
          tr('模型与服务', 'Models & services'),
          tr(
            '查看本机模型目录与当前已核实的运行状态。',
            'View the local model catalogue and current verified runtime state.',
          ),
        ),
        _at('runtime', _groupLabel(tr('当前运行', 'Current runtime'))),
        _group([
          _settingRow(
            candidate == CandidateModelSettingsState.none
                ? tr('本机模型', 'Local model')
                : candidate == CandidateModelSettingsState.connectionUnconfirmed
                ? tr('本机候选', 'Local candidate')
                : 'Qwen · 0.5B',
            candidate == CandidateModelSettingsState.none
                ? tr('尚无已验证的本机候选连接。', 'No verified local candidate connection.')
                : candidate == CandidateModelSettingsState.connectionUnconfirmed
                ? tr(
                    '当前连接或运行状态未核实。',
                    'Current connection or runtime state unconfirmed.',
                  )
                : tr(
                    '来源：Ollama · 已核实的临时候选连接。',
                    'Source: Ollama · verified temporary candidate connection.',
                  ),
            _modelStatusChip(
              candidateLabel,
              warning:
                  candidate ==
                      CandidateModelSettingsState.connectionUnconfirmed ||
                  candidate == CandidateModelSettingsState.unknown ||
                  candidate == CandidateModelSettingsState.recoveryUnconfirmed,
            ),
          ),
          _at(
            'quota',
            _settingRow(
              tr('剩余额度', 'Remaining quota'),
              tr('尚无权威额度数据。', 'No authoritative quota data.'),
              _modelStatusChip(tr('未知', 'Unknown'), warning: true),
            ),
          ),
        ]),
        const SizedBox(height: 8),
        Text(
          candidate == CandidateModelSettingsState.none
              ? tr(
                  '当前仅查看状态，尚未开放模型添加、启停或切换。',
                  'Status only. Model setup, start/stop and switching are not available.',
                )
              : tr(
                  '此连接仅用于本机候选验证，不是正式长期服务。',
                  'This connection is for local candidate verification, not a production service.',
                ),
          style: type.bodySmall?.copyWith(color: colors.onSurfaceVariant),
        ),
        const SizedBox(height: 20),
        _at('catalogue', _groupLabel(tr('本机模型目录', 'Local model catalogue'))),
        _group([
          _settingRow(
            tr('目录状态', 'Catalogue state'),
            bound
                ? tr(
                    '来源：Ollama 本机目录（仅目录观测）。',
                    'Source: Ollama local catalogue (observation only).',
                  )
                : tr('没有已核实的目录来源。', 'No verified catalogue source.'),
            _modelStatusChip(
              catalogueLabel,
              warning: !bound || stale || controller?.failed == true,
            ),
          ),
          if (models != null)
            for (final model in models)
              _settingRow(
                model.name,
                '${modelSize(model.sizeBytes)} · ${tr('未测试', 'Untested')}',
                Tooltip(
                  message: tr(
                    '目录记录不等于可运行模型，暂不可选择。',
                    'A catalogue record does not establish a runnable model.',
                  ),
                  child: _modelStatusChip(
                    tr('不可选', 'Not selectable'),
                    warning: true,
                  ),
                ),
              ),
          if (models != null && models.isEmpty)
            Padding(
              padding: const EdgeInsets.all(12),
              child: Text(
                tr(
                  '目录没有可展示的本机模型候选。',
                  'No local model candidates in the catalogue.',
                ),
                style: type.bodySmall,
              ),
            ),
        ]),
        const SizedBox(height: 8),
        Text(
          tr(
            '目录发现不代表运行测试、账户登录或额度可查。打开设置不会主动读取或刷新目录。',
            'Catalogue discovery does not prove execution, sign-in or quota access. Opening Settings does not read or refresh the catalogue.',
          ),
          style: type.bodySmall?.copyWith(color: colors.onSurfaceVariant),
        ),
        const SizedBox(height: 20),
        _groupLabel(tr('外部模型账户', 'External model accounts')),
        _group([
          FutureBuilder<NativeProviderAvailability>(
            future: _nativeProviderAvailability,
            builder: (context, snapshot) {
              final value = snapshot.data;
              final presentation = value == null
                  ? null
                  : NativeProviderAvailabilityPresentation.from(
                      value,
                      english: english,
                    );
              return _settingRow(
                'DeepSeek · ${tr('官方 API', 'Official API')}',
                presentation?.detail ??
                    (snapshot.connectionState == ConnectionState.done
                        ? tr(
                            '无法确认本机安全设置，账户和余额未知。',
                            'Native setup unconfirmed. Account and balance unknown.',
                          )
                        : tr('正在核对本机安全设置状态。', 'Checking native setup status.')),
                _modelStatusChip(
                  presentation?.title ?? tr('待核实', 'Unconfirmed'),
                  warning: presentation?.canRequestNativeSetup != true,
                ),
              );
            },
          ),
        ]),
        const SizedBox(height: 8),
        Text(
          tr(
            '账户和余额尚未确认；本页仅展示本机设置能力，不接受密钥或查询额度。',
            'Account and balance not confirmed. This page only shows native setup capability; it does not accept keys or query quota.',
          ),
          style: type.bodySmall?.copyWith(color: colors.onSurfaceVariant),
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
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
    child: LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth < 290 ||
            MediaQuery.textScalerOf(context).scale(14) > 18) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [Text(label), const SizedBox(height: 5), _keycaps(keys)],
          );
        }
        return Row(
          children: [
            Expanded(child: Text(label)),
            const SizedBox(width: 8),
            Flexible(
              child: Align(
                alignment: Alignment.centerRight,
                child: _keycaps(keys),
              ),
            ),
          ],
        );
      },
    ),
  );

  Widget _keyboard() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        _heading(
          tr('键盘操作', 'Keyboard shortcuts'),
          widget.isMac
              ? tr(
                  '按键与熟悉的 Mac 操作习惯一致。',
                  'Use familiar Mac shortcuts in the workspace.',
                )
              : tr('按当前设备的操作方式使用。', 'Controls for the current device.'),
        ),
        if (!widget.isMac)
          _group([
            Padding(
              padding: const EdgeInsets.all(12),
              child: Text(
                tr(
                  '当前设备使用屏幕操作。Mac 快捷键在 Mac 上查看。',
                  'Use on-screen controls on this device. Mac shortcuts are shown on Mac.',
                ),
              ),
            ),
          ])
        else ...[
          _groupLabel(tr('消息与编辑', 'Messages & editing')),
          _group([
            _at(
              'send',
              _shortcut(tr('在输入框发送消息', 'Send from composer'), [
                'Cmd+Enter',
                'Shift+Enter',
              ]),
            ),
            _shortcut(tr('在输入框换行', 'New line in composer'), ['Enter']),
            _at(
              'edit',
              _shortcut(tr('复制 / 粘贴 / 剪切', 'Copy / Paste / Cut'), [
                'Cmd+C',
                'Cmd+V',
                'Cmd+X',
              ]),
            ),
            _shortcut(tr('全选 / 撤销', 'Select all / Undo'), ['Cmd+A', 'Cmd+Z']),
          ]),
          const SizedBox(height: 15),
          _groupLabel(tr('窗口与导航', 'Window & navigation')),
          _group([
            _shortcut(tr('搜索项目与会话', 'Search projects and chats'), ['Cmd+F']),
            if (widget.workspaceSettings?.snapshot?.layoutAvailable ==
                true) ...[
              _shortcut(tr('项目与会话侧栏', 'Projects & chats sidebar'), [
                'Cmd+Option+1',
              ]),
              _shortcut(tr('审批面板', 'Approval panel'), ['Cmd+Option+2']),
              _shortcut(tr('专注模式', 'Focus mode'), ['Cmd+Option+3']),
            ],
            _shortcut(tr('打开设置', 'Open settings'), ['Cmd+,']),
            _shortcut(tr('关闭对话框', 'Close dialog'), ['Esc']),
            _at(
              'quit',
              _shortcut(
                tr('连续按两次退出（主机继续运行）', 'Press twice to quit (host continues)'),
                ['Cmd+Q'],
              ),
            ),
          ]),
        ],
      ],
    );
  }

  Widget _guideItem(String title, String detail) {
    final type = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(title, style: type.titleSmall),
          const SizedBox(height: 4),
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
        _at(
          'help',
          _heading(
            tr('使用指南', 'Workspace guide'),
            tr('了解这台设备上的操作与边界。', 'Understand what this device can do.'),
          ),
        ),
        _groupLabel(tr('工作区', 'Workspace')),
        _group([
          _guideItem(
            tr('调整布局', 'Adjust the layout'),
            widget.isMac
                ? tr(
                    '拖动分隔线，双击还原。方向键微调，专注模式临时隐藏侧栏。',
                    'Drag dividers; double-click to reset. Arrow keys adjust width, and focus hides sidebars temporarily.',
                  )
                : tr(
                    '连接后使用底部导航，在项目、会话和审批之间切换。',
                    'Once connected, use bottom navigation to switch projects, conversations and approvals.',
                  ),
          ),
          if (widget.isMac)
            _guideItem(
              tr('快速找到会话', 'Find a conversation'),
              tr(
                '按 Command+F 搜索项目或会话。只有一个匹配会话时可按回车直达；多个结果请自行选择。Esc 清除搜索。',
                'Press Command+F to search projects or chats. Return opens the only matching conversation; choose manually when there are several. Esc clears search.',
              ),
            ),
          _guideItem(
            tr('项目与审批', 'Projects and approvals'),
            tr(
              '项目中选择会话；审批只保存明确批准的本地记录。',
              'Pick a chat in its project. Approvals save only explicitly approved local records.',
            ),
          ),
        ]),
        const SizedBox(height: 15),
        _groupLabel(tr('连接与恢复', 'Connection & recovery')),
        _group([
          _guideItem(
            tr('连接与主机', 'Connection and host'),
            widget.isMac
                ? tr(
                    '关闭客户端不会停止主机；如连接中断，先核实主机状态。',
                    'Closing the client leaves the host running. If disconnected, verify the host status first.',
                  )
                : tr(
                    '断开手机不会停止电脑端主机。已保存且未过期的授权可手动重新连接。',
                    'Disconnecting the phone leaves the host running. A saved, unexpired authorization can reconnect manually.',
                  ),
          ),
          _guideItem(
            tr('手机授权与异网连接', 'Phone authorization & remote access'),
            tr(
              '旧版手机授权（V1）有效期为 24 小时，过期不能续用。核对手机自动日期与时间，再在 Mac「手机与设备」发起新授权。异网远程连接尚未开放。',
              'A legacy V1 authorization expires after 24 hours and cannot be renewed. Check automatic date and time on the phone, then start a new authorization in Mac Phone & devices. Access across different networks is not enabled.',
            ),
          ),
          _guideItem(
            tr('配对后网络中断', 'Network interrupted after pairing'),
            tr(
              'Mac 已接受配对且手机显示「重新连接（本次授权）」时，保持应用在前台，点击该按钮恢复，只读核实状态、不重复扫码。没有入口时查看提示。',
              'If Mac accepted pairing and the phone offers “Reconnect this authorization”, keep the phone app open and tap it. This performs read-only status verification without scanning again. If absent, follow the notice.',
            ),
          ),
          _guideItem(
            tr('未确认的请求', 'Unconfirmed requests'),
            tr(
              '先核实原请求结果，不会自动重发。',
              'Verify the original request outcome; it is not automatically replayed.',
            ),
          ),
          if (widget.isMac)
            _guideItem(
              tr('连接与开发者工具', 'Connection & developer tools'),
              tr(
                '如果当前工作区提供开发者工具，可从设置的连接与设备进入。连接令牌不是模型 API Key。',
                'When available, open developer tools in Settings → Connections. Connection credentials are not model API keys.',
              ),
            ),
        ]),
        const SizedBox(height: 15),
        _groupLabel(tr('能力与边界', 'Capabilities & boundaries')),
        _group([
          _guideItem(
            tr('当前能力', 'Current capabilities'),
            tr(
              '普通会话由本机记录并返回固定回执，真实 AI、命令或工程文件尚未接通。审批仅写入明确批准的本地标记。',
              'Ordinary chats are stored locally with scripted replies; no live AI, command or project file connection. Approvals only write explicitly approved local markers.',
            ),
          ),
          if (widget.isMac)
            _guideItem(
              tr('模型与账户', 'Models and accounts'),
              tr(
                '本机模型目录只表明发现了模型。DeepSeek 官方 API 即使显示可配置，也不代表已登录。账户与余额尚未核实；未知不等于零。',
                'A local model catalogue only records discovery. Setup availability for the official DeepSeek API does not mean you are signed in. Account and balance are unconfirmed; unknown is not zero.',
              ),
            ),
          if (_sections.contains(_SettingsSection.models))
            ListTile(
              key: const ValueKey('axis-settings-help-models'),
              title: Text(tr('查看模型与服务', 'View models & services')),
              subtitle: Text(
                tr('仅查看当前已知状态', 'View only currently known status'),
              ),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: () => _selectSection(_SettingsSection.models),
            ),
          if (widget.isMac)
            _guideItem(
              tr('终端', 'Terminal'),
              tr(
                '当前没有真实终端，Ctrl+C 不用于中断任务。',
                'No real terminal is connected. Ctrl+C is not bound to interrupt tasks.',
              ),
            ),
        ]),
        const SizedBox(height: 15),
        _group([
          ListTile(
            key: const ValueKey('axis-settings-help-about'),
            title: Text(tr('关于与更新', 'About & updates')),
            subtitle: Text(tr('查看版本与更新状态', 'View version and update status')),
            trailing: const Icon(Icons.chevron_right_rounded),
            onTap: () => _selectSection(_SettingsSection.about),
          ),
        ]),
        const SizedBox(height: 4),
        Text(
          tr(
            '外观偏好与连接授权分开管理。',
            'Appearance and connection authorization are managed separately.',
          ),
          style: type.bodySmall,
        ),
      ],
    );
  }

  Widget _about() {
    final type = Theme.of(context).textTheme;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _heading(
          tr('关于天枢', 'About Axis'),
          tr(
            '查看本机版本、构建与可信更新状态。',
            'View the installed version, build and trusted update status.',
          ),
        ),
        _groupLabel(tr('版本与更新', 'Version & updates')),
        _group([
          _at(
            'version',
            FutureBuilder<AxisBuildInfo>(
              future: _buildInfo,
              builder: (context, snapshot) {
                final info = snapshot.data;
                final version = info?.displayVersion ?? tr('未知', 'Unknown');
                final build = info?.build ?? tr('未知', 'Unknown');
                final channel = switch (info?.channel) {
                  'local-development' => tr('本地开发版', 'Local development build'),
                  'preview' => tr('预览渠道', 'Preview channel'),
                  'stable' => tr('稳定渠道', 'Stable channel'),
                  _ => tr('渠道未知', 'Unknown channel'),
                };
                return _guideItem(
                  tr('版本', 'Version'),
                  '$version · ${tr('构建', 'Build')} $build · $channel${info?.revision == null ? '' : '\n${tr('源码', 'Source')} ${info!.revision!.substring(0, 12)}'}',
                );
              },
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _at(
                  'update',
                  OutlinedButton(
                    onPressed: _checkingUpdate ? null : _checkUpdate,
                    child: Text(tr('检查更新', 'Check for updates')),
                  ),
                ),
                Text(
                  _checkingUpdate
                      ? tr('正在检查', 'Checking')
                      : switch (_updateState?.state) {
                          AxisUpdateState.unconfigured => tr(
                            '未配置可信更新渠道；不会自动下载或安装。',
                            'No trusted update channel configured; no automatic download or installation.',
                          ),
                          AxisUpdateState.unknown => tr(
                            '无法核实更新渠道。',
                            'Update channel could not be verified.',
                          ),
                          AxisUpdateState.newer => tr(
                            '已核实新版本：${_updateState!.version} · 构建 ${_updateState!.build}',
                            'Verified new version: ${_updateState!.version} · Build ${_updateState!.build}',
                          ),
                          AxisUpdateState.current => tr(
                            '已核实当前版本：${_updateState!.version}',
                            'Current version verified: ${_updateState!.version}',
                          ),
                          AxisUpdateState.unsupported => tr(
                            '新版本需要系统 ${_updateState!.minOS} 或更高版本。',
                            'Requires OS ${_updateState!.minOS} or later.',
                          ),
                          _ => tr('尚未检查', 'Not checked'),
                        },
                  style: type.bodySmall,
                ),
                if (!_checkingUpdate && _updateState?.notesZh != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(
                      english ? _updateState!.notesEn! : _updateState!.notesZh!,
                      style: type.bodySmall,
                    ),
                  ),
              ],
            ),
          ),
        ]),
      ],
    );
  }

  void _selectSection(_SettingsSection value) {
    if (value == section || !_sections.contains(value)) return;
    _searchNavigationEpoch++;
    if (_contentScroll.hasClients) _contentScroll.jumpTo(0);
    setState(() => section = value);
  }

  Widget _content() => switch (_activeSection) {
    _SettingsSection.appearance => _appearance(),
    _SettingsSection.layout => _layoutSettings(),
    _SettingsSection.connection => _connectionSettings(),
    _SettingsSection.models => _modelSettings(),
    _SettingsSection.keyboard => _keyboard(),
    _SettingsSection.guide => _guide(),
    _SettingsSection.about => _about(),
  };

  Widget _navigation({required bool vertical, bool horizontalCompact = false}) {
    final colors = Theme.of(context).colorScheme;
    final type = Theme.of(context).textTheme;
    Widget button(_SettingsSection value, {bool compactLabel = false}) {
      final selected = value == _activeSection;
      final neutralDesktop = widget.isMac && vertical;
      final color = selected
          ? (neutralDesktop ? colors.onSurface : colors.onPrimaryContainer)
          : colors.onSurfaceVariant;
      final icon = Icon(
        _sectionIcon(value),
        size: 18,
        color: selected && neutralDesktop ? colors.primary : color,
      );
      final label = Text(
        compactLabel
            ? switch (value) {
                _SettingsSection.about => tr('关于/更新', 'Updates'),
                _SettingsSection.keyboard => tr('快捷键', 'Keys'),
                _SettingsSection.connection => tr('连接', 'Devices'),
                _SettingsSection.models => tr('模型', 'Models'),
                _ => _sectionLabel(value),
              }
            : _sectionLabel(value),
        maxLines: horizontalCompact ? 1 : 2,
        overflow: TextOverflow.ellipsis,
        style: type.bodyMedium?.copyWith(
          color: color,
          fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
        ),
        textAlign: vertical ? TextAlign.start : TextAlign.center,
      );
      final control = Semantics(
        selected: selected,
        button: true,
        child: TextButton(
          key: ValueKey('axis-settings-section-${value.name}'),
          focusNode: _navigationFocus[value],
          onPressed: () => _selectSection(value),
          style: TextButton.styleFrom(
            minimumSize: Size(0, neutralDesktop ? 36 : 44),
            padding: EdgeInsets.symmetric(
              horizontal: vertical ? 9 : 3,
              vertical: neutralDesktop ? 5 : 7,
            ),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(7),
            ),
            foregroundColor: color,
            backgroundColor: selected
                ? (neutralDesktop
                      ? colors.surfaceContainerHigh
                      : colors.primaryContainer)
                : Colors.transparent,
          ),
          child: vertical || horizontalCompact
              ? Row(
                  children: [
                    icon,
                    const SizedBox(width: 9),
                    Expanded(child: label),
                  ],
                )
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [icon, const SizedBox(height: 2), label],
                ),
        ),
      );
      return Tooltip(message: _sectionLabel(value), child: control);
    }

    if (vertical) {
      if (widget.isMac) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final group in [
              (
                tr('工作区', 'WORKSPACE'),
                [
                  _SettingsSection.appearance,
                  _SettingsSection.layout,
                  _SettingsSection.keyboard,
                ],
              ),
              (
                tr('连接', 'CONNECTIONS'),
                [_SettingsSection.connection, _SettingsSection.models],
              ),
              (
                tr('支持', 'SUPPORT'),
                [_SettingsSection.guide, _SettingsSection.about],
              ),
            ])
              if (group.$2.any(_sections.contains)) ...[
                Padding(
                  padding: const EdgeInsets.fromLTRB(9, 6, 6, 6),
                  child: Text(
                    group.$1,
                    style: type.labelSmall?.copyWith(
                      color: colors.onSurfaceVariant,
                      fontWeight: FontWeight.w600,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                for (final value in group.$2.where(_sections.contains))
                  Padding(
                    padding: const EdgeInsets.only(bottom: 2),
                    child: button(value),
                  ),
                const SizedBox(height: 12),
              ],
          ],
        );
      }
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final value in _sections)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: button(value),
            ),
        ],
      );
    }
    if (horizontalCompact) {
      // A single scannable strip in exceptionally short windows / very large
      // text. Tab and the visible scrollbar reach every named destination.
      final cellWidth = MediaQuery.textScalerOf(context)
          .scale(100)
          .clamp(114.0, 170.0)
          .toDouble();
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final value in _sections)
            SizedBox(
              width: cellWidth,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 2),
                child: button(value, compactLabel: true),
              ),
            ),
        ],
      );
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        // Four mobile sections fit in one compact row. A full Mac nav uses
        // at most four cells per row, so all destinations retain useful labels.
        final columns = _sections.length <= 4
            ? _sections.length
            : constraints.maxWidth >= 400
            ? 4
            : 3;
        final cellWidth = constraints.maxWidth / columns;
        return Wrap(
          children: [
            for (final value in _sections)
              SizedBox(
                width: cellWidth,
                child: Padding(
                  padding: const EdgeInsets.all(2),
                  child: button(value, compactLabel: cellWidth < 105),
                ),
              ),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([
      widget.appearanceListenable,
      widget.appearanceFailureListenable,
      widget.workspaceSettings,
      widget.localModelStatus,
      widget.candidateModelStatus,
    ]),
    builder: (context, _) => _buildDialog(context),
  );

  Widget _buildDialog(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final availableHeight =
        (size.height - MediaQuery.viewInsetsOf(context).bottom - 36)
            .clamp(
              100.0,
              size.width < 630
                  ? 760.0
                  : (size.height * 0.84).clamp(540.0, 700.0),
            )
            .toDouble();
    final type = Theme.of(context).textTheme;
    final colors = Theme.of(context).colorScheme;
    return Dialog(
      key: const ValueKey('axis-preferences'),
      insetPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 18),
      clipBehavior: Clip.antiAlias,
      child: SizedBox(
        key: const ValueKey('axis-settings-panel'),
        width: 740,
        height: availableHeight,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final vertical =
                constraints.maxWidth >= 600 && availableHeight >= 330;
            final compact = availableHeight < 300;
            final compactNav =
                !vertical &&
                (constraints.maxHeight < 330 ||
                    (_sections.length > 4 &&
                        MediaQuery.textScalerOf(context).scale(14) > 18));
            final navigationController = compactNav
                ? _navigationHorizontalScroll
                : _navigationScroll;
            final content = ColoredBox(
              color: colors.surface,
              child: Scrollbar(
                controller: _contentScroll,
                thumbVisibility: true,
                thickness: 4,
                radius: const Radius.circular(3),
                child: SingleChildScrollView(
                  controller: _contentScroll,
                  key: ValueKey('axis-settings-page-${_activeSection.name}'),
                  padding: EdgeInsets.fromLTRB(
                    vertical ? 24 : 14,
                    compact ? 10 : 20,
                    vertical ? 24 : 14,
                    20,
                  ),
                  child: _content(),
                ),
              ),
            );
            return Focus(
              onKeyEvent: (_, event) {
                if (_searchOpen &&
                    event is KeyDownEvent &&
                    event.logicalKey == LogicalKeyboardKey.escape) {
                  if (_searchFocus.hasFocus &&
                      textInputOwnsComposition(
                        _search.value,
                        event,
                        HardwareKeyboard.instance.logicalKeysPressed,
                      )) {
                    // Do not close the search or let the dialog dismiss.
                    // The platform input method can still receive Escape.
                    return KeyEventResult.skipRemainingHandlers;
                  }
                  _closeSearch();
                  return KeyEventResult.handled;
                }
                return KeyEventResult.ignored;
              },
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: EdgeInsets.symmetric(
                      horizontal: vertical ? 18 : 12,
                      vertical: compact ? 4 : 10,
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: _searchOpen
                              ? _searchInput()
                              : Text(
                                  tr('设置', 'Settings'),
                                  style: type.titleLarge,
                                ),
                        ),
                        if (widget.isMac && !_searchOpen)
                          IconButton(
                            key: const ValueKey('axis-settings-search-open'),
                            focusNode: _searchTriggerFocus,
                            tooltip: tr('搜索设置', 'Search settings'),
                            onPressed: _openSearch,
                            icon: const Icon(Icons.search, size: 20),
                          ),
                        if (_searchOpen) const SizedBox(width: 8),
                        FilledButton.tonal(
                          onPressed: () => Navigator.of(context).pop(),
                          style: FilledButton.styleFrom(
                            minimumSize: Size(58, compact ? 36 : 42),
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
                  ),
                  const Divider(height: 1),
                  if (_searchOpen)
                    Expanded(child: _searchResults())
                  else if (vertical)
                    Expanded(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          SizedBox(
                            width: 168,
                            child: SingleChildScrollView(
                              padding: const EdgeInsets.fromLTRB(
                                10,
                                12,
                                10,
                                12,
                              ),
                              child: _navigation(vertical: true),
                            ),
                          ),
                          VerticalDivider(
                            width: 1,
                            thickness: 1,
                            color: colors.outlineVariant,
                          ),
                          Expanded(child: content),
                        ],
                      ),
                    )
                  else ...[
                    if (availableHeight >= 155)
                      ConstrainedBox(
                        constraints: BoxConstraints(
                          maxHeight: constraints.maxHeight * 0.40,
                        ),
                        child: Scrollbar(
                          controller: navigationController,
                          thumbVisibility: compactNav,
                          thickness: 3,
                          radius: const Radius.circular(3),
                          child: SingleChildScrollView(
                            key: ValueKey(
                              compactNav
                                  ? 'axis-settings-compact-navigation-scroll'
                                  : 'axis-settings-narrow-navigation-scroll',
                            ),
                            scrollDirection: compactNav
                                ? Axis.horizontal
                                : Axis.vertical,
                            controller: navigationController,
                            padding: EdgeInsets.fromLTRB(
                              7,
                              compactNav ? 3 : 5,
                              7,
                              compactNav ? 7 : 5,
                            ),
                            child: _navigation(
                              vertical: false,
                              horizontalCompact: compactNav,
                            ),
                          ),
                        ),
                      ),
                    const Divider(height: 1),
                    Expanded(child: content),
                  ],
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}
