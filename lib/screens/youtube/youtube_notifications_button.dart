import 'dart:async';

import 'package:cached_network_image_ce/cached_network_image.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../services/youtube/youtube_notification_history.dart';
import '../../services/youtube/youtube_watchlist.dart';
import '../../theme/mono_tokens.dart';
import '../../widgets/app_icon.dart';
import 'youtube_player_screen.dart';
import 'youtube_strings.dart';

/// Fork: the bell in the feed bar. Opens a panel with the new videos from
/// favourite channels; a click plays one, the plus adds it to the watchlist,
/// a right click (or long press) removes it from the list.
class YouTubeNotificationsButton extends StatefulWidget {
  const YouTubeNotificationsButton({super.key});

  @override
  State<YouTubeNotificationsButton> createState() => _YouTubeNotificationsButtonState();
}

class _YouTubeNotificationsButtonState extends State<YouTubeNotificationsButton> {
  final _history = YouTubeNotificationHistory.instance;
  final _menu = MenuController();

  /// The bell and the panel: a click anywhere else closes the panel.
  final _tapGroup = Object();

  // Fork: the panel and the bell, to tell a click outside from one inside.
  final _panelKey = GlobalKey();
  final _bellKey = GlobalKey();
  bool _routeAdded = false;

  /// Fork: a click anywhere outside the panel closes it. A global pointer
  /// route sees every click Flutter gets, also where another widget on the
  /// page took the tap first (the tap-outside region missed those).
  void _onGlobalPointer(PointerEvent event) {
    if (event is! PointerDownEvent || !_menu.isOpen) return;
    for (final key in [_panelKey, _bellKey]) {
      final box = key.currentContext?.findRenderObject() as RenderBox?;
      if (box != null && box.attached && (box.localToGlobal(Offset.zero) & box.size).contains(event.position)) return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_menu.isOpen) _menu.close();
    });
  }

  void _setGlobalRoute(bool on) {
    if (on == _routeAdded) return;
    _routeAdded = on;
    if (on) {
      GestureBinding.instance.pointerRouter.addGlobalRoute(_onGlobalPointer);
    } else {
      GestureBinding.instance.pointerRouter.removeGlobalRoute(_onGlobalPointer);
    }
  }

  @override
  void initState() {
    super.initState();
    unawaited(_history.load());
  }

  @override
  void dispose() {
    _setGlobalRoute(false);
    super.dispose();
  }

  /// Fork: the main screen keeps the YouTube page alive with tickers off
  /// while another page shows; the panel closes then instead of staying over
  /// that page.
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!TickerMode.valuesOf(context).enabled && _menu.isOpen) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_menu.isOpen) _menu.close();
      });
    }
  }

  Future<void> _play(YouTubeNotificationEntry entry) async {
    _menu.close();
    unawaited(_history.markRead(entry.video.id));
    await YouTubePlayerScreen.open(context, [entry.video]);
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _history,
      builder: (context, _) {
        final unread = _history.unread;
        return MenuAnchor(
          controller: _menu,
          onOpen: () => _setGlobalRoute(true),
          onClose: () => _setGlobalRoute(false),
          alignmentOffset: const Offset(-360, 4),
          menuChildren: [
            TapRegion(
              groupId: _tapGroup,
              onTapOutside: (_) => _menu.close(),
              child: KeyedSubtree(key: _panelKey, child: _panel(context)),
            ),
          ],
          builder: (context, controller, _) => TapRegion(
            groupId: _tapGroup,
            child: IconButton(
              key: _bellKey,
              tooltip: unread > 0 ? YtStrings.notificationsUnread(unread) : YtStrings.notifications,
              onPressed: () => controller.isOpen ? controller.close() : controller.open(),
              icon: Badge(
                isLabelVisible: unread > 0,
                label: Text(unread > 99 ? '99+' : '$unread'),
                child: const AppIcon.retro(Symbols.notifications_rounded),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _panel(BuildContext context) {
    final mono = tokens(context);
    final theme = Theme.of(context);
    return ListenableBuilder(
      listenable: _history,
      builder: (context, _) {
        final entries = _history.entries;
        return SizedBox(
          width: 420,
          height: 520,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 4, 4),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        YtStrings.notifications,
                        style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800),
                      ),
                    ),
                    IconButton(
                      tooltip: YtStrings.markAllRead,
                      onPressed: _history.unread == 0 ? null : () => unawaited(_history.markAllRead()),
                      icon: const AppIcon.retro(Symbols.done_all_rounded, size: 20),
                    ),
                    IconButton(
                      tooltip: YtStrings.clearNotifications,
                      onPressed: entries.isEmpty ? null : () => unawaited(_history.clear()),
                      icon: const AppIcon.retro(Symbols.clear_all_rounded, size: 20),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1),
              Expanded(
                child: entries.isEmpty
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: Text(
                            YtStrings.notificationsNone,
                            textAlign: TextAlign.center,
                            style: TextStyle(color: mono.textMuted),
                          ),
                        ),
                      )
                    : Scrollbar(
                        child: ListView.builder(
                          padding: const EdgeInsets.symmetric(vertical: 6),
                          itemCount: entries.length,
                          itemBuilder: (context, i) => _row(context, entries[i]),
                        ),
                      ),
              ),
              if (entries.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                  child: Text(
                    YtStrings.notificationsRemoveHint,
                    style: TextStyle(fontSize: 11, color: mono.textMuted),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  Widget _row(BuildContext context, YouTubeNotificationEntry entry) {
    final mono = tokens(context);
    final theme = Theme.of(context);
    final video = entry.video;
    void remove() => unawaited(_history.remove(video.id));
    return InkWell(
      mouseCursor: SystemMouseCursors.click,
      onTap: () => unawaited(_play(entry)),
      onSecondaryTap: remove,
      onLongPress: remove,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        child: Row(
          children: [
            SizedBox(
              width: 10,
              child: entry.read
                  ? null
                  : Container(
                      width: 7,
                      height: 7,
                      decoration: BoxDecoration(shape: BoxShape.circle, color: theme.colorScheme.primary),
                    ),
            ),
            const SizedBox(width: 6),
            ClipRRect(
              borderRadius: BorderRadius.circular(mono.radiusSm),
              child: SizedBox(
                width: 112,
                height: 63,
                child: video.thumbnailUrl == null
                    ? ColoredBox(color: mono.surface)
                    : CachedNetworkImage(imageUrl: video.thumbnailUrl!, memCacheWidth: 320, fit: BoxFit.cover),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    video.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: entry.read ? FontWeight.w500 : FontWeight.w800,
                      color: entry.read ? mono.textMuted : mono.text,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    '${video.channelTitle} · ${YtStrings.age(video.publishedAt)}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 11, color: mono.textMuted),
                  ),
                ],
              ),
            ),
            // Adds the video to the app's watchlist (again: removes it).
            ListenableBuilder(
              listenable: YouTubeWatchlist.instance,
              builder: (context, _) {
                final queued = YouTubeWatchlist.instance.contains(video.id);
                return IconButton(
                  tooltip: queued ? YtStrings.removeFromWatchlist : YtStrings.addToWatchlist,
                  onPressed: () => unawaited(YouTubeWatchlist.instance.toggle(video)),
                  icon: AppIcon(
                    queued ? Symbols.check_rounded : Symbols.add_rounded,
                    fill: 1,
                    size: 20,
                    color: queued ? theme.colorScheme.primary : mono.textMuted,
                  ),
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}
