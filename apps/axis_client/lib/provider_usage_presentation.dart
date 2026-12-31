import 'local_model_inventory.dart';

// Presentation only, not authentication or account discovery. The only real
// factory in this version projects an already scope-verified local catalogue.
// Other factories explicitly carry synthetic provenance and are used only in
// UI tests; no production code can infer an account or execution from them.
typedef UsageEntryKey = ({String ref, int? credentialEpoch});

enum UsageReadingState { unknown, reading, fresh, stale, unavailable }

enum UsageMeasureKind { catalogue, localRuntime, prepaidBalance, rateWindow }

enum UsageCurrency { cny, usd }

String _tr(bool en, String zh, String english) => en ? english : zh;

final class CurrencyBalance {
  CurrencyBalance({
    required this.currency,
    required this.total,
    this.granted,
    this.toppedUp,
  }) {
    for (final value in [total, granted, toppedUp].whereType<String>()) {
      if (_amount.stringMatch(value) != value) {
        throw const FormatException('Invalid balance decimal');
      }
    }
  }
  final UsageCurrency currency;
  final String total;
  final String? granted, toppedUp;
  // Mirrors DeepSeek's isolated public decimal contract. Never convert via
  // floating point, round, add currencies, or infer tokens from money.
  static final _amount = RegExp(
    r'^-?(?:0|[1-9][0-9]{0,17})(?:\.[0-9]{1,18})?$',
  );
  String get code => currency == UsageCurrency.cny ? 'CNY' : 'USD';
  String get formatted => '${currency == UsageCurrency.cny ? '¥' : '\$'}$total';
}

sealed class UsageMeasure {
  const UsageMeasure();
  UsageMeasureKind get kind;
  bool get hasValue;
}

final class CatalogueUsage extends UsageMeasure {
  const CatalogueUsage._(this.candidates, this.listed, this.excluded);
  final int? candidates, listed, excluded;
  @override
  UsageMeasureKind get kind => UsageMeasureKind.catalogue;
  @override
  bool get hasValue => candidates != null;
}

final class LocalRuntimeUsage extends UsageMeasure {
  const LocalRuntimeUsage._(this.running);
  final bool? running;
  @override
  UsageMeasureKind get kind => UsageMeasureKind.localRuntime;
  @override
  bool get hasValue => running != null;
}

final class PrepaidBalanceUsage extends UsageMeasure {
  PrepaidBalanceUsage._({
    required List<CurrencyBalance>? balances,
    this.apiAvailable,
  }) : balances = balances == null ? null : List.unmodifiable(balances) {
    if (balances != null &&
        (balances.length > 2 ||
            balances.map((b) => b.currency).toSet().length !=
                balances.length)) {
      throw const FormatException('Invalid balance currencies');
    }
  }
  final List<CurrencyBalance>? balances;
  final bool? apiAvailable;
  @override
  UsageMeasureKind get kind => UsageMeasureKind.prepaidBalance;
  @override
  bool get hasValue => balances?.isNotEmpty == true;
}

final class RateWindowUsage extends UsageMeasure {
  RateWindowUsage._(this.hours, this.remainingPercent, this.resetAt) {
    if (hours <= 0 ||
        hours > 720 ||
        (remainingPercent != null &&
            (remainingPercent! < 0 || remainingPercent! > 100))) {
      throw const FormatException('Invalid usage window');
    }
  }
  final int hours;
  final int? remainingPercent;
  final DateTime? resetAt;
  @override
  UsageMeasureKind get kind => UsageMeasureKind.rateWindow;
  @override
  bool get hasValue => remainingPercent != null;
  String period(bool en) => _tr(en, '$hours小时窗口', '$hours-hour window');
}

final class ProviderUsageEntry {
  ProviderUsageEntry._({
    required this.key,
    required this.titleZh,
    required this.titleEn,
    required this.state,
    required this.measure,
    required this.synthetic,
    this.observedAt,
    this.lastAttemptAt,
    this.validUntil,
  }) {
    if (RegExp(r'^[A-Za-z0-9._-]{1,100}$').stringMatch(key.ref) != key.ref ||
        (key.credentialEpoch != null &&
            (key.credentialEpoch! <= 0 ||
                key.credentialEpoch! > 9007199254740991)) ||
        titleZh.isEmpty ||
        titleEn.isEmpty ||
        titleZh.length > 80 ||
        titleEn.length > 80) {
      throw const FormatException('Invalid usage presentation identity');
    }
    if (state == UsageReadingState.fresh &&
        (!measure.hasValue || observedAt == null)) {
      throw const FormatException('Missing actual reading');
    }
    if (measure.hasValue && observedAt == null) {
      throw const FormatException('Value without observation');
    }
    if (!synthetic && measure.kind != UsageMeasureKind.catalogue) {
      throw const FormatException('External production usage not connected');
    }
  }
  final UsageEntryKey key;
  final String titleZh, titleEn;
  final UsageReadingState state;
  final UsageMeasure measure;
  final bool synthetic;
  final DateTime? observedAt, lastAttemptAt, validUntil;
  String title(bool en) => _tr(en, titleZh, titleEn);

  factory ProviderUsageEntry.verifiedCatalogue({
    required LocalModelInventory? inventory,
    required bool loading,
    required bool failed,
    required DateTime now,
  }) {
    final i = inventory;
    final observed = i?.observedAt == null
        ? null
        : DateTime.fromMillisecondsSinceEpoch(i!.observedAt!);
    final attempted = i?.lastAttemptAt == null
        ? null
        : DateTime.fromMillisecondsSinceEpoch(i!.lastAttemptAt!);
    final state = loading || i?.refreshing == true
        ? UsageReadingState.reading
        : failed
        ? UsageReadingState.unavailable
        : i?.models == null
        ? (i?.reason != null && i?.reason != 'not_observed'
              ? UsageReadingState.unavailable
              : UsageReadingState.unknown)
        : i!.expiredAt(now)
        ? UsageReadingState.stale
        : UsageReadingState.fresh;
    return ProviderUsageEntry._(
      key: (ref: 'local-model-usage', credentialEpoch: null),
      titleZh: '本机',
      titleEn: 'Local',
      state: state,
      measure: CatalogueUsage._(i?.models?.length, i?.listed, i?.excluded),
      synthetic: false,
      observedAt: observed,
      lastAttemptAt: attempted,
      validUntil: observed?.add(LocalModelInventory.ttl),
    );
  }
  factory ProviderUsageEntry.fixtureRuntime({
    required UsageEntryKey key,
    required String titleZh,
    required String titleEn,
    required UsageReadingState state,
    required bool? running,
    DateTime? observedAt,
    DateTime? validUntil,
  }) => ProviderUsageEntry._(
    key: key,
    titleZh: titleZh,
    titleEn: titleEn,
    state: state,
    measure: LocalRuntimeUsage._(running),
    synthetic: true,
    observedAt: observedAt,
    validUntil: validUntil,
    lastAttemptAt: observedAt,
  );
  factory ProviderUsageEntry.fixtureBalance({
    required UsageEntryKey key,
    required String titleZh,
    required String titleEn,
    required UsageReadingState state,
    required List<CurrencyBalance>? balances,
    bool? apiAvailable,
    DateTime? observedAt,
    DateTime? lastAttemptAt,
    DateTime? validUntil,
  }) => ProviderUsageEntry._(
    key: key,
    titleZh: titleZh,
    titleEn: titleEn,
    state: state,
    measure: PrepaidBalanceUsage._(
      balances: balances,
      apiAvailable: apiAvailable,
    ),
    synthetic: true,
    observedAt: observedAt,
    lastAttemptAt: lastAttemptAt ?? observedAt,
    validUntil: validUntil,
  );
  factory ProviderUsageEntry.fixtureWindow({
    required UsageEntryKey key,
    required String titleZh,
    required String titleEn,
    required UsageReadingState state,
    required int hours,
    required int? remainingPercent,
    DateTime? resetAt,
    DateTime? observedAt,
    DateTime? lastAttemptAt,
    DateTime? validUntil,
  }) => ProviderUsageEntry._(
    key: key,
    titleZh: titleZh,
    titleEn: titleEn,
    state: state,
    measure: RateWindowUsage._(hours, remainingPercent, resetAt),
    synthetic: true,
    observedAt: observedAt,
    lastAttemptAt: lastAttemptAt ?? observedAt,
    validUntil: validUntil,
  );

  UsageReadingState stateAt(DateTime now) {
    if (state != UsageReadingState.fresh) return state;
    final reset = measure is RateWindowUsage
        ? (measure as RateWindowUsage).resetAt
        : null;
    if (observedAt == null ||
        now.isBefore(observedAt!) ||
        (validUntil != null && !now.isBefore(validUntil!)) ||
        (reset != null && !now.isBefore(reset))) {
      return UsageReadingState.stale;
    }
    return state;
  }

  String status(bool en, DateTime now) => switch (stateAt(now)) {
    UsageReadingState.unknown => _tr(en, '未知', 'Unknown'),
    UsageReadingState.reading => _tr(en, '读取中', 'Reading'),
    UsageReadingState.fresh => _tr(en, '已观察', 'Observed'),
    UsageReadingState.stale => _tr(en, '已过期', 'Stale'),
    UsageReadingState.unavailable =>
      synthetic
          ? _tr(en, '读取不可用', 'Read unavailable')
          : _tr(en, '待核实', 'Unconfirmed'),
  };
  String summary(bool en, DateTime now) {
    final state = stateAt(now), m = measure;
    if (m is CatalogueUsage) {
      final count = m.candidates;
      final catalogue = state == UsageReadingState.fresh && count != null
          ? _tr(en, '$count 项候选', '$count candidates')
          : state == UsageReadingState.stale && count != null
          ? _tr(en, '$count 项 · 过期', '$count · Stale')
          : status(en, now);
      return '$catalogue · ${_tr(en, '额度未知', 'Quota unknown')}';
    }
    if (state != UsageReadingState.fresh) return status(en, now);
    return switch (m) {
      LocalRuntimeUsage(:final running) =>
        running == true
            ? _tr(en, '本机运行', 'Local running')
            : _tr(en, '未运行', 'Not running'),
      PrepaidBalanceUsage(:final balances, :final apiAvailable) =>
        '${balances!.length == 1 ? '${_tr(en, '余额', 'Balance')} ${balances.single.formatted}' : _tr(en, '${balances.length} 种币种', '${balances.length} currencies')}${apiAvailable == false ? ' · ${_tr(en, '接口不可用', 'API unavailable')}' : ''}',
      RateWindowUsage(:final remainingPercent) =>
        '${m.period(en)} ${_tr(en, '剩余', 'left')} $remainingPercent%',
      _ => status(en, now),
    };
  }

  int? percentAt(DateTime now) =>
      stateAt(now) == UsageReadingState.fresh && measure is RateWindowUsage
      ? (measure as RateWindowUsage).remainingPercent
      : null;
  bool warningAt(DateTime now) {
    final s = stateAt(now), p = percentAt(now);
    return s == UsageReadingState.stale ||
        s == UsageReadingState.unavailable ||
        (p != null && p <= 20) ||
        (s == UsageReadingState.fresh &&
            measure is PrepaidBalanceUsage &&
            (measure as PrepaidBalanceUsage).apiAvailable == false);
  }

  String get widgetId => key.credentialEpoch == null
      ? key.ref
      : '${key.ref}-${key.credentialEpoch}';
}

// A conversation route is its own read-only binding. Looking at a usage card
// or explicitly refreshing that reading cannot select or modify this route.
final class ConversationRoutePresentation {
  const ConversationRoutePresentation._({
    required this.labelZh,
    required this.labelEn,
    required this.synthetic,
    this.accountKey,
  });
  final String labelZh, labelEn;
  final bool synthetic;
  final UsageEntryKey? accountKey;
  factory ConversationRoutePresentation.localDemo({required bool fresh}) =>
      ConversationRoutePresentation._(
        labelZh: fresh ? '本机记录' : '本机记录（状态待核实）',
        labelEn: fresh ? 'Local records' : 'Local records (unconfirmed)',
        synthetic: false,
      );
  factory ConversationRoutePresentation.localCandidate({required bool fresh}) =>
      ConversationRoutePresentation._(
        labelZh: fresh ? 'Qwen · 0.5B · 本机' : 'Qwen · 本机（状态待核实）',
        labelEn: fresh ? 'Qwen · 0.5B · Local' : 'Qwen · Local (unconfirmed)',
        synthetic: false,
      );
  factory ConversationRoutePresentation.fixtureAccount(
    ProviderUsageEntry entry,
  ) {
    if (!entry.synthetic || entry.key.credentialEpoch == null) {
      throw const FormatException('No product account route connected');
    }
    return ConversationRoutePresentation._(
      labelZh: entry.titleZh,
      labelEn: entry.titleEn,
      accountKey: entry.key,
      synthetic: true,
    );
  }
  String label(bool en) =>
      '${synthetic ? _tr(en, '示例 · ', 'Sample · ') : ''}${_tr(en, labelZh, labelEn)}';
}
