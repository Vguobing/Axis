import 'native_local_provider_api.dart';

/// Read-only human-readable projection of the authoritative native setup
/// boundary. No account discovery, credentials, balance, or execution.
/// Ready means only that the native setup channel may present its own
/// confirmation; it never means signed in, balance known, or model usable.
final class NativeProviderAvailabilityPresentation {
  const NativeProviderAvailabilityPresentation._({
    required this.title,
    required this.detail,
    required this.canRequestNativeSetup,
  });

  final String title;
  final String detail;
  final bool canRequestNativeSetup;

  factory NativeProviderAvailabilityPresentation.from(
    NativeProviderAvailability availability, {
    bool english = false,
  }) {
    String t(String zh, String en) => english ? en : zh;
    if (availability.ready && availability.reason == null) {
      return NativeProviderAvailabilityPresentation._(
        title: t('可在本机设置', 'Native setup available'),
        detail: t(
          '尚未确认账户或余额。仅可由你在原生安全窗口内设置。',
          'No account or balance confirmed. Setup requires your native confirmation.',
        ),
        canRequestNativeSetup: true,
      );
    }
    final (title, detail) = switch (availability.reason) {
      'featureDisabled' => (
        t('暂未开放', 'Not enabled'),
        t(
          '当前版本尚未开放账户设置，无需提供密钥。',
          'Account setup is not enabled in this build. Do not provide a key.',
        ),
      ),
      'wrongBundle' ||
      'unsigned' ||
      'debugOrWeakRuntime' ||
      'signatureUnavailable' => (
        t('待安全验证', 'Security verification pending'),
        t(
          '当前本机版本未通过原生身份或运行安全验证。暂不可设置账户。',
          'Native identity or runtime security is not verified. Account setup is unavailable.',
        ),
      ),
      'entitlementMismatch' || 'profileMissing' || 'profileUnverified' => (
        t('待系统权限验证', 'Native permission verification pending'),
        t(
          '本机安全凭据权限尚未验证。暂不接受密钥或查询余额。',
          'Native credential access is not verified. Key entry and balance checks are unavailable.',
        ),
      ),
      'closed' => (
        t('设置已关闭', 'Setup closed'),
        t(
          '本次原生会话已结束，未确认新的账户或余额。',
          'The native session has ended. No new account or balance is confirmed.',
        ),
      ),
      _ => (
        t('暂不可用', 'Unavailable'),
        t(
          '无法确认本机安全设置状态。余额和账户状态均未知。',
          'Native setup status is unconfirmed. Account and balance remain unknown.',
        ),
      ),
    };
    return NativeProviderAvailabilityPresentation._(
      title: title,
      detail: detail,
      canRequestNativeSetup: false,
    );
  }
}
