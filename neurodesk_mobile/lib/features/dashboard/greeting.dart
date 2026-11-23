/// The greeting for the time of day (keys of the translation table): 05-11 morning, 12-16 afternoon, 17-20 evening, otherwise night.
String greetingFor(DateTime now) {
  final h = now.hour;
  if (h >= 5 && h < 12) return 'Good Morning';
  if (h >= 12 && h < 17) return 'Good Afternoon';
  if (h >= 17 && h < 21) return 'Good Evening';
  return 'Good Night';
}

/// The first name, at most [limit] characters (then "…"), so a long name never pushes the layout around.
String shortName(String? fullName, {int limit = 6}) {
  final first = (fullName ?? '').trim().split(RegExp(r'\s+')).first;
  final chars = first.runes.toList(); // by character, not by UTF-16 unit
  return chars.length <= limit ? first : '${String.fromCharCodes(chars.take(limit))}…';
}
