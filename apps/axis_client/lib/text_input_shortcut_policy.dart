import 'package:flutter/services.dart';

/// Adapter of Orca's `textInputOwnsComposition` rule (MIT, Lovecast Inc.,
/// revision 392dfc48). See THIRD_PARTY_NOTICES.md and apps/axis_client/assets/licenses/ORCA-MIT.txt.
/// Flutter exposes composition as a text range instead of a DOM isComposing
/// flag. Process and AltGraph are exposed as logical keys; the browser-only
/// Dead key flag is not claimed here. An active IME must own the chord.
bool textInputOwnsComposition(
  TextEditingValue value,
  KeyEvent input,
  Set<LogicalKeyboardKey> pressed,
) {
  return (value.composing.isValid && !value.composing.isCollapsed) ||
      input.logicalKey == LogicalKeyboardKey.process ||
      input.logicalKey == LogicalKeyboardKey.altGraph ||
      pressed.contains(LogicalKeyboardKey.altGraph);
}
