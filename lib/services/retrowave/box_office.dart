import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../../media/media_item.dart';
import '../../utils/app_logger.dart';
import '../../utils/external_ids.dart';
import '../../media/media_kind.dart';
import '../plex_discover_client.dart';
import 'json_store.dart';

/// Fork: a movie's budget and worldwide box office, for the library details
/// page. IMDb (Box Office Mojo figures) comes first when the movie has an
/// IMDb id; Plex's online metadata fills what IMDb lacks (its revenue is
/// sometimes the US gross only).
///
/// One IMDb request per movie, plus up to two Plex requests when IMDb is
/// missing a figure, made after the page is shown. Answers are kept on the
/// device: figures for 90 days, "none known" for 14.
class BoxOffice {
  BoxOffice._();
  static final instance = BoxOffice._();

  static const _storeKey = 'retrowave_box_office_v2';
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
    final imdb = ids.imdb != null ? await _fromImdb(ids.imdb!) : null;
    var budget = imdb?.budget;
    var revenue = imdb?.revenue;
    if (budget == null || revenue == null) {
      final plex = await _fromPlex(plexKey, ids, session);
      if (plex == null && imdb == null) return null; // nothing reachable: try again next time
      budget ??= plex?.budget;
      revenue ??= plex?.revenue;
    }
    cache.remove(key);
    cache[key] = {'at': DateTime.now().millisecondsSinceEpoch, 'b': ?budget, 'r': ?revenue};
    while (cache.length > _maxEntries) {
      cache.remove(cache.keys.first);
    }
    _scheduleSave();
    return budget == null && revenue == null ? null : (budget: budget, revenue: revenue);
  }

  /// IMDb's worldwide lifetime gross and production budget (USD only), or
  /// null when IMDb couldn't be reached.
  Future<({int? budget, int? revenue})?> _fromImdb(String imdbId) async {
    if (!RegExp(r'^tt\d+$').hasMatch(imdbId)) return null;
    const query =
        r'query($id: ID!) { title(id: $id) { '
        r'lifetimeGross(boxOfficeArea: WORLDWIDE) { total { amount currency } } '
        r'productionBudget { budget { amount currency } } } }';
    try {
      final response = await http
          .post(
            Uri.https('caching.graphql.imdb.com', '/'),
            headers: const {'content-type': 'application/json'},
            body: jsonEncode({
              'query': query,
              'variables': {'id': imdbId},
            }),
          )
          .timeout(const Duration(seconds: 8));
      if (response.statusCode != 200) return null;
      final title = (jsonDecode(response.body) as Map)['data']?['title'];
      if (title is! Map) return (budget: null, revenue: null);
      int? usd(Object? money) =>
          money is Map && money['currency'] == 'USD' ? _positive(money['amount']) : null;
      return (
        budget: usd(title['productionBudget']?['budget']),
        revenue: usd(title['lifetimeGross']?['total']),
      );
    } catch (e) {
      appLogger.d('Box office: IMDb lookup failed for $imdbId', error: e);
      return null;
    }
  }

  /// Plex's online metadata figures, or null when Plex couldn't be reached.
  Future<({int? budget, int? revenue})?> _fromPlex(
    String? plexKey,
    ExternalIds ids,
    Future<PlexDiscoverSession?> Function() session,
  ) async {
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
      return (budget: _positive(metadata?['budget']), revenue: _positive(metadata?['revenue']));
    } catch (e) {
      appLogger.d('Box office: Plex lookup failed', error: e);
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
