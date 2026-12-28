import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/utils/track_label_builder.dart';
import 'package:plezy/utils/track_language_hints.dart';

void main() {
  group('isUndeterminedLanguage', () {
    test('special codes and server words', () {
      for (final value in [null, '', ' ', 'und', 'UND', 'zxx', 'Unknown', 'Unbekannt', 'inconnu']) {
        expect(isUndeterminedLanguage(value), isTrue, reason: '$value');
      }
      expect(isUndeterminedLanguage('deu'), isFalse);
      expect(isUndeterminedLanguage('mul'), isFalse);
    });
  });

  group('isUnknownPlaceholderTitle', () {
    test("matches Plex's generated titles in several languages", () {
      expect(isUnknownPlaceholderTitle('Unknown'), isTrue);
      expect(isUnknownPlaceholderTitle('Unknown (SRT External)'), isTrue);
      expect(isUnknownPlaceholderTitle('Unbekannt (AC3 5.1)'), isTrue);
      expect(isUnknownPlaceholderTitle('Inconnu (SRT)'), isTrue);
      expect(isUnknownPlaceholderTitle('English (SRT)'), isFalse);
      expect(isUnknownPlaceholderTitle('Unknown Pleasures'), isFalse);
    });
  });

  group('languageFromTrackTitle', () {
    test('names, native names and release tags', () {
      expect(languageFromTrackTitle('Deutsch'), (code: 'de', rest: ''));
      expect(languageFromTrackTitle('German'), (code: 'de', rest: ''));
      expect(languageFromTrackTitle('Castellano'), (code: 'es', rest: ''));
      expect(languageFromTrackTitle('GER'), (code: 'de', rest: ''));
      expect(languageFromTrackTitle('pt-BR'), (code: 'pt-BR', rest: ''));
      expect(languageFromTrackTitle('Deutsch DD5.1'), (code: 'de', rest: 'DD5.1'));
      expect(languageFromTrackTitle('[ENG] Kommentar'), (code: 'en', rest: 'Kommentar'));
      expect(languageFromTrackTitle('Forced English')?.code, 'en');
      expect(languageFromTrackTitle('Signs & Songs [ENG]')?.code, 'en');
    });

    test('stays quiet on ordinary names', () {
      for (final title in [
        'Commentary',
        'SDH',
        'Forced',
        'HI',
        'Signs Forced',
        'Dolby Digital 5.1',
        'Director it is',
      ]) {
        expect(languageFromTrackTitle(title), isNull, reason: title);
      }
    });
  });

  group('languageFromFileName', () {
    test('reads the language part of a sidecar name', () {
      expect(languageFromFileName('/media/Movie (2020).de.srt'), 'de');
      expect(languageFromFileName('file:///media/Movie.German.forced.srt'), 'de');
      expect(languageFromFileName(r'C:\Media\Movie_eng_sdh.vtt'), 'en');
    });

    test('names with a stray percent sign or another encoding are read, not refused', () {
      expect(languageFromFileName(r'C:\Media\100% Wolf (2020).de.srt'), 'de');
      expect(languageFromFileName('https://server/B%E4r%20(2020).de.srt'), 'de');
    });

    test('server stream addresses say nothing', () {
      expect(languageFromFileName('https://plex:32400/library/streams/123.srt?X-Plex-Token=x'), isNull);
      expect(languageFromFileName('https://jf/Videos/a/b/Subtitles/3/Stream.srt'), isNull);
    });
  });

  group('labels with hints', () {
    test('title language leads, the rest of the name follows', () {
      expect(
        TrackLabelBuilder.audioLabel(title: 'Deutsch DD5.1', language: 'und', codec: 'ac3', channels: 6, index: 0),
        const TrackLabel('German', 'DD5.1 · AC3 · 5.1'),
      );
    });

    test('file name language for external subtitles', () {
      expect(
        TrackLabelBuilder.subtitleLabel(uri: 'file:///m/Movie.fr.srt', codec: 'srt', index: 0),
        const TrackLabel('French', 'SRT'),
      );
    });

    test('mul shows as multiple languages', () {
      expect(TrackLabelBuilder.subtitleLabel(language: 'mul', codec: 'ass', index: 0).primary, 'Multiple languages');
    });

    test('effectiveTrackLanguage order: tag, title, file, guess', () {
      expect(effectiveTrackLanguage(language: 'en', title: 'Deutsch'), 'en');
      expect(effectiveTrackLanguage(language: 'und', title: 'Deutsch', detectedLanguage: 'fr'), 'de');
      expect(effectiveTrackLanguage(uri: '/m/Movie.it.srt', detectedLanguage: 'fr'), 'it');
      expect(effectiveTrackLanguage(language: 'und', detectedLanguage: 'fr'), 'fr');
      expect(effectiveTrackLanguage(language: 'und'), isNull);
    });
  });
}
