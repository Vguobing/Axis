import 'package:axis_client/build_info.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'actual name/build formatting, unknown and optional sealed provenance',
    () {
      final info = AxisBuildInfo.fromMap({
        'platform': 'macos',
        'version': '0.0.1',
        'build': '1',
        'channel': 'local-development',
      });
      expect(info.displayVersion, 'v0.0.0001');
      expect(info.build, '1');
      expect(info.revision, isNull);
      final invalid = AxisBuildInfo.fromMap({
        'platform': 'ios',
        'version': 'fake',
        'build': 'unknown',
      });
      expect(invalid.displayVersion, isNull);
      expect(invalid.build, isNull);
      expect(
        AxisBuildInfo.fromMap({'version': '0.0.2', 'revision': 'a' * 40})
            .revision,
        'a' * 40,
      );
    },
  );
  test(
    'typed verified presentation accepts bounded notes and safe states only',
    () {
      final map = <String, dynamic>{
        'state': 'newer',
        'version': 'v0.0.0002',
        'build': '2',
        'minOS': '14.0',
        'notesZh': '修复问题',
        'notesEn': 'Fix bugs',
      };
      for (final state in ['newer', 'current', 'unsupported']) {
        final r = AxisUpdateCheck.fromMap({...map, 'state': state});
        expect(r.state.name, state);
        expect(r.notesZh, '修复问题');
      }
      for (final change in [
        {'url': 'https://evil.invalid'},
        {'notesEn': 'x' * 4001},
        {'notesZh': 'bad\u202e'},
        {'minOS': 'not a version'},
        {'state': 'latest'},
        {'build': '3'},
        {'notesEn': 'hidden\u061c'},
        {'notesZh': 'hidden\ufeff'},
      ]) {
        expect(
          AxisUpdateCheck.fromMap({...map, ...change}).state,
          AxisUpdateState.unknown,
        );
      }
      expect(
        AxisUpdateCheck.fromMap({'state': 'unconfigured'}).state,
        AxisUpdateState.unconfigured,
      );
    },
  );
  test(
    'explicit manual check only; unavailable means unknown not latest',
    () async {
      const channel = MethodChannel('axis/build-info');
      final store = NativeBuildInfo(channel: channel);
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final calls = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        expect(call.arguments, isNull);
        return call.method == 'get'
            ? {
                'platform': 'macos',
                'version': '0.0.1',
                'build': '1',
                'channel': 'local-development',
              }
            : {'state': 'unconfigured'};
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      expect((await store.load()).displayVersion, 'v0.0.0001');
      expect(calls, ['get']);
      expect(await store.unconfigured(), isTrue);
      expect(calls, ['get', 'checkUpdate']);
      messenger.setMockMethodCallHandler(
        channel,
        (_) async => {'state': 'latest'},
      );
      expect(await store.unconfigured(), isFalse);
    },
  );
}
