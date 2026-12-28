import 'package:flutter/foundation.dart';

import '../../media/media_hub.dart';
import '../../media/media_item.dart';
import '../../media/media_library.dart';
import '../../media/media_server_client.dart';
import '../../screens/libraries/filters/quick_filters.dart';
import '../../utils/app_logger.dart';
import '../library_query_translator.dart';

/// Fork: saved filter sets marked "Show on Home" as Home rows, e.g.
/// "Unwatched 4K action". Each row holds the first [_rowLength] titles of its
/// set, in the set's sort order, and sits after its library's own rows.
class FilterSetRows {
  FilterSetRows._();

  static final FilterSetRows instance = FilterSetRows._();

  static const _rowLength = 40;

  /// Identifier prefix of the rows (`retro_filterset:<library>:<name>`).
  static const hubPrefix = 'retro_filterset:';

  /// The rows, by library global key, in the order of the sets.
  final ValueNotifier<Map<String, List<MediaHub>>> rows = ValueNotifier(const {});

  int _generation = 0;

  /// Loads the rows of every library's sets marked for Home. [clientFor]
  /// gives the library's server.
  Future<void> refresh(
    List<MediaLibrary> libraries,
    MediaServerClient? Function(MediaLibrary library) clientFor,
  ) async {
    final generation = ++_generation;
    final result = <String, List<MediaHub>>{};
    for (final library in libraries) {
      final sets = (await SavedFilterSets.load(library.globalKey)).where((s) => s.onHome).toList();
      if (sets.isEmpty) continue;
      final client = clientFor(library);
      if (client == null) continue;
      final hubs = <MediaHub>[];
      for (final set in sets) {
        try {
          final items = await _itemsOf(client, library, set);
          if (items.isEmpty) continue;
          hubs.add(
            MediaHub(
              id: '$hubPrefix${library.globalKey}:${set.name}',
              identifier: '$hubPrefix${library.globalKey}:${set.name}',
              title: set.name,
              type: library.kind.name,
              items: items,
              size: items.length,
              libraryId: library.id,
              serverId: library.serverId,
            ),
          );
        } catch (e) {
          appLogger.d('Home row of filter set "${set.name}" not loaded', error: e);
        }
      }
      if (hubs.isNotEmpty) result[library.globalKey] = hubs;
    }
    if (generation == _generation) rows.value = result;
  }

  static Future<List<MediaItem>> _itemsOf(MediaServerClient client, MediaLibrary library, SavedFilterSet set) async {
    String? sortParam;
    final sortKey = set.sortKey;
    if (sortKey != null) {
      final sorts = await client.fetchSortOptions(library.id);
      sortParam = sorts.where((s) => s.key == sortKey).firstOrNull?.getSortKey(descending: set.descending);
    }
    var query = libraryQueryFromSelection(
      clauses: set.filters,
      libraryKind: library.kind,
      sortParam: sortParam,
      limit: _rowLength,
    );
    if (query.includeKinds.isEmpty && library.defaultBrowseKinds.isNotEmpty) {
      query = query.copyWith(includeKinds: library.defaultBrowseKinds);
    }
    final page = await client.fetchLibraryPagedContent(library.id, query: query, libraryKind: library.kind);
    return page.items;
  }
}
