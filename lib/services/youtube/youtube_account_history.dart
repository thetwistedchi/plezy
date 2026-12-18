import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'youtube_service.dart';
import 'youtube_tv_account.dart';
import 'youtube_webview.dart';

/// Fork: the signed-in account's YouTube history (newest first), read from
/// youtube.com like Watch later. It includes videos watched on other devices.
class YouTubeAccountHistory extends ChangeNotifier {
  YouTubeAccountHistory._();

  static final YouTubeAccountHistory instance = YouTubeAccountHistory._();

  static const _kKey = 'youtube_account_history';
  static const _kAtKey = 'youtube_account_history_at';

  SharedPreferences? _prefs;
  List<YouTubeVideo> _items = [];

  /// How far each video was watched on YouTube (0..1), when it showed a bar.
  final Map<String, double> _progress = {};
  DateTime? updatedAt;
  bool loading = false;

  List<YouTubeVideo> get items => List.unmodifiable(_items);
  double? progressOf(String id) => _progress[id];

  /// Older than 10 minutes (or never read): worth reading again.
  bool get stale => updatedAt == null || DateTime.now().difference(updatedAt!) > const Duration(minutes: 10);

  Future<void> load() async {
    if (_prefs != null) return;
    _prefs = await SharedPreferences.getInstance();
    try {
      final raw = _prefs!.getString(_kKey);
      final list = raw == null ? const [] : jsonDecode(raw) as List;
      _apply([for (final e in list) if (e is Map<String, dynamic>) e]);
      final at = _prefs!.getInt(_kAtKey);
      updatedAt = at == null ? null : DateTime.fromMillisecondsSinceEpoch(at);
    } catch (_) {
      _items = [];
    }
    notifyListeners();
  }

  void _apply(List<Map<String, dynamic>> raw) {
    _progress.clear();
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
    for (final i in raw) {
      final p = (i['p'] as num?)?.toDouble() ?? -1;
      if (p >= 0 && i['id'] is String) _progress[i['id'] as String] = (p / 100).clamp(0.0, 1.0);
    }
  }

  /// Reads the history from youtube.com again. False when it could not be
  /// read (player not signed in, page changed).
  Future<bool> refresh() async {
    await load();
    if (loading) return false;
    loading = true;
    notifyListeners();
    try {
      // Fork: from the TV sign-in where the player isn't signed in.
      final tv = YouTubeTvAccount.instance;
      await tv.load();
      final raw = tv.usedForLists ? await tv.browse('FEhistory') : await YouTubeWebView.history();
      if (raw == null) return false;
      _apply(raw);
      updatedAt = DateTime.now();
      await _prefs!.setString(_kKey, jsonEncode(raw));
      await _prefs!.setInt(_kAtKey, updatedAt!.millisecondsSinceEpoch);
      return true;
    } finally {
      loading = false;
      notifyListeners();
    }
  }
}
