import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/services.dart';

import '../utils/app_logger.dart';
import '../utils/platform_detector.dart';

/// Fork: what the floating window shows and which buttons it offers.
typedef FloatingVideoState = ({
  String title,
  int width,
  int height,
  bool playing,
  bool hasPrevious,
  bool hasNext,

  /// Names of the buttons `play`, `pause`, `previous` and `next`.
  Map<String, String> labels,
});

/// Fork: a player whose video can be in the floating window.
abstract class FloatingVideoClient {
  /// The native player behind it (FloatingVideoSource in Kotlin).
  String get floatingKind;
  FloatingVideoState get floatingState;

  /// Back to full size, from the window's own button. The player shows its
  /// page again and then takes the video back with [FloatingVideo.close].
  void floatingExpand();

  /// Closed with the window's cross; the video is back in the player.
  void floatingClosed();

  /// `play`, `pause`, `previous` or `next`.
  void floatingCommand(String command);
}

/// Fork: on Android phones and tablets the playing video goes on in Android's
/// small floating window: over Plezy's pages while browsing, and over other
/// apps once Plezy is left. One video at a time.
///
/// The window is a screen of its own (FloatingVideoActivity); the player page
/// stays where it is, out of sight, and keeps steering the video.
class FloatingVideo {
  FloatingVideo._() {
    _channel.setMethodCallHandler(_onCall);
  }

  static final instance = FloatingVideo._();

  static const _channel = MethodChannel('com.plezy.retrowave/floating_video');

  /// Not on TVs: there the remote couldn't reach the window. Whether Android
  /// allows it for the app only shows when [open] is tried.
  static bool get isSupported => Platform.isAndroid && PlatformDetector.supportsPictureInPicture();

  bool _broken = false;
  FloatingVideoClient? _client;
  ({FloatingVideoState state, String labels})? _sent;

  /// Whether [client]'s video is in the window (or on its way there or back).
  bool holds(FloatingVideoClient? client) => client != null && identical(_client, client);

  Future<Object?> _onCall(MethodCall call) async {
    final client = _client;
    if (call.method != 'event' || client == null) return null;
    final event = '${call.arguments}';
    appLogger.d('Floating video: $event');
    switch (event) {
      case 'failed':
        // Allowed, but the system didn't make it small: not tried again.
        _broken = true;
        client.floatingExpand();
      case 'expand':
        client.floatingExpand();
      case 'closed':
        _client = null;
        client.floatingClosed();
      default:
        client.floatingCommand(event);
    }
    return null;
  }

  Map<String, Object?> _args(FloatingVideoClient client) {
    final s = client.floatingState;
    _sent = (state: s, labels: s.labels.values.join('|'));
    return {
      'kind': client.floatingKind,
      'title': s.title,
      'width': s.width,
      'height': s.height,
      'playing': s.playing,
      'hasPrevious': s.hasPrevious,
      'hasNext': s.hasNext,
      'labels': s.labels,
    };
  }

  /// Moves [client]'s video into a full-size window that looks like the
  /// player. True once it is there: the player's page then gets out of the
  /// way and calls [shrink]. False when Android doesn't have or allow it;
  /// nothing changed then.
  Future<bool> open(FloatingVideoClient client) async {
    if (!isSupported || _broken || _client != null) return false;
    _client = client;
    var ok = false;
    try {
      ok = await _channel.invokeMethod<bool>('open', _args(client)) ?? false;
    } catch (e) {
      appLogger.w('Floating video: not opened', error: e);
    }
    appLogger.d('Floating video: ${ok ? 'opened' : 'not possible'}');
    if (!identical(_client, client)) return false;
    if (!ok) _client = null;
    return ok;
  }

  /// The page beneath is in place: the window becomes small.
  Future<void> shrink() => _invoke('shrink');

  /// The title, play and pause or the queue changed.
  void update(FloatingVideoClient client) {
    if (!holds(client)) return;
    final now = client.floatingState;
    final sent = _sent;
    if (sent != null &&
        sent.state.title == now.title &&
        sent.state.width == now.width &&
        sent.state.height == now.height &&
        sent.state.playing == now.playing &&
        sent.state.hasPrevious == now.hasPrevious &&
        sent.state.hasNext == now.hasNext &&
        sent.labels == now.labels.values.join('|')) {
      return;
    }
    unawaited(_invoke('update', _args(client)));
  }

  /// [client] takes its video back; the window goes.
  Future<void> close(FloatingVideoClient client) async {
    if (!holds(client)) return;
    await _invoke('close');
    if (holds(client)) _client = null;
  }

  Future<void> _invoke(String method, [Map<String, Object?>? args]) async {
    try {
      await _channel.invokeMethod<void>(method, args);
    } catch (e) {
      appLogger.d('Floating video: $method failed', error: e);
    }
  }
}
