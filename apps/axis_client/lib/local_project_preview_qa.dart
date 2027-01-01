// Dedicated QA-only verifier. No ordinary AxisHome, credential bookmarks,
// arbitrary endpoint, mutations, network proxy, model, remote or real journal.
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';

import 'local_project_preview_flow.dart';

final class LocalPreviewQAScope {
  LocalPreviewQAScope._(
    this.runtime,
    this.instance,
    this.journal,
    this.port,
    this.project,
    this.session,
  );
  final String runtime, instance, journal, project, session;
  final int port;
  static LocalPreviewQAScope? parse(Object? raw) {
    if (raw is! Map || raw.length != 6) return null;
    bool hex(Object? s) =>
        s is String && RegExp(r'^[0-9a-f]{64}$').stringMatch(s) == s;
    final r = raw['runtimeId'],
        i = raw['instanceId'],
        j = raw['journalId'],
        p = raw['port'],
        project = raw['projectId'],
        session = raw['sessionId'];
    if (!hex(r) ||
        !hex(i) ||
        !hex(j) ||
        p is! int ||
        p < 1024 ||
        p > 65535 ||
        project is! String ||
        session is! String ||
        !validLocalProjectUuid(project) ||
        !validLocalProjectUuid(session)) {
      return null;
    }
    return LocalPreviewQAScope._(
      r as String,
      i as String,
      j as String,
      p,
      project,
      session,
    );
  }

  Map<String, Object> get dto => {
    'runtimeId': runtime,
    'instanceId': instance,
    'journalId': journal,
    'port': port,
    'projectId': project,
    'sessionId': session,
  };
}

final class LocalPreviewQAVerifier {
  LocalPreviewQAVerifier(this.scope, this._token);
  final LocalPreviewQAScope scope;
  final String _token;
  final _random = Random.secure();
  String _mac(String value) =>
      Hmac(sha256, utf8.encode(_token)).convert(utf8.encode(value)).toString();
  bool _matches(String expected, Object? actual) {
    if (actual is! String || actual.length != expected.length) return false;
    var diff = 0;
    for (var i = 0; i < expected.length; i++) {
      diff |= expected.codeUnitAt(i) ^ actual.codeUnitAt(i);
    }
    return diff == 0;
  }

  Future<Map<String, dynamic>> _get(
    HttpClient client,
    String path, {
    String? stateNonce,
  }) async {
    final uri = Uri.parse('http://127.0.0.1:${scope.port}$path');
    final req = await client.getUrl(uri).timeout(const Duration(seconds: 3));
    req.followRedirects = false;
    if (stateNonce != null) {
      req.headers.set('Authorization', 'Bearer $_token');
      req.headers.set('X-Axis-Journal-Id', scope.journal);
      req.headers.set('X-Axis-QA-Nonce', stateNonce);
    }
    final res = await req.close().timeout(const Duration(seconds: 3));
    if (res.statusCode != 200) throw const FormatException('QA proof denied');
    final bytes = <int>[];
    await for (final part in res.timeout(const Duration(seconds: 3))) {
      if (bytes.length + part.length > 16384) {
        throw const FormatException('QA response limit');
      }
      bytes.addAll(part);
    }
    final result = jsonDecode(utf8.decode(bytes));
    if (result is! Map<String, dynamic>) {
      throw const FormatException('QA response');
    }
    return result;
  }

  Future<bool> verify() async {
    // Before even opening a socket, reject any token not bound to synthetic
    // runtime identity in the signed native manifest.
    if (RegExp(r'^[A-Za-z0-9_-]{43}$').stringMatch(_token) != _token ||
        !_matches(scope.runtime, _mac('axis/runtime-identity/v1'))) {
      return false;
    }
    final client = HttpClient()
      ..findProxy = ((_) => 'DIRECT')
      ..connectionTimeout = const Duration(seconds: 3);
    try {
      final nonce = List.generate(
        32,
        (_) => _random.nextInt(256).toRadixString(16).padLeft(2, '0'),
      ).join();
      final identity = await _get(
        client,
        '/api/host/identity?challenge=$nonce',
      );
      if (identity.length != 7 ||
          identity['runtimeId'] != scope.runtime ||
          identity['instanceId'] != scope.instance ||
          identity['journalId'] != scope.journal ||
          identity['port'] != scope.port ||
          identity['nonce'] != nonce ||
          !_matches(
            _mac(
              [
                'axis/host-proof/v1',
                scope.runtime,
                scope.instance,
                '${scope.port}',
                nonce,
              ].join('\n'),
            ),
            identity['proof'],
          ) ||
          !_matches(
            _mac(
              [
                'axis/journal-proof/v1',
                scope.runtime,
                scope.instance,
                '${scope.port}',
                nonce,
                scope.journal,
              ].join('\n'),
            ),
            identity['journalProof'],
          )) {
        return false;
      }
      final state = await _get(
        client,
        '/api/state?sessionId=${scope.session}',
        stateNonce: nonce,
      );
      final w = state['workbench'], device = state['device'];
      return state.length == 3 &&
          _matches(
            _mac(
              [
                'axis/local-preview-qa-state/v1',
                scope.runtime,
                scope.instance,
                scope.journal,
                '${scope.port}',
                scope.project,
                scope.session,
                nonce,
              ].join('\n'),
            ),
            state['stateProof'],
          ) &&
          device is Map &&
          device.length == 2 &&
          device['id'] == 'host-admin' &&
          device['role'] == 'admin' &&
          w is Map &&
          w.length == 4 &&
          w['mode'] == 'axis-local-preview-qa-v1' &&
          w['selectedSessionId'] == scope.session &&
          w['projects'] is List &&
          (w['projects'] as List).length == 1 &&
          w['projects'][0] is Map &&
          w['projects'][0].length == 1 &&
          w['projects'][0]['id'] == scope.project &&
          w['sessions'] is List &&
          (w['sessions'] as List).length == 1 &&
          w['sessions'][0] is Map &&
          w['sessions'][0].length == 2 &&
          w['sessions'][0]['id'] == scope.session &&
          w['sessions'][0]['projectId'] == scope.project;
    } catch (_) {
      return false;
    } finally {
      client.close(force: true);
    }
  }
}
