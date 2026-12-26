/// Small offline language guesser for subtitle text.
///
/// Subtitles are short, everyday sentences, which makes function words
/// ("the", "und", "les", "que") a reliable signal: a few hundred lines give
/// dozens of hits for the right language and few for the rest. Non-Latin
/// scripts are told apart by their Unicode block first.
///
/// Returns an ISO 639-1 code, or null when the text is too short or the
/// result is not clear enough to show as a label.
class TextLanguageDetector {
  TextLanguageDetector._();

  /// Minimum stopword hits for the winning language, and how far it must be
  /// ahead of the runner-up.
  static const _minHits = 15;
  static const _minMargin = 1.3;

  /// Short files (forced subtitles: a few signs and lines) need a much
  /// clearer lead instead.
  static const _minHitsShort = 6;
  static const _minMarginShort = 3.0;

  static String? detect(String text) {
    final script = _detectByScript(text);
    if (script != null) return script;
    return _detectByStopwords(text);
  }

  // ── Scripts ──────────────────────────────────────────────────────────

  static String? _detectByScript(String text) {
    var latin = 0, cyrillic = 0, greek = 0, arabic = 0, hebrew = 0, hangul = 0, kana = 0, han = 0, thai = 0;
    var ukMarks = 0, ruMarks = 0, bgMarks = 0;
    for (final rune in text.runes) {
      if ((rune >= 0x41 && rune <= 0x5A) || (rune >= 0x61 && rune <= 0x7A) || (rune >= 0xC0 && rune <= 0x24F)) {
        latin++;
      } else if (rune >= 0x400 && rune <= 0x4FF) {
        cyrillic++;
        switch (rune) {
          case 0x456 || 0x457 || 0x454 || 0x491: // і ї є ґ
            ukMarks++;
          case 0x44B || 0x44D || 0x451: // ы э ё
            ruMarks++;
          case 0x44A: // ъ (common in Bulgarian, rare in Russian)
            bgMarks++;
        }
      } else if (rune >= 0x370 && rune <= 0x3FF) {
        greek++;
      } else if (rune >= 0x600 && rune <= 0x6FF) {
        arabic++;
      } else if (rune >= 0x590 && rune <= 0x5FF) {
        hebrew++;
      } else if (rune >= 0xAC00 && rune <= 0xD7AF) {
        hangul++;
      } else if (rune >= 0x3040 && rune <= 0x30FF) {
        kana++;
      } else if (rune >= 0x4E00 && rune <= 0x9FFF) {
        han++;
      } else if (rune >= 0xE00 && rune <= 0xE7F) {
        thai++;
      }
    }

    final nonLatin = {
      'cyrillic': cyrillic,
      'el': greek,
      'ar': arabic,
      'he': hebrew,
      'ko': hangul,
      'cjk': kana + han,
      'th': thai,
    };
    final top = nonLatin.entries.reduce((a, b) => a.value >= b.value ? a : b);
    // Plenty of one script, or a short file in that script alone (forced).
    if (top.value < latin) return null;
    if (top.value < 100 && !(top.value >= 25 && latin < 5)) return null;

    switch (top.key) {
      case 'cyrillic':
        if (ukMarks > ruMarks && ukMarks > 10) return 'uk';
        if (bgMarks > ruMarks * 2 && bgMarks > 10) return 'bg';
        return 'ru';
      case 'cjk':
        // Japanese mixes kana into kanji; Chinese has none.
        return kana > (kana + han) * 0.1 ? 'ja' : 'zh';
      default:
        return top.key;
    }
  }

  // ── Latin-script languages ───────────────────────────────────────────

  static final _wordPattern = RegExp(r"[a-zà-öø-ÿāăąćčďđēėęěğīįıľłńňōőœřśşšťūůűųźżž']+");

  /// word → languages that list it. A word shared by several languages
  /// counts for each of them with a weight of 1/n, so the distinctive words
  /// decide between close relatives (es/pt, da/no).
  static final Map<String, List<String>> _index = () {
    final index = <String, List<String>>{};
    for (final entry in _stopwords.entries) {
      for (final word in entry.value) {
        (index[word] ??= []).add(entry.key);
      }
    }
    return index;
  }();

  static String? _detectByStopwords(String text) {
    final scores = <String, double>{for (final lang in _stopwords.keys) lang: 0};
    for (final match in _wordPattern.allMatches(text.toLowerCase())) {
      final langs = _index[match.group(0)!];
      if (langs == null) continue;
      final weight = 1 / langs.length;
      for (final lang in langs) {
        scores[lang] = scores[lang]! + weight;
      }
    }

    final ranked = scores.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
    final best = ranked[0];
    final second = ranked[1];
    if (best.value >= _minHits && best.value >= second.value * _minMargin) return best.key;
    if (best.value >= _minHitsShort && best.value >= second.value * _minMarginShort) return best.key;
    return null;
  }

  /// Distinctive, very frequent words per language. Words shared by several
  /// languages ("a", "in", "de") are left out so they don't blur the margin.
  static const _stopwords = <String, Set<String>>{
    'en': {'the', 'and', 'you', 'that', 'is', 'it', 'what', 'this', 'have', 'with', 'are', 'not', 'was', 'for', 'just', 'know', 'your', 'we', 'he', 'she', 'they', 'my', 'me', 'can', "don't", "i'm", "it's", 'of', 'to', 'be', 'do', 'there', 'here', 'right', 'get', 'go', 'how', 'why', 'yeah', 'okay', 'well', 'him', 'her', 'about', 'if', 'all', 'would', 'will', 'one', 'out', 'up', 'now', 'come', 'think', 'want', 'like'},
    'de': {'und', 'ich', 'nicht', 'das', 'ist', 'du', 'sie', 'es', 'der', 'die', 'ein', 'eine', 'wir', 'zu', 'mit', 'auf', 'was', 'mir', 'mich', 'dich', 'dir', 'sich', 'ja', 'nein', 'auch', 'wie', 'aber', 'hier', 'noch', 'nur', 'schon', 'jetzt', 'doch', 'mal', 'wenn', 'kann', 'bin', 'bist', 'sind', 'hat', 'habe', 'haben', 'wird', 'werden', 'kein', 'keine', 'den', 'dem', 'ihr', 'uns', 'euch', 'gut', 'warum', 'weiß', 'gehen', 'komm'},
    'fr': {'je', 'vous', 'pas', 'est', 'le', 'la', 'les', 'et', 'il', 'elle', 'un', 'une', 'ce', 'ça', 'qui', 'que', 'mais', 'nous', 'tu', 'moi', 'toi', 'avec', 'pour', 'dans', 'sur', 'oui', 'non', 'bien', 'suis', 'êtes', 'sont', 'fait', 'faire', 'tout', 'rien', 'comme', 'là', 'ici', 'aussi', 'mon', 'ma', 'mes', 'ton', 'ta', 'votre', "c'est", "j'ai", "qu'il", 'quoi', 'pourquoi', 'merci', 'bon', 'au', 'du', 'des', 'lui', 'leur', 'peut'},
    'es': {'que', 'no', 'el', 'los', 'las', 'y', 'es', 'lo', 'un', 'una', 'por', 'qué', 'con', 'para', 'está', 'pero', 'su', 'mi', 'tu', 'yo', 'te', 'se', 'me', 'sí', 'muy', 'bien', 'aquí', 'eso', 'esto', 'esta', 'este', 'todo', 'nada', 'como', 'cuando', 'hay', 'soy', 'eres', 'estoy', 'tengo', 'puedo', 'vamos', 'del', 'al', 'usted', 'él', 'ella', 'nos', 'ya', 'gracias', 'también', 'ahora'},
    'it': {'che', 'non', 'il', 'di', 'è', 'la', 'un', 'una', 'per', 'mi', 'ti', 'ci', 'lo', 'gli', 'sono', 'ho', 'hai', 'ha', 'cosa', 'questo', 'questa', 'qui', 'bene', 'sì', 'io', 'tu', 'lui', 'lei', 'noi', 'voi', 'ma', 'anche', 'come', 'perché', 'tutto', 'niente', 'del', 'della', 'nel', 'alla', 'sei', 'siamo', 'molto', 'grazie', 'ancora', 'adesso', 'allora', 'vero', 'fatto', 'stato', 'solo', 'mio', 'tuo'},
    'pt': {'que', 'não', 'o', 'os', 'as', 'é', 'um', 'uma', 'você', 'eu', 'ele', 'ela', 'nós', 'com', 'para', 'por', 'mas', 'isso', 'isto', 'aqui', 'está', 'estou', 'tem', 'tenho', 'sim', 'bem', 'muito', 'do', 'da', 'dos', 'das', 'no', 'na', 'em', 'meu', 'minha', 'seu', 'sua', 'como', 'quando', 'vou', 'vai', 'foi', 'ser', 'estar', 'obrigado', 'agora', 'também', 'nada', 'tudo', 'então'},
    'nl': {'het', 'een', 'ik', 'je', 'niet', 'dat', 'is', 'de', 'en', 'van', 'wat', 'jij', 'hij', 'zij', 'we', 'wij', 'ze', 'met', 'op', 'voor', 'maar', 'ook', 'zijn', 'ben', 'bent', 'heb', 'hebt', 'heeft', 'hier', 'daar', 'nog', 'wel', 'geen', 'naar', 'mij', 'jou', 'ons', 'jullie', 'kan', 'moet', 'wil', 'goed', 'nee', 'ja', 'gaan', 'waarom', 'weet', 'dit', 'deze', 'die', 'er', 'om', 'als', 'zo'},
    'sv': {'och', 'jag', 'det', 'att', 'är', 'inte', 'du', 'en', 'ett', 'som', 'på', 'med', 'han', 'hon', 'vi', 'de', 'har', 'för', 'vad', 'den', 'kan', 'ska', 'mig', 'dig', 'här', 'där', 'nu', 'bara', 'så', 'var', 'när', 'också', 'vill', 'mycket', 'nej', 'tack', 'hur', 'varför', 'kom', 'bra', 'honom', 'henne', 'oss', 'era', 'min', 'din', 'om', 'till', 'av', 'från', 'gör', 'vet'},
    'da': {'og', 'jeg', 'det', 'at', 'er', 'ikke', 'du', 'en', 'et', 'som', 'på', 'med', 'han', 'hun', 'vi', 'de', 'har', 'for', 'hvad', 'den', 'kan', 'skal', 'mig', 'dig', 'her', 'der', 'nu', 'bare', 'så', 'var', 'når', 'også', 'vil', 'meget', 'nej', 'tak', 'hvordan', 'hvorfor', 'kom', 'godt', 'ham', 'hende', 'os', 'jer', 'min', 'din', 'om', 'til', 'af', 'fra', 'gør', 'ved', 'noget', 'ikk', 'siger', 'sådan', 'altså', 'lige', 'hvor', 'mener'},
    'no': {'og', 'jeg', 'det', 'å', 'er', 'ikke', 'du', 'en', 'et', 'som', 'på', 'med', 'han', 'hun', 'vi', 'de', 'har', 'for', 'hva', 'den', 'kan', 'skal', 'meg', 'deg', 'her', 'der', 'nå', 'bare', 'så', 'var', 'når', 'også', 'vil', 'mye', 'nei', 'takk', 'hvordan', 'hvorfor', 'kom', 'bra', 'ham', 'henne', 'oss', 'dere', 'min', 'din', 'om', 'til', 'av', 'fra', 'gjør', 'vet', 'noe', 'sier', 'sånn', 'altså', 'liksom', 'hvor', 'mener'},
    'fi': {'ja', 'on', 'ei', 'se', 'että', 'minä', 'sinä', 'hän', 'me', 'te', 'he', 'mitä', 'mikä', 'kun', 'niin', 'tämä', 'tuo', 'nyt', 'vain', 'olen', 'olet', 'oli', 'ole', 'mutta', 'myös', 'jos', 'kuin', 'minun', 'sinun', 'hänen', 'meidän', 'täällä', 'siellä', 'kyllä', 'joo', 'miksi', 'miten', 'hyvä', 'kiitos', 'tule', 'mennään', 'sen', 'sitä', 'mua', 'sua', 'tää', 'oot', 'en', 'et', 'emme'},
    'pl': {'nie', 'to', 'się', 'jest', 'że', 'na', 'co', 'jak', 'ale', 'tak', 'ja', 'ty', 'on', 'ona', 'my', 'wy', 'oni', 'mnie', 'ci', 'mi', 'go', 'jej', 'tu', 'tutaj', 'tylko', 'już', 'czy', 'może', 'być', 'był', 'była', 'jestem', 'jesteś', 'mam', 'masz', 'ma', 'dla', 'od', 'do', 'po', 'przez', 'wszystko', 'nic', 'dobrze', 'dlaczego', 'proszę', 'dziękuję', 'teraz', 'więc', 'bardzo', 'tego', 'tym'},
    'cs': {'je', 'to', 'se', 'že', 'na', 'co', 'jak', 'ale', 'tak', 'já', 'ty', 'on', 'ona', 'my', 'vy', 'oni', 'mě', 'mi', 'tě', 'ti', 'jsem', 'jsi', 'jsme', 'jste', 'jsou', 'byl', 'byla', 'není', 'mám', 'máš', 'má', 'pro', 'od', 'do', 'po', 'tady', 'jen', 'už', 'ještě', 'proč', 'dobře', 'děkuji', 'prosím', 'teď', 'moc', 'něco', 'nic', 'všechno', 'ano', 'ne', 'jo', 'když', 'který'},
    'tr': {'bir', 've', 'bu', 'ne', 'ben', 'sen', 'biz', 'siz', 'onlar', 'değil', 'var', 'yok', 'için', 'ile', 'çok', 'daha', 'ama', 'evet', 'hayır', 'şey', 'gibi', 'mi', 'mı', 'mu', 'mü', 'da', 'de', 'ki', 'beni', 'seni', 'onu', 'bana', 'sana', 'ona', 'neden', 'nasıl', 'burada', 'orada', 'şimdi', 'tamam', 'teşekkürler', 'iyi', 'her', 'hiç', 'kadar', 'sonra', 'önce', 'oldu', 'olur', 'benim', 'senin'},
    'hu': {'és', 'az', 'hogy', 'nem', 'egy', 'van', 'ez', 'én', 'te', 'ő', 'mi', 'ti', 'ők', 'meg', 'is', 'de', 'csak', 'már', 'még', 'mit', 'miért', 'hogyan', 'itt', 'ott', 'most', 'igen', 'jó', 'nagyon', 'köszönöm', 'kérem', 'vagyok', 'vagy', 'volt', 'lesz', 'nincs', 'engem', 'téged', 'neki', 'nekem', 'neked', 'ki', 'be', 'fel', 'le', 'el', 'azt', 'ezt', 'mint', 'akkor', 'majd'},
    'ro': {'și', 'nu', 'să', 'în', 'este', 'un', 'pe', 'cu', 'la', 'de', 'ce', 'că', 'mai', 'eu', 'tu', 'el', 'ea', 'noi', 'voi', 'ei', 'am', 'ai', 'are', 'sunt', 'ești', 'fost', 'asta', 'aici', 'acum', 'da', 'bine', 'foarte', 'mulțumesc', 'te', 'mă', 'îmi', 'îți', 'lui', 'pentru', 'dar', 'cum', 'când', 'unde', 'tot', 'nimic', 'ceva', 'poate', 'vreau', 'știu'},
  };
}
