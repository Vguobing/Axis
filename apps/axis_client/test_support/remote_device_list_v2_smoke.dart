// Test-only actual Dart-to-Node loopback bridge. Token path points to a
// temporary generated fixture (never a user runtime credential).
import 'dart:io';

import 'package:axis_client/axis_api.dart';
import 'package:axis_client/remote_device_list_v2.dart';

Future<AxisApi> connect(String endpoint, String token) async {
  final api = AxisApi(endpoint);
  try {
    await api.verifyAdminHost(token, await api.health());
    api.setToken(token);
    return api;
  } catch (_) {
    api.close();
    rethrow;
  }
}

void check(bool condition) {
  if (!condition) throw StateError('Fixture assertion failed');
}

Future<void> denied(AxisApi api, String expected) async {
  try {
    await api.remoteDeviceAuthorizationsV2();
  } on AxisApiError catch (e) {
    check(e.code == expected);
    return;
  }
  throw StateError('Fixture unexpectedly allowed list');
}

Future<void> main(List<String> args) async {
  if (args.length != 4) throw StateError('Invalid test inputs');
  final token = File(args[0]).readAsStringSync().trim();
  final ready = await connect(args[1], token),
      disabled = await connect(args[2], token),
      unprepared = await connect(args[3], token);
  try {
    final result = await ready.remoteDeviceAuthorizationsV2();
    check(
      result.runtimeId == ready.verifiedRuntimeId &&
          result.journalId == ready.verifiedJournalId,
    );
    check(
      result.devices.length == 3 &&
          result.devices.map((x) => x.id).toSet().length == 3,
    );
    check(
      result.devices.map((x) => x.name).toSet().single == 'iPhone 15 Pro Max',
    );
    final legacy = result.devices.singleWhere((x) => x.enrollmentVersion == 1);
    final active = result.devices.singleWhere(
      (x) => x.lifecycle == RemoteAuthorizationLifecycle.active,
    );
    final revoked = result.devices.singleWhere(
      (x) => x.lifecycle == RemoteAuthorizationLifecycle.revoked,
    );
    check(legacy.lifecycle == RemoteAuthorizationLifecycle.expired);
    check(
      active.createdAt < active.credentialIssuedAt &&
          active.enrollmentVersion == 2,
    );
    check(revoked.enrollmentVersion == 2 && revoked.revokedAt != null);
    final again = await ready.remoteDeviceAuthorizationsV2();
    check(
      again.devices.map((x) => x.id).join(',') ==
          result.devices.map((x) => x.id).join(','),
    );
    await denied(disabled, 'remote_unverified');
    check(disabled.remoteControlSupported);
    await denied(unprepared, 'remote_device_list_unavailable');
    check(unprepared.remoteControlSupported);
    stdout.writeln(
      'PASS (explicit V2 list, distinct identity and lifecycle, V1 unchanged, no preparation)',
    );
  } finally {
    ready.close();
    disabled.close();
    unprepared.close();
  }
}
