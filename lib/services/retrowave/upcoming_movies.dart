import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../../media/media_item.dart';
import '../../models/trakt/trakt_catalog_media.dart';
import '../../i18n/retro_strings.dart';
import '../../utils/app_logger.dart';
import '../settings_service.dart';
import 'upcoming_episodes.dart';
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
  UpcomingMovie({required this.release, required this.date, required this.media});

  final UpcomingMovieRelease release;

  /// Release day (local date, no time).
  final DateTime date;
  final TraktCatalogMedia media;

  String get key => '${release.name}:$id';

  /// The movie, whatever the release ("trakt:123").
  String get id => 'trakt:${media.ids.trakt ?? media.ids.slug ?? media.title}';

  /// Opens the app's details page for the movie (and its copy in a library).
  late final MediaItem item = TraktCatalogSource.movieItem(media).toMediaItem();

  /// Rough "well known": has a poster and some votes or a trailer.
  bool get isNotable => media.images?.primaryPoster != null && ((media.votes ?? 0) > 0 || media.trailer != null);
}

/// Fork: movies coming to cinemas, streaming and disc over the next three
/// months, from Trakt's public calendars (no sign-in needed). Dates are the
/// ones Trakt has, mostly the US release.
class UpcomingMovies {
  UpcomingMovies._();
  static final instance = UpcomingMovies._();

  static const moviesHubIdentifier = '_retrowave_upcoming_movies_';
  static const discsHubIdentifier = '_retrowave_upcoming_discs_';

  static String releaseLabel(UpcomingMovieRelease r) => switch (r) {
    UpcomingMovieRelease.cinema => RetroStrings.moviesCinema,
    UpcomingMovieRelease.streaming => RetroStrings.moviesStreaming,
    UpcomingMovieRelease.disc => RetroStrings.moviesDisc,
  };

  // ---- Home rows, hiding, reminders ----

  /// Card captions and release days of the movies in the lists, by the
  /// card's item key (see [UpcomingLabelScope]).
  final Map<String, String> _labels = {};
  final Map<String, DateTime> _days = {};

  String? labelFor(MediaItem item) => _labels['${item.serverId}:${item.id}'];

  final Map<String, UpcomingMovie> _movies = {};

  /// The movie a card in an Upcoming movies / on disc row stands for.
  UpcomingMovie? movieFor(MediaItem item) => _movies['${item.serverId}:${item.id}'];

  /// The release day as the end of that day, so the card's mark reads
  /// Today on the day itself.
  DateTime? dayFor(MediaItem item) => _days['${item.serverId}:${item.id}'];

  static String caption(UpcomingMovie m) => '${releaseLabel(m.release)} · ${UpcomingEpisodes.dayLabel(m.date)}';

  void _index() {
    _labels.clear();
    _days.clear();
    _movies.clear();
    // Discs first, so a movie in both reads with its cinema/streaming date.
    for (final r in const [UpcomingMovieRelease.disc, UpcomingMovieRelease.streaming, UpcomingMovieRelease.cinema]) {
      for (final m in (_lists[r]!.value ?? const <UpcomingMovie>[]).reversed) {
        final key = '${m.item.serverId}:${m.item.id}';
        _labels[key] = caption(m);
        _movies[key] = m;
        _days[key] = m.date.add(const Duration(hours: 23, minutes: 59));
      }
    }
  }

  /// Hidden movies, stored as "id", a tab, then the title.
  List<String> get _hiddenRaw => SettingsService.instance.read(SettingsService.upcomingMoviesHidden);

  Set<String> get hidden => {for (final e in _hiddenRaw) e.split('\t').first};

  Future<void> hide(UpcomingMovie m) async {
    await SettingsService.instance.write(SettingsService.upcomingMoviesHidden, [
      ..._hiddenRaw,
      '${m.id}\t${m.media.title ?? ''}',
    ]);
    _touch();
  }

  Future<void> unhide(String id) async {
    await SettingsService.instance.write(SettingsService.upcomingMoviesHidden, [
      for (final e in _hiddenRaw)
        if (e.split('\t').first != id) e,
    ]);
    _touch();
  }

  /// A hidden movie's title, for the restore dialog.
  String titleOf(String id) {
    for (final e in _hiddenRaw) {
      final parts = e.split('\t');
      if (parts.first == id && parts.length > 1 && parts[1].isNotEmpty) return parts[1];
    }
    return id;
  }

  bool reminds(UpcomingMovie m) =>
      SettingsService.instance.read(SettingsService.upcomingMovieReminders).contains(m.id);

  Future<void> setReminder(UpcomingMovie m, bool on) async {
    final list = SettingsService.instance.read(SettingsService.upcomingMovieReminders).where((id) => id != m.id);
    await SettingsService.instance.write(SettingsService.upcomingMovieReminders, [...list, if (on) m.id]);
    _touch();
    if (on) unawaited(checkReminders());
  }

  /// Bumps on hiding, reminders and list changes (Home rows, screens).
  final ValueNotifier<int> changes = ValueNotifier(0);
  void _touch() => changes.value++;

  /// The visible movies of [releases] by day, merged (a movie once, with
  /// its earliest release), without hidden ones; [notableOnly] as on the
  /// screen. Null while none of the lists has loaded.
  List<UpcomingMovie>? visible(Iterable<UpcomingMovieRelease> releases, {bool? notableOnly}) {
    final lists = [for (final r in releases) _lists[r]!.value];
    if (lists.isEmpty || lists.every((l) => l == null)) return null;
    final bool notable = notableOnly ?? SettingsService.instance.read(SettingsService.upcomingMoviesNotable) == true;
    final hide = hidden;
    final byId = <String, UpcomingMovie>{};
    for (final l in lists) {
      for (final m in l ?? const <UpcomingMovie>[]) {
        if (hide.contains(m.id) || (notable && !m.isNotable)) continue;
        final known = byId[m.id];
        if (known == null || m.date.isBefore(known.date)) byId[m.id] = m;
      }
    }
    return byId.values.toList()..sort((a, b) {
      final d = a.date.compareTo(b.date);
      return d != 0 ? d : (b.media.votes ?? 0).compareTo(a.media.votes ?? 0);
    });
  }

  /// Called for each reminded movie on its release day (once).
  static void Function(UpcomingMovie m)? onReminder;
  Timer? _reminderTimer;

  /// Loads the lists that reminders need and checks them now and every
  /// 30 minutes.
  Future<void> startReminders() async {
    _reminderTimer ??= Timer.periodic(const Duration(minutes: 30), (_) => unawaited(checkReminders()));
    await checkReminders();
  }

  Future<void> checkReminders() async {
    final ids = SettingsService.instance.read(SettingsService.upcomingMovieReminders).toSet();
    if (ids.isEmpty) return;
    for (final r in UpcomingMovieRelease.values) {
      await load(r);
    }
    final announced = <String>[];
    try {
      final raw = await JsonStore.read('upcoming_movies_announced');
      if (raw != null) announced.addAll((jsonDecode(raw) as List).whereType<String>());
    } catch (_) {}
    final today = DateTime.now();
    final due = [
      for (final r in UpcomingMovieRelease.values)
        for (final m in _lists[r]!.value ?? const <UpcomingMovie>[])
          if (ids.contains(m.id) &&
              UpcomingEpisodes.dayOffset(m.date) == 0 &&
              !announced.contains('${m.key}@${m.date.toIso8601String()}') &&
              today.hour >= 8)
            m,
    ];
    if (due.isEmpty) return;
    announced.addAll(due.map((m) => '${m.key}@${m.date.toIso8601String()}'));
    unawaited(
      JsonStore.write(
        'upcoming_movies_announced',
        jsonEncode(announced.length > 300 ? announced.sublist(announced.length - 300) : announced),
      ).catchError((Object _) {}),
    );
    for (final m in due) {
      onReminder?.call(m);
    }
  }

  static const _windowDays = 90;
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
    if (cached != null) _set(release, _parse(release, cached['items']));
    if (!force && at != null && DateTime.now().difference(at) < _maxAge) return;

    final today = DateTime.now();
    final items = <dynamic>[];
    try {
      // Trakt takes at most 33 days per request.
      for (var offset = 0; offset < _windowDays; offset += 30) {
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
      _set(release, list.value == null ? const [] : List.of(list.value!));
      return;
    }
    failed.remove(release);
    _set(release, _parse(release, items));
    appLogger.d('Upcoming movies (${release.name}): ${items.length} releases');
    unawaited(
      JsonStore.write(
        key,
        jsonEncode({'at': DateTime.now().toIso8601String(), 'items': items}),
      ).catchError((Object _) {}),
    );
  }

  void _set(UpcomingMovieRelease release, List<UpcomingMovie> list) {
    _lists[release]!.value = list;
    _index();
    _touch();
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
