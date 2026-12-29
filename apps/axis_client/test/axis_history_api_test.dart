import 'dart:convert';
import 'dart:io';

import 'package:axis_client/axis_api.dart';
import 'package:flutter_test/flutter_test.dart';

Json message(int seq, [String session = 's1']) => {
  'seq': seq,
  'id': 'msg-$session-$seq',
  'sessionId': session,
  'role': 'user',
  'body': 'Synthetic $session message $seq',
  'createdAt': 1700000000000,
  'actionId': null,
};
List<Json> range(int a, int b, [String session = 's1']) => [
  for (var i = a; i <= b; i++) message(i, session),
];

Json rawPage(String session, List<Json> records, bool more) => {
  'sessionId': session,
  'messages': records,
  'hasMore': more,
  'nextBeforeSeq': more ? records.first['seq'] : null,
};

void main() {
  test('actual disposable loopback HTTP history uses exact authenticated route, rejects malformed and old hosts', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final api = AxisApi('http://127.0.0.1:${server.port}');
    api.setToken('synthetic-test-token');
    var n = 0;
    server.listen((request) async {
      n++;
      expect(request.method, 'GET');
      expect(
        request.uri.toString(),
        '/api/sessions/s1/history?beforeSeq=10&limit=2',
      );
      expect(
        request.headers.value('authorization'),
        'Bearer synthetic-test-token',
      );
      request.response.headers.contentType = ContentType.json;
      if (n == 3) request.response.statusCode = 404;
      request.response.write(
        jsonEncode(
          n == 1
              ? rawPage('s1', range(8, 9), true)
              : n == 2
              ? rawPage('s2', range(8, 9, 's2'), true)
              : {'error': 'not_found', 'message': 'Synthetic older host'},
        ),
      );
      await request.response.close();
    });
    try {
      final p = await api.history('s1', 10, 2);
      expect(p.messages.length, 2);
      await expectLater(api.history('s1', 10, 2), throwsFormatException);
      await expectLater(
        api.history('s1', 10, 2),
        throwsA(isA<AxisApiError>().having((e) => e.status, 'status', 404)),
      );
      await expectLater(api.history('../other', 10, 2), throwsFormatException);
      await expectLater(api.history('s1', 0, 2), throwsFormatException);
      await expectLater(api.history('s1', 10, 51), throwsFormatException);
      expect(n, 3);
    } finally {
      api.close();
      await server.close(force: true);
    }
  });
}
