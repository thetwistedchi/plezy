import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/services.dart';

import '../../screens/youtube/youtube_player_screen.dart';
import '../../utils/app_logger.dart';
import '../../utils/platform_detector.dart';
import 'youtube_settings.dart';

/// Fork: on Android phones and tablets a YouTube video plays on as sound
/// with the screen off or Plezy in the background (as with YouTube
/// Premium). While the player is open the WebView is kept "shown", and from
/// the first playback a media notification (and the lock screen) offers
/// play, pause, next, previous and seeking (YouTubeAudioService).
class YouTubeBackgroundAudio {
  YouTubeBackgroundAudio._();

  static final YouTubeBackgroundAudio instance = YouTubeBackgroundAudio._();

  /// A TV switched off means stop; there it doesn't apply.
  static bool get isSupported => Platform.isAndroid && !PlatformDetector.isTV();

  static const _channel = MethodChannel('com.plezy.retrowave/youtube_audio');

  bool _listening = false;
  bool _keepPlaying = false;
  bool _started = false;
  Timer? _soon;
  Timer? _poll;
  bool _syncing = false;

  // What the notification shows now.
  String? _sentVideo;
  String? _sentTitle;
  bool? _sentPlaying;
  ({bool next, bool previous})? _sentNav;
  double _sentRate = 1;
  double _sentDuration = 0;
  double _sentPosition = 0;
  DateTime _sentAt = DateTime.now();

  /// The player opened, changed or closed.
  void playerChanged() {
    if (!isSupported) return;
    _listen();
    if (_soon?.isActive ?? false) return;
    _soon = Timer(const Duration(milliseconds: 150), () => unawaited(_sync()));
  }

  void _listen() {
    if (_listening) return;
    _listening = true;
    _channel.setMethodCallHandler((call) async {
      if (call.method != 'command') return null;
      final args = call.arguments is Map ? call.arguments as Map : const {};
      final command = '${args['cmd'] ?? ''}';
      appLogger.d('YouTube background play: $command from the notification');
      switch (command) {
        case 'play':
          YouTubePlayerScreen.castPlay();
        case 'pause':
          YouTubePlayerScreen.castPause();
        case 'next':
          YouTubePlayerScreen.castNext();
        case 'previous':
          YouTubePlayerScreen.castPrevious();
        case 'seek':
          final ms = (args['pos'] as num?)?.toDouble() ?? 0;
          YouTubePlayerScreen.castSeek(ms / 1000);
        case 'stop':
          YouTubePlayerScreen.castStop();
      }
      playerChanged();
      return null;
    });
  }

  Future<Object?> _invoke(String method, [Map<String, Object?>? args]) async {
    try {
      return await _channel.invokeMethod<Object?>(method, args);
    } catch (e) {
      appLogger.d('YouTube background play: $method failed', error: e);
      return null;
    }
  }

  Future<void> _sync() async {
    if (_syncing) {
      playerChanged();
      return;
    }
    _syncing = true;
    try {
      await _syncNow();
    } finally {
      _syncing = false;
    }
  }

  Future<void> _syncNow() async {
    final s = YouTubePlayerScreen.castState();
    final wanted = s != null && YouTubeSettings.instance.backgroundPlay;
    if (wanted != _keepPlaying) {
      _keepPlaying = wanted;
      await _invoke('keepPlaying', {'on': wanted});
    }
    if (s == null || !wanted) {
      _poll?.cancel();
      _poll = null;
      if (_started) {
        _started = false;
        _sentVideo = null;
        await _invoke('stop');
      }
      return;
    }
    // Position and the like now and then (the lock screen counts on by itself).
    _poll ??= Timer.periodic(const Duration(seconds: 3), (_) => playerChanged());
    final playing = s.state == 1 || s.state == 3;
    // The notification comes with the first playback, not before.
    if (!_started && !playing) return;
    final now = DateTime.now();
    final expected =
        _sentPosition + ((_sentPlaying ?? false) ? now.difference(_sentAt).inMilliseconds / 1000 * _sentRate : 0);
    final nav = (next: s.hasNext, previous: s.hasPrevious);
    final changed =
        !_started ||
        s.videoId != _sentVideo ||
        s.title != _sentTitle ||
        playing != _sentPlaying ||
        nav != _sentNav ||
        s.rate != _sentRate ||
        (s.duration - _sentDuration).abs() > 1 ||
        (s.position - expected).abs() > 2;
    if (!changed) return;
    final args = <String, Object?>{
      'title': s.title.isNotEmpty ? s.title : 'YouTube',
      'artist': s.channel,
      'artUrl': 'https://i.ytimg.com/vi/${s.videoId}/hqdefault.jpg',
      'playing': playing,
      'positionMs': (s.position * 1000).round(),
      'durationMs': (s.duration * 1000).round(),
      'speed': s.rate,
      'hasNext': s.hasNext,
      'hasPrevious': s.hasPrevious,
    };
    if (!_started) {
      final ok = await _invoke('start', args);
      if (ok != true) return;
      _started = true;
    } else if (await _invoke('update', args) == false) {
      // The service ended (the system, or it never got going): anew.
      _started = false;
      return;
    }
    _sentVideo = s.videoId;
    _sentTitle = s.title;
    _sentPlaying = playing;
    _sentNav = nav;
    _sentRate = s.rate;
    _sentDuration = s.duration;
    _sentPosition = s.position;
    _sentAt = now;
  }
}
