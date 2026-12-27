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
import '../../services/retrowave/plezy_watchlist.dart';
import '../../services/settings_service.dart';
import '../../utils/watch_state_notifier.dart';
import '../../theme/mono_tokens.dart';
import '../../widgets/focusable_media_card.dart';
import '../../widgets/media_card_sliver_layout.dart';
import '../../widgets/settings_builder.dart';

enum _ListType { all, movies, shows }

enum _ListWatched { all, unwatched, watched }

enum _ListSort { added, title, year }

/// Fork: the Plezy watchlist inside the libraries page, with filters (type,
/// watched state), sort and direction, for the titles of all servers.
class PlezyWatchlistView extends StatefulWidget {
  const PlezyWatchlistView({super.key});

  @override
  State<PlezyWatchlistView> createState() => _PlezyWatchlistViewState();
}

class _PlezyWatchlistViewState extends State<PlezyWatchlistView> {
  final _service = PlezyWatchlist.instance;
  var _type = _ListType.all;
  var _watched = _ListWatched.all;
  var _sort = _ListSort.added;
  var _descending = true;

  StreamSubscription<WatchStateEvent>? _watchEvents;

  @override
  void initState() {
    super.initState();
    _service.items.addListener(_changed);
    unawaited(_service.refresh(context, force: true));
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
        if ((_type == _ListType.all ||
                (_type == _ListType.movies ? item.kind == MediaKind.movie : item.kind == MediaKind.show)) &&
            (_watched == _ListWatched.all || (_watched == _ListWatched.watched) == item.isWatched))
          item,
    ];
    // The list itself is last added first.
    if (_sort == _ListSort.added) return _descending ? list : list.reversed.toList();
    int compare(MediaItem a, MediaItem b) => switch (_sort) {
      _ListSort.added => 0,
      _ListSort.title => (a.title ?? '').toLowerCase().compareTo((b.title ?? '').toLowerCase()),
      _ListSort.year => (a.year ?? 0).compareTo(b.year ?? 0),
    };
    list.sort((a, b) => _descending ? compare(b, a) : compare(a, b));
    return list;
  }

  String _sortLabel(_ListSort sort) => switch (sort) {
    _ListSort.added => t.hubDetail.dateAdded,
    _ListSort.title => t.hubDetail.title,
    _ListSort.year => t.hubDetail.releaseYear,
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

  Widget _filterBar() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          for (final type in _ListType.values)
            ChoiceChip(
              label: Text(switch (type) {
                _ListType.all => RetroStrings.kidsAll,
                _ListType.movies => RetroStrings.kidsMovies,
                _ListType.shows => RetroStrings.kidsShows,
              }),
              selected: _type == type,
              onSelected: (_) => setState(() => _type = type),
            ),
          const SizedBox(width: 8),
          for (final watched in _ListWatched.values)
            ChoiceChip(
              label: Text(switch (watched) {
                _ListWatched.all => RetroStrings.kidsAll,
                _ListWatched.unwatched => RetroStrings.kidsUnwatched,
                _ListWatched.watched => RetroStrings.kidsWatched,
              }),
              selected: _watched == watched,
              onSelected: (_) => setState(() => _watched = watched),
            ),
          _menuChip<_ListSort>(
            label: _sortLabel(_sort),
            options: [for (final s in _ListSort.values) (s, _sortLabel(s))],
            selected: _sort,
            onSelected: (s) => setState(() => _sort = s),
          ),
          IconButton(
            tooltip: _descending ? RetroStrings.sortDescending : RetroStrings.sortAscending,
            onPressed: () => setState(() => _descending = !_descending),
            icon: Icon(_descending ? Icons.arrow_downward_rounded : Icons.arrow_upward_rounded),
          ),
          SettingValueBuilder<bool>(
            pref: SettingsService.watchlistRemoveWatched,
            builder: (context, on, _) => FilterChip(
              label: Text(RetroStrings.watchlistRemoveWatched),
              tooltip: RetroStrings.watchlistRemoveWatchedHint,
              selected: on,
              onSelected: (v) => unawaited(SettingsService.instance.write(SettingsService.watchlistRemoveWatched, v)),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final stored = _service.items.value;
    if (stored == null) return const Center(child: CircularProgressIndicator());
    // Watched state as it is now (the list itself is from the last read).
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
            SliverToBoxAdapter(child: _filterBar()),
            if (items.isEmpty)
              SliverFillRemaining(
                hasScrollBody: false,
                child: Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      all.isEmpty ? RetroStrings.watchlistEmpty : RetroStrings.kidsEmpty,
                      textAlign: TextAlign.center,
                      style: TextStyle(color: tokens(context).textMuted),
                    ),
                  ),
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
