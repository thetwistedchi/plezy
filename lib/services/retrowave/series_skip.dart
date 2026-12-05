import '../../media/media_item.dart';
import '../../media/media_kind.dart';
import '../settings_service.dart';

/// Fork: per-series override of the app's Skip Intro / Skip Credits setting.
///
/// Stored in [SettingsService.seriesSkipModes] as tab-separated fields:
/// series key, "intro" or "credits", the [SkipMarkerMode] name, the series
/// title. No entry means the app setting applies. The title is a fallback
/// match for players that get the episode without its series id, or with the
/// series under another server id.
class SeriesSkip {
  SeriesSkip._();

  /// The series key for a show, season or episode, else null.
  static String? keyOf(MediaItem item) => switch (item.kind) {
    MediaKind.show => item.globalKey,
    MediaKind.season || MediaKind.episode => item.seriesGlobalKey,
    _ => null,
  };

  /// The series title for a show, season or episode, else null.
  static String? titleOf(MediaItem item) => switch (item.kind) {
    MediaKind.show => item.title,
    MediaKind.season => item.grandparentTitle ?? item.parentTitle,
    MediaKind.episode => item.grandparentTitle,
    _ => null,
  };

  static String _norm(String? s) => (s ?? '').trim().toLowerCase();

  /// The bare item id of a key ("server:id" or "id").
  static String _idOf(String key) => key.contains(':') ? key.substring(key.lastIndexOf(':') + 1) : key;

  static List<String> get _raw => SettingsService.instance.read(SettingsService.seriesSkipModes);

  static String _kind(bool credits) => credits ? 'credits' : 'intro';

  static SkipMarkerMode? _mode(String name) {
    for (final m in SkipMarkerMode.values) {
      if (m.name == name) return m;
    }
    return null;
  }

  /// The series' own mode for intros or credits of [item], or null for the
  /// app setting.
  static SkipMarkerMode? modeFor(MediaItem item, {required bool credits}) {
    if (item.kind != MediaKind.show && item.kind != MediaKind.season && item.kind != MediaKind.episode) return null;
    final key = keyOf(item);
    final title = _norm(titleOf(item));
    final kind = _kind(credits);
    SkipMarkerMode? byId;
    SkipMarkerMode? byTitle;
    for (final e in _raw) {
      final parts = e.split('\t');
      if (parts.length < 3 || parts[1] != kind) continue;
      final mode = _mode(parts[2]);
      if (mode == null) continue;
      if (key != null && parts[0] == key) return mode;
      if (key != null && _idOf(parts[0]) == _idOf(key)) byId ??= mode;
      if (title.isNotEmpty && parts.length > 3 && _norm(parts[3]) == title) byTitle ??= mode;
    }
    return byId ?? byTitle;
  }

  /// Sets the series' mode; null goes back to the app setting.
  static Future<void> setMode(String seriesKey, String title, {required bool credits, SkipMarkerMode? mode}) async {
    final kind = _kind(credits);
    await SettingsService.instance.write(SettingsService.seriesSkipModes, [
      for (final e in _raw)
        if (!e.startsWith('$seriesKey\t$kind\t')) e,
      if (mode != null) '$seriesKey\t$kind\t${mode.name}\t${title.replaceAll('\t', ' ')}',
    ]);
  }

  /// The mode stored for exactly this series key (for the dialog).
  static SkipMarkerMode? storedMode(String seriesKey, {required bool credits}) {
    final kind = _kind(credits);
    for (final e in _raw) {
      final parts = e.split('\t');
      if (parts.length >= 3 && parts[0] == seriesKey && parts[1] == kind) return _mode(parts[2]);
    }
    return null;
  }

  /// Whether the series has any own setting.
  static bool hasOverride(String? seriesKey) => seriesKey != null && _raw.any((e) => e.startsWith('$seriesKey\t'));
}
