// Synthetic visual QA. Optional PNG export uses only fixture data into an
// explicitly supplied temp directory; never captures real app/credentials.
import 'dart:io';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:axis_client/axis_theme.dart';
import 'package:axis_client/remote_axis_home.dart';
import 'package:axis_client/remote_credentials.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'remote_session_test.dart' as fixture;

final class _VisualCredentials implements RemoteCredentialsStore {
  int loads = 0;
  @override
  Future<RemoteCredentialRecord?> load() async {
    loads++;
    return null;
  }

  @override
  Future<void> save(RemoteCredentialRecord record) async =>
      throw StateError('No real save');
  @override
  Future<void> forget({required bool confirm}) async =>
      throw StateError('No real forget');
}

final _captureKey = GlobalKey();
final _output = Platform.environment['AXIS_QA_PHONE_JOURNEY_DIR'];
bool _fontLoaded = false;
Future<void> _loadQaFont(WidgetTester tester) async {
  if (_output == null || _fontLoaded) return;
  await tester.runAsync(() async {
    final file = File('/System/Library/Fonts/STHeiti Medium.ttc');
    if (await file.exists()) {
      final font = FontLoader('AxisVisualQA')
        ..addFont(file.readAsBytes().then((x) => ByteData.sublistView(x)));
      await font.load();
      _fontLoaded = true;
    }
    final icons = File(
      'build/macos/Build/Products/Debug/Axis.app/Contents/Frameworks/App.framework/Versions/A/Resources/flutter_assets/fonts/MaterialIcons-Regular.otf',
    );
    if (await icons.exists()) {
      final font = FontLoader('MaterialIcons')
        ..addFont(icons.readAsBytes().then(ByteData.sublistView));
      await font.load();
    }
  });
}

ThemeData _theme(Brightness b) {
  final theme = AxisTheme.create(b);
  return _fontLoaded
      ? theme.copyWith(
          textTheme: theme.textTheme.apply(fontFamily: 'AxisVisualQA'),
          primaryTextTheme: theme.primaryTextTheme.apply(
            fontFamily: 'AxisVisualQA',
          ),
        )
      : theme;
}

Future<void> _capture(WidgetTester tester, String name) async {
  if (_output == null) return;
  await tester.runAsync(() async {
    final boundary =
        _captureKey.currentContext!.findRenderObject()!
            as RenderRepaintBoundary;
    final image = await boundary.toImage(pixelRatio: 1);
    try {
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      final directory = Directory(_output!);
      await directory.create(recursive: true);
      await File('${directory.path}/$name.png')
          .writeAsBytes(data!.buffer.asUint8List());
    } finally {
      image.dispose();
    }
  });
}

void _size(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final english in [false, true]) {
    testWidgets(
      'synthetic phone reconnect and explicit pairing journey, english=$english',
      (tester) async {
        _size(tester, english ? const Size(320, 680) : const Size(390, 844));
        await _loadQaFont(tester);
        final credentials = _VisualCredentials();
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        const model = MethodChannel('axis/remote-credentials');
        const camera = MethodChannel('axis/remote-qr-scan');
        var scans = 0, sessions = 0;
        messenger.setMockMethodCallHandler(model, (call) async {
          expect(call.method, 'modelLabel');
          return 'iPhone 15 Pro Max';
        });
        messenger.setMockMethodCallHandler(camera, (call) async {
          expect(call.method, 'scan');
          scans++;
          return jsonEncode(fixture.invitation.toJson());
        });
        addTearDown(() {
          messenger.setMockMethodCallHandler(model, null);
          messenger.setMockMethodCallHandler(camera, null);
        });
        await tester.pumpWidget(
          RepaintBoundary(
            key: _captureKey,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: _theme(english ? Brightness.light : Brightness.dark),
              home: RemoteAxisHome(
                english: english,
                credentialStore: credentials,
                now: () => fixture.clock,
                pollInterval: Duration.zero,
                sessionFactory: (_) {
                  sessions++;
                  throw StateError('No real sessions');
                },
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        if (_output != null) {
          await tester.runAsync(() async {
            await precacheImage(
              const AssetImage('assets/axis_mark.png'),
              tester.element(find.byType(RemoteAxisHome)),
            );
          });
          await tester.pumpAndSettle();
        }
        final prefix = english ? 'phone-320-en-light' : 'phone-390-zh-dark';
        Finder at(String key) => find.byKey(ValueKey(key));
        Future<void> tap(String key) async {
          await tester.ensureVisible(at(key));
          await tester.tap(at(key));
          await tester.pumpAndSettle();
        }

        expect(credentials.loads, 0);
        expect(scans, 0);
        expect(at('remote-scan-qr'), findsNothing);
        expect(at('remote-restore-saved').hitTestable(), findsOneWidget);
        await _capture(tester, '$prefix-restore');
        await tap('remote-restore-saved');
        expect(credentials.loads, 1);
        expect(at('remote-connection-notice').hitTestable(), findsOneWidget);
        await _capture(tester, '$prefix-no-saved');
        await tap('remote-journey-new');
        expect(at('remote-invitation'), findsNothing);
        expect(at('remote-pair'), findsNothing);
        // Navigation retains prior feedback, does not read or initiate a scan.
        expect(credentials.loads, 1);
        expect(scans + sessions, 0);
        await _capture(tester, '$prefix-first');
        await tap('remote-scan-qr');
        expect(scans, 1);
        expect(sessions, 0);
        expect(at('remote-scanned-endpoint'), findsOneWidget);
        expect(at('remote-invitation'), findsNothing);
        expect(
          tester.widget<TextField>(at('remote-device-name')).controller!.text,
          'iPhone 15 Pro Max',
        );
        expect(
          tester.widget<CheckboxListTile>(at('remote-remember')).value,
          false,
        );
        await _capture(tester, '$prefix-scanned');
        if (at('remote-pair').evaluate().isEmpty) {
          await tester.scrollUntilVisible(
            at('remote-pair'),
            150,
            scrollable: find.byType(Scrollable).first,
          );
        }
        await tester.ensureVisible(at('remote-pair'));
        await tester.pumpAndSettle();
        expect(at('remote-pair').hitTestable(), findsOneWidget);
        await _capture(tester, '$prefix-confirm');
        await tap('remote-manual-invitation');
        expect(
          tester.widget<TextField>(at('remote-invitation')).obscureText,
          true,
        );
        await tester.ensureVisible(at('remote-invitation'));
        await tester.pumpAndSettle();
        await _capture(tester, '$prefix-manual');
        expect(scans, 1);
        expect(sessions, 0);
        expect(credentials.loads, 1);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      },
    );
  }
}
