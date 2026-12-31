// Explicit alternate composer shortcut only; all messages are synthetic.
import 'dart:async';

import 'package:axis_client/mutation_recovery.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'workbench_ux_test.dart' show fixture;

final composer = find.byKey(const ValueKey('composer'));
Future<void> chord(
  WidgetTester tester,
  LogicalKeyboardKey modifier, [
  LogicalKeyboardKey key = LogicalKeyboardKey.enter,
]) async {
  await tester.sendKeyDownEvent(modifier);
  await tester.sendKeyEvent(key);
  await tester.sendKeyUpEvent(modifier);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('composer unfocuses before locking and unlocks before clearing', (
    tester,
  ) async {
    final requests = <String>[];
    final replies = <Completer<MutationOutcome<bool>>>[];
    await fixture(
      tester,
      const Size(1250, 850),
      integratedMacChrome: true,
      send: (sid, body, key) {
        requests.add('$sid/$body/$key');
        final reply = Completer<MutationOutcome<bool>>();
        replies.add(reply);
        return reply.future;
      },
    );
    TextField field() => tester.widget<TextField>(composer);
    final controller = field().controller!;
    await tester.enterText(composer, '保留原始文本');
    await tester.pump();
    expect(field().focusNode!.hasFocus, isTrue);
    // A controller mutation during read-only semantics is never allowed.
    var clearedEditable = false;
    void onChange() {
      if (controller.text.isEmpty) {
        expect(field().readOnly, isFalse);
        expect(field().focusNode!.hasFocus, isFalse);
        expect(field().canRequestFocus, isFalse);
        clearedEditable = true;
      }
    }

    controller.addListener(onChange);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pump();
    expect(field().focusNode!.hasFocus, isFalse);
    expect(field().readOnly, isFalse);
    expect(field().canRequestFocus, isFalse);
    await tester.pump();
    expect(field().readOnly, isTrue);
    expect(requests, hasLength(1));
    expect(controller.text, '保留原始文本');
    replies[0].complete(const MutationOutcome.unknown());
    await tester.pumpAndSettle();
    expect(field().readOnly, isTrue);
    expect(field().canRequestFocus, isTrue);
    await tester.tap(composer);
    await tester.pump();
    await chord(tester, LogicalKeyboardKey.shiftLeft);
    expect(requests, hasLength(2));
    expect(requests[1], requests[0]);
    replies[1].complete(const MutationOutcome.confirmed(true));
    await tester.pumpAndSettle();
    expect(clearedEditable, isTrue);
    expect(controller.text, isEmpty);
    expect(field().readOnly, isFalse);
    expect(field().canRequestFocus, isTrue);
    controller.removeListener(onChange);
    expect(tester.takeException(), isNull);
  });
  testWidgets(
    'Mac focused Shift+Return and keypad Enter send once; Cmd+Return still works; bare Return newline',
    (tester) async {
      final sent = <String>[];
      await fixture(
        tester,
        const Size(1250, 850),
        integratedMacChrome: true,
        send: (_, text, _) async {
          sent.add(text);
          return const MutationOutcome.confirmed(true);
        },
      );
      await tester.enterText(composer, 'line one');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(sent, isEmpty);
      // Physical text insertion is supplied by the platform text-input channel.
      // Widget tests simulate that channel separately from raw key events.
      final controller = tester.widget<TextField>(composer).controller!;
      if (!controller.text.contains('\n')) {
        tester.testTextInput.updateEditingValue(
          const TextEditingValue(
            text: 'line one\n',
            selection: TextSelection.collapsed(offset: 9),
          ),
        );
      }
      await tester.pump();
      expect(controller.text, 'line one\n');
      await tester.enterText(composer, 'one\ntwo');
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyRepeatEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pumpAndSettle();
      expect(sent, ['one\ntwo']);
      expect(controller.text, isEmpty);
      await tester.enterText(composer, 'keypad');
      await chord(
        tester,
        LogicalKeyboardKey.shiftLeft,
        LogicalKeyboardKey.numpadEnter,
      );
      expect(sent, ['one\ntwo', 'keypad']);
      await tester.enterText(composer, 'command');
      await chord(tester, LogicalKeyboardKey.metaLeft);
      expect(sent, ['one\ntwo', 'keypad', 'command']);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'IME and focus own input; Shift never sends from search or mobile',
    (tester) async {
      final sent = <String>[];
      await fixture(
        tester,
        const Size(1250, 850),
        integratedMacChrome: true,
        send: (_, text, _) async {
          sent.add(text);
          return const MutationOutcome.confirmed(true);
        },
      );
      await tester.tap(composer);
      final controller = tester.widget<TextField>(composer).controller!;
      controller.value = const TextEditingValue(
        text: 'ni',
        selection: TextSelection.collapsed(offset: 2),
        composing: TextRange(start: 0, end: 2),
      );
      await tester.pump();
      await chord(tester, LogicalKeyboardKey.shiftLeft);
      expect(sent, isEmpty);
      controller.value = const TextEditingValue(
        text: '你好',
        selection: TextSelection.collapsed(offset: 2),
      );
      await tester.pump();
      await chord(tester, LogicalKeyboardKey.shiftLeft);
      expect(sent, ['你好']);
      await tester.enterText(composer, 'draft');
      await tester.tap(find.byKey(const ValueKey('workspace-search')));
      await tester.pump();
      await chord(tester, LogicalKeyboardKey.shiftLeft);
      expect(sent, ['你好']);
      expect(controller.text, 'draft');
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      await fixture(
        tester,
        const Size(390, 844),
        integratedMacChrome: false,
        send: (_, text, _) async {
          sent.add(text);
          return const MutationOutcome.confirmed(true);
        },
      );
      await tester.enterText(composer, 'mobile draft');
      await chord(tester, LogicalKeyboardKey.shiftLeft);
      expect(sent, ['你好']);
    },
  );
  testWidgets(
    'busy and disabled alternate chord preserves original retained request and draft',
    (tester) async {
      final requests = <String>[], gate = Completer<MutationOutcome<bool>>();
      await fixture(
        tester,
        const Size(1250, 850),
        integratedMacChrome: true,
        send: (_, text, key) {
          requests.add('$key/$text');
          return gate.future;
        },
      );
      await tester.enterText(composer, 'exact retained text');
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      await tester.sendKeyRepeatEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pump();
      expect(requests, hasLength(1));
      gate.complete(const MutationOutcome.unknown());
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(composer).controller!.text,
        'exact retained text',
      );
      expect(tester.widget<TextField>(composer).readOnly, isTrue);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      await fixture(
        tester,
        const Size(1250, 850),
        integratedMacChrome: true,
        fresh: false,
        send: (_, text, key) async {
          requests.add(text);
          return const MutationOutcome.confirmed(true);
        },
      );
      await tester.enterText(composer, 'blocked');
      await chord(tester, LogicalKeyboardKey.shiftLeft);
      expect(requests, hasLength(1));
      expect(tester.widget<TextField>(composer).controller!.text, 'blocked');
    },
  );
}
