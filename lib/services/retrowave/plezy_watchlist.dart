import 'dart:async';
import 'dart:convert';

import 'package:collection/collection.dart';
import 'package:flutter/widgets.dart';
import 'package:provider/provider.dart';

import '../../media/ids.dart';
import '../../media/media_item.dart';
import '../../media/media_kind.dart';
import '../../media/media_playlist.dart';
import '../../media/media_server_client.dart';
import '../../profiles/active_profile_provider.dart';
import '../../providers/multi_server_provider.dart';
import '../../utils/app_logger.dart';
import '../../utils/global_key_utils.dart';
import '../../utils/watch_state_notifier.dart';
import '../jellyfin_client.dart';
import '../multi_server_manager.dart';
import '../settings_service.dart';
import 'json_store.dart';

/// Fork: Plezy's own watchlist, apart from the Plex, Trakt etc. ones. Kept
/// as a playlist on each title's own server, so every device signed in as
/// the same user has the same list.
///
/// A playlist can't hold a show (servers turn it into all its episodes), so
/// a show is kept as one of its episodes and any episode in the playlist
/// stands for its show.
///
/// The playlists are read at most every five minutes (or when asked); the
/// result is kept on the device per profile, so Home shows it at once.
class PlezyWatchlist {
  PlezyWatchlist._();
  static final instance = PlezyWatchlist._();

  /// Hub identifier of the Home row.
  static const hubIdentifier = '_retrowave_watchlist_';

  /// Never translated: it is how the other devices find the list.
  static const playlistTitle = 'Plezy Watchlist';

  static const _maxAge = Duration(minutes: 5);
  static const _pageSize = 100;

  /// The titles, last added first. Null until loaded.
  final ValueNotifier<List<MediaItem>?> items = ValueNotifier(null);

  MultiServerManager? _servers;
  String _profile = '';
  bool _restored = false;
  DateTime? _at;
  String _scope = '';
  String _stored = '';
  Future<void>? _running;
  bool _again = false;

  /// Raised by every change of the list or profile: a read that started
  /// before it is outdated and thrown away.
  int _generation = 0;

  /// Changes run one after another.
  Future<void> _changes = Future<void>.value();
  StreamSubscription<WatchStateEvent>? _watchEvents;
  final Map<String, Timer> _showChecks = {};

  static bool supports(MediaItem item) =>
      (item.kind == MediaKind.movie || item.kind == MediaKind.show) && item.serverId != null;

  bool contains(MediaItem item) => items.value?.any((i) => i.globalKey == item.globalKey) ?? false;

  void _attach(BuildContext context) {
    _servers = Provider.of<MultiServerProvider?>(context, listen: false)?.serverManager;
    final profile = Provider.of<ActiveProfileProvider?>(context, listen: false)?.activeId ?? '';
    if (profile == _profile) {
      _watchEvents ??= WatchStateNotifier().stream.listen(_onWatched);
      return;
    }
    // Listened to anew per profile: what the previous one watched no longer
    // counts.
    unawaited(_watchEvents?.cancel());
    _watchEvents = WatchStateNotifier().stream.listen(_onWatched);
    _profile = profile;
    _restored = false;
    _at = null;
    _stored = '';
    _generation++;
    _again = true;
    for (final timer in _showChecks.values) {
      timer.cancel();
    }
    _showChecks.clear();
    items.value = null;
  }

  // ── Reading ────────────────────────────────────────────────────────

  Future<void> refresh(BuildContext context, {bool force = false}) {
    _attach(context);
    return _refresh(force: force);
  }

  Future<void> _refresh({bool force = false}) {
    final running = _running;
    if (running != null) {
      if (force) _again = true;
      return running;
    }
    return _running = _read(force).whenComplete(() => _running = null);
  }

  Future<void> _read(bool force) async {
    var forced = force;
    do {
      _again = false;
      await _restore();
      final clients = _servers?.visibleOnlineClients ?? const <String, MediaServerClient>{};
      // No server yet: keep what is there.
      if (clients.isEmpty) {
        items.value ??= const [];
        return;
      }
      final scope = (clients.keys.toList()..sort()).join(',');
      final at = _at;
      if (!forced && scope == _scope && at != null && DateTime.now().difference(at) < _maxAge) continue;
      final generation = _generation;
      final lists = await Future.wait([for (final e in clients.entries) _readServer(e.key, e.value)]);
      if (generation != _generation) {
        _again = true;
        forced = true;
        continue;
      }
      // Servers that are offline or failed keep their titles as last seen;
      // those of a removed server go.
      final waiting = {...?_servers?.registeredServerIds}.difference({for (final l in lists.nonNulls) l.serverId});
      final kept = [
        for (final i in items.value ?? const <MediaItem>[])
          if (waiting.contains(i.serverId)) i,
      ];
      final read = lists.nonNulls.toList()..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
      _set([for (final l in read) ...l.items, ...kept]);
      // Asked again sooner when a server did not answer.
      _at = lists.contains(null) ? DateTime.now().subtract(_maxAge - const Duration(seconds: 30)) : DateTime.now();
      _scope = scope;
      forced = true;
    } while (_again);
  }

  /// One server's titles, last added first. Null when it did not answer.
  Future<({String serverId, int updatedAt, List<MediaItem> items})?> _readServer(
    String serverId,
    MediaServerClient client,
  ) async {
    try {
      final known = {for (final i in items.value ?? const <MediaItem>[]) i.globalKey: i};
      final playlists = await _playlists(client);
      final entries = [for (final p in playlists) ...await _entries(client, p.id)];
      final shows = <String>{
        for (final e in entries)
          if (e.kind == MediaKind.episode) ?e.grandparentId,
      }.toList();
      final byId = <String, MediaItem>{};
      // A few at a time: small servers answer many requests slowly.
      for (final ids in shows.slices(6)) {
        await Future.wait([
          for (final id in ids)
            () async {
              MediaItem? show;
              try {
                show = await client.fetchItem(id);
              } catch (e) {
                appLogger.d('Plezy watchlist: show $id not read', error: e);
              }
              show ??= known[buildGlobalKey(ServerId(serverId), id)];
              if (show != null) byId[id] = show;
            }(),
        ]);
      }
      final seen = <String>{};
      final result = <MediaItem>[];
      for (final entry in entries.reversed) {
        final item = switch (entry.kind) {
          MediaKind.movie => entry,
          MediaKind.episode => byId[entry.grandparentId],
          _ => null,
        };
        if (item != null && seen.add(item.id)) result.add(item);
      }
      final updatedAt = [for (final p in playlists) p.updatedAt ?? 0].fold(0, (a, b) => a > b ? a : b);
      return (serverId: serverId, updatedAt: updatedAt, items: result);
    } catch (e) {
      appLogger.d('Plezy watchlist: server $serverId not read', error: e);
      return null;
    }
  }

  /// Jellyfin and Emby can show a user the playlists of others, so the list
  /// carries the user's name there.
  static String _titleOn(MediaServerClient client) =>
      client is JellyfinClient ? '$playlistTitle (${client.connection.userName})' : playlistTitle;

  /// The watchlist playlist. More than one when two devices created it at
  /// the same time; they are read as one.
  static Future<List<MediaPlaylist>> _playlists(MediaServerClient client) async {
    final title = _titleOn(client);
    final result = <MediaPlaylist>[];
    for (var offset = 0; ; offset += _pageSize) {
      final page = await client.fetchPlaylistsPage(smart: false, start: offset, size: _pageSize);
      result.addAll(page.items.where((p) => !p.smart && p.title == title));
      if (page.items.length < _pageSize) return result;
    }
  }

  static Future<List<MediaItem>> _entries(MediaServerClient client, String playlistId) async {
    final result = <MediaItem>[];
    for (var offset = 0; ; offset += _pageSize) {
      final page = await client.fetchPlaylistPage(playlistId, start: offset, size: _pageSize);
      result.addAll(page.items);
      if (page.items.length < _pageSize) return result;
    }
  }

  // ── Changing ───────────────────────────────────────────────────────

  /// Adds or removes [item]. The list changes at once and goes back when
  /// the server refuses, which throws.
  Future<void> setListed(BuildContext context, MediaItem item, {required bool listed}) {
    _attach(context);
    return _setListed(item, listed: listed);
  }

  Future<void> _setListed(MediaItem item, {required bool listed}) async {
    final profile = _profile;
    await _restore();
    if (profile != _profile) return;
    final client = _servers?.visibleOnlineClients[item.serverId];
    if (client == null) throw StateError('Plezy watchlist: server of ${item.globalKey} is offline');
    _generation++;
    _show(item, listed);
    final change = _changes.then((_) => listed ? _add(client, item) : _remove(client, item));
    _changes = change.catchError((Object _) {});
    try {
      await change;
    } catch (_) {
      if (profile == _profile) _show(item, !listed);
      rethrow;
    } finally {
      _generation++;
      unawaited(_refresh(force: true));
    }
  }

  void _show(MediaItem item, bool listed) => _set([
    if (listed) item,
    for (final i in items.value ?? const <MediaItem>[])
      if (i.globalKey != item.globalKey) i,
  ]);

  static bool _standsFor(MediaItem entry, MediaItem item) =>
      item.kind == MediaKind.show ? entry.grandparentId == item.id : entry.id == item.id;

  static Future<void> _add(MediaServerClient client, MediaItem item) async {
    final playlists = await _playlists(client);
    for (final playlist in playlists) {
      if ((await _entries(client, playlist.id)).any((e) => _standsFor(e, item))) return;
    }
    var entry = item;
    if (item.kind == MediaKind.show) {
      final episodes = await client.fetchPlayableDescendantsPage(item.id, start: 0, size: 1);
      final first = episodes.items.firstOrNull;
      if (first == null) throw StateError('Plezy watchlist: ${item.globalKey} has no episodes');
      entry = first;
    }
    final playlist = playlists.firstOrNull;
    if (playlist != null) {
      if (!await client.addToPlaylist(playlistId: playlist.id, items: [entry])) {
        throw StateError('Plezy watchlist: ${item.globalKey} not added');
      }
      return;
    }
    final title = _titleOn(client);
    final created = client is JellyfinClient
        ? await client.createPlaylist(title: title, items: [entry], private: true)
        : await client.createPlaylist(title: title, items: [entry]);
    if (created == null) throw StateError('Plezy watchlist: playlist not created');
  }

  static Future<void> _remove(MediaServerClient client, MediaItem item) async {
    for (final playlist in await _playlists(client)) {
      for (final entry in await _entries(client, playlist.id)) {
        if (!_standsFor(entry, item)) continue;
        if (!await client.removeFromPlaylist(playlistId: playlist.id, item: entry)) {
          throw StateError('Plezy watchlist: ${item.globalKey} not removed');
        }
      }
    }
  }

  // ── Removing watched titles ────────────────────────────────────────

  /// Only what is watched from now on: a title added to be seen again stays.
  void _onWatched(WatchStateEvent event) {
    if (event.isNowWatched != true) return;
    if (!SettingsService.instance.read(SettingsService.watchlistRemoveWatched)) return;
    final keys = {event.globalKey, for (final id in event.parentChain) buildGlobalKey(event.serverId, id)};
    final item = items.value?.firstWhereOrNull((i) => keys.contains(i.globalKey));
    if (item == null) return;
    if (item.kind != MediaKind.show) {
      unawaited(_removeWatched(item));
      return;
    }
    // Whether that was the last episode is asked once playback has settled.
    _showChecks.remove(item.globalKey)?.cancel();
    _showChecks[item.globalKey] = Timer(const Duration(seconds: 20), () async {
      _showChecks.remove(item.globalKey);
      try {
        final show = await _servers?.visibleOnlineClients[item.serverId]?.fetchItem(item.id);
        if (show != null && show.isWatched && contains(item)) await _removeWatched(item);
      } catch (e) {
        appLogger.d('Plezy watchlist: watched state not read', error: e);
      }
    });
  }

  Future<void> _removeWatched(MediaItem item) async {
    try {
      await _setListed(item, listed: false);
    } catch (e) {
      appLogger.d('Plezy watchlist: watched title not removed', error: e);
    }
  }

  // ── On the device ──────────────────────────────────────────────────

  String get _storeKey => 'retro_plezy_watchlist_$_profile';

  void _set(List<MediaItem> list) {
    final json = jsonEncode([for (final i in list) i.copyWith(raw: null).toJson()]);
    if (items.value != null && json == _stored) return;
    _stored = json;
    items.value = list;
    unawaited(
      JsonStore.write(_storeKey, json).catchError((Object e) {
        appLogger.d('Plezy watchlist: storing the list failed', error: e);
      }),
    );
  }

  Future<void> _restore() async {
    if (_restored) return;
    final profile = _profile;
    String? raw;
    try {
      raw = await JsonStore.read(_storeKey);
    } catch (e) {
      appLogger.d('Plezy watchlist: stored list unreadable', error: e);
    }
    if (_restored || profile != _profile) return;
    _restored = true;
    if (raw == null || items.value != null) return;
    try {
      items.value = [
        for (final e in (jsonDecode(raw) as List).whereType<Map>()) MediaItem.fromJson(Map<String, dynamic>.from(e)),
      ];
      _stored = raw;
    } catch (e) {
      appLogger.d('Plezy watchlist: stored list unreadable', error: e);
    }
  }
}
