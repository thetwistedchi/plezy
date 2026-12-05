import '../../media/media_item.dart';
import '../../media/media_kind.dart';
import '../settings_service.dart';

/// Fork: per-series override of the app's Skip Intro / Skip Credits setting.
///
/// Stored in [SettingsService.seriesSkipModes] as "seriesKey", a tab, "intro"
/// or "credits", a tab, then the [SkipMarkerMode] name. No entry means the
/// app setting applies.
class SeriesSkip {
  SeriesSkip._();

  /// The series key for a show, season or episode, else null.
  static String? keyOf(MediaItem item) => item.kind == MediaKind.show ? item.globalKey : item.seriesGlobalKey;

  static List<String> get _raw => SettingsService.instance.read(SettingsService.seriesSkipModes);

  static String _kind(bool credits) => credits ? 'credits' : 'intro';

  /// The series' own mode for intros or credits, or null for the app setting.
  static SkipMarkerMode? modeFor(String? seriesKey, {required bool credits}) {
    if (seriesKey == null) return null;
    final kind = _kind(credits);
    for (final e in _raw) {
      final parts = e.split('\t');
      if (parts.length == 3 && parts[0] == seriesKey && parts[1] == kind) {
        for (final m in SkipMarkerMode.values) {
          if (m.name == parts[2]) return m;
        }
      }
    }
    return null;
  }

  /// Sets the series' mode; null goes back to the app setting.
  static Future<void> setMode(String seriesKey, {required bool credits, SkipMarkerMode? mode}) async {
    final kind = _kind(credits);
    await SettingsService.instance.write(SettingsService.seriesSkipModes, [
      for (final e in _raw)
        if (!e.startsWith('$seriesKey\t$kind\t')) e,
      if (mode != null) '$seriesKey\t$kind\t${mode.name}',
    ]);
  }

  /// Whether the series has any own setting.
  static bool hasOverride(String? seriesKey) =>
      seriesKey != null && _raw.any((e) => e.startsWith('$seriesKey\t'));
}
