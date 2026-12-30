import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../utils/app_logger.dart';
import 'youtube_service.dart';
import 'youtube_tv_account.dart';

/// Fork: the last [maxItems] videos of the signed-in account's YouTube history
/// (newest first), read from youtube.com like Watch later. It includes videos
/// watched on other devices. Videos YouTube no longer lists stay until newer
/// ones push them out.
class YouTubeAccountHistory extends ChangeNotifier {
  YouTubeAccountHistory._();

  static final YouTubeAccountHistory instance = YouTubeAccountHistory._();

  static const _kKey = 'youtube_account_history';
  static const _kAtKey = 'youtube_account_history_at';
  static const _kAccountKey = 'youtube_account_history_account';

  static const maxItems = 50;

  /// A page of the list holds only a few videos; this many are plenty.
  static const _maxPages = 40;

  SharedPreferences? _prefs;
  List<YouTubeVideo> _items = [];

  /// The entries behind [_items], as read and stored.
  List<Map<String, dynamic>> _raw = [];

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
      _apply([
        for (final e in list)
          if (e is Map<String, dynamic>) e,
      ]);
      final at = _prefs!.getInt(_kAtKey);
      updatedAt = at == null ? null : DateTime.fromMillisecondsSinceEpoch(at);
    } catch (_) {
      _raw = [];
      _items = [];
    }
    notifyListeners();
  }

  /// [fresh] first, then the videos of [kept] it doesn't have, up to
  /// [maxItems].
  @visibleForTesting
  static List<Map<String, dynamic>> merge(List<Map<String, dynamic>> fresh, List<Map<String, dynamic>> kept) {
    final seen = <Object?>{};
    return [...fresh, ...kept].where((i) => seen.add(i['id'])).take(maxItems).toList();
  }

  void _apply(List<Map<String, dynamic>> raw) {
    _raw = raw;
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
            publishedKnown: false,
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

  /// Reads the history again. False when it could not be read (not signed
  /// in with a code, interface changed).
  Future<bool> refresh() async {
    await load();
    if (loading) return false;
    loading = true;
    notifyListeners();
    try {
      // Fork: through the sign-in with a code.
      final tv = YouTubeTvAccount.instance;
      await tv.load();
      final fresh = await tv.browse('FEhistory', pages: _maxPages, atLeast: maxItems);
      if (fresh == null) return false;
      // The kept videos belong to one account: another one starts afresh.
      final account = await tv.obfuscatedGaiaId();
      final before = _prefs!.getString(_kAccountKey);
      final sameAccount = account == null || before == null || account == before;
      _apply(merge(fresh, sameAccount ? _raw : const []));
      updatedAt = DateTime.now();
      await _prefs!.setString(_kKey, jsonEncode(_raw));
      await _prefs!.setInt(_kAtKey, updatedAt!.millisecondsSinceEpoch);
      if (account != null) await _prefs!.setString(_kAccountKey, account);
      return true;
    } catch (e) {
      appLogger.d('YouTube history could not be read', error: e);
      return false;
    } finally {
      loading = false;
      notifyListeners();
    }
  }
}
