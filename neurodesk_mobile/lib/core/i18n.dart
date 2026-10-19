/// The app's words in the chosen language. Text is written in English in the code and looked up here:
///
///   Text(tr('Task History'))
///
/// [lang] is set by the app before it builds (see main.dart); a string with no translation is shown as it
/// is (so names, file paths and messages from the server pass through unchanged). Urdu also switches the
/// layout to right-to-left (Arabic too).
library;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'i18n_ur.dart';

String lang = 'en';

/// Every language the app offers: code → (flag, name in that language, English name, right-to-left).
/// Only Urdu has its own translation so far; the others show the app's English words (with that
/// region's date and number formats) until their translations are added.
const languageCatalog = <String, (String, String, String, bool)>{
  'en': ('🇬🇧', 'English (UK)', 'English', false),
  'en_US': ('🇺🇸', 'English (US)', 'English', false),
  'ur': ('🇵🇰', 'اردو', 'Urdu', true),
  'ar': ('🇸🇦', 'العربية', 'Arabic', true),
  'hi': ('🇮🇳', 'हिन्दी', 'Hindi', false),
  'es_ES': ('🇪🇸', 'Español (España)', 'Spanish', false),
  'es_MX': ('🇲🇽', 'Español (México)', 'Spanish', false),
  'fr': ('🇫🇷', 'Français', 'French', false),
  'de': ('🇩🇪', 'Deutsch', 'German', false),
  'tr': ('🇹🇷', 'Türkçe', 'Turkish', false),
  'zh_CN': ('🇨🇳', '简体中文', 'Chinese', false),
  'ja': ('🇯🇵', '日本語', 'Japanese', false),
  'ko': ('🇰🇷', '한국어', 'Korean', false),
  'pt_BR': ('🇧🇷', 'Português (Brasil)', 'Portuguese', false),
  'ru': ('🇷🇺', 'Русский', 'Russian', false),
  'id': ('🇮🇩', 'Bahasa Indonesia', 'Indonesian', false),
  'bn': ('🇧🇩', 'বাংলা', 'Bengali', false),
};

/// Codes whose app words are fully translated.
const translatedLanguages = {'en', 'en_US', 'ur'};

/// "🇬🇧 English": the flag and the language's own short name, for the Profile row.
String languageLabel(String code) {
  final l = languageCatalog[code] ?? languageCatalog['en']!;
  return '${l.$1} ${l.$2.split(' (').first}';
}

bool isRtl(String code) => languageCatalog[code]?.$4 ?? false;

Locale localeOf(String code) {
  final parts = code.split('_');
  return Locale(parts[0], parts.length > 1 ? parts[1] : null);
}

String tr(String en) => lang == 'ur' ? (urdu[en] ?? en) : en;

/// For text with values in it: trf('Used {n} times', {'n': 3}).
String trf(String en, Map<String, Object?> values) {
  var s = tr(en);
  values.forEach((k, v) => s = s.replaceAll('{$k}', '$v'));
  return s;
}

/// "5 min ago", "3 h ago", "2 d ago" in the app's language.
String ago(Duration d) {
  if (d.inMinutes < 1) return tr('just now');
  if (d.inMinutes < 60) return trf('{n} min ago', {'n': d.inMinutes});
  if (d.inHours < 24) return trf('{n} h ago', {'n': d.inHours});
  return trf('{n} d ago', {'n': d.inDays});
}

class LanguageController extends Notifier<String> {
  static const _key = 'language';

  @override
  String build() {
    _load();
    return 'en';
  }

  Future<void> _load() async {
    try {
      final saved = (await SharedPreferences.getInstance()).getString(_key);
      if (saved != null && languageCatalog.containsKey(saved)) state = saved;
    } catch (_) {}
  }

  Future<void> set(String code) async {
    if (!languageCatalog.containsKey(code)) return;
    state = code;
    try {
      await (await SharedPreferences.getInstance()).setString(_key, code);
    } catch (_) {}
  }
}

final languageProvider = NotifierProvider<LanguageController, String>(LanguageController.new);

/// Repaints every screen once when the language changes (words are read while building), keeping the
/// screens that are open.
class LanguageSync extends StatefulWidget {
  final String language;
  final Widget child;
  const LanguageSync({super.key, required this.language, required this.child});

  @override
  State<LanguageSync> createState() => _LanguageSyncState();
}

class _LanguageSyncState extends State<LanguageSync> {
  void _rebuildAll(Element e) {
    e.markNeedsBuild();
    e.visitChildren(_rebuildAll);
  }

  @override
  void didUpdateWidget(LanguageSync old) {
    super.didUpdateWidget(old);
    if (old.language != widget.language) {
      SchedulerBinding.instance.addPostFrameCallback((_) {
        if (mounted) _rebuildAll(context as Element);
      });
    }
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
