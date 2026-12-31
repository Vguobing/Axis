import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'axis_api.dart' show Json;
import 'axis_theme.dart';
import 'text_input_shortcut_policy.dart';

const realLocalModelId = 'axis-qa-qwen:0.5b';
const _mode = 'real-local-preview';
const _modelDigest =
    '1d9614638d18024d0fbb36575a15f1302a3adf044df10345688ec4f6e1c4ff32';
final _requestPattern = RegExp(r'^[A-Za-z0-9_-]{16,128}$');
bool _validPrompt(String value) =>
    value.isNotEmpty &&
    value.trim() == value &&
    utf8.encode(value).length <= 512 &&
    !RegExp(r'[\x00-\x1f\x7f]').hasMatch(value) &&
    utf8.decode(utf8.encode(value)) == value;
bool _fields(Json value, Set<String> keys) =>
    value.keys.toSet().containsAll(keys) && value.length == keys.length;
final _hex = RegExp(r'^[0-9a-f]{64}$');
String _nonce() => List.generate(
  32,
  (_) => Random.secure().nextInt(256).toRadixString(16).padLeft(2, '0'),
).join();

/// An immutable, in-memory scope supplied by the private QA launcher only.
class RealPreviewScope {
  RealPreviewScope({
    required String origin,
    required this.token,
    required this.journalId,
    required this.instanceId,
    required this.projectId,
    required this.sessionId,
  }) : origin = Uri.parse(origin) {
    if (this.origin.scheme != 'http' ||
        this.origin.host != '127.0.0.1' ||
        this.origin.port < 1024 ||
        this.origin.port > 65535 ||
        this.origin.userInfo.isNotEmpty ||
        this.origin.hasQuery ||
        this.origin.hasFragment ||
        (this.origin.path != '' && this.origin.path != '/') ||
        !RegExp(r'^[A-Za-z0-9_-]{43}$').hasMatch(token) ||
        !_hex.hasMatch(journalId) ||
        !_hex.hasMatch(instanceId) ||
        !RegExp(r'^[A-Za-z0-9_-]{1,128}$').hasMatch(sessionId) ||
        !RegExp(r'^[A-Za-z0-9_-]{1,128}$').hasMatch(projectId)) {
      throw const FormatException('Invalid private preview scope');
    }
  }
  final Uri origin;
  final String token, journalId, instanceId, projectId, sessionId;
}

class RealPreviewMessage {
  const RealPreviewMessage(
    this.id,
    this.role,
    this.body, {
    this.model,
    this.requestId,
    this.generatedTokens,
  });
  final String id, role, body;
  final String? model, requestId;
  final int? generatedTokens;
  factory RealPreviewMessage.fromJson(Json row) {
    final role = row['role'];
    if (row['id'] is! String ||
        row['body'] is! String ||
        !['user', 'assistant'].contains(role)) {
      throw const FormatException('Invalid preview message');
    }
    if (role == 'user') {
      if (row.containsKey('provenance') || !_validPrompt(row['body'])) {
        throw const FormatException('Invalid user prompt');
      }
      return RealPreviewMessage(row['id'], role, row['body']);
    }
    final p = row['provenance'];
    if (p is! Json ||
        !_fields(p, {
          'source',
          'engineId',
          'modelId',
          'modelDigest',
          'outputDigest',
          'requestId',
          'generatedTokens',
          'doneReason',
        }) ||
        p['source'] != 'local_ollama' ||
        p['engineId'] != 'ollama-local' ||
        p['modelId'] != realLocalModelId ||
        p['modelDigest'] != _modelDigest ||
        p['outputDigest'] !=
            sha256.convert(utf8.encode(row['body'])).toString() ||
        p['requestId'] is! String ||
        !_requestPattern.hasMatch(p['requestId']) ||
        p['generatedTokens'] is! int ||
        p['generatedTokens'] < 1 ||
        p['generatedTokens'] > 128 ||
        !['stop', 'length'].contains(p['doneReason']) ||
        row['body'].trim().isEmpty ||
        row['body'].length > 2000 ||
        utf8.encode(row['body']).length > 8192 ||
        RegExp(r'[\x00-\x08\x0b\x0c\x0e-\x1f\x7f-\x9f]')
            .hasMatch(row['body'])) {
      throw const FormatException('Unverified model output');
    }
    return RealPreviewMessage(
      row['id'],
      role,
      row['body'],
      model: p['modelId'],
      requestId: p['requestId'],
      generatedTokens: p['generatedTokens'],
    );
  }
}

class RealPreviewSnapshot {
  const RealPreviewSnapshot({
    required this.messages,
    required this.ready,
    this.busy = false,
    this.completed = false,
    this.unknown = false,
  });
  final List<RealPreviewMessage> messages;
  final bool ready, busy, completed, unknown;
}

enum PreviewReceipt { committed, pending, unknown, notRecorded, conflict }

abstract class RealPreviewClient {
  Future<RealPreviewSnapshot> refresh();
  Future<void> submit(String requestId, String body);
  Future<PreviewReceipt> receipt(String requestId, String body);
  void close();
}

/// Never accepts a redirect, sends credentials off-loopback, or retries a POST.
/// Every authenticated request re-proves both expected runtime and instance.
class LoopbackRealPreviewClient implements RealPreviewClient {
  LoopbackRealPreviewClient(this.scope) {
    _client.findProxy = (_) => 'DIRECT';
    _client.connectionTimeout = const Duration(seconds: 4);
  }
  final RealPreviewScope scope;
  final _client = HttpClient();
  String _sign(String value) => Hmac(
    sha256,
    utf8.encode(scope.token),
  ).convert(utf8.encode(value)).toString();
  bool _same(Object? value, String expected) {
    if (value is! String || value.length != expected.length) return false;
    var d = 0;
    for (var i = 0; i < value.length; i++) {
      d |= value.codeUnitAt(i) ^ expected.codeUnitAt(i);
    }
    return d == 0;
  }

  Future<Json> _raw(
    String method,
    String path, {
    Json? data,
    bool auth = false,
    int? expectedStatus,
  }) async {
    final uri = scope.origin.resolve(path);
    if (uri.origin != scope.origin.origin) {
      throw const FormatException('Invalid origin');
    }
    final req = await _client
        .openUrl(method, uri)
        .timeout(const Duration(seconds: 5));
    req.followRedirects = false;
    if (auth) {
      req.headers.set('authorization', 'Bearer ${scope.token}');
      req.headers.set('X-Axis-Journal-Id', scope.journalId);
    }
    if (data != null) {
      final bytes = utf8.encode(jsonEncode(data));
      req.headers.set('content-type', 'application/json');
      req.contentLength = bytes.length;
      req.add(bytes);
    }
    final res = await req.close().timeout(const Duration(seconds: 8));
    final bytes = await res
        .fold<List<int>>([], (a, b) {
          if (a.length + b.length > 1024 * 1024) {
            throw const FormatException('Preview response exceeds limit');
          }
          return a..addAll(b);
        })
        .timeout(const Duration(seconds: 8));
    if (res.statusCode != (expectedStatus ?? 200)) {
      throw const FormatException('Preview request unconfirmed');
    }
    final decoded = jsonDecode(utf8.decode(bytes));
    if (decoded is! Json) throw const FormatException('Invalid response');
    return decoded;
  }

  Future<void> _prove() async {
    final health = await _raw('GET', '/api/health');
    final capabilities = health['capabilities'];
    if (health['mode'] != _mode ||
        capabilities is! List ||
        !capabilities.contains('real-local-preview-v1') ||
        !capabilities.contains('host-proof-v1') ||
        !capabilities.contains('journal-proof-v1')) {
      throw const FormatException('Preview capability unavailable');
    }
    final n = _nonce();
    final reply = await _raw('GET', '/api/host/identity?challenge=$n');
    final runtime = _sign('axis/runtime-identity/v1');
    final parts = [runtime, scope.instanceId, scope.origin.port.toString(), n];
    if (reply['runtimeId'] != runtime ||
        reply['nonce'] != n ||
        reply['port'] != scope.origin.port ||
        reply['instanceId'] != scope.instanceId ||
        reply['journalId'] != scope.journalId ||
        !_same(
          reply['proof'],
          _sign(['axis/host-proof/v1', ...parts].join('\n')),
        ) ||
        !_same(
          reply['journalProof'],
          _sign(
            ['axis/journal-proof/v1', ...parts, scope.journalId].join('\n'),
          ),
        )) {
      throw const FormatException('Preview identity mismatch');
    }
  }

  Future<Json> _request(
    String method,
    String path, {
    Json? data,
    int? status,
  }) async {
    await _prove();
    return _raw(method, path, data: data, auth: true, expectedStatus: status);
  }

  @override
  Future<RealPreviewSnapshot> refresh() async {
    final status = await _request('GET', '/api/local-preview/status');
    final snapshot = await _request(
      'GET',
      '/api/state?sessionId=${Uri.encodeQueryComponent(scope.sessionId)}',
    );
    final wb = snapshot['workbench'];
    if (wb is! Json ||
        wb['mode'] != _mode ||
        wb['selectedSessionId'] != scope.sessionId ||
        wb['sessions'] is! List ||
        wb['messages'] is! List ||
        !(wb['sessions'] as List).any(
          (row) =>
              row is Json &&
              row['id'] == scope.sessionId &&
              row['projectId'] == scope.projectId,
        )) {
      throw const FormatException('Preview session mismatch');
    }
    final preview = wb['preview'];
    bool validPreview(Json value) =>
        value['modelId'] == realLocalModelId &&
        value['modelDigest'] == _modelDigest &&
        value['singleTurn'] == true &&
        value['productionAllowed'] == false &&
        ['ready', 'pending', 'completed', 'unknown'].contains(value['state']);
    if (preview is! Json ||
        !validPreview(preview) ||
        !validPreview(status) ||
        !_fields(preview, {
          'state',
          'modelId',
          'modelDigest',
          'singleTurn',
          'productionAllowed',
        }) ||
        !_fields(status, {
          'state',
          'modelId',
          'modelDigest',
          'singleTurn',
          'productionAllowed',
          'modelCalls',
          'runtime',
        })) {
      throw const FormatException('Preview status mismatch');
    }
    final runtime = status['runtime'];
    if (runtime is! Json ||
        runtime['mode'] != 'trusted-local-qa-preview' ||
        runtime['model'] != realLocalModelId ||
        runtime['weightSha256'] != _modelDigest ||
        runtime['localOnlyFlagObserved'] != true ||
        runtime['ownedLoopbackObserved'] != true ||
        runtime['importedBlobVerified'] != true ||
        runtime['productionAllowed'] != false) {
      throw const FormatException('Preview runtime unverified');
    }
    final state = preview['state'];
    final rows = wb['messages'] as List;
    final count = wb['modelCalls'];
    if (rows.length !=
            (state == 'ready'
                ? 0
                : state == 'completed'
                ? 2
                : 1) ||
        (state == 'ready'
            ? count != 0
            : state == 'completed'
            ? count != 1
            : count != null) ||
        rows.any((r) => r is! Json || r['sessionId'] != scope.sessionId)) {
      throw const FormatException('Preview history mismatch');
    }
    final messages = rows
        .map((row) => RealPreviewMessage.fromJson(row as Json))
        .toList();
    if (messages.isNotEmpty && messages.first.role != 'user' ||
        messages.length == 2 &&
            (messages.last.role != 'assistant' ||
                messages.first.id == messages.last.id)) {
      throw const FormatException('Preview history order unverified');
    }
    return RealPreviewSnapshot(
      messages: messages,
      ready: state == 'ready',
      busy: state == 'pending',
      completed: state == 'completed',
      unknown: state == 'unknown',
    );
  }

  @override
  Future<void> submit(String requestId, String body) async {
    if (!_requestPattern.hasMatch(requestId) || !_validPrompt(body)) {
      throw const FormatException('Invalid prompt');
    }
    final r = await _request(
      'POST',
      '/api/sessions/${scope.sessionId}/messages',
      data: {'requestId': requestId, 'body': body},
      status: 202,
    );
    if (!_fields(r, {'state', 'sessionId', 'messageId', 'requestId'}) ||
        r['state'] != 'pending' ||
        r['sessionId'] != scope.sessionId ||
        r['requestId'] != requestId ||
        r['messageId'] is! String) {
      throw const FormatException('Unconfirmed message receipt');
    }
  }

  @override
  Future<PreviewReceipt> receipt(String requestId, String body) async {
    final r = await _request(
      'POST',
      '/api/recovery/lookup',
      data: {
        'type': 'workspace',
        'kind': 'message',
        'target': scope.sessionId,
        'requestId': requestId,
        'digest': sha256.convert(utf8.encode(jsonEncode(body))).toString(),
      },
    );
    final state = r['state'];
    if (state == 'committed') {
      final result = r['result'];
      if (!_fields(r, {'state', 'result'}) ||
          result is! Json ||
          !_fields(result, {
            'sessionId',
            'messageId',
            'requestId',
            'replyId',
            'replayed',
          }) ||
          result['sessionId'] != scope.sessionId ||
          result['requestId'] != requestId ||
          result['messageId'] is! String ||
          result['replyId'] is! String ||
          result['replayed'] != true) {
        throw const FormatException('Invalid committed receipt');
      }
    } else if (state == 'pending' || state == 'unknown') {
      if (!_fields(r, {'state', 'sessionId', 'messageId', 'requestId'}) ||
          r['sessionId'] != scope.sessionId ||
          r['requestId'] != requestId ||
          r['messageId'] is! String) {
        throw const FormatException('Invalid pending receipt');
      }
    } else if (!_fields(r, {'state'})) {
      throw const FormatException('Invalid receipt');
    }
    return switch (state) {
      'committed' => PreviewReceipt.committed,
      'pending' => PreviewReceipt.pending,
      'unknown' => PreviewReceipt.unknown,
      'not_recorded' => PreviewReceipt.notRecorded,
      'conflict' => PreviewReceipt.conflict,
      _ => throw const FormatException('Invalid recovery receipt'),
    };
  }

  @override
  void close() => _client.close(force: true);
}

class RealLocalPreviewApp extends StatelessWidget {
  const RealLocalPreviewApp({super.key, required this.client});
  final RealPreviewClient client;
  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Axis · 本机对话',
    debugShowCheckedModeBanner: false,
    theme: AxisTheme.create(Brightness.light),
    darkTheme: AxisTheme.create(Brightness.dark),
    home: RealLocalPreview(client: client),
  );
}

class RealLocalPreview extends StatefulWidget {
  const RealLocalPreview({super.key, required this.client});
  final RealPreviewClient client;
  @override
  State<RealLocalPreview> createState() => _RealLocalPreviewState();
}

class _RealLocalPreviewState extends State<RealLocalPreview> {
  final _composer = TextEditingController();
  RealPreviewSnapshot? _snapshot;
  String? _requestId, _body;
  bool _loading = false, _sending = false, _unknown = false;
  Timer? _timer;
  @override
  void initState() {
    super.initState();
    unawaited(_refresh());
    _timer = Timer.periodic(
      const Duration(seconds: 2),
      (_) => unawaited(_refresh()),
    );
  }

  @override
  void dispose() {
    _timer?.cancel();
    _composer.dispose();
    widget.client.close();
    super.dispose();
  }

  bool get _canSend =>
      _snapshot?.ready == true &&
      !(_snapshot?.busy ?? true) &&
      !_sending &&
      !_unknown &&
      _requestId == null;
  Future<void> _refresh() async {
    if (_loading || _sending) return;
    _loading = true;
    try {
      final next = await widget.client.refresh();
      PreviewReceipt? receipt;
      final id = _requestId;
      if (id != null && _body != null) {
        receipt = await widget.client.receipt(id, _body!);
      }
      if (!mounted || _sending) return;
      setState(() {
        _snapshot = next;
        if (id != null && id == _requestId) {
          if (receipt == PreviewReceipt.committed &&
              next.messages.any(
                (m) => m.role == 'assistant' && m.requestId == id,
              )) {
            if (_composer.text.trim() == _body) _composer.clear();
            _requestId = null;
            _body = null;
            _unknown = false;
          } else {
            _unknown =
                receipt != PreviewReceipt.pending &&
                receipt != PreviewReceipt.committed;
          }
        } else {
          _unknown = next.unknown;
        }
      });
    } catch (_) {
      if (mounted) {
        setState(() {
          _unknown = true;
        });
      }
    } finally {
      _loading = false;
    }
  }

  Future<void> _send() async {
    if (!_canSend || !_validPrompt(_composer.text.trim())) return;
    final body = _composer.text.trim();
    final id = _nonce();
    setState(() {
      _requestId = id;
      _body = body;
      _sending = true;
    });
    try {
      await widget.client.submit(id, body);
      if (mounted && _composer.text.trim() == body) _composer.clear();
    } catch (_) {
      if (mounted) setState(() => _unknown = true);
    } finally {
      if (mounted) {
        setState(() => _sending = false);
        unawaited(_refresh());
      }
    }
  }

  KeyEventResult _key(FocusNode _, KeyEvent event) {
    final pressed = HardwareKeyboard.instance.logicalKeysPressed;
    if (event is KeyDownEvent &&
        event.logicalKey == LogicalKeyboardKey.enter &&
        !textInputOwnsComposition(_composer.value, event, pressed) &&
        (HardwareKeyboard.instance.isMetaPressed ||
            HardwareKeyboard.instance.isShiftPressed)) {
      unawaited(_send());
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final status = _unknown
        ? '连接或结果待确认'
        : _sending || _requestId != null || (_snapshot?.busy ?? false)
        ? '正在等待本机模型'
        : _snapshot?.ready == true
        ? '本机已连接'
        : _snapshot?.completed == true
        ? '本次测试已完成'
        : '正在确认本机连接';
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
              decoration: BoxDecoration(
                border: Border(
                  bottom: BorderSide(color: colors.outlineVariant),
                ),
              ),
              child: Row(
                children: [
                  Icon(Icons.memory_outlined, color: colors.primary),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('本机对话', style: text.titleMedium),
                        Text(
                          'Qwen · 0.5B / 本机 · 单次对话验证',
                          style: text.bodySmall?.copyWith(
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Flexible(
                    child: Text(
                      status,
                      style: text.bodySmall,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  const SizedBox(width: 8),
                  IconButton(
                    onPressed: () => unawaited(_refresh()),
                    tooltip: '重新读取记录',
                    icon: const Icon(Icons.refresh),
                  ),
                ],
              ),
            ),
            Expanded(
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 760),
                  child: (_snapshot?.messages.isEmpty ?? true)
                      ? Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(
                              Icons.chat_bubble_outline,
                              size: 38,
                              color: colors.onSurfaceVariant,
                            ),
                            const SizedBox(height: 14),
                            Text('开始一段本机对话', style: text.titleLarge),
                            const SizedBox(height: 8),
                            Text('模型仅在本机运行，本次仅发送一条消息。', style: text.bodySmall),
                          ],
                        )
                      : ListView.separated(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 24,
                            vertical: 28,
                          ),
                          itemCount: _snapshot!.messages.length,
                          separatorBuilder: (_, _) =>
                              const SizedBox(height: 22),
                          itemBuilder: (context, index) {
                            final m = _snapshot!.messages[index];
                            return Column(
                              crossAxisAlignment: m.role == 'user'
                                  ? CrossAxisAlignment.end
                                  : CrossAxisAlignment.start,
                              children: [
                                Text(
                                  m.role == 'user' ? '你' : 'Qwen · 本机生成',
                                  style: text.labelMedium?.copyWith(
                                    color: colors.onSurfaceVariant,
                                  ),
                                ),
                                const SizedBox(height: 8),
                                Container(
                                  padding: const EdgeInsets.all(14),
                                  decoration: BoxDecoration(
                                    color: m.role == 'user'
                                        ? colors.surfaceContainerLow
                                        : colors.surface,
                                    borderRadius: BorderRadius.circular(12),
                                  ),
                                  child: Text(m.body, style: text.bodyLarge),
                                ),
                              ],
                            );
                          },
                        ),
                ),
              ),
            ),
            Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 760),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 8, 20, 18),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (_unknown)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 10),
                          child: Text(
                            '保留原请求，仅重新读取记录；不会自动发送。',
                            style: text.bodySmall?.copyWith(
                              color: colors.error,
                            ),
                          ),
                        ),
                      if (_requestId != null && _body != null)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 10),
                          child: Text(
                            '等待确认：$_body',
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: text.bodySmall,
                          ),
                        ),
                      DecoratedBox(
                        decoration: BoxDecoration(
                          color: colors.surfaceContainerLow,
                          border: Border.all(color: colors.outlineVariant),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.all(12),
                          child: Column(
                            children: [
                              Focus(
                                onKeyEvent: _key,
                                child: TextField(
                                  key: const ValueKey('real-preview-composer'),
                                  controller: _composer,
                                  minLines: 2,
                                  maxLines: 5,
                                  // Keep the macOS text-field accessibility
                                  // role stable across pending/readback. A
                                  // readOnly/disabled flip can trigger the
                                  // Flutter 3.50.1 AX bridge selector crash.
                                  // Sending, not editing, is fenced above.
                                  inputFormatters: [
                                    // Reject text mutations while the submitted
                                    // immutable intent is pending/terminal,
                                    // without changing native AX text roles.
                                    TextInputFormatter.withFunction(
                                      (oldValue, newValue) =>
                                          _requestId != null ||
                                              (_snapshot?.busy ?? false) ||
                                              (_snapshot?.completed ?? false) ||
                                              (_snapshot?.unknown ?? false)
                                          ? oldValue
                                          : newValue,
                                    ),
                                    FilteringTextInputFormatter.deny(
                                      RegExp(r'[\x00-\x1f\x7f]'),
                                    ),
                                  ],
                                  decoration: const InputDecoration(
                                    hintText: '向本机模型提问…',
                                    border: InputBorder.none,
                                    enabledBorder: InputBorder.none,
                                    focusedBorder: InputBorder.none,
                                  ),
                                ),
                              ),
                              Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      _snapshot?.completed == true
                                          ? '单次验证已完成，不会再次发送'
                                          : _requestId != null
                                          ? '原请求已保留，等待确认'
                                          : '⇧↵ 或 ⌘↵ 发送 · 单行，最多 512 字节',
                                      style: text.bodySmall,
                                    ),
                                  ),
                                  ValueListenableBuilder<TextEditingValue>(
                                    valueListenable: _composer,
                                    builder: (_, value, _) => IconButton.filled(
                                      key: const ValueKey('real-preview-send'),
                                      tooltip: '发送 · ⇧↵ / ⌘↵',
                                      onPressed:
                                          _canSend &&
                                              _validPrompt(value.text.trim())
                                          ? () => unawaited(_send())
                                          : null,
                                      icon: const Icon(Icons.arrow_upward),
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
