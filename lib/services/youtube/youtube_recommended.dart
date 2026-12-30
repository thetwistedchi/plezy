import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../utils/app_logger.dart';
import 'youtube_channels.dart';
import 'youtube_service.dart';
import 'youtube_settings.dart';
import 'youtube_tv_account.dart';

/// Fork: the videos YouTube recommends to the account (sign-in with a
/// code), kept so the row shows at once and is refreshed at most every
/// [maxAge].
class YouTubeRecommended extends ChangeNotifier {
  YouTubeRecommended._();

  static final YouTubeRecommended instance = YouTubeRecommended._();

  static const _kKey = 'youtube_recommended_v3';
  static const _kAtKey = 'youtube_recommended_v3_at';
  static const maxAge = Duration(hours: 1);

  SharedPreferences? _prefs;
  List<YouTubeVideo> _items = [];
  DateTime? updatedAt;
  bool loading = false;
  Future<bool>? _running;

  /// Recommendations older than this are left out.
  static const recentWindow = Duration(days: 7);

  /// At most this many from channels you don't follow.
  static const maxOthers = 4;

  /// Fork: how many the row shows.
  static const maxShown = 15;

  /// A video leaves the list once it was watched to the end (here, or
  /// elsewhere with the account), not when it was only opened or started.
  static bool _finished(String id) => (YouTubeSettings.instance.progressFraction(id) ?? 0) >= 0.95;

  /// The kept list: only videos from the last week, mostly from subscribed
  /// channels, with a few others mixed in (one after every three); without
  /// finished and hidden videos, muted channels and (with the setting off)
  /// Shorts.
  List<YouTubeVideo> get items => _itemsOf(_items);

  List<YouTubeVideo> _itemsOf(List<YouTubeVideo> source) {
    final recent = _pick(source, DateTime.now().subtract(recentWindow));
    // Fork: nothing recent left (YouTube's picks can be older): older
    // ones rather than an empty row.
    if (recent.isNotEmpty || source.isEmpty) return recent;
    return _pick(source, null);
  }

  /// Fork: why videos were left out, for the log after a refresh.
  String _whyLeftOut() {
    final settings = YouTubeSettings.instance;
    final since = DateTime.now().subtract(recentWindow);
    var hidden = 0, muted = 0, watched = 0, shorts = 0, old = 0;
    for (final v in _items) {
      if (settings.isHidden(v.id)) {
        hidden++;
      } else if (settings.isMuted(v.channelId, v.channelTitle)) {
        muted++;
      } else if (_finished(v.id)) {
        watched++;
      } else if (!settings.showShorts && v.isShort) {
        shorts++;
      } else if (v.publishedAt.isBefore(since)) {
        old++;
      }
    }
    return 'shown ${items.length}; left out: hidden $hidden, muted channel $muted, '
        'watched $watched, shorts $shorts, older than a week $old'
        '${settings.recommendedSubscribedOnly ? ', subscribed channels only' : ''}';
  }

  List<YouTubeVideo> _pick(List<YouTubeVideo> source, DateTime? since) {
    final settings = YouTubeSettings.instance;
    final subscribedNames = <String>{for (final c in YouTubeChannels.instance.channels) c.title.toLowerCase()};
    final subscribed = <String>{
      ...YouTubeChannels.instance.ids,
      for (final v in YouTubeService.instance.videos) v.channelId,
    };
    final fromSubscribed = <YouTubeVideo>[];
    final others = <YouTubeVideo>[];
    for (final v in source) {
      if (settings.isHidden(v.id) || settings.isMuted(v.channelId, v.channelTitle)) continue;
      if (_finished(v.id)) continue;
      if (!settings.showShorts && v.isShort) continue;
      if (since != null && v.publishedAt.isBefore(since)) continue;
      // Fork: the TV tiles don't always carry the channel id; the name
      // tells too.
      final isSubscribed =
          subscribed.contains(v.channelId) ||
          (v.channelTitle.isNotEmpty && subscribedNames.contains(v.channelTitle.toLowerCase()));
      (isSubscribed ? fromSubscribed : others).add(v);
    }
    if (settings.recommendedSubscribedOnly) others.clear();
    // Fork: the next video of a playlist being watched leads the row until
    // it is hidden ("Not interested") or watched.
    final next = _upNext;
    final upNext =
        next != null &&
            !settings.isHidden(next.id) &&
            !settings.isMuted(next.channelId, next.channelTitle) &&
            !_finished(next.id)
        ? next
        : null;
    if (upNext != null) {
      fromSubscribed.removeWhere((v) => v.id == upNext.id);
      others.removeWhere((v) => v.id == upNext.id);
    }
    final mixed = <YouTubeVideo>[];
    var otherIndex = 0;
    for (var i = 0; i < fromSubscribed.length; i++) {
      mixed.add(fromSubscribed[i]);
      if ((i + 1) % 3 == 0 && otherIndex < others.length && otherIndex < maxOthers) mixed.add(others[otherIndex++]);
    }
    while (otherIndex < others.length && otherIndex < maxOthers) {
      mixed.add(others[otherIndex++]);
    }
    // Fork: too few from subscribed channels: the others fill the row.
    final room = maxShown - (upNext == null ? 0 : 1);
    while (mixed.length < room && otherIndex < others.length) {
      mixed.add(others[otherIndex++]);
    }
    return [?upNext, ...mixed.take(room)];
  }

  /// Fork: YouTube's list often leaves out the upload time. It then comes
  /// from the subscription feed, the list before, or the video's page. Only
  /// videos the row would show are looked up; ones that turn out too old drop
  /// out and the next ones are looked up in their place.
  Future<void> _findUploadTimes(List<YouTubeVideo> videos) async {
    final before = {
      for (final v in _items)
        if (v.publishedKnown) v.id: v,
    };
    for (final v in videos) {
      if (v.publishedKnown) continue;
      final known = YouTubeService.instance.feedVideo(v.id) ?? before[v.id];
      if (known == null) continue;
      v.publishedAt = known.publishedAt;
      v.publishedKnown = true;
      if (v.viewCount == 0) v.viewCount = known.viewCount;
    }
    final tried = <String>{};
    final until = DateTime.now().add(_lookupTime);
    while (tried.length < _maxLookups) {
      final left = until.difference(DateTime.now());
      if (left <= Duration.zero) return;
      final open = [
        for (final v in _itemsOf(videos))
          if (!v.publishedKnown && !tried.contains(v.id)) v,
      ].take(_parallelLookups).toList();
      if (open.isEmpty) return;
      tried.addAll([for (final v in open) v.id]);
      await Future.wait([for (final v in open) _lookUp(v)]).timeout(left, onTimeout: () => const []);
    }
  }

  static const _lookupTime = Duration(seconds: 12);
  static const _maxLookups = 40;
  static const _parallelLookups = 5;

  /// Upload time and views from the video's page.
  Future<void> _lookUp(YouTubeVideo v) async {
    final page = await YouTubeService.instance.watchPageInfo(v.id);
    final date = page?.publishDate;
    if (date == null) return;
    v.publishedAt = date.toLocal();
    v.publishedKnown = true;
    if (v.viewCount == 0) v.viewCount = page?.viewCount ?? 0;
  }

  static const _kUpNext = 'youtube_recommended_up_next_v2';
  YouTubeVideo? _upNext;

  /// Fork: called by the player for the video [currentId] that plays: [next]
  /// is the following video of its playlist, or null when there is none
  /// (then a lead set for this very video is dropped: the playlist ended).
  Future<void> setUpNext(YouTubeVideo? next, {required String currentId}) async {
    await load();
    if (next == null) {
      if (_upNext?.id != currentId) return;
      _upNext = null;
      await _prefs!.remove(_kUpNext);
    } else {
      if (_upNext?.id == next.id) return;
      _upNext = next;
      await _prefs!.setString(_kUpNext, jsonEncode(next.toJson()));
      if (!next.publishedKnown) unawaited(_dateUpNext(next));
    }
    notifyListeners();
  }

  /// Fork: playlists don't name the upload time either.
  Future<void> _dateUpNext(YouTubeVideo next) async {
    await _lookUp(next);
    if (!next.publishedKnown || _upNext?.id != next.id) return;
    await _prefs!.setString(_kUpNext, jsonEncode(next.toJson()));
    notifyListeners();
  }

  Future<void> load() async {
    if (_prefs != null) return;
    _prefs = await SharedPreferences.getInstance();
    try {
      final raw = _prefs!.getString(_kUpNext);
      if (raw != null) _upNext = YouTubeVideo.fromJson(jsonDecode(raw) as Map<String, dynamic>);
    } catch (_) {}
    try {
      final raw = _prefs!.getString(_kKey);
      final list = raw == null ? const [] : jsonDecode(raw) as List;
      _items = [for (final e in list) ?YouTubeVideo.fromJson(e as Map<String, dynamic>)];
      final at = _prefs!.getInt(_kAtKey);
      updatedAt = at == null ? null : DateTime.fromMillisecondsSinceEpoch(at);
    } catch (_) {
      _items = [];
    }
    notifyListeners();
  }

  /// Reads the list again when it is older than [maxAge] (or [force]).
  Future<bool> refreshIfStale({bool force = false}) async {
    await load();
    final at = updatedAt;
    if (!force && at != null && DateTime.now().difference(at) < maxAge) return true;
    return _running ??= _refresh().whenComplete(() => _running = null);
  }

  /// Fork: from the sign-in with a code.
  static bool get available => YouTubeTvAccount.instance.isSignedIn;

  Future<bool> _refresh() async {
    if (!available) return false;
    loading = true;
    notifyListeners();
    try {
      final tv = YouTubeTvAccount.instance;
      final raw = await tv.recommended();
      appLogger.d('YouTube recommendations: ${raw?.length ?? 'no'} items read');
      if (raw == null) {
        appLogger.d('YouTube recommendations could not be read');
        return false;
      }
      final now = DateTime.now();
      final fresh = [
        for (final i in raw)
          if ((i['id'] as String? ?? '').isNotEmpty)
            YouTubeVideo(
              id: i['id'] as String,
              title: i['t'] as String? ?? '',
              channelId: i['ci'] as String? ?? '',
              channelTitle: i['c'] as String? ?? '',
              thumbnailUrl: 'https://i.ytimg.com/vi/${i['id']}/hqdefault.jpg',
              publishedAt: ((i['a'] as num?)?.toInt() ?? -1) < 0
                  ? now
                  : now.subtract(Duration(seconds: (i['a'] as num).toInt())),
              publishedKnown: ((i['a'] as num?)?.toInt() ?? -1) >= 0,
              viewCount: (i['v'] as num?)?.toInt() ?? 0,
              isShort: false,
              duration: Duration(seconds: (i['s'] as num?)?.toInt() ?? 0),
            ),
      ];
      // An empty answer (page changed, not signed in) keeps the last list.
      if (fresh.isEmpty) return false;
      await _findUploadTimes(fresh);
      _items = fresh;
      updatedAt = now;
      await _prefs!.setString(_kKey, jsonEncode([for (final v in _items) v.toJson()]));
      await _prefs!.setInt(_kAtKey, now.millisecondsSinceEpoch);
      appLogger.d('YouTube recommendations: ${fresh.length} videos, ${_whyLeftOut()}');
      return true;
    } catch (e) {
      appLogger.d('YouTube recommendations failed', error: e);
      return false;
    } finally {
      loading = false;
      notifyListeners();
    }
  }
}
