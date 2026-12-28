import 'dart:async';
import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:http/http.dart' as http;
import 'package:local_notifier/local_notifier.dart';

import '../../i18n/retro_strings.dart';
import '../../media/catalog_item_ref.dart';
import '../../media/library_query.dart';
import '../../media/media_item.dart';
import '../../media/media_kind.dart';
import '../../media/media_library.dart';
import '../../media/media_server_client.dart';
import '../../models/trakt/trakt_catalog_media.dart';
import '../../utils/app_logger.dart';
import '../catalog/trakt_catalog_source.dart';
import '../settings_service.dart';
import '../trackers/trakt/trakt_tracker.dart';
import 'json_store.dart';
import 'upcoming_movies.dart';

/// One upcoming episode of a show in the library.
class UpcomingEpisode {
  const UpcomingEpisode({required this.show, required this.airs, this.name, this.season, this.number, this.network});

  /// The show as the server knows it (opens its details page).
  final MediaItem show;
  final DateTime airs;
  final String? name;
  final int? season;
  final int? number;
  final String? network;

  String get code => season != null && number != null ? 'S$season E$number' : '';

  /// Fork: aired already (kept for a few days, see [UpcomingEpisodes]).
  bool get hasAired => airs.isBefore(DateTime.now());

  /// Same show and episode (a show's title stands for it across servers).
  String get identity => '${(show.title ?? '').trim().toLowerCase()}|$season|$number|${airs.toUtc().toIso8601String()}';
}

/// Fork: next air dates from TVmaze (no account or key), plus the Trakt
/// calendar when signed in to Trakt, shared by the
/// Upcoming episodes screen, the Home row and the TV library tab.
///
/// TVmaze allows about 20 calls per 10 seconds, so calls are spaced out and
/// answers are kept on the device: a show's TVmaze id and status for 30
/// days, the next episode for 12 hours. Ended shows cost no calls after the
/// first check.
class UpcomingEpisodes {
  UpcomingEpisodes._();
  static final instance = UpcomingEpisodes._();

  /// Hub identifier of the Home row.
  static const hubIdentifier = '_retrowave_upcoming_';

  static const _cacheKey = 'retrowave_upcoming_v1';
  static const _showMaxAge = Duration(days: 30);
  static const _nextMaxAge = Duration(hours: 12);
  static const _missMaxAge = Duration(days: 7);
  static const _spacing = Duration(milliseconds: 550);

  Map<String, dynamic>? _cache;
  DateTime _lastCall = DateTime.fromMillisecondsSinceEpoch(0);
  Future<void> _queue = Future.value();
  Timer? _saveTimer;

  /// Card captions for the Home row and library tab, keyed by
  /// `serverId:itemId`. Only read under an [UpcomingLabelScope].
  final _labels = <String, String>{};

  String? labelFor(MediaItem item) => _labels['${item.serverId}:${item.id}'];

  /// Fork: when the episode a card stands for airs (or aired), for its
  /// Today / Tomorrow / Aired mark. Read under an [UpcomingLabelScope].
  final _airs = <String, DateTime>{};

  DateTime? airsFor(MediaItem item) => _airs['${item.serverId}:${item.id}'];

  /// Captions and air times for [list] (sorted by air time): a show with an
  /// aired and a coming episode is labelled with the coming one.
  void _relabel(List<UpcomingEpisode> list) {
    _labels.clear();
    _airs.clear();
    for (final e in list) {
      final key = '${e.show.serverId}:${e.show.id}';
      _labels[key] = caption(e);
      _airs[key] = e.airs;
    }
  }

  /// Fork: how long an aired episode stays listed (at least a few hours).
  static Duration get _keepAired {
    final days = SettingsService.instance.read(SettingsService.upcomingKeepAiredDays);
    return days <= 0 ? const Duration(hours: 3) : Duration(days: days);
  }

  /// [next] (a new scan) plus the aired episodes of [previous] still kept:
  /// a scan only finds what comes next, so what aired since would vanish.
  static List<UpcomingEpisode> _withAired(List<UpcomingEpisode> previous, List<UpcomingEpisode> next) {
    final since = DateTime.now().subtract(_keepAired);
    final known = {for (final e in next) e.identity};
    final kept = [
      for (final e in previous)
        if (e.hasAired && e.airs.isAfter(since) && !known.contains(e.identity)) e,
    ];
    if (kept.isEmpty) return next;
    return [...kept, ...next]..sort((a, b) => a.airs.compareTo(b.airs));
  }

  /// Fork: drops aired episodes past the keep setting (after it changed).
  void pruneAired() {
    final list = all.value;
    if (list == null) return;
    final since = DateTime.now().subtract(_keepAired);
    final kept = [
      for (final e in list)
        if (e.airs.isAfter(since)) e,
    ];
    if (kept.length == list.length) return;
    _relabel(kept);
    all.value = kept;
    unawaited(_storeAll(kept));
  }

  // ---- Reminders ----

  static String _remindKey(MediaItem show) => (show.title ?? '').trim().toLowerCase();

  /// Fork: whether new episodes of [show] are announced when they air.
  bool reminds(MediaItem show) =>
      SettingsService.instance.read(SettingsService.upcomingReminders).contains(_remindKey(show));

  Future<void> setReminder(MediaItem show, bool on) async {
    final key = _remindKey(show);
    if (key.isEmpty) return;
    final current = SettingsService.instance.read(SettingsService.upcomingReminders).toSet();
    on ? current.add(key) : current.remove(key);
    await SettingsService.instance.write(SettingsService.upcomingReminders, current.toList());
    reminderChanges.value++;
    if (on) unawaited(checkReminders());
  }

  /// Bumped when a reminder is switched (for the bells on screen).
  final ValueNotifier<int> reminderChanges = ValueNotifier(0);

  /// Called with each announced episode (the app shows it and can open the
  /// show); set by the app.
  static void Function(UpcomingEpisode episode)? onReminder;

  Timer? _reminderTimer;

  /// Fork: at app start: the stored list is read and reminders checked,
  /// also when Upcoming isn't opened.
  Future<void> startReminders() async {
    await _restoreAll();
    await checkReminders();
  }

  /// Announces episodes of reminded shows that aired in the last two days
  /// and weren't announced yet (also those that aired while the app was
  /// closed). Runs after each scan and every 5 minutes.
  Future<void> checkReminders() async {
    _reminderTimer ??= Timer.periodic(const Duration(minutes: 5), (_) => unawaited(checkReminders()));
    final list = all.value;
    final reminders = SettingsService.instance.read(SettingsService.upcomingReminders).toSet();
    if (list == null || reminders.isEmpty) return;
    final cache = await _load();
    final announced = ((cache['announced'] as List?) ?? const []).whereType<String>().toList();
    final now = DateTime.now();
    final due = [
      for (final e in list)
        if (reminders.contains(_remindKey(e.show)) &&
            !e.airs.isAfter(now) &&
            now.difference(e.airs) < const Duration(days: 2) &&
            !announced.contains(e.identity))
          e,
    ];
    if (due.isEmpty) return;
    announced.addAll(due.map((e) => e.identity));
    cache['announced'] = announced.length > 300 ? announced.sublist(announced.length - 300) : announced;
    _scheduleSave();
    for (final e in due) {
      onReminder?.call(e);
    }
  }

  /// Fork: shows left out of Upcoming (`serverId:id`).
  Set<String> get hidden => SettingsService.instance.read(SettingsService.upcomingHiddenShows).toSet();

  Future<void> hide(MediaItem show) async {
    final key = '${show.serverId}:${show.id}';
    final cache = await _load();
    ((cache['titles'] ??= <String, dynamic>{}) as Map<String, dynamic>)[key] = show.title;
    _scheduleSave();
    await SettingsService.instance.write(SettingsService.upcomingHiddenShows, [...hidden, key]);
    final list = all.value;
    if (list != null) {
      final title = (show.title ?? '').trim().toLowerCase();
      final next = [
        for (final e in list)
          if ('${e.show.serverId}:${e.show.id}' != key && (e.show.title ?? '').trim().toLowerCase() != title) e,
      ];
      all.value = next;
      unawaited(_storeAll(next));
    }
  }

  /// Title of a hidden show, as it was when hidden.
  Future<String> hiddenTitle(String key) async => ((await _load())['titles'] as Map?)?[key] as String? ?? key;

  /// Shows again what [hide] left out; it turns up with the next scan.
  Future<void> unhide(String key) async {
    await SettingsService.instance.write(SettingsService.upcomingHiddenShows, [
      for (final k in hidden)
        if (k != key) k,
    ]);
  }

  /// Upcoming episodes for [shows] (show items), soonest first. [onProgress]
  /// reports partial results as lookups finish. [isCancelled] stops early.
  Future<List<UpcomingEpisode>> forShows(
    List<MediaItem> shows,
    MediaServerClient? Function(MediaItem show) clientFor, {
    void Function(List<UpcomingEpisode> soFar, int done)? onProgress,
    bool Function()? isCancelled,
  }) async {
    final results = <UpcomingEpisode>[];
    // Fork: the same show on several servers (or libraries) is listed once.
    final seen = <String>{};
    final hiddenShows = hidden;
    // A hidden show stays hidden on every server, matched by its title.
    final titles = ((await _load())['titles'] as Map?) ?? const {};
    final hiddenTitles = {
      for (final k in hiddenShows)
        if (titles[k] is String) (titles[k] as String).trim().toLowerCase(),
    };
    var done = 0;
    for (final show in shows) {
      if (isCancelled?.call() ?? false) break;
      if (hiddenShows.contains('${show.serverId}:${show.id}') ||
          hiddenTitles.contains((show.title ?? '').trim().toLowerCase())) {
        done++;
        continue;
      }
      try {
        final client = clientFor(show);
        if (client != null) {
          final ids = await _idsFor(show, client);
          final title = (show.title ?? '').trim().toLowerCase();
          final keys = [
            if (ids.tvdb != null) 'tvdb:${ids.tvdb}',
            if (ids.imdb != null) 'imdb:${ids.imdb}',
            if (title.isNotEmpty) 'title:$title:${show.year ?? ''}',
          ];
          final duplicate = keys.any(seen.contains);
          seen.addAll(keys);
          final found = duplicate ? null : await _next(tvdb: ids.tvdb, imdb: ids.imdb);
          // The same TVmaze show reached through different ids.
          final next = found != null && seen.add('tvmaze:${found.show}') ? found : null;
          if (next != null) {
            final e = UpcomingEpisode(
              show: show,
              airs: next.airs,
              name: next.name,
              season: next.season,
              number: next.number,
              network: next.network,
            );
            results.add(e);
            _labels['${show.serverId}:${show.id}'] = caption(e);
            _airs['${show.serverId}:${show.id}'] = e.airs;
          }
        }
      } catch (e) {
        appLogger.d('Upcoming: lookup failed for ${show.title}', error: e);
      }
      done++;
      if (onProgress != null) {
        results.sort((a, b) => a.airs.compareTo(b.airs));
        onProgress(List.of(results), done);
      }
    }
    results.sort((a, b) => a.airs.compareTo(b.airs));
    return results;
  }

  /// The show's TVDB / IMDb id, kept on the device so later scans need no
  /// server request per show.
  Future<({int? tvdb, String? imdb})> _idsFor(MediaItem show, MediaServerClient client) async {
    final cache = await _load();
    final ids = (cache['ids'] ??= <String, dynamic>{}) as Map<String, dynamic>;
    final key = '${show.serverId}:${show.id}';
    final known = ids[key];
    if (known is Map) return (tvdb: (known['t'] as num?)?.toInt(), imdb: known['i'] as String?);
    final fetched = await client.fetchExternalIds(show.id);
    ids[key] = {'t': fetched.tvdb, 'i': fetched.imdb};
    _scheduleSave();
    return (tvdb: fetched.tvdb, imdb: fetched.imdb);
  }

  /// The latest scan over every visible TV library (Home row, Upcoming
  /// screen). Null until the first scan finished.
  final ValueNotifier<List<UpcomingEpisode>?> all = ValueNotifier(null);
  final ValueNotifier<({int done, int total})?> allProgress = ValueNotifier(null);
  DateTime? _allAt;
  Future<void>? _allRunning;

  /// Scans the shows of [libraries] (TV libraries), unless a scan finished
  /// in the last [maxAge] or one is running.
  Future<void> refreshAll(
    List<MediaLibrary> libraries,
    MediaServerClient? Function(String serverId) clientFor, {
    Duration maxAge = const Duration(hours: 1),
    bool force = false,
  }) async {
    await _restoreAll();
    final at = _allAt;
    if (!force && at != null && DateTime.now().difference(at) < maxAge) return Future.value();
    final running = _allRunning;
    if (!force && running != null) return running;
    // A forced scan (other servers picked) replaces a running one.
    final generation = ++_generation;
    final scan = _scanAll(libraries, clientFor, () => generation != _generation);
    _allRunning = scan;
    return scan.whenComplete(() {
      if (generation == _generation) _allRunning = null;
    });
  }

  int _generation = 0;

  static const _listKey = 'retrowave_upcoming_list_v1';
  bool _restored = false;

  /// Fork: the last finished scan, kept on the device, so Upcoming and the
  /// Home row show at once after a restart while a new scan runs.
  Future<void> _restoreAll() async {
    if (_restored) return;
    _restored = true;
    try {
      final raw = await JsonStore.read(_listKey);
      if (raw == null) return;
      final json = jsonDecode(raw) as Map<String, dynamic>;
      final list = [
        for (final e in (json['items'] as List).whereType<Map>())
          UpcomingEpisode(
            show: MediaItem.fromJson(Map<String, dynamic>.from(e['show'] as Map)),
            airs: DateTime.parse(e['airs'] as String).toLocal(),
            name: e['name'] as String?,
            season: (e['season'] as num?)?.toInt(),
            number: (e['number'] as num?)?.toInt(),
            network: e['network'] as String?,
          ),
      ];
      // Aired episodes stay for the chosen days (see _keepAired).
      final since = DateTime.now().subtract(_keepAired);
      final current = [
        for (final e in list)
          if (e.airs.isAfter(since)) e,
      ];
      if (all.value == null) {
        _relabel(current);
        all.value = current;
      }
      unawaited(checkReminders());
      // A list made with a different Trakt sign-in (or before the Trakt
      // calendar was checked) is shown, but scanned again right away.
      final sameTrakt = json['trakt'] == (TraktTracker.instance.client != null);
      if (sameTrakt) _allAt ??= DateTime.fromMillisecondsSinceEpoch((json['at'] as num?)?.toInt() ?? 0);
    } catch (e) {
      appLogger.d('Upcoming: stored list unreadable', error: e);
    }
  }

  Future<void> _storeAll(List<UpcomingEpisode> list) async {
    try {
      await JsonStore.write(
        _listKey,
        jsonEncode({
          'at': DateTime.now().millisecondsSinceEpoch,
          'trakt': TraktTracker.instance.client != null,
          'items': [
            for (final e in list)
              {
                // Trakt entries keep their catalog data (it is what they open).
                'show': (e.show.isCatalogItem ? e.show : e.show.copyWith(raw: null)).toJson(),
                'airs': e.airs.toUtc().toIso8601String(),
                'name': e.name,
                'season': e.season,
                'number': e.number,
                'network': e.network,
              },
          ],
        }),
      );
    } catch (e) {
      appLogger.d('Upcoming: storing the list failed', error: e);
    }
  }

  Future<void> _scanAll(
    List<MediaLibrary> libraries,
    MediaServerClient? Function(String serverId) clientFor,
    bool Function() isStale,
  ) async {
    final off = SettingsService.instance.read(SettingsService.upcomingServersOff).toSet();
    final showLibraries = libraries
        .where((l) => l.kind == MediaKind.show && l.serverId != null && !off.contains(l.serverId))
        .toList();
    // Clients are looked up now: the caller's context may be gone (Home
    // rebuilt, screen closed) long before the scan ends.
    final clients = <String, MediaServerClient?>{for (final l in showLibraries) l.serverId!: clientFor(l.serverId!)};
    if (showLibraries.isEmpty) {
      // Every server switched off: nothing to show.
      if (libraries.any((l) => l.kind == MediaKind.show)) {
        all.value = const [];
        _allAt = DateTime.now();
        unawaited(_storeAll(const []));
      }
      return;
    }
    final shows = <MediaItem>[];
    for (final library in showLibraries) {
      if (isStale()) return;
      final client = clients[library.serverId!];
      if (client == null) continue;
      try {
        final page = await client.fetchLibraryPagedContent(
          library.id,
          libraryKind: library.kind,
          query: LibraryQuery(kind: library.kind, limit: 5000),
        );
        shows.addAll(page.items.where((i) => i.kind == MediaKind.show));
      } catch (e) {
        appLogger.d('Upcoming: library ${library.title} failed', error: e);
      }
    }
    // Shows being watched first, so the likely ones turn up early.
    shows.sort((a, b) => ((b.viewedLeafCount ?? 0) > 0 ? 1 : 0).compareTo((a.viewedLeafCount ?? 0) > 0 ? 1 : 0));
    allProgress.value = (done: 0, total: shows.length);
    if (isStale()) return;
    final hadList = all.value?.isNotEmpty ?? false;
    final results = await forShows(
      shows,
      (show) => clients[show.serverId],
      isCancelled: isStale,
      onProgress: (soFar, done) {
        if (isStale()) return;
        allProgress.value = (done: done, total: shows.length);
        // With a stored list on screen, only the finished scan replaces it.
        if (!hadList && (all.value == null || soFar.length != (all.value?.length ?? 0))) all.value = soFar;
      },
    );
    if (isStale()) return;
    final withTrakt = await _withTrakt(results, shows);
    if (isStale()) return;
    final merged = _withAired(all.value ?? const [], withTrakt);
    _relabel(merged);
    all.value = merged;
    unawaited(_storeAll(merged));
    allProgress.value = null;
    _allAt = DateTime.now();
    unawaited(checkReminders());
  }

  /// Fork: the next 30 days of the Trakt calendar (shows followed on
  /// Trakt), when signed in to Trakt. A show from a library that TVmaze had
  /// nothing for is added with its library entry; a show in no library is
  /// added as a Trakt entry (opens its Trakt page). Shows already listed
  /// keep their TVmaze date.
  Future<List<UpcomingEpisode>> _withTrakt(List<UpcomingEpisode> results, List<MediaItem> shows) async {
    final client = TraktTracker.instance.client;
    if (client == null) {
      appLogger.d('Upcoming: not signed in to Trakt, calendar skipped');
      return results;
    }
    final List<dynamic> calendar;
    try {
      calendar = await client.getMyShowsCalendar(DateTime.now(), 30);
    } catch (e) {
      appLogger.w('Upcoming: Trakt calendar failed', error: e);
      return results;
    }
    appLogger.i('Upcoming: Trakt calendar has ${calendar.length} episodes');
    final cache = await _load();
    final ids = (cache['ids'] as Map?) ?? const {};
    final hiddenShows = hidden;
    final titles = (cache['titles'] as Map?) ?? const {};
    final hiddenTitles = {
      for (final k in hiddenShows)
        if (titles[k] is String) (titles[k] as String).trim().toLowerCase(),
    };
    String norm(String? title) => (title ?? '').trim().toLowerCase();
    // Library shows by their ids and title.
    final library = <String, MediaItem>{};
    for (final show in shows) {
      final known = ids['${show.serverId}:${show.id}'];
      if (known is Map) {
        if (known['t'] != null) library.putIfAbsent('tvdb:${known['t']}', () => show);
        if (known['i'] != null) library.putIfAbsent('imdb:${known['i']}', () => show);
      }
      library.putIfAbsent('title:${norm(show.title)}:${show.year ?? ''}', () => show);
    }
    final listed = {for (final e in results) norm(e.show.title)};
    final catalog = TraktCatalogSource(client);
    final now = DateTime.now().subtract(const Duration(minutes: 30));
    final added = <String>{};
    final extra = <UpcomingEpisode>[];
    // The calendar is in air order: the first entry of a show is its next.
    for (final raw in calendar.whereType<Map>()) {
      try {
        final entry = Map<String, dynamic>.from(raw);
        final airs = DateTime.tryParse(entry['first_aired'] as String? ?? '')?.toLocal();
        final showJson = entry['show'];
        if (airs == null || airs.isBefore(now) || showJson is! Map) continue;
        final media = TraktCatalogMedia.fromJson(Map<String, dynamic>.from(showJson));
        final key = 'trakt:${media.ids.trakt ?? media.ids.slug ?? norm(media.title)}';
        if (!added.add(key)) continue;
        final title = norm(media.title);
        if (title.isEmpty || listed.contains(title) || hiddenTitles.contains(title)) continue;
        final match = [
          if (media.ids.tvdb != null) library['tvdb:${media.ids.tvdb}'],
          if (media.ids.imdb != null) library['imdb:${media.ids.imdb}'],
          library['title:$title:${media.year ?? ''}'],
        ].nonNulls.firstOrNull;
        if (match != null && hiddenShows.contains('${match.serverId}:${match.id}')) continue;
        final episode = entry['episode'] is Map ? Map<String, dynamic>.from(entry['episode'] as Map) : const {};
        final e = UpcomingEpisode(
          show: match ?? catalog.showItem(media).toMediaItem(),
          airs: airs,
          name: episode['title'] as String?,
          season: (episode['season'] as num?)?.toInt(),
          number: (episode['number'] as num?)?.toInt(),
          network: media.network,
        );
        extra.add(e);
        listed.add(title);
        _labels['${e.show.serverId}:${e.show.id}'] = caption(e);
        _airs['${e.show.serverId}:${e.show.id}'] = e.airs;
      } catch (e) {
        appLogger.d('Upcoming: Trakt calendar entry unreadable', error: e);
      }
    }
    appLogger.i('Upcoming: ${extra.length} shows added from the Trakt calendar');
    if (extra.isEmpty) return results;
    return [...results, ...extra]..sort((a, b) => a.airs.compareTo(b.airs));
  }

  /// "S2 E5 · Tomorrow 21:00"; aired: "S2 E5 · Aired yesterday".
  static String caption(UpcomingEpisode e) {
    if (e.hasAired) {
      return [e.code, '${RetroStrings.aired} ${dayLabel(e.airs)}'].where((s) => s.isNotEmpty).join(' · ');
    }
    final time = '${e.airs.hour.toString().padLeft(2, '0')}:${e.airs.minute.toString().padLeft(2, '0')}';
    return [e.code, '${dayLabel(e.airs)} $time'].where((s) => s.isNotEmpty).join(' · ');
  }

  /// Days from today to [d] (negative: past).
  static int dayOffset(DateTime d) {
    final today = DateTime.now();
    return DateTime(d.year, d.month, d.day).difference(DateTime(today.year, today.month, today.day)).inDays;
  }

  static String dayLabel(DateTime d) {
    final days = dayOffset(d);
    if (days == 0) return RetroStrings.today;
    if (days == 1) return RetroStrings.tomorrow;
    if (days == -1) return RetroStrings.yesterday;
    return '${d.day}.${d.month}.${d.year}';
  }

  Future<({int show, String? name, int? season, int? number, DateTime airs, String? network})?> _next({
    int? tvdb,
    String? imdb,
  }) async {
    final key = tvdb != null ? 'tvdb:$tvdb' : (imdb != null ? 'imdb:$imdb' : null);
    if (key == null) return null;
    final cache = await _load();
    final now = DateTime.now();

    var show = cache[key] as Map<String, dynamic>?;
    final showAt = DateTime.fromMillisecondsSinceEpoch((show?['at'] as num?)?.toInt() ?? 0);
    final showMax = show?['id'] == null ? _missMaxAge : _showMaxAge;
    if (show == null || now.difference(showAt) > showMax) {
      final query = tvdb != null ? {'thetvdb': '$tvdb'} : {'imdb': imdb!};
      final json = await _get(Uri.https('api.tvmaze.com', '/lookup/shows', query));
      show = {
        'at': now.millisecondsSinceEpoch,
        'id': json?['id'],
        'ended': json?['status'] == 'Ended',
        'network': ((json?['network'] ?? json?['webChannel']) as Map?)?['name'],
      };
      cache[key] = show;
      _scheduleSave();
    }
    final id = (show['id'] as num?)?.toInt();
    if (id == null || show['ended'] == true) return null;

    var next = show['next'] as Map<String, dynamic>?;
    final nextAt = DateTime.fromMillisecondsSinceEpoch((next?['at'] as num?)?.toInt() ?? 0);
    final stored = DateTime.tryParse(next?['airs'] as String? ?? '');
    // Fork: a show with no next episode, or one weeks away, is asked again
    // after 3 days instead of every 12 hours (dates rarely move that far
    // ahead); one airing within a week keeps the 12 hours.
    final soon = stored != null && stored.difference(now) < const Duration(days: 7);
    final maxAge = soon ? _nextMaxAge : const Duration(days: 3);
    final stale = next == null || now.difference(nextAt) > maxAge || (stored != null && stored.isBefore(now));
    if (stale) {
      final json = await _get(Uri.https('api.tvmaze.com', '/shows/$id', {'embed': 'nextepisode'}));
      if (json == null) return null;
      final ep = (json['_embedded'] as Map?)?['nextepisode'] as Map?;
      final airs = ep == null
          ? null
          : (DateTime.tryParse(ep['airstamp'] as String? ?? '') ?? DateTime.tryParse(ep['airdate'] as String? ?? ''));
      next = {
        'at': now.millisecondsSinceEpoch,
        'airs': airs?.toUtc().toIso8601String(),
        'name': ep?['name'],
        'season': ep?['season'],
        'number': ep?['number'],
      };
      show['ended'] = json['status'] == 'Ended';
      show['next'] = next;
      _scheduleSave();
    }
    final airs = DateTime.tryParse(next['airs'] as String? ?? '');
    if (airs == null) return null;
    return (
      show: id,
      name: next['name'] as String?,
      season: (next['season'] as num?)?.toInt(),
      number: (next['number'] as num?)?.toInt(),
      airs: airs.toLocal(),
      network: show['network'] as String?,
    );
  }

  /// One TVmaze call at a time, spaced to stay under the rate limit.
  Future<Map<String, dynamic>?> _get(Uri uri) {
    final completer = Completer<Map<String, dynamic>?>();
    _queue = _queue.then((_) async {
      final wait = _spacing - DateTime.now().difference(_lastCall);
      if (!wait.isNegative) await Future<void>.delayed(wait);
      _lastCall = DateTime.now();
      try {
        var response = await http.get(uri).timeout(const Duration(seconds: 10));
        if (response.statusCode == 429) {
          await Future<void>.delayed(const Duration(seconds: 10));
          response = await http.get(uri).timeout(const Duration(seconds: 10));
        }
        completer.complete(response.statusCode == 200 ? jsonDecode(response.body) as Map<String, dynamic> : null);
      } catch (e) {
        completer.completeError(e);
      }
    });
    return completer.future;
  }

  Future<Map<String, dynamic>>? _loading;

  /// One read shared by concurrent callers.
  Future<Map<String, dynamic>> _load() => _loading ??= () async {
    try {
      _cache = jsonDecode(await JsonStore.read(_cacheKey) ?? '{}') as Map<String, dynamic>;
    } catch (_) {
      _cache = {};
    }
    return _cache!;
  }();

  void _scheduleSave() {
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(seconds: 2), () async {
      final cache = _cache;
      if (cache == null) return;
      try {
        await JsonStore.write(_cacheKey, jsonEncode(cache));
      } catch (e) {
        appLogger.d('Upcoming: saving the cache failed', error: e);
      }
    });
  }
}

/// Fork: Windows notifications for reminded shows (see
/// [UpcomingEpisodes.checkReminders]).
class UpcomingNotifier {
  UpcomingNotifier._();

  static bool _setUp = false;

  static Future<void> show(String title, String body, void Function() onOpen) async {
    try {
      if (!_setUp) {
        await localNotifier.setup(appName: 'Plezy Retrowave');
        _setUp = true;
      }
      final notification = LocalNotification(title: title, body: body);
      notification.onClick = onOpen;
      await notification.show();
    } catch (e) {
      appLogger.w('Upcoming notification failed', error: e);
    }
  }
}

/// Marks a subtree whose media cards show the upcoming episode caption
/// instead of their usual metadata line.
class UpcomingLabelScope extends InheritedWidget {
  const UpcomingLabelScope({super.key, this.movies = false, required super.child});

  /// Fork: an Upcoming movies / on disc row (no Trakt mark on its cards).
  final bool movies;

  static bool active(BuildContext context) => context.getInheritedWidgetOfExactType<UpcomingLabelScope>() != null;

  static bool moviesIn(BuildContext context) =>
      context.getInheritedWidgetOfExactType<UpcomingLabelScope>()?.movies ?? false;

  /// The caption for [item] when [context] is under a scope.
  static String? labelIn(BuildContext context, MediaItem item) =>
      active(context) ? UpcomingEpisodes.instance.labelFor(item) ?? UpcomingMovies.instance.labelFor(item) : null;

  /// The release / air day for the card's Today / Tomorrow mark.
  static DateTime? dayOf(MediaItem item) =>
      UpcomingEpisodes.instance.airsFor(item) ?? UpcomingMovies.instance.dayFor(item);

  /// Whether a Home row is one of the Upcoming rows.
  static bool isUpcomingHub(String? identifier) =>
      identifier == UpcomingEpisodes.hubIdentifier ||
      identifier == UpcomingMovies.moviesHubIdentifier ||
      identifier == UpcomingMovies.discsHubIdentifier;

  /// [child] under the scope when [identifier] is an Upcoming row.
  static Widget wrap(String? identifier, Widget child) => isUpcomingHub(identifier)
      ? UpcomingLabelScope(movies: identifier != UpcomingEpisodes.hubIdentifier, child: child)
      : child;

  @override
  bool updateShouldNotify(UpcomingLabelScope oldWidget) => false;
}
