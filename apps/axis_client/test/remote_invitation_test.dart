import 'package:axis_client/remote_der.dart';
import 'package:axis_client/remote_transport.dart';
import 'package:flutter_test/flutter_test.dart';

final _scope = <String, dynamic>{
  'endpoint': 'https://192.168.20.9:8789',
  'tlsFingerprint': 'a' * 64,
  'runtimeId': 'b' * 64,
  'journalId': 'c' * 64,
};
const _now = 1000000;
final _invitation = <String, dynamic>{
  'v': 1,
  ..._scope,
  'code': 'A' * 43, // canonical base64url, 32 zero bytes, synthetic only
  'expiresAt': _now + 300000,
};

void main() {
  test('v1 exact invitation and private IPv4 scope round-trip', () {
    final invite = RemoteInvitation.fromJson(_invitation);
    expect(invite.toJson(), _invitation);
    expect(invite.isLiveAt(_now), isTrue);
    expect(invite.isLiveAt(_now + 299999), isTrue);
    expect(invite.isLiveAt(_now + 300000), isFalse);
    expect(invite.isLiveAt(_now - 1), isFalse);
    expect(invite.isLiveAt(-1), isFalse);
    for (final endpoint in [
      'https://10.1.2.3:1024',
      'https://172.16.0.1:8789',
      'https://172.31.255.254:65535',
      'https://192.168.0.1:8789',
    ]) {
      expect(
        () => RemoteScope.fromJson({..._scope, 'endpoint': endpoint}),
        returnsNormally,
      );
    }
  });

  test('private HTTPS literal only; alternate, public, ambiguous and unsafe rejected', () {
    for (final endpoint in [
      'http://192.168.20.9:8789',
      'https://192.168.20.9',
      'https://192.168.20.9:443',
      'https://192.168.20.9:65536',
      'https://192.168.20.09:8789',
      'https://192.168.20.9:08789',
      'https://0xc0a81409:8789',
      'https://3232240649:8789',
      'https://192.168.20.256:8789',
      'https://172.15.1.1:8789',
      'https://172.32.1.1:8789',
      'https://8.8.8.8:8789',
      'https://0.0.0.0:8789',
      'https://[::1]:8789',
      'https://localhost:8789',
      'https://127.0.0.2:8789',
      'https://127.0.0.1:8789',
      'https://example.test:8789',
      'https://user@192.168.20.9:8789',
      'https://192.168.20.9:8789/',
      'https://192.168.20.9:8789?x=1',
      'https://192.168.20.9:8789#secret',
      'https://192.168.20.9:8789\n',
      ' https://192.168.20.9:8789',
      'https://192.168.20.9:8789\\x',
    ]) {
      expect(
        () => RemoteScope.fromJson({..._scope, 'endpoint': endpoint}),
        throwsFormatException,
        reason: endpoint,
      );
    }
    expect(
      () => RemoteScope.fromJson({
        ..._scope,
        'endpoint': 'https://127.0.0.1:12345',
      }, allowTestLoopback: true),
      returnsNormally,
    );
    expect(
      () => RemoteScope.fromJson({
        ..._scope,
        'endpoint': 'https://127.0.0.2:12345',
      }, allowTestLoopback: true),
      throwsFormatException,
    );
  });

  test(
    'scope and invitation exact keys, types, case and canonical token encoding',
    () {
      for (final value in <Map<String, dynamic>>[
        {..._scope, 'extra': 'unexpected'},
        {..._scope}..remove('runtimeId'),
        {..._scope, 'tlsFingerprint': 'A' * 64},
        {..._scope, 'runtimeId': 'b' * 63},
        {..._scope, 'journalId': 123},
      ]) {
        expect(() => RemoteScope.fromJson(value), throwsFormatException);
      }
      for (final value in <Map<String, dynamic>>[
        {..._invitation, 'v': 2},
        {..._invitation, 'v': '1'},
        {..._invitation, 'v': 1.0},
        {..._invitation, 'expiresAt': '1300000'},
        {..._invitation, 'expiresAt': 1300000.0},
        {..._invitation, 'expiresAt': 9007199254740992},
        {..._invitation, 'expiresAt': -1},
        {..._invitation, 'code': 'A' * 42},
        {
          ..._invitation,
          'code': '${'A' * 42}B',
        }, // nonzero unused trailing bits
        {..._invitation, 'code': '${'A' * 42}='},
        {..._invitation, 'extra': true},
        {..._invitation}..remove('code'),
      ]) {
        expect(() => RemoteInvitation.fromJson(value), throwsFormatException);
      }
      expect(
        isRemoteActorId('remote-01234567-89ab-4cde-8fab-0123456789ab'),
        isTrue,
      );
      for (final actor in [
        null,
        'host-admin',
        '01234567-89ab-4cde-8fab-0123456789ab',
        'remote-01234567-89AB-4cde-8fab-0123456789ab',
        'remote-01234567-89ab-4cde-8fab-0123456789ab\n',
      ]) {
        expect(isRemoteActorId(actor), isFalse);
      }
    },
  );

  test('malformed DER denied without treating display name as IP proof', () {
    for (final bytes in <List<int>>[
      [], [0x30], [0x30, 0x80, 0, 0], // indefinite length
      [0x30, 0x82, 0xff, 0xff, 0], // oversized truncated length
      [0x30, 0x81, 0x00], // non-minimal length
      [0x30, 0x00, 0x00], // trailing contents
      '127.0.0.1'.codeUnits, // text alone is not a SAN
    ]) {
      expect(certificateHasIpSan(bytes, '127.0.0.1'), isFalse);
    }
    expect(certificateHasIpSan([0x30, 0], '127.000.0.1'), isFalse);
  });
}
