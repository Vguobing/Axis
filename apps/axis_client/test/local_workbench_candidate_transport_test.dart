import 'dart:convert';
import 'dart:io';

import 'package:axis_client/axis_api.dart';
import 'package:axis_client/local_workbench_candidate.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('candidate requires verified instance and exact wire POST; never sends to replacement instance', () async {
    final token = 'T' * 43,
        journal = 'b' * 64,
        first = 'a' * 64,
        next = 'c' * 64;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final api = AxisApi('http://127.0.0.1:${server.port}');
    addTearDown(() async {
      api.close();
      await server.close(force: true);
    });
    var instance = first;
    int posts = 0;
    String sign(String data) =>
        Hmac(sha256, utf8.encode(token)).convert(utf8.encode(data)).toString();
    final runtime = sign('axis/runtime-identity/v1');
    const sid = 'fixture-session',
        key = 'fixture_request12345',
        body = 'first\nsecond';
    server.listen((req) async {
      final path = req.uri.path;
      Json result;
      if (path == '/api/health') {
        expect(req.headers.value('authorization'), isNull);
        result = {
          'mode': candidateHealthMode,
          'protocol': 1,
          'capabilities': [
            'host-proof-v1',
            'journal-proof-v1',
            candidateCapability,
          ],
        };
      } else if (path == '/api/host/identity') {
        expect(req.headers.value('authorization'), isNull);
        final nonce = req.uri.queryParameters['challenge']!;
        final parts = [runtime, instance, server.port.toString(), nonce];
        result = {
          'runtimeId': runtime,
          'instanceId': instance,
          'journalId': journal,
          'port': server.port,
          'nonce': nonce,
          'proof': sign(['axis/host-proof/v1', ...parts].join('\n')),
          'journalProof': sign(
            ['axis/journal-proof/v1', ...parts, journal].join('\n'),
          ),
        };
      } else {
        expect(req.headers.value('authorization'), 'Bearer $token');
        expect(req.headers.value('x-axis-journal-id'), journal);
        expect(req.contentLength, greaterThan(0));
        expect(req.headers.value('transfer-encoding'), isNull);
        expect(req.headers.contentType!.mimeType, 'application/json');
        final payload = jsonDecode(await utf8.decoder.bind(req).join());
        if (path == '/api/sessions/$sid/messages') {
          posts++;
          expect(payload, {'body': body, 'requestId': key});
          req.response.statusCode = 202;
          result = {
            'state': 'pending',
            'sessionId': sid,
            'requestId': key,
            'messageId': 'user',
          };
        } else {
          expect(path, '/api/recovery/lookup');
          expect(payload, {
            'type': 'workspace',
            'kind': 'message',
            'target': sid,
            'requestId': key,
            'digest': candidatePayloadDigest(body),
          });
          result = {'state': 'not_recorded'};
        }
      }
      req.response.headers.contentType = ContentType.json;
      req.response.write(jsonEncode(result));
      await req.response.close();
    });
    expect(api.localCandidateAvailable, false);
    await api.verifyAdminHost(token, await api.health());
    api.setToken(token);
    expect(api.localCandidateAvailable, true);
    expect((await api.candidateSubmit(sid, body, key)).state, 'pending');
    expect(
      (await api.candidateLookup(sid, key, candidatePayloadDigest(body))).state,
      'not_recorded',
    );
    instance = next;
    await expectLater(
      api.candidateSubmit(sid, body, key),
      throwsFormatException,
    );
    expect(api.localCandidateAvailable, false);
    expect(posts, 1);
  });
}
