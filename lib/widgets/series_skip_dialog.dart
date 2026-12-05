import 'package:flutter/material.dart';

import '../i18n/retro_strings.dart';
import '../i18n/strings.g.dart';
import '../services/retrowave/series_skip.dart';
import '../services/settings_service.dart';

/// Fork: Skip Intro / Skip Credits for one series, or the app setting.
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

  await showDialog<void>(
    context: context,
    builder: (dialogContext) => StatefulBuilder(
      builder: (dialogContext, setDialog) => AlertDialog(
        title: Text(title, maxLines: 2, overflow: TextOverflow.ellipsis),
        content: SizedBox(
          width: 500,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(RetroStrings.seriesSkipHint),
              group(setDialog, credits: false),
              group(setDialog, credits: true),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialogContext).pop(), child: Text(RetroStrings.close)),
        ],
      ),
    ),
  );
}
