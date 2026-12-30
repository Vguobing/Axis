import 'dart:math';

import 'package:axis_client/message_markup.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('plain messages and unsupported syntax remain exact', () {
    const cases = [
      '普通文字\n\n  保持原样  ',
      'A plain message with https://public.invalid/a',
      '[click](https://public.invalid) ![private](file:///secret)',
      '<script>throw Error()</script>\n# this must stay literal',
      '# title\n<div>\n**raw**\n</div>',
      '```dart\nnot closed',
      '````python\nprint(1)\n````',
      '``nested ticks`` and **outer `inner`**',
      '**unclosed marker',
      'text\r\n# head',
    ];
    for (final text in cases) {
      final d = MessageDocument.parse(text);
      expect(d.formatted, isFalse, reason: text.split('\n').first);
      expect(d.source, text);
      expect(d.blocks.single.text, text);
      expect(d.blocks.single.parts.single.text, text);
    }
  });
  test('bounded blocks and raw code retain exact source, original numbering and text', () {
    const raw =
        '''# 计划\n\n先做 **验证**，再看 `status`。\n\n## 步骤\n- 首项\n9. 第九项\n12. 第十二项\n\n> 原始意见\n> 第二行\n\n```dart\n  final x = a < b;\n  // preserve spacing   \n\n```\n\n[点我](https://public.invalid) ![图](file:///secret)''';
    final d = MessageDocument.parse(raw);
    expect(d.formatted, true);
    expect(d.source, raw);
    final blocks = d.blocks
        .where((b) => b.kind != MessageBlockKind.gap)
        .toList();
    expect(blocks.map((b) => b.kind), [
      MessageBlockKind.heading,
      MessageBlockKind.paragraph,
      MessageBlockKind.heading,
      MessageBlockKind.listItem,
      MessageBlockKind.listItem,
      MessageBlockKind.listItem,
      MessageBlockKind.quote,
      MessageBlockKind.code,
      MessageBlockKind.paragraph,
    ]);
    expect(blocks[0].level, 1);
    expect(blocks[2].level, 2);
    expect(
      blocks[1].parts
          .where((p) => p.kind == MessageInlineKind.strong)
          .single
          .text,
      '验证',
    );
    expect(
      blocks[1].parts
          .where((p) => p.kind == MessageInlineKind.code)
          .single
          .text,
      'status',
    );
    expect(blocks[4].marker, '9.');
    expect(blocks[5].marker, '12.');
    expect(blocks[6].text, '原始意见\n第二行');
    expect(blocks[7].language, 'dart');
    expect(blocks[7].text, '  final x = a < b;\n  // preserve spacing   \n');
    expect(
      blocks.last.text,
      '[点我](https://public.invalid) ![图](file:///secret)',
    );
    expect(blocks.last.parts.single.kind, MessageInlineKind.plain);
    expect(() => d.blocks.clear(), throwsUnsupportedError);
    expect(() => blocks[1].parts.clear(), throwsUnsupportedError);
  });
  test('length, line, block and inline bounds fall back to the entire original without truncation', () {
    final cases = [
      '# heading\n${'x' * (MessageDocument.maxSourceLength + 1)}',
      List.filled(MessageDocument.maxLines + 1, '# x').join('\n'),
      List.filled(MessageDocument.maxBlocks + 1, '- x').join('\n'),
      List.filled(MessageDocument.maxInlineParts + 1, '**x**').join(' '),
    ];
    for (final raw in cases) {
      final d = MessageDocument.parse(raw);
      expect(d.formatted, false);
      expect(d.source, raw);
      expect(d.blocks.single.text, raw);
    }
  });
  test('deterministic malformed-input probe never throws or exceeds component bounds', () {
    final random = Random(42);
    const chars = [
      '#',
      '*',
      '`',
      '[',
      ']',
      '(',
      ')',
      '<',
      '>',
      '\n',
      ' ',
      'x',
      '中',
      '\\',
    ];
    for (var i = 0; i < 500; i++) {
      final raw = List.generate(
        random.nextInt(180),
        (_) => chars[random.nextInt(chars.length)],
      ).join();
      final d = MessageDocument.parse(raw);
      expect(d.source, raw);
      expect(d.blocks.length, lessThanOrEqualTo(MessageDocument.maxBlocks));
      final parts = d.blocks.fold<int>(
        0,
        (count, block) => count + block.parts.length,
      );
      expect(parts, lessThanOrEqualTo(MessageDocument.maxInlineParts));
      if (!d.formatted) expect(d.blocks.single.text, raw);
    }
  });
  test('system caller may explicitly opt out of all formatting', () {
    const raw = '# no transformation\n```sh\nnot executed\n```';
    final d = MessageDocument.plain(raw);
    expect(d.formatted, false);
    expect(d.source, raw);
    expect(d.blocks.single.text, raw);
    expect(() => d.blocks.clear(), throwsUnsupportedError);
  });
}
