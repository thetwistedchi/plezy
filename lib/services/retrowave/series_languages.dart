import '../../media/media_item.dart';
import '../../media/media_kind.dart';
import '../../media/media_server_client.dart';
import '../../utils/language_codes.dart';

/// Fork: the audio and subtitle languages found in a series' files, for the
/// series settings. Reads the first and last episode of each season (at most
/// [_maxEpisodes] files), kept for the app session per series.
class SeriesLanguages {
  SeriesLanguages._();

  static const _maxEpisodes = 10;
  static final Map<String, Future<({List<String> audio, List<String> subtitles})>> _cache = {};

  static Future<({List<String> audio, List<String> subtitles})> of(
    MediaServerClient client,
    String seriesKey,
    String showId,
  ) => _cache[seriesKey] ??= _scan(client, showId).then((r) {
    // An empty answer (offline, an error) is asked again next time.
    if (r.audio.isEmpty && r.subtitles.isEmpty) _cache.remove(seriesKey);
    return r;
  });

  static String? _code(String? language, String? code) {
    for (final c in [code, language]) {
      if (c == null || c.trim().isEmpty) continue;
      final iso = LanguageCodes.getIso6391Code(c.trim().toLowerCase());
      if (iso != null) return iso;
    }
    return null;
  }

  static Future<({List<String> audio, List<String> subtitles})> _scan(MediaServerClient client, String showId) async {
    final audio = <String>{};
    final subtitles = <String>{};
    try {
      final seasons = (await client.fetchChildren(showId)).where((s) => s.kind == MediaKind.season).toList();
      final episodes = <MediaItem>[];
      for (final season in seasons) {
        if (episodes.length >= _maxEpisodes) break;
        final list = (await client.fetchChildren(season.id)).where((e) => e.kind == MediaKind.episode).toList();
        if (list.isEmpty) continue;
        episodes.add(list.first);
        if (list.length > 1) episodes.add(list.last);
      }
      for (final episode in episodes.take(_maxEpisodes)) {
        final item = await client.fetchItem(episode.id);
        if (item == null) continue;
        final source = await client.fetchCachedMediaSourceInfo(item.id);
        if (source == null) continue;
        for (final t in source.audioTracks) {
          if (_code(t.language, t.languageCode) case final c?) audio.add(c);
        }
        for (final t in source.subtitleTracks) {
          if (_code(t.language, t.languageCode) case final c?) subtitles.add(c);
        }
      }
    } catch (_) {}
    return (audio: audio.toList()..sort(), subtitles: subtitles.toList()..sort());
  }
}
