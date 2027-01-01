import 'package:axis_client/native_local_provider_api.dart';
import 'package:axis_client/native_provider_availability_presentation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('axis/native-local-provider-v1');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final calls = <String>[];
  late Object? response;
  setUp(() {
    calls.clear();
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      return response;
    });
  });
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));
  Map<String, Object> envelope(
    Map<String, Object?> value, {
    Map<String, String>? scope,
  }) => {
    'version': 1,
    'source': 'mac-local-provider-registry-v1',
    'value': value,
    'scope': ?scope,
  };
  test(
    'every native closed reason remains unavailable and shows no key entry',
    () async {
      for (final reason in [
        'featureDisabled',
        'wrongBundle',
        'unsigned',
        'debugOrWeakRuntime',
        'signatureUnavailable',
        'entitlementMismatch',
        'profileMissing',
        'profileUnverified',
        'closed',
        'unknown',
      ]) {
        response = envelope({'state': 'unavailable', 'reason': reason});
        final info = await NativeLocalProviderApi(channel).availability();
        final zh = NativeProviderAvailabilityPresentation.from(info);
        final en = NativeProviderAvailabilityPresentation.from(
          info,
          english: true,
        );
        expect(zh.canRequestNativeSetup, false, reason: reason);
        expect(en.canRequestNativeSetup, false, reason: reason);
        expect(zh.title, isNotEmpty);
        expect(en.detail, isNotEmpty);
      }
      expect(calls, List.filled(10, 'availability'));
    },
  );
  test(
    'verified native ready is setup only, not confirmed account or balance',
    () async {
      response = envelope(
        {'state': 'ready'},
        scope: {
          'kind': 'mac-local-provider-registry-v1',
          'installationId': 'a' * 64,
          'registryId': 'b' * 64,
        },
      );
      final info = await NativeLocalProviderApi(channel).availability();
      final presentation = NativeProviderAvailabilityPresentation.from(info);
      expect(presentation.canRequestNativeSetup, true);
      expect(presentation.detail, contains('尚未确认账户或余额'));
      expect(presentation.detail, isNot(contains('a' * 64)));
      expect(calls, ['availability']);
    },
  );
  test('malformed ready response cannot expose setup', () async {
    response = envelope({'state': 'ready'});
    final info = await NativeLocalProviderApi(channel).availability();
    expect(
      NativeProviderAvailabilityPresentation.from(info).canRequestNativeSetup,
      false,
    );
    expect(calls, ['availability']);
  });
}
