import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../../i18n/strings.g.dart';
import '../../media/media_item.dart';
import '../../utils/app_logger.dart';
import 'json_store.dart';

/// One film of a series, in the series' order.
int? _earliest(int? a, int? b) => a == null ? b : (b == null || a < b ? a : b);

class FilmSeriesPart {
  const FilmSeriesPart({required this.title, this.imdb, this.year, this.ordinal});

  final String title;
  final String? imdb;
  final int? year;
  final double? ordinal;

  Map<String, Object?> toJson() => {'t': title, 'i': imdb, 'y': year, 'o': ordinal};

  static FilmSeriesPart fromJson(Map<String, dynamic> j) => FilmSeriesPart(
    title: j['t'] as String? ?? '',
    imdb: j['i'] as String?,
    year: (j['y'] as num?)?.toInt(),
    ordinal: (j['o'] as num?)?.toDouble(),
  );
}

/// Fork: the film series a movie belongs to (Wikidata "part of the series",
/// P179) with every part, so the details page can show which are missing
/// from the library. Cached on the device for 30 days (misses for 7).
class FilmSeries {
  FilmSeries._();
  static final instance = FilmSeries._();

  static const _cacheKey = 'retrowave_film_series_v2';
  static const _userAgent = 'PlezyRetrowave/1.0 (https://github.com/thetwistedchi/plezy)';
  final _inFlight = <String, Future<({String name, List<FilmSeriesPart> parts})?>>{};

  Future<({String name, List<FilmSeriesPart> parts})?> lookup(String imdb) {
    return _inFlight[imdb] ??= _lookup(imdb).whenComplete(() {
      _inFlight.remove(imdb);
    });
  }

  Future<({String name, List<FilmSeriesPart> parts})?> _lookup(String imdb) async {
    final lang = LocaleSettings.currentLocale.languageCode;
    final cacheId = '$lang:$imdb';
    final cache = await _lookupCache();
    final hit = cache[cacheId];
    if (hit is Map<String, dynamic>) {
      final at = DateTime.fromMillisecondsSinceEpoch((hit['at'] as num?)?.toInt() ?? 0);
      final name = hit['name'] as String?;
      final maxAge = name == null ? const Duration(days: 7) : const Duration(days: 30);
      if (DateTime.now().difference(at) < maxAge) {
        if (name == null) return null;
        return (
          name: name,
          parts: [
            for (final p in (hit['parts'] as List? ?? const [])) FilmSeriesPart.fromJson(p as Map<String, dynamic>),
          ],
        );
      }
    }

    final id = imdb.replaceAll('"', '');
    final query =
        'SELECT ?s ?sLabel ?m ?mLabel ?imdb ?date ?ord WHERE { '
        '?film wdt:P345 "$id" ; wdt:P179 ?s . '
        '?m wdt:P179 ?s . '
        'VALUES ?type { wd:Q11424 wd:Q24869 wd:Q506240 wd:Q202866 wd:Q24862 } ?m wdt:P31 ?type . '
        'OPTIONAL { ?m wdt:P345 ?imdb } OPTIONAL { ?m wdt:P577 ?date } '
        'OPTIONAL { ?m p:P179 ?st . ?st ps:P179 ?s ; pq:P1545 ?ord } '
        'SERVICE wikibase:label { bd:serviceParam wikibase:language "$lang,en". } } LIMIT 200';
    ({String name, List<FilmSeriesPart> parts})? result;
    try {
      final response = await http
          .get(
            Uri.https('query.wikidata.org', '/sparql', {'query': query, 'format': 'json'}),
            headers: {'Accept': 'application/sparql-results+json', 'User-Agent': _userAgent},
          )
          .timeout(const Duration(seconds: 12));
      if (response.statusCode != 200) throw Exception('Wikidata ${response.statusCode}');
      final json = jsonDecode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
      final rows = ((json['results'] as Map?)?['bindings'] as List? ?? const []).whereType<Map>();
      String? value(Map row, String key) => (row[key] as Map?)?['value'] as String?;
      // A film can sit in several series (a trilogy and a wider franchise);
      // the smallest one is the closest.
      final bySeries = <String, Map<String, FilmSeriesPart>>{};
      final names = <String, String>{};
      for (final row in rows) {
        final series = value(row, 's');
        final film = value(row, 'm');
        if (series == null || film == null) continue;
        names[series] = value(row, 'sLabel') ?? '';
        final parts = bySeries.putIfAbsent(series, () => {});
        final date = value(row, 'date');
        parts[film] = FilmSeriesPart(
          title: value(row, 'mLabel') ?? '',
          imdb: value(row, 'imdb') ?? parts[film]?.imdb,
          // A film has a release date per country and festival: the earliest
          // is its year (later ones gave e.g. 2016 for a 2009 film).
          year: _earliest(
            date != null && date.length >= 4 ? int.tryParse(date.substring(0, 4)) : null,
            parts[film]?.year,
          ),
          ordinal: double.tryParse(value(row, 'ord') ?? '') ?? parts[film]?.ordinal,
        );
      }
      final candidates = bySeries.entries.where((e) => e.value.length >= 2).toList()
        ..sort((a, b) => a.value.length.compareTo(b.value.length));
      if (candidates.isNotEmpty) {
        final pick = candidates.first;
        final parts =
            pick.value.values.where((p) => p.title.isNotEmpty && !RegExp(r'^Q\d+$').hasMatch(p.title)).toList()
              ..sort((a, b) {
                final o = (a.ordinal ?? 1e9).compareTo(b.ordinal ?? 1e9);
                return o != 0 ? o : (a.year ?? 9999).compareTo(b.year ?? 9999);
              });
        if (parts.length >= 2) result = (name: names[pick.key] ?? '', parts: parts);
      }
    } catch (e) {
      appLogger.d('Film series lookup failed for $imdb', error: e);
      return null;
    }
    cache[cacheId] = {
      'at': DateTime.now().millisecondsSinceEpoch,
      'name': result?.name,
      if (result != null) 'parts': [for (final p in result.parts) p.toJson()],
    };
    if (cache.length > 800) cache.remove(cache.keys.first);
    _scheduleSave(_cacheKey, cache);
    return result;
  }

  // Both caches are held in memory and written to their own files a moment
  // after a change (see [JsonStore]).
  Future<Map<String, dynamic>>? _lookupLoading;

  Future<Map<String, dynamic>> _lookupCache() => _lookupLoading ??= _read(_cacheKey);

  static Future<Map<String, dynamic>> _read(String key) async {
    try {
      return Map<String, dynamic>.from(jsonDecode(await JsonStore.read(key) ?? '{}') as Map);
    } catch (_) {
      return {};
    }
  }

  final _saveTimers = <String, Timer>{};

  void _scheduleSave(String key, Map<String, dynamic> cache) {
    _saveTimers[key]?.cancel();
    _saveTimers[key] = Timer(const Duration(seconds: 3), () async {
      try {
        await JsonStore.write(key, jsonEncode(cache));
      } catch (e) {
        appLogger.d('Film series: saving $key failed', error: e);
      }
    });
  }

  static const _ownedKey = 'retrowave_film_series_owned_v2';
  Future<Map<String, dynamic>>? _ownedLoading;

  Future<Map<String, dynamic>> _ownedCache() => _ownedLoading ??= _read(_ownedKey);

  /// The series as last shown on [movie]'s page, with the parts that were
  /// found in the library, so the page can show it before the lookups end.
  Future<({String name, List<({FilmSeriesPart part, MediaItem? owned})> parts})?> lastShown(MediaItem movie) async {
    final hit = (await _ownedCache())[movie.globalKey];
    if (hit is! Map) return null;
    try {
      return (
        name: hit['name'] as String,
        parts: [
          for (final p in hit['parts'] as List)
            (
              part: FilmSeriesPart.fromJson(Map<String, dynamic>.from(p['p'] as Map)),
              owned: p['o'] is Map ? MediaItem.fromJson(Map<String, dynamic>.from(p['o'] as Map)) : null,
            ),
        ],
      );
    } catch (_) {
      return null;
    }
  }

  /// Keeps what [movie]'s page shows (owned parts without their raw data).
  Future<void> remember(
    MediaItem movie,
    ({String name, List<({FilmSeriesPart part, MediaItem? owned})> parts}) series,
  ) async {
    final cache = await _ownedCache();
    cache.remove(movie.globalKey);
    cache[movie.globalKey] = {
      'name': series.name,
      'parts': [
        for (final e in series.parts) {'p': e.part.toJson(), 'o': e.owned?.copyWith(raw: null).toJson()},
      ],
    };
    while (cache.length > 400) {
      cache.remove(cache.keys.first);
    }
    _scheduleSave(_ownedKey, cache);
  }
}
