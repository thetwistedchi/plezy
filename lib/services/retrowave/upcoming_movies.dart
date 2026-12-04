import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../../media/media_item.dart';
import '../../models/trakt/trakt_catalog_media.dart';
import '../../utils/app_logger.dart';
import '../catalog/trakt_catalog_source.dart';
import '../trackers/trakt/trakt_constants.dart';
import 'json_store.dart';

/// Where an upcoming movie comes out.
enum UpcomingMovieRelease {
  /// In cinemas (Trakt's movie calendar).
  cinema('movies'),

  /// Digital / streaming release.
  streaming('streaming'),

  /// DVD and Blu-ray.
  disc('dvd');

  const UpcomingMovieRelease(this.path);

  /// Trakt calendar path segment.
  final String path;
}

/// One movie release on a day.
class UpcomingMovie {
  const UpcomingMovie({required this.release, required this.date, required this.media});

  final UpcomingMovieRelease release;

  /// Release day (local date, no time).
  final DateTime date;
  final TraktCatalogMedia media;

  String get key => '${release.name}:${media.ids.trakt ?? media.ids.slug ?? media.title}';

  /// Opens the app's details page for the movie (and its copy in a library).
  MediaItem get item => TraktCatalogSource.movieItem(media).toMediaItem();

  /// Rough "well known": has a poster and some votes or a trailer.
  bool get isNotable => media.images?.primaryPoster != null && ((media.votes ?? 0) > 0 || media.trailer != null);
}

/// Fork: movies coming to cinemas, streaming and disc over the next three
/// months, from Trakt's public calendars (no sign-in needed). Dates are the
/// ones Trakt has, mostly the US release.
class UpcomingMovies {
  UpcomingMovies._();
  static final instance = UpcomingMovies._();

  static const _days = 90;
  static const _maxAge = Duration(hours: 12);

  final Map<UpcomingMovieRelease, ValueNotifier<List<UpcomingMovie>?>> _lists = {
    for (final r in UpcomingMovieRelease.values) r: ValueNotifier(null),
  };
  final Map<UpcomingMovieRelease, Future<void>?> _loading = {};

  /// Releases whose last Trakt request failed (the list shown is then the
  /// last saved one, or empty).
  final Set<UpcomingMovieRelease> failed = {};

  /// Notifies when [release]'s list changes (null while loading the first time).
  ValueListenable<List<UpcomingMovie>?> listFor(UpcomingMovieRelease release) => _lists[release]!;

  /// Loads [release] from the cache, or Trakt when the cache is older than
  /// 12 hours (or [force]).
  Future<void> load(UpcomingMovieRelease release, {bool force = false}) =>
      _loading[release] ??= _load(release, force: force).whenComplete(() => _loading[release] = null);

  Future<void> _load(UpcomingMovieRelease release, {required bool force}) async {
    final key = 'upcoming_movies_${release.name}';
    Map<String, dynamic>? cached;
    try {
      final raw = await JsonStore.read(key);
      if (raw != null) cached = jsonDecode(raw) as Map<String, dynamic>;
    } catch (_) {}
    final at = DateTime.tryParse(cached?['at'] as String? ?? '');
    if (cached != null) _lists[release]!.value = _parse(release, cached['items']);
    if (!force && at != null && DateTime.now().difference(at) < _maxAge) return;

    final today = DateTime.now();
    final items = <dynamic>[];
    try {
      // Trakt takes at most 33 days per request.
      for (var offset = 0; offset < _days; offset += 30) {
        final start = today.add(Duration(days: offset));
        final date =
            '${start.year}-${start.month.toString().padLeft(2, '0')}-${start.day.toString().padLeft(2, '0')}';
        final res = await http
            .get(
              Uri.parse('${TraktConstants.apiBase}/calendars/all/${release.path}/$date/30?extended=full,images'),
              headers: TraktConstants.headers(),
            )
            .timeout(const Duration(seconds: 20));
        if (res.statusCode != 200) throw Exception('HTTP ${res.statusCode}');
        items.addAll(jsonDecode(utf8.decode(res.bodyBytes)) as List);
      }
    } catch (e) {
      appLogger.w('Upcoming movies (${release.name}): Trakt calendar failed', error: e);
      failed.add(release);
      final list = _lists[release]!;
      // Listeners hear about the failure even when the cached list stays.
      list.value = list.value == null ? const [] : List.of(list.value!);
      return;
    }
    failed.remove(release);
    _lists[release]!.value = _parse(release, items);
    appLogger.d('Upcoming movies (${release.name}): ${items.length} releases');
    unawaited(
      JsonStore.write(
        key,
        jsonEncode({'at': DateTime.now().toIso8601String(), 'items': items}),
      ).catchError((Object _) {}),
    );
  }

  static List<UpcomingMovie> _parse(UpcomingMovieRelease release, Object? items) {
    final today = DateTime.now();
    final from = DateTime(today.year, today.month, today.day);
    final seen = <String>{};
    final out = <UpcomingMovie>[];
    for (final raw in (items is List ? items : const []).whereType<Map>()) {
      try {
        final day = DateTime.tryParse(raw['released'] as String? ?? '');
        final movie = raw['movie'];
        if (day == null || movie is! Map) continue;
        final date = DateTime(day.year, day.month, day.day);
        if (date.isBefore(from)) continue;
        final m = UpcomingMovie(
          release: release,
          date: date,
          media: TraktCatalogMedia.fromJson(Map<String, dynamic>.from(movie)),
        );
        if ((m.media.title ?? '').isEmpty || !seen.add(m.key)) continue;
        out.add(m);
      } catch (_) {}
    }
    // By day, the better known first.
    out.sort((a, b) {
      final d = a.date.compareTo(b.date);
      return d != 0 ? d : (b.media.votes ?? 0).compareTo(a.media.votes ?? 0);
    });
    return out;
  }
}
