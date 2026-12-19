import 'dart:async';

import '../i18n/retro_strings.dart';
import '../media/library_query.dart';
import '../media/media_filter.dart';
import '../media/media_hub.dart';
import '../media/media_item.dart';
import '../media/media_item_types.dart';
import '../media/media_server_client.dart';
import '../utils/app_logger.dart';
import 'device_performance.dart';
import 'plex_client.dart';
import 'ratings/rating_median_cache.dart';

/// "Similar in your library": titles of the same library that share genres
/// with [item], ranked by how many genres they share and then by score
/// (the cached rating median, else the server's own rating). Null when the
/// item has no genres or nothing matches.
/// Genre name (lower case) → filter value id, per library, for this session.
/// The filter schema and genre list rarely change and cost two requests.
final Map<String, ({String field, Map<String, String> ids})> _genreIdsByLibrary = {};

Future<({String field, Map<String, String> ids})?> _genreIds(MediaServerClient client, MediaItem item) async {
  final libraryId = item.libraryId!;
  final cacheKey = '${item.serverId}:$libraryId';
  if (_genreIdsByLibrary[cacheKey] case final cached?) return cached;
  final filterResult = await client.fetchLibraryFiltersWithValues(libraryId, libraryKind: item.kind);
  final genreField = filterResult.filters
      .where((f) => f.filter == MediaFilterField.genre && f.hasValueList)
      .firstOrNull;
  if (genreField == null) return null;
  var values = filterResult.cachedValues[genreField.filter] ?? const <MediaFilterValue>[];
  if (values.isEmpty && client is PlexClient) values = await client.getFilterValues(genreField.key);
  final result = (
    field: genreField.filter,
    ids: {for (final v in values) v.title.toLowerCase(): libraryFilterValueId(v.key, MediaFilterField.genre)},
  );
  if (_genreIdsByLibrary.length > 50) _genreIdsByLibrary.clear();
  return _genreIdsByLibrary[cacheKey] = result;
}

/// Fork: the row per title for a while, so going back to a title (or
/// opening it twice at once) doesn't ask the server again; the query is
/// one of the slowest a detail page makes (seconds on a big library).
final Map<String, ({DateTime at, Future<MediaHub?> hub})> _similarMemo = {};

Future<MediaHub?> similarInLibraryHub(MediaServerClient client, MediaItem item) {
  final key = '${item.serverId}:${item.id}';
  final hit = _similarMemo[key];
  if (hit != null && DateTime.now().difference(hit.at) < const Duration(minutes: 15)) return hit.hub;
  final hub = _similarInLibraryHub(client, item);
  _similarMemo.remove(key);
  _similarMemo[key] = (at: DateTime.now(), hub: hub);
  // Nothing (or a failed request) is asked again next time.
  unawaited(
    hub.then((result) {
      if (result == null && identical(_similarMemo[key]?.hub, hub)) _similarMemo.remove(key);
    }),
  );
  while (_similarMemo.length > 100) {
    _similarMemo.remove(_similarMemo.keys.first);
  }
  return hub;
}

Future<MediaHub?> _similarInLibraryHub(MediaServerClient client, MediaItem item) async {
  final libraryId = item.libraryId;
  final genres = {for (final g in item.genres ?? const <String>[]) g.toLowerCase()};
  if (libraryId == null || genres.isEmpty || !(item.isMovie || item.isShow)) return null;
  try {
    final genreIds = await _genreIds(client, item);
    if (genreIds == null) return null;
    final ids = [
      for (final g in genres)
        ?genreIds.ids[g],
    ];
    if (ids.isEmpty) return null;

    final page = await client.fetchLibraryPagedContent(
      libraryId,
      libraryKind: item.kind,
      query: LibraryQuery(
        kind: item.kind,
        // Fewer titles to decode on weak TV sticks.
        limit: DevicePerformance.isReduced ? 40 : 80,
        // Values inside one clause OR: anything sharing at least one genre.
        filters: [LibraryFilter(field: genreIds.field, values: ids)],
        sort: const LibrarySort(field: 'audienceRating'),
      ),
    );

    final medians = RatingMedianCache.instance;
    int score(MediaItem candidate) {
      final shared = (candidate.genres ?? const <String>[]).where((g) => genres.contains(g.toLowerCase())).length;
      final median = medians.medianFor(candidate)?.score ?? ((candidate.rating ?? 0) * 10).round();
      return shared * 1000 + median;
    }

    final ranked = page.items.where((candidate) => candidate.id != item.id).toList()
      ..sort((a, b) => score(b).compareTo(score(a)));
    final picks = ranked.take(20).toList();
    if (picks.isEmpty) return null;
    return MediaHub(
      id: 'retro.similar.${item.id}',
      identifier: 'retro.similar',
      title: RetroStrings.similarInLibrary,
      type: item.isShow ? 'show' : 'movie',
      items: picks,
      size: picks.length,
      serverId: item.serverId,
      serverName: item.serverName,
    );
  } catch (e) {
    appLogger.d('Similar in library failed for "${item.title}"', error: e);
    return null;
  }
}
