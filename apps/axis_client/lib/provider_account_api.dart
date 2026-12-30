// Explicitly isolated synthetic local account-control client. Never use real
// credentials, derive model selection, or wire this capability into production.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';

typedef ProviderFixtureScope = ({
  String runtimeId,
  String instanceId,
  int port,
  String journalId,
});
typedef ProviderFixtureJson = Map<String, dynamic>;
const providerFixtureCapability = 'provider-account-fixture-v1';
const _maxTime = 8640000000000000 - 35000;
const _maxInt = 9007199254740991;
final _uuidExp = RegExp(
  r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
);
bool _match(Object? x, RegExp exp) =>
    x is String && exp.firstMatch(x)?.group(0) == x;
bool _hex(Object? x) => _match(x, RegExp(r'^[0-9a-f]{64}$'));
bool _uuid(Object? x) => _match(x, _uuidExp);
bool _account(Object? x) =>
    x is String && x.startsWith('account-') && _uuid(x.substring(8));
bool _epoch(Object? x) => x is int && x > 0 && x <= _maxInt;
bool _time(Object? x) => x is int && x >= 0 && x <= _maxTime;
bool _scope(ProviderFixtureScope s) =>
    _hex(s.runtimeId) &&
    _hex(s.instanceId) &&
    _hex(s.journalId) &&
    s.port >= 1024 &&
    s.port <= 65535;
ProviderFixtureJson _scopeJson(ProviderFixtureScope s) => {
  'runtimeId': s.runtimeId,
  'instanceId': s.instanceId,
  'port': s.port,
  'journalId': s.journalId,
};
Never _invalid() =>
    throw const FormatException('Invalid provider fixture protocol');
ProviderFixtureJson _exact(Object? value, List<String> keys) {
  if (value is! ProviderFixtureJson ||
      value.length != keys.length ||
      !keys.every(value.containsKey)) {
    _invalid();
  }
  return value;
}

bool _same(ProviderFixtureJson x, ProviderFixtureJson y) =>
    x.length == y.length &&
    x.entries.every(
      (e) =>
          y.containsKey(e.key) &&
          y[e.key] == e.value &&
          y[e.key].runtimeType == e.value.runtimeType,
    );
String _mac(String token, String body) =>
    Hmac(sha256, utf8.encode(token)).convert(utf8.encode(body)).toString();
bool _token(String t) {
  try {
    return _match(t, RegExp(r'^[A-Za-z0-9_-]{43}$')) &&
        base64Url.encode(base64Url.decode('$t=')).replaceAll('=', '') == t;
  } catch (_) {
    return false;
  }
}

bool _sameHex(Object? a, String b) {
  if (!_hex(a)) return false;
  final s = a as String;
  int delta = 0;
  for (var i = 0; i < 64; i++) {
    delta |= s.codeUnitAt(i) ^ b.codeUnitAt(i);
  }
  return delta == 0;
}

String _nonce() => List.generate(
  32,
  (_) => Random.secure().nextInt(256).toRadixString(16).padLeft(2, '0'),
).join();
ProviderFixtureJson decodeProviderFixtureJson(
  List<int> bytes, {
  int maxBytes = 512 * 1024,
}) {
  if (bytes.isEmpty || bytes.length > maxBytes) _invalid();
  final text = utf8.decode(bytes);
  final value = jsonDecode(text);
  // Compact canonical Node JSON is required. Decoded duplicate keys, escaped
  // aliases, whitespace, noncanonical numbers and malformed UTF-8 fail closed.
  if (value is! ProviderFixtureJson || jsonEncode(value) != text) _invalid();
  return value;
}

enum ProviderFixtureAction {
  status,
  begin,
  add,
  cancel,
  reauthorize,
  disable,
  revoke,
  refresh,
}

final class ProviderFixtureIntent {
  final ProviderFixtureScope scope;
  final ProviderFixtureAction action;
  final String? intentId, accountRef, attemptId;
  final int? epoch, authorizationExpiresAt, attemptExpiresAt;
  ProviderFixtureIntent._(
    this.scope,
    this.action, {
    this.intentId,
    this.accountRef,
    this.attemptId,
    this.epoch,
    this.authorizationExpiresAt,
    this.attemptExpiresAt,
  }) {
    if (!_scope(scope) ||
        (action != ProviderFixtureAction.status && !_uuid(intentId)) ||
        (![
              ProviderFixtureAction.status,
              ProviderFixtureAction.begin,
            ].contains(action) &&
            (!_account(accountRef) || !_epoch(epoch))) ||
        ([
              ProviderFixtureAction.add,
              ProviderFixtureAction.cancel,
            ].contains(action) &&
            !_uuid(attemptId)) ||
        (action == ProviderFixtureAction.add &&
            (!_time(authorizationExpiresAt) || authorizationExpiresAt == 0))) {
      _invalid();
    }
  }
  factory ProviderFixtureIntent.status(ProviderFixtureScope scope) =>
      ProviderFixtureIntent._(scope, ProviderFixtureAction.status);
  factory ProviderFixtureIntent.begin(
    ProviderFixtureScope scope,
    String intentId,
  ) => ProviderFixtureIntent._(
    scope,
    ProviderFixtureAction.begin,
    intentId: intentId,
  );
  factory ProviderFixtureIntent.binding(
    ProviderFixtureAttempt attempt,
    String intentId, {
    int? authorizationExpiresAt,
    required bool cancel,
  }) {
    if (!(cancel
            ? ['pending', 'expired'].contains(attempt.state)
            : attempt.state == 'pending') ||
        (!cancel && authorizationExpiresAt == null) ||
        (cancel && authorizationExpiresAt != null)) {
      _invalid();
    }
    return ProviderFixtureIntent._(
      attempt.scope,
      cancel ? ProviderFixtureAction.cancel : ProviderFixtureAction.add,
      intentId: intentId,
      accountRef: attempt.accountRef,
      epoch: attempt.credentialEpoch,
      attemptId: attempt.attemptId,
      authorizationExpiresAt: authorizationExpiresAt,
      attemptExpiresAt: attempt.expiresAt,
    );
  }
  factory ProviderFixtureIntent.selected(
    ProviderFixtureAccount selected,
    ProviderFixtureAction action,
    String intentId,
  ) {
    if (![
          ProviderFixtureAction.reauthorize,
          ProviderFixtureAction.disable,
          ProviderFixtureAction.revoke,
          ProviderFixtureAction.refresh,
        ].contains(action) ||
        selected.state == 'revoked' ||
        (action == ProviderFixtureAction.refresh &&
            selected.authorization != 'configured_not_verified') ||
        (action == ProviderFixtureAction.reauthorize &&
            !['enabled', 'disabled'].contains(selected.state)) ||
        (action == ProviderFixtureAction.disable &&
            selected.state == 'disabled')) {
      _invalid();
    }
    return ProviderFixtureIntent._(
      selected.scope,
      action,
      intentId: intentId,
      accountRef: selected.accountRef,
      epoch: selected.credentialEpoch,
    );
  }
  ProviderFixtureJson get params => {
    'actorId': 'host-admin',
    if (action == ProviderFixtureAction.begin) 'provider': 'deepseek',
    if (accountRef != null) 'accountRef': accountRef,
    if (epoch != null) 'credentialEpoch': epoch,
    if (attemptId != null) 'attemptId': attemptId,
    if (authorizationExpiresAt != null)
      'authorizationExpiresAt': authorizationExpiresAt,
    if (intentId != null) ...{'intentId': intentId, 'confirm': true},
  };
  ProviderFixtureJson sign(String token, String nonce, int now) {
    if (!_token(token) ||
        !_hex(nonce) ||
        !_time(now) ||
        now == 0 ||
        _mac(token, 'axis/runtime-identity/v1') != scope.runtimeId) {
      _invalid();
    }
    final p = params;
    return {
      ..._scopeJson(scope),
      'nonce': nonce,
      'issuedAt': now,
      'action': action.name,
      'params': p,
      'proof': _mac(
        token,
        jsonEncode([
          'axis/provider-account-control/v1',
          scope.runtimeId,
          scope.instanceId,
          scope.port,
          scope.journalId,
          nonce,
          now,
          action.name,
          p.values.toList(),
        ]),
      ),
    };
  }
}

final class ProviderFixtureAttempt {
  final ProviderFixtureScope scope;
  final String attemptId, accountRef, mode, state;
  final int credentialEpoch, createdAt, expiresAt;
  const ProviderFixtureAttempt._(
    this.scope,
    this.attemptId,
    this.accountRef,
    this.mode,
    this.state,
    this.credentialEpoch,
    this.createdAt,
    this.expiresAt,
  );
  factory ProviderFixtureAttempt.parse(
    Object? raw,
    ProviderFixtureScope scope,
  ) {
    final p = _exact(raw, [
      'attemptId',
      'accountRef',
      'provider',
      'mode',
      'credentialEpoch',
      'state',
      'createdAt',
      'expiresAt',
    ]);
    if (!_scope(scope) ||
        !_uuid(p['attemptId']) ||
        !_account(p['accountRef']) ||
        p['provider'] != 'deepseek' ||
        !['add', 'reauthorize'].contains(p['mode']) ||
        ![
          'pending',
          'completed',
          'cancelled',
          'expired',
        ].contains(p['state']) ||
        !_epoch(p['credentialEpoch']) ||
        !_time(p['createdAt']) ||
        !_time(p['expiresAt']) ||
        p['expiresAt'] - p['createdAt'] != 300000 ||
        (p['mode'] == 'add'
            ? p['credentialEpoch'] != 1
            : p['credentialEpoch'] < 2)) {
      _invalid();
    }
    return ProviderFixtureAttempt._(
      scope,
      p['attemptId'],
      p['accountRef'],
      p['mode'],
      p['state'],
      p['credentialEpoch'],
      p['createdAt'],
      p['expiresAt'],
    );
  }
}

final class ProviderFixtureMoney {
  final String currency, totalBalance, grantedBalance, toppedUpBalance;
  const ProviderFixtureMoney._(
    this.currency,
    this.totalBalance,
    this.grantedBalance,
    this.toppedUpBalance,
  );
  factory ProviderFixtureMoney.parse(Object? raw) {
    final r = _exact(raw, [
      'currency',
      'totalBalance',
      'grantedBalance',
      'toppedUpBalance',
    ]);
    final amount = RegExp(r'^-?(?:0|[1-9][0-9]{0,17})(?:\.[0-9]{1,18})?$');
    if (!['CNY', 'USD'].contains(r['currency']) ||
        ![
          'totalBalance',
          'grantedBalance',
          'toppedUpBalance',
        ].every((k) => _match(r[k], amount))) {
      _invalid();
    }
    return ProviderFixtureMoney._(
      r['currency'],
      r['totalBalance'],
      r['grantedBalance'],
      r['toppedUpBalance'],
    );
  }
}

final class ProviderFixtureBalance {
  final ProviderFixtureScope scope;
  final String accountRef, status;
  final int credentialEpoch;
  final int? observedAt;
  final bool? apiAvailable;
  final List<ProviderFixtureMoney>? balances;
  bool get synthetic => true;
  String get source => 'deepseek_user_balance';
  String get meter => 'api_prepaid_balance';
  const ProviderFixtureBalance._(
    this.scope,
    this.accountRef,
    this.status,
    this.credentialEpoch,
    this.observedAt,
    this.apiAvailable,
    this.balances,
  );
  factory ProviderFixtureBalance.parse(
    Object? raw,
    ProviderFixtureScope scope,
    String accountRef,
    int epoch, {
    required int now,
  }) {
    final r = _exact(raw, [
      'provider',
      'accountRef',
      'runtimeId',
      'credentialEpoch',
      'source',
      'meter',
      'status',
      'observedAt',
      'accountIdentity',
      'plan',
      'tokenUsage',
      'apiAvailable',
      'balances',
      'synthetic',
    ]);
    final status = r['status'],
        at = r['observedAt'],
        available = r['apiAvailable'],
        rows = r['balances'];
    if (!_scope(scope) ||
        !_account(accountRef) ||
        !_epoch(epoch) ||
        !_time(now) ||
        r['provider'] != 'deepseek' ||
        r['accountRef'] != accountRef ||
        r['runtimeId'] != scope.runtimeId ||
        r['credentialEpoch'] is! int ||
        r['credentialEpoch'] != epoch ||
        r['synthetic'] != true ||
        r['source'] != 'deepseek_user_balance' ||
        r['meter'] != 'api_prepaid_balance' ||
        r['accountIdentity'] != 'not_returned' ||
        r['plan'] != 'unknown' ||
        r['tokenUsage'] != 'unknown' ||
        ![
          'not_queried',
          'observed',
          'no_balance_data',
          'stale',
          'authentication_denied',
          'scope_denied',
          'provider_payment_required',
          'provider_timeout',
          'rate_limited',
          'redirect_denied',
          'provider_unavailable',
          'provider_rejected',
          'invalid_response',
          'timeout',
          'transport_unavailable',
          'authorization_denied',
          'cancelled',
        ].contains(status) ||
        (status == 'not_queried'
            ? at != null
            : (!_time(at) || at > now + 5000))) {
      _invalid();
    }
    List<ProviderFixtureMoney>? monies;
    if (status == 'observed' || status == 'no_balance_data') {
      if (available is! bool ||
          rows is! List ||
          rows.length > 2 ||
          ((status == 'observed') != rows.isNotEmpty)) {
        _invalid();
      }
      monies = List.unmodifiable(rows.map(ProviderFixtureMoney.parse));
      if (monies.map((m) => m.currency).toSet().length != monies.length) {
        _invalid();
      }
    } else if (available != null || rows != null) {
      _invalid();
    }
    // A value aged beyond the source's five-minute freshness window never
    // yields old figures even if a host response was delayed.
    if ((status == 'observed' || status == 'no_balance_data') &&
        now - (at as int) > 300000) {
      return ProviderFixtureBalance._(
        scope,
        accountRef,
        'stale',
        epoch,
        at,
        null,
        null,
      );
    }
    return ProviderFixtureBalance._(
      scope,
      accountRef,
      status,
      epoch,
      at,
      available,
      monies,
    );
  }
}

final class ProviderFixtureAccount {
  final ProviderFixtureScope scope;
  final String accountRef, state, authorization;
  final int credentialEpoch, createdAt, updatedAt;
  final ProviderFixtureBalance? balanceSnapshot;
  const ProviderFixtureAccount._(
    this.scope,
    this.accountRef,
    this.state,
    this.authorization,
    this.credentialEpoch,
    this.createdAt,
    this.updatedAt,
    this.balanceSnapshot,
  );
  factory ProviderFixtureAccount.parse(
    Object? raw,
    ProviderFixtureScope scope, {
    required bool listing,
    required int now,
  }) {
    final r = _exact(raw, [
      'accountRef',
      'provider',
      'state',
      'credentialEpoch',
      'createdAt',
      'updatedAt',
      'authorization',
      'providerIdentity',
      'plan',
      'meterStatus',
      'balance',
      'tokenUsage',
      if (listing) 'balanceSnapshot',
    ]);
    if (!_scope(scope) ||
        !_account(r['accountRef']) ||
        r['provider'] != 'deepseek' ||
        !_epoch(r['credentialEpoch']) ||
        !_time(r['createdAt']) ||
        !_time(r['updatedAt']) ||
        r['createdAt'] > r['updatedAt'] ||
        r['updatedAt'] > now + 5000 ||
        ![
          'enabled',
          'disabled',
          'reauthorizing',
          'revoked',
        ].contains(r['state']) ||
        !(r['state'] == 'enabled'
            ? [
                'configured_not_verified',
                'expired',
              ].contains(r['authorization'])
            : r['authorization'] == 'not_authorized') ||
        r['providerIdentity'] != 'unknown' ||
        r['plan'] != 'unknown' ||
        r['meterStatus'] != 'unknown' ||
        r['balance'] != null ||
        r['tokenUsage'] != null) {
      _invalid();
    }
    final snapshot = r['balanceSnapshot'];
    if (snapshot != null && r['authorization'] != 'configured_not_verified') {
      _invalid();
    }
    return ProviderFixtureAccount._(
      scope,
      r['accountRef'],
      r['state'],
      r['authorization'],
      r['credentialEpoch'],
      r['createdAt'],
      r['updatedAt'],
      snapshot == null
          ? null
          : ProviderFixtureBalance.parse(
              snapshot,
              scope,
              r['accountRef'],
              r['credentialEpoch'],
              now: now,
            ),
    );
  }
}

sealed class ProviderFixtureValue {}

final class ProviderFixtureStatus extends ProviderFixtureValue {
  final List<ProviderFixtureAccount> accounts;
  final List<ProviderFixtureAttempt> attempts;
  ProviderFixtureStatus._(this.accounts, this.attempts);
}

final class ProviderFixtureAttemptResult extends ProviderFixtureValue {
  final ProviderFixtureAttempt attempt;
  ProviderFixtureAttemptResult._(this.attempt);
}

final class ProviderFixtureAccountResult extends ProviderFixtureValue {
  final ProviderFixtureAccount account;
  ProviderFixtureAccountResult._(this.account);
}

final class ProviderFixtureBalanceResult extends ProviderFixtureValue {
  final ProviderFixtureBalance balance;
  ProviderFixtureBalanceResult._(this.balance);
}

ProviderFixtureValue parseProviderFixtureResponse(
  Object? raw,
  ProviderFixtureIntent intent, {
  required int now,
}) {
  if (!_time(now)) _invalid();
  final r = _exact(raw, ['version', 'source', 'synthetic', 'scope', 'value']);
  if (r['version'] is! int ||
      r['version'] != 1 ||
      r['source'] != 'disposable_provider_account_fixture' ||
      r['synthetic'] != true ||
      !_same(
        _exact(r['scope'], _scopeJson(intent.scope).keys.toList()),
        _scopeJson(intent.scope),
      )) {
    _invalid();
  }
  final v = r['value'];
  switch (intent.action) {
    case ProviderFixtureAction.status:
      final list = _exact(v, ['accounts', 'attempts']),
          a = list['accounts'],
          t = list['attempts'];
      if (a is! List || a.length > 128 || t is! List || t.length > 512) {
        _invalid();
      }
      final accounts = List<ProviderFixtureAccount>.unmodifiable(
        a.map(
          (x) => ProviderFixtureAccount.parse(
            x,
            intent.scope,
            listing: true,
            now: now,
          ),
        ),
      );
      final attempts = List<ProviderFixtureAttempt>.unmodifiable(
        t.map((x) => ProviderFixtureAttempt.parse(x, intent.scope)),
      );
      if (accounts.map((a) => a.accountRef).toSet().length != accounts.length ||
          attempts.map((a) => a.attemptId).toSet().length != attempts.length) {
        _invalid();
      }
      final activeAccounts = <String>{};
      for (final attempt in attempts) {
        if (attempt.createdAt > now + 5000) _invalid();
        if (attempt.state == 'pending' && attempt.expiresAt <= now) _invalid();
        final found = accounts
            .where((a) => a.accountRef == attempt.accountRef)
            .firstOrNull;
        if (attempt.state == 'completed' &&
            (found == null ||
                found.credentialEpoch < attempt.credentialEpoch)) {
          _invalid();
        }
        if (['pending', 'expired'].contains(attempt.state)) {
          if (!activeAccounts.add(attempt.accountRef)) _invalid();
          if (attempt.state == 'expired' && attempt.expiresAt > now + 5000) {
            _invalid();
          }
          if (attempt.mode == 'add'
              ? found != null
              : found == null ||
                    found.state != 'reauthorizing' ||
                    found.credentialEpoch + 1 != attempt.credentialEpoch) {
            _invalid();
          }
        }
      }
      if (accounts.any(
        (a) =>
            a.state == 'reauthorizing' &&
            !activeAccounts.contains(a.accountRef),
      )) {
        _invalid();
      }
      return ProviderFixtureStatus._(accounts, attempts);
    case ProviderFixtureAction.begin:
    case ProviderFixtureAction.cancel:
    case ProviderFixtureAction.reauthorize:
      final a = ProviderFixtureAttempt.parse(v, intent.scope);
      if (a.createdAt > now + 5000 ||
          (intent.action != ProviderFixtureAction.cancel &&
              a.expiresAt <= now)) {
        _invalid();
      }
      switch (intent.action) {
        case ProviderFixtureAction.begin:
          if (a.state != 'pending' || a.mode != 'add') _invalid();
        case ProviderFixtureAction.cancel:
          if (a.state != 'cancelled' ||
              a.attemptId != intent.attemptId ||
              a.accountRef != intent.accountRef ||
              a.credentialEpoch != intent.epoch) {
            _invalid();
          }
        case ProviderFixtureAction.reauthorize:
          if (a.state != 'pending' ||
              a.mode != 'reauthorize' ||
              a.accountRef != intent.accountRef ||
              a.credentialEpoch != intent.epoch! + 1) {
            _invalid();
          }
        default:
          _invalid();
      }
      return ProviderFixtureAttemptResult._(a);
    case ProviderFixtureAction.add:
    case ProviderFixtureAction.disable:
    case ProviderFixtureAction.revoke:
      final a = ProviderFixtureAccount.parse(
        v,
        intent.scope,
        listing: false,
        now: now,
      );
      final expected = switch (intent.action) {
        ProviderFixtureAction.add => 'enabled',
        ProviderFixtureAction.disable => 'disabled',
        _ => 'revoked',
      };
      if (a.accountRef != intent.accountRef ||
          a.credentialEpoch != intent.epoch ||
          a.state != expected ||
          (intent.action == ProviderFixtureAction.add &&
              a.authorization != 'configured_not_verified')) {
        _invalid();
      }
      return ProviderFixtureAccountResult._(a);
    case ProviderFixtureAction.refresh:
      final balance = ProviderFixtureBalance.parse(
        v,
        intent.scope,
        intent.accountRef!,
        intent.epoch!,
        now: now,
      );
      if (balance.status == 'not_queried') _invalid();
      return ProviderFixtureBalanceResult._(balance);
  }
}

/// Fixed safe errors never contain raw host replies, tokens or credentials.
enum ProviderFixtureFailure { notSent, unknown, readUnavailable }

final class ProviderFixtureError implements Exception {
  final ProviderFixtureFailure kind;
  final ProviderFixtureIntent intent;
  const ProviderFixtureError(this.kind, this.intent);
  @override
  String toString() => 'Provider fixture ${kind.name}';
}

/// An explicit test-only client: no discovery of real runtime token, no model
/// selection or provider call. Every operation gets EXACTLY ONE loopback socket
/// shared by anonymous health, host+JOURNAL proof and POST. Reconnect fails
/// before bearer transmission. No redirects/replays, no background refresh.
final class ProviderAccountFixtureApi {
  final ProviderFixtureScope scope;
  final String _adminToken;
  final int Function() _clock;
  final Set<String> _usedIntents = {};
  bool _busy = false, _closed = false, _uncertainMutation = false;
  int _generation = 0, _lastClock = -1;
  bool _clockFault = false;
  HttpClient? _client;
  ProviderAccountFixtureApi({
    required this.scope,
    required String fixtureAdminToken,
    int Function()? clock,
  }) : _adminToken = fixtureAdminToken,
       _clock = clock ?? _wall {
    if (!_scope(scope) ||
        !_token(_adminToken) ||
        _mac(_adminToken, 'axis/runtime-identity/v1') != scope.runtimeId) {
      _invalid();
    }
  }
  static int _wall() => DateTime.now().millisecondsSinceEpoch;
  int _now() {
    int value;
    try {
      value = _clock();
    } catch (_) {
      _clockFault = true;
      _invalid();
    }
    if (_clockFault || !_time(value) || value <= 0 || value < _lastClock) {
      _clockFault = true;
      _invalid();
    }
    _lastClock = value;
    return value;
  }

  bool get mutationUnconfirmed => _uncertainMutation;
  Uri _uri(String path) => Uri.parse('http://127.0.0.1:${scope.port}$path');
  void cancelRequests() {
    _generation++;
    _client?.close(force: true);
  }

  void close() {
    _closed = true;
    cancelRequests();
  }

  Future<ProviderFixtureValue> perform(
    ProviderFixtureIntent intent, {
    required bool Function() scopeCurrent,
    bool confirmed = false,
  }) async {
    final mutation = intent.action != ProviderFixtureAction.status;
    bool active() {
      try {
        return scopeCurrent();
      } catch (_) {
        return false;
      }
    }

    if (_closed ||
        _busy ||
        intent.scope != scope ||
        !active() ||
        (mutation &&
            (!confirmed ||
                _uncertainMutation ||
                _usedIntents.contains(intent.intentId) ||
                _usedIntents.length >= 2048))) {
      throw ProviderFixtureError(ProviderFixtureFailure.notSent, intent);
    }
    final generation = _generation;
    bool current() => !_closed && generation == _generation && active();
    _busy = true;
    bool sent = false;
    final client = HttpClient();
    client.findProxy = (_) => 'DIRECT';
    client.connectionTimeout = const Duration(seconds: 5);
    client.maxConnectionsPerHost = 1;
    var connected = false;
    client.connectionFactory = (uri, proxyHost, proxyPort) {
      if (connected ||
          !current() ||
          uri.scheme != 'http' ||
          uri.host != '127.0.0.1' ||
          uri.port != scope.port ||
          proxyHost != null ||
          proxyPort != null) {
        throw const SocketException('Fixture reconnect denied');
      }
      connected = true;
      return Socket.startConnect(InternetAddress.loopbackIPv4, scope.port);
    };
    _client = client;
    Future<ProviderFixtureJson> public(String path) async {
      if (!current()) _invalid();
      final req = await client
          .getUrl(_uri(path))
          .timeout(const Duration(seconds: 5));
      if (!current()) {
        req.abort();
        _invalid();
      }
      req.followRedirects = false;
      final response = await req.close().timeout(const Duration(seconds: 5));
      if (!current() ||
          response.statusCode != 200 ||
          !response.persistentConnection) {
        _invalid();
      }
      return _read(response, 8192);
    }

    try {
      final health = _exact(await public('/api/health'), [
        'ok',
        'protocol',
        'mode',
        'host',
        'capabilities',
      ]);
      final caps = health['capabilities'];
      if (!current() ||
          health['ok'] != true ||
          health['protocol'] is! int ||
          health['protocol'] != 1 ||
          health['mode'] != 'local-demo-marker' ||
          health['host'] != '127.0.0.1' ||
          caps is! List ||
          caps.length > 32 ||
          caps.any((x) => x is! String) ||
          caps.toSet().length != caps.length ||
          !caps.contains(providerFixtureCapability) ||
          !caps.contains('host-proof-v1') ||
          !caps.contains('journal-proof-v1')) {
        _invalid();
      }
      final nonce = _nonce();
      final proof = _exact(
        await public('/api/host/identity?challenge=$nonce'),
        [
          'runtimeId',
          'instanceId',
          'port',
          'nonce',
          'proof',
          'journalId',
          'journalProof',
        ],
      );
      final parts = [
        scope.runtimeId,
        scope.instanceId,
        scope.port.toString(),
        nonce,
      ];
      if (!current() ||
          proof['runtimeId'] != scope.runtimeId ||
          proof['instanceId'] != scope.instanceId ||
          proof['port'] is! int ||
          proof['port'] != scope.port ||
          proof['journalId'] != scope.journalId ||
          proof['nonce'] != nonce ||
          !_sameHex(
            proof['proof'],
            _mac(_adminToken, ['axis/host-proof/v1', ...parts].join('\n')),
          ) ||
          !_sameHex(
            proof['journalProof'],
            _mac(
              _adminToken,
              ['axis/journal-proof/v1', ...parts, scope.journalId].join('\n'),
            ),
          )) {
        _invalid();
      }
      final now = _now();
      if (intent.action == ProviderFixtureAction.add &&
          (intent.authorizationExpiresAt! <= now ||
              intent.attemptExpiresAt! <= now)) {
        _invalid();
      }
      final bytes = utf8.encode(
        jsonEncode(intent.sign(_adminToken, _nonce(), now)),
      );
      final request = await client
          .postUrl(_uri('/api/host/provider-accounts/${intent.action.name}'))
          .timeout(const Duration(seconds: 5));
      if (!current() ||
          (intent.action == ProviderFixtureAction.add &&
              (intent.authorizationExpiresAt! <= _now() ||
                  intent.attemptExpiresAt! <= _now()))) {
        request.abort();
        _invalid();
      }
      request.followRedirects = false;
      request.persistentConnection = false;
      request.headers.set(
        HttpHeaders.authorizationHeader,
        'Bearer $_adminToken',
      );
      request.headers.set('X-Axis-Journal-Id', scope.journalId);
      request.headers.set(HttpHeaders.contentTypeHeader, 'application/json');
      request.contentLength = bytes.length;
      if (mutation) _usedIntents.add(intent.intentId!);
      sent = true;
      request.add(bytes);
      final response = await request.close().timeout(
        const Duration(seconds: 12),
      );
      if (!current() || response.statusCode != 200) _invalid();
      final raw = await _read(response, 512 * 1024);
      if (!current()) _invalid();
      return parseProviderFixtureResponse(raw, intent, now: _now());
    } catch (_) {
      if (sent && mutation) _uncertainMutation = true;
      throw ProviderFixtureError(
        sent
            ? (mutation
                  ? ProviderFixtureFailure.unknown
                  : ProviderFixtureFailure.readUnavailable)
            : ProviderFixtureFailure.notSent,
        intent,
      );
    } finally {
      client.close(force: true);
      if (identical(_client, client)) _client = null;
      _busy = false;
    }
  }

  static Future<ProviderFixtureJson> _read(
    HttpClientResponse response,
    int max,
  ) async {
    if (response.headers.contentType?.mimeType != 'application/json' ||
        response.headers.value('cache-control') != 'no-store' ||
        response.contentLength > max) {
      _invalid();
    }
    final bytes = await response
        .fold<List<int>>([], (a, b) {
          if (a.length + b.length > max) _invalid();
          return a..addAll(b);
        })
        .timeout(const Duration(seconds: 5));
    return decodeProviderFixtureJson(bytes, maxBytes: max);
  }
}
