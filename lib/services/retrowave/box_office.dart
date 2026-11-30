import 'dart:async';
import 'dart:convert';

import '../../media/media_item.dart';
import '../../utils/app_logger.dart';
import '../../utils/external_ids.dart';
import '../../media/media_kind.dart';
import '../plex_discover_client.dart';
import 'json_store.dart';

/// Fork: a movie's budget and worldwide box office from Plex's online
/// metadata (the same source as Explore), for the library details page.
///
/// One request per movie, or two when it has no Plex id (found by its IMDb
/// or TMDB id first), made after the page is shown. Answers are kept on the
/// device: figures for 90 days, "none known" for 14.
class BoxOffice {
  BoxOffice._();
  static final instance = BoxOffice._();

  static const _storeKey = 'retrowave_box_office_v1';
  static const _hitMaxAge = Duration(days: 90);
  static const _missMaxAge = Duration(days: 14);
  static const _maxEntries = 3000;

  Map<String, dynamic>? _cache;
  Future<Map<String, dynamic>>? _loading;
  Timer? _saveTimer;

  /// Budget and gross of [movie] in USD (either may be null), or null when
  /// unknown or not looked up.
  Future<({int? budget, int? revenue})?> forMovie(
    MediaItem movie, {
    required ExternalIds ids,
    required Future<PlexDiscoverSession?> Function() session,
  }) async {
    if (movie.kind != MediaKind.movie) return null;
    final plexKey = _plexKey(movie.guid);
    final key = plexKey != null
        ? 'plex:$plexKey'
        : ids.imdb != null
        ? 'imdb:${ids.imdb}'
        : ids.tmdb != null
        ? 'tmdb:${ids.tmdb}'
        : null;
    if (key == null) return null;
    final cache = await _load();
    final known = cache[key];
    if (known is Map) {
      final at = DateTime.fromMillisecondsSinceEpoch((known['at'] as num?)?.toInt() ?? 0);
      final budget = (known['b'] as num?)?.toInt();
      final revenue = (known['r'] as num?)?.toInt();
      final hit = budget != null || revenue != null;
      if (DateTime.now().difference(at) < (hit ? _hitMaxAge : _missMaxAge)) {
        return hit ? (budget: budget, revenue: revenue) : null;
      }
    }
    final s = await session();
    if (s == null || !s.isUsable) return null;
    final client = PlexDiscoverClient(s, requestTimeout: const Duration(seconds: 8));
    try {
      var ratingKey = plexKey;
      if (ratingKey == null) {
        final match = await client.match(ids, kind: MediaKind.movie);
        ratingKey = match?['ratingKey']?.toString();
      }
      final metadata = ratingKey == null ? null : await client.getMetadata(ratingKey);
      final budget = _positive(metadata?['budget']);
      final revenue = _positive(metadata?['revenue']);
      cache.remove(key);
      cache[key] = {'at': DateTime.now().millisecondsSinceEpoch, 'b': ?budget, 'r': ?revenue};
      while (cache.length > _maxEntries) {
        cache.remove(cache.keys.first);
      }
      _scheduleSave();
      return budget == null && revenue == null ? null : (budget: budget, revenue: revenue);
    } catch (e) {
      appLogger.d('Box office: lookup failed for ${movie.title}', error: e);
      return null;
    } finally {
      client.dispose();
    }
  }

  /// The Discover id of a `plex://movie/<id>` guid.
  static String? _plexKey(String? guid) {
    if (guid == null || !guid.startsWith('plex://')) return null;
    final id = guid.split('/').last;
    return id.isEmpty ? null : id;
  }

  static int? _positive(Object? value) {
    final n = value is num ? value.toInt() : int.tryParse('${value ?? ''}');
    return n != null && n > 0 ? n : null;
  }

  Future<Map<String, dynamic>> _load() => _loading ??= () async {
    try {
      return _cache = Map<String, dynamic>.from(jsonDecode(await JsonStore.read(_storeKey) ?? '{}') as Map);
    } catch (_) {
      return _cache = <String, dynamic>{};
    }
  }();

  void _scheduleSave() {
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(seconds: 3), () async {
      final cache = _cache;
      if (cache == null) return;
      try {
        await JsonStore.write(_storeKey, jsonEncode(cache));
      } catch (e) {
        appLogger.d('Box office: saving failed', error: e);
      }
    });
  }
}
