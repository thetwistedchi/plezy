import '../data/iso_639_data.dart';
import 'language_codes.dart';

/// Fork: language hints for tracks that carry no language tag.
///
/// Many files have an untagged track whose *name* still says the language
/// ("Deutsch DD5.1", "[ENG] Forced", "Castellano"), or an external subtitle
/// whose *file name* does ("Movie.de.forced.srt"). These helpers read that,
/// so the label and the automatic track choice can use it. They are strict on
/// purpose: a wrong language is worse than none.

/// ISO 639-2 special codes and server words that mean "no language". Treated
/// as missing, so labels fall through to name / codec instead of "UND".
const _undetermined = {
  'und', 'unk', 'unknown', 'zxx', 'mis', 'qaa', 'none', 'n/a', //
  // Plex's word for it, in the languages Plex and this app ship with.
  'unbekannt', 'inconnu', 'desconocido', 'sconosciuto', 'onbekend', 'okänd', 'ukendt', 'ukjent', 'nieznany',
  'desconhecido', 'неизвестно', 'неизвестный', 'неизвестен', 'bilinmeyen', 'ismeretlen', 'neznámý', '不明', '未知',
  '알 수 없음', 'naməlum', 'белгісіз', "noma'lum",
};

bool isUndeterminedLanguage(String? value) {
  final cleaned = value?.trim().toLowerCase();
  return cleaned == null || cleaned.isEmpty || _undetermined.contains(cleaned);
}

/// "mul": the track holds several languages (common on anime and bilingual
/// subtitles). Shown as such rather than as an unknown code.
bool isMultipleLanguages(String? value) => value?.trim().toLowerCase() == 'mul';

/// Plex builds `displayTitle` as the language name followed by the codec in brackets, and puts its word
/// for "unknown" there when the stream has no language. Such a title says
/// nothing the codec line doesn't.
bool isUnknownPlaceholderTitle(String? value) {
  if (value == null) return false;
  final head = value.trim().split(RegExp(r'\s*\(')).first.trim();
  return head.isNotEmpty && _undetermined.contains(head.toLowerCase());
}

/// Names that tracks and file names use for a language, besides the English
/// names in the ISO table: native names and common release-group words.
const _nameAliases = <String, String>{
  'deutsch': 'de', 'german': 'de', 'ger': 'de', 'deu': 'de', //
  'english': 'en', 'englisch': 'en', 'eng': 'en',
  'français': 'fr', 'francais': 'fr', 'french': 'fr', 'fre': 'fr', 'fra': 'fr', 'vff': 'fr', 'vfq': 'fr', 'vf': 'fr',
  'español': 'es', 'espanol': 'es', 'castellano': 'es', 'latino': 'es', 'spanish': 'es', 'spa': 'es',
  'italiano': 'it', 'italian': 'it', 'ita': 'it',
  'nederlands': 'nl', 'dutch': 'nl', 'vlaams': 'nl', 'nld': 'nl', 'dut': 'nl',
  'português': 'pt', 'portugues': 'pt', 'portuguese': 'pt', 'brasileiro': 'pt-BR', 'por': 'pt',
  'svenska': 'sv', 'swedish': 'sv', 'swe': 'sv',
  'dansk': 'da', 'danish': 'da', 'dan': 'da',
  'norsk': 'nb', 'norwegian': 'nb', 'bokmål': 'nb', 'nor': 'nb',
  'suomi': 'fi', 'finnish': 'fi', 'fin': 'fi',
  'polski': 'pl', 'polish': 'pl', 'pol': 'pl',
  'čeština': 'cs', 'cesky': 'cs', 'český': 'cs', 'czech': 'cs', 'cze': 'cs', 'ces': 'cs',
  'slovenčina': 'sk', 'slovak': 'sk',
  'magyar': 'hu', 'hungarian': 'hu', 'hun': 'hu',
  'română': 'ro', 'romana': 'ro', 'romanian': 'ro', 'rum': 'ro', 'ron': 'ro',
  'türkçe': 'tr', 'turkce': 'tr', 'turkish': 'tr', 'tur': 'tr',
  'ελληνικά': 'el', 'greek': 'el', 'gre': 'el', 'ell': 'el',
  'русский': 'ru', 'russian': 'ru', 'rus': 'ru',
  'українська': 'uk', 'ukrainian': 'uk', 'ukr': 'uk',
  'български': 'bg', 'bulgarian': 'bg', 'bul': 'bg',
  'hrvatski': 'hr', 'croatian': 'hr', 'srpski': 'sr', 'serbian': 'sr', 'slovenščina': 'sl', 'slovenian': 'sl',
  'עברית': 'he', 'hebrew': 'he', 'heb': 'he',
  'العربية': 'ar', 'عربي': 'ar', 'arabic': 'ar', 'ara': 'ar',
  'हिन्दी': 'hi', 'hindi': 'hi', 'hin': 'hi',
  'ไทย': 'th', 'thai': 'th', 'tha': 'th',
  'tiếng việt': 'vi', 'vietnamese': 'vi', 'vie': 'vi',
  'bahasa': 'id', 'indonesian': 'id', 'ind': 'id', 'melayu': 'ms', 'malay': 'ms',
  '日本語': 'ja', 'japanese': 'ja', 'jpn': 'ja',
  '中文': 'zh', '普通话': 'zh', '國語': 'zh', '粵語': 'zh', 'chinese': 'zh', 'mandarin': 'zh', 'cantonese': 'zh', 'chi': 'zh',
  'zho': 'zh',
  '한국어': 'ko', 'korean': 'ko', 'kor': 'ko',
};

/// Tokens that look like language codes but mean something else in track
/// names ("HI" = hearing impaired, "AD" = audio description, …).
const _notLanguages = {
  'hi', 'cc', 'ad', 'sdh', 'sub', 'subs', 'dub', 'tv', 'dd', 'ma', 'hd', 'sd', 'or', 'am', 'pm', 'as', 'an', //
  'to', 'be', 'so', 'my', 'me', 'we', 'on', 'at', 'by', 'if', 'id', 'ok', 'na', 'ss', 'mp', 'pcm', 'aac', 'dts',
  'ac', 'ts', 'vo', 'st', 'pt', // "pt" also = part; only taken via full names
};

/// Words that may stand in front of the language without being one.
const _skippable = {'forced', 'full', 'sdh', 'cc', 'hi', 'signs', 'songs', 'commentary', 'default', 'original', 'subs'};

final Map<String, String> _englishNames = {
  for (final entry in languageEntries.values)
    entry.name.split(RegExp(r'[,;(]')).first.trim().toLowerCase(): entry.code1,
};

/// Language code for a single word, or null. Two- and three-letter codes are
/// taken only when [allowCode] (they are too ambiguous inside running text).
String? _languageForWord(String word, {required bool allowCode}) {
  final lower = word.toLowerCase();
  final alias = _nameAliases[lower] ?? _englishNames[lower];
  if (alias != null) return alias;
  if (!allowCode || _notLanguages.contains(lower)) return null;
  if (lower.length < 2 || lower.length > 3) return null;
  return LanguageCodes.getIso6391Code(lower);
}

/// "pt-BR", "zh_TW", "en-US" as a whole name.
String? _regionCode(String value) {
  final match = RegExp(r'^([A-Za-z]{2,3})[-_]([A-Za-z]{2})$').firstMatch(value);
  if (match == null) return null;
  final base = LanguageCodes.getIso6391Code(match.group(1)!);
  return base == null ? null : '$base-${match.group(2)!.toUpperCase()}';
}

final _wordSplit = RegExp(r"[^\p{L}']+", unicode: true);

/// The language a track's name states, with the rest of the name.
///
/// Looks at the first words only ("Deutsch DD5.1" → de, "Forced English" →
/// en, "[GER] Kommentar" → de). Short codes count only in capitals or as the
/// whole name, so "it", "no" or "de" inside a sentence don't.
({String code, String rest})? languageFromTrackTitle(String? title) {
  final trimmed = title?.trim();
  if (trimmed == null || trimmed.isEmpty) return null;

  final whole = _languageForWord(trimmed, allowCode: true) ?? _regionCode(trimmed);
  if (whole != null) return (code: whole, rest: '');

  final words = trimmed.split(_wordSplit).where((w) => w.isNotEmpty).toList();
  for (var i = 0; i < words.length && i < 3; i++) {
    final word = words[i];
    final isCaps = word.length <= 3 && word == word.toUpperCase() && word != word.toLowerCase();
    final code = _languageForWord(word, allowCode: isCaps);
    if (code != null) {
      final rest = trimmed
          .replaceFirst(RegExp('[\\[(]?${RegExp.escape(word)}[\\])]?', caseSensitive: false), '')
          .replaceAll(RegExp(r'^[\s\-–|:·,]+|[\s\-–|:·,]+$'), '')
          .trim();
      return (code: code, rest: rest);
    }
    if (!_skippable.contains(word.toLowerCase())) return null;
  }
  return null;
}

/// The language an external subtitle's file name states
/// ("Movie.de.srt", "Movie.German.forced.srt", "Movie_eng_sdh.vtt").
String? languageFromFileName(String? uriOrPath) {
  if (uriOrPath == null || uriOrPath.isEmpty) return null;
  final path = Uri.tryParse(uriOrPath)?.path ?? uriOrPath;
  var name = path.split(RegExp(r'[/\\]')).last;
  try {
    name = Uri.decodeComponent(name);
  } catch (_) {
    // A stray "%" or an address that isn't UTF-8: the name as it is.
  }
  final parts = name.split(RegExp(r'[._\- ]+')).where((p) => p.isNotEmpty).toList();
  if (parts.length < 3) return null; // base, language, extension at least
  // From the end, skipping the extension and flags like "forced".
  for (var i = parts.length - 2; i >= 1 && i >= parts.length - 4; i--) {
    final word = parts[i];
    if (_skippable.contains(word.toLowerCase())) continue;
    final code = _languageForWord(word, allowCode: true);
    if (code != null) return code;
    return null;
  }
  return null;
}
