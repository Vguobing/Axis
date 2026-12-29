import 'package:material_ui/material_ui.dart';

/// Axis visual system. Use semantic colors rather than per-screen hex values.
/// The Graphite palette is quiet; the Star Orbit brand blue indicates focus
/// and primary actions, never an execution result.
abstract final class AxisTheme {
  static ThemeData create(Brightness brightness) {
    final dark = brightness == Brightness.dark;
    final scheme =
        ColorScheme.fromSeed(
          seedColor: const Color(0xff3e80bd),
          brightness: brightness,
        ).copyWith(
          primary: dark ? const Color(0xff91c9f0) : const Color(0xff2369a5),
          onPrimary: dark ? const Color(0xff102334) : Colors.white,
          tertiaryContainer: dark
              ? const Color(0xff493b24)
              : const Color(0xffffefd1),
          onTertiaryContainer: dark
              ? const Color(0xfff0c995)
              : const Color(0xff754500),
          primaryContainer: dark
              ? const Color(0xff253746)
              : const Color(0xffe1eef9),
          onPrimaryContainer: dark
              ? const Color(0xffe8f4fd)
              : const Color(0xff143d5c),
          surface: dark ? const Color(0xff17191d) : const Color(0xfffafbfc),
          surfaceContainerLowest: dark ? const Color(0xff131519) : Colors.white,
          surfaceContainerLow: dark
              ? const Color(0xff1b1e23)
              : const Color(0xfff5f6f8),
          surfaceContainer: dark
              ? const Color(0xff202329)
              : const Color(0xffeef0f3),
          surfaceContainerHigh: dark
              ? const Color(0xff282c33)
              : const Color(0xffe7eaf0),
          surfaceContainerHighest: dark
              ? const Color(0xff31363e)
              : const Color(0xffdfe4ea),
          onSurface: dark ? const Color(0xffe9ecf0) : const Color(0xff20262e),
          onSurfaceVariant: dark
              ? const Color(0xffaeb6c1)
              : const Color(0xff566272),
          outline: dark ? const Color(0xff69717d) : const Color(0xff7c8794),
          outlineVariant: dark
              ? const Color(0xff353b44)
              : const Color(0xffd7dde4),
          error: dark ? const Color(0xffffb4ac) : const Color(0xffb3261e),
        );
    final border = BorderSide(color: scheme.outlineVariant);
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(8),
    );
    final base = ThemeData(
      colorScheme: scheme,
      useMaterial3: true,
      scaffoldBackgroundColor: scheme.surface,
      dividerColor: scheme.outlineVariant,
      cardTheme: CardThemeData(
        margin: EdgeInsets.zero,
        color: scheme.surfaceContainerLow,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
          side: border,
        ),
        surfaceTintColor: Colors.transparent,
      ),
      appBarTheme: AppBarThemeData(
        backgroundColor: scheme.surfaceContainerLow,
        foregroundColor: scheme.onSurface,
        elevation: 0,
        scrolledUnderElevation: 0,
        surfaceTintColor: Colors.transparent,
        toolbarHeight: 48,
        titleTextStyle: TextStyle(
          color: scheme.onSurface,
          fontSize: 15,
          fontWeight: FontWeight.w600,
        ),
      ),
      dividerTheme: DividerThemeData(
        color: scheme.outlineVariant,
        thickness: 1,
        space: 1,
      ),
      inputDecorationTheme: InputDecorationThemeData(
        filled: true,
        fillColor: scheme.surfaceContainerLowest,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 12,
          vertical: 12,
        ),
        hintStyle: TextStyle(color: scheme.onSurfaceVariant),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(8),
          borderSide: border,
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(8),
          borderSide: border,
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(8),
          borderSide: BorderSide(color: scheme.primary, width: 1.5),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          shape: shape,
          minimumSize: const Size(0, 38),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          shape: shape,
          side: border,
          minimumSize: const Size(0, 36),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          shape: shape,
          minimumSize: const Size(0, 36),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: scheme.surfaceContainerLow,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: border,
        ),
        elevation: 12,
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: scheme.surfaceContainerLow,
        indicatorColor: scheme.primaryContainer,
        height: 66,
        surfaceTintColor: Colors.transparent,
      ),
      listTileTheme: ListTileThemeData(
        shape: shape,
        iconColor: scheme.onSurfaceVariant,
        selectedColor: scheme.onPrimaryContainer,
        selectedTileColor: scheme.primaryContainer,
      ),
      tooltipTheme: TooltipThemeData(
        waitDuration: const Duration(milliseconds: 450),
        decoration: BoxDecoration(
          color: scheme.inverseSurface,
          borderRadius: BorderRadius.circular(6),
        ),
        textStyle: TextStyle(color: scheme.onInverseSurface, fontSize: 12),
      ),
    );
    return base.copyWith(
      textTheme: base.textTheme.copyWith(
        titleLarge: base.textTheme.titleLarge?.copyWith(
          fontSize: 20,
          fontWeight: FontWeight.w600,
        ),
        titleMedium: base.textTheme.titleMedium?.copyWith(
          fontSize: 15,
          fontWeight: FontWeight.w600,
        ),
        bodyLarge: base.textTheme.bodyLarge?.copyWith(
          fontSize: 15,
          height: 1.45,
        ),
        bodyMedium: base.textTheme.bodyMedium?.copyWith(
          fontSize: 14,
          height: 1.45,
        ),
        bodySmall: base.textTheme.bodySmall?.copyWith(
          fontSize: 12,
          height: 1.35,
          color: scheme.onSurfaceVariant,
        ),
        labelMedium: base.textTheme.labelMedium?.copyWith(
          color: scheme.onSurfaceVariant,
          fontWeight: FontWeight.w500,
        ),
      ),
    );
  }
}
