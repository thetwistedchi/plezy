import '../../media/media_item.dart';

/// Fork: finds library items by their original title (for example the
/// English title of a film in a German library), which Plex's own library
/// search doesn't look at. The library's items are read once and kept for a
/// few minutes per library, grouping and filter.
class OriginalTitleSearch {
  OriginalTitleSearch._();

  /// Most items read from one library for this.
  static const maxItems = 20000;
  static const _keep = Duration(minutes: 15);

  static final Map<String, ({DateTime at, List<MediaItem> items})> _cache = {};
  static final Map<String, Future<List<MediaItem>>> _loading = {};

  static String _norm(String s) => s
      .toLowerCase()
      .replaceAll(RegExp('[äà]'), 'a')
      .replaceAll(RegExp('[öò]'), 'o')
      .replaceAll(RegExp('[üù]'), 'u')
      .replaceAll(RegExp('[éèê]'), 'e')
      .replaceAll('ß', 'ss')
      .replaceAll(RegExp(r'[^a-z0-9]+'), ' ')
      .trim();

  /// Items whose original title contains [search] and that aren't in
  /// [exclude] (already found by title).
  static Future<List<MediaItem>> matches({
    required String key,
    required String search,
    required Set<String> exclude,
    required Future<List<MediaItem>> Function() loadAll,
  }) async {
    final needle = _norm(search);
    if (needle.length < 2) return const [];
    final cached = _cache[key];
    List<MediaItem> all;
    if (cached != null && DateTime.now().difference(cached.at) < _keep) {
      all = cached.items;
    } else {
      final loading = _loading[key] ??= loadAll();
      try {
        all = await loading;
      } finally {
        _loading.remove(key)?.ignore();
      }
      _cache[key] = (at: DateTime.now(), items: all);
    }
    return [
      for (final item in all)
        if (!exclude.contains(item.id) &&
            item.originalTitle != null &&
            item.originalTitle != item.title &&
            _norm(item.originalTitle!).contains(needle))
          item,
    ];
  }
}
