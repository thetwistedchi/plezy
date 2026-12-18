import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../utils/app_logger.dart';
import 'youtube_channels.dart';
import 'youtube_service.dart';
import 'youtube_settings.dart';
import 'youtube_tv_account.dart';
import 'youtube_webview.dart';

/// Fork: the videos youtube.com recommends to the signed-in account, read
/// from its home page in the hidden view and kept, so the row shows at once
/// and is refreshed at most every [maxAge].
class YouTubeRecommended extends ChangeNotifier {
  YouTubeRecommended._();

  static final YouTubeRecommended instance = YouTubeRecommended._();

  static const _kKey = 'youtube_recommended_v2';
  static const _kAtKey = 'youtube_recommended_v2_at';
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

  /// The kept list: only videos from the last week, mostly from subscribed
  /// channels, with a few others mixed in (one after every three); without
  /// watched and hidden videos, muted channels and (with the setting off)
  /// Shorts.
  List<YouTubeVideo> get items {
    final settings = YouTubeSettings.instance;
    final since = DateTime.now().subtract(recentWindow);
    final subscribed = <String>{
      ...YouTubeChannels.instance.ids,
      for (final v in YouTubeService.instance.videos) v.channelId,
    };
    final fromSubscribed = <YouTubeVideo>[];
    final others = <YouTubeVideo>[];
    for (final v in _items) {
      if (settings.isHidden(v.id) || settings.isMuted(v.channelId)) continue;
      // Fork: videos opened in the app, or watched to the end elsewhere
      // (progress from the YouTube account), don't come back here.
      // Fork: one opened just now stays until it ran for about 30 seconds.
      final position = settings.progressOf(v.id)?.position ?? 0;
      if (position >= 30 || (settings.progressFraction(v.id) ?? 0) >= 0.9) continue;
      if (settings.isWatched(v.id) && !settings.openedThisRun.contains(v.id)) continue;
      if (!settings.showShorts && v.isShort) continue;
      if (v.publishedAt.isBefore(since)) continue;
      (subscribed.contains(v.channelId) ? fromSubscribed : others).add(v);
    }
    if (settings.recommendedSubscribedOnly) others.clear();
    final mixed = <YouTubeVideo>[];
    var otherIndex = 0;
    for (var i = 0; i < fromSubscribed.length; i++) {
      mixed.add(fromSubscribed[i]);
      if ((i + 1) % 3 == 0 && otherIndex < others.length && otherIndex < maxOthers) mixed.add(others[otherIndex++]);
    }
    while (otherIndex < others.length && otherIndex < maxOthers) {
      mixed.add(others[otherIndex++]);
    }
    return mixed;
  }

  Future<void> load() async {
    if (_prefs != null) return;
    _prefs = await SharedPreferences.getInstance();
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

  /// Fork: from the sign-in with a code (any device) or the player's
  /// youtube.com sign-in (Windows).
  static bool get available => YouTubeWebView.isSupported || YouTubeTvAccount.instance.isSignedIn;

  Future<bool> _refresh() async {
    if (!available) return false;
    loading = true;
    notifyListeners();
    try {
      final tv = YouTubeTvAccount.instance;
      final raw = tv.usedForLists ? await tv.recommended() : await YouTubeWebView.recommended();
      appLogger.d('YouTube recommendations: ${raw?.length ?? 'no'} items read (${tv.usedForLists ? 'code sign-in' : 'player'})');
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
              // No age found: treated as old and left out; from the sign-in
              // with a code (whose tiles may not say) it stays.
              publishedAt: ((i['a'] as num?)?.toInt() ?? -1) < 0
                  ? (tv.usedForLists ? now : DateTime.fromMillisecondsSinceEpoch(0))
                  : now.subtract(Duration(seconds: (i['a'] as num).toInt())),
              viewCount: (i['v'] as num?)?.toInt() ?? 0,
              isShort: false,
              duration: Duration(seconds: (i['s'] as num?)?.toInt() ?? 0),
            ),
      ];
      // An empty answer (page changed, not signed in) keeps the last list.
      if (fresh.isEmpty) return false;
      _items = fresh;
      updatedAt = now;
      await _prefs!.setString(_kKey, jsonEncode([for (final v in _items) v.toJson()]));
      await _prefs!.setInt(_kAtKey, now.millisecondsSinceEpoch);
      appLogger.d('YouTube recommendations: ${fresh.length} videos');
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
