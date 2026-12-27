import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../i18n/strings.g.dart';
import '../media/media_kind.dart';
import '../services/catalog/library_watchlist_candidates.dart';
import 'app_icon.dart';
import 'app_menu.dart';
import 'catalog_source_logo.dart';

/// Fork: the Plezy watchlist's entry in [showWatchlistSourceChooser].
class PlezyWatchlistChoice {
  const PlezyWatchlistChoice();
}

/// Anchored chooser for an item that resolves in several watchlist-capable
/// sources: one entry per source, subtitled with what selecting it would do
/// given that source's current membership. Fork: [plezyListed] adds Plezy's
/// own watchlist as the first entry (null: not offered). Returns the picked
/// [WatchlistCandidate] or [PlezyWatchlistChoice], or null on dismiss.
Future<Object?> showWatchlistSourceChooser(
  BuildContext context, {
  required MediaKind kind,
  required List<WatchlistCandidate> candidates,
  bool? plezyListed,
  Rect? anchorRect,
  Offset? position,
  bool focusFirstItem = false,
}) {
  AppMenuItem<Object> entry(Object value, Widget leading, String label, bool listed) => AppMenuItem<Object>(
    value: value,
    leading: leading,
    label: label,
    subtitle: listed ? t.explore.removeFromWatchlist : t.explore.addToWatchlist,
    trailing: listed
        ? const AppIcon(Symbols.bookmark_added_rounded, fill: 1)
        : const AppIcon(Symbols.bookmark_add_rounded),
  );

  return showAppMenu<Object>(
    context,
    anchorRect: anchorRect,
    position: position,
    focusFirstItem: focusFirstItem,
    entries: [
      if (plezyListed != null)
        entry(
          const PlezyWatchlistChoice(),
          Image.asset('assets/plezy.png', width: 20, height: 20),
          'Plezy',
          plezyListed,
        ),
      for (final candidate in candidates)
        entry(
          candidate,
          CatalogSourceLogo(candidate.source.id),
          candidate.source.displayName,
          candidate.source.isOnWatchlist(kind, candidate.ids) ?? false,
        ),
    ],
  );
}
