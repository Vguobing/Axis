// Actual isolated Dart-to-Node managed fixture. No user runtime or device.
import 'dart:convert';
import 'dart:io';

import 'package:axis_client/axis_api.dart';
import 'package:axis_client/remote_admin_v2.dart';
import 'package:axis_client/remote_invitation_v2.dart';

void check(bool value) {
  if (!value) throw StateError('Fixture assertion failed');
}

Future<void> main(List<String> args) async {
  if (args.length != 4) throw StateError('Invalid fixture inputs');
  final token = File(args[0]).readAsStringSync().trim();
  final ordinary = AxisApi(args[1]),
      api = AxisApi(args[1], renewalFixtureEnabled: true);
  try {
    for (final client in [ordinary, api]) {
      await client.verifyAdminHost(token, await client.health());
      client.setToken(token);
    }
    try {
      await ordinary.remoteRenewalFixture<RemoteRenewalFixtureStatus>(
        RemoteAdminV2Consent.renewalStatus(),
      );
      throw StateError('Ordinary client admitted fixture');
    } on AxisApiError catch (e) {
      check(e.code == 'remote_unverified');
    }
    Future<T> call<T>(RemoteAdminV2Consent c) => api.remoteRenewalFixture<T>(c);
    final status = await call<RemoteRenewalFixtureStatus>(
      RemoteAdminV2Consent.renewalStatus(),
    );
    if (args[2] == 'prepare') {
      check(!status.active);
      await call<RemoteAdminV2Prepared>(
        RemoteAdminV2Consent.prepareRenewalEnrollment(confirmed: true),
      );
      await call<RemoteAdminV2Prepared>(
        RemoteAdminV2Consent.prepareRenewal(confirmed: true),
      );
      final started = await call<RemoteRenewalFixtureStatus>(
        RemoteAdminV2Consent.startRenewal(
          confirmed: true,
          interfaceName: 'lo0',
          port: 0,
        ),
      );
      final scope = started.scope!;
      check(
        (await call<List<RemoteRenewalDevice>>(
          RemoteAdminV2Consent.renewalDevices(scope),
        )).isEmpty,
      );
      final invite = await call<RemoteInvitationV2>(
        RemoteAdminV2Consent.inviteRenewal(confirmed: true, scope: scope),
      );
      // Node creates this exact private fixture-only file, never output code.
      File(args[3]).writeAsStringSync(jsonEncode(invite.toJson()), flush: true);
      stdout.writeln('PASS prepare and invite');
    } else if (args[2] == 'grant') {
      check(status.active);
      final scope = status.scope!;
      final devices = await call<List<RemoteRenewalDevice>>(
        RemoteAdminV2Consent.renewalDevices(scope),
      );
      check(devices.length == 1);
      final d = devices.single;
      check(d.generation == 1 && d.grantState == 'not_granted');
      RemoteAdminV2Consent consent({int? expires, int? epoch}) =>
          RemoteAdminV2Consent.renewalGrant(
            actor: d.actor,
            fingerprint: d.fingerprint,
            scope: scope,
            expiresAt: expires,
            epoch: epoch,
            confirmed: expires != null || epoch != null,
          );
      final granted = await call<RemoteRenewalGrant>(
        consent(expires: DateTime.now().millisecondsSinceEpoch + 30 * 86400000),
      );
      check(granted.state == 'active' && granted.epoch == 1);
      final state = await call<RemoteRenewalGrant>(consent());
      check(state.state == 'active' && state.epoch == granted.epoch);
      final active = (await call<List<RemoteRenewalDevice>>(
        RemoteAdminV2Consent.renewalDevices(scope),
      )).single;
      check(
        active.actor == d.actor &&
            active.fingerprint == d.fingerprint &&
            active.grantState == 'active' &&
            active.grantEpoch == 1,
      );
      await call<RemoteRenewalGrant>(consent(epoch: active.grantEpoch));
      check((await call<RemoteRenewalGrant>(consent())).state == 'disabled');
      check(
        !(await call<RemoteRenewalFixtureStatus>(
          RemoteAdminV2Consent.stopRenewal(confirmed: true),
        )).active,
      );
      stdout.writeln('PASS exact device grant and disable');
    } else {
      throw StateError('Unknown fixture stage');
    }
  } finally {
    ordinary.close();
    api.close();
  }
}
