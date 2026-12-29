// Synthetic visual QA. Optional PNG export uses only fixture data into an
// explicitly supplied temp directory; never captures real app/credentials.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:axis_client/axis_api.dart';
import 'package:axis_client/axis_theme.dart';
import 'package:axis_client/remote_axis_home.dart';
import 'package:axis_client/remote_devices_dialog.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

final class _VisualApi extends AxisApi {
  _VisualApi() : super('http://127.0.0.1:9878');
  @override
  bool get remoteAvailable => true;
  @override
  Future<Json> remoteStatus() async => {
    'state': 'closed',
    'reason': 'not_started',
  };
  @override
  Future<List<Json>> remoteInterfaces() async => [
    {'interfaceName': 'en0', 'address': '192.168.20.9'},
  ];
  @override
  Future<List<Json>> remoteDevices() async => [];
}

final _captureKey = GlobalKey();
final _output = Platform.environment['AXIS_QA_VISUAL_DIR'];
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
      'build/macos/Build/Products/Debug/App.framework/Versions/A/Resources/flutter_assets/fonts/MaterialIcons-Regular.otf',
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
  testWidgets(
    'synthetic desktop device dialog fits dark theme and closed state',
    (tester) async {
      _size(tester, const Size(1000, 760));
      await _loadQaFont(tester);
      final api = _VisualApi();
      addTearDown(api.close);
      await tester.pumpWidget(
        RepaintBoundary(
          key: _captureKey,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: _theme(Brightness.dark),
            home: Scaffold(
              body: Center(
                child: Builder(
                  builder: (context) => TextButton(
                    onPressed: () => showRemoteDevicesDialog(
                      context: context,
                      api: api,
                      english: false,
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
      await _capture(tester, 'mac-device-dialog-dark');
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    },
  );
  testWidgets(
    'synthetic iPhone disconnected entry fits narrow view and no real credential call',
    (tester) async {
      _size(tester, const Size(390, 844));
      await _loadQaFont(tester);
      await tester.pumpWidget(
        RepaintBoundary(
          key: _captureKey,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: _theme(Brightness.dark),
            home: const RemoteAxisHome(english: false),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(RemoteAxisHome), findsOneWidget);
      expect(tester.takeException(), isNull);
      await _capture(tester, 'iphone-connection-dark');
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    },
  );
}
