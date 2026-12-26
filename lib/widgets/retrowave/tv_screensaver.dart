import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:provider/provider.dart';

import '../../i18n/app_locale_utils.dart';
import '../../i18n/strings.g.dart';
import '../../media/ids.dart';
import '../../media/media_item.dart';
import '../../services/music/music_playback_service.dart';
import '../../services/retrowave/audio/audio_settings.dart';
import '../../services/settings_service.dart';
import '../../utils/media_image_helper.dart';
import '../../utils/provider_extensions.dart';
import '../optimized_media_image.dart';

/// Fork: screensaver for Samsung TVs while music, podcasts or audiobooks play
/// ([AudioSettings.screensaver]). It starts after the chosen minutes without a
/// remote button and never during video. The button that ends it does
/// nothing else, so a press can't skip or stop by accident.
class TvScreensaver extends StatefulWidget {
  const TvScreensaver({super.key, required this.child});

  final Widget child;

  @override
  State<TvScreensaver> createState() => _TvScreensaverState();
}

class _TvScreensaverState extends State<TvScreensaver> {
  DateTime _lastInput = DateTime.now();
  Timer? _check;
  bool _visible = false;

  /// The key whose press ended the screensaver: its release is swallowed too.
  PhysicalKeyboardKey? _wakeKey;

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_onKey);
    _check = Timer.periodic(const Duration(seconds: 10), (_) => _evaluate());
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onKey);
    _check?.cancel();
    super.dispose();
  }

  bool _onKey(KeyEvent event) {
    _lastInput = DateTime.now();
    if (_wakeKey == event.physicalKey) {
      if (event is KeyUpEvent) _wakeKey = null;
      return true;
    }
    if (!_visible) return false;
    _wakeKey = event is KeyUpEvent ? null : event.physicalKey;
    setState(() => _visible = false);
    return true;
  }

  TvScreensaverStyle get _style => SettingsService.instance.read(AudioSettings.screensaver);

  void _evaluate() {
    if (!mounted) return;
    final music = context.read<MusicPlaybackService>();
    final playing = music.isPlaying || music.status == MusicPlaybackStatus.loading;
    if (_visible) {
      // The listening has ended (paused, stopped, finished): show the app again.
      if (!playing || _style == TvScreensaverStyle.off) setState(() => _visible = false);
      return;
    }
    if (!playing || _style == TvScreensaverStyle.off) return;
    final minutes = SettingsService.instance.read(AudioSettings.screensaverMinutes);
    if (DateTime.now().difference(_lastInput) >= Duration(minutes: minutes)) setState(() => _visible = true);
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        widget.child,
        IgnorePointer(
          ignoring: !_visible,
          child: AnimatedOpacity(
            opacity: _visible ? 1 : 0,
            duration: Duration(milliseconds: _visible ? 1500 : 250),
            child: _visible ? _ScreensaverView(style: _style) : const SizedBox.shrink(),
          ),
        ),
      ],
    );
  }
}

class _ScreensaverView extends StatelessWidget {
  const _ScreensaverView({required this.style});

  final TvScreensaverStyle style;

  @override
  Widget build(BuildContext context) {
    final music = context.watch<MusicPlaybackService>();
    final track = music.currentTrack;
    final content = switch (style) {
      TvScreensaverStyle.cover when track != null => _CoverContent(track: track, music: music),
      TvScreensaverStyle.clock => _ClockContent(track: track),
      TvScreensaverStyle.black => null,
      _ => const _LogoContent(),
    };
    return ColoredBox(
      color: Colors.black,
      child: content == null ? const SizedBox.expand() : _Drifting(child: content),
    );
  }
}

/// Title and artist, show or author of what is playing.
String _subtitleOf(MediaItem track) =>
    track.trackArtistTitle ?? track.grandparentTitle ?? track.parentTitle ?? '';

/// Moves [child] slowly across the screen and lets it bounce off the edges,
/// so no part of the picture stays in one place.
class _Drifting extends StatefulWidget {
  const _Drifting({required this.child});

  final Widget child;

  @override
  State<_Drifting> createState() => _DriftingState();
}

class _DriftingState extends State<_Drifting> with SingleTickerProviderStateMixin {
  static const _speed = 24.0; // logical pixels per second

  final _childKey = GlobalKey();
  late final Ticker _ticker;
  Duration _last = Duration.zero;
  Offset _position = Offset.zero;
  late Offset _velocity;
  bool _placed = false;

  @override
  void initState() {
    super.initState();
    final random = math.Random();
    final angle = math.pi / 6 + random.nextDouble() * math.pi / 6;
    _velocity = Offset(
      math.cos(angle) * (random.nextBool() ? 1 : -1),
      math.sin(angle) * (random.nextBool() ? 1 : -1),
    ) * _speed;
    _ticker = createTicker(_tick)..start();
  }

  @override
  void dispose() {
    _ticker.dispose();
    super.dispose();
  }

  void _tick(Duration elapsed) {
    final dt = (elapsed - _last).inMicroseconds / 1e6;
    _last = elapsed;
    final area = context.size;
    final size = _childKey.currentContext?.size;
    if (area == null || size == null) return;
    final maxX = math.max(0.0, area.width - size.width);
    final maxY = math.max(0.0, area.height - size.height);
    if (!_placed) {
      final random = math.Random();
      setState(() {
        _position = Offset(random.nextDouble() * maxX, random.nextDouble() * maxY);
        _placed = true;
      });
      return;
    }
    var next = _position + _velocity * dt;
    if (next.dx < 0 || next.dx > maxX) _velocity = Offset(-_velocity.dx, _velocity.dy);
    if (next.dy < 0 || next.dy > maxY) _velocity = Offset(_velocity.dx, -_velocity.dy);
    next = Offset(next.dx.clamp(0.0, maxX), next.dy.clamp(0.0, maxY));
    // Redraw once it has moved a pixel: cheap on a TV, and smooth enough at this speed.
    if ((next - _position).distance < 1) {
      _position = next;
      return;
    }
    setState(() => _position = next);
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        Positioned(
          left: _position.dx.roundToDouble(),
          top: _position.dy.roundToDouble(),
          child: Opacity(
            opacity: _placed ? 1 : 0,
            child: KeyedSubtree(key: _childKey, child: widget.child),
          ),
        ),
      ],
    );
  }
}

const _dimText = Color(0xB3FFFFFF);

class _CoverContent extends StatelessWidget {
  const _CoverContent({required this.track, required this.music});

  final MediaItem track;
  final MusicPlaybackService music;

  @override
  Widget build(BuildContext context) {
    const side = 280.0;
    final client = context.tryGetMediaClientWithFallback(serverIdOrNull(track.serverId));
    final subtitle = _subtitleOf(track);
    return SizedBox(
      width: side,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(16),
            child: OptimizedMediaImage(
              client: client,
              imagePath: track.thumbPath,
              imageType: ImageType.square,
              width: side,
              height: side,
              fallbackIcon: Symbols.music_note_rounded,
            ),
          ),
          const SizedBox(height: 16),
          Text(
            track.title ?? '',
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: Colors.white, fontSize: 22, fontWeight: FontWeight.w600),
          ),
          if (subtitle.isNotEmpty)
            Text(subtitle, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: _dimText, fontSize: 16)),
          const SizedBox(height: 12),
          StreamBuilder<Duration>(
            stream: music.positionStream,
            initialData: music.position,
            builder: (context, snapshot) {
              final total = music.duration?.inMilliseconds ?? 0;
              final done = snapshot.data?.inMilliseconds ?? 0;
              return ClipRRect(
                borderRadius: BorderRadius.circular(2),
                child: LinearProgressIndicator(
                  value: total > 0 ? (done / total).clamp(0.0, 1.0) : 0,
                  minHeight: 3,
                  backgroundColor: Colors.white12,
                  valueColor: AlwaysStoppedAnimation(Theme.of(context).colorScheme.primary),
                ),
              );
            },
          ),
        ],
      ),
    );
  }
}

class _LogoContent extends StatelessWidget {
  const _LogoContent();

  @override
  Widget build(BuildContext context) {
    final glow = Theme.of(context).colorScheme.primary;
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(48),
        boxShadow: [BoxShadow(color: glow.withValues(alpha: 0.45), blurRadius: 60, spreadRadius: 4)],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(48),
        child: Image.asset('assets/plezy.png', width: 220, height: 220),
      ),
    );
  }
}

class _ClockContent extends StatefulWidget {
  const _ClockContent({required this.track});

  final MediaItem? track;

  @override
  State<_ClockContent> createState() => _ClockContentState();
}

class _ClockContentState extends State<_ClockContent> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    // Waits for the next full minute, then ticks every minute.
    _timer = Timer(Duration(seconds: 60 - DateTime.now().second), () {
      if (!mounted) return;
      setState(() {});
      _timer = Timer.periodic(const Duration(minutes: 1), (_) {
        if (mounted) setState(() {});
      });
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // The locale the app's date formats were loaded for (see main.dart).
    final locale = LocaleSettings.currentLocale.intlLocaleName;
    final now = DateTime.now();
    final track = widget.track;
    final playing = track == null
        ? ''
        : [track.title ?? '', _subtitleOf(track)].where((s) => s.isNotEmpty).join(' · ');
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          DateFormat.Hm(locale).format(now),
          style: const TextStyle(color: Colors.white, fontSize: 112, fontWeight: FontWeight.w300, height: 1),
        ),
        const SizedBox(height: 8),
        Text(DateFormat.MMMMEEEEd(locale).format(now), style: const TextStyle(color: _dimText, fontSize: 22)),
        if (playing.isNotEmpty) ...[
          const SizedBox(height: 20),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 460),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Symbols.music_note_rounded, color: _dimText, size: 20),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    playing,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: _dimText, fontSize: 18),
                  ),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}
