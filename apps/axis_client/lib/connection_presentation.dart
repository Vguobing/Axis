import 'dart:async';

import 'package:flutter/services.dart';

import 'axis_api.dart';

/// Presentation-only evidence. Nothing here probes a network, reads a token,
/// infers authorization from a launcher response, or changes host state.
enum ConnectionPhase {
  idle,
  endpoint,
  health,
  credential,
  proof,
  pairSubmit,
  authenticatedSync,
  recovery,
  remember,
}

enum RememberedAuthorizationEvidence { checking, found, notFound, unknown }

enum ConnectionCredentialSource { none, remembered, prompt, manual, pairing }

enum ConnectionIssueKind {
  invalidEndpoint,
  hostTimeout,
  hostUnavailable,
  incompatibleHost,
  authorizationNotProvided,
  credentialFile,
  credentialUnavailable,
  tokenFormat,
  hostIdentity,
  journalIdentity,
  proofIncomplete,
  pairCodeRejected,
  pairOutcomeUnknown,
  pairAcceptedSyncIncomplete,
  authenticatedSyncIncomplete,
}

String _tr(bool en, String zh, String english) => en ? english : zh;

RememberedAuthorizationEvidence rememberedEvidence(Object? raw) =>
    switch (raw) {
      true => RememberedAuthorizationEvidence.found,
      false => RememberedAuthorizationEvidence.notFound,
      _ => RememberedAuthorizationEvidence.unknown,
    };

String rememberedEvidenceLabel(
  RememberedAuthorizationEvidence evidence,
  bool en,
) => switch (evidence) {
  RememberedAuthorizationEvidence.checking => _tr(
    en,
    '正在检查本机授权记录',
    'Checking saved authorization',
  ),
  RememberedAuthorizationEvidence.found => _tr(
    en,
    '发现已保存的授权记录',
    'Saved authorization record found',
  ),
  RememberedAuthorizationEvidence.notFound => _tr(
    en,
    '未发现已保存的授权记录',
    'No saved authorization record found',
  ),
  RememberedAuthorizationEvidence.unknown => _tr(
    en,
    '本机授权状态暂无法确认',
    'Saved authorization status unconfirmed',
  ),
};

String rememberedEvidenceDetail(
  RememberedAuthorizationEvidence evidence,
  bool en,
) => switch (evidence) {
  RememberedAuthorizationEvidence.checking => _tr(
    en,
    '只检查记录是否存在，不读取令牌。',
    'Only checks whether a record exists, without reading the token.',
  ),
  RememberedAuthorizationEvidence.found => _tr(
    en,
    '点击连接后重新核验。发现记录不代表已恢复授权。',
    'Connect checks it again. Finding a record does not mean it has been restored.',
  ),
  RememberedAuthorizationEvidence.notFound ||
  RememberedAuthorizationEvidence.unknown => _tr(
    en,
    '点击连接后按系统授权窗口提供本机凭据。',
    'Connect opens the system authorization process.',
  ),
};

({String title, String detail}) hostLaunchEvidence(String state, bool en) =>
    switch (state) {
      'requesting' => (
        title: _tr(en, '正在请求启动', 'Requesting startup'),
        detail: _tr(
          en,
          '启动请求不代表主机已经连接。',
          'A startup request is not a connected host.',
        ),
      ),
      'requested' => (
        title: _tr(en, '已请求启动 · 尚未验证', 'Startup requested · not verified'),
        detail: _tr(
          en,
          '点击连接后核验主机身份；不会自动发送令牌。',
          'Connect verifies the host identity. No token is sent automatically.',
        ),
      ),
      'launch_failed' || 'invalid_helper' => (
        title: _tr(en, '本机启动器不可用', 'Local launcher unavailable'),
        detail: _tr(
          en,
          '请核对天枢安装；仍可手动尝试连接已启动的本机主机。',
          'Check this Axis installation; you can still explicitly connect to a running local host.',
        ),
      ),
      'idle' => (
        title: _tr(en, '尚未请求启动', 'Startup not requested'),
        detail: _tr(
          en,
          '可以请求启动本地主机，或连接已经运行的主机。',
          'Request local startup or connect to a host that is already running.',
        ),
      ),
      _ => (
        title: _tr(en, '启动状态未确认', 'Startup status unconfirmed'),
        detail: _tr(
          en,
          '请核对本机安装或项目启动脚本，再连接。',
          'Check the local installation or project launcher, then connect.',
        ),
      ),
    };

String connectionProgress(ConnectionPhase phase, bool en) => switch (phase) {
  ConnectionPhase.idle => '',
  ConnectionPhase.endpoint ||
  ConnectionPhase.health => _tr(en, '正在检查本地主机…', 'Checking the local host…'),
  ConnectionPhase.credential => _tr(
    en,
    '等待本机授权…',
    'Waiting for local authorization…',
  ),
  ConnectionPhase.proof => _tr(en, '正在核验主机身份…', 'Verifying host identity…'),
  ConnectionPhase.pairSubmit => _tr(
    en,
    '正在提交一次性配对…',
    'Submitting one-time pairing…',
  ),
  ConnectionPhase.authenticatedSync => _tr(
    en,
    '正在核实会话记录…',
    'Verifying conversation records…',
  ),
  ConnectionPhase.recovery => _tr(
    en,
    '正在核实原请求…',
    'Checking retained requests…',
  ),
  ConnectionPhase.remember => _tr(
    en,
    '正在核实记住授权的结果…',
    'Verifying saved authorization…',
  ),
};

/// Only the phase and exact known code/types are interpreted. In particular,
/// raw HTTP/OS errors are never displayed (they may be untrusted or sensitive).
ConnectionIssueKind classifyConnectionIssue(
  ConnectionPhase phase,
  Object error, {
  required bool paired,
}) {
  final code = error is AxisApiError ? error.code : null;
  if (phase == ConnectionPhase.endpoint) {
    return ConnectionIssueKind.invalidEndpoint;
  }
  if (phase == ConnectionPhase.health) {
    if (code == 'unverified_host' || error is FormatException) {
      return ConnectionIssueKind.incompatibleHost;
    }
    if (error is TimeoutException) return ConnectionIssueKind.hostTimeout;
    return ConnectionIssueKind.hostUnavailable;
  }
  if (phase == ConnectionPhase.credential) {
    return error is PlatformException && error.code == 'token_file'
        ? ConnectionIssueKind.credentialFile
        : ConnectionIssueKind.credentialUnavailable;
  }
  if (phase == ConnectionPhase.proof) {
    return switch (code) {
      'invalid_token' => ConnectionIssueKind.tokenFormat,
      'unverified_host' => ConnectionIssueKind.hostIdentity,
      'journal_mismatch' => ConnectionIssueKind.journalIdentity,
      _ => ConnectionIssueKind.proofIncomplete,
    };
  }
  if (phase == ConnectionPhase.pairSubmit) {
    return code == 'invalid_pair_code'
        ? ConnectionIssueKind.pairCodeRejected
        : ConnectionIssueKind.pairOutcomeUnknown;
  }
  if (code == 'journal_mismatch') return ConnectionIssueKind.journalIdentity;
  return paired
      ? ConnectionIssueKind.pairAcceptedSyncIncomplete
      : ConnectionIssueKind.authenticatedSyncIncomplete;
}

({String title, String detail, bool neutral}) connectionIssueCopy(
  ConnectionIssueKind kind,
  bool en,
) => switch (kind) {
  ConnectionIssueKind.invalidEndpoint => (
    title: _tr(en, '本机地址不正确', 'Invalid local host address'),
    detail: _tr(
      en,
      '请在连接选项中核对 http://127.0.0.1:端口，尚未读取或提交授权。',
      'Check http://127.0.0.1:port in connection options. No authorization was read or submitted.',
    ),
    neutral: false,
  ),
  ConnectionIssueKind.hostTimeout => (
    title: _tr(en, '等待本地主机超时', 'Local host check timed out'),
    detail: _tr(
      en,
      '尚未读取或提交授权。请核对本地主机启动状态，再手动连接。',
      'No authorization was read or submitted. Check local startup, then connect manually.',
    ),
    neutral: false,
  ),
  ConnectionIssueKind.hostUnavailable => (
    title: _tr(en, '暂时无法连接本地主机', 'Local host unavailable'),
    detail: _tr(
      en,
      '尚未读取或提交授权。请核对本地主机及连接选项，再手动连接。',
      'No authorization was read or submitted. Check the local host and connection options, then connect manually.',
    ),
    neutral: false,
  ),
  ConnectionIssueKind.incompatibleHost => (
    title: _tr(en, '主机协议无法核验', 'Host protocol not verified'),
    detail: _tr(
      en,
      '本机返回的协议或能力不符合要求。尚未读取或提交授权；请核对安装的天枢主机。',
      'The local protocol or capabilities did not meet requirements. No authorization was read or submitted. Check the installed Axis host.',
    ),
    neutral: false,
  ),
  ConnectionIssueKind.authorizationNotProvided => (
    title: _tr(en, '本次未提供授权', 'Authorization not provided'),
    detail: _tr(
      en,
      '没有建立连接。准备好时可再次点击连接。',
      'No connection was established. Connect again when ready.',
    ),
    neutral: true,
  ),
  ConnectionIssueKind.credentialFile => (
    title: _tr(en, '未能安全读取令牌文件', 'Could not safely read the token file'),
    detail: _tr(
      en,
      '请重新选择本安装的 admin-token 文件。尚未提交管理员令牌。',
      'Choose this installation’s admin-token file again. No admin token was submitted.',
    ),
    neutral: false,
  ),
  ConnectionIssueKind.credentialUnavailable => (
    title: _tr(en, '无法完成本机授权', 'Local authorization incomplete'),
    detail: _tr(
      en,
      '尚未提交管理员令牌或配对码。请核对系统授权窗口，再手动连接。',
      'No admin token or pairing code was submitted. Check the system authorization prompt, then connect manually.',
    ),
    neutral: false,
  ),
  ConnectionIssueKind.tokenFormat => (
    title: _tr(en, '管理员令牌格式不正确', 'Invalid admin token format'),
    detail: _tr(
      en,
      '尚未提交管理员令牌。请选择本安装的 admin-token，不是模型 API Key。',
      'No admin token was submitted. Choose this installation’s admin-token, not a model API key.',
    ),
    neutral: false,
  ),
  ConnectionIssueKind.hostIdentity => (
    title: _tr(en, '主机身份未通过验证', 'Host identity not verified'),
    detail: _tr(
      en,
      '尚未提交管理员令牌。请核对令牌文件和安装的天枢主机，不要跳过校验。',
      'No admin token was submitted. Verify the token file and Axis installation; do not bypass verification.',
    ),
    neutral: false,
  ),
  ConnectionIssueKind.journalIdentity => (
    title: _tr(en, '主机日志身份已改变', 'Host journal identity changed'),
    detail: _tr(
      en,
      '已暂停连接或请求操作。仅核实原主机与原日志后继续，不要转发或重试原请求。',
      'Connection or request operations are paused. Verify the original host and journal before proceeding; do not retarget or retry the original request.',
    ),
    neutral: false,
  ),
  ConnectionIssueKind.proofIncomplete => (
    title: _tr(en, '主机身份核验未完成', 'Host identity verification incomplete'),
    detail: _tr(
      en,
      '尚未提交管理员令牌。请核对本地主机后手动连接。',
      'No admin token was submitted. Check the local host, then connect manually.',
    ),
    neutral: false,
  ),
  ConnectionIssueKind.pairCodeRejected => (
    title: _tr(en, '一次性配对码未被接受', 'One-time pairing code not accepted'),
    detail: _tr(
      en,
      '配对码可能无效、过期或已使用。请先核对原设备授权，确需新授权时再生成配对码。',
      'The code may be invalid, expired, or used. Check the original device authorization before requesting a new code.',
    ),
    neutral: false,
  ),
  ConnectionIssueKind.pairOutcomeUnknown => (
    title: _tr(en, '原配对结果待确认', 'Pairing outcome unconfirmed'),
    detail: _tr(
      en,
      '主机可能已经生成授权，请在原主机检查设备；不要重复提交原配对码。',
      'The host may already have created an authorization. Check its device list; do not resubmit the original code.',
    ),
    neutral: false,
  ),
  ConnectionIssueKind.pairAcceptedSyncIncomplete => (
    title: _tr(en, '已接受配对，记录尚未同步', 'Pairing accepted; sync incomplete'),
    detail: _tr(
      en,
      '请在原主机核对设备授权；不要重复配对或重发原请求。',
      'Check the device authorization on the original host. Do not pair again or resend the original request.',
    ),
    neutral: false,
  ),
  ConnectionIssueKind.authenticatedSyncIncomplete => (
    title: _tr(en, '未能核实会话状态', 'Conversation state not verified'),
    detail: _tr(
      en,
      '授权可能已提交，但未完成同步。当前尚未进入工作台；请核对原主机，不要重发原请求。',
      'Authorization may have been submitted, but sync did not complete. Check the original host before proceeding; do not resend retained requests.',
    ),
    neutral: false,
  ),
};
