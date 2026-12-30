// Local native metadata only. No host token, key, private ref, provider route,
// storage or UI activation. Native confirmation remains authoritative.
import 'package:flutter/services.dart';

const _kind = 'mac-local-provider-registry-v1';
const _max = 9007199254740991;
const _maxTime = 8640000000000000;
final _uuid = RegExp(
  r'^[a-f0-9]{8}-[a-f0-9]{4}-4[a-f0-9]{3}-[89ab][a-f0-9]{3}-[a-f0-9]{12}$',
);
final _hex = RegExp(r'^[a-f0-9]{64}$');
final _account = RegExp(
  r'^account-[a-f0-9]{8}-[a-f0-9]{4}-4[a-f0-9]{3}-[89ab][a-f0-9]{3}-[a-f0-9]{12}$',
);
final _money = RegExp(r'^-?(?:0|[1-9][0-9]{0,17})(?:\.[0-9]{1,18})?$');
Never _bad() => throw const FormatException('invalid native provider metadata');
Map<Object?, Object?> _map(Object? raw, Set<String> keys) {
  if (raw is! Map ||
      raw.length != keys.length ||
      !keys.every(raw.containsKey)) {
    _bad();
  }
  return Map<Object?, Object?>.of(raw);
}

String _pattern(Object? v, RegExp p) {
  if (v is! String || p.firstMatch(v)?.end != v.length) _bad();
  return v;
}

String _one(Object? v, Set<String> values) {
  if (v is! String || !values.contains(v)) _bad();
  return v;
}

int _int(Object? v, [int min = 1, int max = _max]) {
  if (v is! int || v < min || v > max) _bad();
  return v;
}

int _time(Object? v) => _int(v, 0, _maxTime);
List<Object?> _list(Object? v, int cap) {
  if (v is! List || v.length > cap) _bad();
  return v.cast<Object?>();
}

class NativeProviderScope {
  final String installationId, registryId;
  const NativeProviderScope._(this.installationId, this.registryId);
  factory NativeProviderScope._parse(Object? raw) {
    final m = _map(raw, {'kind', 'installationId', 'registryId'});
    if (m['kind'] != _kind) _bad();
    final a = _pattern(m['installationId'], _hex),
        b = _pattern(m['registryId'], _hex);
    if (a == b) _bad();
    return NativeProviderScope._(a, b);
  }
  Map<String, Object> _wire() => {
    'kind': _kind,
    'installationId': installationId,
    'registryId': registryId,
  };
  bool _same(NativeProviderScope other) =>
      installationId == other.installationId && registryId == other.registryId;
}

enum NativeProviderAction { begin, bind, cancel, reauthorize, disable, revoke }

class NativeProviderIntent {
  final NativeProviderAction action;
  final String intentId;
  final String? accountRef, attemptId;
  final int? credentialEpoch, authorizationExpiresAt;
  NativeProviderIntent({
    required this.action,
    required this.intentId,
    this.accountRef,
    this.credentialEpoch,
    this.attemptId,
    this.authorizationExpiresAt,
  }) {
    _pattern(intentId, _uuid);
    if (action == NativeProviderAction.begin) {
      if (accountRef != null ||
          credentialEpoch != null ||
          attemptId != null ||
          authorizationExpiresAt != null) {
        _bad();
      }
    } else {
      _pattern(accountRef, _account);
      _int(credentialEpoch);
      if (action == NativeProviderAction.bind ||
          action == NativeProviderAction.cancel) {
        _pattern(attemptId, _uuid);
      } else if (attemptId != null) {
        _bad();
      }
      if (action == NativeProviderAction.bind) {
        _int(authorizationExpiresAt, 1, _maxTime);
      } else if (authorizationExpiresAt != null) {
        _bad();
      }
    }
  }
  factory NativeProviderIntent._parse(Object? raw) {
    if (raw is! Map) _bad();
    final action = NativeProviderAction.values.singleWhere(
      (a) => a.name == raw['action'],
      orElse: _bad,
    );
    final i = NativeProviderIntent(
      action: action,
      intentId: _pattern(raw['intentId'], _uuid),
      accountRef: raw['accountRef'] == null
          ? null
          : _pattern(raw['accountRef'], _account),
      credentialEpoch: raw['credentialEpoch'] == null
          ? null
          : _int(raw['credentialEpoch']),
      attemptId: raw['attemptId'] == null
          ? null
          : _pattern(raw['attemptId'], _uuid),
      authorizationExpiresAt: raw['authorizationExpiresAt'] == null
          ? null
          : _time(raw['authorizationExpiresAt']),
    );
    final expected = i._wire();
    final m = _map(raw, expected.keys.toSet());
    if (!expected.entries.every((e) => m[e.key] == e.value)) _bad();
    return i;
  }
  Map<String, Object> _wire() => {
    'action': action.name,
    'intentId': intentId,
    if (action == NativeProviderAction.begin) 'provider': 'deepseek',
    'accountRef': ?accountRef,
    'credentialEpoch': ?credentialEpoch,
    'attemptId': ?attemptId,
    'authorizationExpiresAt': ?authorizationExpiresAt,
  };
}

class NativeProviderMoney {
  final String currency, totalBalance, grantedBalance, toppedUpBalance;
  const NativeProviderMoney._(
    this.currency,
    this.totalBalance,
    this.grantedBalance,
    this.toppedUpBalance,
  );
  factory NativeProviderMoney._parse(Object? raw) {
    final m = _map(raw, {
      'currency',
      'totalBalance',
      'grantedBalance',
      'toppedUpBalance',
    });
    return NativeProviderMoney._(
      _one(m['currency'], {'CNY', 'USD'}),
      _pattern(m['totalBalance'], _money),
      _pattern(m['grantedBalance'], _money),
      _pattern(m['toppedUpBalance'], _money),
    );
  }
}

class NativeProviderBalance {
  final String accountRef;
  final int credentialEpoch, observedAt;
  final bool apiAvailable;
  final List<NativeProviderMoney> balances;
  const NativeProviderBalance._(
    this.accountRef,
    this.credentialEpoch,
    this.observedAt,
    this.apiAvailable,
    this.balances,
  );
  factory NativeProviderBalance._parse(Object? raw, String account, int epoch) {
    final m = _map(raw, {
      'source',
      'meter',
      'accountRef',
      'credentialEpoch',
      'observedAt',
      'apiAvailable',
      'status',
      'balances',
    });
    if (m['source'] != 'deepseek_user_balance' ||
        m['meter'] != 'api_prepaid_balance' ||
        m['accountRef'] != account ||
        m['credentialEpoch'] is! int ||
        m['credentialEpoch'] != epoch ||
        m['apiAvailable'] is! bool) {
      _bad();
    }
    final rows = _list(
      m['balances'],
      2,
    ).map(NativeProviderMoney._parse).toList();
    if (rows.map((r) => r.currency).toSet().length != rows.length ||
        m['status'] != (rows.isEmpty ? 'no_data' : 'observed')) {
      _bad();
    }
    return NativeProviderBalance._(
      account,
      epoch,
      _time(m['observedAt']),
      m['apiAvailable'] as bool,
      List.unmodifiable(rows),
    );
  }
}

class NativeProviderAccount {
  final String accountRef, state, authorization;
  final int credentialEpoch, createdAt, updatedAt;
  final NativeProviderBalance? balance;
  const NativeProviderAccount._(
    this.accountRef,
    this.state,
    this.authorization,
    this.credentialEpoch,
    this.createdAt,
    this.updatedAt,
    this.balance,
  );
  factory NativeProviderAccount._parse(Object? raw) {
    final m = _map(raw, {
      'provider',
      'accountRef',
      'state',
      'credentialEpoch',
      'createdAt',
      'updatedAt',
      'authorization',
      'providerIdentity',
      'plan',
      'balance',
    });
    if (m['provider'] != 'deepseek' ||
        m['providerIdentity'] != 'unknown' ||
        m['plan'] != 'unknown') {
      _bad();
    }
    final account = _pattern(m['accountRef'], _account),
        epoch = _int(m['credentialEpoch']),
        created = _time(m['createdAt']),
        updated = _time(m['updatedAt']);
    final state = _one(m['state'], {
      'enabled',
      'disabled',
      'reauthorizing',
      'revoked',
    });
    final authorization = _one(m['authorization'], {
      'not_authorized',
      'expired',
      'configured_not_verified',
    });
    if (updated < created ||
        (state == 'enabled') == (authorization == 'not_authorized')) {
      _bad();
    }
    final balance = m['balance'] == null
        ? null
        : NativeProviderBalance._parse(m['balance'], account, epoch);
    if (balance != null &&
        (state != 'enabled' || authorization != 'configured_not_verified')) {
      _bad();
    }
    return NativeProviderAccount._(
      account,
      state,
      authorization,
      epoch,
      created,
      updated,
      balance,
    );
  }
}

enum NativeProviderDisposition { unknown, confirmed, rejected, notConfirmed }

class NativeProviderReceipt {
  final String accountRef, state;
  final int credentialEpoch, createdAt, terminalTime;
  final String? attemptId, mode;
  const NativeProviderReceipt._(
    this.accountRef,
    this.state,
    this.credentialEpoch,
    this.createdAt,
    this.terminalTime,
    this.attemptId,
    this.mode,
  );
  factory NativeProviderReceipt._parse(
    Object? raw,
    NativeProviderIntent intent,
    int at,
  ) {
    if (raw is! Map) _bad();
    final attempt = raw['kind'] == 'attempt';
    final m = _map(raw, {
      'kind',
      'accountRef',
      'credentialEpoch',
      'state',
      'createdAt',
      if (attempt) ...{'attemptId', 'mode', 'expiresAt'} else 'updatedAt',
    });
    if (!attempt && m['kind'] != 'account') _bad();
    final a = _pattern(m['accountRef'], _account),
        e = _int(m['credentialEpoch']),
        c = _time(m['createdAt']),
        t = _time(m[attempt ? 'expiresAt' : 'updatedAt']);
    final s = _one(
      m['state'],
      attempt ? {'pending', 'cancelled'} : {'enabled', 'disabled', 'revoked'},
    );
    final id = attempt ? _pattern(m['attemptId'], _uuid) : null,
        mode = attempt ? _one(m['mode'], {'add', 'reauthorize'}) : null;
    if (t < c ||
        (attempt && t - c != 300000) ||
        (intent.accountRef != null && intent.accountRef != a)) {
      _bad();
    }
    final valid = switch (intent.action) {
      NativeProviderAction.begin =>
        attempt && s == 'pending' && mode == 'add' && e == 1 && c == at,
      NativeProviderAction.reauthorize =>
        attempt &&
            s == 'pending' &&
            mode == 'reauthorize' &&
            e == intent.credentialEpoch! + 1 &&
            c == at,
      NativeProviderAction.cancel =>
        attempt &&
            s == 'cancelled' &&
            e == intent.credentialEpoch &&
            id == intent.attemptId &&
            c <= at,
      NativeProviderAction.bind =>
        !attempt &&
            s == 'enabled' &&
            e == intent.credentialEpoch &&
            t == at &&
            at < intent.authorizationExpiresAt!,
      NativeProviderAction.disable =>
        !attempt && s == 'disabled' && e == intent.credentialEpoch && t == at,
      NativeProviderAction.revoke =>
        !attempt && s == 'revoked' && e == intent.credentialEpoch && t == at,
    };
    if (!valid) _bad();
    return NativeProviderReceipt._(a, s, e, c, t, id, mode);
  }
}

class NativeProviderRecovery {
  final NativeProviderDisposition disposition;
  final NativeProviderReceipt? receipt;
  final int? historicalAt;
  const NativeProviderRecovery._(
    this.disposition, [
    this.receipt,
    this.historicalAt,
  ]);
  factory NativeProviderRecovery._parse(
    Object? raw,
    NativeProviderIntent intent, {
    required bool lookup,
  }) {
    if (raw is! Map) _bad();
    if (raw['disposition'] == 'unknown') {
      _map(raw, {'disposition'});
      return const NativeProviderRecovery._(NativeProviderDisposition.unknown);
    }
    if (!lookup && raw['status'] == 'not_confirmed') {
      _map(raw, {'status'});
      return const NativeProviderRecovery._(
        NativeProviderDisposition.notConfirmed,
      );
    }
    if (raw['disposition'] == 'confirmed') {
      final m = _map(raw, {
        'disposition',
        'historical',
        'committedAt',
        'receipt',
      });
      if (m['historical'] != true) _bad();
      final at = _time(m['committedAt']);
      return NativeProviderRecovery._(
        NativeProviderDisposition.confirmed,
        NativeProviderReceipt._parse(m['receipt'], intent, at),
        at,
      );
    }
    final m = _map(raw, {'disposition', 'historical', 'rejectedAt', 'reason'});
    if (m['disposition'] != 'rejected' ||
        m['historical'] != true ||
        m['reason'] != 'local_no_effect' ||
        intent.action == NativeProviderAction.bind) {
      _bad();
    }
    return NativeProviderRecovery._(
      NativeProviderDisposition.rejected,
      null,
      _time(m['rejectedAt']),
    );
  }
}

class NativeProviderAvailability {
  final NativeProviderScope? scope;
  final String? reason;
  const NativeProviderAvailability._(this.scope, this.reason);
  bool get ready => scope != null;
}

class NativeProviderRefresh {
  final NativeProviderBalance? balance;
  final String status;
  const NativeProviderRefresh._(this.status, [this.balance]);
}

class NativeLocalProviderApi {
  final MethodChannel _channel;
  NativeLocalProviderApi([
    this._channel = const MethodChannel('axis/native-local-provider-v1'),
  ]);
  Future<NativeProviderAvailability> availability() async {
    try {
      final raw = await _channel.invokeMethod<Object?>('availability');
      if (raw is! Map) _bad();
      final m = _map(raw, {
        'version',
        'source',
        'value',
        if (raw.containsKey('scope')) 'scope',
      });
      if (m['version'] is! int || m['version'] != 1 || m['source'] != _kind) {
        _bad();
      }
      if (m.containsKey('scope')) {
        final v = _map(m['value'], {'state'});
        if (v['state'] != 'ready') _bad();
        return NativeProviderAvailability._(
          NativeProviderScope._parse(m['scope']),
          null,
        );
      }
      final v = _map(m['value'], {'state', 'reason'});
      if (v['state'] != 'unavailable') _bad();
      return NativeProviderAvailability._(
        null,
        _one(v['reason'], {
          'featureDisabled',
          'wrongBundle',
          'signatureUnavailable',
          'unsigned',
          'debugOrWeakRuntime',
          'entitlementMismatch',
          'profileMissing',
          'profileUnverified',
          'closed',
        }),
      );
    } catch (_) {
      return const NativeProviderAvailability._(null, 'unavailable');
    }
  }

  Future<Object?> _call(
    NativeProviderScope scope,
    String method,
    Map<String, Object> args,
  ) async {
    final ready = await availability();
    if (ready.scope == null || !scope._same(ready.scope!)) _bad();
    final raw = await _channel.invokeMethod<Object?>(method, {
      'scope': scope._wire(),
      ...args,
    });
    final m = _map(raw, {'version', 'source', 'scope', 'value'});
    if (m['version'] is! int ||
        m['version'] != 1 ||
        m['source'] != _kind ||
        !scope._same(NativeProviderScope._parse(m['scope']))) {
      _bad();
    }
    return m['value'];
  }

  // Failed metadata reads are NOT a successful empty list.
  Future<List<NativeProviderAccount>?> list(NativeProviderScope scope) async {
    try {
      final raw = _map(await _call(scope, 'list', {}), {'accounts'});
      final rows = _list(
        raw['accounts'],
        1000,
      ).map(NativeProviderAccount._parse).toList();
      if (rows.map((a) => a.accountRef).toSet().length != rows.length) _bad();
      return List.unmodifiable(rows);
    } catch (_) {
      return null;
    }
  }

  Future<List<NativeProviderIntent>?> pending(NativeProviderScope scope) async {
    try {
      final raw = _map(await _call(scope, 'pending', {}), {'intents'});
      final rows = _list(
        raw['intents'],
        1000,
      ).map(NativeProviderIntent._parse).toList();
      if (rows.map((a) => a.intentId).toSet().length != rows.length) _bad();
      return List.unmodifiable(rows);
    } catch (_) {
      return null;
    }
  }

  Future<NativeProviderRecovery> lookup(
    NativeProviderScope scope,
    NativeProviderIntent intent,
  ) => _recover(scope, intent, true);
  // Caller must make each explicit action decision. No retry, auto-replay,
  // native consent bypass or implied authorization from viewing metadata.
  Future<NativeProviderRecovery> submit(
    NativeProviderScope scope,
    NativeProviderIntent intent,
  ) => _recover(scope, intent, false);
  Future<NativeProviderRecovery> _recover(
    NativeProviderScope scope,
    NativeProviderIntent intent,
    bool lookup,
  ) async {
    try {
      return NativeProviderRecovery._parse(
        await _call(scope, lookup ? 'lookup' : intent.action.name, {
          'intent': intent._wire(),
        }),
        intent,
        lookup: lookup,
      );
    } catch (_) {
      return const NativeProviderRecovery._(NativeProviderDisposition.unknown);
    }
  }

  Future<NativeProviderRefresh> refresh(
    NativeProviderScope scope, {
    required String accountRef,
    required int credentialEpoch,
    required String intentId,
  }) async {
    try {
      _pattern(accountRef, _account);
      _int(credentialEpoch);
      _pattern(intentId, _uuid);
      final raw = await _call(scope, 'refresh', {
        'accountRef': accountRef,
        'credentialEpoch': credentialEpoch,
        'intentId': intentId,
      });
      if (raw is! Map) _bad();
      if (raw['status'] == 'observed' || raw['status'] == 'no_data') {
        final balance = NativeProviderBalance._parse(
          raw,
          accountRef,
          credentialEpoch,
        );
        return NativeProviderRefresh._(
          balance.balances.isEmpty ? 'no_data' : 'observed',
          balance,
        );
      }
      if (raw['status'] == 'not_confirmed' || raw['status'] == 'unknown') {
        _map(raw, {'status'});
        return NativeProviderRefresh._(raw['status'] as String);
      }
      final m = _map(raw, {'status', 'reason'});
      if (m['status'] != 'unavailable') _bad();
      _one(m['reason'], {
        'invalidResponse',
        'authenticationDenied',
        'scopeDenied',
        'paymentRequired',
        'rateLimited',
        'providerUnavailable',
        'providerTimeout',
        'trustDenied',
        'redirectDenied',
        'keyUnavailable',
        'transportUnavailable',
        'cancelled',
      });
      return const NativeProviderRefresh._('unavailable');
    } catch (_) {
      return const NativeProviderRefresh._('unknown');
    }
  }
}
