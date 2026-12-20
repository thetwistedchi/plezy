import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/mpv/player/platform/player_tizen.dart';
import 'package:plezy/mpv/tizen_subtitle_style.dart';
import 'package:plezy/mpv/tizen_video_surface.dart';
import 'package:plezy/services/settings_service.dart';

import '../test_helpers/prefs.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('TizenSubtitleStyle mapping', () {
    test('percentage and fontSize round-trip across every 10% step from 50% to 200%', () {
      for (var pct = 50; pct <= 200; pct += 10) {
        final fontSize = TizenSubtitleStyle.percentToFontSize(pct);
        expect(fontSize, inInclusiveRange(10, 80));
        expect(TizenSubtitleStyle.fontSizeToSliderPercent(fontSize), pct);
      }
      expect(TizenSubtitleStyle.percentToFontSize(100), 38);
      expect(TizenSubtitleStyle.percentToFontSize(50), 19);
      expect(TizenSubtitleStyle.percentToFontSize(200), 76);
    });

    test('resolveFontSize scales linearly from viewport baseline', () {
      const h = 1000.0;
      const defaultStyle = TizenSubtitleStyle(fontSize: 38);
      const halfStyle = TizenSubtitleStyle(fontSize: 19);
      const doubleStyle = TizenSubtitleStyle(fontSize: 76);

      expect(defaultStyle.resolveFontSize(h), closeTo(45.0, 0.01));
      expect(halfStyle.resolveFontSize(h), closeTo(22.5, 0.01));
      expect(doubleStyle.resolveFontSize(h), closeTo(90.0, 0.01));
    });

    test('resolvePlacement maps 0=top, 50=center, 100=default bottom, 150=lowest', () {
      const h = 1000.0;

      final top = const TizenSubtitleStyle(subtitlePosition: 0).resolvePlacement(h);
      expect(top.alignment, const Alignment(0, -1));
      expect(top.padding.top, closeTo(60.0, 0.01));

      final center = const TizenSubtitleStyle(subtitlePosition: 50).resolvePlacement(h);
      expect(center.alignment, const Alignment(0, 0));

      final bottom = const TizenSubtitleStyle(subtitlePosition: 100).resolvePlacement(h);
      expect(bottom.alignment, const Alignment(0, 1));
      expect(bottom.padding.bottom, closeTo(60.0, 0.01));

      final lower = const TizenSubtitleStyle(subtitlePosition: 150).resolvePlacement(h);
      expect(lower.alignment, Alignment.bottomCenter);
      expect(lower.padding.bottom, closeTo(10.0, 0.01));
    });

    test('background color is null at 0% opacity and translucent above 0%', () {
      expect(const TizenSubtitleStyle(bgOpacity: 0).resolveBackgroundColor(), isNull);

      final half = const TizenSubtitleStyle(bgColor: '#112233', bgOpacity: 50).resolveBackgroundColor();
      expect(half, isNotNull);
      expect(half!.a, closeTo(0.5, 0.01));
      expect(half.toARGB32() & 0x00FFFFFF, 0x112233);

      // Malformed hex falls back safely to black.
      final fallback = const TizenSubtitleStyle(bgColor: 'invalid', bgOpacity: 80).resolveBackgroundColor();
      expect(fallback, isNotNull);
      expect(fallback!.toARGB32() & 0x00FFFFFF, 0x000000);
    });

    test('fromSettings reads persisted subtitle styling preferences', () async {
      resetSharedPreferencesForTest();
      SettingsService.resetForTesting();
      final settings = await SettingsService.getInstance();

      await settings.write(SettingsService.subtitleFontSize, 57);
      await settings.write(SettingsService.subtitlePosition, 80);
      await settings.write(SettingsService.subtitleBackgroundOpacity, 60);
      await settings.write(SettingsService.subtitleTextColor, '#FFFF00');
      await settings.write(SettingsService.subtitleBorderSize, 0);
      await settings.write(SettingsService.subtitleBold, true);
      await settings.write(SettingsService.subtitleItalic, true);

      final style = TizenSubtitleStyle.fromSettings(settings);
      expect(style.fontSize, 57);
      expect(style.subtitlePosition, 80);
      expect(style.bgOpacity, 60);
      expect(style.textColor, '#FFFF00');
      expect(style.borderSize, 0);
      expect(style.bold, isTrue);
      expect(style.italic, isTrue);
      expect(style.resolveShadows(), isEmpty);
    });
  });

  group('TizenCaptionOverlay widget rendering', () {
    Future<void> pumpCaption(WidgetTester tester, TizenSubtitleStyle style) async {
      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(size: Size(1920, 1080)),
          child: Directionality(
            textDirection: TextDirection.ltr,
            child: SizedBox(
              width: 1920,
              height: 1080,
              child: TizenCaptionOverlay(text: 'Hello TV subtitles', style: style),
            ),
          ),
        ),
      );
    }

    testWidgets('renders default style without background box', (tester) async {
      await pumpCaption(tester, const TizenSubtitleStyle());

      final text = tester.widget<Text>(find.text('Hello TV subtitles'));
      expect(text.style!.fontSize, closeTo(1080 * 0.045, 0.01));
      expect(text.style!.color, Colors.white);
      expect(text.style!.fontWeight, FontWeight.normal);
      expect(text.style!.fontStyle, FontStyle.normal);
      expect(text.style!.shadows, isNotEmpty);
      expect(find.byType(DecoratedBox), findsNothing);

      final align = tester.widget<Align>(find.byType(Align));
      expect(align.alignment, const Alignment(0, 1));
    });

    testWidgets('applies size, vertical position, background box opacity, bold, italic, and color', (tester) async {
      await pumpCaption(
        tester,
        const TizenSubtitleStyle(
          fontSize: 76, // 200%
          textColor: '#00FF00',
          borderSize: 0,
          bgColor: '#000000',
          bgOpacity: 70,
          subtitlePosition: 50,
          bold: true,
          italic: true,
        ),
      );

      final text = tester.widget<Text>(find.text('Hello TV subtitles'));
      expect(text.style!.fontSize, closeTo(1080 * 0.09, 0.01));
      expect(text.style!.color, const Color(0xFF00FF00));
      expect(text.style!.fontWeight, FontWeight.bold);
      expect(text.style!.fontStyle, FontStyle.italic);
      expect(text.style!.shadows, isEmpty);

      final align = tester.widget<Align>(find.byType(Align));
      expect(align.alignment, const Alignment(0, 0));

      final box = tester.widget<DecoratedBox>(find.byType(DecoratedBox));
      final decoration = box.decoration as BoxDecoration;
      expect(decoration.color, isNotNull);
      expect(decoration.color!.a, closeTo(0.7, 0.01));
    });

    test('PlayerTizen.setSubtitleStyle updates subtitleStyle notifier live', () async {
      resetSharedPreferencesForTest();
      SettingsService.resetForTesting();
      await SettingsService.getInstance();

      final player = PlayerTizen(audioOnly: true);
      addTearDown(player.dispose);

      var notifications = 0;
      player.subtitleStyle.addListener(() => notifications++);

      await player.setSubtitleStyle(
        fontSize: 57,
        textColor: '#FFFFFF',
        borderSize: 2,
        borderColor: '#000000',
        bgColor: '#000000',
        bgOpacity: 40,
        subtitlePosition: 85,
        bold: true,
        italic: false,
      );

      expect(notifications, 1);
      expect(player.subtitleStyle.value.fontSize, 57);
      expect(player.subtitleStyle.value.subtitlePosition, 85);
      expect(player.subtitleStyle.value.bgOpacity, 40);
      expect(player.subtitleStyle.value.bold, isTrue);
    });
  });
}
