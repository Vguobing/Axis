import 'dart:convert';
import 'dart:io';

import 'package:axis_client/real_local_preview.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

const digest =
    '1d9614638d18024d0fbb36575a15f1302a3adf044df10345688ec4f6e1c4ff32';
const rid = 'fixture_request_1234';
void main() {
  test(
    'exact loopback contract fixture: proof and POST headers, no model',
    () async {
      final token = 'T' * 43, journal = 'a' * 64, instance = 'b' * 64;
      String sign(String data) => Hmac(
        sha256,
        utf8.encode(token),
      ).convert(utf8.encode(data)).toString();
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final client = LoopbackRealPreviewClient(
        RealPreviewScope(
          origin: 'http://127.0.0.1:${server.port}',
          token: token,
          journalId: journal,
          instanceId: instance,
          sessionId: 's',
          projectId: 'p',
        ),
      );
      addTearDown(() async {
        client.close();
        await server.close(force: true);
      });
      int posts = 0;
      bool forged = false;
      final runtime = sign('axis/runtime-identity/v1');
      server.listen((req) async {
        final url = req.uri.path;
        final preview = {
          'state': 'ready',
          'modelId': realLocalModelId,
          'modelDigest': digest,
          'singleTurn': true,
          'productionAllowed': false,
        };
        Map<String, dynamic> data;
        if (url == '/api/health') {
          expect(req.headers.value('authorization'), isNull);
          data = {
            'mode': 'real-local-preview',
            'capabilities': [
              'real-local-preview-v1',
              'host-proof-v1',
              'journal-proof-v1',
            ],
          };
        } else if (url == '/api/host/identity') {
          expect(req.headers.value('authorization'), isNull);
          final nonce = req.uri.queryParameters['challenge']!;
          final parts = [runtime, instance, server.port.toString(), nonce];
          data = {
            'runtimeId': runtime,
            'instanceId': forged ? 'c' * 64 : instance,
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
          if (url == '/api/local-preview/status') {
            data = {
              ...preview,
              'modelCalls': 0,
              'runtime': {
                'mode': 'trusted-local-qa-preview',
                'model': realLocalModelId,
                'weightSha256': digest,
                'localOnlyFlagObserved': true,
                'ownedLoopbackObserved': true,
                'importedBlobVerified': true,
                'productionAllowed': false,
              },
            };
          } else if (url == '/api/state') {
            data = {
              'workbench': {
                'mode': 'real-local-preview',
                'selectedSessionId': 's',
                'sessions': [
                  {'id': 's', 'projectId': 'p'},
                ],
                'messages': [],
                'modelCalls': 0,
                'preview': preview,
              },
            };
          } else if (url == '/api/sessions/s/messages') {
            posts++;
            expect(req.headers.value('content-type'), 'application/json');
            expect(req.contentLength, greaterThan(0));
            expect(req.headers.value('transfer-encoding'), isNull);
            expect(jsonDecode(await utf8.decoder.bind(req).join()), {
              'requestId': rid,
              'body': 'fixture prompt',
            });
            req.response.statusCode = 202;
            data = {
              'state': 'pending',
              'sessionId': 's',
              'messageId': 'u',
              'requestId': rid,
            };
          } else {
            data = {'state': 'not_recorded'};
          }
        }
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode(data));
        await req.response.close();
      });
      expect((await client.refresh()).ready, true);
      await client.submit(rid, 'fixture prompt');
      expect(posts, 1);
      expect(
        await client.receipt(rid, 'fixture prompt'),
        PreviewReceipt.notRecorded,
      );
      forged = true;
      await expectLater(
        client.submit(rid, 'fixture prompt'),
        throwsFormatException,
      );
      expect(posts, 1);
    },
  );
}
