# Typed client: disposable provider-account fixture only

This is not a production account connector. The only capability is
`provider-account-fixture-v1`; no AxisApi, workbench, native runner, settings,
account discovery or app startup path constructs or uses this client. The
explicit fixture harness supplies a disposable host-admin token scoped to its
new temporary host; do not use a real token or provider credential.

- `ProviderAccountFixtureApi` takes the exact runtime/host instance/loopback
  port/journal tuple, verifies token-derived runtime locally, then performs
  fresh anonymous canonical health and host+journal HMAC proof before each
  POST. A dedicated HttpClient connection factory allows one exact loopback
  socket for all three requests. No proxy, redirect, or reconnect is permitted;
  a closed socket does not authorize a new connection. A write attempted to
  the original closed peer is conservatively unconfirmed.
- Public metadata is immutable and exact. Select account reference and
  credential epoch, or the exact pending attempt and expiry, for an explicit
  typed intent with a fresh UUID. All signed fields use the host's ordered
  canonical HMAC request. A status read has no mutating intent. Begin, add,
  cancel, reauthorize, disable, revoke, and manual refresh are separate actions.
  Expired attempts may be explicitly cancelled (but never completed), allowing
  stale pending reauthorization to be disabled and cancelled add capacity freed.
- The in-memory client tracks one-shot mutating intents, forbids concurrent
  operations, detects clock rollback, and closes its socket on lifecycle
  cancellation or close. A failed response after possible submission is
  unknown (even for HTTP errors)—no silent retry, no auto-refresh, no new
  mutation from that client. Explicit status may be inspected but absence is
  not proof of noncommit. This is not a durable mutation recovery journal:
  process restart/new client cannot establish the old outcome; real integration
  must add a durable, account-scoped recovery policy before allowing mutation.
- Exact compact UTF-8 response JSON rejects duplicate/escaped aliases and
  unknown fields. Fixture source and synthetic markers are mandatory. A
  balance binds selected runtime/account/credential epoch, uses CNY/USD
  decimal **strings**, separates currencies, and expires figures after five
  minutes. Unknown/denied/no data are never zero or free. Local configured
  metadata is not verified provider login, plan, identity, usage, or quota.
  No account data authorizes model selection, inference, or routing.
- Tests use a disposable Node host (actual HTTP + synthetic registry and
  balance fixture), an explicit test-only stdin approval channel, fake
  metadata-only UI MethodChannel, and fake loopback peers. The native callback
  remains trusted fixture logic; renderer data cannot provision a credential.
  No real Keychain, native secure form, external API, credential or app install
  occurs. Native secure input + signed vault group + trusted cross-process IPC
  + explicit user authorization and approved provider access still gate a
  production account connector. Synthetic amounts must not appear in real
  account status UI.

Verification:

```sh
cd apps/axis_client
dart analyze lib/provider_account_api.dart test/provider_account_api_test.dart
flutter test --no-pub test/provider_account_api_test.dart
```

The actual host fixture requires local Node with node:sqlite, and Flutter
test loopback HTTP with HTTP overrides disabled, using only disposable stores.
