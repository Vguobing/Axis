import 'dart:io';

import 'package:axis_client/axis_api.dart';

Future<void> main() async {
  // Only the Node fixture-generated temporary credential is supplied. No
  // actual user token, file, network host or provider is accessed.
  final token = Platform.environment['AXIS_QA_LOCAL_TOKEN']!;
  final real = AxisApi(Platform.environment['AXIS_QA_REAL_HOST']!);
  final fake = AxisApi(Platform.environment['AXIS_QA_FAKE_HOST']!);
  try {
    final health = await real.health();
    await real.verifyAdminHost(token, health);
    real.setToken(token);
    final state = await real.state();
    if (state['device']?['role'] != 'admin') {
      throw StateError('admin sync failed');
    }
    try {
      await fake.verifyAdminHost(token, await fake.health());
      throw StateError('fake listener identity incorrectly accepted');
    } on AxisApiError catch (e) {
      if (e.code != 'unverified_host') rethrow;
    }
    stdout.writeln(
      'Dart managed identity: valid host sync and fake host rejected before bearer',
    );
    if (Platform.environment['AXIS_QA_REBIND'] == 'yes') {
      stdout.writeln('QA_READY_FOR_REBIND');
      await stdin.first;
      try {
        await real.state();
        throw StateError('rebound hostile listener incorrectly accepted');
      } on AxisApiError catch (e) {
        if (e.code != 'unverified_host') rethrow;
      }
      stdout.writeln(
        'Dart managed identity: replacement listener rejected before bearer',
      );
    }
  } finally {
    real.close();
    fake.close();
  }
}
