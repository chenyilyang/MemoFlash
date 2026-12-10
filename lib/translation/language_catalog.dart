import 'package:google_mlkit_translation/google_mlkit_translation.dart';

/// Supported translation languages backed solely by [TranslateLanguage.values].
///
/// Handles BCP-47 normalization (including `zh-Hans`/`zh-Hant` -> `zh`),
/// device-locale default resolution with English fallback, and UI display labels.
class LanguageCatalog {
  LanguageCatalog._();

  static const List<TranslateLanguage> _commonOrder = <TranslateLanguage>[
    TranslateLanguage.chinese,
    TranslateLanguage.english,
    TranslateLanguage.japanese,
    TranslateLanguage.korean,
    TranslateLanguage.french,
    TranslateLanguage.german,
    TranslateLanguage.spanish,
    TranslateLanguage.russian,
    TranslateLanguage.arabic,
    TranslateLanguage.portuguese,
    TranslateLanguage.italian,
  ];

  static const Map<String, TranslateLanguage> _aliases =
      <String, TranslateLanguage>{
    'nb': TranslateLanguage.norwegian,
    'nn': TranslateLanguage.norwegian,
    'iw': TranslateLanguage.hebrew,
    'in': TranslateLanguage.indonesian,
    'fil': TranslateLanguage.tagalog,
    'cmn': TranslateLanguage.chinese,
    'yue': TranslateLanguage.chinese,
    'zh': TranslateLanguage.chinese,
  };

  static const Map<TranslateLanguage, String> _labels =
      <TranslateLanguage, String>{
    TranslateLanguage.afrikaans: 'Afrikaans（南非荷兰语）',
    TranslateLanguage.albanian: 'Shqip（阿尔巴尼亚语）',
    TranslateLanguage.arabic: 'العربية（阿拉伯语）',
    TranslateLanguage.belarusian: 'Беларуская（白俄罗斯语）',
    TranslateLanguage.bengali: 'বাংলা（孟加拉语）',
    TranslateLanguage.bulgarian: 'Български（保加利亚语）',
    TranslateLanguage.catalan: 'Català（加泰罗尼亚语）',
    TranslateLanguage.chinese: '中文（不区分简繁）',
    TranslateLanguage.croatian: 'Hrvatski（克罗地亚语）',
    TranslateLanguage.czech: 'Čeština（捷克语）',
    TranslateLanguage.danish: 'Dansk（丹麦语）',
    TranslateLanguage.dutch: 'Nederlands（荷兰语）',
    TranslateLanguage.english: 'English（英语）',
    TranslateLanguage.esperanto: 'Esperanto（世界语）',
    TranslateLanguage.estonian: 'Eesti（爱沙尼亚语）',
    TranslateLanguage.finnish: 'Suomi（芬兰语）',
    TranslateLanguage.french: 'Français（法语）',
    TranslateLanguage.galician: 'Galego（加利西亚语）',
    TranslateLanguage.georgian: 'ქართული（格鲁吉亚语）',
    TranslateLanguage.german: 'Deutsch（德语）',
    TranslateLanguage.greek: 'Ελληνικά（希腊语）',
    TranslateLanguage.gujarati: 'ગુજરાતી（古吉拉特语）',
    TranslateLanguage.haitian: 'Kreyòl ayisyen（海地克里奥尔语）',
    TranslateLanguage.hebrew: 'עברית（希伯来语）',
    TranslateLanguage.hindi: 'हिन्दी（印地语）',
    TranslateLanguage.hungarian: 'Magyar（匈牙利语）',
    TranslateLanguage.icelandic: 'Íslenska（冰岛语）',
    TranslateLanguage.indonesian: 'Bahasa Indonesia（印度尼西亚语）',
    TranslateLanguage.irish: 'Gaeilge（爱尔兰语）',
    TranslateLanguage.italian: 'Italiano（意大利语）',
    TranslateLanguage.japanese: '日本語（日语）',
    TranslateLanguage.kannada: 'ಕನ್ನಡ（卡纳达语）',
    TranslateLanguage.korean: '한국어（韩语）',
    TranslateLanguage.latvian: 'Latviešu（拉脱维亚语）',
    TranslateLanguage.lithuanian: 'Lietuvių（立陶宛语）',
    TranslateLanguage.macedonian: 'Македонски（马其顿语）',
    TranslateLanguage.malay: 'Bahasa Melayu（马来语）',
    TranslateLanguage.maltese: 'Malti（马耳他语）',
    TranslateLanguage.marathi: 'मराठी（马拉地语）',
    TranslateLanguage.norwegian: 'Norsk（挪威语）',
    TranslateLanguage.persian: 'فارسی（波斯语）',
    TranslateLanguage.polish: 'Polski（波兰语）',
    TranslateLanguage.portuguese: 'Português（葡萄牙语）',
    TranslateLanguage.romanian: 'Română（罗马尼亚语）',
    TranslateLanguage.russian: 'Русский（俄语）',
    TranslateLanguage.slovak: 'Slovenčina（斯洛伐克语）',
    TranslateLanguage.slovenian: 'Slovenščina（斯洛文尼亚语）',
    TranslateLanguage.spanish: 'Español（西班牙语）',
    TranslateLanguage.swahili: 'Kiswahili（斯瓦希里语）',
    TranslateLanguage.swedish: 'Svenska（瑞典语）',
    TranslateLanguage.tagalog: 'Tagalog（他加禄语）',
    TranslateLanguage.tamil: 'தமிழ்（泰米尔语）',
    TranslateLanguage.telugu: 'తెలుగు（泰卢固语）',
    TranslateLanguage.thai: 'ไทย（泰语）',
    TranslateLanguage.turkish: 'Türkçe（土耳其语）',
    TranslateLanguage.ukrainian: 'Українська（乌克兰语）',
    TranslateLanguage.urdu: 'اردو（乌尔都语）',
    TranslateLanguage.vietnamese: 'Tiếng Việt（越南语）',
    TranslateLanguage.welsh: 'Cymraeg（威尔士语）',
  };

  /// All supported languages from [TranslateLanguage.values].
  static List<TranslateLanguage> get all => TranslateLanguage.values;

  /// Returns all [TranslateLanguage.values] with common languages first,
  /// followed by the remaining languages sorted by enum name.
  static List<TranslateLanguage> orderedLanguages() {
    final commonSet = _commonOrder.toSet();
    final head = <TranslateLanguage>[
      for (final lang in _commonOrder)
        if (TranslateLanguage.values.contains(lang)) lang,
    ];
    final tail = TranslateLanguage.values
        .where((lang) => !commonSet.contains(lang))
        .toList()
      ..sort((a, b) => a.name.compareTo(b.name));
    return <TranslateLanguage>[...head, ...tail];
  }

  /// Normalizes a BCP-47 or POSIX locale tag (e.g. `zh-Hans-CN`, `en_US`)
  /// into a supported [TranslateLanguage], or null if unsupported / `und`.
  static TranslateLanguage? fromBcp47(String? tag) {
    if (tag == null) return null;
    final trimmed = tag.trim().toLowerCase();
    if (trimmed.isEmpty || trimmed == 'und') return null;

    final normalized = trimmed.replaceAll('_', '-');
    final direct = BCP47Code.fromRawValue(normalized);
    if (direct != null) return direct;

    final primary = normalized.split('-').first;
    if (primary.isEmpty || primary == 'und') return null;
    final aliased = _aliases[primary];
    if (aliased != null) return aliased;

    return BCP47Code.fromRawValue(primary);
  }

  /// Resolves the default target language from the device locale tag,
  /// falling back to [TranslateLanguage.english] when unsupported.
  static TranslateLanguage resolveDefaultTargetLanguage(String? localeTag) {
    return fromBcp47(localeTag) ?? TranslateLanguage.english;
  }

  /// Human-readable label for UI display.
  static String displayName(TranslateLanguage language) {
    return _labels[language] ?? language.name;
  }

  /// Optional capability/model note for UI hints.
  static String? languageNote(TranslateLanguage language) {
    if (language == TranslateLanguage.chinese) {
      return '端侧模型使用单一中文代码，不区分简繁体';
    }
    return null;
  }
}
