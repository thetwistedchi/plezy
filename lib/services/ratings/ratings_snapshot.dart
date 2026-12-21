import 'dart:convert';

import '../../media/media_kind.dart';
import '../../media/media_rating.dart';
import '../../utils/external_ids.dart';
import '../retrowave/json_store.dart';

/// Fork: the scores of the "Ratings & links" row as last fetched, kept on
/// the device with their date. The details page shows them at once and
/// fetches fresh ones in the background, instead of a row that fills in.
abstract final class RatingsSnapshot {
  static const _storeKey = 'retro_ratings_snapshot';
  static const _maxEntries = 1500;

  static Map<String, dynamic>? _all;

  static Future<Map<String, dynamic>> _load() async {
    final loaded = _all;
    if (loaded != null) return loaded;
    var all = <String, dynamic>{};
    try {
      final raw = await JsonStore.read(_storeKey);
      final decoded = raw == null ? null : jsonDecode(raw);
      if (decoded is Map<String, dynamic>) all = decoded;
    } catch (_) {}
    return _all = all;
  }

  static String? keyFor(MediaKind kind, ExternalIds ids) {
    final id = ids.tmdb?.toString() ?? ids.imdb ?? ids.tvdb?.toString();
    return id == null ? null : '${kind.name}:$id';
  }

  /// The saved scores and when they were fetched, or null.
  static Future<({DateTime at, List<MediaRatingSource> ratings})?> read(String key) async {
    final entry = (await _load())[key];
    if (entry is! Map) return null;
    final at = DateTime.fromMillisecondsSinceEpoch((entry['at'] as num?)?.toInt() ?? 0);
    final ratings = <MediaRatingSource>[];
    final r = entry['r'];
    if (r is Map) {
      for (final e in r.entries) {
        final v = e.value;
        if (v is List && v.isNotEmpty && v.first is num) {
          ratings.add(
            MediaRatingSource(
              source: '${e.key}',
              value: (v.first as num).toDouble(),
              votes: v.length > 1 && v[1] is num ? (v[1] as num).toInt() : null,
            ),
          );
        }
      }
    }
    return ratings.isEmpty ? null : (at: at, ratings: ratings);
  }

  static Future<void> write(String key, List<MediaRatingSource> ratings) async {
    if (ratings.isEmpty) return;
    final all = await _load();
    all.remove(key);
    all[key] = {
      'at': DateTime.now().millisecondsSinceEpoch,
      'r': {
        for (final rating in ratings) rating.source: [rating.value, ?rating.votes],
      },
    };
    while (all.length > _maxEntries) {
      all.remove(all.keys.first);
    }
    await JsonStore.write(_storeKey, jsonEncode(all));
  }
}
