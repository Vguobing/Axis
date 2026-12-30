import 'dart:async';

import 'package:axis_client/workspace_layout.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'responsive projection keeps center usable and restores preferred widths',
    () {
      final p = WorkspaceLayout(leftWidth: 420, rightWidth: 480);
      final wide = p.resolve(1600);
      expect((wide.leftWidth, wide.rightWidth), (420.0, 480.0));
      final squeezed = p.resolve(1050);
      expect(squeezed.chatWidth, closeTo(380, 0.001));
      expect(squeezed.leftWidth, greaterThanOrEqualTo(200));
      expect(squeezed.rightWidth, greaterThanOrEqualTo(250));
      expect(
        squeezed.leftWidth +
            squeezed.rightWidth +
            2 * WorkspaceLayout.divider +
            squeezed.chatWidth,
        closeTo(1050, 0.001),
      );
      final medium = p.resolve(720);
      expect(medium.showLeft, isTrue);
      expect(medium.showRight, isFalse);
      expect(medium.chatWidth, greaterThanOrEqualTo(380));
      final mobile = p.resolve(719);
      expect(mobile.desktop, isFalse);
      expect(mobile.showLeft, isFalse);
      expect(mobile.showRight, isFalse);
      final focus = p.resolve(1600, focus: true);
      expect(focus.chatWidth, 1600);
      expect(p.resolve(1600).leftWidth, 420);
      expect(p.rightWidth, 480);
    },
  );
  test('explicit resize changes only chosen panel when feasible; clamp protects center', () {
    final p = WorkspaceLayout.defaults;
    final first = p.resize(WorkspacePane.projects, 100, p.resolve(1250));
    expect(first.leftWidth, 338);
    expect(first.rightWidth, 300);
    final second = first.resize(
      WorkspacePane.approvals,
      100,
      first.resolve(1250),
    );
    expect(second.leftWidth, 338);
    expect(second.rightWidth, 400);
    final clamp = second.resize(
      WorkspacePane.projects,
      1000,
      second.resolve(1250),
    );
    expect(clamp.resolve(1250).chatWidth, greaterThanOrEqualTo(380));
    expect(clamp.leftWidth, lessThanOrEqualTo(420));
    expect(clamp.rightWidth, 400);
    final min = clamp.resize(
      WorkspacePane.projects,
      -1000,
      clamp.resolve(1250),
    );
    expect(min.leftWidth, 200);
    final hidden = min.copyWith(rightOpen: false);
    expect(
      hidden.resize(WorkspacePane.approvals, 100, hidden.resolve(1250)),
      same(hidden),
    );
  });
  test('native layout map validates strict bounded finite non-sensitive preferences', () async {
    final p = WorkspaceLayout(
      leftWidth: 325.5,
      rightWidth: 390,
      leftOpen: false,
    );
    expect(WorkspaceLayout.fromMap(p.toMap()), p);
    for (final m in [
      {...p.toMap(), 'version': 2},
      {...p.toMap(), 'userText': 'not permitted'},
      {...p.toMap(), 'leftOpen': 1},
      {...p.toMap(), 'rightWidth': double.infinity},
      {...p.toMap(), 'leftWidth': double.nan},
      {...p.toMap(), 'leftWidth': 199},
      {...p.toMap(), 'rightWidth': 481},
      Map<String, Object>.from(p.toMap())..remove('rightOpen'),
    ]) {
      expect(() => WorkspaceLayout.fromMap(m), throwsFormatException);
    }
    const channel = MethodChannel('axis/test-workspace-layout');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    Object? loadReply = p.toMap();
    Object? saveReply = true;
    final writes = <Object?>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'load':
          return loadReply;
        case 'save':
          writes.add(call.arguments);
          return saveReply;
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    const store = NativeWorkspaceLayoutStore(channel);
    expect(await store.load(), p);
    await store.save(p);
    expect(writes, [p.toMap()]);
    loadReply = null;
    expect(await store.load(), isNull);
    loadReply = {'version': 1};
    await expectLater(store.load(), throwsFormatException);
    saveReply = false;
    await expectLater(store.save(p), throwsFormatException);
  });
  test(
    'native evidence separates absent, valid saved, unavailable and legacy nil',
    () async {
      const channel = MethodChannel('axis/test-layout-evidence');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      var reply = <String, dynamic>{'state': 'absent'} as Object?;
      bool legacy = false, fault = false;
      Object? legacyReply;
      final calls = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        expect(call.arguments, isNull);
        if (call.method == 'loadEvidence') {
          if (legacy) throw MissingPluginException();
          if (fault) throw PlatformException(code: 'synthetic');
          return reply;
        }
        if (call.method == 'load') return legacyReply;
        throw StateError('Read only');
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      const store = NativeWorkspaceLayoutStore(channel);
      expect(
        (await store.loadEvidence()).state,
        WorkspaceLayoutReadState.absent,
      );
      final saved = WorkspaceLayout(
        rightOpen: false,
        leftWidth: 310,
        rightWidth: 400,
      );
      reply = {'state': 'saved', 'layout': saved.toMap()};
      expect((await store.loadEvidence()).layout, saved);
      for (final value in <Object?>[
        {'state': 'unavailable'},
        null,
        true,
        {'state': 'absent', 'layout': null},
        {'state': 'saved', 'layout': {}},
        {'state': 'saved', 'layout': saved.toMap(), 'extra': true},
        {'state': 'missing'},
      ]) {
        reply = value;
        expect(
          (await store.loadEvidence()).state,
          WorkspaceLayoutReadState.unavailable,
        );
      }
      fault = true;
      expect(
        (await store.loadEvidence()).state,
        WorkspaceLayoutReadState.unavailable,
      );
      fault = false;
      legacy = true;
      expect(
        (await store.loadEvidence()).state,
        WorkspaceLayoutReadState.unavailable,
      );
      legacyReply = saved.toMap();
      expect((await store.loadEvidence()).layout, saved);
      expect(calls.where((c) => c == 'load').length, 2);
    },
  );
  test(
    'distinct native store wrappers serialize a delayed save, load, then reset',
    () async {
      const channel = MethodChannel('axis/test-serial-layout');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final gate = Completer<void>();
      final starts = <String>[];
      var stored = WorkspaceLayout.defaults.toMap();
      messenger.setMockMethodCallHandler(channel, (call) async {
        starts.add(call.method);
        if (call.method == 'load') return stored;
        if (starts.length == 1) await gate.future;
        stored = Map<String, Object>.from(call.arguments as Map);
        return true;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final old = WorkspaceLayout(leftWidth: 300, rightWidth: 350);
      final oldStore = NativeWorkspaceLayoutStore(channel);
      final newStore = NativeWorkspaceLayoutStore(channel);
      final saving = oldStore.save(old);
      final loading = newStore.load();
      final resetting = newStore.save(WorkspaceLayout.defaults);
      await Future<void>.delayed(Duration.zero);
      expect(starts, ['save']);
      gate.complete();
      await saving;
      expect(await loading, old);
      await resetting;
      expect(starts, ['save', 'load', 'save']);
      expect(stored, WorkspaceLayout.defaults.toMap());
    },
  );
}
