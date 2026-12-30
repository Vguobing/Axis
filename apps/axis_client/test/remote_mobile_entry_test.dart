import 'package:axis_client/main.dart';
import 'package:axis_client/remote_axis_home.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'production mobile entry reads only the non-secret model label; never connects or reads stored credentials',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final calls = <String>[];
      const names = [
        'axis/local-host',
        'axis/remote-transport',
        'axis/remote-credentials',
        'axis/remote-outbox',
        'axis/credential',
      ];
      for (final name in names) {
        final channel = MethodChannel(name);
        messenger.setMockMethodCallHandler(channel, (call) async {
          calls.add('$name/${call.method}');
          if (name == 'axis/remote-credentials' &&
              call.method == 'modelLabel') {
            expect(call.arguments, isNull);
            return 'iPhone 15 Pro Max';
          }
          return null;
        });
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      }
      await tester.pumpWidget(
        const AxisApp(
          remoteMobile: true,
          autoLaunchLocalHost: true,
          useNativeCredential: true,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(RemoteAxisHome), findsOneWidget);
      expect(find.byType(AxisHome), findsNothing);
      expect(
        calls,
        ['axis/remote-credentials/modelLabel'],
        reason: 'only display model; no auto launch, pair, saved credential load, or outbox access',
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      expect(calls, ['axis/remote-credentials/modelLabel']);
    },
  );
}
