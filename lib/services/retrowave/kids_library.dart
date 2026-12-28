import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../../media/library_query.dart';
import '../../media/media_item.dart';
import '../../media/media_kind.dart';
import '../../media/media_library.dart';
import '../../media/media_server_client.dart';
import '../../utils/app_logger.dart';
import '../settings_service.dart';
import 'json_store.dart';

/// Fork: the Kids library. Kids, family and animation movies and shows from
/// every visible movie and TV library of all servers, rated at most
/// [SettingsService.kidsMaxAge] (or not rated).
///
/// The libraries are read at most every 12 hours (or when asked); the result
/// is kept on the device, so the Home row and the page show at once.
class KidsLibrary {
  KidsLibrary._();
  static final instance = KidsLibrary._();

  /// Hub identifier of the Home row.
  static const hubIdentifier = '_retrowave_kids_';
  static const newHubIdentifier = '_retrowave_kids_new_';

  static const _storeKey = 'retrowave_kids_v3';
  static const _maxAge = Duration(hours: 12);

  /// The titles, newest additions first. Null until loaded or scanned.
  final ValueNotifier<List<MediaItem>?> items = ValueNotifier(null);

  DateTime? _at;
  int? _limit;
  String _scope = '';
  bool _restored = false;
  Future<void>? _running;
  int _generation = 0;

  /// The age limits offered in the settings (FSK steps).
  static const ageChoices = [0, 6, 12, 16];

  /// Scans [libraries] unless the last scan (same age limit and libraries)
  /// is recent or one is running. [hiddenKeys]: library global keys left out
  /// (hidden libraries never feed the Kids library).
  Future<void> refresh(
    List<MediaLibrary> libraries,
    Set<String> hiddenKeys,
    MediaServerClient? Function(String serverId) clientFor, {
    bool force = false,
  }) async {
    await _restore();
    final limit = SettingsService.instance.read(SettingsService.kidsMaxAge);
    final sources = _sources(libraries, hiddenKeys);
    // Libraries not loaded yet: keep what is there.
    if (sources.isEmpty) return;
    final scope = (sources.map((l) => l.globalKey).toList()..sort()).join(',');
    final at = _at;
    final fresh = at != null && DateTime.now().difference(at) < _maxAge;
    if (!force && fresh && _limit == limit && _scope == scope) return;
    final running = _running;
    if (!force && running != null) return running;
    final generation = ++_generation;
    final scan = _scan(sources, clientFor, limit, scope, () => generation != _generation);
    _running = scan;
    return scan.whenComplete(() {
      if (generation == _generation) _running = null;
    });
  }

  static List<MediaLibrary> _sources(List<MediaLibrary> libraries, Set<String> hiddenKeys) => [
    for (final l in libraries)
      if ((l.kind == MediaKind.movie || l.kind == MediaKind.show) &&
          l.serverId != null &&
          !hiddenKeys.contains(l.globalKey))
        l,
  ];

  Future<void> _scan(
    List<MediaLibrary> sources,
    MediaServerClient? Function(String serverId) clientFor,
    int limit,
    String scope,
    bool Function() isStale,
  ) async {
    // Clients are looked up now: the caller's context may be gone later.
    final clients = <String, MediaServerClient?>{for (final l in sources) l.serverId!: clientFor(l.serverId!)};
    final result = <MediaItem>[];
    // Titles hidden by hand count as seen.
    final seen = hidden;
    for (final library in sources) {
      if (isStale()) return;
      final client = clients[library.serverId!];
      if (client == null) continue;
      try {
        // In pages of 2000 (a library of any size is read whole).
        final items = <MediaItem>[];
        const pageSize = 2000;
        for (var offset = 0; ; offset += pageSize) {
          if (isStale()) return;
          final page = await client.fetchLibraryPagedContent(
            library.id,
            libraryKind: library.kind,
            query: LibraryQuery(kind: library.kind, offset: offset, limit: pageSize),
          );
          items.addAll(page.items);
          // A total of 0 means the server didn't say; read on until a short page.
          if (page.items.length < pageSize || (page.totalCount > 0 && items.length >= page.totalCount)) break;
        }
        for (final item in items) {
          if (item.kind != MediaKind.movie && item.kind != MediaKind.show) continue;
          if (!allows(item, limit)) continue;
          // The same title on several servers is listed once.
          if (!seen.add(keyOf(item))) continue;
          result.add(item);
        }
      } catch (e) {
        appLogger.d('Kids: library ${library.title} failed', error: e);
      }
    }
    if (isStale()) return;
    result.sort((a, b) => (b.addedAt ?? 0).compareTo(a.addedAt ?? 0));
    appLogger.i('Kids: ${result.length} titles up to age $limit from ${sources.length} libraries');
    items.value = result;
    _at = DateTime.now();
    _limit = limit;
    _scope = scope;
    unawaited(_store(result));
  }

  /// Whether [item] belongs in the Kids library at age [limit]: never with
  /// an adult genre (horror, thriller, crime, war, erotic); rated at most
  /// [limit] as a kids, family or animation title; not rated only as a kids
  /// or family title (an animation tag alone is not enough there).
  static bool allows(MediaItem item, int limit) {
    final genres = item.genres;
    if (hasAdultGenre(genres)) return false;
    final age = ageOf(item.contentRating);
    if (age == null) return isKidsTitle(genres, strict: true);
    return age <= limit && isKidsTitle(genres);
  }

  static final _adultGenre = RegExp(
    r'\b(horror|thriller|crime|krimi\w*|kriminal\w*|war|krieg\w*|erotic|erotik|adult|hentai|sexploitation|splatter|gore)\b',
  );

  /// Whether [genres] hold one that keeps a title out of the Kids library.
  static bool hasAdultGenre(List<String>? genres) =>
      genres != null && genres.any((g) => _adultGenre.hasMatch(g.toLowerCase()));

  /// Key of a title across servers (kind, title, year).
  static String keyOf(MediaItem item) =>
      '${item.kind.id}:${(item.title ?? '').trim().toLowerCase()}:${item.year ?? ''}';

  /// Titles left out by hand ("Hide from Kids"), by [keyOf].
  Set<String> get hidden => SettingsService.instance.read(SettingsService.kidsHidden).toSet();

  /// Whether [item] is in the Kids library now.
  bool contains(MediaItem item) {
    final key = keyOf(item);
    return items.value?.any((i) => keyOf(i) == key) ?? false;
  }

  /// Leaves [item] out of the Kids library on every server.
  Future<void> hide(MediaItem item) async {
    final key = keyOf(item);
    await SettingsService.instance.write(SettingsService.kidsHidden, {...hidden, key}.toList());
    final list = items.value;
    if (list == null) return;
    final next = [
      for (final i in list)
        if (keyOf(i) != key) i,
    ];
    items.value = next;
    unawaited(_store(next));
  }

  static final _countryPrefix = RegExp(r'^[a-z]{2}/');
  static final _number = RegExp(r'(\d{1,2})');

  /// The minimum age a content rating stands for, or null when it names
  /// none (unrated, unknown). Covers FSK, the MPAA and US TV ratings, the
  /// BBFC and plain numbers ("12", "de/12", "FSK 12", "ab 12").
  static int? ageOf(String? rating) {
    if (rating == null) return null;
    final r = rating.trim().toLowerCase().replaceFirst(_countryPrefix, '').trim();
    if (r.isEmpty) return null;
    switch (r) {
      case 'g' || 'tv-g' || 'tv-y' || 'u' || 'uc' || 'e' || 'all' || 'al' || 'o.al.' || 'ohne altersbeschränkung':
        return 0;
      case 'pg' || 'tv-pg' || 'tv-y7' || 'tv-y7-fv':
        return 6;
      case 'pg-13' || 'tv-14' || '12a':
        return 12;
      case 'r' || 'tv-ma' || 'm' || 'ma15+':
        return 16;
      case 'nc-17' || 'x' || 'xxx' || 'r18' || 'r18+':
        return 18;
      case 'nr' || 'not rated' || 'unrated' || 'approved' || 'passed':
        return null;
    }
    final match = _number.firstMatch(r);
    return match == null ? null : int.tryParse(match.group(1)!);
  }

  static const _kidsGenres = ['kids', 'kinder', 'children', 'family', 'familie'];
  static const _animationGenres = ['animation', 'zeichentrick'];

  /// Whether [genres] mark a title as made for children. [strict]: only
  /// kids or family genres count, not animation.
  static bool isKidsTitle(List<String>? genres, {bool strict = false}) {
    if (genres == null) return false;
    for (final g in genres) {
      final lower = g.toLowerCase();
      if (_kidsGenres.any(lower.contains)) return true;
      if (!strict && _animationGenres.any(lower.contains)) return true;
    }
    return false;
  }

  Future<void> _restore() async {
    if (_restored) return;
    _restored = true;
    try {
      final raw = await JsonStore.read(_storeKey);
      if (raw == null) return;
      final json = jsonDecode(raw) as Map<String, dynamic>;
      items.value ??= [
        for (final e in (json['items'] as List).whereType<Map>()) MediaItem.fromJson(Map<String, dynamic>.from(e)),
      ];
      _at = DateTime.fromMillisecondsSinceEpoch((json['at'] as num?)?.toInt() ?? 0);
      _limit = (json['limit'] as num?)?.toInt();
      _scope = json['scope'] as String? ?? '';
    } catch (e) {
      appLogger.d('Kids: stored list unreadable', error: e);
    }
  }

  Future<void> _store(List<MediaItem> list) async {
    try {
      await JsonStore.write(
        _storeKey,
        jsonEncode({
          // The scan time, not now: hiding a title must not make an old
          // list look fresh.
          'at': (_at ?? DateTime.now()).millisecondsSinceEpoch,
          'limit': _limit,
          'scope': _scope,
          'items': [for (final i in list) i.copyWith(raw: null).toJson()],
        }),
      );
    } catch (e) {
      appLogger.d('Kids: storing the list failed', error: e);
    }
  }
}
