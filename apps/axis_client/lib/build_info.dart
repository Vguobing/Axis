import 'dart:convert';

import 'package:flutter/services.dart';

final class AxisBuildInfo {
  const AxisBuildInfo({this.version, this.build, this.revision, this.channel});
  final String? version, build, revision, channel;
  String? get displayVersion {
    final value = version;
    if (value == null) return null;
    final match = RegExp(r'^0\.0\.([0-9]{1,9})$').firstMatch(value);
    return match == null ? value : 'v0.0.${match.group(1)!.padLeft(4, '0')}';
  }

  static AxisBuildInfo fromMap(Object? data) {
    if (data is! Map ||
        data.keys.any(
          (k) => ![
            'platform',
            'version',
            'build',
            'revision',
            'channel',
          ].contains(k),
        )) {
      return const AxisBuildInfo();
    }
    String? field(String key, RegExp pattern) {
      final v = data[key];
      return v is String && pattern.matchAsPrefix(v)?.end == v.length
          ? v
          : null;
    }

    return AxisBuildInfo(
      version: field('version', RegExp(r'[0-9]{1,9}\.[0-9]{1,9}\.[0-9]{1,9}')),
      build: field('build', RegExp(r'[1-9][0-9]{0,8}')),
      revision: field('revision', RegExp(r'[0-9a-f]{40}')),
      channel: field('channel', RegExp(r'local-development|preview|stable')),
    );
  }
}

enum AxisUpdateState { unconfigured, unknown, newer, current, unsupported }

/// Safe native presentation result only. No download URL or secret is accepted.
final class AxisUpdateCheck {
  const AxisUpdateCheck(
    this.state, {
    this.version,
    this.build,
    this.minOS,
    this.notesZh,
    this.notesEn,
  });
  final AxisUpdateState state;
  final String? version, build, minOS, notesZh, notesEn;
  static AxisUpdateCheck fromMap(Object? raw) {
    const unknown = AxisUpdateCheck(AxisUpdateState.unknown);
    if (raw is! Map) return unknown;
    final state = raw['state'];
    if (state == 'unconfigured' && raw.length == 1) {
      return const AxisUpdateCheck(AxisUpdateState.unconfigured);
    }
    if (state == 'unknown' && raw.length == 1) return unknown;
    if (!['newer', 'current', 'unsupported'].contains(state) ||
        raw.length != 6 ||
        !raw.keys.every(
          {'state', 'version', 'build', 'minOS', 'notesZh', 'notesEn'}.contains,
        )) {
      return unknown;
    }
    String? text(String key, RegExp pattern) {
      final value = raw[key];
      return value is String &&
              pattern.matchAsPrefix(value)?.end == value.length
          ? value
          : null;
    }

    String? notes(String key) {
      final value = raw[key];
      if (value is! String ||
          value.trim().isEmpty ||
          utf8.encode(value).length > 4000 ||
          value.runes.length > 1500 ||
          value.runes.any(
            (n) =>
                n != 10 &&
                (n < 32 ||
                    (n >= 127 && n <= 159) ||
                    (n >= 0x202a && n <= 0x202e) ||
                    (n >= 0x2060 && n <= 0x206f) ||
                    [0x061c, 0x200e, 0x200f, 0xfeff].contains(n)),
          )) {
        return null;
      }
      return value;
    }

    final version = text('version', RegExp(r'v0\.0\.[0-9]{4,9}')),
        build = text('build', RegExp(r'[1-9][0-9]{0,8}')),
        minOS = text(
          'minOS',
          RegExp(
            r'(0|[1-9][0-9]{0,3})\.(0|[1-9][0-9]{0,3})(\.(0|[1-9][0-9]{0,3}))?',
          ),
        ),
        zh = notes('notesZh'),
        en = notes('notesEn');
    if (version == null ||
        build == null ||
        minOS == null ||
        zh == null ||
        en == null ||
        version != 'v0.0.${build.padLeft(4, '0')}') {
      return unknown;
    }
    return AxisUpdateCheck(
      AxisUpdateState.values.byName(state as String),
      version: version,
      build: build,
      minOS: minOS,
      notesZh: zh,
      notesEn: en,
    );
  }
}

final class NativeBuildInfo {
  const NativeBuildInfo({
    this.channel = const MethodChannel('axis/build-info'),
  });
  final MethodChannel channel;
  Future<AxisBuildInfo> load() async {
    try {
      return AxisBuildInfo.fromMap(
        await channel
            .invokeMethod<Object?>('get')
            .timeout(const Duration(seconds: 2)),
      );
    } catch (_) {
      return const AxisBuildInfo();
    }
  }

  // No configured trusted publisher today. Do not invent up-to-date state.
  Future<AxisUpdateCheck> checkUpdate() async {
    try {
      return AxisUpdateCheck.fromMap(
        await channel
            .invokeMethod<Object?>('checkUpdate')
            .timeout(const Duration(seconds: 2)),
      );
    } catch (_) {
      return const AxisUpdateCheck(AxisUpdateState.unknown);
    }
  }

  Future<bool> unconfigured() async =>
      (await checkUpdate()).state == AxisUpdateState.unconfigured;
}
