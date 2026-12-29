import 'dart:io';

import 'package:axis_client/axis_api.dart';

void check(bool value, String description) {
  if (!value) throw StateError(description);
}

Future<void> main(List<String> args) async {
  if (args.length != 2) {
    throw ArgumentError('Pass loopback address and private temp token file');
  }
  final admin = AxisApi(args[0]), phone = AxisApi(args[0]);
  AxisApi? reconnect;
  try {
    admin.setToken(File(args[1]).readAsStringSync());
    check((await admin.health())['protocol'] == 1, 'protocol');
    final demo = await admin.createDemo();
    final acts = (demo['actions'] as List).cast<Json>(),
        a = acts[0],
        b = acts[1];
    final invite = await admin.createPairCode();
    final credentials = await phone.request(
      'POST',
      '/api/pair',
      auth: false,
      data: {'code': invite['code'], 'name': 'Dart transport test'},
    );
    phone.setToken(credentials['token'] as String);
    final phoneState = await phone.state();
    check(phoneState['device']['role'] == 'approver', 'paired role');
    check(
      (await phone.decide(a, 'reject', newDecisionId()))['effectCount'] == 0,
      'A reject must execute zero',
    );
    final key = newDecisionId();
    check(
      (await phone.decide(b, 'approve', key))['effectCount'] == 1,
      'B approve executes one',
    );
    phone.close();
    reconnect = AxisApi(args[0]);
    reconnect.setToken(credentials['token'] as String);
    final result = await reconnect.decide(b, 'approve', key);
    check(
      result['replayed'] == true && result['effectCount'] == 1,
      'reconnect replay still one',
    );
    final snapshot = await admin.state(), second = await reconnect.state();
    check(snapshot['sequence'] == second['sequence'], 'host sequence agrees');
    final actual = (snapshot['actions'] as List).cast<Json>();
    check(
      actual.firstWhere((v) => v['id'] == a['id'])['status'] == 'rejected',
      'A final rejected',
    );
    check(
      actual.firstWhere((v) => v['id'] == b['id'])['status'] == 'succeeded',
      'B final succeeded',
    );
    check(
      actual.firstWhere((v) => v['id'] == b['id'])['effectCount'] == 1,
      'B journal only one',
    );
    stdout.writeln(
      'Dart transport -> Node SQLite host: PASS (A=0, B=1, replay=1, same sequence)',
    );
  } finally {
    admin.close();
    phone.close();
    reconnect?.close();
  }
}
