import 'dart:convert';

import 'json_store.dart';

/// Fork: the black-bar crop found for a video file, so the next playback
/// crops at once instead of measuring again a few seconds in.
///
/// Keyed by the file's address without its query (Plex part, Jellyfin
/// item: the same for every playback, without session tokens) and the
/// picture size. "" means "no bars" (also remembered, so nothing is
/// measured again).
abstract final class LetterboxMemory {
  static const _storeKey = 'retro_letterbox_crops';
  static const _maxEntries = 3000;

  static Map<String, String>? _crops;

  static Future<Map<String, String>> _load() async {
    final loaded = _crops;
    if (loaded != null) return loaded;
    var crops = <String, String>{};
    try {
      final raw = await JsonStore.read(_storeKey);
      final decoded = raw == null ? null : jsonDecode(raw);
      if (decoded is Map) crops = {for (final e in decoded.entries) '${e.key}': '${e.value}'};
    } catch (_) {}
    return _crops = crops;
  }

  /// What identifies the file: its address without the query (which holds the
  /// sign-in), or a local path. Null for an unknown path and for a stream the
  /// Plex server converts: its address is the same for every title.
  static String? keyFor(String? path, int width, int height) {
    if (path == null || path.isEmpty) return null;
    final uri = Uri.tryParse(path);
    if (uri == null || !(uri.isScheme('http') || uri.isScheme('https'))) {
      return '$path|${width}x$height';
    }
    if (uri.path.contains('/transcode/')) return null;
    return '${uri.host}${uri.path}|${width}x$height';
  }

  static Future<String?> lookup(String key) async => (await _load())[key];

  static Future<void> remember(String key, String crop) async {
    final crops = await _load();
    if (crops[key] == crop) return;
    crops.remove(key);
    crops[key] = crop;
    while (crops.length > _maxEntries) {
      crops.remove(crops.keys.first);
    }
    await JsonStore.write(_storeKey, jsonEncode(crops));
  }
}
