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
    // Actual Dart JSON/UTF-8 digest against Node's stored binding. These
    // are deliberately synthetic strings (Chinese, emoji, slash and newline).
    final projectKey = newDecisionId();
    final project = await real.createProject('恢复测试 🧪', projectKey);
    final recoveredProject = await real.workspaceReceipt(
      'project',
      '',
      '恢复测试 🧪',
      projectKey,
    );
    if (recoveredProject?['projectId'] != project['projectId']) {
      throw StateError('project receipt mismatch');
    }
    final projectId = project['projectId'] as String;
    final sessionKey = newDecisionId();
    final session = await real.createSession(projectId, '会话 "验证"', sessionKey);
    final recoveredSession = await real.workspaceReceipt(
      'session',
      projectId,
      '会话 "验证"',
      sessionKey,
    );
    if (recoveredSession?['sessionId'] != session['sessionId']) {
      throw StateError('session receipt mismatch');
    }
    final sid = session['sessionId'] as String;
    final body = '中文 🧪 "引号" \\ 路径\n第二行';
    final messageKey = newDecisionId();
    if (await real.workspaceReceipt('message', sid, body, messageKey) != null) {
      throw StateError('missing receipt was present');
    }
    final message = await real.sendMessage(sid, body, messageKey);
    final recoveredMessage = await real.workspaceReceipt(
      'message',
      sid,
      body,
      messageKey,
    );
    if (recoveredMessage?['messageId'] != message['messageId']) {
      throw StateError('message receipt mismatch');
    }
    try {
      await real.workspaceReceipt(
        'message',
        sid,
        'different intent',
        messageKey,
      );
      throw StateError('conflicting recovery accepted');
    } on AxisApiError catch (e) {
      if (e.code != 'recovery_conflict') rethrow;
    }
    final approvalKey = newDecisionId();
    final approval = await real.requestDemoApproval(sid, approvalKey);
    final approvalReceipt = await real.workspaceReceipt(
      'demo_approval',
      sid,
      'demo_marker',
      approvalKey,
    );
    if (approvalReceipt?['actionId'] != approval['actionId']) {
      throw StateError('approval creation receipt mismatch');
    }
    final snap = await real.stateFor(sid);
    final action = (snap['workbench']['actions'] as List)
        .cast<Json>()
        .firstWhere((a) => a['id'] == approval['actionId']);
    final decisionKey = newDecisionId();
    final decision = await real.decide(action, 'approve', decisionKey);
    final decisionReceipt = await real.decisionReceipt(
      action,
      'approve',
      decisionKey,
    );
    if (decisionReceipt?['id'] != decision['id'] ||
        decisionReceipt?['effectCount'] != 1) {
      throw StateError('decision receipt mismatch');
    }
    stdout.writeln(
      'Dart receipt recovery: exact binding, missing, conflict, approval effect count verified',
    );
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
