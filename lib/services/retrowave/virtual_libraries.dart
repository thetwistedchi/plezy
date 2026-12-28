import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../i18n/retro_strings.dart';
import '../../media/ids.dart';
import '../../media/media_backend.dart';
import '../../media/media_kind.dart';
import '../../media/media_library.dart';
import '../../media/media_server_client.dart';
import '../../providers/hidden_libraries_provider.dart';
import '../../providers/libraries_provider.dart';
import '../../screens/free_on_plex_screen.dart' show FreeOnPlexScreen;
import '../../screens/retrowave/upcoming_episodes_screen.dart';
import '../../utils/provider_extensions.dart';
import 'filter_set_rows.dart';
import 'kids_library.dart';

/// Fork: app pages that sit in the libraries list like a library: Upcoming
/// episodes, the Plezy watchlist, the Kids library and Free on Plex. They can be moved and hidden in Manage
/// libraries like real ones; their place among the real libraries is kept
/// here (the server libraries' own order stays where it was).
class VirtualLibraries {
  VirtualLibraries._();

  static const upcomingId = 'retrowave-upcoming';
  static const freeOnPlexId = 'retrowave-freeonplex';
  static const watchlistId = 'retrowave-watchlist';
  static const kidsId = 'retrowave-kids';
  static const moviesId = 'retrowave-upcoming-movies';
  static const discsId = 'retrowave-upcoming-discs';
  static const _orderKey = 'retrowave_virtual_library_order';

  /// Bumped when the order changes, for the sidebar and Home.
  static final ValueNotifier<int> revision = ValueNotifier(0);
  static List<String> _order = const [];

  static Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    _order = prefs.getStringList(_orderKey) ?? const [];
    revision.value++;
  }

  static List<MediaLibrary> entries({required bool withPlex}) => [
    MediaLibrary(
      id: upcomingId,
      backend: MediaBackend.plex,
      title: RetroStrings.upcomingEpisodes,
      kind: MediaKind.show,
    ),
    MediaLibrary(
      id: watchlistId,
      backend: MediaBackend.plex,
      title: RetroStrings.plezyWatchlist,
      kind: MediaKind.movie,
    ),
    MediaLibrary(id: kidsId, backend: MediaBackend.plex, title: RetroStrings.kidsLibrary, kind: MediaKind.movie),
    MediaLibrary(id: moviesId, backend: MediaBackend.plex, title: RetroStrings.upcomingMovies, kind: MediaKind.movie),
    MediaLibrary(id: discsId, backend: MediaBackend.plex, title: RetroStrings.upcomingDiscs, kind: MediaKind.movie),
    if (withPlex) MediaLibrary(id: freeOnPlexId, backend: MediaBackend.plex, title: RetroStrings.freeOnPlex),
  ];

  /// Where an app page's titles come from, shown under it in the sidebar.
  static String sourceLabel(MediaLibrary library) => switch (library.id) {
    freeOnPlexId => 'plex.tv',
    moviesId || discsId => 'Trakt',
    _ => RetroStrings.allServers,
  };

  static bool isVirtual(MediaLibrary library) => library.serverId == null && library.id.startsWith('retrowave-');

  static IconData iconFor(MediaLibrary library) => switch (library.id) {
    upcomingId => Symbols.calendar_month_rounded,
    watchlistId => Symbols.playlist_add_check_rounded,
    kidsId => Symbols.child_care_rounded,
    moviesId => Symbols.upcoming_rounded,
    discsId => Symbols.album_rounded,
    _ => Symbols.local_activity_rounded,
  };

  /// [libraries] with the app pages at their saved places (at the end when
  /// never moved). An app page follows the library it was placed after.
  /// Free on Plex only with a Plex server among [libraries].
  static List<MediaLibrary> merge(List<MediaLibrary> libraries) {
    final result = List<MediaLibrary>.of(libraries);
    final withPlex = libraries.any((l) => l.serverId != null && l.backend == MediaBackend.plex);
    for (final entry in entries(withPlex: withPlex)) {
      final at = _order.indexOf(entry.globalKey);
      if (at < 0) {
        result.add(entry);
        continue;
      }
      // The nearest earlier library that is shown now decides the place.
      // When none is (a server still loading or offline), the nearest later
      // one does, so the page doesn't jump to the top meanwhile.
      int? insertAt;
      for (var i = at - 1; i >= 0 && insertAt == null; i--) {
        final index = result.indexWhere((l) => l.globalKey == _order[i]);
        if (index >= 0) insertAt = index + 1;
      }
      for (var i = at + 1; i < _order.length && insertAt == null; i++) {
        final index = result.indexWhere((l) => l.globalKey == _order[i] && !isVirtual(l));
        if (index >= 0) insertAt = index;
      }
      result.insert(insertAt ?? result.length, entry);
    }
    return result;
  }

  /// Keeps the places of the app pages in [merged] (the whole list as shown
  /// in Manage libraries) and returns the server libraries alone, in order.
  static Future<List<MediaLibrary>> saveOrder(List<MediaLibrary> merged) async {
    // Libraries not loaded right now (a server offline or still loading)
    // keep their saved places, so the app pages placed beside them do too.
    final order = [for (final library in merged) library.globalKey];
    final shown = order.toSet();
    for (var i = 0; i < _order.length; i++) {
      final key = _order[i];
      if (shown.contains(key)) continue;
      var at = 0;
      for (var j = i - 1; j >= 0; j--) {
        final index = order.indexOf(_order[j]);
        if (index >= 0) {
          at = index + 1;
          break;
        }
      }
      order.insert(at, key);
      shown.add(key);
    }
    _order = order;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_orderKey, _order);
    revision.value++;
    return [
      for (final library in merged)
        if (!isVirtual(library)) library,
    ];
  }

  /// App pages shown inside the libraries page (selected like a library)
  /// rather than as a page of their own.
  static bool opensInline(MediaLibrary library) =>
      library.id == upcomingId ||
      library.id == watchlistId ||
      library.id == kidsId ||
      library.id == moviesId ||
      library.id == discsId;

  /// The app page with [globalKey] that [opensInline], if it is one.
  static MediaLibrary? inlineFor(String? globalKey) {
    if (globalKey == null) return null;
    for (final entry in entries(withPlex: true)) {
      if (entry.globalKey == globalKey && opensInline(entry)) return entry;
    }
    return null;
  }

  static Future<void> open(BuildContext context, MediaLibrary library) => Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => library.id == upcomingId ? const UpcomingEpisodesScreen() : const FreeOnPlexScreen(),
    ),
  );

  /// Fork: starts (or reuses) the Kids library scan for the current
  /// libraries; hidden libraries are left out.
  /// Fork: the Home rows of saved filter sets.
  static Future<void> refreshFilterSetRows(BuildContext context) {
    final hidden = context.read<HiddenLibrariesProvider>().hiddenLibraryKeys;
    final libraries = [
      for (final l in context.read<LibrariesProvider>().libraries)
        if (!hidden.contains(l.globalKey)) l,
    ];
    MediaServerClient? clientFor(MediaLibrary library) =>
        library.serverId == null ? null : context.tryGetMediaClientForServer(ServerId(library.serverId!));
    return FilterSetRows.instance.refresh(libraries, clientFor);
  }

  static Future<void> refreshKids(BuildContext context, {bool force = false}) {
    final libraries = context.read<LibrariesProvider>().libraries;
    final hidden = context.read<HiddenLibrariesProvider>().hiddenLibraryKeys;
    MediaServerClient? clientFor(String serverId) => context.tryGetMediaClientForServer(ServerId(serverId));
    return KidsLibrary.instance.refresh(libraries, hidden, clientFor, force: force);
  }
}
