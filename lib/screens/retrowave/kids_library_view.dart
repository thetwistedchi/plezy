import 'dart:async';

import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';
import '../../widgets/app_icon.dart';
import 'package:provider/provider.dart';

import '../../i18n/retro_strings.dart';
import '../../i18n/strings.g.dart';
import '../../media/media_item.dart';
import '../../media/media_kind.dart';
import '../../providers/watch_state_store.dart';
import '../../services/retrowave/kids_library.dart';
import '../../services/settings_service.dart';
import '../../utils/watch_state_notifier.dart';
import '../../theme/mono_tokens.dart';
import '../../widgets/focusable_media_card.dart';
import '../../widgets/media_card_sliver_layout.dart';
import '../../widgets/settings_builder.dart';

enum _KidsType { all, movies, shows }

enum _KidsWatched { all, unwatched, watched }

enum _KidsSort { added, title, year, rating }

/// Fork: the Kids library inside the libraries page: filters like a
/// library's browse tab (type, watched state, genre, sort and direction),
/// applied on the device to the titles of all servers.
class KidsLibraryView extends StatefulWidget {
  const KidsLibraryView({super.key});

  @override
  State<KidsLibraryView> createState() => _KidsLibraryViewState();
}

class _KidsLibraryViewState extends State<KidsLibraryView> {
  final _service = KidsLibrary.instance;
  var _type = _KidsType.all;
  var _watched = _KidsWatched.all;
  String? _genre;
  var _sort = _KidsSort.added;
  var _descending = true;

  StreamSubscription<WatchStateEvent>? _watchEvents;

  @override
  void initState() {
    super.initState();
    _service.items.addListener(_changed);
    _watchEvents = WatchStateNotifier().stream.listen((event) {
      if (event.changeType == WatchStateChangeType.watched || event.changeType == WatchStateChangeType.unwatched) {
        _changed();
      }
    });
  }

  @override
  void dispose() {
    _service.items.removeListener(_changed);
    unawaited(_watchEvents?.cancel());
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  List<MediaItem> _filtered(List<MediaItem> all) {
    final list = [
      for (final item in all)
        if ((_type == _KidsType.all ||
                (_type == _KidsType.movies ? item.kind == MediaKind.movie : item.kind == MediaKind.show)) &&
            (_watched == _KidsWatched.all || (_watched == _KidsWatched.watched) == item.isWatched) &&
            (_genre == null || (item.genres ?? const []).contains(_genre)))
          item,
    ];
    int compare(MediaItem a, MediaItem b) => switch (_sort) {
      _KidsSort.added => (a.addedAt ?? 0).compareTo(b.addedAt ?? 0),
      _KidsSort.title => (a.title ?? '').toLowerCase().compareTo((b.title ?? '').toLowerCase()),
      _KidsSort.year => (a.year ?? 0).compareTo(b.year ?? 0),
      _KidsSort.rating => (a.rating ?? 0).compareTo(b.rating ?? 0),
    };
    list.sort((a, b) => _descending ? compare(b, a) : compare(a, b));
    return list;
  }

  String _sortLabel(_KidsSort sort) => switch (sort) {
    _KidsSort.added => t.hubDetail.dateAdded,
    _KidsSort.title => t.hubDetail.title,
    _KidsSort.year => t.hubDetail.releaseYear,
    _KidsSort.rating => t.hubDetail.rating,
  };

  Widget _menuChip<T>({
    required String label,
    required List<(T, String)> options,
    required T selected,
    required ValueChanged<T> onSelected,
  }) {
    return PopupMenuButton<T>(
      tooltip: label,
      initialValue: selected,
      onSelected: onSelected,
      itemBuilder: (_) => [for (final (value, text) in options) PopupMenuItem(value: value, child: Text(text))],
      child: IgnorePointer(
        child: Chip(label: Text(label), avatar: const AppIcon(Symbols.arrow_drop_down_rounded, size: 18)),
      ),
    );
  }

  Widget _filterBar(List<MediaItem> all) {
    final genres = <String>{for (final item in all) ...?item.genres}.toList()..sort();
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          for (final type in _KidsType.values)
            ChoiceChip(
              label: Text(switch (type) {
                _KidsType.all => RetroStrings.kidsAll,
                _KidsType.movies => RetroStrings.kidsMovies,
                _KidsType.shows => RetroStrings.kidsShows,
              }),
              selected: _type == type,
              onSelected: (_) => setState(() => _type = type),
            ),
          const SizedBox(width: 8),
          for (final watched in _KidsWatched.values)
            ChoiceChip(
              label: Text(switch (watched) {
                _KidsWatched.all => RetroStrings.kidsAll,
                _KidsWatched.unwatched => RetroStrings.kidsUnwatched,
                _KidsWatched.watched => RetroStrings.kidsWatched,
              }),
              selected: _watched == watched,
              onSelected: (_) => setState(() => _watched = watched),
            ),
          if (genres.isNotEmpty)
            _menuChip<String>(
              label: _genre ?? RetroStrings.kidsAllGenres,
              options: [('', RetroStrings.kidsAllGenres), for (final g in genres) (g, g)],
              selected: _genre ?? '',
              onSelected: (g) => setState(() => _genre = g.isEmpty ? null : g),
            ),
          _menuChip<_KidsSort>(
            label: _sortLabel(_sort),
            options: [for (final s in _KidsSort.values) (s, _sortLabel(s))],
            selected: _sort,
            onSelected: (s) => setState(() => _sort = s),
          ),
          IconButton(
            tooltip: _descending ? RetroStrings.sortDescending : RetroStrings.sortAscending,
            onPressed: () => setState(() => _descending = !_descending),
            icon: Icon(_descending ? Icons.arrow_downward_rounded : Icons.arrow_upward_rounded),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final stored = _service.items.value;
    if (stored == null) return const Center(child: CircularProgressIndicator());
    // Watched state as it is now (the list itself is from the last scan).
    // Read, not watched: the store also changes with every progress update
    // during playback; marks as (un)watched rebuild through [_watchEvents].
    final store = Provider.of<WatchStateStore?>(context, listen: false);
    final all = store == null ? stored : store.applyAll(stored);
    final items = _filtered(all);
    // Card key → position, so scrolling doesn't search the list per card.
    final positions = {for (final (i, item) in items.indexed) item.globalKey: i};
    return SettingsBuilder(
      prefs: const [SettingsService.viewMode, SettingsService.libraryDensity],
      builder: (context) {
        final svc = SettingsService.instance;
        return CustomScrollView(
          slivers: [
            SliverToBoxAdapter(child: _filterBar(all)),
            if (items.isEmpty)
              SliverFillRemaining(
                hasScrollBody: false,
                child: Center(
                  child: Text(RetroStrings.kidsEmpty, style: TextStyle(color: tokens(context).textMuted)),
                ),
              )
            else
              MediaCardSliverLayout(
                viewMode: svc.read(SettingsService.viewMode),
                itemCount: items.length,
                density: svc.read(SettingsService.libraryDensity),
                padding: const EdgeInsets.all(8),
                findChildIndexCallback: (key) => key is ValueKey<String> ? positions[key.value] : null,
                itemBuilder: (context, position) {
                  final item = items[position.index];
                  return FocusableMediaCard(key: Key(item.globalKey), item: item);
                },
              ),
          ],
        );
      },
    );
  }
}
