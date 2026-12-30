// Pure cross-language fixture, reads only synthetic JSON from stdin.
import 'dart:convert';
import 'dart:io';

import 'package:axis_client/wan_scope_contract.dart';

Future<void> main() async {
  final input = jsonDecode(await stdin.transform(utf8.decoder).join()) as Map;
  final results = <Object?>[];
  for (final t in input['cases'] as List) {
    try {
      final policy = t['policy'],
          scope = t['scope'],
          raw = t['raw'],
          now = t['now'] as int;
      switch (t['operation']) {
        case 'scope':
          results.add(expectedWANInnerDNS(scope, policy));
        case 'device':
          final bytes = wanDeviceTranscript(scope, policy, raw, now: now);
          results.add([base64Encode(bytes), wanTranscriptDigest(bytes)]);
        case 'outer':
          final bytes = wanRelayRegistrationTranscript(policy, raw, now: now);
          results.add([
            base64Encode(bytes),
            wanRelayRegistrationMAC(policy, raw, t['key'], now: now),
          ]);
        default:
          throw const FormatException('unsupported');
      }
    } catch (_) {
      results.add('denied');
    }
  }
  stdout.writeln(jsonEncode(results));
}
