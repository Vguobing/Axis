import 'dart:io';

import 'package:material_ui/material_ui.dart';

import 'axis_theme.dart';
import 'real_local_preview.dart';

/// Alternate QA-only entrypoint. No production route, no saved credentials.
void main() {
  final env = Platform.environment;
  try {
    if (!Platform.isMacOS) throw const FormatException('macOS only');
    final scope = RealPreviewScope(
      origin: env['AXIS_REAL_PREVIEW_ORIGIN'] ?? '',
      token: env['AXIS_REAL_PREVIEW_TOKEN'] ?? '',
      journalId: env['AXIS_REAL_PREVIEW_JOURNAL_ID'] ?? '',
      instanceId: env['AXIS_REAL_PREVIEW_INSTANCE_ID'] ?? '',
      sessionId: env['AXIS_REAL_PREVIEW_SESSION_ID'] ?? '',
      projectId: env['AXIS_REAL_PREVIEW_PROJECT_ID'] ?? '',
    );
    runApp(RealLocalPreviewApp(client: LoopbackRealPreviewClient(scope)));
  } catch (_) {
    runApp(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: AxisTheme.create(Brightness.light),
        home: const Scaffold(body: Center(child: Text('本机对话连接未配置'))),
      ),
    );
  }
}
