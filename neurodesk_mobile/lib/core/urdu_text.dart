import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

final RegExp _arabicScript = RegExp(r'[\u0600-\u06FF\u0750-\u077F\uFB50-\uFDFF\uFE70-\uFEFF]');

/// Switch off in tests (no network fonts), like the app theme's own flag.
bool useUrduFont = true;

/// True when the text is mostly Arabic-script letters (Urdu, Arabic, Persian).
bool isArabicScript(String s) {
  final letters = s.replaceAll(RegExp(r'[\s\d\p{P}\p{S}]', unicode: true), '');
  if (letters.isEmpty) return false;
  return _arabicScript.allMatches(letters).length * 2 >= letters.length;
}

/// Right-to-left for Urdu / Arabic text, the surrounding direction otherwise (null).
TextDirection? directionOf(String s) => isArabicScript(s) ? TextDirection.rtl : null;

/// Noto Nastaliq Urdu for Urdu-script text (it needs more line height than Latin type); the given style for everything else.
/// If the font cannot be loaded (offline, tests) the platform's own Arabic-script font is used.
TextStyle urduStyle(String text, TextStyle base) {
  if (!useUrduFont || !isArabicScript(text)) return base;
  try {
    return GoogleFonts.notoNastaliqUrdu(textStyle: base.copyWith(height: math.max(base.height ?? 1.4, 1.9)));
  } catch (_) {
    return base;
  }
}
