import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:axis_client/native_local_provider_api.dart';

const channel = MethodChannel('axis/native-local-provider-v1');
const source = 'mac-local-provider-registry-v1';
final scope = {
  'kind': source,
  'installationId': 'a' * 64,
  'registryId': 'b' * 64,
};
const id = '12345678-1234-4123-8123-123456789abc';
const account = 'account-12345678-1234-4123-8123-123456789abd';
const attempt = '12345678-1234-4123-8123-123456789abe';
const now = 2000000000000;
Map<String, Object> envelope(
  Map<String, Object?> value, {
  Map<String, String>? proof,
}) => {'source': source, 'version': 1, 'value': value, 'scope': ?proof};
Map<String, Object?> balance() => {
  'source': 'deepseek_user_balance',
  'meter': 'api_prepaid_balance',
  'accountRef': account,
  'credentialEpoch': 1,
  'observedAt': now,
  'apiAvailable': true,
  'status': 'observed',
  'balances': [
    {
      'currency': 'CNY',
      'totalBalance': '0.000000000000000001',
      'grantedBalance': '0',
      'toppedUpBalance': '0.000000000000000001',
    },
  ],
};
Map<String, Object?> row() => {
  'provider': 'deepseek',
  'accountRef': account,
  'state': 'enabled',
  'credentialEpoch': 1,
  'createdAt': now - 1,
  'updatedAt': now,
  'authorization': 'configured_not_verified',
  'providerIdentity': 'unknown',
  'plan': 'unknown',
  'balance': balance(),
};
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final calls = <MethodCall>[];
  late NativeLocalProviderApi api;
  void fixture(Object? Function(MethodCall) handler) {
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return handler(call);
    });
  }

  setUp(() {
    calls.clear();
    api = NativeLocalProviderApi(channel);
  });
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));
  test('default unavailable is distinct from ready, no latent calls', () async {
    fixture(
      (c) => envelope({'state': 'unavailable', 'reason': 'profileUnverified'}),
    );
    final a = await api.availability();
    expect(a.ready, false);
    expect(a.reason, 'profileUnverified');
    expect(calls.map((c) => c.method), ['availability']);
  });
  test('ready scope is freshly rechecked before explicit list; changed scope prevents action', () async {
    var changed = false;
    fixture(
      (c) => c.method == 'availability'
          ? envelope({
              'state': 'ready',
            }, proof: changed ? {...scope, 'registryId': 'c' * 64} : scope)
          : envelope({
              'accounts': [row()],
            }, proof: scope),
    );
    final s = (await api.availability()).scope!;
    final rows = await api.list(s);
    expect(
      rows!.single.balance!.balances.single.totalBalance,
      '0.000000000000000001',
    );
    expect(calls.last.arguments, {'scope': scope});
    changed = true;
    expect(await api.list(s), null);
    expect(calls.map((c) => c.method), [
      'availability',
      'availability',
      'list',
      'availability',
    ]);
  });
  test(
    'untrusted response fields, foreign epoch and currency fail closed',
    () async {
      var bad = row()..['credentialRef'] = 'not-a-public-field';
      fixture(
        (c) => c.method == 'availability'
            ? envelope({'state': 'ready'}, proof: scope)
            : envelope({
                'accounts': [bad],
              }, proof: scope),
      );
      final s = (await api.availability()).scope!;
      expect(await api.list(s), null);
      bad = row()..['balance'] = {...balance(), 'credentialEpoch': 2};
      expect(await api.list(s), null);
      bad = row()
        ..['balance'] = {
          ...balance(),
          'balances': [
            {
              'currency': 'CNY',
              'totalBalance': 1,
              'grantedBalance': '0',
              'toppedUpBalance': '1',
            },
          ],
        };
      expect(await api.list(s), null);
    },
  );
  test('explicit intent sends only exact metadata; malformed or lost receipt remains unknown, lookup does not retry', () async {
    final intent = NativeProviderIntent(
      action: NativeProviderAction.begin,
      intentId: id,
    );
    var lost = true;
    final receipt = {
      'kind': 'attempt',
      'accountRef': account,
      'credentialEpoch': 1,
      'state': 'pending',
      'createdAt': now,
      'attemptId': attempt,
      'mode': 'add',
      'expiresAt': now + 300000,
    };
    fixture((c) {
      if (c.method == 'availability') {
        return envelope({'state': 'ready'}, proof: scope);
      }
      if (c.method == 'begin' && lost) {
        throw PlatformException(code: 'transport');
      }
      return envelope({
        'disposition': 'confirmed',
        'historical': true,
        'committedAt': now,
        'receipt': receipt,
      }, proof: scope);
    });
    final s = (await api.availability()).scope!;
    expect(
      (await api.submit(s, intent)).disposition,
      NativeProviderDisposition.unknown,
    );
    expect(calls.last.arguments, {
      'scope': scope,
      'intent': {'action': 'begin', 'intentId': id, 'provider': 'deepseek'},
    });
    lost = false;
    expect((await api.lookup(s, intent)).receipt!.attemptId, attempt);
    expect(calls.where((c) => c.method == 'begin').length, 1);
    receipt['credentialEpoch'] = 2;
    expect(
      (await api.lookup(s, intent)).disposition,
      NativeProviderDisposition.unknown,
    );
    expect(
      () => NativeProviderIntent(
        action: NativeProviderAction.bind,
        intentId: id,
        accountRef: account,
        credentialEpoch: 1,
      ),
      throwsFormatException,
    );
  });
  test('unavailable after ready blocks mutation, explicit refresh only, pending rejects unknown fields', () async {
    var available = true;
    fixture((c) {
      if (c.method == 'availability') {
        return available
            ? envelope({'state': 'ready'}, proof: scope)
            : envelope({'state': 'unavailable', 'reason': 'unsigned'});
      }
      if (c.method == 'pending') {
        return envelope({
          'intents': [
            {
              'action': 'begin',
              'intentId': id,
              'provider': 'deepseek',
              'key': 'forbidden',
            },
          ],
        }, proof: scope);
      }
      return envelope(balance(), proof: scope);
    });
    final s = (await api.availability()).scope!;
    expect(await api.pending(s), null);
    expect(calls.any((c) => c.method == 'refresh'), false);
    expect(
      (await api.refresh(
        s,
        accountRef: account,
        credentialEpoch: 1,
        intentId: id,
      )).status,
      'observed',
    );
    expect(calls.last.arguments, {
      'scope': scope,
      'accountRef': account,
      'credentialEpoch': 1,
      'intentId': id,
    });
    available = false;
    expect(
      (await api.submit(
        s,
        NativeProviderIntent(action: NativeProviderAction.begin, intentId: id),
      )).disposition,
      NativeProviderDisposition.unknown,
    );
    expect(calls.any((c) => c.method == 'begin'), false);
  });
}
