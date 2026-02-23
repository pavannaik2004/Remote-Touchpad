import 'package:flutter/material.dart';

/// AMOLED dark theme for Remote Touchpad.
/// Pure black surfaces, blue accent, Material 3.
class AppTheme {
  AppTheme._();

  static const Color _seed = Colors.blue;

  static const Color black = Color(0xFF000000);
  static const Color surface = Color(0xFF0D0D0D);
  static const Color card = Color(0xFF111111);
  static const Color divider = Color(0xFF1C1C1C);
  static const Color toolbar = Color(0xE6000000); // black 90%

  static ThemeData get dark {
    final base =
        ColorScheme.fromSeed(
          seedColor: _seed,
          brightness: Brightness.dark,
          surface: black,
        ).copyWith(
          surface: black,
          onSurface: Colors.white,
          surfaceContainerHighest: card,
        );

    return ThemeData(
      useMaterial3: true,
      colorScheme: base,
      scaffoldBackgroundColor: black,
      // Flat cards — no elevation tint
      cardTheme: const CardThemeData(
        color: card,
        elevation: 0,
        margin: EdgeInsets.zero,
      ),
      // Input fields
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: card,
        hintStyle: const TextStyle(color: Colors.white38),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: divider),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: divider),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: _seed, width: 1.5),
        ),
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 16,
          vertical: 14,
        ),
      ),
      // Filled blue button
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          backgroundColor: _seed,
          foregroundColor: Colors.white,
          minimumSize: const Size.fromHeight(50),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
          textStyle: const TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w600,
            letterSpacing: 1.1,
          ),
        ),
      ),
      iconTheme: const IconThemeData(color: Colors.white70, size: 24),
      textTheme: const TextTheme(
        displayMedium: TextStyle(
          color: Colors.white,
          fontWeight: FontWeight.w300,
          fontSize: 32,
        ),
        titleMedium: TextStyle(color: Colors.white, fontSize: 16),
        bodySmall: TextStyle(color: Colors.white54, fontSize: 12),
      ),
      dividerTheme: const DividerThemeData(color: divider, thickness: 1),
    );
  }
}
