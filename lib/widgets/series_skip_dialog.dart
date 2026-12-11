import 'package:flutter/material.dart';

import '../i18n/retro_strings.dart';
import '../i18n/strings.g.dart';
import '../services/retrowave/library_language_rules.dart';
import '../services/retrowave/series_skip.dart';
import '../services/settings_service.dart';
import '../utils/language_codes.dart';

/// Fork: settings for one series: Skip Intro / Skip Credits and the audio
/// and subtitle language (each falls back to the app or library setting).
Future<void> showSeriesSkipDialog(BuildContext context, String seriesKey, String title) async {
  String label(SkipMarkerMode m) => switch (m) {
    SkipMarkerMode.off => t.settings.skipMarkerModeOff,
    SkipMarkerMode.button => t.settings.skipMarkerModeButton,
    SkipMarkerMode.auto => t.settings.skipMarkerModeAuto,
  };

  Widget group(StateSetter setDialog, {required bool credits}) {
    final own = SeriesSkip.storedMode(seriesKey, credits: credits);
    final app = SettingsService.instance.read(credits ? SettingsService.skipCreditsMode : SettingsService.skipIntroMode);
    Future<void> pick(SkipMarkerMode? mode) async {
      await SeriesSkip.setMode(seriesKey, title, credits: credits, mode: mode);
      setDialog(() {});
    }

    // One line per kind: the app setting sits in the heading so the chips
    // stay short; scaled down only if a large text size still overflows.
    return Padding(
      padding: const EdgeInsets.only(top: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${credits ? t.settings.skipCreditsMode : t.settings.skipIntroMode}  ·  ${RetroStrings.seriesSkipAppIs(label(app))}',
          ),
          const SizedBox(height: 8),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: AlignmentDirectional.centerStart,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                ChoiceChip(
                  showCheckmark: false,
                  label: Text(RetroStrings.seriesSkipDefault),
                  selected: own == null,
                  onSelected: (_) => pick(null),
                ),
                for (final m in SkipMarkerMode.values) ...[
                  const SizedBox(width: 8),
                  ChoiceChip(
                    showCheckmark: false,
                    label: Text(label(m)),
                    selected: own == m,
                    onSelected: (_) => pick(m),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  // Languages offered for a series; the default keeps the library's or
  // profile's choice.
  const languages = ['de', 'en', 'ja', 'ko', 'fr', 'es', 'it'];

  Widget languageGroup(StateSetter setDialog, {required bool subtitle}) {
    final rule = LibraryLanguageRules.forSeries(seriesKey);
    final own = subtitle ? rule?.subtitle : rule?.audio;
    Future<void> pick(String? code) async {
      await LibraryLanguageRules.setSeries(
        seriesKey,
        audio: subtitle ? rule?.audio : code,
        subtitle: subtitle ? code : rule?.subtitle,
      );
      setDialog(() {});
    }

    return Padding(
      padding: const EdgeInsets.only(top: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(subtitle ? RetroStrings.seriesSubtitleLanguage : RetroStrings.seriesAudioLanguage),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              ChoiceChip(
                showCheckmark: false,
                label: Text(RetroStrings.seriesSkipDefault),
                selected: own == null,
                onSelected: (_) => pick(null),
              ),
              for (final code in languages)
                ChoiceChip(
                  showCheckmark: false,
                  label: Text(LanguageCodes.getLanguageName(code) ?? code),
                  selected: own == code,
                  onSelected: (_) => pick(code),
                ),
            ],
          ),
        ],
      ),
    );
  }

  await LibraryLanguageRules.load();
  if (!context.mounted) return;
  await showDialog<void>(
    context: context,
    builder: (dialogContext) => StatefulBuilder(
      builder: (dialogContext, setDialog) => AlertDialog(
        title: Text(title, maxLines: 2, overflow: TextOverflow.ellipsis),
        content: SizedBox(
          width: 500,
          child: SingleChildScrollView(
            child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(RetroStrings.seriesSkipHint),
              group(setDialog, credits: false),
              group(setDialog, credits: true),
              languageGroup(setDialog, subtitle: false),
              languageGroup(setDialog, subtitle: true),
            ],
          ),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialogContext).pop(), child: Text(RetroStrings.close)),
        ],
      ),
    ),
  );
}
