import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;

import 'package:flutter/services.dart';

import '../../utils/app_logger.dart';
import 'youtube_webview.dart';

/// The YouTube player's WebView2, hosted natively (windows/runner/youtube).
///
/// It is a child window of the Flutter view, composited beneath the Flutter
/// UI like the mpv video, so the retrowave controls draw on top without any
/// frame capture. One instance is reused for every video; it is hidden and
/// suspended while no player is open.
class YouTubePlayerHost {
  YouTubePlayerHost._() {
    _events.receiveBroadcastStream().listen(_onEvent, onError: (Object e) => appLogger.d('YouTube web event: $e'));
  }

  static final YouTubePlayerHost instance = YouTubePlayerHost._();

  static const MethodChannel _channel = MethodChannel('com.plezy.retrowave/youtube_web');
  static const EventChannel _events = EventChannel('com.plezy.retrowave/youtube_web/events');

  final StreamController<dynamic> _messages = StreamController<dynamic>.broadcast();
  Future<void>? _ready;

  /// Fork: for the resource log: 'none', 'suspended' or 'active'.
  String get stateLabel => _ready == null ? 'none' : (_suspended ? 'suspended' : 'active');
  Future<void> _queue = Future<void>.value();
  bool _suspended = false;

  /// The last rect the player asked for; applied again to a new WebView.
  Map<String, int>? _rect;

  /// Messages from the page, already decoded from JSON. A crashed browser
  /// process arrives as `{'t': 'processFailed'}`.
  Stream<dynamic> get messages => _messages.stream;

  void _onEvent(dynamic event) {
    if (event is! Map) return;
    switch (event['type']) {
      case 'message':
        try {
          final message = jsonDecode(event['data'] as String? ?? 'null');
          if (message is Map && message['t'] == 'ready' && _warming) {
            _warming = false;
            _warm = true;
            appLogger.d('YouTube player warmed up');
            // Fork: ready, then asleep until a video opens; gone after
            // [idleDispose] without one.
            unawaited(
              _serial(() async {
                if (!_warm || _suspended || _ready == null) return;
                try {
                  await _channel.invokeMethod<void>('suspend');
                  _suspended = true;
                } catch (_) {}
              }),
            );
            _idleTimer?.cancel();
            _idleTimer = Timer(idleDispose, () {
              _idleTimer = null;
              unawaited(_disposeIdle());
            });
            return;
          }
          // A page loaded for a video is warm too once its player is ready.
          if (message is Map && message['t'] == 'ready' && Platform.isAndroid && !_watchPage) _warm = true;
          _messages.add(message);
        } catch (_) {}
      case 'processFailed':
        appLogger.w('YouTube WebView process failed (kind ${event['data']})');
        _warm = false;
        _warming = false;
        _messages.add({'t': 'processFailed', 'kind': event['data']});
    }
  }

  // Fork: Android keeps the player page loaded with an empty player, so a
  // video starts by switching it (loadVideoById) instead of loading the
  // page, YouTube's player script and the embed again each time.
  bool _warm = false;
  bool _warming = false;

  /// Fork: YouTube's watch page is open (fallback), not the player page;
  /// it is never kept warm.
  bool _watchPage = false;

  /// Loads the empty player page ahead of the first video (Android).
  Future<void> prewarm() {
    if (!Platform.isAndroid) return Future<void>.value();
    return _serial(() async {
      if (_warm || _warming) return;
      try {
        await ensureReady();
        _warming = true;
        _watchPage = false;
        await _channel.invokeMethod<void>('setVisible', {'visible': false});
        await _channel.invokeMethod<void>('loadUrl', {'url': YouTubeWebView.playerUrl('').toString()});
      } catch (e) {
        _warming = false;
        appLogger.d('YouTube player warm-up: $e');
      }
    });
  }

  /// Runs [op] after the previous host operation, so closing one player and
  /// opening the next can't interleave.
  Future<T> _serial<T>(Future<T> Function() op) {
    final result = _queue.then((_) => op());
    _queue = result.then((_) {}, onError: (_) {});
    return result;
  }

  Future<void> ensureReady() {
    final ready = _ready ??= _init();
    return ready.catchError((Object e) {
      _ready = null;
      throw e;
    });
  }

  Future<void> _init() async {
    final folder = await YouTubeWebView.ensureReady();
    await _channel.invokeMethod<bool>('initialize', {
      'userDataFolder': YouTubeWebView.profilePath,
      'arguments': YouTubeWebView.browserArguments,
      'hostName': YouTubeWebView.host,
      'hostFolder': folder,
      'script': YouTubeWebView.frameScript,
    });
    final rect = _rect;
    if (rect != null) await _channel.invokeMethod<void>('setRect', rect);
  }

  /// Shows the WebView and loads [url]. Fork: with a warm page (Android)
  /// the video is switched in place, unless [reload] asks for a fresh page.
  Future<void> open(Uri url, {bool reload = false}) => _serial(() async {
    _idleTimer?.cancel();
    _idleTimer = null;
    final watch = url.host != YouTubeWebView.host;
    if (_warm && !reload && !watch && _ready != null) {
      final id = url.queryParameters['v'] ?? '';
      final start = double.tryParse(url.queryParameters['t'] ?? '') ?? 0;
      if (_suspended) {
        await _channel.invokeMethod<void>('resume');
        _suspended = false;
      }
      await setVisible(true);
      await _channel.invokeMethod<void>('postWebMessage', {
        'json': jsonEncode({'cmd': 'load', 'id': id, 't': start}),
      });
      // The page reports ready only once; the player screen waits for it.
      Timer.run(() => _messages.add({'t': 'ready'}));
      return;
    }
    _warm = false;
    _warming = false;
    _watchPage = watch;
    await ensureReady();
    if (_suspended) {
      await _channel.invokeMethod<void>('resume');
      _suspended = false;
    }
    await setVisible(true);
    await _channel.invokeMethod<void>('loadUrl', {'url': url.toString()});
  });

  Future<void> post(String json) async {
    if (_ready == null || _suspended) return;
    try {
      await _channel.invokeMethod<void>('postWebMessage', {'json': json});
    } catch (_) {}
  }

  /// Whether the page still runs scripts, within [timeout].
  Future<bool> ping({Duration timeout = const Duration(seconds: 3)}) async {
    if (_ready == null || _suspended) return false;
    try {
      await _channel.invokeMethod<String>('executeScript', {'script': '1'}).timeout(timeout);
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Places the WebView, in physical pixels of the Flutter view.
  Future<void> setRect({required int left, required int top, required int right, required int bottom}) async {
    final rect = {'left': left, 'top': top, 'right': right, 'bottom': bottom};
    _rect = rect;
    if (_ready == null) return;
    try {
      await _channel.invokeMethod<void>('setRect', rect);
    } catch (_) {}
  }

  Future<void> setVisible(bool visible) async {
    if (_ready == null) return;
    try {
      await _channel.invokeMethod<void>('setVisible', {'visible': visible});
    } catch (_) {}
  }

  /// Throws the WebView away and starts a fresh one (with a new browser
  /// process) on the next [open]. Used after sleep or a crashed process.
  Future<void> reset() => _serial(() async {
    if (_ready == null) return;
    try {
      await _channel.invokeMethod<void>('dispose');
    } catch (e) {
      appLogger.d('YouTube player reset: $e');
    }
    _ready = null;
    _suspended = false;
    _warm = false;
    _warming = false;
    // Let the old browser process exit, so the new WebView doesn't join it.
    await Future<void>.delayed(const Duration(milliseconds: 1500));
  });

  /// Stops playback, hides the WebView and suspends it until the next [open].
  Future<void> release() => _serial(() async {
    if (_ready == null) return;
    await _setBoost(false);
    // Fork: Android pauses and keeps the warm page for the next video.
    if (_warm) {
      try {
        await _channel.invokeMethod<void>('postWebMessage', {
          'json': jsonEncode({'cmd': 'pause'}),
        });
        await _channel.invokeMethod<void>('setVisible', {'visible': false});
        // Animations and the like stop while no video is open.
        await _channel.invokeMethod<void>('suspend');
        _suspended = true;
      } catch (_) {}
      _idleTimer?.cancel();
      _idleTimer = Timer(idleDispose, () {
        _idleTimer = null;
        unawaited(_disposeIdle());
      });
      return;
    }
    try {
      await ensureReady();
      await _channel.invokeMethod<void>('setVisible', {'visible': false});
      await _channel.invokeMethod<void>('loadUrl', {'url': 'about:blank'});
      await _channel.invokeMethod<void>('suspend');
      _suspended = true;
      appLogger.d('YouTube player suspended');
    } catch (e) {
      appLogger.d('YouTube player release: $e');
    }
    // A suspended WebView still holds its browser processes (100-200 MB).
    // Unused for [idleDispose], it goes completely; the next [open] builds a
    // new one, which takes a second or two longer.
    _idleTimer?.cancel();
    _idleTimer = Timer(idleDispose, () {
      _idleTimer = null;
      unawaited(_disposeIdle());
    });
  });

  /// Fork: "Smooth playback while gaming" (Windows): while a video plays,
  /// the player's GPU and renderer processes get a higher CPU and GPU
  /// priority, so a full-screen game in front doesn't make it stutter.
  Future<void> setPlaybackBoost(bool on) => _serial(() => _setBoost(on));

  Future<void> _setBoost(bool on) async {
    if (!Platform.isWindows || _ready == null) return;
    try {
      await _channel.invokeMethod<void>('setBoost', {'on': on});
    } catch (e) {
      appLogger.d('YouTube player boost: $e');
    }
  }

  static const idleDispose = Duration(minutes: 10);
  Timer? _idleTimer;

  Future<void> _disposeIdle() => _serial(() async {
    if (_ready == null || !(_suspended || _warm)) return;
    _warm = false;
    _warming = false;
    try {
      await _channel.invokeMethod<void>('dispose');
    } catch (e) {
      appLogger.d('YouTube player idle dispose: $e');
    }
    _ready = null;
    _suspended = false;
    appLogger.d('YouTube player: released after ${idleDispose.inMinutes} idle minutes');
  });
}
