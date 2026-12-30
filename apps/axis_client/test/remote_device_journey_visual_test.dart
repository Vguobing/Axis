// Synthetic visual QA. Optional PNG export uses only fixture data into an
// explicitly supplied temp directory; never captures real app/credentials.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:axis_client/axis_api.dart';
import 'package:axis_client/axis_theme.dart';
import 'package:axis_client/remote_devices_dialog.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

final class _VisualApi extends AxisApi {
  _VisualApi() : super('http://127.0.0.1:9878');
  @override
  bool get remoteAvailable => true;
  bool unavailable = false;
  @override
  Future<Json> remoteStatus() async {
    if (unavailable) throw StateError('Synthetic unavailable');
    return {'state': 'closed', 'reason': 'not_started'};
  }

  @override
  Future<List<Json>> remoteInterfaces() async => [
    {'interfaceName': 'en0', 'address': '192.168.20.9'},
  ];
  @override
  Future<List<Json>> remoteDevices() async => [];
}

final _captureKey = GlobalKey();
final _output = Platform.environment['AXIS_QA_DEVICE_JOURNEY_DIR'];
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
      'synthetic desktop device journey closed and unknown, english=$english',
      (tester) async {
        _size(tester, english ? const Size(320, 620) : const Size(1000, 760));
        await _loadQaFont(tester);
        final api = _VisualApi();
        addTearDown(api.close);
        await tester.pumpWidget(
          RepaintBoundary(
            key: _captureKey,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: _theme(english ? Brightness.light : Brightness.dark),
              home: Scaffold(
                body: Center(
                  child: Builder(
                    builder: (context) => TextButton(
                      onPressed: () => showRemoteDevicesDialog(
                        context: context,
                        api: api,
                        english: english,
                      ),
                      child: const Text('打开设备'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('打开设备'));
        await tester.pump();
        await tester.pumpAndSettle();
        expect(find.byType(AxisRemoteDevicesDialog), findsOneWidget);
        expect(tester.takeException(), isNull);
        final prefix = english ? 'mac-320-en-light' : 'mac-wide-zh-dark';
        await _capture(tester, '$prefix-records-closed');
        final newDevice = find.byKey(const ValueKey('remote-choose-new'));
        await tester.ensureVisible(newDevice);
        await tester.tap(newDevice);
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('remote-invite')), findsNothing);
        await _capture(tester, '$prefix-add-closed');
        api.unavailable = true;
        final refresh = find.byKey(const ValueKey('remote-refresh'));
        await tester.ensureVisible(refresh);
        await tester.tap(refresh);
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('remote-invite')), findsNothing);
        expect(find.textContaining('Synthetic unavailable'), findsNothing);
        expect(tester.takeException(), isNull);
        await _capture(tester, '$prefix-add-unknown');
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      },
    );
  }
}
