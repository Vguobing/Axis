import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:axis_client/axis_api.dart';
import 'package:axis_client/native_model_qa.dart';
import 'package:axis_client/native_model_qa_channel.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

class Fixture {
  final Process process;
  final AxisApi api;
  final Map<String, dynamic> params;
  Fixture(this.process, this.api, this.params);
  static Future<Fixture> start({required bool enabled}) async {
    final p = await Process.start('node', [
      '../../tests/native_model_qa_dart_fixture.mjs',
      enabled ? 'enabled' : 'disabled',
    ]);
    p.stderr.drain<void>();
    final line = await p.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .firstWhere((x) => x.startsWith('DART_NATIVE_QA_FIXTURE '))
        .timeout(const Duration(seconds: 15));
    final v = jsonDecode(
      line.substring('DART_NATIVE_QA_FIXTURE '.length),
    ) as Map<String, dynamic>;
    final api = AxisApi(v['base'] as String);
    await api.verifyAdminHost(v['token'] as String, await api.health());
    api.setToken(v['token'] as String);
    return Fixture(p, api, v['p'] as Map<String, dynamic>);
  }

  NativeQABinding binding() => NativeQABinding(
    host: api.nativeQAHostScope!,
    projectId: params['projectId'] as String,
    sessionId: params['sessionId'] as String,
    requestId: params['requestId'] as String,
    approvalId: params['approvalId'] as String,
    manifestDigest: params['manifestDigest'] as String,
  );
  Future<void> close() async {
    api.close();
    process.stdin.writeln('stop');
    await process.stdin.flush();
    await process.stdin.close();
    await process.exitCode.timeout(const Duration(seconds: 15));
  }
}

class CancelUncertainApi extends AxisApi {
  final NativeQABinding binding;
  int cancels = 0;
  CancelUncertainApi(this.binding)
    : super('http://127.0.0.1:${binding.host.port}');
  @override
  NativeQAHostScope? get nativeQAHostScope => binding.host;
  @override
  Future<NativeQAResponse> nativeQA(
    NativeQAAction action,
    NativeQABinding binding, {
    required bool Function() scopeCurrent,
    bool confirmed = false,
  }) async {
    if (action == NativeQAAction.cancel) {
      cancels++;
      throw const AxisApiError(
        503,
        'native_model_qa_unknown',
        'Synthetic uncertain cancel',
      );
    }
    final prepared = action == NativeQAAction.prepare;
    final receipt = {
      'source': 'disposable_native_qa_controller',
      'technical': prepared ? 'prepared' : 'dispatch_committed',
      'quality': 'not_evaluated',
      'reason': prepared ? 'approved_fixture' : 'claimed',
      'generated': null,
      'eog': null,
      'utf8': null,
      'answerClass': null,
      'published': false,
    };
    return NativeQAResponse.parse(
      {
        'version': 1,
        'scope': {
          'runtimeId': binding.host.runtimeId,
          'instanceId': binding.host.instanceId,
          'port': binding.host.port,
          'journalId': binding.host.journalId,
        },
        'receipt': receipt,
        if (action == NativeQAAction.ticket)
          'ticket': {
            'bundleId': 'com.axis.qa.localmodel.light-fixed.aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
            'manifestDigest': binding.manifestDigest,
            'args': [
              '1024',
              '23456',
              '34567',
              '65535',
              '/private/tmp/axis-offline-probe.AbCd12/proxy.sock',
              'a' * 64,
            ],
            'scope': binding.scope,
            'expiresAt': DateTime.now().millisecondsSinceEpoch + 60000,
          },
      },
      binding,
      action,
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // Only our isolated actual loopback host, no Flutter test HTTP override.
  HttpOverrides.global = null;
  const channel = MethodChannel('axis/native-model-qa');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));
  test(
    'actual default disposable managed host no capability; no QA route',
    () async {
      final f = await Fixture.start(enabled: false);
      addTearDown(f.close);
      expect(f.api.nativeQAHostScope, isNull);
    },
    skip: !Platform.isMacOS,
  );
  test(
    'actual disposable HTTP host canonical HMAC route + typed fake native channel: no automatic launch, one explicit launch, background cancellation',
    () async {
      final f = await Fixture.start(enabled: true);
      addTearDown(f.close);
      final b = f.binding();
      var current = true;
      final calls = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        if (call.method == 'authorizeFixture' ||
            call.method == 'availability') {
          return {'state': 'available'};
        }
        if (call.method == 'launch') {
          final args = Map<String, dynamic>.from(call.arguments as Map);
          expect(args.keys.toSet(), {'scope', 'port', 'ticket'});
          expect(Map<String, dynamic>.from(args['scope'] as Map), b.scope);
          expect(args['port'], b.host.port);
          return {'state': 'launchRequested'};
        }
        return {'state': 'cancelled'};
      });
      final flow = NativeQAFlow(
        api: f.api,
        platform: NativeQAPlatform(channel: channel),
        binding: b,
        scopeCurrent: () => current,
      );
      expect(calls, isEmpty);
      expect((await flow.status()).receipt.technical, 'not_recorded');
      expect(calls, isEmpty);
      await expectLater(flow.prepare(explicit: false), throwsFormatException);
      await expectLater(flow.prepare(explicit: true), throwsFormatException);
      expect(calls, isEmpty);
      expect(await flow.authorizeFixture(explicit: false), false);
      expect(calls, isEmpty);
      expect(await flow.authorizeFixture(explicit: true), true);
      expect(calls, ['authorizeFixture']);
      expect(
        (await flow.prepare(explicit: true)).receipt.technical,
        'prepared',
      );
      expect(
        (await flow.start(explicit: true)).receipt.technical,
        'dispatch_committed',
      );
      final issued = await flow.ticket(explicit: true);
      expect(issued.ticket, isNotNull);
      expect(calls.where((x) => x == 'launch'), isEmpty);
      await expectLater(flow.launch(explicit: false), throwsFormatException);
      expect(await flow.launch(explicit: true), 'launchRequested');
      await expectLater(flow.launch(explicit: true), throwsFormatException);
      expect(calls.where((x) => x == 'launch').length, 1);
      expect((await flow.status()).receipt.technical, 'dispatch_committed');
      await flow.invalidate();
      expect(calls.last, 'cancel');
      expect(
        (await f.api.nativeQA(
          NativeQAAction.status,
          b,
          scopeCurrent: () => current,
        )).receipt.technical,
        'unknown',
      );
    },
    skip: !Platform.isMacOS,
    timeout: const Timeout(Duration(seconds: 30)),
  );
  test(
    'native unavailable does not prepare or request launch ticket',
    () async {
      final f = await Fixture.start(enabled: true);
      addTearDown(f.close);
      messenger.setMockMethodCallHandler(
        channel,
        (call) async => {'state': 'unavailable'},
      );
      final flow = NativeQAFlow(
        api: f.api,
        platform: NativeQAPlatform(channel: channel),
        binding: f.binding(),
        scopeCurrent: () => true,
      );
      expect(await flow.authorizeFixture(explicit: true), false);
      await expectLater(flow.prepare(explicit: true), throwsFormatException);
      expect((await flow.status()).receipt.technical, 'not_recorded');
    },
    skip: !Platform.isMacOS,
  );
  test('actual scoped proof rejects foreign session and never unlocks native launch', () async {
    final f = await Fixture.start(enabled: true);
    addTearDown(f.close);
    final b = f.binding();
    final foreign = NativeQABinding(
      host: b.host,
      projectId: b.projectId,
      sessionId: 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
      requestId: b.requestId,
      approvalId: b.approvalId,
      manifestDigest: b.manifestDigest,
    );
    await expectLater(
      f.api.nativeQA(
        NativeQAAction.prepare,
        foreign,
        scopeCurrent: () => true,
        confirmed: true,
      ),
      throwsA(isA<AxisApiError>()),
    );
    expect(
      (await f.api.nativeQA(
        NativeQAAction.status,
        b,
        scopeCurrent: () => true,
      )).receipt.technical,
      'not_recorded',
    );
  }, skip: !Platform.isMacOS);
  test('late fake native launch after active session changes cancels exact original request on verified host once', () async {
    final f = await Fixture.start(enabled: true);
    addTearDown(f.close);
    final b = f.binding();
    var current = true, cancels = 0;
    final launchEntered = Completer<void>(),
        nativeResult = Completer<Map<String, dynamic>>();
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'authorizeFixture' || call.method == 'availability') {
        return {'state': 'available'};
      }
      if (call.method == 'launch') {
        launchEntered.complete();
        return nativeResult.future;
      }
      cancels++;
      return {'state': 'cancelled'};
    });
    final flow = NativeQAFlow(
      api: f.api,
      platform: NativeQAPlatform(channel: channel),
      binding: b,
      scopeCurrent: () => current,
    );
    expect(await flow.authorizeFixture(explicit: true), true);
    await flow.prepare(explicit: true);
    await flow.start(explicit: true);
    await flow.ticket(explicit: true);
    final launching = flow.launch(explicit: true);
    await launchEntered.future;
    current = false;
    nativeResult.complete({'state': 'launchRequested'});
    expect(await launching, 'launchUnknown');
    await flow.invalidate();
    await flow.invalidate(closing: true);
    expect(cancels, 1);
    expect(
      (await f.api.nativeQA(
        NativeQAAction.status,
        b,
        scopeCurrent: () => true,
      )).receipt.technical,
      'unknown',
    );
  }, skip: !Platform.isMacOS);
  test('typed ticket rejects stale, foreign, arbitrary extras and wrong numeric types; diagnostic never passes', () {
    final hex = 'a' * 64;
    final b = NativeQABinding(
      host: (runtimeId: hex, instanceId: hex, port: 8788, journalId: hex),
      projectId: 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
      sessionId: 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',
      requestId: hex,
      approvalId: hex,
      manifestDigest: hex,
    );
    const at = 1800000000000;
    Map<String, dynamic> raw() => {
      'bundleId': 'com.axis.qa.localmodel.light-fixed.aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
      'manifestDigest': hex,
      'args': [
        '1024',
        '23456',
        '34567',
        '65535',
        '/private/tmp/axis-offline-probe.AbCd12/proxy.sock',
        hex,
      ],
      'scope': b.scope,
      'expiresAt': at + 120000,
    };
    expect(NativeQATicket.parse(raw(), b, now: at).args.length, 6);
    for (final mutation in <void Function(Map<String, dynamic>)>[
      (v) => v['expiresAt'] = at,
      (v) => v['expiresAt'] = at + 120001,
      (v) => v['scope']['journalId'] = 'b' * 64,
      (v) => v['scope']['modelBytes'] = 491400064.0,
      (v) => v['args'][4] =
          '/private/tmp/axis-native-supervised-AbCd12/probe.sock',
      (v) => v['prompt'] = 'arbitrary',
      (v) => v['args'][5] = '$hex\n',
    ]) {
      final v = raw();
      mutation(v);
      expect(() => NativeQATicket.parse(v, b, now: at), throwsFormatException);
    }
    final diagnostic = {
      'source': 'disposable_native_qa_controller',
      'technical': 'completed',
      'quality': 'fail',
      'reason': 'quality_failed',
      'generated': 10,
      'eog': true,
      'utf8': true,
      'answerClass': 'contains42',
      'published': false,
    };
    expect(NativeQAReceipt.parse(diagnostic).quality, 'fail');
    expect(
      () => NativeQAReceipt.parse({...diagnostic, 'quality': 'pass'}),
      throwsFormatException,
    );
    expect(
      () => NativeQAReceipt.parse({...diagnostic, 'content': 'arbitrary'}),
      throwsFormatException,
    );
  });
  test('uncertain host cancel after native refusal is not retried by later background/close', () async {
    final hex = 'a' * 64;
    final binding = NativeQABinding(
      host: (runtimeId: hex, instanceId: hex, port: 8788, journalId: hex),
      projectId: 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
      sessionId: 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',
      requestId: hex,
      approvalId: hex,
      manifestDigest: hex,
    );
    final api = CancelUncertainApi(binding);
    addTearDown(api.close);
    messenger.setMockMethodCallHandler(
      channel,
      (call) async => {
        'state': call.method == 'launch'
            ? 'launchUnknown'
            : call.method == 'cancel'
            ? 'cancelled'
            : 'available',
      },
    );
    final flow = NativeQAFlow(
      api: api,
      platform: NativeQAPlatform(channel: channel),
      binding: binding,
      scopeCurrent: () => true,
    );
    expect(await flow.authorizeFixture(explicit: true), true);
    await flow.prepare(explicit: true);
    await flow.start(explicit: true);
    await flow.ticket(explicit: true);
    expect(await flow.launch(explicit: true), 'launchUnknown');
    expect(api.cancels, 1);
    await flow.invalidate();
    await flow.invalidate(closing: true);
    expect(api.cancels, 1);
  });
}
