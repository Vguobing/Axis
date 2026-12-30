import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, TargetPlatform;
import 'package:material_ui/material_ui.dart';

import 'message_markup.dart';

// Read-only rendering of an already-bounded document. This widget accepts no
// URI, media, WebView, HTML, code runner or network callback. The sole action
// is explicit user-requested copy of a code block's underlying text.
class MessageContent extends StatelessWidget {
  const MessageContent({
    super.key,
    required this.document,
    required this.english,
    required this.desktop,
    required this.messageId,
    required this.onCopyCode,
  });
  final MessageDocument document;
  final bool english, desktop;
  final String messageId;
  final ValueChanged<String> onCopyCode;
  String tr(String zh, String en) => english ? en : zh;
  String get _mono => switch (defaultTargetPlatform) {
    TargetPlatform.macOS || TargetPlatform.iOS => 'Menlo',
    _ => 'monospace',
  };

  Widget _inlineText(MessageBlock block, TextStyle style, ColorScheme colors) {
    if (block.parts.every((p) => p.kind == MessageInlineKind.plain)) {
      return Text(block.text, style: style, softWrap: true);
    }
    // No recognizers/widgets inside spans. Links and markup-like raw data
    // stay literal, and accessibility reads actual text in document order.
    return Text.rich(
      TextSpan(
        children: [
          for (final part in block.parts)
            TextSpan(
              text: part.text,
              style: switch (part.kind) {
                MessageInlineKind.plain => null,
                MessageInlineKind.strong => const TextStyle(
                  fontWeight: FontWeight.w600,
                ),
                MessageInlineKind.code => TextStyle(
                  fontFamily: _mono,
                  fontFamilyFallback: const ['monospace'],
                  fontSize: (style.fontSize ?? 14) - .5,
                  backgroundColor: colors.surfaceContainerHigh,
                ),
              },
            ),
        ],
      ),
      style: style,
      softWrap: true,
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context), colors = theme.colorScheme;
    final body = (theme.textTheme.bodyMedium ?? const TextStyle(fontSize: 14))
        .copyWith(height: 1.58);
    if (!document.formatted) {
      return Text(document.source, style: body, softWrap: true);
    }
    final blocks = document.blocks;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < blocks.length; i++) ...[
          _block(context, blocks[i], i, body, colors),
          if (i + 1 < blocks.length &&
              blocks[i].kind != MessageBlockKind.gap &&
              blocks[i + 1].kind != MessageBlockKind.gap)
            SizedBox(
              height:
                  blocks[i].kind == MessageBlockKind.listItem &&
                      blocks[i + 1].kind == MessageBlockKind.listItem
                  ? 3
                  : 8,
            ),
        ],
      ],
    );
  }

  Widget _block(
    BuildContext context,
    MessageBlock block,
    int index,
    TextStyle body,
    ColorScheme colors,
  ) {
    switch (block.kind) {
      case MessageBlockKind.paragraph:
        return _inlineText(block, body, colors);
      case MessageBlockKind.gap:
        return const SizedBox(height: 10);
      case MessageBlockKind.heading:
        final size =
            (body.fontSize ?? 14) +
            (block.level == 1
                ? 5
                : block.level == 2
                ? 3
                : 1);
        return Semantics(
          header: true,
          child: _inlineText(
            block,
            body.copyWith(
              fontSize: size,
              fontWeight: FontWeight.w600,
              height: 1.32,
            ),
            colors,
          ),
        );
      case MessageBlockKind.listItem:
        final marker = block.marker!.endsWith('.') ? block.marker! : '•';
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ConstrainedBox(
              constraints: const BoxConstraints(minWidth: 20),
              child: Text(
                marker,
                style: body.copyWith(color: colors.onSurfaceVariant),
              ),
            ),
            const SizedBox(width: 4),
            Expanded(child: _inlineText(block, body, colors)),
          ],
        );
      case MessageBlockKind.quote:
        return DecoratedBox(
          decoration: BoxDecoration(
            border: Border(left: BorderSide(color: colors.outline, width: 2)),
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(11, 3, 2, 3),
            child: _inlineText(
              block,
              body.copyWith(color: colors.onSurfaceVariant),
              colors,
            ),
          ),
        );
      case MessageBlockKind.code:
        final header = Theme.of(context).textTheme.labelSmall;
        return Container(
          key: ValueKey('axis-message-code-$messageId-$index'),
          width: double.infinity,
          decoration: BoxDecoration(
            color: colors.surfaceContainerLow,
            border: Border.all(color: colors.outlineVariant),
            borderRadius: BorderRadius.circular(9),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(11, 1, 5, 1),
                child: Row(
                  children: [
                    Icon(Icons.code, size: 15, color: colors.onSurfaceVariant),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        block.language ?? tr('代码', 'Code'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: header?.copyWith(color: colors.onSurfaceVariant),
                      ),
                    ),
                    TextFieldTapRegion(
                      child: IconButton(
                        key: ValueKey('axis-copy-code-$messageId-$index'),
                        tooltip: tr('复制代码原文', 'Copy code source'),
                        onPressed: () => onCopyCode(block.text),
                        icon: const Icon(Icons.content_copy, size: 15),
                        padding: EdgeInsets.zero,
                        style: IconButton.styleFrom(
                          fixedSize: Size.square(desktop ? 30 : 44),
                          minimumSize: Size.square(desktop ? 30 : 44),
                          padding: EdgeInsets.zero,
                          tapTargetSize: desktop
                              ? MaterialTapTargetSize.shrinkWrap
                              : MaterialTapTargetSize.padded,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1),
              Padding(
                padding: const EdgeInsets.fromLTRB(11, 9, 11, 10),
                child: Text(
                  block.text,
                  softWrap: true,
                  style: body.copyWith(
                    fontFamily: _mono,
                    fontFamilyFallback: const ['monospace'],
                    fontSize: 13,
                    height: 1.45,
                  ),
                ),
              ),
            ],
          ),
        );
    }
  }
}
