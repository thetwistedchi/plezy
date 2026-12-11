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

  /// CPU milliseconds per thread id at the last line.
  static Map<int, int> _threadMs = {};

  /// The 5-minute log is off (it found the gamepad thread behind the high
  /// CPU use); call this in main.dart to turn it on again.
  static void start() {
    if (!Platform.isWindows || _timer != null) return;
    SchedulerBinding.instance.addTimingsCallback((timings) => _frames += timings.length);
    unawaited(logNow());
    _timer = Timer.periodic(const Duration(minutes: 5), (_) => unawaited(logNow()));
  }

  /// The threads that used the most CPU since the last line, as a share of
  /// one core ("io.flutter.raster 97 %").
  static Future<String> _busiestThreads(int wallMs) async {
    try {
      final list = await _channel.invokeListMethod<Object?>('threadCpu');
      if (list == null) return '';
      final now = <int, int>{};
      final names = <int, String>{};
      for (final t in list) {
        if (t is! Map) continue;
        final id = (t['id'] as num).toInt();
        now[id] = (t['ms'] as num).toInt();
        names[id] = (t['name'] as String?) ?? '';
      }
      final deltas = [
        for (final MapEntry(key: id, value: ms) in now.entries)
          if (_threadMs[id] case final before?) (id: id, ms: ms - before),
      ]..sort((a, b) => b.ms.compareTo(a.ms));
      _threadMs = now;
      if (wallMs <= 0 || deltas.isEmpty) return '';
      final top = [
        for (final d in deltas.take(3))
          if (d.ms > 0)
            '${names[d.id]!.isEmpty ? 'thread' : names[d.id]}#${d.id} ${(d.ms / wallMs * 100).round()} %',
      ];
      return top.isEmpty ? '' : '; busiest threads (share of one core): ${top.join(', ')}';
    } catch (_) {
      return '';
    }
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
        var percent = 0.0;
        if (last != null && wallMs > 0) {
          percent = (cpuMs - last) / wallMs / Platform.numberOfProcessors * 100;
          final perSecond = _frames / (wallMs / 1000);
          cpu =
              '; CPU ${percent.toStringAsFixed(1)} % over ${(wallMs / 60000).round()} min'
              ', ${perSecond.toStringAsFixed(1)} frames/s'
              '; YouTube player ${YouTubePlayerHost.instance.stateLabel}'
              '${VideoMiniPlayer.instance.active ? ' (mini player open)' : ''}';
        }
        _lastCpuMs = cpuMs.toInt();
        _frames = 0;
        // Always read (the first read is the baseline); named only when the
        // app used noticeable CPU.
        final threads = await _busiestThreads(wallMs);
        if (percent >= 2) cpu += threads;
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
