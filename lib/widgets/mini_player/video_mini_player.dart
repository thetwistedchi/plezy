import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../mpv/video.dart' show videoSurfaceDetached;
import '../../screens/youtube/youtube_strings.dart';
import '../../theme/gapped_track_shape.dart';
import '../../theme/player_style.dart';
import '../../theme/mono_tokens.dart';
import '../../theme/retrowave_colors.dart';
import '../app_icon.dart';

/// A playing video the bottom bar can show and control: the Plex player or
/// the YouTube player, minimized.
abstract class VideoMiniSession {
  /// `plex` or `youtube`. Opening a player of the other kind stops this one.
  String get kind;
  String get title;
  String? get subtitle;
  bool get isPlaying;
  Duration get position;
  Duration get duration;
  bool get canNext;

  /// 0 to 1.
  double get volume;

  void togglePlay();
  void seekBy(Duration delta);
  void next();
  void setVolume(double volume);

  /// Moves the native video into the bar, in physical pixels of the view.
  void placeVideo({required int left, required int top, required int right, required int bottom, required double dpr});

  /// Back to the full player.
  void expand();

  /// Ends playback and closes the player.
  void stop();

  /// True when the player already takes media keys through Windows' media
  /// controls (the Plex player); otherwise the mini player handles the
  /// keyboard's media keys while minimized.
  bool get hasSystemMediaControls => false;

  /// Fork: false when the video is in Android's floating window
  /// (FloatingVideo), which brings its own buttons.
  bool get hasBar => true;
}

/// The minimized video, if any. The profile shell shows [VideoMiniPlayerBar]
/// while [session] is set.
class VideoMiniPlayer extends ChangeNotifier {
  VideoMiniPlayer._();
  static final instance = VideoMiniPlayer._();

  static const double barHeight = 96;

  VideoMiniSession? _session;
  VideoMiniSession? get session => _session;
  bool get active => _session != null;

  void show(VideoMiniSession session) {
    _session = session;
    videoSurfaceDetached.value = true;
    if (!session.hasSystemMediaControls) _listenToMediaKeys(true);
    notifyListeners();
  }

  bool _mediaKeysAttached = false;

  void _listenToMediaKeys(bool on) {
    if (on == _mediaKeysAttached) return;
    _mediaKeysAttached = on;
    if (on) {
      HardwareKeyboard.instance.addHandler(_onKey);
    } else {
      HardwareKeyboard.instance.removeHandler(_onKey);
    }
  }

  bool _onKey(KeyEvent event) {
    final session = _session;
    if (session == null || event is! KeyDownEvent) return false;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.mediaPlayPause ||
        (key == LogicalKeyboardKey.mediaPlay && !session.isPlaying) ||
        (key == LogicalKeyboardKey.mediaPause && session.isPlaying)) {
      session.togglePlay();
      return true;
    }
    if (key == LogicalKeyboardKey.mediaTrackNext && session.canNext) {
      session.next();
      return true;
    }
    if (key == LogicalKeyboardKey.mediaStop) {
      session.stop();
      return true;
    }
    return false;
  }

  /// Removes [session] if it is the one shown. The full player's video
  /// surfaces report their own rect again from here on.
  void clear(VideoMiniSession session) {
    if (!identical(_session, session)) return;
    _session = null;
    _listenToMediaKeys(false);
    videoSurfaceDetached.value = false;
    notifyListeners();
  }

  /// A new player of another kind is opening: the minimized one stops.
  void stopOtherThan(String kind) {
    final session = _session;
    if (session != null && session.kind != kind) session.stop();
  }
}

/// A page route that can step aside for the mini-player: while [minimized],
/// it covers nothing, takes no input, is not the current route (so the
/// player's keyboard handling and focus stand down) and a back gesture goes
/// to the page beneath it instead of closing the player.
mixin MinimizableRoute<T> on ModalRoute<T> {
  bool _minimized = false;
  Route<dynamic>? _below;

  static final Set<MinimizableRoute<dynamic>> _minimizedRoutes = {};

  /// Fork: bumps whenever a player minimizes or expands, so a page's
  /// "covered" state ([isCurrentOrUnderMinimized]) can be rebuilt.
  static final ValueNotifier<int> minimizedRevision = ValueNotifier(0);

  /// Fork: [route] is the top route, or only a minimized player sits above it.
  /// Back buttons and back keys use this in place of [Route.isCurrent], which
  /// stays false for the page under the mini player.
  static bool isCurrentOrUnderMinimized(Route<dynamic> route) {
    if (route.isCurrent) return true;
    if (!route.isActive) return false;
    for (final m in _minimizedRoutes) {
      if (identical(m._below, route) && m.isTopRoute && m.isActive) return true;
    }
    return false;
  }

  /// Fork: [NavigatorState.popUntil] that leaves a minimized player alone:
  /// the pages above and below it close until [predicate] holds.
  static void popUntil(NavigatorState nav, RoutePredicate predicate) {
    nav.popUntil((route) => predicate(route) || (route is MinimizableRoute && route.minimized));
    for (final player in _minimizedRoutes) {
      if (!identical(player.navigator, nav) || !player.isTopRoute) continue;
      player.staysMinimized = true;
      var below = player._below;
      while (below != null && below.isActive && !below.isFirst && !predicate(below)) {
        nav.removeRouteBelow(player);
        if (identical(player._below, below)) return;
        below = player._below;
      }
      return;
    }
  }

  /// Fork: set when the page the player opened (a channel) was left for
  /// somewhere else than the player, which then doesn't come back full size.
  bool staysMinimized = false;

  /// Fork: closes [route] if [isCurrentOrUnderMinimized]: a plain pop when it
  /// is on top, otherwise it is taken out from under the mini player.
  static bool popRoute(Route<dynamic> route, [Object? result]) {
    final nav = route.navigator;
    if (nav == null || !isCurrentOrUnderMinimized(route)) return false;
    if (route.isCurrent) {
      nav.pop(result);
    } else {
      if (route.isFirst) return false;
      nav.removeRoute(route);
    }
    return true;
  }

  bool get minimized => _minimized;

  set minimized(bool value) {
    if (_minimized == value) return;
    _minimized = value;
    staysMinimized = false;
    // Fork: Android's page transition leaves a covered page faded out and
    // moved aside. Under a minimized player it is the page in view.
    if (Platform.isAndroid) controller?.value = value ? 0 : 1;
    if (value) {
      _minimizedRoutes.add(this);
      // Keyboard focus goes to the page under the bar instead of nowhere.
      final below = _below;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!_minimized || below is! ModalRoute || !below.isActive) return;
        final pageContext = below.subtreeContext;
        if (pageContext == null || !pageContext.mounted) return;
        final scope = FocusScope.of(pageContext);
        if (!scope.hasFocus) scope.requestFocus();
      });
    } else {
      _minimizedRoutes.remove(this);
    }
    minimizedRevision.value++;
    final entries = overlayEntries;
    if (entries.isNotEmpty) entries.first.opaque = opaque;
    changedInternalState();
  }

  @override
  void dispose() {
    if (_minimizedRoutes.remove(this)) minimizedRevision.value++;
    super.dispose();
  }

  @override
  bool get opaque => !_minimized && super.opaque;

  @override
  bool get isCurrent => !_minimized && super.isCurrent;

  /// True while this route is the top of its navigator, minimized or not.
  bool get isTopRoute => super.isCurrent;

  @override
  Widget buildModalBarrier() => _minimized ? const IgnorePointer(child: SizedBox.expand()) : super.buildModalBarrier();

  @override
  void didChangePrevious(Route<dynamic>? previousRoute) {
    _below = previousRoute;
    super.didChangePrevious(previousRoute);
    _neighbourChanged();
  }

  @override
  void didChangeNext(Route<dynamic>? nextRoute) {
    super.didChangeNext(nextRoute);
    _neighbourChanged();
  }

  @override
  void didPopNext(Route<dynamic> nextRoute) {
    super.didPopNext(nextRoute);
    _neighbourChanged();
  }

  /// Fork: with a page opened over the minimized player, or the one under it
  /// closed, another page is in view.
  void _neighbourChanged() {
    if (!_minimized) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_minimized) minimizedRevision.value++;
    });
  }

  @override
  RoutePopDisposition get popDisposition => _minimized ? RoutePopDisposition.doNotPop : super.popDisposition;

  @override
  void onPopInvokedWithResult(bool didPop, T? result) {
    if (!_minimized) {
      super.onPopInvokedWithResult(didPop, result);
      return;
    }
    if (didPop) return;
    // Back on the page under the minimized player: close that page.
    final below = _below;
    // Fork: Android's Back always arrives here, so the page has its say as if
    // it were on top: an open sheet, the browser's history, the home tab.
    if (Platform.isAndroid && below != null && below.isActive) {
      if (below.willHandlePopInternally) {
        below.didPop(null);
        return;
      }
      if (below is ModalRoute && below.popDisposition == RoutePopDisposition.doNotPop) {
        below.onPopInvokedWithResult(false, null);
        return;
      }
    }
    _removeBelow();
  }

  void _removeBelow() {
    final below = _below;
    final nav = navigator;
    if (nav == null || below == null || below.isFirst || !below.isActive) return;
    nav.removeRouteBelow(this);
  }

  bool _popPending = false;

  /// Fork: a page under the minimized player that closes itself with
  /// [NavigatorState.pop] means itself, not the player that is formally on
  /// top. A second pop in the same breath (popUntil) takes the player along.
  @override
  bool didPop(T? result) {
    if (!_minimized || _popPending) return super.didPop(result);
    _popPending = true;
    scheduleMicrotask(() {
      _popPending = false;
      if (_minimized && isActive && isTopRoute) _removeBelow();
    });
    return false;
  }
}

/// The bar along the bottom of the app while a video is minimized.
class VideoMiniPlayerBar extends StatefulWidget {
  const VideoMiniPlayerBar({super.key, required this.session});

  final VideoMiniSession session;

  @override
  State<VideoMiniPlayerBar> createState() => _VideoMiniPlayerBarState();
}

class _VideoMiniPlayerBarState extends State<VideoMiniPlayerBar> {
  static const _videoWidth = 142.0;
  static const _videoHeight = 80.0;
  static const _videoLeft = 20.0;

  final _videoKey = GlobalKey();
  Timer? _tick;
  List<int>? _sent;
  bool _stopping = false;

  // Fork: volume before muting from the bar, and hover on the seek line.
  double _volumeBeforeMute = 1;
  bool _seekHover = false;

  void _toggleMute(VideoMiniSession session) {
    if (session.volume > 0) {
      _volumeBeforeMute = session.volume;
      session.setVolume(0);
    } else {
      session.setVolume(_volumeBeforeMute > 0 ? _volumeBeforeMute : 1);
    }
    setState(() {});
  }

  /// Seeks to the share [dx] of [width] along the line at the top.
  void _seekTo(VideoMiniSession session, double dx, double width) {
    final duration = session.duration;
    if (duration <= Duration.zero || width <= 0) return;
    final target = duration * (dx / width).clamp(0.0, 1.0);
    session.seekBy(target - session.position);
    setState(() {});
  }

  @override
  void initState() {
    super.initState();
    _tick = Timer.periodic(const Duration(milliseconds: 500), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void didUpdateWidget(covariant VideoMiniPlayerBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.session, widget.session)) {
      _sent = null;
      _stopping = false;
    }
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  void _placeVideo() {
    if (!mounted) return;
    final box = _videoKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize || !box.attached) return;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final origin = box.localToGlobal(Offset.zero);
    final rect = [
      (origin.dx * dpr).floor(),
      (origin.dy * dpr).floor(),
      ((origin.dx + box.size.width) * dpr).ceil(),
      ((origin.dy + box.size.height) * dpr).ceil(),
    ];
    final sent = _sent;
    if (sent != null && listEquals(sent, rect)) return;
    _sent = rect;
    widget.session.placeVideo(left: rect[0], top: rect[1], right: rect[2], bottom: rect[3], dpr: dpr);
  }

  static String _time(Duration d) {
    final h = d.inHours;
    final m = d.inMinutes.remainder(60).toString().padLeft(h > 0 ? 2 : 1, '0');
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return h > 0 ? '$h:$m:$s' : '$m:$s';
  }

  @override
  Widget build(BuildContext context) {
    WidgetsBinding.instance.addPostFrameCallback((_) => _placeVideo());
    final session = widget.session;
    final style = PlayerStyle.of(context);
    // Retrowave colours in that theme, the active theme's own elsewhere.
    final retro = RetroColors.isActive(context);
    final mono = tokens(context);
    final scheme = Theme.of(context).colorScheme;
    final barColor = retro ? RetroColors.rock : mono.surface;
    final lineColor = retro ? RetroColors.outline : mono.outline;
    final textColor = retro ? RetroColors.moon : mono.text;
    final accent = retro ? RetroColors.magenta : scheme.primary;
    final gradient = style.progressGradient ?? [scheme.primary, scheme.primary];
    final position = session.position;
    final duration = session.duration;
    final progress = duration.inMilliseconds > 0
        ? (position.inMilliseconds / duration.inMilliseconds).clamp(0.0, 1.0)
        : 0.0;
    final theme = Theme.of(context);
    final muted = retro ? const Color(0xB3F2EEFF) : mono.textMuted;

    // Fork: calm neon glyphs like the full player; time and volume slider
    // give way in narrow windows so nothing overflows.
    return LayoutBuilder(
      builder: (context, box) {
        final wide = box.maxWidth >= 1000;
        return RetroIconScope(
          child: SizedBox(
            height: VideoMiniPlayer.barHeight,
            child: Material(
              type: MaterialType.transparency,
              child: CustomPaint(
                // Paints the bar around a hole: the native video shows through it.
                painter: _BarPainter(
                  hole: const Rect.fromLTWH(
                    _videoLeft,
                    (VideoMiniPlayer.barHeight - _videoHeight) / 2,
                    _videoWidth,
                    _videoHeight,
                  ),
                  color: barColor,
                  border: lineColor,
                ),
                child: Stack(
                  children: [
                    // Fork: the line at the top seeks (click or drag); it grows a
                    // little under the mouse.
                    Positioned(
                      left: 0,
                      right: 0,
                      top: 0,
                      height: 12,
                      child: LayoutBuilder(
                        builder: (context, box) => MouseRegion(
                          cursor: duration > Duration.zero ? SystemMouseCursors.click : MouseCursor.defer,
                          onEnter: (_) => setState(() => _seekHover = true),
                          onExit: (_) => setState(() => _seekHover = false),
                          child: GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTapDown: (d) => _seekTo(session, d.localPosition.dx, box.maxWidth),
                            onHorizontalDragUpdate: (d) => _seekTo(session, d.localPosition.dx, box.maxWidth),
                            child: Align(
                              alignment: Alignment.topCenter,
                              child: SizedBox(
                                height: _seekHover ? 6 : 3,
                                child: Stack(
                                  children: [
                                    ColoredBox(color: lineColor, child: const SizedBox.expand()),
                                    FractionallySizedBox(
                                      alignment: Alignment.centerLeft,
                                      widthFactor: progress,
                                      child: DecoratedBox(
                                        decoration: BoxDecoration(gradient: LinearGradient(colors: gradient)),
                                        child: const SizedBox.expand(),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                    Positioned.fill(
                      child: Padding(
                        padding: const EdgeInsets.only(left: _videoLeft, right: 20),
                        child: Row(
                          children: [
                            Tooltip(
                              message: YtStrings.openPlayer,
                              child: MouseRegion(
                                cursor: SystemMouseCursors.click,
                                child: GestureDetector(
                                  behavior: HitTestBehavior.opaque,
                                  onTap: session.expand,
                                  child: SizedBox(key: _videoKey, width: _videoWidth, height: _videoHeight),
                                ),
                              ),
                            ),
                            const SizedBox(width: 16),
                            SizedBox(
                              width: wide ? 260 : 170,
                              child: MouseRegion(
                                cursor: SystemMouseCursors.click,
                                child: GestureDetector(
                                  onTap: session.expand,
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        session.title,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: theme.textTheme.titleSmall?.copyWith(
                                          color: textColor,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                      if (session.subtitle case final subtitle? when subtitle.isNotEmpty)
                                        Text(
                                          subtitle,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: theme.textTheme.bodySmall?.copyWith(color: muted),
                                        ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                            Expanded(
                              child: Row(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  _BarButton(
                                    color: textColor,
                                    icon: Symbols.replay_10_rounded,
                                    tooltip: YtStrings.back10s,
                                    onPressed: () => session.seekBy(const Duration(seconds: -10)),
                                  ),
                                  const SizedBox(width: 8),
                                  Tooltip(
                                    message: session.isPlaying ? YtStrings.pause : YtStrings.play,
                                    // Fork: like the full player's play button: on
                                    // retrowave the neon glyph on a dark disc with a
                                    // rim in the play colour.
                                    child: Material(
                                      color: retro ? const Color(0xE6140327) : (style.playButtonFill ?? scheme.primary),
                                      shape: CircleBorder(
                                        side: retro
                                            ? BorderSide(color: style.playButtonFill ?? accent, width: 1.5)
                                            : BorderSide.none,
                                      ),
                                      child: InkWell(
                                        customBorder: const CircleBorder(),
                                        onTap: () {
                                          session.togglePlay();
                                          setState(() {});
                                        },
                                        child: SizedBox(
                                          width: 40,
                                          height: 40,
                                          child: Center(
                                            child: AppIcon(
                                              session.isPlaying ? Symbols.pause_rounded : Symbols.play_arrow_rounded,
                                              fill: 1,
                                              size: retro ? 22 : 20,
                                              color: retro ? Colors.white : (style.playButtonIcon ?? scheme.onPrimary),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  _BarButton(
                                    color: textColor,
                                    icon: Symbols.forward_30_rounded,
                                    tooltip: YtStrings.forward30s,
                                    onPressed: () => session.seekBy(const Duration(seconds: 30)),
                                  ),
                                  if (session.canNext) ...[
                                    const SizedBox(width: 4),
                                    _BarButton(
                                      color: textColor,
                                      icon: Symbols.skip_next_rounded,
                                      tooltip: YtStrings.nextItem,
                                      onPressed: session.next,
                                    ),
                                  ],
                                ],
                              ),
                            ),
                            if (wide)
                              Text(
                                duration > Duration.zero ? '${_time(position)} / ${_time(duration)}' : _time(position),
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: muted,
                                  fontFeatures: const [FontFeature.tabularFigures()],
                                ),
                              ),
                            const SizedBox(width: 12),
                            _BarButton(
                              color: textColor,
                              icon: session.volume <= 0 ? Symbols.volume_off_rounded : Symbols.volume_up_rounded,
                              tooltip: session.volume <= 0 ? YtStrings.unmute : YtStrings.mute,
                              onPressed: () => _toggleMute(session),
                            ),
                            if (wide)
                              SizedBox(
                                width: 96,
                                child: SliderTheme(
                                  data: SliderTheme.of(context).copyWith(
                                    trackHeight: 4,
                                    trackGap: 0,
                                    trackShape: GappedTrackShape(activeGradient: gradient),
                                    activeTrackColor: gradient.last,
                                    inactiveTrackColor: lineColor,
                                    thumbColor: textColor,
                                    thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
                                    overlayShape: const RoundSliderOverlayShape(overlayRadius: 12),
                                    tickMarkShape: SliderTickMarkShape.noTickMark,
                                  ),
                                  child: Slider(
                                    value: session.volume.clamp(0.0, 1.0),
                                    onChanged: (v) {
                                      session.setVolume(v);
                                      setState(() {});
                                    },
                                  ),
                                ),
                              ),
                            const SizedBox(width: 4),
                            _BarButton(
                              color: textColor,
                              icon: Symbols.open_in_full_rounded,
                              tooltip: YtStrings.openPlayer,
                              onPressed: session.expand,
                            ),
                            const SizedBox(width: 8),
                            Tooltip(
                              message: YtStrings.stopAndClose,
                              child: OutlinedButton.icon(
                                onPressed: _stopping
                                    ? null
                                    : () {
                                        setState(() => _stopping = true);
                                        session.stop();
                                        // Fork: if the player didn't close (busy
                                        // restarting), the button works again.
                                        Timer(const Duration(seconds: 2), () {
                                          if (mounted && _stopping) setState(() => _stopping = false);
                                        });
                                      },
                                icon: AppIcon(Symbols.stop_rounded, fill: 1, size: 16, color: textColor),
                                label: Text(YtStrings.stop),
                                style: OutlinedButton.styleFrom(
                                  foregroundColor: textColor,
                                  backgroundColor: accent.withValues(alpha: 0.14),
                                  side: BorderSide(color: accent),
                                  shape: const StadiumBorder(),
                                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _BarButton extends StatelessWidget {
  const _BarButton({required this.icon, required this.tooltip, required this.onPressed, required this.color});

  final Color color;

  final IconData icon;
  final String tooltip;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: tooltip,
      onPressed: onPressed,
      icon: AppIcon(icon, size: 22, color: color),
    );
  }
}

class _BarPainter extends CustomPainter {
  const _BarPainter({required this.hole, required this.color, required this.border});

  final Rect hole;
  final Color color;
  final Color border;

  @override
  void paint(Canvas canvas, Size size) {
    final holeRRect = RRect.fromRectAndRadius(hole, const Radius.circular(8));
    final path = Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(Offset.zero & size)
      ..addRRect(holeRRect);
    canvas.drawPath(path, Paint()..color = color);
    canvas.drawRRect(
      holeRRect,
      Paint()
        ..color = border
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1,
    );
    canvas.drawLine(Offset.zero, Offset(size.width, 0), Paint()..color = border);
  }

  @override
  bool shouldRepaint(covariant _BarPainter oldDelegate) =>
      oldDelegate.hole != hole || oldDelegate.color != color || oldDelegate.border != border;
}
