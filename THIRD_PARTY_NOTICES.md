# Third-party notices

Axis original source is licensed under the repository [MIT License](LICENSE) (2026 Vguobing). This does not replace any third-party license, grant rights to branding, private data or external model weights/services, or waive required upstream notices.

## Orca — MIT

Source: [stablyai/orca](https://github.com/stablyai/orca), local upstream revision `392dfc48ba07cee8aadec3bd084bc99389529d92`.

Copyright (c) 2026 Lovecast Inc. Full upstream license: [apps/axis_client/assets/licenses/ORCA-MIT.txt](apps/axis_client/assets/licenses/ORCA-MIT.txt).

Axis's `apps/axis_client/lib/text_input_shortcut_policy.dart` adapts the composition-ownership rule from Orca `src/shared/keybindings/text-input-shortcut-policy.ts` (`textInputOwnsComposition`) to Flutter's native `TextEditingValue` composing range and `KeyEvent`/AltGraph. Axis uses its own Flutter widgets and app-specific action routing; no Orca branding, font, Electron runtime, credential/session data, or broad application code is included. The workbench tests validate no early send/search focus during composition and the normal shortcut after committing.

Axis's `services/host/remote_pairing.mjs` also narrowly adapts endpoint length, control-character, userinfo and wildcard rejection rules from Orca `src/shared/network/pairing-url.ts` at the same revision. Axis imposes stricter HTTPS/private literal address rules; this isolated module is not a running remote listener.

PCAK and Tabula UI are evaluated separately, not bundled in the current revision. See [reuse decision](docs/research/GRAVITAS-PCAK.md).
