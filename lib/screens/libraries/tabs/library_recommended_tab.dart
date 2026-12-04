import 'dart:async';
import '../../../media/ids.dart';

import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../../focus/hub_vertical_navigation.dart';
import '../../../focus/locked_hub_controller.dart';
import '../../../i18n/strings.g.dart';
import '../../../media/media_hub.dart';
import '../../../media/media_item.dart';
import '../../../media/media_server_client.dart';
import '../../../mixins/deletion_aware.dart';
import '../../../mixins/item_updatable.dart';
import '../../../mixins/watch_state_aware.dart';
import '../../../services/settings_service.dart';
import '../../../utils/deletion_notifier.dart';
import '../../../utils/hub_icons.dart';
import '../../../utils/media_event_keys.dart';
import '../../../utils/platform_detector.dart';
import '../../../utils/provider_extensions.dart';
import '../../../utils/watch_state_notifier.dart';
import '../../../widgets/hub_section.dart';
import '../../../widgets/nested_tab_scrollbar.dart';
import '../../../widgets/settings_builder.dart';
import '../../../widgets/tv_browse_rail.dart';
import '../../../widgets/tv_spotlight_scaffold.dart';
import '../../main_screen.dart';
import 'base_library_tab.dart';
import '../../../services/retrowave/audio/audio_extras.dart';
import '../../../services/retrowave/audio/audio_settings.dart';
import '../../../i18n/retro_strings.dart';
import '../../../services/retrowave/audio/audio_library_rows.dart';
import '../../../media/media_kind.dart';
import '../../../utils/formatters.dart';
import '../../../services/retrowave/library_row_filter.dart';
import '../../../widgets/app_icon.dart';
import '../../../widgets/media_context_menu.dart' show MediaMenuExtraEntry;

/// Recommended tab for library screen
/// Shows library-specific hubs and recommendations, including dedicated Continue Watching
class LibraryRecommendedTab extends BaseLibraryTab<MediaHub> {
  final VoidCallback? onNavigateToChrome;

  const LibraryRecommendedTab({
    super.key,
    required super.library,
    super.onDataLoaded,
    super.isActive,
    super.suppressAutoFocus,
    super.onBack,
    this.onNavigateToChrome,
  });

  @override
  State<LibraryRecommendedTab> createState() => _LibraryRecommendedTabState();
}

class _LibraryRecommendedTabState extends BaseLibraryTabState<MediaHub, LibraryRecommendedTab>
    with ItemUpdatable, WatchStateAware, DeletionAware, DeletionMirrorsWatchState {
  /// Navigation belongs to the rendered hub snapshot, never an in-flight load.
  final Map<String, GlobalKey<HubSectionState>> _hubKeysByIdentity = {};
  final _tvBrowseRailKey = GlobalKey<TvBrowseRailState>();
  final TvSpotlightController _spotlight = TvSpotlightController();
  HubFocusMemory _hubFocusMemory = HubFocusMemory();

  void _setSpotlightItem(MediaItem item) => _spotlight.select(item);

  @override
  void didUpdateWidget(LibraryRecommendedTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.library.globalKey != widget.library.globalKey) {
      _hubKeysByIdentity.clear();
      _hubFocusMemory = HubFocusMemory();
    }
  }

  @override
  void dispose() {
    _spotlight.dispose();
    super.dispose();
  }

  @override
  String? get watchStateServerId => widget.library.serverId;

  /// Every item on screen, across all hubs.
  Iterable<MediaItem> get _visibleItems => items.expand((hub) => hub.items);

  @override
  bool get hasFocusableContent => _visibleItems.isNotEmpty;

  // Deletion mirrors these via DeletionMirrorsWatchState: each visible item
  // plus its parents, so deleting a season/show also matches the episodes it
  // contains here.
  @override
  Set<String>? get watchedIds => hierarchicalEventIds(_visibleItems);

  @override
  Set<String>? get watchedGlobalKeys =>
      hierarchicalEventGlobalKeys(_visibleItems, fallbackServerId: widget.library.serverId);

  @override
  void updateItemInLists(String sourceGlobalKey, MediaItem updatedItem) {
    // Update the item in any hub that contains it. MediaHub items are
    // immutable lists; rebuild the affected hub in-place.
    for (var i = 0; i < items.length; i++) {
      final hub = items[i];
      final itemIndex = hub.items.indexWhere((item) => item.globalKey == sourceGlobalKey);
      if (itemIndex != -1) {
        final newItems = List<MediaItem>.from(hub.items);
        newItems[itemIndex] = updatedItem;
        items[i] = hub.copyWith(items: newItems);
      }
    }
  }

  @override
  void onWatchStateChanged(WatchStateEvent event) {
    if (event.changeType == WatchStateChangeType.progressUpdate) return;

    if (event.changeType == WatchStateChangeType.removedFromContinueWatching) {
      _removeContinueWatchingItem(event.itemId);
      unawaited(loadItems());
      return;
    }

    final affectedIds = {event.itemId, ...event.parentChain};
    final refreshItems = <String, MediaItem>{};
    for (final hub in items) {
      for (final item in hub.items) {
        if (affectedIds.contains(item.id)) {
          refreshItems[item.globalKey] = item;
        }
      }
    }
    for (final item in refreshItems.values) {
      unawaited(updateItem(item));
    }
  }

  void _removeContinueWatchingItem(String itemId) {
    _removeItemsFromHubs(hubMatches: _isContinueWatchingHub, itemMatches: (item) => item.id == itemId);
  }

  @override
  void onDeletionEvent(DeletionEvent event) {
    // This tab is server-backed: a download-only deletion leaves the server
    // item in place, so it must not evict anything here.
    if (event.isDownloadOnly) return;

    // Eviction is immediate for both origins. Push reconciliation belongs to
    // the coarse library event and its visibility/playback-aware pacer.
    _removeItemsFromHubs(
      hubMatches: (_) => true,
      itemMatches: (item) =>
          item.id == event.itemId || item.parentId == event.itemId || item.grandparentId == event.itemId,
    );
    if (event.origin == DeletionOrigin.local) {
      unawaited(loadItems());
    }
  }

  void _removeItemsFromHubs({
    required bool Function(MediaHub) hubMatches,
    required bool Function(MediaItem) itemMatches,
  }) {
    setState(() {
      for (var i = 0; i < items.length; i++) {
        final hub = items[i];
        if (!hubMatches(hub)) continue;
        final newItems = hub.items.where((item) => !itemMatches(item)).toList();
        if (newItems.length != hub.items.length) {
          items[i] = hub.copyWith(items: newItems, size: newItems.length);
        }
      }
      items.removeWhere((hub) => hub.items.isEmpty);
    });
  }

  @override
  IconData get emptyIcon => Symbols.recommend_rounded;

  @override
  String get emptyMessage => t.libraries.noRecommendations;

  @override
  String get errorContext => t.libraries.tabs.recommended;

  /// Detects Continue Watching hubs by hub identifier.
  /// Section-specific CW hubs use identifiers like "movie.inprogress.1".
  static bool _isContinueWatchingHub(MediaHub hub) => hub.isContinueWatchingHub;

  static bool _usesContinueWatchingAction(MediaHub hub) => hub.usesContinueWatchingAction;

  @override
  Future<void> loadItems() => runLoadTransaction(_loadRecommendedHubs);

  Future<List<MediaHub>> _loadRecommendedHubs() async {
    // Backend-aware fetch: Plex hits /hubs/sections, Jellyfin synthesises
    // Continue Watching + Next Up + Recently Added.
    final client = context.tryGetMediaClientForServer(serverIdOrNull(widget.library.serverId));
    final hubs = client == null
        ? <MediaHub>[]
        : List.of(
            await client.fetchLibraryHubs(
              widget.library.id,
              libraryName: widget.library.title,
              limit: defaultHubPreviewLimit,
              libraryKind: widget.library.kind,
            ),
          );
    hubs.removeWhere((hub) => hub.items.isEmpty);

    // Move Continue Watching hub to the front if present
    final cwIndex = hubs.indexWhere(_isContinueWatchingHub);
    if (cwIndex > 0) {
      final cwHub = hubs.removeAt(cwIndex);
      hubs.insert(0, cwHub);
    }

    // Fork: audiobooks, audio dramas and podcasts: own rows after the
    // server's, then started books first and finished books last.
    final library = widget.library;
    final serverId = library.serverId;
    final audioMode = AudioSettings.modeForLibrary(serverId, library.id);
    if (client != null && audioMode.isSpoken && library.kind == MediaKind.artist) {
      final rows = await AudioLibraryRows.build(client, library, audioMode);
      // "Next in series" leads, the rest follows the server's rows.
      final lead = rows.where((h) => h.identifier == 'retrowave_next_in_series').toList();
      hubs
        ..insertAll(0, lead)
        ..addAll(rows.where((h) => h.identifier != 'retrowave_next_in_series'));
    }
    if (serverId != null && audioMode.isBookLike) {
      await AudioExtras.instance.load();
      final started = client == null
          ? AudioExtras.instance.continueListening(serverId, library.id)
          : await _withProgress(client, serverId, AudioExtras.instance.continueListening(serverId, library.id));
      final finished = AudioExtras.instance.recentlyFinished(serverId, library.id);
      if (started.isNotEmpty) {
        hubs.insert(
          0,
          MediaHub(
            id: 'retrowave_continue_listening_${library.id}',
            identifier: 'retrowave_continue_listening',
            title: RetroStrings.audioContinueListening,
            type: 'album',
            items: started,
            size: started.length,
            serverId: serverId,
            libraryId: library.id,
          ),
        );
      }
      if (finished.isNotEmpty) {
        hubs.add(
          MediaHub(
            id: 'retrowave_finished_${library.id}',
            identifier: 'retrowave_finished',
            title: RetroStrings.audioRecentlyFinished,
            type: 'album',
            items: finished,
            size: finished.length,
            serverId: serverId,
            libraryId: library.id,
          ),
        );
      }
    }

    return hubs;
  }

  /// Fork: started books with their artwork (the author's image when the
  /// book has none), the time left, and a progress bar.
  Future<List<MediaItem>> _withProgress(MediaServerClient client, String serverId, List<MediaItem> books) async {
    Future<MediaItem> one(MediaItem stub) async {
      try {
        final results = await Future.wait([client.fetchItem(stub.id), client.fetchAlbumTracks(stub.id)]);
        final album = results[0] as MediaItem?;
        final tracks = results[1] as List<MediaItem>;
        final resume = AudioExtras.instance.resumeOf(serverId, stub.id);
        var total = 0;
        var done = 0;
        var reached = false;
        for (final t in tracks) {
          if (resume != null && t.id == resume.trackId) {
            reached = true;
            done += resume.position.inMilliseconds;
          } else if (!reached && resume != null) {
            done += t.durationMs ?? 0;
          }
          total += t.durationMs ?? 0;
        }
        final base = album ?? stub;
        final author = base.parentTitle ?? stub.parentTitle;
        final left = total > done ? RetroStrings.audioTimeLeft(formatDurationTextual(total - done)) : null;
        final current = resume == null ? null : tracks.where((t) => t.id == resume.trackId).firstOrNull;
        return base.copyWith(
          title: (base.title ?? '').isEmpty ? stub.title : base.title,
          thumbPath: base.thumbPath ?? base.parentThumbPath ?? current?.grandparentThumbPath ?? stub.thumbPath,
          parentTitle: [?author, ?left].join(' · '),
          summary: current?.title,
          durationMs: total > 0 ? total : null,
          viewOffsetMs: reached && done > 0 && done < total ? done : null,
          libraryId: stub.libraryId,
        );
      } catch (_) {
        return stub;
      }
    }

    return Future.wait([for (final book in books.take(20)) one(book)]);
  }

  List<GlobalKey<HubSectionState>> _keysForHubs(List<MediaHub> hubs) {
    final occurrences = <String, int>{};
    final liveIdentities = <String>{};
    final keys = <GlobalKey<HubSectionState>>[];
    for (final hub in hubs) {
      var identity = '${hub.serverId ?? ''}:${hub.identifier ?? hub.id}';
      final occurrence = occurrences.update(identity, (n) => n + 1, ifAbsent: () => 0);
      if (occurrence > 0) identity = '$identity#$occurrence';
      liveIdentities.add(identity);
      keys.add(_hubKeysByIdentity.putIfAbsent(identity, GlobalKey<HubSectionState>.new));
    }
    _hubKeysByIdentity.removeWhere((identity, _) => !liveIdentities.contains(identity));
    return keys;
  }

  bool _handleVerticalNavigation(List<GlobalKey<HubSectionState>> keys, int hubIndex, bool isUp) {
    return navigateVerticalHubRows(
      hubCount: keys.length,
      hubIndex: hubIndex,
      isUp: isUp,
      propagateTopBoundary: true,
      requestFocus: (targetIndex) {
        keys[targetIndex].currentState?.requestFocusFromMemory();
      },
    );
  }

  /// Focus the first item in the first hub (for tab activation)
  @override
  void focusFirstItem() {
    if (PlatformDetector.isTV()) {
      final rail = _tvBrowseRailKey.currentState;
      if (rail != null) {
        rail.requestFocus();
        return;
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final rail = _tvBrowseRailKey.currentState;
        if (rail != null) {
          rail.requestFocus();
        } else {
          focusEmptyState();
        }
      });
      return;
    }
    if (items.isNotEmpty) {
      _keysForHubs(items).first.currentState?.requestFocusAt(0);
    }
  }

  void _navigateToSidebar() {
    MainScreenFocusScope.focusSidebarOf(context);
  }

  // Extra top padding for focus decoration (scale + border extends beyond item bounds)
  static const double _focusDecorationPadding = 8.0;

  /// Fork: switch row kinds of this library type on and off.
  Future<void> _editRows(List<MediaHub> all) async {
    final type = LibraryRowFilter.typeOf(widget.library);
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialog) {
          // One switch per kind of row: the rows now shown, then hidden ones.
          final seen = <String>{};
          final shown = [
            for (final hub in all)
              if (seen.add(LibraryRowFilter.rowOf(hub))) hub,
          ];
          final hiddenOnly = {
            for (final e in LibraryRowFilter.hiddenOf(type).entries)
              if (!seen.contains(e.key)) e.key: e.value,
          };
          return AlertDialog(
            title: Text(RetroStrings.libraryRows),
            content: SizedBox(
              width: 460,
              child: ListView(
                shrinkWrap: true,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Text(RetroStrings.libraryRowsHint),
                  ),
                  for (final hub in shown)
                    SwitchListTile(
                      title: Text(hub.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                      value: !LibraryRowFilter.isHidden(type, hub),
                      onChanged: (on) async {
                        await LibraryRowFilter.setHidden(type, hub, !on);
                        setDialog(() {});
                      },
                    ),
                  for (final e in hiddenOnly.entries)
                    SwitchListTile(
                      title: Text(e.value.isEmpty ? e.key : e.value, maxLines: 1, overflow: TextOverflow.ellipsis),
                      value: false,
                      onChanged: (on) async {
                        await LibraryRowFilter.unhide(type, e.key);
                        setDialog(() {});
                      },
                    ),
                ],
              ),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.of(dialogContext).pop(), child: Text(RetroStrings.close)),
            ],
          );
        },
      ),
    );
  }

  @override
  Widget buildContent(List<MediaHub> items) {
    return SettingsBuilder(
      prefs: const [SettingsService.libraryHiddenRows],
      builder: (context) {
        final type = LibraryRowFilter.typeOf(widget.library);
        final visible = [
          for (final hub in items)
            if (!LibraryRowFilter.isHidden(type, hub)) hub,
        ];
        return _buildVisibleContent(visible, items, type);
      },
    );
  }

  Widget _buildVisibleContent(List<MediaHub> items, List<MediaHub> all, String type) {
    final hubKeys = _keysForHubs(items);

    if (PlatformDetector.isTV()) {
      return SettingsBuilder(
        prefs: const [SettingsService.hideSpoilers, SettingsService.libraryDensity, SettingsService.episodePosterMode],
        builder: (context) => _buildTvContent(items),
      );
    }

    return NestedTabScrollbar(
      child: CustomScrollView(
        // Allow focus decoration to render outside scroll bounds
        clipBehavior: Clip.none,
        slivers: [
          SliverOverlapInjector(handle: NestedScrollView.sliverOverlapAbsorberHandleFor(context)),
          // Fork: which rows this library type shows.
          SliverToBoxAdapter(
            child: Align(
              alignment: Alignment.centerRight,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
                child: TextButton.icon(
                  onPressed: () => unawaited(_editRows(all)),
                  icon: const AppIcon.retro(Symbols.tune_rounded, size: 18),
                  label: Text(
                    all.length > items.length
                        ? RetroStrings.libraryRowsHidden(all.length - items.length)
                        : RetroStrings.libraryRows,
                  ),
                ),
              ),
            ),
          ),
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(0, _focusDecorationPadding, 0, 8),
            sliver: SliverList.builder(
              itemCount: items.length,
              findChildIndexCallback: (key) {
                final index = hubKeys.indexOf(key as GlobalKey<HubSectionState>);
                return index < 0 ? null : index;
              },
              itemBuilder: (context, index) {
                final hub = items[index];
                final isContinueWatching = _isContinueWatchingHub(hub);
                final usesContinueWatchingAction = _usesContinueWatchingAction(hub);

                return HubSection(
                  key: hubKeys[index],
                  hub: hub,
                  menuEntries: [
                    MediaMenuExtraEntry(
                      icon: Symbols.visibility_off_rounded,
                      label: RetroStrings.libraryRowHide,
                      onSelected: () => unawaited(LibraryRowFilter.setHidden(type, hub, true)),
                    ),
                  ],
                  focusMemory: _hubFocusMemory,
                  icon: hubIconFor(hub),
                  isInContinueWatching: isContinueWatching,
                  usesContinueWatchingAction: usesContinueWatchingAction,
                  onRefresh: updateItem,
                  onRemoveFromContinueWatching: isContinueWatching ? _refreshContinueWatching : null,
                  onVerticalNavigation: (isUp) => _handleVerticalNavigation(hubKeys, index, isUp),
                  onBack: widget.onBack,
                  onNavigateUp: index == 0 ? widget.onBack : null,
                  onNavigateToSidebar: _navigateToSidebar,
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTvContent(List<MediaHub> items) {
    final tvHubs = items.where((hub) => hub.items.isNotEmpty).toList();
    return TvSpotlightScaffold(
      hubs: tvHubs,
      spotlightListenable: _spotlight,
      resolveSpotlight: () => _spotlight.resolve(tvHubs),
      resolveClient: (spotlight) =>
          context.tryGetMediaClientForServer(serverIdOrNull(spotlight?.serverId ?? widget.library.serverId)),
      foreground: tvHubs.isEmpty
          ? const SizedBox.shrink()
          : Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: TvBrowseRail(
                key: _tvBrowseRailKey,
                hubs: tvHubs,
                focusMemory: _hubFocusMemory,
                iconForHub: (hub, _) => hubIconFor(hub),
                onFocusedItemChanged: _setSpotlightItem,
                onRefresh: updateItem,
                onRemoveFromContinueWatching: _refreshContinueWatching,
                isContinueWatchingHub: _isContinueWatchingHub,
                usesContinueWatchingAction: _usesContinueWatchingAction,
                onNavigateUp: widget.onNavigateToChrome ?? widget.onBack,
                onNavigateToSidebar: _navigateToSidebar,
                onBack: widget.onBack,
                tallPosterScale: TvBrowseRailLayout.compactTallPosterScale,
                widePosterScale: TvBrowseRailLayout.compactEpisodeThumbnailScale,
              ),
            ),
    );
  }

  /// Refresh the Continue Watching section
  void _refreshContinueWatching() {
    // Reload all data to refresh the continue watching section
    loadItems();
  }
}
