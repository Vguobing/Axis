import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:axis_client/axis_api.dart';
import 'package:axis_client/axis_theme.dart';
import 'package:axis_client/main.dart';
import 'package:axis_client/mutation_recovery.dart';
import 'package:axis_client/workbench.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

Json message(int seq, [String session = 's1']) => {
  'seq': seq,
  'id': 'msg-$session-$seq',
  'sessionId': session,
  'role': 'user',
  'body': 'Synthetic $session message $seq',
  'createdAt': 1700000000000,
  'actionId': null,
};
List<Json> range(int a, int b, [String session = 's1']) => [
  for (var i = a; i <= b; i++) message(i, session),
];

Json rawPage(String session, List<Json> records, bool more) => {
  'sessionId': session,
  'messages': records,
  'hasMore': more,
  'nextBeforeSeq': more ? records.first['seq'] : null,
};

AxisHistoryPage page(
  String session,
  int before,
  int limit,
  List<Json> records,
  bool more,
) => AxisHistoryPage.parse(
  rawPage(session, records, more),
  session,
  before,
  limit,
);

final _captureKey = GlobalKey();
final _visualDir = Platform.environment['AXIS_HISTORY_QA_DIR'];
Future<void> _capture(WidgetTester tester) async {
  if (_visualDir == null) return;
  await tester.runAsync(() async {
    final boundary =
        _captureKey.currentContext!.findRenderObject()!
            as RenderRepaintBoundary;
    final image = await boundary.toImage(pixelRatio: 1);
    try {
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      final directory = Directory(_visualDir!);
      await directory.create(recursive: true);
      await File('${directory.path}/synthetic-workbench-history.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
    } finally {
      image.dispose();
    }
  });
}

class HistoryFixture {
  HistoryFixture(
    this.load, {
    this.session = 's1',
    this.first = 101,
    this.last = 200,
    this.count = 200,
  });
  LoadOlderHistory? load;
  String session;
  int first, last, count;
  Object scope = Object();
  bool fresh = true;
  final revision = ValueNotifier<int>(0);
  void update() => revision.value++;
  Future<void> mount(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1250, 850);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(revision.dispose);
    ThemeData theme = AxisTheme.create(Brightness.dark);
    if (_visualDir != null) {
      await tester.runAsync(() async {
        final fontFile = File('/System/Library/Fonts/STHeiti Medium.ttc');
        if (await fontFile.exists()) {
          final loader = FontLoader('AxisHistoryQA')
            ..addFont(fontFile.readAsBytes().then(ByteData.sublistView));
          await loader.load();
          theme = theme.copyWith(
            textTheme: theme.textTheme.apply(fontFamily: 'AxisHistoryQA'),
          );
        }
        final icons = File(
          'build/macos/Build/Products/Debug/App.framework/Versions/A/Resources/flutter_assets/fonts/MaterialIcons-Regular.otf',
        );
        if (await icons.exists()) {
          final loader = FontLoader('MaterialIcons')
            ..addFont(icons.readAsBytes().then(ByteData.sublistView));
          await loader.load();
        }
      });
    }
    await tester.pumpWidget(
      RepaintBoundary(
        key: _captureKey,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: theme,
          home: Scaffold(
            body: ValueListenableBuilder<int>(
              valueListenable: revision,
              builder: (_, _, _) => AxisWorkbench(
                data: {
                  'projects': [
                    {'id': 'p1', 'name': 'Synthetic'},
                  ],
                  'sessions': [
                    for (final id in ['s1', 's2'])
                      {
                        'id': id,
                        'projectId': 'p1',
                        'title': id,
                        'messageCount': id == session ? count : 0,
                        'pendingCount': 0,
                      },
                  ],
                  'selectedSessionId': session,
                  'messages': range(first, last, session),
                  'actions': [],
                },
                historyScope: scope,
                onLoadOlder: load,
                english: true,
                fresh: fresh,
                busy: false,
                admin: true,
                deviceName: 'Synthetic QA',
                host: 'Local fixture',
                sequence: revision.value,
                notice: '',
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
                approvalTile: (_) => const SizedBox(),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Finder get loadButton => find.byKey(const ValueKey('load-older-history'));
  Finder row(int seq, [String? session]) =>
      find.byKey(ValueKey('axis-message-msg-${session ?? this.session}-$seq'));
  ScrollController controller(WidgetTester tester) => tester
      .widget<CustomScrollView>(
        find.byKey(PageStorageKey('axis-chat-scroll-$session')),
      )
      .controller!;
}

void main() {
  test('strict history pages reject wrong binding, ordering, duplicates, cursor and bounds', () {
    final good = rawPage('s1', range(8, 9), true);
    final parsed = AxisHistoryPage.parse(good, 's1', 10, 2);
    expect(parsed.messages.map((m) => m['seq']), [8, 9]);
    expect(parsed.nextBeforeSeq, 8);
    expect(() => parsed.messages[0]['id'] = 'tamper', throwsUnsupportedError);
    for (final invalid in <Json>[
      {...good, 'sessionId': 's2'},
      {
        ...good,
        'messages': [message(8, 's2'), message(9)],
      },
      {
        ...good,
        'messages': [message(9), message(8)],
      },
      {
        ...good,
        'messages': [message(8), message(8)],
      },
      {
        ...good,
        'messages': [
          message(8),
          {...message(9), 'id': message(8)['id']},
        ],
      },
      {
        ...good,
        'messages': [message(8), message(10)],
      },
      {...good, 'messages': range(7, 9)},
      {
        ...good,
        'messages': [message(8)],
      },
      {...good, 'nextBeforeSeq': 9},
      {...good, 'hasMore': false},
      {
        ...good,
        'messages': [
          message(8),
          {...message(9), 'createdAt': 1.5},
        ],
      },
      {
        ...good,
        'messages': [
          message(8),
          {...message(9), 'body': 'x' * 2001},
        ],
      },
      {...good, 'unexpected': true},
    ]) {
      expect(
        () => AxisHistoryPage.parse(invalid, 's1', 10, 2),
        throwsFormatException,
      );
    }
    expect(
      AxisHistoryPage.parse(rawPage('s1', [], false), 's1', 1, 50).hasMore,
      false,
    );
  });

  testWidgets(
    'load older preserves viewport and complete contiguous history across new snapshot',
    (tester) async {
      final pending = Completer<AxisHistoryPage>();
      final calls = <int>[];
      final fixture = HistoryFixture((session, before, limit) {
        expect(session, 's1');
        expect(limit, 50);
        calls.add(before);
        return calls.length == 1
            ? pending.future
            : Future.value(page(session, before, limit, range(1, 50), false));
      });
      await fixture.mount(tester);
      final c = fixture.controller(tester);
      c.jumpTo(0);
      await tester.pumpAndSettle();
      final y = tester.getTopLeft(fixture.row(101)).dy;
      await tester.tap(fixture.loadButton);
      await tester.pump();
      expect(calls, [101]);
      // Poll shifts latest-100 while earlier read is still running.
      fixture.first = 103;
      fixture.last = 202;
      fixture.count = 202;
      fixture.update();
      await tester.pump();
      pending.complete(page('s1', 101, 50, range(51, 100), true));
      await tester.pumpAndSettle();
      expect(c.position.pixels, closeTo(0, 1));
      expect(tester.getTopLeft(fixture.row(101)).dy, closeTo(y, 1));
      expect(c.position.minScrollExtent, lessThan(0));
      expect(find.textContaining('152 / 202'), findsOneWidget);
      await _capture(tester);
      c.jumpTo(c.position.minScrollExtent);
      await tester.pumpAndSettle();
      expect(fixture.row(51), findsOneWidget);
      await tester.tap(fixture.loadButton);
      await tester.pumpAndSettle();
      expect(calls, [101, 51]);
      expect(find.textContaining('202 / 202'), findsOneWidget);
      expect(fixture.loadButton, findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'late history page is discarded on session, connection and gap changes',
    (tester) async {
      final requests = <Completer<AxisHistoryPage>>[];
      final fixture = HistoryFixture((_, _, _) {
        final c = Completer<AxisHistoryPage>();
        requests.add(c);
        return c.future;
      });
      await fixture.mount(tester);
      await tester.tap(fixture.loadButton);
      await tester.pump();
      fixture.session = 's2';
      fixture.update();
      await tester.pumpAndSettle();
      requests[0].complete(page('s1', 101, 50, range(51, 100), true));
      await tester.pumpAndSettle();
      expect(find.textContaining('100 / 200'), findsOneWidget);
      expect(fixture.row(51, 's1'), findsNothing);
      await tester.tap(fixture.loadButton);
      await tester.pump();
      fixture.scope = Object();
      fixture.update();
      await tester.pumpAndSettle();
      requests[1].complete(page('s2', 101, 50, range(51, 100, 's2'), true));
      await tester.pumpAndSettle();
      expect(find.textContaining('100 / 200'), findsOneWidget);
      await tester.tap(fixture.loadButton);
      await tester.pump();
      fixture.first = 301;
      fixture.last = 400;
      fixture.count = 400;
      fixture.update();
      await tester.pumpAndSettle();
      requests[2].complete(page('s2', 101, 50, range(51, 100, 's2'), true));
      await tester.pumpAndSettle();
      expect(find.textContaining('Conversation changed'), findsOneWidget);
      expect(fixture.loadButton, findsOneWidget);
      expect(fixture.row(51), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'history errors are independent, old host disabled and remote retains honest label',
    (tester) async {
      var calls = 0;
      final fixture = HistoryFixture((_, _, _) async {
        calls++;
        if (calls == 1) throw const FormatException('bad payload');
        throw const AxisApiError(404, 'not_found', 'old host');
      });
      await fixture.mount(tester);
      await tester.tap(fixture.loadButton);
      await tester.pumpAndSettle();
      expect(find.textContaining('History request failed'), findsOneWidget);
      expect(
        tester
            .widget<TextField>(find.byKey(const ValueKey('composer')))
            .readOnly,
        false,
      );
      expect(calls, 1);
      await tester.tap(fixture.loadButton);
      await tester.pumpAndSettle();
      expect(find.textContaining('History unavailable'), findsOneWidget);
      expect(fixture.loadButton, findsNothing);
      expect(calls, 2);
      fixture.load = null;
      fixture.update();
      await tester.pumpAndSettle();
      expect(find.textContaining('host retains history'), findsOneWidget);
      expect(fixture.loadButton, findsNothing);
    },
  );

  testWidgets(
    'legacy over-capacity journals stop at bounded display limit honestly',
    (tester) async {
      int calls = 0;
      final fixture = HistoryFixture(
        (session, before, limit) async {
          calls++;
          return page(
            session,
            before,
            limit,
            range(before - limit, before - 1),
            true,
          );
        },
        first: 403,
        last: 502,
        count: 502,
      );
      await fixture.mount(tester);
      for (var i = 0; i < 8; i++) {
        await tester.tap(fixture.loadButton);
        await tester.pumpAndSettle();
      }
      expect(calls, 8);
      expect(find.textContaining('500-message display limit'), findsOneWidget);
      expect(fixture.loadButton, findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'actual AxisApp local entry only enables history when host advertises it',
    (tester) async {
      tester.view.physicalSize = const Size(1250, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final fake = _EntryHistoryApi();
      await tester.pumpWidget(
        AxisApp(
          requireManagedHostProof: false,
          autoLaunchLocalHost: false,
          apiFactory: (_) => fake,
          useNativeCredential: false,
        ),
      );
      await tester.enterText(find.byType(TextField).at(1), 'synthetic-token');
      await tester.ensureVisible(find.widgetWithText(FilledButton, '连接'));
      await tester.tap(find.widgetWithText(FilledButton, '连接'));
      await tester.pumpAndSettle();
      final button = find.byKey(const ValueKey('load-older-history'));
      expect(button, findsOneWidget);
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(fake.calls, 1);
      expect(find.textContaining('150 / 150'), findsOneWidget);
      expect(button, findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}

final class _EntryHistoryApi extends AxisApi {
  _EntryHistoryApi() : super('http://127.0.0.1:9878');
  int calls = 0;
  @override
  Future<Json> health() async => {
    'protocol': 1,
    'mode': 'local-demo-marker',
    'capabilities': ['workbench-v1', 'history-v1'],
  };
  @override
  Future<Json> devices() async => {'devices': []};
  @override
  Future<Json> stateFor(String? sessionId) async => {
    'device': {'id': 'host-admin', 'name': 'Synthetic', 'role': 'admin'},
    'sequence': 1,
    'actions': [],
    'events': [],
    'workbench': {
      'mode': 'scripted-demo',
      'modelCalls': 0,
      'projects': [
        {'id': 'p1', 'name': 'Synthetic'},
      ],
      'sessions': [
        {
          'id': 's1',
          'projectId': 'p1',
          'title': 'History',
          'messageCount': 150,
          'pendingCount': 0,
        },
      ],
      'selectedSessionId': 's1',
      'messages': range(51, 150),
      'actions': [],
    },
  };
  @override
  Future<AxisHistoryPage> history(
    String sessionId,
    int beforeSeq,
    int limit,
  ) async {
    calls++;
    expect(sessionId, 's1');
    expect(beforeSeq, 51);
    expect(limit, 50);
    return page(sessionId, beforeSeq, limit, range(1, 50), false);
  }
}
