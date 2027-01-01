import 'dart:convert';
import 'dart:io';

import 'package:axis_client/local_project_preview_qa.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('actual isolated loopback HMAC host proves exact manifest scope and denies wrong token/scope', () async {
    final path = File('../../scripts/local-project-preview-qa-host.mjs')
        .absolute
        .path;
    final p = await Process.start('node', [path]);
    try {
      final line = await p.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .first
          .timeout(const Duration(seconds: 10));
      final ready = jsonDecode(line) as Map;
      expect(ready['ready'], true);
      final root = ready['root'] as String;
      expect(root, startsWith('/private/tmp/axis-local-preview-qa-'));
      final descriptor = jsonDecode(
        await File('$root/public-scope.json').readAsString(),
      ) as Map;
      final token = await File('$root/fixture-token').readAsString();
      final raw = descriptor['scope'] as Map;
      final scope = LocalPreviewQAScope.parse(raw)!;
      expect(await LocalPreviewQAVerifier(scope, token).verify(), isTrue);
      expect(await LocalPreviewQAVerifier(scope, 'wrong').verify(), isFalse);
      final changed = LocalPreviewQAScope.parse({
        ...raw,
        'instanceId': 'a' * 64,
      })!;
      expect(await LocalPreviewQAVerifier(changed, token).verify(), isFalse);
      final wrongProject = LocalPreviewQAScope.parse({
        ...raw,
        'projectId': '12345678-1234-4123-8123-123456789012',
      })!;
      expect(
        await LocalPreviewQAVerifier(wrongProject, token).verify(),
        isFalse,
      );
      expect(LocalPreviewQAScope.parse({...raw, 'path': '/synthetic'}), isNull);
      final client = HttpClient()..findProxy = (_) => 'DIRECT';
      try {
        final r = await (await client.postUrl(
          Uri.parse('http://127.0.0.1:${scope.port}/api/projects'),
        )).close();
        expect(r.statusCode, 403);
      } finally {
        client.close(force: true);
      }
    } finally {
      p.kill(ProcessSignal.sigterm);
      await p.exitCode.timeout(const Duration(seconds: 10));
    }
  });
}
