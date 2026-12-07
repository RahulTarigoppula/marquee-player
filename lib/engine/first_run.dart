// Languages on a new install, and the order they are offered in. A phone set to Hindi should
// find Hindi subtitles on the first video, not after a trip to Settings; and every language
// the app can name can be chosen, with the likely ones first.
import 'models/settings.dart';
import 'sentences.dart';

/// Codes Android and old files still use for a language that has a newer one.
const Map<String, String> _renamedLanguages = {'iw': 'he', 'in': 'id', 'nb': 'no', 'nn': 'no'};

/// The two-letter language of a locale tag (`hi-IN`, `en_GB`, `zh-Hans-CN`), or null when the
/// app has no name for it.
String? knownLanguage(String tag) {
  final first = tag.trim().toLowerCase().split(RegExp('[-_]')).first;
  final code = _renamedLanguages[first] ?? first;
  return kLanguageNames.containsKey(code) ? code : null;
}

/// The device's own languages that the app knows, best first, each once.
List<String> knownLanguages(List<String> deviceCodes) {
  final out = <String>[];
  for (final tag in deviceCodes) {
    final code = knownLanguage(tag);
    if (code != null && !out.contains(code)) out.add(code);
  }
  return out;
}

/// The subtitle languages a new install starts with: the device's own (at most two), then
/// English, which nearly every film has subtitles in. Never empty.
List<String> firstRunLanguages(List<String> deviceCodes) {
  final out = knownLanguages(deviceCodes).take(Settings.maxLanguages - 1).toList();
  if (!out.contains('en')) out.add('en');
  return out;
}

/// Every language the app can name, in the order a picker shows them: the [chosen] ones in
/// their order of preference, then the device's own, then the rest by name. A chosen code the
/// app has no name for (from an imported library) stays in the list, so it can be taken out.
List<String> languageChoices({required List<String> chosen, List<String> deviceCodes = const []}) {
  final out = <String>[];
  void add(String code) {
    if (!out.contains(code)) out.add(code);
  }

  chosen.forEach(add);
  knownLanguages(deviceCodes).forEach(add);
  final rest = kLanguageNames.keys.toList()
    ..sort((a, b) => kLanguageNames[a]!.compareTo(kLanguageNames[b]!));
  rest.forEach(add);
  return out;
}
