import 'package:axis_client/provider_usage_presentation.dart';
import 'package:axis_client/local_model_inventory.dart';
import 'package:flutter_test/flutter_test.dart';

import 'local_model_inventory_test.dart' show fixtureReply, fixtureScope;

final clock = DateTime.utc(2026, 12, 30, 8, 40);
const balanceKey = (ref: 'account-balance-fixture', credentialEpoch: 1);
const windowKey = (ref: 'account-window-fixture', credentialEpoch: 2);
ProviderUsageEntry balance({
  UsageReadingState state = UsageReadingState.fresh,
  String? amount = '24.80',
  bool? apiAvailable = true,
  int epoch = 1,
}) => ProviderUsageEntry.fixtureBalance(
  key: (ref: balanceKey.ref, credentialEpoch: epoch),
  titleZh: 'DeepSeek API',
  titleEn: 'DeepSeek API',
  state: state,
  balances: amount == null
      ? null
      : [
          CurrencyBalance(
            currency: UsageCurrency.cny,
            total: amount,
            granted: '0.00',
            toppedUp: amount,
          ),
        ],
  apiAvailable: apiAvailable,
  observedAt: amount == null ? null : clock,
  lastAttemptAt: clock,
  validUntil: clock.add(const Duration(minutes: 5)),
);
ProviderUsageEntry window({
  UsageReadingState state = UsageReadingState.fresh,
  int? percent = 32,
  DateTime? resetAt,
}) => ProviderUsageEntry.fixtureWindow(
  key: windowKey,
  titleZh: '订阅账号',
  titleEn: 'Subscription',
  state: state,
  hours: 5,
  remainingPercent: percent,
  observedAt: percent == null ? null : clock,
  resetAt: resetAt ?? clock.add(const Duration(hours: 2)),
  validUntil: clock.add(const Duration(minutes: 5)),
);
void main() {
  test('exact monetary strings vs unknown/unavailable/stale and zero, no percentage for money', () {
    final b = balance();
    expect(b.synthetic, true);
    expect(b.summary(false, clock), '余额 ¥24.80');
    expect(b.percentAt(clock), isNull);
    expect(balance(amount: '0.00').summary(false, clock), '余额 ¥0.00');
    expect(balance(amount: '-0.008001').summary(false, clock), '余额 ¥-0.008001');
    expect(
      balance(
        state: UsageReadingState.unknown,
        amount: null,
        apiAvailable: null,
      ).summary(false, clock),
      '未知',
    );
    expect(
      balance(
        state: UsageReadingState.unavailable,
        amount: null,
      ).summary(false, clock),
      isNot(contains('¥0')),
    );
    expect(
      balance(state: UsageReadingState.stale).summary(false, clock),
      '已过期',
    );
    expect(b.summary(false, clock.add(const Duration(minutes: 6))), '已过期');
    expect(
      balance(apiAvailable: false).summary(false, clock),
      contains('接口不可用'),
    );
    expect(
      () => CurrencyBalance(currency: UsageCurrency.cny, total: '1e2'),
      throwsFormatException,
    );
    expect(
      () => CurrencyBalance(currency: UsageCurrency.cny, total: '1.00\n'),
      throwsFormatException,
    );
    expect(() => balance(amount: null), throwsFormatException);
    final m = ProviderUsageEntry.fixtureBalance(
      key: balanceKey,
      titleZh: '双币种',
      titleEn: 'Two currencies',
      state: UsageReadingState.fresh,
      balances: [
        CurrencyBalance(currency: UsageCurrency.usd, total: '9.102'),
        CurrencyBalance(currency: UsageCurrency.cny, total: '2.10'),
      ],
      observedAt: clock,
    );
    expect(m.summary(false, clock), '2 种币种');
  });
  test('only window yields percent/explicit zero and reset makes stale, not replenished', () {
    final w = window();
    expect(w.percentAt(clock), 32);
    expect(w.summary(false, clock), contains('32%'));
    expect(window(percent: 0).percentAt(clock), 0);
    expect(window(percent: 0).warningAt(clock), true);
    expect(
      window(state: UsageReadingState.unknown, percent: null).percentAt(clock),
      isNull,
    );
    final reset = clock.add(const Duration(minutes: 1));
    final old = window(resetAt: reset);
    expect(old.percentAt(reset), isNull);
    expect(old.summary(false, reset), '已过期');
    expect(() => window(percent: 101), throwsFormatException);
  });
  test('production projection is only local catalogue, never local running or fake quota; route separate account epoch', () {
    final scope = fixtureScope(),
        i = LocalModelInventory.parse(
          fixtureReply(scope, observedAt: clock.millisecondsSinceEpoch),
          scope,
        );
    final entry = ProviderUsageEntry.verifiedCatalogue(
      inventory: i,
      loading: false,
      failed: false,
      now: clock,
    );
    expect(entry.synthetic, false);
    expect(entry.measure.kind, UsageMeasureKind.catalogue);
    expect(entry.summary(false, clock), '3 项候选 · 额度未知');
    expect(entry.percentAt(clock), isNull);
    expect(
      ConversationRoutePresentation.localDemo(fresh: true).synthetic,
      false,
    );
    expect(
      ConversationRoutePresentation.localDemo(fresh: false).accountKey,
      isNull,
    );
    final selected = ConversationRoutePresentation.fixtureAccount(window());
    expect(selected.accountKey, windowKey);
    expect(selected.accountKey, isNot(balance().key));
    expect(balance(epoch: 2).key, isNot(balanceKey));
    expect(
      () => ConversationRoutePresentation.fixtureAccount(entry),
      throwsFormatException,
    );
  });
}
