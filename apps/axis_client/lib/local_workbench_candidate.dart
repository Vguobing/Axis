import 'dart:convert';

import 'package:crypto/crypto.dart';

const candidateModel = 'axis-qa-qwen:0.5b';
const candidateDigest =
    '1d9614638d18024d0fbb36575a15f1302a3adf044df10345688ec4f6e1c4ff32';
const candidateCapability = 'local-workbench-candidate-v1';
const candidateHealthMode = 'local-workbench-candidate';
typedef CandidateJson = Map<String, dynamic>;
final _id = RegExp(r'^[A-Za-z0-9_-]{1,128}$');
final _key = RegExp(r'^[A-Za-z0-9_-]{16,128}$');
bool _exact(CandidateJson data, Set<String> keys) =>
    data.length == keys.length && data.keys.toSet().containsAll(keys);
bool candidatePromptValid(String value) =>
    value.isNotEmpty &&
    value.trim() == value &&
    value.length <= 512 &&
    utf8.encode(value).length <= 2048 &&
    utf8.decode(utf8.encode(value)) == value &&
    !RegExp(
      r'[\x00-\x08\x0b\x0c\x0e-\x1f\x7f-\x9f\u202a-\u202e\u2066-\u2069\ufeff]',
    ).hasMatch(value);
String candidatePayloadDigest(String value) =>
    sha256.convert(utf8.encode(jsonEncode(value))).toString();

class CandidateWorkbenchState {
  const CandidateWorkbenchState._(
    this.state,
    this.canSend,
    this.projectId,
    this.sessionId,
    this.activeRequestId,
    this.provenance,
    this.messages,
  );
  final String state, projectId, sessionId;
  final bool canSend;
  final String? activeRequestId;
  final List<CandidateJson> provenance, messages;
  factory CandidateWorkbenchState.parse(CandidateJson snapshot) {
    if (snapshot['device'] is! CandidateJson ||
        snapshot['device']['id'] != 'host-admin' ||
        snapshot['device']['role'] != 'admin') {
      throw const FormatException('Candidate actor mismatch');
    }
    final wb = snapshot['workbench'];
    if (wb is! CandidateJson ||
        wb['mode'] != 'real-local-candidate' ||
        wb['messages'] is! List ||
        wb['sessions'] is! List ||
        wb['projects'] is! List ||
        wb['actions'] is! List ||
        (wb['actions'] as List).isNotEmpty ||
        (snapshot['actions'] is List &&
            (snapshot['actions'] as List).isNotEmpty)) {
      throw const FormatException('Wrong candidate workbench');
    }
    final c = wb['localCandidate'];
    if (c is! CandidateJson ||
        !_exact(c, {
          'state',
          'canSend',
          'modelId',
          'modelDigest',
          'projectId',
          'sessionId',
          'activeRequestId',
          'provenance',
        }) ||
        ![
          'ready',
          'pending',
          'unknown',
          'completed',
          'exhausted',
        ].contains(c['state']) ||
        c['canSend'] is! bool ||
        c['modelId'] != candidateModel ||
        c['modelDigest'] != candidateDigest ||
        c['projectId'] is! String ||
        !_id.hasMatch(c['projectId']) ||
        c['sessionId'] is! String ||
        !_id.hasMatch(c['sessionId']) ||
        c['sessionId'] != wb['selectedSessionId'] ||
        c['provenance'] is! List ||
        (c['activeRequestId'] != null &&
            (c['activeRequestId'] is! String ||
                !_key.hasMatch(c['activeRequestId']))) ||
        (['pending', 'unknown', 'exhausted'].contains(c['state']) &&
            c['canSend'] == true) ||
        (c['state'] == 'pending' && c['activeRequestId'] == null)) {
      throw const FormatException('Candidate state mismatch');
    }
    if (!(wb['sessions'] as List).any(
          (s) =>
              s is CandidateJson &&
              s['id'] == c['sessionId'] &&
              s['projectId'] == c['projectId'],
        ) ||
        !(wb['projects'] as List).any(
          (p) => p is CandidateJson && p['id'] == c['projectId'],
        )) {
      throw const FormatException('Candidate session mismatch');
    }
    final messages = (wb['messages'] as List).cast<CandidateJson>();
    final provenance = (c['provenance'] as List).cast<CandidateJson>();
    final messageIds = <String>{},
        replyIds = <String>{},
        requestIds = <String>{};
    int previousSeq = 0;
    for (var i = 0; i < messages.length; i++) {
      final m = messages[i];
      if (!_exact(m, {
            'id',
            'sessionId',
            'role',
            'body',
            'seq',
            'createdAt',
            'actionId',
          }) ||
          m['id'] is! String ||
          !_id.hasMatch(m['id']) ||
          !messageIds.add(m['id']) ||
          m['sessionId'] != c['sessionId'] ||
          m['body'] is! String ||
          m['role'] != (i.isEven ? 'user' : 'assistant') ||
          m['seq'] is! int ||
          m['seq'] <= previousSeq ||
          m['seq'] > 9007199254740991 ||
          m['createdAt'] is! int ||
          m['createdAt'] < 0 ||
          m['createdAt'] > 8640000000000000 ||
          m['actionId'] != null ||
          (i.isEven && !candidatePromptValid(m['body']))) {
        throw const FormatException('Candidate message mismatch');
      }
      previousSeq = m['seq'];
    }
    final paired = messages.length ~/ 2;
    final unpaired = messages.length.isOdd;
    final state = c['state'];
    if (messages.length > 16 ||
        provenance.length != paired ||
        wb['modelCalls'] != (unpaired ? null : paired) ||
        (!unpaired && wb['modelCalls'] is! int) ||
        (unpaired != (c['activeRequestId'] != null)) ||
        (state == 'ready' && messages.isNotEmpty) ||
        (state == 'pending' && !unpaired) ||
        (state == 'completed' && (unpaired || paired == 0 || paired >= 8)) ||
        (state == 'exhausted' && (unpaired || paired != 8))) {
      throw const FormatException('Candidate history/state mismatch');
    }
    for (final p in provenance) {
      if (!_exact(p, {
            'messageId',
            'requestId',
            'modelId',
            'modelDigest',
            'outputDigest',
            'generatedTokens',
            'doneReason',
            'source',
          }) ||
          p['messageId'] is! String ||
          !_id.hasMatch(p['messageId']) ||
          !replyIds.add(p['messageId']) ||
          p['requestId'] is! String ||
          !_key.hasMatch(p['requestId']) ||
          !requestIds.add(p['requestId']) ||
          p['source'] != 'local_ollama' ||
          p['modelId'] != candidateModel ||
          p['modelDigest'] != candidateDigest ||
          p['generatedTokens'] is! int ||
          p['generatedTokens'] < 1 ||
          p['generatedTokens'] > 128 ||
          !['stop', 'length'].contains(p['doneReason'])) {
        throw const FormatException('Candidate provenance mismatch');
      }
      final matching = messages.where(
        (m) => m['id'] == p['messageId'] && m['role'] == 'assistant',
      );
      if (matching.length != 1) {
        throw const FormatException('Missing verified reply');
      }
      final body = matching.single['body'] as String;
      if (body.trim().isEmpty ||
          RegExp(
            r'[\x00-\x08\x0b\x0c\x0e-\x1f\x7f-\x9f\u202a-\u202e\u2066-\u2069\ufeff]',
          ).hasMatch(body) ||
          utf8.decode(utf8.encode(body)) != body ||
          body.length > 2000 ||
          utf8.encode(body).length > 8192 ||
          p['outputDigest'] != sha256.convert(utf8.encode(body)).toString()) {
        throw const FormatException('Candidate digest mismatch');
      }
    }
    if (requestIds.contains(c['activeRequestId']) ||
        messages.any(
          (m) => m['role'] == 'assistant' && !replyIds.contains(m['id']),
        )) {
      throw const FormatException('Unverified assistant message');
    }
    return CandidateWorkbenchState._(
      c['state'],
      c['canSend'],
      c['projectId'],
      c['sessionId'],
      c['activeRequestId'],
      List.unmodifiable(provenance),
      List.unmodifiable(messages),
    );
  }
  bool confirms(CandidateReceipt receipt, String requestId, String digest) {
    if (receipt.state != 'committed' ||
        receipt.sessionId != sessionId ||
        receipt.requestId != requestId) {
      return false;
    }
    final userIndex = messages.indexWhere(
      (m) => m['id'] == receipt.messageId && m['role'] == 'user',
    );
    return userIndex >= 0 &&
        userIndex + 1 < messages.length &&
        messages[userIndex + 1]['role'] == 'assistant' &&
        messages[userIndex + 1]['id'] == receipt.replyId &&
        candidatePayloadDigest(messages[userIndex]['body']) == digest &&
        provenance.any(
          (p) =>
              p['messageId'] == receipt.replyId && p['requestId'] == requestId,
        );
  }
}

class CandidateReceipt {
  const CandidateReceipt._(
    this.state, {
    this.sessionId,
    this.messageId,
    this.requestId,
    this.replyId,
  });
  final String state;
  final String? sessionId, messageId, requestId, replyId;
  factory CandidateReceipt.parse(
    CandidateJson data,
    String target,
    String key, {
    bool submitted = false,
  }) {
    final state = data['state'];
    if (!submitted &&
        ['not_recorded', 'conflict'].contains(state) &&
        _exact(data, {'state'})) {
      return CandidateReceipt._(state);
    }
    final result = state == 'committed' ? data['result'] : data;
    if (result is! CandidateJson ||
        !['pending', 'unknown', 'committed'].contains(state) ||
        submitted && state == 'unknown' ||
        result['sessionId'] != target ||
        result['requestId'] != key ||
        result['messageId'] is! String ||
        !_id.hasMatch(result['messageId']) ||
        (state == 'committed' &&
            (result['replyId'] is! String ||
                !_id.hasMatch(result['replyId']) ||
                !_exact(data, {'state', 'result'}) ||
                !_exact(result, {
                  'sessionId',
                  'messageId',
                  'replyId',
                  'requestId',
                  'replayed',
                }) ||
                result['replayed'] != true)) ||
        (state != 'committed' &&
            !_exact(data, {'state', 'sessionId', 'messageId', 'requestId'}))) {
      throw const FormatException('Candidate receipt mismatch');
    }
    return CandidateReceipt._(
      state,
      sessionId: target,
      messageId: result['messageId'],
      requestId: key,
      replyId: state == 'committed' ? result['replyId'] : null,
    );
  }
}
