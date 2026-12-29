import 'package:axis_client/text_input_shortcut_policy.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

KeyDownEvent key(LogicalKeyboardKey logical) => KeyDownEvent(
  physicalKey: PhysicalKeyboardKey.enter,
  logicalKey: logical,
  timeStamp: Duration.zero,
);

void main() {
  test(
    'uncommitted text range owns composition, committed or collapsed does not',
    () {
      const text = TextEditingValue(
        text: '中文',
        composing: TextRange(start: 0, end: 2),
      );
      expect(
        textInputOwnsComposition(text, key(LogicalKeyboardKey.enter), {}),
        isTrue,
      );
      expect(
        textInputOwnsComposition(
          text.copyWith(composing: TextRange.empty),
          key(LogicalKeyboardKey.enter),
          {},
        ),
        isFalse,
      );
      expect(
        textInputOwnsComposition(
          text.copyWith(composing: const TextRange.collapsed(2)),
          key(LogicalKeyboardKey.enter),
          {},
        ),
        isFalse,
      );
    },
  );
  test(
    'Flutter Process and AltGraph events or held AltGraph own composition',
    () {
      const text = TextEditingValue();
      expect(
        textInputOwnsComposition(text, key(LogicalKeyboardKey.process), {}),
        isTrue,
      );
      expect(
        textInputOwnsComposition(text, key(LogicalKeyboardKey.altGraph), {}),
        isTrue,
      );
      expect(
        textInputOwnsComposition(text, key(LogicalKeyboardKey.enter), {
          LogicalKeyboardKey.altGraph,
        }),
        isTrue,
      );
      expect(
        textInputOwnsComposition(text, key(LogicalKeyboardKey.enter), {
          LogicalKeyboardKey.metaLeft,
        }),
        isFalse,
      );
    },
  );
}
