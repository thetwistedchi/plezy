import 'dart:convert';

import 'package:http/http.dart' as http;

import '../../media/media_kind.dart';
import '../../utils/app_logger.dart';
import '../../utils/external_ids.dart';
import '../trackers/trakt/trakt_constants.dart';
import 'json_store.dart';

/// Fork: a film's or show's English title and original language, from
/// Trakt (whose titles are English), for the details page. Kept for 30 days
/// per id; failures are asked again next time.
class EnglishTitle {
  EnglishTitle._();

  static const _store = 'english_titles';
  static const _keep = Duration(days: 30);
  static Map<String, dynamic>? _cache;
  static final Map<String, Future<({String title, String? language})?>> _running = {};

  static Future<Map<String, dynamic>> _load() async {
    if (_cache != null) return _cache!;
    try {
      final raw = await JsonStore.read(_store);
      _cache = raw == null ? {} : (jsonDecode(raw) as Map<String, dynamic>);
    } catch (_) {
      _cache = {};
    }
    return _cache!;
  }

  /// English title and original language code ('en', 'ja', ...) or null.
  static Future<({String title, String? language})?> of(MediaKind kind, ExternalIds ids) async {
    if (kind != MediaKind.movie && kind != MediaKind.show) return null;
    final type = kind == MediaKind.movie ? 'movie' : 'show';
    final (idType, id) = switch (ids) {
      ExternalIds(:final tmdb?) => ('tmdb', '$tmdb'),
      ExternalIds(:final imdb?) => ('imdb', imdb),
      ExternalIds(:final tvdb?) when kind == MediaKind.show => ('tvdb', '$tvdb'),
      _ => (null, null),
    };
    if (idType == null || id == null) return null;
    final key = '$type:$idType:$id';
    final cache = await _load();
    final hit = cache[key];
    if (hit is Map &&
        DateTime.now().difference(DateTime.fromMillisecondsSinceEpoch((hit['at'] as num?)?.toInt() ?? 0)) < _keep) {
      final title = hit['t'] as String?;
      return title == null ? null : (title: title, language: hit['l'] as String?);
    }
    return _running[key] ??= _fetch(type, idType, id, key).whenComplete(() {
      _running.remove(key);
    });
  }

  static Future<({String title, String? language})?> _fetch(String type, String idType, String id, String key) async {
    try {
      final response = await http
          .get(
            Uri.parse('${TraktConstants.apiBase}/search/$idType/$id?type=$type&extended=full'),
            headers: TraktConstants.headers(),
          )
          .timeout(const Duration(seconds: 8));
      if (response.statusCode != 200 && response.statusCode != 404) return null;
      final list = response.statusCode == 404 ? const [] : jsonDecode(response.body);
      final media = list is List && list.isNotEmpty && list.first is Map ? (list.first as Map)[type] : null;
      final title = media is Map ? media['title'] as String? : null;
      final language = media is Map ? media['language'] as String? : null;
      final cache = await _load();
      cache[key] = {'t': title, 'l': language, 'at': DateTime.now().millisecondsSinceEpoch};
      await JsonStore.write(_store, jsonEncode(cache));
      return title == null ? null : (title: title, language: language);
    } catch (e) {
      appLogger.d('English title lookup failed', error: e);
      return null;
    }
  }
}
