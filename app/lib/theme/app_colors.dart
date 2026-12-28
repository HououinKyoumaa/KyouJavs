import 'package:flutter/material.dart';

class AppColors {
  static const Color bg = Color(0xFF110A1D);
  static const Color card = Color(0xFF201734);
  static const Color cardElevated = Color(0xFF2B2046);
  static const Color inputBg = Color(0xFF231938);
  static const Color navBg = Color(0xFF211736);
  static const Color pink = Color(0xFFF44E97);
  static const Color pinkBright = Color(0xFFFF549A);
  static const Color orange = Color(0xFFFF9B54);
  static const Color amberBrown = Color(0xFF7B3F09);
  static const Color amberIcon = Color(0xFFFFB258);
  static const Color textPrimary = Colors.white;
  static const Color textSecondary = Color(0xFFCCC4DF);
  static const Color textMuted = Color(0xFF9E94B8);

  // Status badge colors
  static const Color statusViendo = Color(0xFF3B82F6);
  static const Color statusPendiente = Color(0xFFF59E0B);
  static const Color statusVisto = Color(0xFF10B981);

  static const LinearGradient heroTitleGradient = LinearGradient(
    colors: [Color(0xFFFFBE4D), Color(0xFFFF8357), Color(0xFFFF5392)],
    begin: Alignment.centerLeft,
    end: Alignment.centerRight,
  );

  static const LinearGradient headerTitleGradient = LinearGradient(
    colors: [Color(0xFF9E58FA), Color(0xFFF357A2), Color(0xFFFF9656)],
    begin: Alignment.centerLeft,
    end: Alignment.centerRight,
  );

  static const LinearGradient badgeGradient = LinearGradient(
    colors: [Color(0xFFA855F7), Color(0xFFF4438F), Color(0xFFFF8255)],
    begin: Alignment.topRight,
    end: Alignment.bottomLeft,
  );
}
