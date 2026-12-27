import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:window_manager/window_manager.dart';

import '../../../navigation/profile_navigation_scope.dart';
import '../../../screens/video_player_screen.dart';
import '../../../screens/youtube/youtube_player_screen.dart';
import '../../../screens/youtube/youtube_strings.dart';
import '../../../utils/app_logger.dart';
import '../../../utils/device_identity.dart';
import '../youtube_service.dart';
import '../youtube_settings.dart';
import '../youtube_tv_account.dart';
import '../youtube_webview.dart';
import 'companion_handoff.dart';
import 'dial_server.dart';
import 'lounge_session.dart';

/// Fork: the open YouTube player as the phones (and the notification of
/// the background play) see it.
class YouTubeCastPlayerState {
  const YouTubeCastPlayerState({
    required this.videoId,
    required this.title,
    required this.channel,
    required this.position,
    required this.duration,
    required this.buffered,
    required this.state,
    required this.volume,
    required this.muted,
    required this.rate,
    required this.index,
    required this.queueIds,
  });

  final String videoId;
  final String title;
  final String channel;
  final double position;
  final double duration;
  final double buffered;

  /// The player's state: -1 unstarted, 0 ended, 1 playing, 2 paused,
  /// 3 buffering, 5 cued.
  final int state;

  /// 0 to 150 (above 100 the boost).
  final int volume;
  final bool muted;
  final double rate;
  final int index;
  final List<String> queueIds;

  bool get hasPrevious => index > 0;
  bool get hasNext => index < queueIds.length - 1;
}

/// Fork: a phone (or browser) connected to the cast screen.
class CastRemote {
  const CastRemote({required this.id, required this.name, this.user, this.identity});

  final String id;
  final String name;

  /// The account name the phone shows, when it sends one.
  final String? user;

  /// Whether the phone's account is the screen's (YouTube's
  /// "receiverIdentityMatchStatus": MATCHES_RECEIVER or not).
  final String? identity;

  String get label => user != null && user!.isNotEmpty && user != name ? '$name ($user)' : name;

  static CastRemote? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = '${raw['id'] ?? ''}';
    if (id.isEmpty) return null;
    final name = '${raw['name'] ?? raw['clientName'] ?? ''}'.trim();
    final user = raw['user'] == null ? null : '${raw['user']}'.trim();
    final identity = raw['receiverIdentityMatchStatus']?.toString();
    return CastRemote(id: id, name: name.isEmpty ? 'YouTube' : name, user: user, identity: identity);
  }
}

enum CastStatus { off, connecting, ready, failed }

/// The TV sign-in as the cast screen's account.
class _Account implements LoungeAccount {
  const _Account();

  @override
  Future<String?> accessToken() async {
    final account = YouTubeTvAccount.instance;
    await account.load();
    if (!account.isSignedIn) return null;
    return account.accessToken();
  }

  @override
  Future<String?> obfuscatedGaiaId() => YouTubeTvAccount.instance.obfuscatedGaiaId();
}

class _Identity implements LoungeIdentity {
  _Identity(this.deviceId);

  @override
  final String deviceId;

  @override
  String? get screenId {
    final id = YouTubeSettings.instance.castScreenId;
    return id == null || id.isEmpty ? null : id;
  }

  @override
  String? get screenIdSecret {
    final secret = YouTubeSettings.instance.castScreenSecret;
    return secret == null || secret.isEmpty ? null : secret;
  }

  @override
  Future<void> setScreen(String id, String? secret) => YouTubeSettings.instance.setCastScreen(id, secret ?? '');
}

/// Fork: Plezy as a screen for the YouTube apps, like YouTube on a smart TV:
/// a phone casts videos here and controls them, and sees what plays here
/// (with its comments and description on the phone). Phones on the same
/// network find the screen by themselves (DIAL); others link once with the
/// TV code. Off unless switched on (YouTube settings > Cast).
///
/// Runs while the app is in front; on Android it stops a minute after the
/// app went to the background (it could not show anything from there) and
/// starts again when it is back.
class YouTubeCast extends ChangeNotifier with WidgetsBindingObserver {
  YouTubeCast._();

  static final YouTubeCast instance = YouTubeCast._();

  /// Where the in-app YouTube player exists.
  static bool get isSupported => YouTubeWebView.hasPlayer;

  static const _input = MethodChannel('com.plezy.retrowave/input');
  static final _videoId = RegExp(r'^[A-Za-z0-9_-]{11}$');

  final _settings = YouTubeSettings.instance;
  LoungeSession? _session;
  DialServer? _dial;
  final _handoff = CompanionHandoff(call: YouTubeTvAccount.instance.innertubeRaw);
  bool _initialized = false;
  Timer? _backgroundStop;
  bool _stoppedForBackground = false;
  String _defaultName = 'Plezy';
  String _deviceName = '';

  List<CastRemote> _remotes = const [];

  /// Phones connected right now.
  List<CastRemote> get remotes => _remotes;

  CastStatus get status {
    final session = _session;
    if (session == null) return CastStatus.off;
    return switch (session.state.value) {
      LoungeState.online => CastStatus.ready,
      LoungeState.failed => CastStatus.failed,
      LoungeState.connecting => CastStatus.connecting,
      LoungeState.stopped => CastStatus.off,
    };
  }

  /// Whether the screen runs as the signed-in YouTube account.
  bool get withAccount => _session?.withAccount ?? false;

  /// Whether phones on the network can find the screen by themselves.
  bool get discoverable => _dial?.isListening ?? false;

  bool get stoppedForBackground => _stoppedForBackground;

  /// The name shown in the YouTube apps.
  String get screenName {
    final custom = _settings.castName;
    return custom.isNotEmpty ? custom : _defaultName;
  }

  String get defaultName => _defaultName;

  /// Starts the screen at app start when it is switched on.
  Future<void> init() async {
    if (!isSupported || _initialized) return;
    _initialized = true;
    WidgetsBinding.instance.addObserver(this);
    try {
      final identity = await DeviceIdentityService.resolve();
      _deviceName = (identity.deviceName ?? identity.deviceModel ?? '').trim();
      if (_deviceName.isNotEmpty) _defaultName = 'Plezy ($_deviceName)';
    } catch (_) {}
    await _settings.load();
    if (_settings.castEnabled) await start();
  }

  Future<void> setEnabled(bool on) async {
    await _settings.setCastEnabled(on);
    if (on) {
      await start();
    } else {
      await stop();
    }
    notifyListeners();
  }

  Future<void> rename(String name) async {
    await _settings.setCastName(name.trim() == _defaultName ? '' : name);
    final session = _session;
    if (session != null) {
      session.screenName = screenName;
      session.restart();
    }
    _dial?.friendlyName = screenName;
    notifyListeners();
  }

  /// A new screen id: every linked phone has to link again.
  Future<void> unlinkAll() async {
    await _settings.setCastScreen('', '');
    _session?.forgetToken();
    _session?.restart();
    _remotes = const [];
    notifyListeners();
  }

  /// The code for "Link with TV code" in the YouTube app (null while the
  /// screen isn't connected).
  Future<String?> pairingCode() async {
    final session = _session;
    if (session == null || session.state.value != LoungeState.online) return null;
    try {
      return await session.pairingCode();
    } catch (e) {
      appLogger.w('YouTube cast: pairing code failed', error: e);
      return null;
    }
  }

  // Starts and stops run one after the other (a quick on, off, on).
  Future<void> _ops = Future<void>.value();

  Future<void> _serial(Future<void> Function() op) => _ops = _ops.then((_) => op()).catchError((Object e, StackTrace st) {
    appLogger.w('YouTube cast: start or stop failed', error: e, stackTrace: st);
  });

  Future<void> start() => _serial(_start);

  Future<void> stop() => _serial(_stop);

  Future<void> _start() async {
    if (!isSupported || _session != null) return;
    try {
      final identity = _Identity(await _settings.castId(dial: false));
      final dialId = await _settings.castId(dial: true);
      final session = LoungeSession(
        identity: identity,
        screenName: screenName,
        deviceInfo: _deviceInfo(),
        // The phone's d-pad only where it can be passed on (Android keys).
        capabilities: Platform.isAndroid ? 'dsp,dpa,ntb' : 'dsp,ntb',
        onMessages: _onMessages,
        onOnline: _onOnline,
        account: const _Account(),
      );
      session.state.addListener(_onSessionState);
      _session = session;
      session.start();
      final dial = DialServer(
        uuid: dialId,
        friendlyName: screenName,
        onLaunch: _onDialLaunch,
        isRunning: () => _session?.state.value == LoungeState.online,
        // As smart TVs: phones on the network know the screen without a
        // launch, and match it to the account's offer by its device id.
        screenData: () {
          final session = _session;
          if (session == null) return null;
          return {
            'brand': 'Plezy',
            'model': _deviceName.isEmpty ? 'Plezy Retrowave' : _deviceName,
            'screenId': session.screenId ?? '',
            'theme': 'cl',
            'deviceId': session.identity.deviceId,
            'loungeToken': session.loungeToken ?? '',
            'loungeTokenRefreshIntervalMs': '1500000',
          };
        },
      );
      _dial = dial;
      await dial.start();
      _poll?.cancel();
      _poll = Timer.periodic(const Duration(seconds: 1), (_) => _report());
      notifyListeners();
    } catch (e, st) {
      appLogger.w('YouTube cast: start failed', error: e, stackTrace: st);
    }
  }

  Future<void> _stop() async {
    unawaited(_handoff.withdraw());
    _backgroundStop?.cancel();
    _poll?.cancel();
    _poll = null;
    final session = _session;
    final dial = _dial;
    _session = null;
    _dial = null;
    session?.state.removeListener(_onSessionState);
    _remotes = const [];
    _resetReport();
    await Future.wait([if (session != null) session.stop(), if (dial != null) dial.stop()]);
    notifyListeners();
  }

  Map<String, Object?> _deviceInfo() => {
    'brand': 'Plezy',
    'model': _deviceName.isEmpty ? 'Plezy Retrowave' : _deviceName,
    'year': 0,
    'os': Platform.isAndroid ? 'Android' : (Platform.isWindows ? 'Windows' : Platform.operatingSystem),
    'osVersion': '',
    'chipset': '',
    'clientName': 'TVHTML5',
    // The network discovery gives the screen's details (as smart TVs do).
    'dialAdditionalDataSupportLevel': 'supported',
    'mdxDialServerType': 'MDX_DIAL_SERVER_TYPE_UNKNOWN',
  };

  void _onSessionState() => notifyListeners();

  Future<bool> _onDialLaunch(String code) async {
    // A phone found the screen while it is still connecting: wait a moment.
    for (var i = 0; i < 20 && _session?.state.value != LoungeState.online; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
    final session = _session;
    if (session == null || session.state.value != LoungeState.online) return false;
    try {
      return await session.registerPairingCode(code);
    } catch (e) {
      appLogger.w('YouTube cast: linking a phone on the network failed', error: e);
      return false;
    }
  }

  // ---- App in front or not (Android) ----

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!Platform.isAndroid) return;
    switch (state) {
      case AppLifecycleState.paused:
      case AppLifecycleState.hidden:
        if (_session == null || (_backgroundStop?.isActive ?? false)) return;
        _armBackgroundStop();
      case AppLifecycleState.resumed:
        _backgroundStop?.cancel();
        if (_stoppedForBackground) {
          _stoppedForBackground = false;
          if (_settings.castEnabled) unawaited(start());
        }
      case AppLifecycleState.inactive:
      case AppLifecycleState.detached:
        break;
    }
  }

  void _armBackgroundStop() {
    _backgroundStop = Timer(const Duration(minutes: 1), () {
      if (_session == null) return;
      // A video playing on (audio with the screen off) stays controllable.
      if (YouTubePlayerScreen.castState() != null) {
        _armBackgroundStop();
        return;
      }
      appLogger.i('YouTube cast: paused while the app is in the background');
      _stoppedForBackground = true;
      unawaited(stop());
    });
  }

  static bool get _inFront {
    final state = WidgetsBinding.instance.lifecycleState;
    return state == null || state == AppLifecycleState.resumed || state == AppLifecycleState.inactive;
  }

  // ---- Messages from the phones ----

  /// The phone's queue: its id and videos, while the player plays it.
  String? _listId;
  List<String> _castIds = const [];

  /// Placeholders for videos the phone named, filled in with titles.
  final Map<String, YouTubeVideo> _videos = {};

  bool _screenLogged = false;

  void _onOnline() {
    _screenLogged = false;
    notifyListeners();
    // A new session: everything is told again.
    _resetReport();
    _report();
  }

  void _onMessages(List<LoungeMessage> messages) {
    for (final m in messages) {
      try {
        _onMessage(m);
      } catch (e, st) {
        appLogger.w('YouTube cast: ${m.name} failed', error: e, stackTrace: st);
      }
    }
  }

  void _onMessage(LoungeMessage m) {
    switch (m.name) {
      case 'loungeStatus':
        _onLoungeStatus(m);
      case 'remoteConnected':
        final remote = CastRemote.fromJson(m.payload);
        if (remote != null) _setRemotes([..._remotes.where((r) => r.id != remote.id), remote]);
      case 'remoteDisconnected':
        final id = m.text('id');
        _setRemotes([..._remotes.where((r) => r.id != id)]);
      case 'getNowPlaying':
        _send([_nowPlaying(YouTubePlayerScreen.castState())]);
      case 'getVolume':
        _send([_volumeMessage(YouTubePlayerScreen.castState())]);
      case 'setPlaylist':
        unawaited(_setPlaylist(m));
      case 'updatePlaylist':
        _updatePlaylist(m);
      case 'play':
        YouTubePlayerScreen.castPlay();
      case 'pause':
        YouTubePlayerScreen.castPause();
      case 'seekTo':
        final t = double.tryParse(m.text('newTime'));
        if (t != null && t.isFinite) YouTubePlayerScreen.castSeek(max(0.0, t));
      case 'setVolume':
        _setVolume(m);
      case 'next':
        YouTubePlayerScreen.castNext();
      case 'previous':
        YouTubePlayerScreen.castPrevious();
      case 'stopVideo':
        YouTubePlayerScreen.castStop();
      case 'setPlaybackSpeed':
        final rate = double.tryParse(m.text('playbackSpeed'));
        if (rate != null && rate >= 0.25 && rate <= 4) YouTubePlayerScreen.castRate(rate);
      case 'setAutoplayMode':
        // Not offered: the phone is told so.
        _send([const LoungeOutgoing('onAutoplayModeChanged', {'autoplayMode': 'UNSUPPORTED'})]);
      case 'dpadCommand':
        unawaited(_dpad(m.text('key')));
      case 'getDiscoveryDeviceId':
        // Lets the phones match this screen to the one found on the network
        // (the device id in its network details).
        final session = _session;
        if (session != null) {
          final id = session.identity.deviceId;
          _send([
            LoungeOutgoing('setDiscoveryDeviceId', {'discoveryDeviceId': id, 'loungeDeviceId': id}),
          ]);
        }
      case 'getSubtitlesTrack' || 'setSubtitlesTrack':
        // Subtitles aren't switched from the phone: it is told there are none.
        final id = YouTubePlayerScreen.castState()?.videoId;
        if (id != null) _send([LoungeOutgoing('onSubtitlesTrackChanged', {'videoId': id})]);
      case 'getPartyGamesMode':
        _send([const LoungeOutgoing('onPartyGamesModeChanged', {'isActive': 'false'})]);
      case 'onUserActivity' || 'playlistModified' || 'onAdStateChange' || 'skipAd' || 'onSetDiscoveryDeviceId':
        break;
      default:
        appLogger.d('YouTube cast: not handled: ${m.name}');
    }
    _reportSoon();
  }

  void _onLoungeStatus(LoungeMessage m) {
    final remotes = <CastRemote>[];
    try {
      final raw = m.payload['devices'];
      final devices = raw is String ? jsonDecode(raw) : raw;
      if (devices is List) {
        for (final d in devices) {
          if (d is Map && d['type'] == 'LOUNGE_SCREEN' && !_screenLogged) {
            // What YouTube knows of this screen (field names only).
            _screenLogged = true;
            appLogger.d('YouTube cast: screen in the lounge with ${d.keys.join(', ')}');
          }
          if (d is Map && d['type'] == 'REMOTE_CONTROL') {
            final remote = CastRemote.fromJson(d);
            if (remote != null) remotes.add(remote);
          }
        }
      }
    } catch (e) {
      appLogger.d('YouTube cast: unreadable device list', error: e);
      return;
    }
    _setRemotes(remotes);
    _send([_hasPreviousNext(YouTubePlayerScreen.castState()), _autoplay]);
  }

  void _setRemotes(List<CastRemote> remotes) {
    final before = {for (final r in _remotes) r.id};
    final after = {for (final r in remotes) r.id};
    final joined = [for (final r in remotes) if (!before.contains(r.id)) r];
    final left = [for (final r in _remotes) if (!after.contains(r.id)) r];
    _remotes = List.unmodifiable(remotes);
    for (final r in joined) {
      appLogger.i('YouTube cast: ${r.label} connected (account ${r.identity ?? 'unknown'})');
      _notice(YtStrings.castConnected(r.name));
    }
    for (final r in left) {
      appLogger.i('YouTube cast: ${r.label} disconnected');
    }
    if (joined.isNotEmpty) {
      // A phone that just joined learns everything at once.
      final state = YouTubePlayerScreen.castState();
      _send([_hasPreviousNext(state), _nowPlaying(state), _volumeMessage(state), _autoplay]);
    }
    if (joined.isNotEmpty || left.isNotEmpty) notifyListeners();
  }

  void _notice(String text) {
    if (YouTubePlayerScreen.castNotice(text)) return;
    final messenger = profileNavigationRegistry.mainScaffoldMessenger;
    messenger?.showSnackBar(SnackBar(content: Text(text), duration: const Duration(seconds: 3)));
  }

  List<String> _ids(String csv) => [
    for (final id in csv.split(','))
      if (_videoId.hasMatch(id.trim())) id.trim(),
  ].take(500).toList();

  YouTubeVideo _video(String id) {
    if (_videos.length > 2000) _videos.clear();
    return _videos[id] ??= YouTubeVideo(
      id: id,
      title: '',
      channelId: '',
      channelTitle: '',
      thumbnailUrl: 'https://i.ytimg.com/vi/$id/hqdefault.jpg',
      publishedAt: DateTime.now(),
      viewCount: 0,
      isShort: false,
    );
  }

  Future<void> _setPlaylist(LoungeMessage m) async {
    final videoId = m.text('videoId').trim();
    var ids = _ids(m.text('videoIds'));
    if (ids.isEmpty && _videoId.hasMatch(videoId)) ids = [videoId];
    if (ids.isEmpty) return;
    var index = int.tryParse(m.text('currentIndex')) ?? -1;
    if (index < 0 || index >= ids.length || (videoId.isNotEmpty && ids[index] != videoId)) {
      final found = ids.indexOf(videoId);
      index = found >= 0 ? found : 0;
    }
    final time = double.tryParse(m.text('currentTime'));
    // A start the phone names (it knows where the account left the video);
    // at the beginning, where it was left here.
    final start = time != null && time.isFinite && time > 1 ? time : null;
    _listId = m.text('listId').isEmpty ? null : m.text('listId');
    _castIds = ids;
    final queue = [for (final id in ids) _video(id)];
    appLogger.i('YouTube cast: playing ${ids[index]} (${index + 1} of ${ids.length}) from a phone');
    unawaited(_fillTitles(queue, index));
    if (YouTubePlayerScreen.castLoad(queue, index, start)) {
      await _bringWindowUp();
      return;
    }
    // Android can't bring the app to the front for it.
    if (Platform.isAndroid && !_inFront) {
      appLogger.i('YouTube cast: a phone cast while the app is in the background; not opened');
      return;
    }
    await _bringWindowUp();
    final navigator = profileNavigationRegistry.navigator;
    if (navigator == null || !navigator.mounted) {
      appLogger.w('YouTube cast: no screen to open the player on (profile not chosen?)');
      return;
    }
    // A Plex video under it pauses (it would play on beneath).
    if (VideoPlayerScreenState.activeGlobalKey != null) {
      VideoPlayerScreenState.holdActivePlaybackUntil(Future<void>.delayed(const Duration(seconds: 3)));
    }
    unawaited(YouTubePlayerScreen.open(navigator.context, queue, startIndex: index, startAt: start));
  }

  /// The phone changed its queue (added, removed, moved videos). The video
  /// on screen always plays on; stopping is the phone's Stop.
  void _updatePlaylist(LoungeMessage m) {
    final ids = _ids(m.text('videoIds'));
    final listId = m.text('listId');
    _listId = listId.isEmpty || ids.isEmpty ? null : listId;
    _castIds = ids;
    final state = YouTubePlayerScreen.castState();
    if (state == null) return;
    final index = int.tryParse(m.text('currentIndex'));
    var queue = [for (final id in ids) _video(id)];
    if (!YouTubePlayerScreen.castSetQueue(queue, index: index)) {
      // Not in the phone's queue: it stays first, the phone's videos after it.
      queue = [_video(state.videoId), for (final id in ids) if (id != state.videoId) _video(id)];
      YouTubePlayerScreen.castSetQueue(queue, index: 0);
    }
    unawaited(_fillTitles(queue, queue.indexWhere((v) => v.id == state.videoId)));
  }

  void _setVolume(LoungeMessage m) {
    final volume = int.tryParse(m.text('volume')) ?? double.tryParse(m.text('volume'))?.round();
    final mutedText = m.text('muted').toLowerCase();
    final state = YouTubePlayerScreen.castState();
    if (state == null || volume == null) return;
    final muted = mutedText == 'true';
    // What the phone shows is what was reported; the same again changes
    // nothing (it would end a boost above 100 %).
    final reported = _reportedVolume(state);
    if (volume == reported.volume && muted == reported.muted) return;
    YouTubePlayerScreen.castVolume(volume, muted: muted);
  }

  Future<void> _dpad(String key) async {
    if (!Platform.isAndroid || key.isEmpty) return;
    try {
      await _input.invokeMethod<bool>('castKey', {'key': key});
    } catch (e) {
      appLogger.d('YouTube cast: remote key $key not passed on', error: e);
    }
  }

  Future<void> _bringWindowUp() async {
    if (!Platform.isWindows) return;
    try {
      if (await windowManager.isMinimized()) await windowManager.restore();
      if (!await windowManager.isVisible()) await windowManager.show();
      await windowManager.focus();
    } catch (e) {
      appLogger.d('YouTube cast: window not brought up', error: e);
    }
  }

  /// Titles and channels of the queued videos (the phone sends only ids),
  /// from the light oEmbed lookup, nearest to the current video first.
  Future<void> _fillTitles(List<YouTubeVideo> queue, int index) async {
    final order = [
      for (var i = max(0, index); i < queue.length; i++) queue[i],
      for (var i = max(0, index) - 1; i >= 0; i--) queue[i],
    ].where((v) => v.title.isEmpty).take(60).toList();
    if (order.isEmpty) return;
    final client = http.Client();
    var filled = 0;
    try {
      for (var i = 0; i < order.length; i += 4) {
        final batch = order.sublist(i, min(i + 4, order.length));
        final results = await Future.wait(batch.map((v) => _oembed(client, v)));
        filled += results.where((ok) => ok).length;
        if (results.any((ok) => ok)) YouTubePlayerScreen.castRefresh();
      }
    } finally {
      client.close();
    }
    if (filled > 0) appLogger.d('YouTube cast: titles for $filled queued videos');
  }

  Future<bool> _oembed(http.Client client, YouTubeVideo video) async {
    try {
      final r = await client
          .get(
            Uri.https('www.youtube.com', '/oembed', {
              'url': 'https://www.youtube.com/watch?v=${video.id}',
              'format': 'json',
            }),
          )
          .timeout(const Duration(seconds: 10));
      if (r.statusCode != 200) return false;
      final json = jsonDecode(r.body);
      if (json is! Map) return false;
      final title = '${json['title'] ?? ''}'.trim();
      if (title.isEmpty || video.title.isNotEmpty) return false;
      video.title = title;
      final author = '${json['author_name'] ?? ''}'.trim();
      if (video.channelTitle.isEmpty && author.isNotEmpty) video.channelTitle = author;
      return true;
    } catch (_) {
      return false;
    }
  }

  // ---- What the phones are told ----

  Timer? _poll;
  Timer? _soon;
  String? _lastVideo;
  String _cpn = '';
  int _lastState = -99;
  double _lastPosition = 0;
  DateTime _lastPositionAt = DateTime.now();
  DateTime _lastStateSent = DateTime.fromMillisecondsSinceEpoch(0);
  ({int volume, bool muted})? _lastVolume;
  ({bool previous, bool next})? _lastNav;
  double _lastRate = 1;
  bool _lastListActive = false;
  bool _reportedEmpty = false;

  void _resetReport() {
    _lastVideo = null;
    _lastState = -99;
    _lastVolume = null;
    _lastNav = null;
    _lastRate = 1;
    _lastListActive = false;
    _reportedEmpty = false;
  }

  /// The player changed (state, video, closed): told at once.
  void playerChanged() {
    if (_session == null) return;
    _reportSoon();
  }

  void _reportSoon() {
    if (_session == null || (_soon?.isActive ?? false)) return;
    _soon = Timer(const Duration(milliseconds: 150), _report);
  }

  /// Sent once the session is up (queued while it connects).
  void _send(List<LoungeOutgoing> messages) => _session?.send(messages);

  static int _loungeState(int s) => switch (s) {
    1 => 1,
    2 => 2,
    0 => 0,
    5 => 2,
    _ => 3,
  };

  static String _num(double v) => v.isFinite ? v.toStringAsFixed(3) : '0';

  static ({int volume, bool muted}) _reportedVolume(YouTubeCastPlayerState? s) {
    if (s == null) return (volume: 100, muted: false);
    // Phones without a mute show zero for muted.
    return (volume: s.muted ? 0 : min(100, s.volume), muted: s.muted);
  }

  bool _listActive(YouTubeCastPlayerState s) => _listId != null && _listEquals(s.queueIds, _castIds);

  static bool _listEquals(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  String _newCpn() {
    const chars = 'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-';
    final r = Random();
    return String.fromCharCodes(List.generate(16, (_) => chars.codeUnitAt(r.nextInt(chars.length))));
  }

  Map<String, String> _timing(YouTubeCastPlayerState s) => {
    'currentTime': _num(s.position),
    'duration': _num(s.duration),
    'cpn': _cpn,
    'loadedTime': _num(max(s.buffered, s.position)),
    'seekableStartTime': '0',
    'seekableEndTime': _num(s.duration),
  };

  LoungeOutgoing _nowPlaying(YouTubeCastPlayerState? s) {
    if (s == null) return const LoungeOutgoing('nowPlaying');
    if (_cpn.isEmpty) _cpn = _newCpn();
    return LoungeOutgoing('nowPlaying', {
      'videoId': s.videoId,
      ..._timing(s),
      'state': '${_loungeState(s.state)}',
      if (_listActive(s)) 'listId': _listId!,
      if (_listActive(s)) 'currentIndex': '${s.index}',
    });
  }

  LoungeOutgoing _stateChange(YouTubeCastPlayerState s) =>
      LoungeOutgoing('onStateChange', {..._timing(s), 'state': '${_loungeState(s.state)}'});

  LoungeOutgoing _volumeMessage(YouTubeCastPlayerState? s) {
    final v = _reportedVolume(s);
    return LoungeOutgoing('onVolumeChanged', {'volume': '${v.volume}', 'muted': '${v.muted}'});
  }

  LoungeOutgoing _hasPreviousNext(YouTubeCastPlayerState? s) => LoungeOutgoing('onHasPreviousNextChanged', {
    'hasPrevious': '${s?.hasPrevious ?? false}',
    'hasNext': '${s?.hasNext ?? false}',
  });

  static const _autoplay = LoungeOutgoing('onAutoplayModeChanged', {'autoplayMode': 'UNSUPPORTED'});

  /// Compares the player with what was told last and sends the difference.
  /// What a phone with the same account needs to connect here (only while
  /// the session runs as the signed-in account).
  HandoffScreen? _handoffScreen(LoungeSession session) {
    final screenId = session.screenId;
    final token = session.loungeToken;
    if (!session.withAccount || screenId == null || token == null || token.isEmpty) return null;
    return HandoffScreen(
      // The id phones know it by on the network (its network details).
      discoveryDeviceId: session.identity.deviceId,
      screenId: screenId,
      loungeToken: token,
      brand: 'Plezy',
    );
  }

  void _report() {
    final session = _session;
    if (session == null || session.state.value != LoungeState.online) return;
    final s = YouTubePlayerScreen.castState();
    _handoff.update(
      open: s != null,
      playing: s?.state == 1,
      phoneConnected: _remotes.isNotEmpty,
      screen: _handoffScreen(session),
    );
    final out = <LoungeOutgoing>[];
    if (s == null) {
      if (!_reportedEmpty) {
        _reportedEmpty = true;
        _lastVideo = null;
        _cpn = '';
        out.addAll([const LoungeOutgoing('nowPlaying'), _hasPreviousNext(null)]);
        _lastNav = (previous: false, next: false);
      }
      if (out.isNotEmpty) session.send(out);
      return;
    }
    _reportedEmpty = false;
    final now = DateTime.now();
    final listActive = _listActive(s);
    final nav = (previous: s.hasPrevious, next: s.hasNext);
    if (s.videoId != _lastVideo || listActive != _lastListActive) {
      if (s.videoId != _lastVideo) _cpn = _newCpn();
      _lastVideo = s.videoId;
      _lastListActive = listActive;
      out.add(_nowPlaying(s));
      _lastState = s.state;
      _lastStateSent = now;
    } else {
      final expected = _lastPosition + (_lastState == 1 ? now.difference(_lastPositionAt).inMilliseconds / 1000 * s.rate : 0);
      final jumped = (s.position - expected).abs() > 3;
      final heartbeat = s.state == 1 && _remotes.isNotEmpty && now.difference(_lastStateSent) > const Duration(seconds: 20);
      if (s.state != _lastState || jumped || heartbeat) {
        out.add(_stateChange(s));
        _lastState = s.state;
        _lastStateSent = now;
      }
    }
    _lastPosition = s.position;
    _lastPositionAt = now;
    if (nav != _lastNav) {
      _lastNav = nav;
      out.add(_hasPreviousNext(s));
    }
    final volume = _reportedVolume(s);
    if (volume != _lastVolume) {
      _lastVolume = volume;
      out.add(_volumeMessage(s));
    }
    if (s.rate != _lastRate) {
      _lastRate = s.rate;
      out.add(LoungeOutgoing('onPlaybackSpeedChanged', {'playbackSpeed': '${s.rate}'}));
    }
    if (out.isNotEmpty) session.send(out);
  }
}
