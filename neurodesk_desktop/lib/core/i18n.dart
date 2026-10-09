/// The app's words in the chosen language. Text is written in English in the code and looked up here:
///
///   Text(tr('Task History'))
///
/// [lang] is set by the app before the screens build (see main.dart); a word with no translation is
/// shown in English. Urdu also switches the layout to right-to-left (MaterialApp's locale).
library;

import 'i18n_ur.dart';

String lang = 'en';

String tr(String en) => lang == 'ur' ? (urdu[en] ?? en) : en;

/// For text with values in it: tr('Used {n} times', {'n': 3}).
String trf(String en, Map<String, Object?> values) {
  var s = tr(en);
  values.forEach((k, v) => s = s.replaceAll('{$k}', '$v'));
  return s;
}
