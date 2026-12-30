// Typed fixed local native QA protocol. Not a general inference API.
import 'dart:convert';

import 'package:crypto/crypto.dart';

typedef NativeQAHostScope = ({
  String runtimeId,
  String instanceId,
  int port,
  String journalId,
});

enum NativeQAAction { status, prepare, start, ticket, cancel }

bool nativeQAHex(Object? x) =>
    x is String && x.length == 64 && RegExp(r'^[0-9a-f]{64}$').hasMatch(x);
bool _uuid(Object? x) =>
    x is String &&
    x.length == 36 &&
    RegExp(
      r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
    ).hasMatch(x);
bool _exact(Map<String, dynamic> v, List<String> keys) =>
    v.length == keys.length && keys.every(v.containsKey);
Never _invalid() =>
    throw const FormatException('Native QA protocol unavailable');
const nativeQAModel = 'qwen2.5-coder:0.5b-instruct-q4_k_m';
const nativeQAModelDigest =
    '1d9614638d18024d0fbb36575a15f1302a3adf044df10345688ec4f6e1c4ff32';
const nativeQAModelBytes = 491400064;
final nativeQAInputDigest = sha256
    .convert(utf8.encode('Return only the integer: 17 + 25 = ?'))
    .toString();

class NativeQABinding {
  final NativeQAHostScope host;
  final String projectId, sessionId, requestId, approvalId, manifestDigest;
  NativeQABinding({
    required this.host,
    required this.projectId,
    required this.sessionId,
    required this.requestId,
    required this.approvalId,
    required this.manifestDigest,
  }) {
    if (!nativeQAHex(host.runtimeId) ||
        !nativeQAHex(host.instanceId) ||
        !nativeQAHex(host.journalId) ||
        host.port < 1024 ||
        host.port > 65535 ||
        !_uuid(projectId) ||
        !_uuid(sessionId) ||
        ![requestId, approvalId, manifestDigest].every(nativeQAHex)) {
      _invalid();
    }
  }
  Map<String, dynamic> params(NativeQAAction action) => {
    'actorId': 'host-admin',
    'projectId': projectId,
    'sessionId': sessionId,
    'requestId': requestId,
    'approvalId': approvalId,
    'manifestDigest': manifestDigest,
    if (action != NativeQAAction.status) 'confirm': true,
  };
  Map<String, dynamic> get scope => {
    'journalId': host.journalId,
    'runtimeId': host.runtimeId,
    'instanceId': host.instanceId,
    'actorId': 'host-admin',
    'projectId': projectId,
    'sessionId': sessionId,
    'requestId': requestId,
    'approvalId': approvalId,
    'engineId': 'llama-cpp-local',
    'modelId': nativeQAModel,
    'modelDigest': nativeQAModelDigest,
    'modelBytes': nativeQAModelBytes,
    'inputDigest': nativeQAInputDigest,
    'manifestDigest': manifestDigest,
  };
  Map<String, dynamic> signed(
    NativeQAAction action,
    String token,
    String nonce,
    int now,
  ) {
    if (!nativeQAHex(nonce) ||
        now <= 0 ||
        token.length != 43 ||
        !RegExp(r'^[A-Za-z0-9_-]{43}$').hasMatch(token)) {
      _invalid();
    }
    final p = params(action);
    final mac = Hmac(sha256, utf8.encode(token))
        .convert(
          utf8.encode(
            jsonEncode([
              'axis/native-model-qa-control/v1',
              host.runtimeId,
              host.instanceId,
              host.port,
              host.journalId,
              nonce,
              now,
              action.name,
              [
                'actorId',
                'projectId',
                'sessionId',
                'requestId',
                'approvalId',
                'manifestDigest',
              ].map((k) => p[k]).toList(),
              action != NativeQAAction.status,
            ]),
          ),
        )
        .toString();
    return {
      'runtimeId': host.runtimeId,
      'instanceId': host.instanceId,
      'port': host.port,
      'journalId': host.journalId,
      'nonce': nonce,
      'issuedAt': now,
      'action': action.name,
      'params': p,
      'proof': mac,
    };
  }
}

class NativeQATicket {
  final NativeQABinding binding;
  final String bundleId;
  final List<String> args;
  final int expiresAt;
  NativeQATicket._(this.binding, this.bundleId, this.args, this.expiresAt);
  factory NativeQATicket.parse(
    Map<String, dynamic> raw,
    NativeQABinding b, {
    int? now,
  }) {
    final at = now ?? DateTime.now().millisecondsSinceEpoch;
    final id = raw['bundleId'],
        args = raw['args'],
        scope = raw['scope'],
        expiry = raw['expiresAt'];
    const prefix = 'com.axis.qa.localmodel.light-fixed.';
    if (!_exact(raw, [
          'bundleId',
          'manifestDigest',
          'args',
          'scope',
          'expiresAt',
        ]) ||
        id is! String ||
        !id.startsWith(prefix) ||
        !_uuid(id.substring(prefix.length)) ||
        raw['manifestDigest'] != b.manifestDigest ||
        scope is! Map<String, dynamic> ||
        !_exact(scope, b.scope.keys.toList()) ||
        scope['modelBytes'] is! int ||
        b.scope.entries.any((e) => scope[e.key] != e.value) ||
        expiry is! int ||
        expiry <= at ||
        expiry - at > 120000 ||
        args is! List ||
        args.length != 6 ||
        args.any((x) => x is! String)) {
      _invalid();
    }
    final a = args.cast<String>();
    for (final p in a.take(4)) {
      final n = int.tryParse(p);
      if (n == null || n < 1024 || n > 65535 || n.toString() != p) _invalid();
    }
    if (a[4].length !=
            '/private/tmp/axis-offline-probe.XXXXXX/proxy.sock'.length ||
        !RegExp(
          r'^/private/tmp/axis-offline-probe\.[A-Za-z0-9]{6}/proxy\.sock$',
        ).hasMatch(a[4]) ||
        !nativeQAHex(a[5])) {
      _invalid();
    }
    return NativeQATicket._(b, id, List.unmodifiable(a), expiry);
  }
  Map<String, dynamic> toNative() => {
    'bundleId': bundleId,
    'manifestDigest': binding.manifestDigest,
    'args': args,
    'scope': binding.scope,
    'expiresAt': expiresAt,
  };
}

class NativeQAReceipt {
  final String technical, quality;
  final int? generated;
  final bool? eog, utf8;
  final String? answerClass;
  NativeQAReceipt._(
    this.technical,
    this.quality,
    this.generated,
    this.eog,
    this.utf8,
    this.answerClass,
  );
  factory NativeQAReceipt.parse(Map<String, dynamic> raw) {
    final t = raw['technical'],
        q = raw['quality'],
        n = raw['generated'],
        e = raw['eog'],
        u = raw['utf8'],
        c = raw['answerClass'];
    if (!_exact(raw, [
          'source',
          'technical',
          'quality',
          'reason',
          'generated',
          'eog',
          'utf8',
          'answerClass',
          'published',
        ]) ||
        raw['source'] != 'disposable_native_qa_controller' ||
        raw['published'] != false ||
        ![
          'not_recorded',
          'prepared',
          'starting',
          'dispatch_committed',
          'not_dispatched',
          'unknown',
          'completed',
        ].contains(t) ||
        !['not_evaluated', 'pass', 'fail'].contains(q) ||
        (raw['reason'] != null &&
            ![
              'approved_fixture',
              'start_requested',
              'claimed',
              'exact_answer',
              'quality_failed',
              'start_unconfirmed_before_claim',
              'start_unconfirmed',
              'cancel_requested',
              'host_closed',
              'response_interrupted',
              'unexpected_local_traffic',
              'deadline_unknown',
              'receipt_or_scope_unknown',
              'manifest_changed_or_scope_unknown',
              'setup_or_claim_unknown',
            ].contains(raw['reason']))) {
      _invalid();
    }
    if (t == 'completed') {
      if (n is! int ||
          n < 1 ||
          n > 32 ||
          e is! bool ||
          u is! bool ||
          ![
            'exact42',
            'other_integer',
            'contains42',
            'other',
            'empty',
            'invalid_utf8',
          ].contains(c) ||
          (e && n == 32) ||
          (!e && n != 32) ||
          ((!u) != (c == 'invalid_utf8')) ||
          (q == 'pass' && !(e && u && c == 'exact42')) ||
          (q == 'fail' && e && u && c == 'exact42') ||
          q == 'not_evaluated' ||
          raw['reason'] != (q == 'pass' ? 'exact_answer' : 'quality_failed')) {
        _invalid();
      }
    } else if (q != 'not_evaluated' ||
        n != null ||
        e != null ||
        u != null ||
        c != null) {
      _invalid();
    }
    return NativeQAReceipt._(
      t as String,
      q as String,
      n as int?,
      e as bool?,
      u as bool?,
      c as String?,
    );
  }
}

class NativeQAResponse {
  final NativeQAReceipt receipt;
  final NativeQATicket? ticket;
  NativeQAResponse._(this.receipt, this.ticket);
  factory NativeQAResponse.parse(
    Map<String, dynamic> raw,
    NativeQABinding binding,
    NativeQAAction action,
  ) {
    final scope = raw['scope'], r = raw['receipt'];
    if (!_exact(raw, [
          'version',
          'scope',
          'receipt',
          if (action == NativeQAAction.ticket) 'ticket',
        ]) ||
        raw['version'] is! int ||
        raw['version'] != 1 ||
        scope is! Map<String, dynamic> ||
        !_exact(scope, ['runtimeId', 'instanceId', 'port', 'journalId']) ||
        scope['runtimeId'] != binding.host.runtimeId ||
        scope['instanceId'] != binding.host.instanceId ||
        scope['port'] is! int ||
        scope['port'] != binding.host.port ||
        scope['journalId'] != binding.host.journalId ||
        r is! Map<String, dynamic>) {
      _invalid();
    }
    final receipt = NativeQAReceipt.parse(r);
    if ((action == NativeQAAction.prepare && receipt.technical != 'prepared') ||
        (action == NativeQAAction.start &&
            receipt.technical != 'dispatch_committed') ||
        (action == NativeQAAction.cancel &&
            ![
              'unknown',
              'not_dispatched',
              'completed',
            ].contains(receipt.technical))) {
      _invalid();
    }
    if (action != NativeQAAction.ticket) {
      return NativeQAResponse._(receipt, null);
    }
    final t = raw['ticket'];
    if (t is! Map<String, dynamic> ||
        receipt.technical != 'dispatch_committed') {
      _invalid();
    }
    return NativeQAResponse._(receipt, NativeQATicket.parse(t, binding));
  }
}
