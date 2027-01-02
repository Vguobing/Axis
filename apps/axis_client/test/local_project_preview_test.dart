import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:axis_client/axis_api.dart';
import 'package:axis_client/axis_theme.dart';
import 'package:axis_client/workbench.dart';
import 'package:axis_client/workspace_layout.dart';
import 'package:axis_client/mutation_recovery.dart';
import 'package:axis_client/local_project_preview_flow.dart';
import 'package:axis_client/main.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'outbox_integration_test.dart' show DurableFake, MemoryStore;

const project = '12345678-1234-4123-8123-123456789012';
const session = 'abcdefab-abcd-4abc-8abc-abcdefabcdef';
const handle = '34567890-1234-4123-8123-123456789012';
const qa = String.fromEnvironment('AXIS_LOCAL_PREVIEW_UI_QA');
final entry = find.byKey(const ValueKey('axis-local-project-preview'));

class PreviewFake extends DurableFake {
  PreviewFake({bool realProject = true}) : super(MemoryStore()) {
    if (realProject) {
      projs[0] = {'id': project, 'name': '合成产品工程'};
      sessions[0] = {
        ...sessions[0],
        'id': session,
        'projectId': project,
        'title': '合成会话',
      };
      chosen = session;
    }
  }
  String instance = 'b' * 64;
  bool proof = true;
  int reads = 0;
  @override
  ({String runtimeId, String instanceId, String journalId, int port})?
  get localProjectPreviewIdentity => proof
      ? (
          runtimeId: '1' * 64,
          instanceId: instance,
          journalId: journal,
          port: 8788,
        )
      : null;
  @override
  Future<Json> stateFor(String? id) async {
    reads++;
    return super.stateFor(id);
  }
}

Future<Object?> platformVerify(
  TestDefaultBinaryMessenger messenger,
  Object? args,
) async {
  final response = Completer<ByteData?>();
  await messenger.handlePlatformMessage(
    NativeLocalProjectPreview.channel.name,
    const StandardMethodCodec().encodeMethodCall(
      MethodCall('verifyCurrent', args),
    ),
    response.complete,
  );
  final data = await response.future;
  return data == null ? null : const StandardMethodCodec().decodeEnvelope(data);
}

Future<void> open(
  WidgetTester tester,
  PreviewFake fake, {
  Size size = const Size(1250, 850),
  GlobalKey? root,
  bool managed = true,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    RepaintBoundary(
      key: root,
      child: AxisApp(
        integratedMacChrome: true,
        apiFactory: (_) => fake,
        outboxStore: fake.store,
        autoLaunchLocalHost: false,
        useNativeCredential: false,
        requireManagedHostProof: managed,
      ),
    ),
  );
  await tester.enterText(find.byType(TextField).at(1), 'synthetic-token');
  await tester.ensureVisible(find.widgetWithText(FilledButton, '连接'));
  await tester.tap(find.widgetWithText(FilledButton, '连接'));
  await tester.pumpAndSettle();
}

Future<void> shot(WidgetTester tester, GlobalKey key, String name) async {
  if (qa.isEmpty) return;
  await tester.runAsync(() async {
    final boundary =
        key.currentContext!.findRenderObject() as RenderRepaintBoundary;
    final image = await boundary.toImage();
    final png = await image.toByteData(format: ui.ImageByteFormat.png);
    await Directory(qa).create(recursive: true);
    await File('$qa/$name.png').writeAsBytes(png!.buffer.asUint8List());
    image.dispose();
  });
}

class _LayoutStore implements WorkspaceLayoutStore {
  @override
  Future<WorkspaceLayout?> load() async => WorkspaceLayout();
  @override
  Future<void> save(WorkspaceLayout layout) async {}
}

void main() {
  final channel = NativeLocalProjectPreview.channel;
  late TestDefaultBinaryMessenger messenger;
  setUp(() {
    messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  });

  testWidgets(
    'actual ordinary Mac UI enters native preview only on request, each opaque callback freshly verifies',
    (tester) async {
      final fake = PreviewFake(), root = GlobalKey();
      final calls = <MethodCall>[];
      final callbackResults = <Object?>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        switch (call.method) {
          case 'availability':
            return {'available': true};
          case 'choose':
            return {'handle': handle};
          case 'show':
            callbackResults.add(
              await platformVerify(messenger, {'handle': handle}),
            );
            callbackResults.add(
              await platformVerify(messenger, {'handle': 'other'}),
            );
            callbackResults.add(
              await platformVerify(messenger, {
                'handle': handle,
                'path': 'synthetic',
              }),
            );
            callbackResults.add(
              await platformVerify(messenger, {'handle': handle}),
            );
            return {'state': 'closed'};
          case 'cancelAll':
            return null;
        }
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      await open(tester, fake, root: root);
      expect(entry.hitTestable(), findsOneWidget);
      expect(calls.map((c) => c.method), ['availability']);
      final reads = fake.reads;
      await tester.tap(entry);
      await tester.pumpAndSettle();
      expect(calls.map((c) => c.method), [
        'availability',
        'choose',
        'show',
        'cancelAll',
      ]);
      expect(calls[1].arguments, {'english': false});
      expect(calls[2].arguments, {'handle': handle});
      expect(callbackResults, [true, false, false, true]);
      expect(fake.reads, greaterThanOrEqualTo(reads + 4));
      await tester.pumpWidget(const SizedBox());
    },
    skip: !Platform.isMacOS,
  );

  testWidgets('scope change during chooser never reaches native show', (
    tester,
  ) async {
    final fake = PreviewFake();
    final calls = <String>[];
    final chooser = Completer<Map<String, String>>();
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      if (call.method == 'availability') return {'available': true};
      if (call.method == 'choose') return chooser.future;
      if (call.method == 'cancelAll') return null;
      throw StateError('unexpected show');
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await open(tester, fake, size: const Size(760, 690));
    expect(entry.hitTestable(), findsOneWidget);
    await tester.tap(entry);
    await tester.pump();
    expect(calls, contains('choose'));
    fake.instance = 'c' * 64;
    chooser.complete({'handle': handle});
    await tester.pumpAndSettle();
    expect(calls, isNot(contains('show')));
    expect(calls, contains('cancelAll'));
    await tester.pumpWidget(const SizedBox());
  }, skip: !Platform.isMacOS);

  testWidgets(
    'native file callback loses current authority immediately on a host instance change',
    (tester) async {
      final fake = PreviewFake();
      final checks = <Object?>[];
      final calls = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        switch (call.method) {
          case 'availability':
            return {'available': true};
          case 'choose':
            return {'handle': handle};
          case 'show':
            checks.add(await platformVerify(messenger, {'handle': handle}));
            fake.instance = 'd' * 64;
            checks.add(await platformVerify(messenger, {'handle': handle}));
            return {'state': 'changed'};
          case 'cancelAll':
            return null;
        }
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      await open(tester, fake);
      await tester.tap(entry);
      await tester.pumpAndSettle();
      expect(checks, [true, false]);
      expect(calls, contains('cancelAll'));
      await tester.pumpWidget(const SizedBox());
    },
    skip: !Platform.isMacOS,
  );

  for (final mode in [
    'legacy',
    'no-proof',
    'native-unavailable',
    'unmanaged',
  ]) {
    testWidgets('no preview entry when $mode', (tester) async {
      final fake = PreviewFake(realProject: mode != 'legacy')
        ..proof = mode != 'no-proof';
      final calls = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        return call.method == 'availability' ? {'available': false} : null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      await open(tester, fake, managed: mode != 'unmanaged');
      expect(entry, findsNothing);
      expect(calls, mode == 'native-unavailable' ? ['availability'] : []);
      await tester.pumpWidget(const SizedBox());
    }, skip: !Platform.isMacOS);
  }

  for (final (size, brightness, english) in [
    (const Size(1250, 850), Brightness.dark, false),
    (const Size(720, 690), Brightness.light, true),
  ]) {
    testWidgets('admitted workbench visual and keyboard ${brightness.name}', (
      tester,
    ) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final key = GlobalKey();
      var theme = AxisTheme.create(brightness);
      if (qa.isNotEmpty) {
        await tester.runAsync(() async {
          final font = File('/System/Library/Fonts/STHeiti Medium.ttc');
          if (await font.exists()) {
            await (FontLoader(
              'AxisPreviewQA',
            )..addFont(font.readAsBytes().then(ByteData.sublistView))).load();
            theme = theme.copyWith(
              textTheme: theme.textTheme.apply(fontFamily: 'AxisPreviewQA'),
            );
          }
          final icons = File(
            'build/macos/Build/Products/Debug/Axis.app/Contents/Frameworks/App.framework/Versions/A/Resources/flutter_assets/fonts/MaterialIcons-Regular.otf',
          );
          if (await icons.exists()) {
            await (FontLoader(
              'MaterialIcons',
            )..addFont(icons.readAsBytes().then(ByteData.sublistView))).load();
          }
        });
      }
      var opened = 0;
      final fake = PreviewFake();
      final snapshot = await fake.stateFor(null);
      await tester.pumpWidget(
        RepaintBoundary(
          key: key,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: theme,
            home: Scaffold(
              body: AxisWorkbench(
                integratedMacChrome: true,
                data: snapshot['workbench'],
                english: english,
                fresh: true,
                busy: false,
                admin: true,
                deviceName: 'Synthetic',
                host: 'Local fixture',
                sequence: 1,
                notice: '',
                layoutStore: _LayoutStore(),
                onSelect: (_) {},
                onCreateProject: (_, _) async =>
                    const MutationOutcome.unknown(),
                onCreateSession: (_, _, _) async =>
                    const MutationOutcome.unknown(),
                onSend: (_, _, _) async => const MutationOutcome.unknown(),
                onRequestApproval: (_, _) async =>
                    const MutationOutcome.unknown(),
                onRefresh: () {},
                onDeveloper: () {},
                onPreferences: () {},
                onLocalProjectPreview: () => opened++,
                approvalTile: (_) => const SizedBox(),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(entry.hitTestable(), findsOneWidget);
      expect(
        find.byTooltip(
          english
              ? 'Local file preview (read-only, this visit, no project binding)'
              : '本机文件预览（只读，仅本次，不绑定项目）',
        ),
        findsOneWidget,
      );
      await shot(
        tester,
        key,
        '${size.width.toInt()}-${brightness.name}-${english ? 'en' : 'zh'}-admitted-fixture',
      );
      bool focused() {
        var found = false;
        FocusManager.instance.primaryFocus?.context?.visitAncestorElements((
          element,
        ) {
          if (element.widget.key ==
              const ValueKey('axis-local-project-preview')) {
            found = true;
            return false;
          }
          return true;
        });
        return found;
      }

      for (var i = 0; i < 60 && !focused(); i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pumpAndSettle();
      }
      expect(focused(), isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(opened, 1);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets(
    'competing preview requests cannot open or cancel the active native sheet',
    (tester) async {
      final calls = <String>[];
      final shown = Completer<Map<String, String>>();
      var chooses = 0;
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        switch (call.method) {
          case 'choose':
            chooses++;
            if (chooses == 1) return {'handle': handle};
            if (chooses == 2 && !shown.isCompleted) {
              throw PlatformException(code: 'unavailable');
            }
            return null;
          case 'show':
            return shown.future;
          case 'cancelAll':
            return null;
        }
        throw StateError('unexpected call');
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      Future<LocalProjectPreviewOutcome> act() =>
          const NativeLocalProjectPreview().open(
            english: false,
            isCurrent: () => true,
            verifyCurrent: () async => true,
          );
      final first = act();
      await tester.pump();
      expect(calls, ['choose', 'show']);
      final second = await act();
      expect(second, LocalProjectPreviewOutcome.failed);
      final overlapCalls = List<String>.of(calls);
      final proof = await platformVerify(messenger, {'handle': handle});
      shown.complete({'state': 'closed'});
      expect(await first, LocalProjectPreviewOutcome.closed);
      expect(overlapCalls, ['choose', 'show']);
      expect(proof, isTrue);
      expect(calls, ['choose', 'show', 'cancelAll']);
      expect(await act(), LocalProjectPreviewOutcome.cancelled);
      expect(calls, ['choose', 'show', 'cancelAll', 'choose', 'cancelAll']);
    },
  );

  testWidgets('preview ownership persists until native cancellation settles', (
    tester,
  ) async {
    final calls = <String>[];
    final cancellation = Completer<void>();
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      switch (call.method) {
        case 'choose':
          return null;
        case 'cancelAll':
          await cancellation.future;
          return null;
      }
      throw StateError('unexpected call');
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    Future<LocalProjectPreviewOutcome> act() =>
        const NativeLocalProjectPreview().open(
          english: false,
          isCurrent: () => true,
          verifyCurrent: () async => true,
        );
    final first = act();
    await tester.pump();
    expect(calls, ['choose', 'cancelAll']);
    expect(await act(), LocalProjectPreviewOutcome.failed);
    expect(calls, ['choose', 'cancelAll']);
    cancellation.complete();
    expect(await first, LocalProjectPreviewOutcome.cancelled);
    expect(await act(), LocalProjectPreviewOutcome.cancelled);
    expect(calls, ['choose', 'cancelAll', 'choose', 'cancelAll']);
  });

  testWidgets(
    'unknown native cancellation blocks re-entry until explicit acknowledged revoke',
    (tester) async {
      final calls = <String>[];
      var cancels = 0;
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        switch (call.method) {
          case 'choose':
            return {'handle': handle};
          case 'show':
            throw PlatformException(code: 'unavailable');
          case 'cancelAll':
            cancels++;
            if (cancels == 1) throw PlatformException(code: 'unavailable');
            if (cancels == 2) return {'state': 'unknown'};
            return null;
        }
        throw StateError('unexpected call');
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      const native = NativeLocalProjectPreview();
      Future<LocalProjectPreviewOutcome> act() => native.open(
        english: false,
        isCurrent: () => true,
        verifyCurrent: () async => true,
      );
      expect(await act(), LocalProjectPreviewOutcome.failed);
      expect(calls, ['choose', 'show', 'cancelAll']);
      expect(await act(), LocalProjectPreviewOutcome.failed);
      expect(calls, ['choose', 'show', 'cancelAll']);
      await native.cancelAll(); // malformed reply cannot clear the barrier
      expect(await act(), LocalProjectPreviewOutcome.failed);
      expect(calls, ['choose', 'show', 'cancelAll', 'cancelAll']);
      await native.cancelAll(); // actual nil acknowledgment permits next visit
      expect(await act(), LocalProjectPreviewOutcome.failed);
      expect(calls, [
        'choose',
        'show',
        'cancelAll',
        'cancelAll',
        'cancelAll',
        'choose',
        'show',
        'cancelAll',
      ]);
    },
  );

  testWidgets(
    'late cancellation from an active open cannot clear its unknown cleanup',
    (tester) async {
      final calls = <String>[];
      final shown = Completer<Map<String, String>>();
      final activeCancel = Completer<void>();
      var chooses = 0, cancels = 0;
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        switch (call.method) {
          case 'choose':
            return ++chooses == 1 ? {'handle': handle} : null;
          case 'show':
            return shown.future;
          case 'cancelAll':
            cancels++;
            if (cancels == 1) await activeCancel.future;
            if (cancels == 2) throw PlatformException(code: 'unavailable');
            return null;
        }
        throw StateError('unexpected call');
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      const native = NativeLocalProjectPreview();
      Future<LocalProjectPreviewOutcome> act() => native.open(
        english: false,
        isCurrent: () => true,
        verifyCurrent: () async => true,
      );
      final first = act();
      await tester.pump();
      final earlier = native.cancelAll();
      await tester.pump();
      expect(calls, ['choose', 'show', 'cancelAll']);
      expect(await act(), LocalProjectPreviewOutcome.failed);
      expect(calls, ['choose', 'show', 'cancelAll']);
      shown.complete({'state': 'closed'});
      // A reported closed sheet is not a confirmed cleanup if the revoke
      // itself is unobservable. Do not label this visit "closed".
      expect(await first, LocalProjectPreviewOutcome.failed);
      expect(await act(), LocalProjectPreviewOutcome.failed);
      expect(calls, ['choose', 'show', 'cancelAll', 'cancelAll']);
      activeCancel.complete(); // Earlier cancellation must not unlock.
      await earlier;
      expect(await act(), LocalProjectPreviewOutcome.failed);
      expect(calls, ['choose', 'show', 'cancelAll', 'cancelAll']);
      await native.cancelAll(); // Newly issued outside the open.
      expect(await act(), LocalProjectPreviewOutcome.cancelled);
      expect(calls, [
        'choose',
        'show',
        'cancelAll',
        'cancelAll',
        'cancelAll',
        'choose',
        'cancelAll',
      ]);
    },
  );

  testWidgets(
    'native chooser cancel and malformed handle do not open a file sheet',
    (tester) async {
      final calls = <String>[];
      Object? selection;
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        return call.method == 'choose' ? selection : null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      const native = NativeLocalProjectPreview();
      Future<LocalProjectPreviewOutcome> act() => native.open(
        english: false,
        isCurrent: () => true,
        verifyCurrent: () async => true,
      );
      expect(await act(), LocalProjectPreviewOutcome.cancelled);
      selection = {'handle': '../../synthetic', 'path': 'synthetic'};
      expect(await act(), LocalProjectPreviewOutcome.failed);
      expect(calls, ['choose', 'cancelAll', 'choose', 'cancelAll']);
    },
  );
}
