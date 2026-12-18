import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'youtube_service.dart';
import 'youtube_tv_account.dart';
import 'youtube_webview.dart';

/// Fork: the Watch later list of the signed-in YouTube account, read from
/// youtube.com (the API no longer hands it out) and kept apart from the
/// app's own watch list.
class YouTubeAccountWatchLater extends ChangeNotifier {
  YouTubeAccountWatchLater._();

  static final YouTubeAccountWatchLater instance = YouTubeAccountWatchLater._();

  static const _kKey = 'youtube_account_watch_later';
  static const _kAtKey = 'youtube_account_watch_later_at';

  SharedPreferences? _prefs;
  List<YouTubeVideo> _items = [];
  DateTime? updatedAt;
  bool loading = false;

  List<YouTubeVideo> get items => List.unmodifiable(_items);
  int get length => _items.length;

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

  /// Reads the list from youtube.com again. False when it could not be read
  /// (player not signed in, page changed).
  Future<bool> refresh() async {
    await load();
    loading = true;
    notifyListeners();
    try {
      // Fork: from the TV sign-in where the player isn't signed in.
      final tv = YouTubeTvAccount.instance;
      await tv.load();
      final raw = tv.usedForLists ? await tv.browse('VLWL', pages: 10) : await YouTubeWebView.watchLater();
      if (raw == null) return false;
      _items = [
        for (final i in raw)
          if ((i['id'] as String? ?? '').isNotEmpty)
            YouTubeVideo(
              id: i['id'] as String,
              title: i['t'] as String? ?? '',
              channelId: i['ci'] as String? ?? '',
              channelTitle: i['c'] as String? ?? '',
              thumbnailUrl: 'https://i.ytimg.com/vi/${i['id']}/hqdefault.jpg',
              publishedAt: DateTime.now(),
              viewCount: 0,
              isShort: false,
              duration: Duration(seconds: (i['s'] as num?)?.toInt() ?? 0),
            ),
      ];
      updatedAt = DateTime.now();
      await _prefs!.setString(_kKey, jsonEncode([for (final v in _items) v.toJson()]));
      await _prefs!.setInt(_kAtKey, updatedAt!.millisecondsSinceEpoch);
      return true;
    } finally {
      loading = false;
      notifyListeners();
    }
  }

  bool contains(String videoId) => _items.any((v) => v.id == videoId);

  /// Adds [video] to Watch later on youtube.com and, when that worked, at
  /// the top of the list here.
  Future<bool> add(YouTubeVideo video) async {
    await load();
    final tv = YouTubeTvAccount.instance;
    await tv.load();
    final ok = tv.usedForLists
        ? await tv.editWatchLater(video.id, add: true)
        : await YouTubeWebView.addToAccountWatchLater(video.id);
    if (!ok) return false;
    _items
      ..removeWhere((v) => v.id == video.id)
      ..insert(0, video);
    await _prefs!.setString(_kKey, jsonEncode([for (final v in _items) v.toJson()]));
    notifyListeners();
    return true;
  }

  /// Removes [videoId] from Watch later on youtube.com and, when that
  /// worked, here. False when youtube.com could not be changed.
  Future<bool> remove(String videoId) async {
    await load();
    final tv = YouTubeTvAccount.instance;
    await tv.load();
    final ok = tv.usedForLists
        ? await tv.editWatchLater(videoId, add: false)
        : await YouTubeWebView.removeFromAccountWatchLater(videoId);
    if (!ok) return false;
    _items.removeWhere((v) => v.id == videoId);
    await _prefs!.setString(_kKey, jsonEncode([for (final v in _items) v.toJson()]));
    notifyListeners();
    return true;
  }
}
