import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'youtube_service.dart';

/// The user's own YouTube watchlist: videos queued with the + button, in
/// order, kept across restarts. Stores the whole video so an entry survives
/// after it drops out of the subscriptions feed.
class YouTubeWatchlist extends ChangeNotifier {
  YouTubeWatchlist._();

  static final YouTubeWatchlist instance = YouTubeWatchlist._();

  static const _kKey = 'youtube_watchlist';

  /// youtube.com's ad-hoc playlist link takes at most 50 IDs.
  static const int maxBrowserQueue = 50;

  SharedPreferences? _prefs;
  List<YouTubeVideo> _items = [];

  // Fork: playlists saved to the watchlist, as entries that open the
  // playlist (id, title, thumbnail, video count).
  static const _kPlaylists = 'youtube_watchlist_playlists';
  List<Map<String, dynamic>> _playlists = [];

  List<Map<String, dynamic>> get playlists => List.unmodifiable(_playlists);
  bool hasPlaylist(String id) => _playlists.any((p) => p['id'] == id);

  Future<void> togglePlaylist({required String id, required String title, String? thumbnail, int count = 0}) async {
    await load();
    if (hasPlaylist(id)) {
      _playlists.removeWhere((p) => p['id'] == id);
    } else {
      _playlists.insert(0, {'id': id, 'title': title, 'thumb': ?thumbnail, 'count': count});
    }
    await _prefs!.setString(_kPlaylists, jsonEncode(_playlists));
    notifyListeners();
  }

  Future<void> removePlaylist(String id) async {
    await load();
    _playlists.removeWhere((p) => p['id'] == id);
    await _prefs!.setString(_kPlaylists, jsonEncode(_playlists));
    notifyListeners();
  }

  List<YouTubeVideo> get items => List.unmodifiable(_items);
  int get length => _items.length;
  bool contains(String videoId) => _items.any((v) => v.id == videoId);

  Future<void> load() async {
    if (_prefs != null) return;
    _prefs = await SharedPreferences.getInstance();
    try {
      final raw = _prefs!.getString(_kKey);
      final list = raw == null ? const [] : jsonDecode(raw) as List;
      _items = [
        for (final e in list)
          ?YouTubeVideo.fromJson(e as Map<String, dynamic>),
      ];
    } catch (_) {
      _items = [];
    }
    try {
      final raw = jsonDecode(_prefs!.getString(_kPlaylists) ?? '[]');
      _playlists = [for (final e in raw as List) if (e is Map<String, dynamic> && e['id'] is String) e];
    } catch (_) {
      _playlists = [];
    }
    notifyListeners();
  }

  Future<void> _save() async {
    await load();
    await _prefs!.setString(_kKey, jsonEncode([for (final v in _items) v.toJson()]));
    notifyListeners();
  }

  Future<void> toggle(YouTubeVideo video) async {
    await load();
    if (contains(video.id)) {
      _items.removeWhere((v) => v.id == video.id);
    } else {
      _items.add(video);
    }
    await _save();
  }

  Future<void> remove(String videoId) async {
    await load();
    _items.removeWhere((v) => v.id == videoId);
    await _save();
  }

  Future<void> clear() async {
    await load();
    _items.clear();
    await _save();
  }

  Future<void> add(YouTubeVideo video) async {
    await load();
    if (contains(video.id)) return;
    _items.add(video);
    await _save();
  }

  /// Puts the entries whose IDs are in [ids] in that order, the rest after.
  Future<void> setOrder(List<String> ids) async {
    await load();
    final rank = {for (var i = 0; i < ids.length; i++) ids[i]: i};
    final ordered = [..._items]
      ..sort((a, b) => (rank[a.id] ?? ids.length).compareTo(rank[b.id] ?? ids.length));
    _items = ordered;
    await _save();
  }

  /// Moves the entry at [oldIndex] to [newIndex], already adjusted for the
  /// removed entry (onReorderItem indices).
  Future<void> reorder(int oldIndex, int newIndex) async {
    await load();
    final item = _items.removeAt(oldIndex);
    _items.insert(newIndex, item);
    await _save();
  }

  /// A youtube.com link that plays the first [maxBrowserQueue] entries in a row.
  Uri? browserQueueUrl() {
    if (_items.isEmpty) return null;
    final ids = _items.take(maxBrowserQueue).map((v) => v.id).join(',');
    return Uri.https('www.youtube.com', '/watch_videos', {'video_ids': ids});
  }
}
