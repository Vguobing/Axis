// A deliberately small, passive Markdown-like reader for local message text.
// No links, image widgets, HTML, URLs, event handlers, execution or I/O. The
// full original input is always retained for exact copy. Bounds never truncate
// a message: unsupported/oversized/ambiguous input remains literal plain text.
enum MessageBlockKind { paragraph, heading, listItem, quote, code, gap }

enum MessageInlineKind { plain, strong, code }

final class MessageInline {
  const MessageInline(this.kind, this.text);
  final MessageInlineKind kind;
  final String text;
}

final class MessageBlock {
  const MessageBlock._(
    this.kind,
    this.text, {
    this.level = 0,
    this.marker,
    this.language,
    this.parts = const [],
  });
  final MessageBlockKind kind;
  final String text;
  final int level;
  final String? marker, language;
  final List<MessageInline> parts;
}

final class MessageDocument {
  const MessageDocument._(this.source, this.blocks, this.formatted);
  final String source;
  final List<MessageBlock> blocks;
  final bool formatted;
  static const maxSourceLength = 4096;
  static const maxLines = 120;
  static const maxBlocks = 48;
  static const maxInlineParts = 128;

  factory MessageDocument.plain(String source) => MessageDocument._(
    source,
    List.unmodifiable([
      MessageBlock._(
        MessageBlockKind.paragraph,
        source,
        parts: List.unmodifiable([
          MessageInline(MessageInlineKind.plain, source),
        ]),
      ),
    ]),
    false,
  );

  static MessageDocument parse(String source) {
    if (source.length > maxSourceLength || source.contains('\r')) {
      return MessageDocument.plain(source);
    }
    final lines = source.split('\n');
    if (lines.length > maxLines) return MessageDocument.plain(source);
    try {
      final parser = _Parser(lines);
      final blocks = parser.read();
      if (!parser.formatted) return MessageDocument.plain(source);
      return MessageDocument._(source, List.unmodifiable(blocks), true);
    } on _LiteralFallback {
      return MessageDocument.plain(source);
    }
  }
}

final class _LiteralFallback implements Exception {
  const _LiteralFallback();
}

final class _Parser {
  _Parser(this.lines);
  final List<String> lines;
  final List<MessageBlock> blocks = [];
  int at = 0, inlineCount = 0;
  bool formatted = false;
  static final _fence = RegExp(r'^```([A-Za-z0-9_.+\-]{1,24})?$');
  static final _heading = RegExp(r'^(#{1,3}) (\S.*)$');
  static final _item = RegExp(r'^([-*]|[0-9]{1,3}\.) (\S.*)$');
  static bool _blank(String line) => line.trim().isEmpty;
  static bool _quote(String line) => line.startsWith('> ') && line.length > 2;
  static RegExpMatch? _full(RegExp pattern, String line) {
    final found = pattern.firstMatch(line);
    return found != null && found.group(0) == line ? found : null;
  }

  static bool _special(String line) =>
      line.startsWith('```') ||
      _full(_heading, line) != null ||
      _full(_item, line) != null ||
      _quote(line);

  List<MessageBlock> read() {
    while (at < lines.length) {
      final line = lines[at];
      if (line.startsWith('```')) {
        // A fence-like line with unsupported info/syntax, or missing closing
        // fence, makes the whole input literal rather than dropping markers.
        final opening = _full(_fence, line);
        if (opening == null) throw const _LiteralFallback();
        final first = ++at;
        while (at < lines.length && lines[at] != '```') {
          at++;
        }
        if (at == lines.length) throw const _LiteralFallback();
        final code = lines.sublist(first, at).join('\n');
        at++;
        _add(
          MessageBlock._(
            MessageBlockKind.code,
            code,
            language: opening.group(1),
          ),
        );
        formatted = true;
        continue;
      }
      if (_blank(line)) {
        while (at < lines.length && _blank(lines[at])) {
          at++;
        }
        // Preserve a visual paragraph break, while raw copy retains each
        // original blank line including leading and trailing blank lines.
        if (blocks.isNotEmpty && at < lines.length) {
          _add(const MessageBlock._(MessageBlockKind.gap, ''));
        }
        continue;
      }
      final heading = _full(_heading, line), item = _full(_item, line);
      if (heading != null) {
        final text = heading.group(2)!;
        _add(
          MessageBlock._(
            MessageBlockKind.heading,
            text,
            level: heading.group(1)!.length,
            parts: _inline(text),
          ),
        );
        at++;
        formatted = true;
        continue;
      }
      if (item != null) {
        final text = item.group(2)!;
        final marker = item.group(1)!;
        _add(
          MessageBlock._(
            MessageBlockKind.listItem,
            text,
            marker: marker,
            parts: _inline(text),
          ),
        );
        at++;
        formatted = true;
        continue;
      }
      if (_quote(line)) {
        final quoted = <String>[];
        while (at < lines.length && _quote(lines[at])) {
          quoted.add(lines[at++].substring(2));
        }
        final text = quoted.join('\n');
        _add(
          MessageBlock._(MessageBlockKind.quote, text, parts: _inline(text)),
        );
        formatted = true;
        continue;
      }
      final start = at++;
      while (at < lines.length && !_blank(lines[at]) && !_special(lines[at])) {
        at++;
      }
      final text = lines.sublist(start, at).join('\n');
      _add(
        MessageBlock._(MessageBlockKind.paragraph, text, parts: _inline(text)),
      );
    }
    return blocks;
  }

  void _add(MessageBlock block) {
    if (blocks.length >= MessageDocument.maxBlocks) {
      throw const _LiteralFallback();
    }
    blocks.add(block);
  }

  List<MessageInline> _inline(String text) {
    // Outside an actual fenced code block, angle-bracket syntax could span
    // multiple lines (HTML/autolinks). Keep the entire message literal rather
    // than interpreting block markers inside it. No HTML renderer exists.
    if (text.contains('<')) throw const _LiteralFallback();
    List<MessageInline> literal() {
      _spend();
      return List.unmodifiable([MessageInline(MessageInlineKind.plain, text)]);
    }

    // Unsupported links/images, escaping and nested delimiters remain fully
    // visible, not even partially interpreted by the inline reader.
    if (text.contains('\\') ||
        text.contains('``') ||
        text.contains('***') ||
        (text.contains('[') && text.contains(']'))) {
      return literal();
    }
    final parts = <MessageInline>[];
    var pos = 0, plainStart = 0, recognized = false;
    void push(MessageInlineKind kind, String value) {
      if (value.isEmpty) return;
      _spend();
      parts.add(MessageInline(kind, value));
    }

    while (pos < text.length) {
      final marker = text.startsWith('**', pos)
          ? '**'
          : text.startsWith('`', pos)
          ? '`'
          : null;
      if (marker == null) {
        pos++;
        continue;
      }
      final end = text.indexOf(marker, pos + marker.length);
      if (end <= pos + marker.length) return literal();
      final inside = text.substring(pos + marker.length, end);
      final ambiguous =
          marker == '**' &&
          (inside.contains('*') ||
              inside.contains('`') ||
              inside.trim() != inside);
      if (inside.trim().isEmpty || inside.contains('\n') || ambiguous) {
        return literal();
      }
      push(MessageInlineKind.plain, text.substring(plainStart, pos));
      push(
        marker == '**' ? MessageInlineKind.strong : MessageInlineKind.code,
        inside,
      );
      recognized = true;
      pos = end + marker.length;
      plainStart = pos;
    }
    push(MessageInlineKind.plain, text.substring(plainStart));
    if (recognized) formatted = true;
    return List.unmodifiable(parts);
  }

  void _spend() {
    if (++inlineCount > MessageDocument.maxInlineParts) {
      throw const _LiteralFallback();
    }
  }
}
