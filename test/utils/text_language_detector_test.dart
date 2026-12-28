import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/services/subtitle_language_detection_service.dart';
import 'package:plezy/utils/text_language_detector.dart';

String _repeat(String text, [int times = 4]) => List.filled(times, text).join('\n');

void main() {
  group('TextLanguageDetector', () {
    test('recognises common Latin-script languages', () {
      expect(
        TextLanguageDetector.detect(
          _repeat(
            'Ich weiß nicht, was du meinst. Komm, wir gehen jetzt nach Hause. '
            'Das ist doch nicht dein Ernst! Nein, aber er war hier. Ich habe keine Zeit.',
          ),
        ),
        'de',
      );
      expect(
        TextLanguageDetector.detect(
          _repeat(
            "I don't know what you mean. Come on, we're going home now. "
            "You can't be serious! No, but he was here. I don't have time.",
          ),
        ),
        'en',
      );
      expect(
        TextLanguageDetector.detect(
          _repeat(
            'No sé lo que quieres decir. Vamos, nos vamos a casa ahora. '
            '¿Por qué me lo dices ahora? No tengo tiempo. Tenemos que irnos.',
          ),
        ),
        'es',
      );
      expect(
        TextLanguageDetector.detect(
          _repeat(
            'Eu não sei o que você quer dizer. Você não pode estar falando sério! '
            'Não, mas ele esteve aqui. Por que você está me dizendo isso só agora?',
          ),
        ),
        'pt',
      );
    });

    test('recognises non-Latin scripts', () {
      expect(TextLanguageDetector.detect(_repeat('Я не знаю, что ты имеешь в виду. Пойдём домой.', 10)), 'ru');
      expect(TextLanguageDetector.detect(_repeat('何を言っているのか分からない。もう家に帰ろう。', 10)), 'ja');
      expect(TextLanguageDetector.detect(_repeat('무슨 말인지 모르겠어. 이제 집에 가자.', 10)), 'ko');
    });

    test('returns null for too little text', () {
      expect(TextLanguageDetector.detect('Hallo du'), isNull);
      expect(TextLanguageDetector.detect(''), isNull);
    });
  });

  group('decodeSubtitleBytes', () {
    test('falls back to Latin-1 for files that are not UTF-8', () {
      final latin1Bytes = 'Grüße, schön'.codeUnits; // ü, ß, ö as single bytes
      expect(decodeSubtitleBytes(latin1Bytes), 'Grüße, schön');
    });
  });

  group('extractSubtitleText', () {
    test('drops SRT numbering, timings and tags', () {
      const srt =
          '1\n00:00:01,000 --> 00:00:02,000\n<i>Hallo</i> Welt\n\n2\n00:00:03,000 --> 00:00:04,000\n{\\an8}Tschüss\n';
      expect(extractSubtitleText(srt).trim().split('\n'), ['Hallo Welt', 'Tschüss']);
    });

    test('keeps only ASS dialogue text', () {
      const ass =
          '[Script Info]\nTitle: x\n\n[Events]\nFormat: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text\n'
          'Dialogue: 0,0:00:01.00,0:00:02.00,Default,,0,0,0,,{\\i1}Hello,\\Nworld\n';
      expect(extractSubtitleText(ass).trim(), 'Hello, world');
    });
  });
}
