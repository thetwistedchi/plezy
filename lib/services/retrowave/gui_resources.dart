import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

import '../../widgets/mini_player/video_mini_player.dart';
import '../youtube/youtube_player_host.dart';

import '../../utils/app_logger.dart';

/// Fork (Windows): logs the app's CPU use and how many window-manager (USER) and GDI objects the
/// app holds, at start and every 5 minutes. Windows allows 10,000 USER
/// objects per process; when they run out, new windows (the player's video
/// window, a WebView) can't be created. A count that keeps growing in the log
/// shows a leak long before that.
class GuiResources {
  GuiResources._();

  static const _channel = MethodChannel('com.plezy/mpv_player');
  static Timer? _timer;
  static int _lastUser = 0;
  static int? _lastCpuMs;
  static final Stopwatch _clock = Stopwatch();

  /// Frames drawn since the last line. An idle app draws none; a steady
  /// count points at an animation that keeps running (and costs CPU).
  static int _frames = 0;

  static void start() {
    if (!Platform.isWindows || _timer != null) return;
    SchedulerBinding.instance.addTimingsCallback((timings) => _frames += timings.length);
    unawaited(logNow());
    _timer = Timer.periodic(const Duration(minutes: 5), (_) => unawaited(logNow()));
  }

  static Future<void> logNow({String reason = ''}) async {
    if (!Platform.isWindows) return;
    try {
      final counts = await _channel.invokeMapMethod<String, Object?>('guiResources');
      if (counts == null) return;
      int count(String key) => (counts[key] as num?)?.toInt() ?? 0;
      // Average CPU of the app process since the last line, as Task Manager
      // shows it (share of all cores).
      var cpu = '';
      final cpuMs = counts['cpuMs'] as num?;
      if (cpuMs != null) {
        final last = _lastCpuMs;
        final wallMs = _clock.elapsedMilliseconds;
        if (last != null && wallMs > 0) {
          final percent = (cpuMs - last) / wallMs / Platform.numberOfProcessors * 100;
          final perSecond = _frames / (wallMs / 1000);
          cpu =
              '; CPU ${percent.toStringAsFixed(1)} % over ${(wallMs / 60000).round()} min'
              ', ${perSecond.toStringAsFixed(1)} frames/s'
              '; YouTube player ${YouTubePlayerHost.instance.stateLabel}'
              '${VideoMiniPlayer.instance.active ? ' (mini player open)' : ''}';
        }
        _lastCpuMs = cpuMs.toInt();
        _frames = 0;
        _clock
          ..reset()
          ..start();
      }
      final user = count('user');
      final growth = _lastUser == 0 ? '' : ' (${user >= _lastUser ? '+' : ''}${user - _lastUser})';
      _lastUser = user;
      final line =
          'Window objects$reason: USER $user$growth, peak ${count('userPeak')}; GDI ${count('gdi')}, peak ${count('gdiPeak')}$cpu';
      if (user > 7000) {
        appLogger.w('$line. Close to the Windows limit of 10,000; restarting the app frees them.');
      } else {
        appLogger.i(line);
      }
    } catch (_) {}
  }
}
