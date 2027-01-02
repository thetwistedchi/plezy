import 'dart:async';
import '../../utils/platform_detector.dart';
import '../../focus/key_event_utils.dart';
import '../../focus/dpad_navigator.dart';
import '../../services/settings_service.dart';
import '../../widgets/mini_player/video_mini_player.dart';
import '../../mpv/video.dart' show videoSurfaceDetached;
import 'dart:convert';
import 'dart:io' show Platform, Socket;
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:cached_network_image_ce/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show PlatformViewHitTestBehavior, RenderProxyBox;
import 'package:flutter/services.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../i18n/strings.g.dart';
import '../../services/floating_video.dart';
import '../../services/fullscreen_state_manager.dart';
import '../../services/discord_rpc_service.dart';
import '../../services/music/music_playback_service.dart';
import '../../services/pip_service.dart';
import '../../services/youtube/sponsorblock.dart';
import '../../services/youtube/youtube_channels.dart';
import '../../services/youtube/youtube_extras.dart';
import '../../services/youtube/youtube_hype.dart';
import '../../services/youtube/youtube_player_host.dart';
import '../../services/youtube/youtube_service.dart';
import '../../services/youtube/youtube_settings.dart';
import '../../services/browser/browser_native.dart';
import '../../services/youtube/youtube_account_watch_later.dart';
import '../../services/youtube/youtube_watchlist.dart';
import '../../services/youtube/youtube_recommended.dart';
import '../../services/youtube/youtube_tv_account.dart';
import '../../services/youtube/youtube_webview.dart';
import '../../services/youtube/cast/youtube_cast.dart';
import '../../services/youtube/youtube_background_audio.dart';
import '../../theme/gapped_track_shape.dart';
import '../../theme/player_style.dart';
import '../../utils/app_logger.dart';
import '../../utils/dialogs.dart';
import '../../widgets/app_icon.dart';
import '../browser/browser_screen.dart';
import 'youtube_channel_panel.dart';
import 'youtube_channel_screen.dart';
import 'youtube_comments_panel.dart';
import 'youtube_linkified_text.dart';
import 'youtube_description_panel.dart';
import 'youtube_queue_panel.dart';
import '../../services/youtube/yt_dlp_tool.dart';
import 'youtube_download_action.dart';
import 'youtube_strings.dart';
import 'youtube_watch_later_action.dart';
import 'youtube_routes.dart';
import '../../theme/retrowave_colors.dart';

/// Plays YouTube videos inside the app: the embedded YouTube player in a
/// WebView2 with YouTube's own controls hidden, and the retrowave player
/// controls drawn over it. Plays [queue] in order from [startIndex].
class YouTubePlayerScreen extends StatefulWidget {
  const YouTubePlayerScreen({
    super.key,
    required this.queue,
    this.startIndex = 0,
    this.fromWatchlist = false,
    this.fromPlaylist = false,
    this.startAt,
  });

  final List<YouTubeVideo> queue;
  final int startIndex;

  /// Fork: where the first video starts (seconds); null: where it was left.
  final double? startAt;

  /// Started from the watchlist. (Finished videos leave the watchlist
  /// wherever they were started.)
  final bool fromWatchlist;

  /// Fork: the queue is a YouTube playlist: its next video leads the "More
  /// from" row.
  final bool fromPlaylist;

  /// Opens the player, or the browser where the in-app player isn't available.
  /// Whether [videoId] is the video in the open player (full or minimized).
  static bool isPlaying(String videoId) {
    final current = _YouTubePlayerScreenState._current;
    return current != null && current.mounted && current._video.id == videoId;
  }

  /// Fork: whether a player is open (full or minimized), for "Play next".
  static bool get isOpen {
    final current = _YouTubePlayerScreenState._current;
    return current != null && current.mounted;
  }

  /// Fork: puts [video] in the open player's queue, right after the current
  /// video ([next]) or at the end. False when no player is open.
  static bool enqueue(YouTubeVideo video, {required bool next}) {
    final current = _YouTubePlayerScreenState._current;
    if (current == null || !current.mounted) return false;
    current._enqueue(video, next: next);
    return true;
  }

  static Future<void> open(
    BuildContext context,
    List<YouTubeVideo> queue, {
    int startIndex = 0,
    bool fromWatchlist = false,
    bool fromPlaylist = false,
    ({String id, String title})? playlist,
    bool resume = false,
    double? startAt,
  }) async {
    if (queue.isEmpty) return;
    if (playlist != null) {
      unawaited(
        YouTubeSettings.instance.savePlaylistSession(playlist.id, playlist.title, [for (final v in queue) v.toJson()]),
      );
    } else if (resume && queue.length == 1) {
      // Fork: resuming a video last played in a playlist goes on in that
      // playlist, so its next video follows.
      final restored = playlistFor(queue.single.id);
      if (restored != null) {
        queue = restored.videos;
        startIndex = restored.index;
        fromPlaylist = true;
      }
    }
    final video = queue[startIndex];
    unawaited(YouTubeSettings.instance.markOpened(video.id, video.channelId));
    unawaited(YouTubeSettings.instance.setLastVideo(video.toJson()));
    if (!YouTubeWebView.hasPlayer) {
      await launchUrl(video.watchUrl, mode: LaunchMode.externalApplication);
      return;
    }
    // Fork: the music card is hidden over the player, so music must not keep
    // playing under the video. Paused, not stopped: it is back afterwards.
    final music = context.read<MusicPlaybackService?>();
    if (music != null && music.isPlaying) unawaited(music.pause());
    // One player at a time: they share a single WebView.
    final current = _YouTubePlayerScreenState._current;
    if (current != null && current.mounted) {
      if (startAt != null) current._startOverride = startAt;
      // Fork: a whole list ("Play all", the watchlist) replaces the open
      // player's queue; before, only its first video was slipped in and the
      // rest never played.
      if (queue.length > 1) {
        current._replaceQueue(queue, startIndex, fromWatchlist: fromWatchlist, fromPlaylist: fromPlaylist);
      } else {
        current._playNow(video);
      }
      current._expand();
      return;
    }
    await Navigator.of(context).push(
      ytRoute<void>(
        'player',
        (_) => YouTubePlayerScreen(
          queue: queue,
          startIndex: startIndex,
          fromWatchlist: fromWatchlist,
          fromPlaylist: fromPlaylist,
          startAt: startAt,
        ),
      ),
    );
  }

  // ---- Fork: the cast screen (YouTubeCast): phones control the player ----

  static _YouTubePlayerScreenState? get _open {
    final current = _YouTubePlayerScreenState._current;
    return current != null && current.mounted && !current._stopped ? current : null;
  }

  /// Fork: a video stays in sight in Android's small window while Plezy goes
  /// to the background (or just shows the pages beneath it).
  static bool get staysInSight {
    final s = _open;
    return s != null && (s._floatingUp || s._inPip || FloatingVideo.instance.holds(s._mini));
  }

  /// The open player's state for the phones (null when none is open).
  static YouTubeCastPlayerState? castState() {
    final s = _open;
    if (s == null) return null;
    final video = s._video;
    return YouTubeCastPlayerState(
      videoId: video.id,
      title: s._settings.deArrowTitles ? DeArrow.instance.titleFor(video) : (s._info?.title ?? video.title),
      channel: video.channelTitle,
      position: s._position,
      duration: s._duration > 0 ? s._duration : video.duration.inMilliseconds / 1000,
      buffered: s._buffered,
      state: s._state,
      volume: s._volume,
      muted: s._muted,
      rate: s._rate,
      index: s._index,
      queueIds: [for (final v in s._queue) v.id],
    );
  }

  /// Plays [queue] from [index] in the open player, from [start] seconds
  /// (null: where the video was left). False when no player is open.
  static bool castLoad(List<YouTubeVideo> queue, int index, double? start) {
    final s = _open;
    if (s == null || queue.isEmpty) return false;
    s._castLoad(queue, index.clamp(0, queue.length - 1), start);
    return true;
  }

  /// The queue changed on the phone; false when the video on screen is no
  /// longer in it.
  static bool castSetQueue(List<YouTubeVideo> queue, {int? index}) => _open?._castSetQueue(queue, index) ?? false;

  static void castPlay() => _open?._castPlay();
  static void castPause() => _open?._send({'cmd': 'pause'});
  static void castSeek(double seconds) => _open?._seek(seconds);
  static void castVolume(int volume, {required bool muted}) => _open?._castVolume(volume, muted: muted);
  static void castNext() => _open?._castNext();
  static void castPrevious() => _open?._castPrevious();
  static void castRate(double rate) => _open?._castRate(rate);
  static void castStop() => _open?._stopMinimized();

  /// Titles of queued videos came in.
  static void castRefresh() => _open?._castRefresh();

  /// Shows [text] over the player; false when it isn't on screen.
  static bool castNotice(String text) {
    final s = _open;
    if (s == null || s._minimized) return false;
    s._snack(text);
    return true;
  }

  // Decoded videos per saved playlist (the Resume card asks on every build).
  static final _sessionVideos = Expando<List<YouTubeVideo>>();

  /// Fork: the saved playlist (newest first) that holds [videoId].
  static ({List<YouTubeVideo> videos, int index})? playlistFor(String videoId) {
    for (final session in YouTubeSettings.instance.playlistSessions) {
      final raw = session['videos'];
      if (raw is! List) continue;
      final videos = _sessionVideos[session] ??= [
        for (final e in raw)
          if (e is Map<String, dynamic>) ?YouTubeVideo.fromJson(e),
      ];
      final index = videos.indexWhere((v) => v.id == videoId);
      if (index >= 0 && videos.length > 1) return (videos: videos, index: index);
    }
    return null;
  }

  @override
  State<YouTubePlayerScreen> createState() => _YouTubePlayerScreenState();
}

enum _SidePanel { none, comments, channel, queue, description }

class _YouTubePlayerScreenState extends State<YouTubePlayerScreen> {
  static _YouTubePlayerScreenState? _current;

  /// Fork: the phones (cast screen) and the notification (background play)
  /// follow the player.
  static void _playerChanged() {
    _current?._syncWindow();
    YouTubeCast.instance.playerChanged();
    YouTubeBackgroundAudio.instance.playerChanged();
  }

  /// Fork: only a desktop window has a fullscreen to switch; on Android the
  /// player always fills the screen.
  static final bool _hasFullscreen = PlatformDetector.isDesktopOS();

  static const _speeds = YouTubeSettings.speedChoices;
  static const _apiSpeeds = [0.25, 0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0];
  static const _hideDelay = Duration(seconds: 3);

  final _host = YouTubePlayerHost.instance;
  final _settings = YouTubeSettings.instance;
  final _focusNode = FocusNode(debugLabel: 'youtube_player');
  StreamSubscription<dynamic>? _messages;

  late final List<YouTubeVideo> _queue = List.of(widget.queue);

  /// Whether the queue is the watchlist (set again when a new list replaces it).
  late bool _fromWatchlist = widget.fromWatchlist;
  late bool _fromPlaylist = widget.fromPlaylist;

  /// Fork: the playlist's next video, while the queue is a playlist.
  YouTubeVideo? get _nextInPlaylist => _fromPlaylist && _index < _queue.length - 1 ? _queue[_index + 1] : null;

  /// Fork: else the next video of a channel playlist that holds this one.
  ({String title, YouTubeVideo next})? _channelPlaylistNext;

  /// What leads the "More from" row, with its badge.
  ({YouTubeVideo video, String label})? get _stripFirst {
    final queued = _nextInPlaylist;
    if (queued != null) return (video: queued, label: YtStrings.nextInPlaylist);
    final found = _channelPlaylistNext;
    if (found != null) return (video: found.next, label: YtStrings.nextInNamedPlaylist(found.title));
    return null;
  }

  late int _index = widget.startIndex.clamp(0, widget.queue.length - 1);
  YouTubeVideo get _video => _queue[_index];

  bool _webReady = false;
  String? _initError;
  int? _errorCode;

  // Fork: videos whose creator blocks the embedded player play on
  // YouTube's watch page in the same view (YouTubeWebView.watchUrl).
  bool _onWatchPage = false;
  bool _watchTried = false;
  bool _watchReady = false;
  Timer? _watchTimeout;

  static bool _embedBlocked(int? code) => code == 101 || code == 150 || code == 152 || code == 153;

  Future<void> _openWatchPage() async {
    _watchTried = true;
    _onWatchPage = true;
    _watchReady = false;
    final id = _video.id;
    appLogger.i('YouTube: $id blocks the embedded player, playing it on the YouTube page');
    setState(() {
      _errorCode = null;
      _frameReady = false;
      _qualityApplied = false;
      _ccApplied = false;
      _audioApplied = false;
      _trackSignature = '';
    });
    _showPoster();
    _watchTimeout?.cancel();
    _watchTimeout = Timer(const Duration(seconds: 25), () {
      if (mounted && _onWatchPage && !_watchReady && _video.id == id) {
        appLogger.w('YouTube: the watch page did not start for $id');
        setState(() => _errorCode = 150);
      }
    });
    try {
      final start = _position > 1 ? _position : (_settings.resumePosition(id) ?? 0);
      await _host.open(YouTubeWebView.watchUrl(id, start: start), reload: true);
      _lastMessage = DateTime.now();
    } catch (e) {
      appLogger.w('YouTube: watch page failed', error: e);
      if (mounted) setState(() => _errorCode = 150);
    }
  }

  /// Back from the watch page to the player page, for the next video.
  Future<void> _reopenPlayerPage() async {
    _onWatchPage = false;
    _watchReady = false;
    _watchTimeout?.cancel();
    try {
      await _host.open(
        YouTubeWebView.playerUrl(_video.id, start: _takeStart(), language: LocaleSettings.currentLocale.languageCode),
        reload: true,
      );
      _lastMessage = DateTime.now();
    } catch (e) {
      appLogger.w('YouTube: player page failed to reopen', error: e);
    }
  }

  double _position = 0;
  double _duration = 0;
  double _buffered = 0;
  int _state = -1; // YT.PlayerState: -1 unstarted, 0 ended, 1 playing, 2 paused, 3 buffering, 5 cued
  int _volume = 100;
  bool _muted = false;
  double _rate = 1;
  List<({String code, String name, String kind})> _ccTracks = const [];
  ({String code, String kind, String? tr})? _ccCurrent;
  List<({String code, String name})> _ccTranslations = const [];
  List<({String name, String id})> _audioTracks = const [];
  int _audioCurrent = -1;
  bool _ccApplied = false;
  bool _frameReady = false;
  int? _views;
  DateTime? _published;
  bool _audioApplied = false;
  String _trackSignature = '';
  ({int likes, int dislikes})? _votes;

  /// Storyboard spec of the current video, for the timeline preview.
  _Storyboard? _storyboard;

  Timer? _sleepTimer;
  DateTime? _sleepAt;
  bool _sleepAfterVideo = false;
  List<String> _qualities = const [];
  String _quality = 'auto';

  /// YouTube's own names per level, e.g. hd1080 → 1080p60, without the
  /// Premium-bitrate variants.
  Map<String, String> _qualityNames = const {};
  String _currentQualityLabel = '';

  /// The quality the user picked in this session, or the saved preference.
  late String _wantedQuality = _settings.preferredQuality;

  /// Fork: audio only for this video (null: the channel's setting).
  bool? _audioOnlyOverride;
  bool get _audioOnly => _audioOnlyOverride ?? _settings.isAudioOnlyChannel(_video.channelId);

  /// The quality to ask for: the lowest while audio only.
  String get _effectiveQuality => _audioOnly ? 'tiny' : _wantedQuality;
  bool _qualityApplied = false;

  YtVideoInfo? _info;
  List<YtChapter> _chapters = const [];
  String? _description;
  List<SponsorSegment> _segments = const [];
  List<YouTubeVideo> _channelVideos = const [];
  String _rating = 'none';
  String _initialRating = 'none';

  /// Fork: points and Hype button of this video; null without either.
  YtVideoHype? _hype;
  bool _hyping = false;

  /// Fork: height of the bottom controls (timeline, buttons and the like /
  /// Hype row), so the skip button and channel strip float above them.
  double _bottomBarHeight = 0;

  /// Distance from the bottom for what floats above the controls: clear of
  /// them while they show.
  double get _aboveControls => _controlsVisible ? math.max(150.0, _bottomBarHeight + 12) : 150.0;

  final Set<SponsorSegment> _handled = {};
  SponsorSegment? _buttonSegment;
  SponsorSegment? _toastSegment;
  Timer? _toastTimer;

  bool _controlsVisible = true;
  bool _pointerOnControls = false;
  Timer? _hideTimer;
  _SidePanel _panel = _SidePanel.none;

  /// Watches for a player that stopped talking (e.g. after sleep or
  /// hibernation) and restarts it where it was.
  Timer? _watchdog;
  DateTime _lastTick = DateTime.now();
  DateTime _lastMessage = DateTime.now();
  bool _recovering = false;
  int _recoveries = 0;
  bool _pauseWhenReady = false;

  /// The video's thumbnail with a spinner, shown from loading until the
  /// first frame plays, instead of the embed's black loading screen.
  bool _poster = true;
  Timer? _posterTimer;
  bool _fullscreen = false;
  bool _enteredFullscreen = false;
  int _metaGeneration = 0;
  DateTime _lastProgressSave = DateTime.fromMillisecondsSinceEpoch(0);

  bool get _playing => _state == 1 || _state == 3;

  /// Minimized into the bottom bar ([VideoMiniPlayer]).
  bool _minimized = false;

  // ---- Fork: resource log (Android) ----
  // Every 30 s while the player is open: the app's CPU use and busiest
  // threads (native side), how many frames Flutter drew and how long they
  // took, and what the player was doing, to find what keeps a TV busy.

  static const _inputChannel = MethodChannel('com.plezy.retrowave/input');
  Timer? _resourceTimer;
  int _frames = 0;
  int _buildMicros = 0;
  int _rasterMicros = 0;
  int _slowFrames = 0;

  void _onTimings(List<ui.FrameTiming> timings) {
    for (final t in timings) {
      _frames++;
      _buildMicros += t.buildDuration.inMicroseconds;
      _rasterMicros += t.rasterDuration.inMicroseconds;
      if (t.totalSpan > const Duration(milliseconds: 17)) _slowFrames++;
    }
  }

  void _startResourceLog() {
    if (!Platform.isAndroid) return;
    WidgetsBinding.instance.addTimingsCallback(_onTimings);
    unawaited(_logResources()); // first sample: the base for the next one
    _resourceTimer = Timer.periodic(const Duration(seconds: 30), (_) => unawaited(_logResources()));
  }

  void _stopResourceLog() {
    _resourceTimer?.cancel();
    if (Platform.isAndroid) WidgetsBinding.instance.removeTimingsCallback(_onTimings);
  }

  Future<void> _logResources() async {
    String? native;
    try {
      native = await _inputChannel.invokeMethod<String>('resources');
    } catch (_) {}
    final frames = _frames;
    final flutter = frames == 0
        ? 'flutter 0 frames'
        : 'flutter $frames frames (${(frames / 30).toStringAsFixed(1)}/s, build ${(_buildMicros / frames / 1000).toStringAsFixed(1)} ms, '
              'raster ${(_rasterMicros / frames / 1000).toStringAsFixed(1)} ms, $_slowFrames slow)';
    _frames = 0;
    _buildMicros = 0;
    _rasterMicros = 0;
    _slowFrames = 0;
    if (!mounted) return;
    final player = [
      'state $_state',
      if (_currentQualityLabel.isNotEmpty) 'quality $_currentQualityLabel' else 'quality $_quality',
      if (_audioOnly) 'audio only',
      if (_rate != 1) 'speed ${_trim(_rate)}',
      if (_controlsVisible) 'controls shown',
      if (_minimized) 'minimized',
      if (_panel != _SidePanel.none) 'panel ${_panel.name}',
    ].join(', ');
    appLogger.i('YouTube resources: ${native ?? 'n/a'} | $flutter | $player');
  }

  _YouTubeMiniSession? _mini;

  @override
  void initState() {
    super.initState();
    VideoMiniPlayer.instance.stopOtherThan('youtube');
    _current = this;
    _startOverride = widget.startAt;
    _playerChanged();
    _watchdog = Timer.periodic(const Duration(seconds: 4), (_) {
      _checkHealth();
      _autoTick();
      _syncWindow();
    });
    _startResourceLog();
    if (FloatingVideo.isSupported) PipService().isPipActive.addListener(_onPipChanged);
    if (Platform.isAndroid) _appLifecycle = AppLifecycleListener(onHide: _onAppHidden);
    _posterTimer = Timer(const Duration(seconds: 12), _hidePoster);
    _volume = _settings.playerVolume;
    _rate = _settings.playbackSpeed;
    _smoothGaming = _settings.smoothWhileGaming;
    _settings.addListener(_onSettingsChanged);
    _fullscreen = FullscreenStateManager().isFullscreen;
    unawaited(_init());
    unawaited(_loadMeta());
  }

  @override
  void dispose() {
    if (_current == this) _current = null;
    _playerChanged();
    _settings.removeListener(_onSettingsChanged);
    _appLifecycle?.dispose();
    final mini = _mini;
    if (mini != null) {
      VideoMiniPlayer.instance.clear(mini);
      unawaited(FloatingVideo.instance.close(mini));
    }
    if (FloatingVideo.isSupported) {
      PipService().isPipActive.removeListener(_onPipChanged);
      if (_leavesAsWindow) unawaited(PipService.setAutoPipReady(ready: false));
      _watchMusic(null);
    }
    _syncHistory();
    _saveProgress(flush: true);
    _sleepTimer?.cancel();
    _watchdog?.cancel();
    _watchTimeout?.cancel();
    _stopResourceLog();
    _posterTimer?.cancel();
    _playCheck?.cancel();
    if (DiscordRPCService.isAvailable) unawaited(DiscordRPCService.instance.stopPlayback());
    _hideTimer?.cancel();
    _toastTimer?.cancel();
    unawaited(_messages?.cancel());
    unawaited(_host.release());
    _focusNode.dispose();
    _playFocus.dispose();
    _topZone.dispose();
    _ratingZone.dispose();
    _timelineFocus.dispose();
    _barZone.dispose();
    if (_enteredFullscreen) unawaited(FullscreenStateManager().exitFullscreen());
    super.dispose();
  }

  Future<void> _init() async {
    try {
      if (await YouTubeWebView.runtimeVersion() == null) {
        if (mounted) setState(() => _initError = YtStrings.webviewMissing);
        return;
      }
      // Closed while the runtime was checked: don't open a page nobody
      // releases.
      if (!mounted) return;
      _messages = _host.messages.listen(_onMessage);
      final url = YouTubeWebView.playerUrl(
        _video.id,
        start: _takeStart(),
        language: LocaleSettings.currentLocale.languageCode,
      );
      try {
        await _host.open(url);
      } catch (e) {
        // Fork: after sleep or hibernation the kept WebView (or its browser
        // process) can be gone; one fresh start before giving up.
        appLogger.i('YouTube player did not start, trying a fresh WebView', error: e);
        if (!mounted) return;
        await _host.reset();
        if (!mounted) return;
        await _host.open(url);
      }
      if (mounted) setState(() => _webReady = true);
      unawaited(_catchUpFromAccount());
      _scheduleHide();
    } catch (e, st) {
      appLogger.w('YouTube player failed to start', error: e, stackTrace: st);
      if (mounted) setState(() => _initError = '${YtStrings.playerFailed}\n$e');
    }
  }

  /// Description, chapters, SponsorBlock segments and the user's rating of
  /// the current video.
  Future<void> _loadMeta() async {
    final generation = ++_metaGeneration;
    final videoId = _video.id;
    setState(() {
      _info = null;
      _chapters = const [];
      _description = null;
      _segments = const [];
      _channelVideos = const [];
      _channelPlaylistNext = null;
      _rating = 'none';
      _initialRating = 'none';
      _hype = null;
      _handled.clear();
      _buttonSegment = null;
    });
    final service = YouTubeService.instance;
    // Fork: videos from the TV lists (Recommended, Watch later, History) can
    // come without their channel; the watch page names it, so "More from",
    // the channel button and the playlist lookup work for them too.
    // One read of the watch page serves both this and the captions below.
    final watchPage = service.watchPageInfo(videoId);
    if (_video.channelId.isEmpty || _video.title.isEmpty) {
      final page = await watchPage;
      if (!mounted || generation != _metaGeneration) return;
      final id = page?.channelId;
      if (id != null && id.isNotEmpty && _video.id == videoId) {
        final v = _video;
        setState(
          () => _queue[_index] = YouTubeVideo(
            id: v.id,
            title: v.title.isNotEmpty ? v.title : (page?.title ?? ''),
            channelId: id,
            channelTitle: v.channelTitle.isNotEmpty ? v.channelTitle : (page?.channelTitle ?? ''),
            thumbnailUrl: v.thumbnailUrl,
            publishedAt: page?.publishDate ?? v.publishedAt,
            publishedKnown: page?.publishDate != null || v.publishedKnown,
            viewCount: page?.viewCount ?? v.viewCount,
            isShort: v.isShort,
            duration: v.duration > Duration.zero ? v.duration : Duration(seconds: page?.lengthSeconds ?? 0),
            isUpcoming: v.isUpcoming,
            isLive: v.isLive,
            hasDetails: v.hasDetails,
            description: page?.description ?? v.description,
          ),
        );
        // Fork: the Resume card shows the real title, not the placeholder
        // of a video opened from a link.
        unawaited(_settings.setLastVideo(_video.toJson()));
      }
    }
    final channelId = _video.channelId;
    // Fork: is the video part of one of the channel's playlists? Its next
    // video then leads the "More from" row, and the Recommended row on the
    // YouTube page until it is watched or hidden.
    if (_fromPlaylist) {
      unawaited(YouTubeRecommended.instance.setUpNext(_nextInPlaylist, currentId: videoId));
    } else {
      unawaited(
        service
            .nextInChannelPlaylist(channelId, videoId)
            .then((found) {
              unawaited(YouTubeRecommended.instance.setUpNext(found?.next, currentId: videoId));
              if (found == null || !mounted || generation != _metaGeneration) return;
              if (_settings.showChannelStrip) {
                setState(() => _channelPlaylistNext = (title: found.title, next: found.next));
              }
            })
            .catchError((_) {}),
      );
    }
    _votes = null;
    _storyboard = null;
    _views = _video.viewCount > 0 ? _video.viewCount : null;
    _published = _video.publishedKnown ? _video.publishedAt : null;
    unawaited(
      watchPage.then((page) {
        if (page == null || !mounted || generation != _metaGeneration) return;
        setState(() {
          if (_ccTracks.isEmpty) _ccTracks = page.captionTracks;
          if (_ccTranslations.isEmpty) _ccTranslations = page.translationLanguages;
          if (page.viewCount != null) _views = page.viewCount;
          if (page.publishDate != null) _published = page.publishDate;
          final spec = page.storyboardSpec;
          if (_storyboard == null && spec != null) _storyboard = _Storyboard.parse(spec);
          if (page.description != null) {
            _description ??= page.description;
            if (_chapters.isEmpty) _chapters = parseChapters(page.description!);
          }
        });
        _maybeApplyCaptions();
      }),
    );
    unawaited(
      ReturnDislike.votes(videoId).then((v) {
        if (mounted && generation == _metaGeneration) setState(() => _votes = v);
      }),
    );
    unawaited(
      service
          .channelFeed(channelId)
          .then((videos) {
            if (!mounted || generation != _metaGeneration) return;
            final s = _settings;
            setState(
              () => _channelVideos = videos
                  .where(
                    (v) =>
                        v.id != videoId &&
                        (s.showShorts || !v.isShort) &&
                        (s.showPremieres || !(v.isUpcoming || v.isLive)),
                  )
                  .toList(),
            );
          })
          .catchError((Object _) {}),
    );
    unawaited(
      SponsorBlock.segments(videoId).then((segments) {
        if (mounted && generation == _metaGeneration) setState(() => _segments = segments);
      }),
    );
    if (_settings.isSignedIn) {
      try {
        final info = await service.videoInfo(videoId);
        if (!mounted || generation != _metaGeneration) return;
        setState(() {
          _info = info;
          _chapters = info == null ? const [] : parseChapters(info.description);
          if (info != null) _description = info.description;
        });
      } catch (e) {
        appLogger.d('YouTube video info failed: $e');
      }
    } else {
      // Without the API the description comes from the channel's RSS feed.
      var description = _video.description;
      if (description == null) {
        try {
          final feed = await service.channelFeed(channelId);
          description = feed.where((v) => v.id == videoId).firstOrNull?.description;
        } catch (_) {}
      }
      if (mounted && generation == _metaGeneration && description != null) {
        setState(() {
          _chapters = parseChapters(description!);
          _description ??= description;
        });
      } else if (mounted && generation == _metaGeneration) {
        setState(() => _description ??= '');
      }
    }
    if (_canRate) {
      try {
        // Fork: the sign-in with a code rates without the API.
        final tv = YouTubeTvAccount.instance;
        final rating = tv.isSignedIn ? (await tv.myRating(videoId) ?? 'none') : await service.myRating(videoId);
        if (mounted && generation == _metaGeneration) {
          setState(() => _rating = _initialRating = rating);
        }
      } catch (e) {
        appLogger.d('YouTube rating lookup failed: $e');
      }
    }
    await _loadHype(videoId, generation);
  }

  /// Fork: only videos of the last week can be hyped; the page that says so
  /// is large, so it isn't read for older ones.
  Future<void> _loadHype(String videoId, int generation) async {
    if (!YouTubeTvAccount.instance.isSignedIn || _video.isShort || _video.isLive || _video.isUpcoming) return;
    if (!mounted || generation != _metaGeneration) return;
    final published = _published;
    if (published != null && DateTime.now().difference(published) > YouTubeHype.window) return;
    final hype = await YouTubeHype.instance.ofVideo(videoId);
    if (!mounted || generation != _metaGeneration) return;
    setState(() => _hype = hype);
  }

  /// Fork: asks first: a hype is one of three a week and can't be taken back.
  Future<void> _hypeVideo() async {
    final hype = _hype;
    final params = hype?.params;
    if (hype == null || params == null || _hyping) return;
    final generation = _metaGeneration;
    _hideTimer?.cancel();
    final confirmed = await showConfirmDialog(
      context,
      title: YtStrings.hypeVideo,
      message: '${_video.title}\n\n${YtStrings.hypeConfirm}',
      confirmText: YtStrings.hype,
    );
    if (!mounted) return;
    _scheduleHide();
    if (!confirmed || _hyping) return;
    setState(() => _hyping = true);
    final result = await YouTubeHype.instance.send(params);
    if (!mounted) return;
    setState(() {
      _hyping = false;
      if (result != null && result.points.isNotEmpty && generation == _metaGeneration) {
        _hype = YtVideoHype(points: result.points, rank: hype.rank, params: params);
      }
    });
    _snack(
      result == null
          ? YtStrings.hypeNoAnswer
          : result.added > 0
          ? YtStrings.hypeAdded(result.added)
          : YtStrings.hypeRefused,
    );
  }

  void _send(Map<String, Object?> command) {
    // Fork: a pause by the user ends the check that playback started, or it
    // reloaded the player and played on (e.g. pausing the next video in the
    // mini player right after it began).
    if (command['cmd'] == 'pause') {
      _playOnUntil = null;
      _playCheck?.cancel();
      for (final t in _fullscreenPlays) {
        t.cancel();
      }
    }
    if (!_webReady) return;
    unawaited(_host.post(jsonEncode(command)));
  }

  void _showPoster() {
    _posterTimer?.cancel();
    if (!_poster) setState(() => _poster = true);
    // Never cover the video for long if the state messages don't come.
    _posterTimer = Timer(const Duration(seconds: 12), _hidePoster);
  }

  void _hidePoster() {
    _posterTimer?.cancel();
    if (mounted && _poster) setState(() => _poster = false);
  }

  void _checkHealth() {
    if (!mounted) return;
    final now = DateTime.now();
    final slept = now.difference(_lastTick) > const Duration(seconds: 30);
    _lastTick = now;
    if (_recovering || _initError != null) return;
    if (slept) {
      // The PC slept or hibernated; WebView2's capture and media pipeline
      // rarely survive that. Give the devices a moment to come back first.
      _recovering = true;
      Timer(const Duration(seconds: 3), () {
        _recovering = false;
        if (mounted) unawaited(_recover(fresh: true, reason: 'the device slept'));
      });
    } else if (_webReady &&
        (_state == 1 || _state == 3) &&
        now.difference(_lastMessage) > const Duration(seconds: 10)) {
      // Fork: only while playing or buffering; paused, the page reports
      // nothing new, and a restart then only disturbed (also in the mini
      // player).
      // Only restart when the page really stopped running, not when its
      // timers were merely slowed down.
      _recovering = true;
      unawaited(
        _host.ping().then((alive) {
          _recovering = false;
          if (!mounted) return;
          if (alive) {
            _lastMessage = DateTime.now();
          } else {
            unawaited(_recover(fresh: _recoveries > 0, reason: 'the page stopped answering for over 10 s'));
          }
        }),
      );
    }
  }

  /// Reloads the player at the current position, keeping it paused if it
  /// was. [fresh] also replaces the WebView itself.
  Future<void> _recover({required bool fresh, required String reason, bool play = false}) async {
    _recovering = true;
    _recoveries++;
    final wasPlaying = play || _playing;
    final position = _position;
    appLogger.i(
      'YouTube player reloads: $reason (new browser: $fresh, reload $_recoveries for this player, '
      'at ${_formatTime(position)}, ${_playbackContext()})',
    );
    setState(() => _webReady = false);
    _showPoster();
    // Fork: the new page starts at YouTube's choice; what auto quality
    // held or planned is gone with the old one.
    _autoHeld = null;
    _autoFrom = null;
    _autoFallback = null;
    _autoPending = null;
    _stalls.clear();
    try {
      if (fresh) await _host.reset();
      _pauseWhenReady = !wasPlaying;
      await _host.open(
        _onWatchPage
            ? YouTubeWebView.watchUrl(_video.id, start: position)
            : YouTubeWebView.playerUrl(_video.id, start: position, language: LocaleSettings.currentLocale.languageCode),
        reload: true,
      );
      _lastMessage = DateTime.now();
      if (!mounted) return;
      setState(() {
        _webReady = true;
        _frameReady = false;
        _qualityApplied = false;
        _ccApplied = false;
        _audioApplied = false;
        _trackSignature = '';
      });
    } catch (e) {
      appLogger.w('YouTube player restart failed', error: e);
    } finally {
      _recovering = false;
    }
  }

  void _onMessage(dynamic message) {
    if (message is! Map || !mounted) return;
    _lastMessage = DateTime.now();
    switch (message['t']) {
      case 'ready':
        if (_onWatchPage) {
          _watchReady = true;
          _watchTimeout?.cancel();
        }
        if (_pauseWhenReady) {
          _pauseWhenReady = false;
          _send({'cmd': 'pause'});
        }
        _recoveries = 0;
        _sendVolume();
        // Fork: a speed remembered for this channel wins over the default.
        _rate = _settings.channelSpeed(_video.channelId) ?? _settings.playbackSpeed;
        if (_rate != 1) _applyRate(_rate);
        setState(() => _errorCode = null);
      case 'time':
        final duration = (message['dur'] as num?)?.toDouble() ?? _duration;
        // Fork: YouTube's own volume ends at 100; above, the boost adds on.
        final reported = (message['vol'] as num?)?.round() ?? _volume;
        final volume = _volume > 100 && reported >= 100 ? _volume : reported;
        final muted = message['muted'] as bool? ?? _muted;
        final before = _position;
        _position = (message['cur'] as num?)?.toDouble() ?? _position;
        _countWatched(before);
        _buffered = (message['buf'] as num?)?.toDouble() ?? _buffered;
        // While the controls are hidden nothing shows the time, so skip the
        // rebuild unless something visible changed.
        if (_controlsVisible || duration != _duration || volume != _volume || muted != _muted) {
          setState(() {
            _duration = duration;
            _volume = volume;
            _muted = muted;
          });
        }
        _checkSegments();
        if (_playing && DateTime.now().difference(_lastProgressSave) > const Duration(seconds: 5)) {
          _saveProgress();
        }
        // Fork: the account hears of a video once it was watched for a while
        // (it may play on for long, e.g. in the floating window), and then
        // every few minutes.
        if (_playing &&
            (_historySentFor != _video.id
                ? _watchedSeconds >= 30
                : DateTime.now().difference(_lastHistorySync) > const Duration(minutes: 3))) {
          _syncHistory();
        }
      case 'state':
        final state = (message['s'] as num?)?.toInt() ?? -1;
        // Fork: paused by the change of windows, not by anyone here.
        if (state == 2 && _windowChanging) {
          appLogger.i('YouTube: paused while changing windows, playing on');
          _send({'cmd': 'play'});
        }
        setState(() => _state = state);
        _playerChanged();
        if (state == 1) _playCheck?.cancel();
        // Fork: paused: a waiting quality switch loads while nobody watches.
        // Not in a pause that ends right away (see above).
        if (state == 2 && !_windowChanging) _runAutoPending();
        _logStateForStalls(state);
        // Fork: higher priority only while it plays or buffers.
        unawaited(_host.setPlaybackBoost(_wantsBoost));
        if (state == 3) _onBuffering();
        if (state == 1 || state == 2) {
          // A short delay so the first frame is drawn before the poster goes.
          Timer(const Duration(milliseconds: 250), _hidePoster);
        }
        _updateDiscord();
        if (state == 2) {
          _saveProgress(flush: true);
          // Fork: a pause also tells the account how far it got, so
          // another device can resume there.
          _syncHistory();
        }
        if (state == 0) {
          _onEnded();
        } else if (state == 1) {
          if (_rate != 1) {
            _send({
              'cmd': 'frame',
              'msg': {'plezy': 'rate', 'r': _rate},
            });
          }
          _scheduleHide();
        } else {
          _showControls(autoHide: false);
        }
      case 'error':
        final code = (message['code'] as num?)?.toInt();
        if (_embedBlocked(code) && !_watchTried && !_onWatchPage) {
          unawaited(_openWatchPage());
          break;
        }
        setState(() => _errorCode = code);
      case 'rate':
        // Our own speed is the source of truth; the frame script keeps it.
        break;
      case 'quality':
        final levels = [
          for (final l in (message['levels'] as List? ?? const []))
            if (l is String && l != 'auto') l,
        ];
        final current = message['current'] as String? ?? 'auto';
        final currentLabel = message['currentLabel'] as String? ?? '';
        final names = <String, String>{};
        for (final d in (message['data'] as List? ?? const [])) {
          if (d is! Map) continue;
          final q = d['q'] as String?;
          final label = (d['label'] as String? ?? '').trim();
          if (q == null || label.isEmpty || label.toLowerCase().contains('premium')) continue;
          names.putIfAbsent(q, () => label);
        }
        if (!_listEquals(levels, _qualities) ||
            current != _quality ||
            currentLabel != _currentQualityLabel ||
            names.length != _qualityNames.length) {
          setState(() {
            _qualities = levels;
            _quality = current;
            _currentQualityLabel = currentLabel;
            _qualityNames = names;
          });
        }
        _onTracks(message['cc'], message['audio']);
        final spec = message['sb'];
        if (_storyboard == null && spec is String && spec.isNotEmpty) {
          final board = _Storyboard.parse(spec);
          if (board != null) setState(() => _storyboard = board);
        }
        if (!_qualityApplied && levels.isNotEmpty) {
          _qualityApplied = true;
          // Fork: "Auto" is sent too: the kept player page otherwise holds
          // the previous video's level (a manual pick, audio only).
          _applyQuality(_effectiveQuality == 'auto' ? 'auto' : _pickQuality(levels, _effectiveQuality));
        }
      case 'stats':
        _onStats(message);
      case 'cards':
        _onCards(message['cards']);
      case 'boostState':
        _onBoostState(message['state'] as String?);
      case 'processFailed':
        if (!_recovering) {
          unawaited(_recover(fresh: true, reason: 'the browser process ended (${message['kind'] ?? 'unknown'})'));
        }
      case 'key':
        _handleKey(message['k'] as String? ?? '', shift: message['shift'] as bool? ?? false);
    }
  }

  // ---- Playback ----

  Timer? _playCheck;
  DateTime? _lastPlayRecovery;

  void _togglePlay() {
    if (_playing) {
      _send({'cmd': 'pause'});
      return;
    }
    _send({'cmd': 'play'});
    _expectPlayback(const Duration(seconds: 5));
  }

  /// Fork: the touch that just started found the controls hidden: it only
  /// brings them up. The next one, with the controls up, plays or pauses. A
  /// mouse shows them by moving, so a click always plays or pauses.
  bool _tapOnlyShowsControls = false;

  void _onVideoTap() {
    if (!_tapOnlyShowsControls) _togglePlay();
  }

  /// After sleep the page can look fine while its media pipeline is dead:
  /// play and load do nothing. If playback hasn't started within [wait],
  /// start a fresh browser and play from the same spot.
  void _expectPlayback(Duration wait) {
    _playCheck?.cancel();
    _playCheck = Timer(wait, () async {
      if (!mounted || _playing || _state == 0 || _recovering) return;
      final last = _lastPlayRecovery;
      if (last != null && DateTime.now().difference(last) < const Duration(minutes: 1)) return;
      // Fork: without internet a new browser can't help; look again later.
      if (!await _online()) {
        appLogger.d('YouTube player: not playing, but offline; no reload');
        if (mounted && !_playing) _expectPlayback(const Duration(seconds: 15));
        return;
      }
      if (!mounted || _playing || _recovering) return;
      _lastPlayRecovery = DateTime.now();
      unawaited(_recover(fresh: true, play: true, reason: 'playback did not start within ${wait.inSeconds} s'));
    });
  }

  /// Fork: can YouTube be reached at all (a connection, not only a cached
  /// name lookup)?
  static Future<bool> _online() async {
    try {
      final socket = await Socket.connect('www.youtube.com', 443, timeout: const Duration(seconds: 3));
      socket.destroy();
      return true;
    } catch (_) {
      return false;
    }
  }

  void _seek(double seconds) {
    final target = _duration > 0 ? seconds.clamp(0, _duration).toDouble() : math.max(0.0, seconds);
    // Fork: a seek loads anew anyway: a waiting quality switch goes with it.
    _runAutoPending();
    _seekedByUser = true;
    _send({'cmd': 'seek', 't': target});
    // A seek buffers by itself; that is no sign of a slow line.
    _autoExpectBuffering(const Duration(seconds: 4), why: 'after a seek');
    setState(() => _position = target);
    _updateDiscord();
    _showControls();
  }

  void _seekBy(double delta) => _seek(_position + delta);

  /// Fork: set by every seek; the account's later position doesn't jump
  /// over a seek the user made.
  bool _seekedByUser = false;

  /// Fork: up to 150 %: YouTube's volume to 100, the rest as a boost in
  /// the page (Web Audio).
  static const _maxVolume = 150;
  bool _boostUnavailable = false;

  void _sendVolume() {
    _send({'cmd': 'volume', 'v': math.min(_volume, 100)});
    _send({
      'cmd': 'frame',
      'msg': {'plezy': 'boost', 'g': _volume > 100 ? _volume / 100 : 1},
    });
  }

  void _setVolume(int volume) {
    final v = volume.clamp(0, _boostUnavailable ? 100 : _maxVolume);
    if (_muted && v > 0) _send({'cmd': 'mute', 'on': false});
    setState(() {
      _volume = v;
      if (v > 0) _muted = false;
    });
    _sendVolume();
    unawaited(_settings.setPlayerVolume(v));
  }

  void _onBoostState(String? state) {
    if (state == 'running' || _boostUnavailable) return;
    appLogger.w('YouTube volume boost unavailable ($state)');
    _boostUnavailable = true;
    if (_volume > 100) _setVolume(100);
    _snack(YtStrings.volumeBoostUnavailable);
  }

  // ---- Fork: clickable end screen cards ----

  List<({String href, Rect rect})> _endCards = const [];

  void _onCards(Object? raw) {
    final cards = <({String href, Rect rect})>[];
    if (raw is List) {
      for (final c in raw) {
        if (c is! Map) continue;
        final href = c['href'];
        double n(String k) => (c[k] as num?)?.toDouble() ?? 0;
        if (href is! String || href.isEmpty) continue;
        cards.add((href: href, rect: Rect.fromLTWH(n('l'), n('t'), n('w'), n('h'))));
      }
    }
    if (cards.isEmpty && _endCards.isEmpty) return;
    setState(() => _endCards = cards);
  }

  void _openCard(String href) {
    final uri = Uri.tryParse(href);
    if (uri == null) return;
    final video = youTubeVideoLink(uri);
    if (video != null) {
      _openLinkedVideo(video.id, video.start);
    } else if (isYouTubeChannelLink(uri)) {
      unawaited(_openLinkedChannel(href));
    } else {
      unawaited(launchUrl(uri, mode: LaunchMode.externalApplication));
    }
  }

  Widget _buildEndCards() => LayoutBuilder(
    builder: (context, box) => Stack(
      children: [
        for (final card in _endCards)
          Positioned(
            left: card.rect.left * box.maxWidth,
            top: card.rect.top * box.maxHeight,
            width: card.rect.width * box.maxWidth,
            height: card.rect.height * box.maxHeight,
            child: MouseRegion(
              cursor: SystemMouseCursors.click,
              child: GestureDetector(behavior: HitTestBehavior.opaque, onTap: () => _openCard(card.href)),
            ),
          ),
      ],
    ),
  );

  void _toggleMute() {
    _send({'cmd': 'mute', 'on': !_muted});
    setState(() => _muted = !_muted);
  }

  void _setRate(double rate) {
    // Fork: -1 from the speed menu switches "always this speed for this
    // channel" on (with the current speed) or off.
    final channelId = _video.channelId;
    if (rate == -1) {
      final remembered = _settings.channelSpeed(channelId) != null;
      unawaited(_settings.setChannelSpeed(channelId, remembered ? null : _rate));
      return;
    }
    _applyRate(rate);
    setState(() => _rate = rate);
    if (_settings.channelSpeed(channelId) != null) {
      unawaited(_settings.setChannelSpeed(channelId, rate));
    } else {
      unawaited(_settings.setPlaybackSpeed(rate));
    }
  }

  void _applyRate(double rate) {
    if (_apiSpeeds.contains(rate)) _send({'cmd': 'rate', 'r': rate});
    _send({
      'cmd': 'frame',
      'msg': {'plezy': 'rate', 'r': rate},
    });
  }

  // ---- Fork: Auto quality ----
  // YouTube's own choice in the embedded player often stayed at 480p on a
  // TV. While "Auto" is chosen and playback runs without stalling, the
  // level is raised one step every 15 s up to what the screen shows; two
  // real stalls within a minute hand the choice back to YouTube.

  static const _levelHeights = {
    'tiny': 144,
    'small': 240,
    'medium': 360,
    'large': 480,
    'hd720': 720,
    'hd1080': 1080,
    'hd1440': 1440,
    'hd2160': 2160,
    'hd2880': 2880,
    'highres': 4320,
  };
  String? _autoHeld;
  // Fork: the level a raise started from, and after a raised level stalled,
  // that level held until [_autoPausedUntil] (YouTube's own choice could
  // stay at the level that just stalled).
  String? _autoFrom;
  String? _autoFallback;
  // Fork: after Auto handed back (a real stall, a low buffer), it may raise
  // again later: after 2 minutes, then 4, 8, 16 (YouTube's own choice
  // often stayed at 480p for the rest of the video).
  DateTime _autoPausedUntil = DateTime(0);
  int _autoFailures = 0;
  DateTime _autoSmoothSince = DateTime.now();
  // The first seconds of a video buffer by themselves.
  DateTime _autoBufferOkUntil = DateTime.now().add(const Duration(seconds: 8));
  final List<DateTime> _stalls = [];

  // ---- Fork: playback health log ----
  // Stalls (with how long, how much was buffered and the network numbers
  // YouTube reports), dropped frames every 30 s, and every reload with its
  // reason, to find out why playback buffers, stutters or restarts.

  Map<dynamic, dynamic>? _stats;
  // Fork: the Stats for nerds panel (⋮ menu) and its recent frame counts.
  bool _nerdStats = false;
  final List<(DateTime, int, int)> _frameSamples = [];
  int? _lastDropped;
  int? _lastTotal;
  DateTime _lastStatsLog = DateTime.now();
  DateTime? _stallStart;
  bool _stallExpected = false;
  String _stallWhy = '';
  String _expectWhy = 'after the start';
  String _stallBefore = '';

  String _playbackContext() => [
    'quality ${_currentQualityLabel.isNotEmpty ? _currentQualityLabel : _quality}${_wantedQuality == 'auto' ? ' (auto)' : ''}',
    if (_audioOnly) 'audio only',
    if (_rate != 1) 'speed ${_trim(_rate)}',
    if (_onWatchPage) 'YouTube page',
    if (_minimized) 'minimized',
    if (_controlsVisible) 'controls shown',
  ].join(', ');

  /// Fork: the Stats for nerds rows: the video, YouTube's own numbers, and
  /// what the app does (auto quality, priority, window).
  List<(String, String)> _nerdRows() {
    final s = _stats;
    final raw = s?['nerd'];
    final Map<dynamic, dynamic> nerd = raw is Map ? raw : const {};
    String? n(String key) {
      final v = nerd[key]?.toString();
      return v == null || v.isEmpty ? null : v;
    }

    final dropped = (s?['dropped'] as num?)?.toInt();
    final total = (s?['total'] as num?)?.toInt();
    String? recent;
    if (_frameSamples.length >= 2) {
      final a = _frameSamples.first;
      final b = _frameSamples.last;
      final frames = b.$3 - a.$3;
      if (frames > 0) {
        final lost = b.$2 - a.$2;
        recent = YtStrings.nerdDroppedLast(
          lost,
          frames,
          (lost * 100 / frames).toStringAsFixed(1),
          b.$1.difference(a.$1).inSeconds,
        );
      }
    }
    final auto = _wantedQuality != 'auto'
        ? YtStrings.nerdChosen
        : _autoHeld != null
        ? YtStrings.nerdAutoRaised(_autoHeld!)
        : _autoFallback != null
        ? YtStrings.nerdAutoFallback(_autoFallback!)
        : YtStrings.nerdAutoYouTube;
    const known = {
      'video_id_and_cpn',
      'dims_and_frames',
      'resolution',
      'codecs',
      'color',
      'bandwidth_kbps',
      'network_activity_bytes',
      'buffer_health_seconds',
      'volume',
    };
    final ahead = s?['ahead'];
    final color = n('color');
    final volume = n('volume');
    return [
      ('Video ID', n('video_id_and_cpn') ?? _video.id),
      (YtStrings.nerdViewport, n('dims_and_frames') ?? '-'),
      (YtStrings.nerdResolution, n('resolution') ?? '${s?['size'] ?? '-'}'),
      (YtStrings.quality, '${_currentQualityLabel.isNotEmpty ? _currentQualityLabel : _quality} ($auto)'),
      ('Codecs', n('codecs') ?? '-'),
      if (color != null) (YtStrings.nerdColor, color),
      (YtStrings.speed, '${_trim(_rate)}×'),
      (YtStrings.nerdDropped, dropped == null || total == null ? '-' : YtStrings.nerdDroppedTotal(dropped, total)),
      if (recent != null) (YtStrings.nerdDroppedRecent, recent),
      (YtStrings.nerdConnection, n('bandwidth_kbps') ?? '-'),
      (YtStrings.nerdNetwork, n('network_activity_bytes') ?? '-'),
      (YtStrings.nerdBuffer, n('buffer_health_seconds') ?? (ahead == null ? '-' : '$ahead s')),
      if (volume != null) (YtStrings.nerdVolume, volume),
      for (final e in nerd.entries)
        // YouTube's layout values ("..._style: display:none") and the clock
        // say nothing about playback.
        if (!known.contains(e.key) && '${e.value}'.isNotEmpty && !'${e.key}'.endsWith('_style') && e.key != 'date')
          ('${e.key}', '${e.value}'),
      if (Platform.isWindows) (YtStrings.nerdPriority, _wantsBoost ? YtStrings.nerdRaised : YtStrings.nerdNormal),
      (
        YtStrings.nerdWindow,
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed
            ? YtStrings.nerdActive
            : YtStrings.nerdBackground,
      ),
    ];
  }

  String _statsText(Map<dynamic, dynamic>? s) {
    if (s == null) return 'no stats yet';
    final nerd = s['nerd'];
    final parts = [
      'video ${s['size']}',
      'buffered ahead ${s['ahead']} s',
      if (nerd is Map)
        for (final e in nerd.entries)
          if ('${e.value}'.isNotEmpty && _logNerdKey.hasMatch('${e.key}')) '${e.key} ${e.value}',
    ];
    return parts.join(', ');
  }

  static final _logNerdKey = RegExp(
    'bandwidth|buffer|codec|resolution|frames|connection|network|bitrate|drop',
    caseSensitive: false,
  );

  void _logStateForStalls(int state) {
    final now = DateTime.now();
    if (state == 3) {
      if (_stallStart != null) return;
      _stallStart = now;
      _stallExpected = now.isBefore(_autoBufferOkUntil);
      _stallWhy = _stallExpected ? _expectWhy : 'while playing';
      _stallBefore = _statsText(_stats);
      return;
    }
    final start = _stallStart;
    if (start == null) return;
    _stallStart = null;
    final took = now.difference(start).inMilliseconds / 1000;
    final why = _stallWhy;
    final line =
        'YouTube buffering ${took.toStringAsFixed(1)} s $why at ${_formatTime(_position)} '
        '(${_playbackContext()}; before: $_stallBefore)';
    if (_stallExpected && took < 3) {
      appLogger.d(line);
    } else {
      appLogger.i(line);
    }
  }

  void _onStats(Map<dynamic, dynamic> message) {
    _stats = message;
    final sampleDropped = (message['dropped'] as num?)?.toInt();
    final sampleTotal = (message['total'] as num?)?.toInt();
    if (sampleDropped != null && sampleTotal != null) {
      final now = DateTime.now();
      if (_frameSamples.isNotEmpty && sampleTotal < _frameSamples.last.$3) _frameSamples.clear();
      _frameSamples
        ..add((now, sampleDropped, sampleTotal))
        ..removeWhere((e) => now.difference(e.$1) > const Duration(seconds: 12));
    }
    if (_nerdStats && mounted) setState(() {});
    // Fork: a raised level whose buffer runs low goes back before it stalls.
    final ahead = _bufferAhead;
    if (_autoHeld != null &&
        _state == 1 &&
        ahead != null &&
        ahead < 4 &&
        DateTime.now().difference(_autoRaisedAt) > const Duration(seconds: 20)) {
      _autoRelease('buffer down to ${ahead.toStringAsFixed(1)} s');
    }
    final dropped = (message['dropped'] as num?)?.toInt();
    final total = (message['total'] as num?)?.toInt();
    if (dropped == null || total == null) return;
    final now = DateTime.now();
    if (now.difference(_lastStatsLog) < const Duration(seconds: 30)) return;
    final lastDropped = _lastDropped;
    final lastTotal = _lastTotal;
    _lastDropped = dropped;
    _lastTotal = total;
    _lastStatsLog = now;
    // A new video starts its counts at zero.
    if (lastDropped == null || lastTotal == null || total < lastTotal || dropped < lastDropped) {
      _lastStatsTime = now;
      return;
    }
    final frames = total - lastTotal;
    final lost = dropped - lastDropped;
    if (frames <= 0) return;
    final percent = lost * 100 / frames;
    final line =
        'YouTube frames: $lost of $frames dropped (${percent.toStringAsFixed(1)} %) in the last '
        '${now.difference(_lastStatsTime).inSeconds} s (${_playbackContext()}; ${_statsText(message)})';
    _lastStatsTime = now;
    if (percent >= 1) {
      appLogger.i(line);
    } else {
      appLogger.d(line);
    }
  }

  DateTime _lastStatsTime = DateTime.now();

  void _resetAuto() {
    _autoPending = null;
    _autoHeld = null;
    _autoFrom = null;
    _autoFallback = null;
    _autoPausedUntil = DateTime(0);
    _autoFailures = 0;
    _stalls.clear();
    _autoSmoothSince = DateTime.now();
    _autoExpectBuffering(const Duration(seconds: 8), why: 'after the start');
  }

  void _autoExpectBuffering(Duration d, {required String why}) {
    final until = DateTime.now().add(d);
    if (until.isAfter(_autoBufferOkUntil)) _autoBufferOkUntil = until;
    _expectWhy = why;
    _autoSmoothSince = DateTime.now();
  }

  List<String> get _levelsByHeight =>
      _qualities.where(_levelHeights.containsKey).toList()
        ..sort((a, b) => _levelHeights[a]!.compareTo(_levelHeights[b]!));

  /// The smallest level that fills the screen (the player is full screen).
  String? _autoTarget() {
    final levels = _levelsByHeight;
    if (levels.isEmpty || !mounted) return null;
    final media = MediaQuery.of(context);
    final screen = media.size.height * media.devicePixelRatio;
    for (final q in levels) {
      if (_levelHeights[q]! >= screen * 0.9) return q;
    }
    return levels.last;
  }

  /// Fork: rough data rate a level needs (Mbit/s at 60 fps, AV1/VP9).
  static const _levelMbps = {
    'hd720': 4.0,
    'hd1080': 7.0,
    'hd1440': 13.0,
    'hd2160': 26.0,
    'hd2880': 40.0,
    'highres': 60.0,
  };

  DateTime _autoRaisedAt = DateTime(0);

  /// Fork: [_levelMbps] is for 60 fps; a video at 30 fps or less needs
  /// about 60 % of that, so it can go straight to the higher level instead
  /// of one step now and one later.
  double get _fpsFactor {
    final nerd = _stats?['nerd'];
    final raw = nerd is Map ? nerd['resolution']?.toString() : null;
    final fps = int.tryParse(RegExp(r'@(\d+)').firstMatch(raw ?? '')?.group(1) ?? '');
    return fps != null && fps > 0 && fps <= 30 ? 0.6 : 1.0;
  }

  /// The picture's height as a level (a wide film by its width).
  int? get _shownHeight {
    final m = RegExp(r'^(\d+)x(\d+)$').firstMatch('${_stats?['size'] ?? ''}');
    if (m == null) return null;
    final w = int.parse(m.group(1)!);
    final h = int.parse(m.group(2)!);
    if (w == 0 || h == 0) return null;
    return math.max(h, (w * 9 / 16).round());
  }

  double? get _bufferAhead => (_stats?['ahead'] as num?)?.toDouble();

  /// YouTube's measured bandwidth in Mbit/s ("21324 Kbps").
  double? get _bandwidthMbps {
    final nerd = _stats?['nerd'];
    final raw = nerd is Map ? nerd['bandwidth_kbps']?.toString() : null;
    final kbps = raw == null ? null : double.tryParse(RegExp(r'[\d.]+').firstMatch(raw)?.group(0) ?? '');
    return kbps == null ? null : kbps / 1000;
  }

  /// Hands the choice back to YouTube ([giveUp]: for the rest of the video).
  void _autoRelease(String why, {bool giveUp = true}) {
    if (_autoHeld == null) return;
    final from = giveUp ? _autoFrom : null;
    appLogger.d(
      from == null
          ? 'YouTube auto quality: $why at $_autoHeld, back to YouTube\'s choice'
          : 'YouTube auto quality: $why at $_autoHeld, back to $from',
    );
    _autoHeld = null;
    _autoFrom = null;
    _autoFallback = from;
    if (giveUp) {
      final wait = Duration(minutes: 2 << math.min(_autoFailures, 3));
      _autoFailures++;
      _autoPausedUntil = DateTime.now().add(wait);
      appLogger.d('YouTube auto quality: may raise again in ${wait.inMinutes} min');
    }
    _stalls.clear();
    _send({
      'cmd': 'frame',
      'msg': {'plezy': 'quality', 'q': from ?? 'auto'},
    });
  }

  void _autoTick() {
    // Fork: the mini player keeps the level: a switch down there, and up
    // again after expanding, would each pause to load.
    if (_wantedQuality != 'auto' || _audioOnly || _minimized || _inPip || _state != 1) return;
    if (DateTime.now().isBefore(_autoPausedUntil)) return;
    if (_panelPin != null) return;
    // Fork: the level held after a stall goes back to YouTube's choice once
    // the wait is over.
    if (_autoFallback != null) {
      _autoPending = () {
        appLogger.d('YouTube auto quality: $_autoFallback held long enough, back to YouTube\'s choice');
        _autoFallback = null;
        _send({
          'cmd': 'frame',
          'msg': {'plezy': 'quality', 'q': 'auto'},
        });
      };
      return;
    }
    // Fork: no raise while another window (a game) is in front: a change
    // empties the buffer, and the PC is busy with the other app.
    if (_settings.raiseQualityOnlyWhenActive && WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
      return;
    }
    final target = _autoTarget();
    // Fork: what is really shown counts: YouTube's reported level can lag
    // behind its own switch (it said 1080p while 2160p played, and a
    // "step up" to 1440p was really a step down).
    final reported = _levelHeights[_quality];
    final shown = _shownHeight;
    final now = reported == null ? shown : (shown == null ? reported : math.max(reported, shown));
    if (target == null || now == null || now >= _levelHeights[target]!) return;
    if (DateTime.now().difference(_autoSmoothSince) < const Duration(seconds: 15)) return;
    // Fork: only with a full buffer and a line fast enough (with room to
    // spare, and for the playback speed): a change starts loading anew, and
    // a held level can't drop by itself. Every change pauses briefly, so it
    // goes straight to the highest level the line carries, up to the
    // screen's, instead of one step at a time.
    final ahead = _bufferAhead;
    if (ahead != null && ahead < 15) return;
    final have = _bandwidthMbps;
    String? up;
    for (final q in _levelsByHeight) {
      final h = _levelHeights[q]!;
      if (h <= now || h > _levelHeights[target]!) continue;
      final need = _levelMbps[q];
      if (need != null && have != null && have < need * _fpsFactor * _rate * 1.5) break;
      up = q;
    }
    if (up == null) return;
    final from = _levelHeights.entries.where((e) => e.value == now).map((e) => e.key).firstOrNull;
    final raise = up;
    // Fork: below 1080p the picture is poor enough that a raise is worth
    // the short pause at once; from 1080p up it waits.
    final urgent = now < 1080;
    if (!urgent && _autoPending == null) {
      appLogger.d('YouTube auto quality: $raise possible, waits for a pause or seek');
    }
    _autoPending = () {
      _autoHeld = raise;
      _autoFrom = from;
      _autoRaisedAt = DateTime.now();
      _autoExpectBuffering(const Duration(seconds: 6), why: 'after a quality change');
      appLogger.i('YouTube auto quality: $_quality -> $raise (screen fits $target)');
      _send({
        'cmd': 'frame',
        'msg': {'plezy': 'quality', 'q': raise},
      });
    };
    if (urgent) _runAutoPending();
  }

  /// Fork: a quality switch Plezy makes empties the buffer and pauses to
  /// load. Unless it is needed (a stall, or a picture below 1080p), it waits
  /// for a moment where that pause doesn't show: the user pausing or seeking.
  void Function()? _autoPending;

  void _runAutoPending() {
    final pending = _autoPending;
    _autoPending = null;
    if (pending != null && _wantedQuality == 'auto' && !_audioOnly) pending();
  }

  void _onBuffering() {
    final now = DateTime.now();
    if (now.isAfter(_autoBufferOkUntil)) _autoPending = null;
    _autoSmoothSince = now;
    if (now.isBefore(_autoBufferOkUntil)) return;
    _stalls
      ..add(now)
      ..removeWhere((t) => now.difference(t) > const Duration(minutes: 1));
    // Fork: one real stall at a raised level is enough. A pause with plenty
    // still buffered is no sign of a slow line (YouTube pauses briefly at
    // times anyway), so it doesn't count.
    final ahead = _bufferAhead;
    if (ahead != null && ahead >= 5) return;
    if (_wantedQuality == 'auto' && _autoHeld != null) _autoRelease('stalled');
  }

  void _applyQuality(String quality) {
    _send({
      'cmd': 'frame',
      'msg': {'plezy': 'quality', 'q': quality},
    });
    setState(() => _quality = quality);
  }

  void _selectQuality(String quality) {
    // Fork: the active choice again (also when a closing menu hands it
    // back) changes nothing; re-sent, "Auto" made YouTube start over low.
    if (quality == _wantedQuality && !_audioOnly) return;
    _wantedQuality = quality;
    unawaited(_settings.setPreferredQuality(quality));
    if (_audioOnly) _audioOnlyOverride = false;
    _resetAuto();
    _applyQuality(quality);
  }

  /// Fork: 0 toggles audio only for this video, 1 "always for this channel".
  void _selectAudioOnly(int choice) {
    final channelId = _video.channelId;
    if (choice == 1) {
      final always = _settings.isAudioOnlyChannel(channelId);
      unawaited(_settings.setAudioOnlyChannel(channelId, !always));
      _setAudioOnly(!always);
      return;
    }
    _setAudioOnly(!_audioOnly);
  }

  void _setAudioOnly(bool on) {
    setState(() => _audioOnlyOverride = on);
    if (_qualities.isNotEmpty) {
      final want = on ? 'tiny' : _wantedQuality;
      _applyQuality(want == 'auto' ? 'auto' : _pickQuality(_qualities, want));
    }
  }

  /// [wanted] if offered, else the best level below it, else the lowest.
  static String _pickQuality(List<String> levels, String wanted) {
    if (levels.contains(wanted)) return wanted;
    const order = ['highres', 'hd2880', 'hd2160', 'hd1440', 'hd1080', 'hd720', 'large', 'medium', 'small', 'tiny'];
    final wantedRank = order.indexOf(wanted);
    for (final q in order.skip(wantedRank < 0 ? 0 : wantedRank)) {
      if (levels.contains(q)) return q;
    }
    return levels.last;
  }

  /// Badge text: YouTube's label of what is playing (1080p60, 2160p60 HDR,
  /// 1080p Premium), else the plain resolution.
  String _badgeLabel() {
    final label = _currentQualityLabel.trim();
    if (label.isNotEmpty) return label;
    final name = _qualityNames[_quality];
    if (name != null) return name;
    final short = YtStrings.qualityShort(_quality);
    return short.isEmpty ? YtStrings.qualityAuto : short;
  }

  static bool _listEquals(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  // ---- Captions and audio tracks ----

  void _onTracks(Object? cc, Object? audio) {
    final signature = jsonEncode([cc, audio]);
    if (signature == _trackSignature) return;
    _trackSignature = signature;
    final ccMap = cc is Map ? cc : const {};
    final audioMap = audio is Map ? audio : const {};
    final current = ccMap['current'];
    _frameReady = true;
    final frameTracks = [
      for (final t in (ccMap['tracks'] as List? ?? const []))
        if (t is Map)
          (code: t['code'] as String? ?? '', name: t['name'] as String? ?? '', kind: t['kind'] as String? ?? ''),
    ];
    final frameTranslations = [
      for (final l in (ccMap['translations'] as List? ?? const []))
        if (l is Map) (code: l['code'] as String? ?? '', name: l['name'] as String? ?? ''),
    ];
    setState(() {
      if (frameTracks.isNotEmpty) _ccTracks = frameTracks;
      if (frameTracks.isNotEmpty) {
        _ccCurrent = current is Map
            ? (
                code: current['code'] as String? ?? '',
                kind: current['kind'] as String? ?? '',
                tr: current['tr'] as String?,
              )
            : null;
      }
      if (frameTranslations.isNotEmpty) _ccTranslations = frameTranslations;
      _audioTracks = [
        for (final t in (audioMap['tracks'] as List? ?? const []))
          if (t is Map) (name: t['name'] as String? ?? '', id: t['id'] as String? ?? ''),
      ];
      _audioCurrent = (audioMap['current'] as num?)?.toInt() ?? -1;
    });
    if (!_audioApplied && _audioTracks.length > 1) {
      _audioApplied = true;
      _applyAudioPreference();
    }
    _maybeApplyCaptions();
  }

  void _maybeApplyCaptions() {
    if (_ccApplied || !_frameReady || _ccTracks.isEmpty) return;
    _ccApplied = true;
    _applyCaptionPreference();
  }

  static bool _sameLanguage(String a, String b) =>
      a.toLowerCase().split(RegExp('[-_.]')).first == b.toLowerCase().split(RegExp('[-_.]')).first;

  void _sendCaptions({int? index, String? translate}) {
    final track = index != null && index >= 0 && index < _ccTracks.length ? _ccTracks[index] : null;
    _send({
      'cmd': 'frame',
      'msg': {
        'plezy': 'cc',
        'off': track == null,
        if (track != null) 'code': track.code,
        if (track != null) 'kind': track.kind,
        'tr': ?translate,
      },
    });
    if (track == null) {
      setState(() => _ccCurrent = null);
    } else {
      setState(() => _ccCurrent = (code: track.code, kind: track.kind, tr: translate));
    }
  }

  /// Creator captions in the preferred language, else auto-generated ones,
  /// else (if allowed) a translation, else none.
  void _applyCaptionPreference() {
    final s = _settings;
    // Fork: captions remembered for this channel win over the general ones.
    final channel = s.channelCaptions(_video.channelId);
    if (channel == 'off' || (channel == null && !s.captionsEnabled)) {
      _sendCaptions();
      return;
    }
    final lang = channel ?? s.captionsLanguage;
    var index = _ccTracks.indexWhere((t) => _sameLanguage(t.code, lang) && t.kind != 'asr');
    if (index < 0 && s.captionsAllowAuto) index = _ccTracks.indexWhere((t) => _sameLanguage(t.code, lang));
    if (index >= 0) {
      _sendCaptions(index: index);
      return;
    }
    if (s.captionsTranslate && _ccTranslations.any((l) => _sameLanguage(l.code, lang))) {
      _sendCaptions(index: _baseTrackForTranslation(), translate: lang);
      return;
    }
    _sendCaptions();
  }

  int _baseTrackForTranslation() {
    final creator = _ccTracks.indexWhere((t) => t.kind != 'asr');
    return creator >= 0 ? creator : 0;
  }

  void _selectCaptions(int choice) {
    final channelId = _video.channelId;
    final perChannel = _settings.channelCaptions(channelId) != null;
    if (choice == -3) {
      // Fork: "Always for this channel": keep what is showing now, or off.
      final current = _ccCurrent;
      unawaited(
        _settings.setChannelCaptions(
          channelId,
          perChannel ? null : (current == null ? 'off' : (current.tr ?? current.code.split('-').first)),
        ),
      );
      return;
    }
    if (choice == -1) {
      _sendCaptions();
      setState(() => _ccCurrent = null);
      unawaited(perChannel ? _settings.setChannelCaptions(channelId, 'off') : _settings.setCaptions(enabled: false));
    } else if (choice == -2) {
      unawaited(_pickTranslation());
    } else if (choice >= 0 && choice < _ccTracks.length) {
      final track = _ccTracks[choice];
      _sendCaptions(index: choice);
      final language = track.code.split('-').first;
      unawaited(
        perChannel
            ? _settings.setChannelCaptions(channelId, language)
            : _settings.setCaptions(enabled: true, language: language),
      );
    }
  }

  Future<void> _pickTranslation() async {
    if (_ccTranslations.isEmpty || _ccTracks.isEmpty) return;
    final picked = await showDialog<String>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text(YtStrings.autoTranslate),
        children: [
          SizedBox(
            width: 360,
            height: 420,
            child: ListView(
              children: [
                for (final l in _ccTranslations)
                  SimpleDialogOption(onPressed: () => Navigator.of(context).pop(l.code), child: Text(l.name)),
              ],
            ),
          ),
        ],
      ),
    );
    if (picked == null || !mounted) return;
    _sendCaptions(index: _baseTrackForTranslation(), translate: picked);
    if (_settings.channelCaptions(_video.channelId) != null) {
      unawaited(_settings.setChannelCaptions(_video.channelId, picked));
    } else {
      unawaited(_settings.setCaptions(enabled: true, language: picked, translate: true));
    }
    _focusNode.requestFocus();
  }

  /// The creator's original audio by default, not an AI dub.
  void _applyAudioPreference() {
    final pref = _settings.audioLanguage;
    final index = pref == 'original'
        ? _audioTracks.indexWhere((t) => t.name.toLowerCase().contains('original'))
        : _audioTracks.indexWhere((t) => _sameLanguage(t.id, pref));
    if (index >= 0 && index != _audioCurrent) _selectAudio(index, remember: false);
  }

  void _selectAudio(int index, {bool remember = true}) {
    if (index < 0 || index >= _audioTracks.length) return;
    _send({
      'cmd': 'frame',
      'msg': {'plezy': 'audio', 'index': index},
    });
    setState(() => _audioCurrent = index);
    if (remember) {
      final track = _audioTracks[index];
      final original = track.name.toLowerCase().contains('original');
      unawaited(_settings.setAudioLanguage(original ? 'original' : track.id.split('.').first));
    }
  }

  String _captionLabel(({String code, String name, String kind}) track) {
    if (track.kind == 'asr' && !track.name.toLowerCase().contains('auto')) {
      return '${track.name} (${YtStrings.autoGenerated})';
    }
    return track.name;
  }

  List<Timer> _fullscreenPlays = const [];

  Future<void> _toggleFullscreen() async {
    if (!_hasFullscreen) return;
    // Changing the window style briefly hides the WebView, and YouTube
    // pauses on that; resume when it was playing.
    final wasPlaying = _playing;
    final manager = FullscreenStateManager();
    final next = !manager.isFullscreen;
    if (next) {
      await manager.enterFullscreen();
    } else {
      await manager.exitFullscreen();
    }
    if (!mounted) return;
    setState(() {
      _fullscreen = next;
      _enteredFullscreen = next;
    });
    if (wasPlaying) {
      // Fork: as timers, so a pause in the meantime cancels them.
      for (final t in _fullscreenPlays) {
        t.cancel();
      }
      _fullscreenPlays = [
        for (final delay in const [Duration(milliseconds: 350), Duration(milliseconds: 1200)])
          Timer(delay, () {
            if (mounted && !_playing) _send({'cmd': 'play'});
          }),
      ];
    }
  }

  bool _show(String id) => _settings.showButton(id);

  void _togglePanel(_SidePanel panel) => _setPanel(_panel == panel ? _SidePanel.none : panel);

  void _setPanel(_SidePanel panel) {
    final opening = _panel == _SidePanel.none && panel != _SidePanel.none;
    final closing = _panel != _SidePanel.none && panel == _SidePanel.none;
    setState(() => _panel = panel);
    if (opening) _pinForPanel();
    if (closing) _unpinAfterPanel();
  }

  // Fork: a side panel makes the video smaller, and YouTube then picks a
  // lower quality, which pauses to load anew. While a panel is open, "Auto"
  // keeps the level that plays; closing it hands back.
  String? _panelPin;

  void _pinForPanel() {
    // Fork: the embedded player keeps its size (see the player page), so
    // only YouTube's own watch page needs the pin.
    if (!_onWatchPage || _wantedQuality != 'auto' || _audioOnly) return;
    final shown = _shownHeight ?? _levelHeights[_quality];
    if (shown == null) return;
    String? pin;
    for (final q in _levelsByHeight) {
      if (_levelHeights[q]! <= shown) pin = q;
    }
    if (pin == null) return;
    _panelPin = pin;
    _send({
      'cmd': 'frame',
      'msg': {'plezy': 'quality', 'q': pin},
    });
  }

  // Fork: "Smooth playback while gaming" applies at once, also mid-video.
  late bool _smoothGaming;
  bool get _wantsBoost => (_state == 1 || _state == 3) && _settings.smoothWhileGaming;

  void _onSettingsChanged() {
    if (_settings.smoothWhileGaming == _smoothGaming) return;
    _smoothGaming = _settings.smoothWhileGaming;
    unawaited(_host.setPlaybackBoost(_wantsBoost));
  }

  void _unpinAfterPanel() {
    if (_panelPin == null) return;
    _panelPin = null;
    if (_wantedQuality != 'auto' || _audioOnly) return;
    _send({
      'cmd': 'frame',
      'msg': {'plezy': 'quality', 'q': _autoHeld ?? _autoFallback ?? 'auto'},
    });
  }

  /// Fork: closes the side panel and puts the selection back on the
  /// controls (the panel's controls go away with it).
  void _closePanelToControls() {
    _setPanel(_SidePanel.none);
    _showControls();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _playFocus.context != null) _playFocus.requestFocus();
    });
  }

  /// Fork: plays [queue] from [startIndex] in the open player.
  void _replaceQueue(
    List<YouTubeVideo> queue,
    int startIndex, {
    required bool fromWatchlist,
    bool fromPlaylist = false,
  }) {
    _syncHistory();
    _saveProgress(flush: true);
    // No rebuild between the two: the screen never sees the new queue with
    // the old position.
    _queue
      ..clear()
      ..addAll(queue);
    _fromWatchlist = fromWatchlist;
    _fromPlaylist = fromPlaylist;
    _playIndex(startIndex.clamp(0, queue.length - 1), saveCurrent: false);
  }

  /// Plays [video] now, right after the current one in the queue.
  void _playNow(YouTubeVideo video) {
    final existing = _queue.indexWhere((v) => v.id == video.id);
    if (existing == _index) return;
    if (existing >= 0) {
      _playIndex(existing);
      return;
    }
    _queue.insert(_index + 1, video);
    _playIndex(_index + 1);
  }

  void _removeFromQueue(int i) {
    if (i == _index || i < 0 || i >= _queue.length) return;
    final removed = _queue[i];
    setState(() {
      _queue.removeAt(i);
      if (i < _index) _index -= 1;
    });
    if (_fromWatchlist) unawaited(YouTubeWatchlist.instance.remove(removed.id));
  }

  /// [newIndex] is already adjusted for the removed item (onReorderItem).
  void _reorderQueue(int oldIndex, int newIndex) {
    if (oldIndex == newIndex) return;
    final currentId = _video.id;
    setState(() {
      final item = _queue.removeAt(oldIndex);
      _queue.insert(newIndex, item);
      _index = _queue.indexWhere((v) => v.id == currentId);
    });
    unawaited(YouTubeWatchlist.instance.setOrder([for (final v in _queue) v.id]));
  }

  void _enqueue(YouTubeVideo video, {required bool next}) {
    if (video.id == _video.id) return;
    setState(() {
      final existing = _queue.indexWhere((v) => v.id == video.id);
      if (existing >= 0) {
        _queue.removeAt(existing);
        if (existing < _index) _index -= 1;
      }
      _queue.insert(next ? _index + 1 : _queue.length, video);
    });
    if (_fromWatchlist) unawaited(YouTubeWatchlist.instance.add(video));
  }

  /// Adds [video] to the end of the queue and to the watchlist.
  void _addToQueue(YouTubeVideo video) {
    if (_queue.any((v) => v.id == video.id)) return;
    setState(() => _queue.add(video));
    unawaited(YouTubeWatchlist.instance.add(video));
  }

  Future<void> _openChannel({String? channelId, String? channelTitle}) async {
    // Fork: the video keeps playing in the mini player while the channel
    // page is open, and comes back full size when you return. Without a
    // minimizable route the native view is only hidden.
    final playerRoute = ModalRoute.of(context);
    var canMinimize = playerRoute is MinimizableRoute && !_minimized;
    if (canMinimize && Platform.isAndroid) {
      // Fork: a playing video floats meanwhile.
      canMinimize = _playing && await _float();
      if (!mounted) return;
    } else if (canMinimize) {
      _minimize();
    }
    if (!canMinimize) unawaited(_host.setVisible(false));
    final picked = await Navigator.of(context).push<YouTubeVideo>(
      ytRoute(
        'channel',
        (_) => YouTubeChannelScreen(
          channelId: channelId ?? _video.channelId,
          channelTitle: channelTitle ?? _video.channelTitle,
          returnPickedVideo: true,
        ),
      ),
    );
    if (!mounted) return;
    if (canMinimize) {
      // Still minimized unless the mini player's expand already brought it back.
      final leftElsewhere = playerRoute is MinimizableRoute && playerRoute.staysMinimized;
      if (_minimized && !(leftElsewhere && picked == null)) _expand();
    } else {
      unawaited(_host.setVisible(true));
      _focusNode.requestFocus();
    }
    if (picked != null) _playNow(picked);
  }

  // ---- Fork: YouTube links in the description and comments ----

  /// A start for the next video loaded (a link's t=), instead of the kept one.
  double? _startOverride;

  /// Fork: the video started at a given time (a link's t=, a phone): the
  /// account's position doesn't move it.
  bool _explicitStart = false;

  double _takeStart() {
    final start = _startOverride;
    _startOverride = null;
    _explicitStart = start != null;
    return start ?? _settings.resumePosition(_video.id) ?? 0;
  }

  void _openLinkedVideo(String id, double start) {
    if (id == _video.id) {
      if (start > 0) _seek(start);
      return;
    }
    _startOverride = start > 0 ? start : null;
    _setPanel(_SidePanel.none);
    _playNow(
      YouTubeVideo(
        id: id,
        title: '',
        channelId: '',
        channelTitle: '',
        thumbnailUrl: 'https://i.ytimg.com/vi/$id/hqdefault.jpg',
        publishedAt: DateTime.now(),
        publishedKnown: false,
        viewCount: 0,
        isShort: false,
      ),
    );
  }

  Future<void> _openLinkedChannel(String link) async {
    final channel = await YouTubeChannels.instance.resolve(link);
    if (!mounted) return;
    if (channel == null) {
      _snack(YtStrings.channelNotFound);
      return;
    }
    await _openChannel(channelId: channel.id, channelTitle: channel.title);
  }

  /// With the setting on, the video goes into the account's YouTube history
  /// once it was watched for at least 30 seconds (or to the end).
  DateTime _lastHistorySync = DateTime.now();

  /// The video the account heard about already.
  String? _historySentFor;

  /// Seconds of the current video that really played here.
  double _watchedSeconds = 0;
  String? _watchedId;

  void _countWatched(double before) {
    if (_watchedId != _video.id) {
      _watchedId = _video.id;
      _watchedSeconds = 0;
    }
    final step = _position - before;
    // More than that is a jump.
    if (_playing && step > 0 && step < 5) _watchedSeconds += step;
  }

  void _syncHistory({bool ended = false}) {
    _lastHistorySync = DateTime.now();
    if (!_settings.syncHistory) return;
    if (!ended && _position < 30) return;
    final position = ended && _duration > 10 ? _duration - 5 : _position;
    _historySentFor = _video.id;
    YouTubeWebView.addToHistory(_video.id, position, ended: ended);
  }

  /// Fork: out of sight (another app, screen off): the app may be closed from
  /// there without another word, so what was watched is kept and sent now.
  AppLifecycleListener? _appLifecycle;

  void _onAppHidden() {
    _saveProgress(flush: true);
    if (_playing) _syncHistory();
  }

  /// Fork: the video starts at once from the position kept here; if the
  /// account (another device) got further, it jumps there when that answer
  /// comes in, as long as little was watched here yet.
  Future<void> _catchUpFromAccount() async {
    final id = _video.id;
    if (!_settings.syncHistory || _explicitStart) return;
    // Fork: a video watched to the end here is being watched again: it
    // starts at the beginning, whatever the account says.
    if ((_settings.progressFraction(id) ?? 0) >= 0.95) return;
    _seekedByUser = false;
    final changed = await YouTubeWebView.syncAccountProgress();
    // Fork: a seek of the user's own (back to the start, too) wins.
    if (changed == 0 || !mounted || _video.id != id || _seekedByUser) return;
    final at = _settings.resumePosition(id);
    if (at == null || at < _position + 15 || _position > 90) return;
    _seek(at);
    _snack(YtStrings.resumedFromAccount(_formatTime(at)));
  }

  /// Remembers where the current video is, so it resumes there next time.
  void _saveProgress({bool flush = false}) {
    if (_duration <= 0 || _position <= 0) return;
    _lastProgressSave = DateTime.now();
    unawaited(_settings.saveProgress(_video.id, _position, _duration, flush: flush));
  }

  /// [saveCurrent] false: the current video was saved already (the queue
  /// it belonged to was just replaced, see [_replaceQueue]).
  void _playIndex(int index, {bool saveCurrent = true}) {
    if (index < 0 || index >= _queue.length) return;
    if (saveCurrent) {
      _syncHistory();
      _saveProgress(flush: true);
    }
    setState(() {
      _index = index;
      _position = 0;
      _duration = 0;
      _buffered = 0;
      _errorCode = null;
      _toastSegment = null;
      _qualities = const [];
      _ccTracks = const [];
      _ccCurrent = null;
      _ccTranslations = const [];
      _audioTracks = const [];
      _audioCurrent = -1;
      _ccApplied = false;
      _frameReady = false;
      _audioApplied = false;
      _trackSignature = '';
      _qualityNames = const {};
      _currentQualityLabel = '';
      _qualityApplied = false;
      _audioOnlyOverride = null;
      _endCards = const [];
    });
    _resetAuto();
    _watchTried = false;
    unawaited(YouTubeSettings.instance.markOpened(_video.id, _video.channelId));
    unawaited(YouTubeSettings.instance.setLastVideo(_video.toJson()));
    _showPoster();
    if (_onWatchPage) {
      // Fork: each video tries the embedded player first again.
      unawaited(_reopenPlayerPage());
    } else {
      _send({'cmd': 'load', 'id': _video.id, 't': _takeStart()});
    }
    unawaited(_catchUpFromAccount());
    _expectPlayback(const Duration(seconds: 8));
    unawaited(_loadMeta());
    _showControls();
    _playerChanged();
  }

  // ---- Fork: commands from the YouTube apps (cast screen) ----

  /// [queue] with the videos already known here kept (their titles and
  /// channels), as the phone only names the videos.
  List<YouTubeVideo> _castMerge(List<YouTubeVideo> queue) {
    final known = {for (final v in _queue) v.id: v};
    return [for (final v in queue) (v.title.isEmpty ? known[v.id] : null) ?? v];
  }

  void _castLoad(List<YouTubeVideo> queue, int index, double? start) {
    final merged = _castMerge(queue);
    if (merged[index].id == _video.id) {
      // The video on screen: only the queue around it changes.
      setState(() {
        _queue
          ..clear()
          ..addAll(merged);
        _index = index;
        _fromWatchlist = false;
        _fromPlaylist = false;
      });
      if (start != null && (start - _position).abs() > 3) {
        _seek(start);
      } else if (_state == 0) {
        _seek(0);
      }
      _castPlay();
    } else {
      _startOverride = start;
      _replaceQueue(merged, index, fromWatchlist: false);
    }
    // A page opened from the player (a channel) closes: the cast video shows.
    final route = ModalRoute.of(context);
    if (!_minimized && route != null && route.isActive && !route.isCurrent) {
      Navigator.of(context).popUntil((r) => r == route);
    }
    _expand();
  }

  bool _castSetQueue(List<YouTubeVideo> queue, int? index) {
    final merged = _castMerge(queue);
    final i = index != null && index >= 0 && index < merged.length && merged[index].id == _video.id
        ? index
        : merged.indexWhere((v) => v.id == _video.id);
    if (i < 0) return false;
    setState(() {
      _queue
        ..clear()
        ..addAll(merged);
      _index = i;
    });
    return true;
  }

  void _castPlay() {
    if (!_playing) _togglePlay();
  }

  void _castVolume(int volume, {required bool muted}) {
    if (muted) {
      if (!_muted) _toggleMute();
      return;
    }
    final v = volume.clamp(0, 100);
    if (v != math.min(_volume, 100)) {
      _setVolume(v);
    } else if (_muted) {
      _toggleMute();
    }
  }

  void _castNext() {
    if (_index < _queue.length - 1) _playIndex(_index + 1);
  }

  void _castPrevious() {
    if (_index > 0) {
      _playIndex(_index - 1);
    } else {
      _seek(0);
    }
  }

  void _castRate(double rate) {
    _applyRate(rate);
    setState(() => _rate = rate);
  }

  void _castRefresh() => setState(() {});

  void _updateDiscord() {
    if (!DiscordRPCService.isAvailable) return;
    unawaited(
      DiscordRPCService.instance.setYouTubePresence(
        title: DeArrow.instance.titleFor(_video),
        channel: _video.channelTitle,
        thumbnailUrl: 'https://i.ytimg.com/vi/${_video.id}/hqdefault.jpg',
        position: Duration(milliseconds: (_position * 1000).round()),
        duration: _duration > 0 ? Duration(milliseconds: (_duration * 1000).round()) : null,
        playing: _state == 1,
        speed: _rate,
      ),
    );
  }

  // ---- Sleep timer ----

  void _setSleep(int minutes) {
    _sleepTimer?.cancel();
    setState(() {
      _sleepAfterVideo = minutes == -1;
      _sleepAt = minutes > 0 ? DateTime.now().add(Duration(minutes: minutes)) : null;
    });
    if (minutes > 0) {
      _sleepTimer = Timer(Duration(minutes: minutes), () {
        if (!mounted) return;
        _send({'cmd': 'pause'});
        setState(() => _sleepAt = null);
        _snack(YtStrings.sleepDone);
      });
    }
  }

  String? get _sleepLabel {
    if (_sleepAfterVideo) return YtStrings.sleepActiveEnd;
    final at = _sleepAt;
    if (at == null) return null;
    final left = at.difference(DateTime.now());
    return YtStrings.sleepActive(_formatTime(left.inSeconds.toDouble().clamp(0, 86400)));
  }

  void _onEnded() {
    // Fork: the end is the end. The last reported position can lag far
    // behind (the page reports rarely while the window is hidden or
    // minimized); the saves that follow (video change, closing) used it and
    // turned a finished video back into a third watched.
    if (_duration > 0) {
      _position = _duration;
      unawaited(_settings.saveProgress(_video.id, _duration, _duration, flush: true));
    }
    // Watched to the end on the account too (also when sleep stops here).
    _syncHistory(ended: true);
    if (_sleepAfterVideo && _minimized) {
      // Finished all the same: off the watchlist before the bar closes.
      unawaited(YouTubeWatchlist.instance.remove(_video.id));
      _stopMinimized();
      return;
    }
    if (_sleepAfterVideo) {
      unawaited(YouTubeWatchlist.instance.remove(_video.id));
      setState(() => _sleepAfterVideo = false);
      _showControls(autoHide: false);
      _snack(YtStrings.sleepDone);
      return;
    }
    unawaited(YouTubeWatchlist.instance.remove(_video.id));
    if (_index < _queue.length - 1) {
      _playIndex(_index + 1);
    } else if (_minimized) {
      // Nothing next and nobody looking: the mini player closes.
      _stopMinimized();
    } else {
      _showControls(autoHide: false);
    }
  }

  // ---- SponsorBlock ----

  void _checkSegments() {
    if (!_settings.sponsorBlockEnabled || _segments.isEmpty) return;
    SponsorSegment? inside;
    for (final segment in _segments) {
      if (!segment.isHighlight && segment.contains(_position)) {
        inside = segment;
        break;
      }
    }
    if (inside == null) {
      if (_buttonSegment != null) setState(() => _buttonSegment = null);
      return;
    }
    final mode = _settings.segmentMode(inside.category);
    if (mode == SegmentMode.auto && !_handled.contains(inside)) {
      _handled.add(inside);
      _seek(inside.end);
      _showToast(inside);
    } else if (mode == SegmentMode.button && !_handled.contains(inside)) {
      if (_buttonSegment != inside) setState(() => _buttonSegment = inside);
    } else if (_buttonSegment != null) {
      setState(() => _buttonSegment = null);
    }
  }

  void _skipButtonSegment() {
    final segment = _buttonSegment;
    if (segment == null) return;
    _handled.add(segment);
    setState(() => _buttonSegment = null);
    _seek(segment.end);
  }

  void _showToast(SponsorSegment segment) {
    _toastTimer?.cancel();
    setState(() => _toastSegment = segment);
    _toastTimer = Timer(const Duration(seconds: 6), () {
      if (mounted) setState(() => _toastSegment = null);
    });
  }

  void _undoSkip() {
    final segment = _toastSegment;
    if (segment == null) return;
    _toastTimer?.cancel();
    setState(() => _toastSegment = null);
    _seek(segment.start);
  }

  SponsorSegment? get _highlight {
    for (final s in _segments) {
      if (s.isHighlight) return s;
    }
    return null;
  }

  // ---- Rating ----

  /// Fork: rating works with the sign-in with a code or the API with
  /// write access.
  bool get _canRate => YouTubeTvAccount.instance.isSignedIn || _settings.canWrite;

  Future<void> _rateVideo(String rating) async {
    if (!_canRate) {
      _snack(YtStrings.needWriteAccess);
      return;
    }
    final previous = _rating;
    final next = previous == rating ? 'none' : rating;
    setState(() => _rating = next);
    try {
      final tv = YouTubeTvAccount.instance;
      if (tv.isSignedIn) {
        if (!await tv.rate(_video.id, next)) throw StateError('TV rating failed');
      } else {
        await YouTubeService.instance.rate(_video.id, next);
      }
    } catch (e) {
      appLogger.w('YouTube rating failed', error: e);
      if (mounted) setState(() => _rating = previous);
      _snack(YtStrings.ratingFailed);
    }
  }

  int? get _likeCount {
    final base = _info?.likeCount ?? _votes?.likes;
    if (base == null) return null;
    final was = _initialRating == 'like' ? 1 : 0;
    final now = _rating == 'like' ? 1 : 0;
    return base - was + now;
  }

  void _snack(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  // ---- Controls visibility ----

  void _showControls({bool autoHide = true}) {
    if (_inPip) return;
    if (!_controlsVisible) setState(() => _controlsVisible = true);
    if (autoHide) {
      _scheduleHide();
    } else {
      _hideTimer?.cancel();
    }
  }

  void _scheduleHide() {
    _hideTimer?.cancel();
    _hideTimer = Timer(_hideDelay, () {
      if (!mounted || !_playing || _pointerOnControls) return;
      setState(() => _controlsVisible = false);
      // Fork: a control selected with the remote hands focus back to the video.
      if (_focusNode.hasFocus && !_focusNode.hasPrimaryFocus) _focusNode.requestFocus();
    });
  }

  // ---- Keyboard ----

  /// A text field (writing a comment, searching) has the focus: its keys
  /// are text, not player shortcuts.
  static bool get _typing {
    final context = FocusManager.instance.primaryFocus?.context;
    if (context == null) return false;
    return context.widget is EditableText || context.findAncestorWidgetOfExactType<EditableText>() != null;
  }

  /// Fork: the remote on a TV. With the video alone in focus, Left/Right
  /// seek, OK plays or pauses, Up/Down bring up the controls with the play
  /// button selected. While a control is selected the arrows move between
  /// the controls and Back hides them again.
  static final bool _tv = PlatformDetector.isTV();
  final _playFocus = FocusNode(debugLabel: 'youtube_play');

  // Fork: the rows of the controls for Up/Down on a TV, top to bottom.
  final _topZone = FocusNode(debugLabel: 'youtube_top_zone', canRequestFocus: false, skipTraversal: true);
  final _ratingZone = FocusNode(debugLabel: 'youtube_rating_zone', canRequestFocus: false, skipTraversal: true);
  final _timelineFocus = FocusNode(debugLabel: 'youtube_timeline');
  final _barZone = FocusNode(debugLabel: 'youtube_bar_zone', canRequestFocus: false, skipTraversal: true);

  /// Up goes bottom bar, timeline, like/dislike, top bar; Down back.
  KeyEventResult _moveRow(int step) {
    final current = FocusManager.instance.primaryFocus;
    if (current == null) return KeyEventResult.ignored;
    bool inZone(FocusNode zone) => current == zone || current.ancestors.contains(zone);
    final zones = [_topZone, _ratingZone, _timelineFocus, _barZone];
    final at = zones.indexWhere(inZone);
    if (at < 0) return KeyEventResult.ignored;
    for (var i = at + step; i >= 0 && i < zones.length; i += step) {
      final zone = zones[i];
      if (zone.context == null) continue;
      if (zone == _timelineFocus) {
        if (!_timelineFocus.canRequestFocus) continue;
        _timelineFocus.requestFocus();
        return KeyEventResult.handled;
      }
      if (zone == _barZone && _playFocus.context != null) {
        _playFocus.requestFocus();
        return KeyEventResult.handled;
      }
      // The control straight above or below.
      final x = current.rect.center.dx;
      FocusNode? best;
      for (final n in zone.traversalDescendants) {
        if (!n.canRequestFocus || n.context == null) continue;
        if (best == null || (n.rect.center.dx - x).abs() < (best.rect.center.dx - x).abs()) best = n;
      }
      if (best == null) continue;
      best.requestFocus();
      return KeyEventResult.handled;
    }
    // Already at the top or bottom row: stay.
    return KeyEventResult.handled;
  }

  /// Left/Right on the selected timeline seek 10 seconds.
  KeyEventResult _onTimelineKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.arrowLeft || key == LogicalKeyboardKey.arrowRight) {
      _seekBy(key == LogicalKeyboardKey.arrowRight ? 10 : -10);
      _scheduleHide();
      return KeyEventResult.handled;
    }
    if (key.isSelectKey && event is KeyDownEvent) {
      _togglePlay();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  KeyEventResult? _onTvKey(FocusNode node, KeyEvent event) {
    final key = event.logicalKey;
    final onVideo = node.hasPrimaryFocus;
    // Fork: Back closes an open side panel (description, comments, queue,
    // channel) first, wherever the selection is.
    if (key.isBackKey && _panel != _SidePanel.none) {
      return handleBackKeyAction(event, _closePanelToControls);
    }
    if (!onVideo) {
      if (key.isBackKey) {
        return handleBackKeyAction(event, () {
          _hideTimer?.cancel();
          setState(() => _controlsVisible = false);
          _focusNode.requestFocus();
        });
      }
      // Moving around the controls keeps them up.
      if (event is KeyDownEvent || event is KeyRepeatEvent) {
        _scheduleHide();
        if (key == LogicalKeyboardKey.arrowUp) return _moveRow(-1);
        if (key == LogicalKeyboardKey.arrowDown) return _moveRow(1);
      }
      return KeyEventResult.ignored;
    }
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) return null;
    if (key == LogicalKeyboardKey.arrowUp || key == LogicalKeyboardKey.arrowDown) {
      _showControls();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _playFocus.context != null) _playFocus.requestFocus();
      });
      return KeyEventResult.handled;
    }
    // Fork: a skip button (intro, self-promotion, …) is up: OK skips.
    if (key.isSelectKey && event is KeyDownEvent && _buttonSegment != null) {
      _skipButtonSegment();
      return KeyEventResult.handled;
    }
    if (key.isSelectKey && event is KeyDownEvent) {
      _togglePlay();
      _showControls();
      return KeyEventResult.handled;
    }
    return null;
  }

  /// Fork: Left/Right in the bottom bar go to the next control in the row.
  KeyEventResult _onBarKey(FocusNode bar, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    final step = key == LogicalKeyboardKey.arrowRight
        ? 1
        : key == LogicalKeyboardKey.arrowLeft
        ? -1
        : 0;
    if (step == 0) return KeyEventResult.ignored;
    final current = FocusManager.instance.primaryFocus;
    if (current == null) return KeyEventResult.ignored;
    final controls =
        bar.traversalDescendants.where((n) => n.canRequestFocus && n.context != null && n.rect.width > 0).toList()
          ..sort((a, b) => a.rect.left.compareTo(b.rect.left));
    final at = controls.indexWhere((n) => n == current || current.ancestors.contains(n));
    if (at < 0) return KeyEventResult.ignored;
    _scheduleHide();
    final next = at + step;
    // At either end the selection stays put.
    if (next >= 0 && next < controls.length) controls[next].requestFocus();
    return KeyEventResult.handled;
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (_tv && !_typing) {
      final tv = _onTvKey(node, event);
      if (tv != null) return tv;
    }
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) return KeyEventResult.ignored;
    if (_typing) return KeyEventResult.ignored;
    final character = event.character;
    final handled = _handleKey(
      character != null && character.length == 1 && character.trim().isNotEmpty
          ? character
          : (event.logicalKey.keyLabel.length == 1
                ? event.logicalKey.keyLabel.toLowerCase()
                : _keyName(event.logicalKey)),
      shift: HardwareKeyboard.instance.isShiftPressed,
    );
    return handled ? KeyEventResult.handled : KeyEventResult.ignored;
  }

  static String _keyName(LogicalKeyboardKey key) {
    if (key == LogicalKeyboardKey.space) return ' ';
    if (key == LogicalKeyboardKey.arrowLeft) return 'ArrowLeft';
    if (key == LogicalKeyboardKey.arrowRight) return 'ArrowRight';
    if (key == LogicalKeyboardKey.arrowUp) return 'ArrowUp';
    if (key == LogicalKeyboardKey.arrowDown) return 'ArrowDown';
    if (key == LogicalKeyboardKey.escape) return 'Escape';
    return key.keyLabel;
  }

  bool _handleKey(String key, {bool shift = false}) {
    // Digits jump to 0–90 %.
    final digit = int.tryParse(key);
    if (key.length == 1 && digit != null) {
      if (_duration > 0) _seek(_duration * digit / 10);
      _showControls();
      return true;
    }
    if (key == '<' || key == '>') {
      final speeds = YouTubeSettings.speedChoices;
      final i = speeds.indexWhere((s) => s >= _rate - 0.001);
      final next = key == '>' ? math.min(speeds.length - 1, i + 1) : math.max(0, i - 1);
      _setRate(speeds[next]);
      _snack('${_trim(speeds[next])}×');
      return true;
    }
    if ((key == ',' || key == '.') && !_playing) {
      // One frame (assumes 30 fps) while paused.
      _seekBy(key == '.' ? 1 / 30 : -1 / 30);
      return true;
    }
    switch (key.length == 1 ? key.toLowerCase() : key) {
      case ' ' || 'k':
        _togglePlay();
      case 'ArrowLeft' || 'j':
        _seekBy(-10);
      case 'ArrowRight' || 'l':
        _seekBy(10);
      case 'ArrowUp':
        _setVolume(_volume + 5);
      case 'ArrowDown':
        _setVolume(_volume - 5);
      case 'm':
        _toggleMute();
      case 'f':
        unawaited(_toggleFullscreen());
      case 'c':
        if (_settings.isSignedIn) _togglePanel(_SidePanel.comments);
      case 'n':
        if (shift) {
          _playIndex(_index - 1);
        } else {
          _playIndex(_index + 1);
        }
      case 'Escape':
        if (_fullscreen) {
          unawaited(_toggleFullscreen());
        } else {
          Navigator.of(context).maybePop();
        }
      default:
        return false;
    }
    _showControls();
    return true;
  }

  // ---- Mini player ----

  void _minimize() {
    final route = ModalRoute.of(context);
    if (route is! MinimizableRoute || _minimized) return;
    if (_fullscreen) unawaited(_toggleFullscreen());
    _setPanel(_SidePanel.none);
    final mini = _mini ??= _YouTubeMiniSession(this);
    _focusNode.unfocus();
    setState(() => _minimized = true);
    route.minimized = true;
    VideoMiniPlayer.instance.show(mini);
  }

  void _expand() {
    if (!mounted || !_minimized) return;
    final route = ModalRoute.of(context);
    if (route is MinimizableRoute) {
      // Pages opened while minimized sit above the player: close them.
      if (!route.isTopRoute) Navigator.of(context).popUntil((r) => r == route);
      route.minimized = false;
    }
    setState(() => _minimized = false);
    final mini = _mini;
    if (mini != null) {
      VideoMiniPlayer.instance.clear(mini);
      if (FloatingVideo.instance.holds(mini)) unawaited(_takeVideoBack(mini));
    }
    _focusNode.requestFocus();
    _showControls();
  }

  // ---- Fork: the floating video (Android phones and tablets) ----

  /// On the way into the window.
  bool _floatingUp = false;

  /// While the playing video changes windows it plays on, even if the system
  /// or YouTube paused it for that (until then).
  DateTime? _playOnUntil;
  bool get _windowChanging => _playOnUntil != null && DateTime.now().isBefore(_playOnUntil!);

  void _playOnMeanwhile() {
    if (_playing) _playOnUntil = DateTime.now().add(const Duration(seconds: 4));
  }

  /// Moves the playing video into Android's small window and steps aside, so
  /// the app can be browsed. False when Android doesn't allow it.
  Future<bool> _float() async {
    final route = ModalRoute.of(context);
    if (route is! MinimizableRoute || _minimized || _floatingUp) return false;
    final mini = _mini ??= _YouTubeMiniSession(this);
    final music = context.read<MusicPlaybackService?>();
    _floatingUp = true;
    _syncWindow();
    _playOnMeanwhile();
    final opened = await FloatingVideo.instance.open(mini);
    _floatingUp = false;
    if (!opened) {
      _syncWindow();
      return false;
    }
    if (!mounted) {
      unawaited(FloatingVideo.instance.close(mini));
      return true;
    }
    _setPanel(_SidePanel.none);
    _focusNode.unfocus();
    setState(() {
      _minimized = true;
      _nerdStats = false;
    });
    route.minimized = true;
    VideoMiniPlayer.instance.show(mini);
    _watchMusic(music);
    _syncWindow();
    // The page beneath is drawn before the window gets out of its way.
    await _frameOr(const Duration(milliseconds: 250));
    await FloatingVideo.instance.shrink();
    return true;
  }

  static Future<void> _frameOr(Duration limit) => WidgetsBinding.instance.endOfFrame.timeout(limit, onTimeout: () {});

  /// The player's page is back: once it is drawn, the video returns to it.
  Future<void> _takeVideoBack(FloatingVideoClient mini) async {
    _watchMusic(null);
    // The app may still be on its way to the front.
    await _frameOr(const Duration(milliseconds: 1200));
    _playOnMeanwhile();
    await FloatingVideo.instance.close(mini);
    if (mounted) _syncWindow();
  }

  /// Back in the player: a playing video floats on, a paused one is done.
  Future<void> _floatOrClose() async {
    if (_floatingUp || FloatingVideo.instance.holds(_mini)) return;
    final route = ModalRoute.of(context);
    final navigator = Navigator.of(context);
    if (_playing && await _float()) return;
    if (!mounted || route == null || !route.isCurrent) return;
    navigator.pop();
  }

  /// The button for it: also paused, and it says when it isn't possible.
  Future<void> _floatFromButton() async {
    if (_floatingUp || FloatingVideo.instance.holds(_mini)) return;
    if (await _float()) return;
    _snack(t.videoControls.pipErrors.permissionDisabled);
  }

  /// Music started while the video floats takes over, and the other way
  /// round ([_floatingCommand]).
  MusicPlaybackService? _music;
  bool _musicPlayed = false;

  void _watchMusic(MusicPlaybackService? music) {
    _music?.removeListener(_onMusicChanged);
    _music = music;
    _musicPlayed = music?.isPlaying ?? false;
    music?.addListener(_onMusicChanged);
  }

  void _onMusicChanged() {
    final playing = _music?.isPlaying ?? false;
    if (playing == _musicPlayed) return;
    _musicPlayed = playing;
    if (playing && _playing) _send({'cmd': 'pause'});
  }

  void _floatingCommand(String command) {
    switch (command) {
      case 'play':
        final music = _music;
        if (music != null && music.isPlaying) unawaited(music.pause());
        _castPlay();
      case 'pause':
        _send({'cmd': 'pause'});
      case 'next':
        _castNext();
      case 'previous':
        _castPrevious();
    }
  }

  /// Leaving the app from the full player: Plezy itself becomes the small
  /// window (as with movies), showing only the video.
  bool _inPip = false;
  bool _leavesAsWindow = false;
  (int, int) _windowShape = (16, 9);

  /// The picture's size, or the usual one until it is known.
  (int, int) get _videoShape {
    final m = RegExp(r'^(\d+)x(\d+)$').firstMatch('${_stats?['size'] ?? ''}');
    final w = int.tryParse(m?.group(1) ?? '') ?? 0;
    final h = int.tryParse(m?.group(2) ?? '') ?? 0;
    // The usual shape whatever the quality (854x480 is not quite 16:9).
    if (w > 0 && h > 0) return (w * 9 - h * 16).abs() < h ~/ 4 ? (16, 9) : (w, h);
    return _video.isShort ? (9, 16) : (16, 9);
  }

  /// Tells Android what the small window shows, and whether leaving the app
  /// now should open it.
  void _syncWindow() {
    if (!FloatingVideo.isSupported) return;
    final mini = _mini;
    if (mini != null) FloatingVideo.instance.update(mini);
    final leaves =
        _playing &&
        !_minimized &&
        !_floatingUp &&
        _errorCode == null &&
        (SettingsService.instanceOrNull?.read(SettingsService.autoPip) ?? false);
    final shape = _videoShape;
    if (leaves == _leavesAsWindow && (!leaves || shape == _windowShape)) return;
    _leavesAsWindow = leaves;
    if (shape != _windowShape && _inPip) _fitPicture(shape);
    _windowShape = shape;
    unawaited(PipService.setAutoPipReady(ready: leaves, width: shape.$1, height: shape.$2));
  }

  /// The picture fills Plezy's own small window (null: the usual player).
  void _fitPicture((int, int)? shape) => _send({'cmd': 'fit', 'ratio': shape == null ? 0 : shape.$1 / shape.$2});

  void _onPipChanged() {
    final inPip = PipService().isPipActive.value;
    if (!mounted || inPip == _inPip) return;
    appLogger.d('YouTube: the app itself is ${inPip ? 'a small window' : 'back to full size'}');
    _hideTimer?.cancel();
    _fitPicture(inPip ? _videoShape : null);
    setState(() {
      _inPip = inPip;
      _controlsVisible = !inPip;
    });
    if (inPip) return;
    _scheduleHide();
    // Closed with the window's cross, the app stays in the background: then
    // the sound stops too.
    Timer(const Duration(milliseconds: 500), () {
      if (!mounted || _inPip) return;
      final app = WidgetsBinding.instance.lifecycleState;
      if (app == AppLifecycleState.paused || app == AppLifecycleState.hidden) _send({'cmd': 'pause'});
    });
  }

  /// Fork: closed for good. In the background (floating video) the page only
  /// goes once the app draws again; nothing is offered for it until then.
  bool _stopped = false;

  void _stopMinimized() {
    if (!mounted) return;
    _send({'cmd': 'pause'});
    _stopped = true;
    _playerChanged();
    final route = ModalRoute.of(context);
    // Fork: closes the player whatever it is doing (also mid-restart); if
    // the route is gone already, at least the bar goes.
    try {
      if (route != null && route.isActive) {
        (route.navigator ?? Navigator.of(context)).removeRoute(route);
        return;
      }
      appLogger.w('YouTube mini player stop: route not active');
    } catch (e) {
      appLogger.w('YouTube mini player stop failed', error: e);
    }
    final mini = _mini;
    if (mini != null) VideoMiniPlayer.instance.clear(mini);
    unawaited(_host.release());
  }

  // ---- Build ----

  @override
  Widget build(BuildContext context) => Offstage(offstage: _minimized, child: _buildScreen(context));

  /// Back minimizes into the mini-player when the setting is on.
  bool get _backMinimizes =>
      (SettingsService.instanceOrNull?.read(SettingsService.backMinimizesPlayer) ?? true) &&
      ModalRoute.of(context) is MinimizableRoute &&
      _initError == null;

  Widget _buildScreen(BuildContext context) {
    return YouTubeLinkScope(
      // Fork: YouTube links in the description and comments stay in the app.
      onVideo: _openLinkedVideo,
      onChannel: (link) => unawaited(_openLinkedChannel(link)),
      child: PopScope(
        // Fork: an open side panel closes first (system back on phones).
        canPop: !_backMinimizes && _panel == _SidePanel.none && !_nerdStats,
        onPopInvokedWithResult: (didPop, _) {
          if (didPop) return;
          if (_nerdStats) {
            setState(() => _nerdStats = false);
          } else if (_panel != _SidePanel.none) {
            _closePanelToControls();
          } else if (Platform.isAndroid) {
            unawaited(_floatOrClose());
          } else {
            _minimize();
          }
        },
        child: _buildScaffold(context),
      ),
    );
  }

  Widget _buildScaffold(BuildContext context) {
    // Fork: as Android's small window, only the video.
    final panel = _inPip ? _SidePanel.none : _panel;
    return Scaffold(
      // Transparent: the native YouTube WebView sits beneath the Flutter UI
      // and shows through the video area. Fork: on Android it is in the page.
      backgroundColor: Platform.isAndroid ? Colors.black : Colors.transparent,
      body: Focus(
        focusNode: _focusNode,
        autofocus: !_minimized,
        canRequestFocus: !_minimized,
        onKeyEvent: _onKey,
        child: Row(
          children: [
            Expanded(child: _buildVideoArea(context)),
            if (panel == _SidePanel.comments)
              SizedBox(
                width: 440,
                child: YouTubeCommentsPanel(
                  key: ValueKey('comments-${_video.id}'),
                  videoId: _video.id,
                  commentCount: _info?.commentCount,
                  onClose: () => _setPanel(_SidePanel.none),
                  onSeek: _seek,
                  channelId: _video.channelId,
                ),
              ),
            if (panel == _SidePanel.description)
              SizedBox(
                width: 440,
                child: YouTubeDescriptionPanel(
                  title: _settings.deArrowTitles ? DeArrow.instance.titleFor(_video) : (_info?.title ?? _video.title),
                  description: _description,
                  onSeek: _seek,
                  onClose: () => _setPanel(_SidePanel.none),
                ),
              ),
            if (panel == _SidePanel.queue)
              SizedBox(
                width: 440,
                child: YouTubeQueuePanel(
                  queue: _queue,
                  currentIndex: _index,
                  onJump: _playIndex,
                  onRemove: _removeFromQueue,
                  onReorder: _reorderQueue,
                  onAdd: _addToQueue,
                  onClose: () => _setPanel(_SidePanel.none),
                ),
              ),
            if (panel == _SidePanel.channel)
              SizedBox(
                width: 440,
                child: YouTubeChannelPanel(
                  key: ValueKey('channel-${_video.channelId}'),
                  channelId: _video.channelId,
                  channelTitle: _video.channelTitle,
                  currentVideoId: _video.id,
                  onPlay: _playNow,
                  onQueue: _addToQueue,
                  queuedIds: {for (final v in _queue) v.id},
                  onOpenChannel: () => unawaited(_openChannel()),
                  onClose: () => _setPanel(_SidePanel.none),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildVideoArea(BuildContext context) {
    final style = PlayerStyle.of(context);
    final accent = playerActiveColor(context);
    return MouseRegion(
      cursor: _controlsVisible ? SystemMouseCursors.basic : SystemMouseCursors.none,
      child: Listener(
        behavior: HitTestBehavior.translucent,
        onPointerHover: (_) => _showControls(),
        onPointerMove: (_) => _showControls(),
        onPointerDown: (event) {
          _tapOnlyShowsControls = event.kind == ui.PointerDeviceKind.touch && !_controlsVisible;
          _focusNode.requestFocus();
          _showControls();
        },
        child: Stack(
          fit: StackFit.expand,
          children: [
            // Reports where the native WebView goes; paints nothing.
            _VideoSurface(host: _host),
            if (_initError != null)
              _CenterMessage(
                text: _initError!,
                onOpen: _openOnYouTube,
                onOpenInApp: BrowserNative.isSupported ? _openInAppBrowser : null,
              )
            else if (!_webReady)
              ColoredBox(
                color: Colors.black,
                child: Center(child: CircularProgressIndicator(color: accent)),
              )
            else ...[
              // Takes clicks and hovers away from the embed, so YouTube's own
              // hover UI never shows: click plays/pauses (touch: once the
              // controls are up), double-click toggles fullscreen.
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: _onVideoTap,
                onDoubleTap: _hasFullscreen ? () => unawaited(_toggleFullscreen()) : null,
              ),
              // Fork: YouTube's end screen cards lead to their video or
              // channel in the app.
              if (_endCards.isNotEmpty && !_audioOnly && !_minimized && !_inPip) _buildEndCards(),
            ],
            // Fork: audio only: the picture is covered (and played at the
            // lowest quality).
            if (_audioOnly && _webReady && _initError == null && _errorCode == null)
              IgnorePointer(
                child: _AudioOnlyCover(videoId: _video.id, title: _video.title, channel: _video.channelTitle),
              ),
            if (_poster && _initError == null && _errorCode == null)
              IgnorePointer(
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    const ColoredBox(color: Colors.black),
                    CachedNetworkImage(
                      imageUrl: 'https://i.ytimg.com/vi/${_video.id}/maxresdefault.jpg',
                      fit: BoxFit.contain,
                      fadeInDuration: const Duration(milliseconds: 150),
                      errorBuilder: (_, _, _) => CachedNetworkImage(
                        imageUrl: 'https://i.ytimg.com/vi/${_video.id}/hqdefault.jpg',
                        fit: BoxFit.contain,
                        errorBuilder: (_, _, _) => const SizedBox.shrink(),
                      ),
                    ),
                    const ColoredBox(color: Color(0x66000000)),
                    Center(child: CircularProgressIndicator(color: accent)),
                  ],
                ),
              ),
            if (_errorCode != null)
              _CenterMessage(
                text: _embedBlocked(_errorCode) ? YtStrings.embedBlocked : YtStrings.videoUnavailable,
                onOpen: _openOnYouTube,
                onOpenInApp: BrowserNative.isSupported ? _openInAppBrowser : null,
              ),
            IgnorePointer(
              child: AnimatedOpacity(
                opacity: _controlsVisible ? 1 : 0,
                duration: const Duration(milliseconds: 200),
                child: const DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      stops: [0, 0.18, 0.62, 1],
                      colors: [Color(0xB3000000), Color(0x00000000), Color(0x00000000), Color(0xD9000000)],
                    ),
                  ),
                ),
              ),
            ),
            if (_nerdStats && !_minimized && !_inPip)
              Positioned(
                top: 92,
                left: 28,
                child: _NerdStatsPanel(
                  rows: _nerdRows(),
                  accent: accent,
                  onClose: () => setState(() => _nerdStats = false),
                ),
              ),
            if (_toastSegment != null && !_inPip)
              Positioned(
                top: 92,
                left: 0,
                right: 0,
                child: Center(
                  child: _SkipToast(
                    text: YtStrings.skipped(_toastSegment!.category),
                    accent: accent,
                    onUndo: _undoSkip,
                  ),
                ),
              ),
            if ((_state == 2 || _state == 0) &&
                _controlsVisible &&
                (_channelVideos.isNotEmpty || _stripFirst != null) &&
                _settings.showChannelStrip &&
                _panel != _SidePanel.channel)
              Positioned(
                left: 28,
                right: 28,
                bottom: _aboveControls,
                child: _ChannelStrip(
                  title: YtStrings.moreFrom(_video.channelTitle),
                  // Fork: from a playlist, its next video comes first.
                  videos: [
                    ?_stripFirst?.video,
                    for (final v in _channelVideos)
                      if (v.id != _stripFirst?.video.id) v,
                  ],
                  firstLabel: _stripFirst?.label,
                  accent: accent,
                  onPlay: _playNow,
                  onOpenChannel: () => unawaited(_openChannel()),
                ),
              ),
            if (_buttonSegment != null && !_inPip)
              AnimatedPositioned(
                duration: const Duration(milliseconds: 200),
                curve: Curves.easeOut,
                right: 28,
                bottom: _aboveControls,
                child: _NeonSkipButton(
                  label: YtStrings.skipCategory(_buttonSegment!.category),
                  color: style.skipButtonBorder ?? accent,
                  onPressed: _skipButtonSegment,
                  // Fork: on a TV, OK on the video takes it; shown selected.
                  selected: _tv && (!_controlsVisible || _focusNode.hasPrimaryFocus),
                ),
              ),
            if (!_inPip) ...[
              _fade(Align(alignment: Alignment.topCenter, child: _buildTopBar(context))),
              _fade(
                Align(
                  alignment: Alignment.bottomCenter,
                  child: _HeightReporter(
                    onHeight: (height) {
                      if (mounted && (height - _bottomBarHeight).abs() > 0.5) {
                        setState(() => _bottomBarHeight = height);
                      }
                    },
                    child: _buildBottomBar(context),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// Fork: the control selected with the remote (or Tab) stands out over the
  /// video: a bright tint and a thick ring in the accent colour.
  static ThemeData _controlsFocusTheme(ThemeData theme, Color accent) {
    final fill = accent.withValues(alpha: 0.4);
    WidgetStateProperty<BorderSide?> ring(BorderSide? idle) => WidgetStateProperty.resolveWith(
      (s) => s.contains(WidgetState.focused) ? BorderSide(color: accent, width: 3) : idle,
    );
    final overlay = WidgetStateProperty.resolveWith<Color?>((s) => s.contains(WidgetState.focused) ? fill : null);
    return theme.copyWith(
      focusColor: fill,
      iconButtonTheme: IconButtonThemeData(
        style: (theme.iconButtonTheme.style ?? const ButtonStyle()).copyWith(side: ring(null), overlayColor: overlay),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: (theme.outlinedButtonTheme.style ?? const ButtonStyle()).copyWith(
          side: ring(null),
          overlayColor: overlay,
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: (theme.textButtonTheme.style ?? const ButtonStyle()).copyWith(side: ring(null), overlayColor: overlay),
      ),
    );
  }

  Widget _fade(Widget child) {
    // Fork: hidden controls can't be reached with the remote either.
    return ExcludeFocus(
      excluding: !_controlsVisible,
      child: IgnorePointer(
        ignoring: !_controlsVisible,
        child: AnimatedOpacity(
          opacity: _controlsVisible ? 1 : 0,
          duration: const Duration(milliseconds: 200),
          child: MouseRegion(
            opaque: false,
            onEnter: (_) => _pointerOnControls = true,
            onExit: (_) => _pointerOnControls = false,
            child: Theme(data: _controlsFocusTheme(Theme.of(context), playerActiveColor(context)), child: child),
          ),
        ),
      ),
    );
  }

  Future<void> _copyLink({required bool withTime}) async {
    final seconds = _position.floor();
    final url = Uri.https('youtu.be', '/${_video.id}', withTime && seconds > 0 ? {'t': '$seconds'} : null);
    await Clipboard.setData(ClipboardData(text: url.toString()));
    _snack(YtStrings.linkCopied);
    _focusNode.requestFocus();
  }

  Uri get _youTubeUrl =>
      Uri.https('www.youtube.com', '/watch', {'v': _video.id, if (_position > 1) 't': '${_position.floor()}s'});

  Future<void> _openOnYouTube() async {
    _send({'cmd': 'pause'});
    await launchUrl(_youTubeUrl, mode: LaunchMode.externalApplication);
  }

  /// Fork: the video on youtube.com in the app's own browser (for videos
  /// their creator keeps from playing outside YouTube).
  Future<void> _openInAppBrowser() async {
    _send({'cmd': 'pause'});
    // The player's native view would show above the browser page.
    unawaited(_host.setVisible(false));
    await BrowserScreen.open(context, url: _youTubeUrl.toString());
    if (!mounted) return;
    unawaited(_host.setVisible(true));
    _focusNode.requestFocus();
  }

  Widget _buildTopBar(BuildContext context) {
    final theme = Theme.of(context);
    return Focus(
      focusNode: _topZone,
      canRequestFocus: false,
      skipTraversal: true,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
        child: Row(
          children: [
            _PlayerButton(
              icon: Symbols.arrow_back_rounded,
              tooltip: YtStrings.back,
              onPressed: () => Navigator.of(context).maybePop(),
            ),
            if (FloatingVideo.isSupported)
              _PlayerButton(
                icon: Symbols.picture_in_picture_alt_rounded,
                tooltip: YtStrings.floatingVideo,
                onPressed: () => unawaited(_floatFromButton()),
              )
            else if (ModalRoute.of(context) is MinimizableRoute)
              _PlayerButton(icon: Symbols.call_to_action_rounded, tooltip: YtStrings.miniPlayer, onPressed: _minimize),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Tooltip(
                    message: _settings.deArrowTitles
                        ? DeArrow.instance.titleFor(_video)
                        : (_info?.title ?? _video.title),
                    triggerMode: TooltipTriggerMode.manual,
                    waitDuration: const Duration(milliseconds: 400),
                    child: Text(
                      _settings.deArrowTitles ? DeArrow.instance.titleFor(_video) : (_info?.title ?? _video.title),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleMedium?.copyWith(color: Colors.white, fontWeight: FontWeight.w700),
                    ),
                  ),
                  // Fork: the channel name opens the channel page.
                  Row(
                    children: [
                      Flexible(
                        child: MouseRegion(
                          cursor: _video.channelId.isEmpty ? MouseCursor.defer : SystemMouseCursors.click,
                          child: GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: _video.channelId.isEmpty ? null : () => unawaited(_openChannel()),
                            child: Text(
                              _video.channelTitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: Colors.white,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ),
                      ),
                      Flexible(
                        child: Text(
                          [
                            '',
                            if (_published != null) YtStrings.age(_published!),
                            if (_views != null) YtStrings.views(_views!),
                            if (_queue.length > 1) YtStrings.queuePosition(_index + 1, _queue.length),
                          ].join(' · '),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(color: Colors.white70),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(width: 12),
            if (_show('watchlist'))
              _PlayerButton(
                icon: Symbols.playlist_play_rounded,
                tooltip: YtStrings.watchlist,
                active: _panel == _SidePanel.queue,
                onPressed: () => _togglePanel(_SidePanel.queue),
              ),
            // Fork: Watch later of the YouTube account.
            if (YouTubeTvAccount.instance.isSignedIn && _show('accountWatchLater'))
              ListenableBuilder(
                listenable: YouTubeAccountWatchLater.instance,
                builder: (context, _) {
                  final inList = YouTubeAccountWatchLater.instance.contains(_video.id);
                  return _PlayerButton(
                    icon: Symbols.schedule_rounded,
                    tooltip: inList ? YtStrings.inAccountWatchLater : YtStrings.addToAccountWatchLater,
                    active: inList,
                    onPressed: inList ? () {} : () => unawaited(addToYouTubeWatchLater(context, _video)),
                  );
                },
              ),
            if (_settings.isSignedIn && _show('comments'))
              _PlayerButton(
                icon: Symbols.comment_rounded,
                tooltip: YtStrings.comments,
                active: _panel == _SidePanel.comments,
                onPressed: () => _togglePanel(_SidePanel.comments),
              ),
            if (_show('channelVideos'))
              _PlayerButton(
                icon: Symbols.video_library_rounded,
                tooltip: YtStrings.moreFromChannel,
                active: _panel == _SidePanel.channel,
                onPressed: () => _togglePanel(_SidePanel.channel),
              ),
            if (_show('openChannel'))
              _PlayerButton(
                icon: Symbols.account_box_rounded,
                tooltip: YtStrings.openChannel,
                onPressed: () => unawaited(_openChannel()),
              ),
            if (_show('share'))
              _FocusRing(
                child: PopupMenuButton<bool>(
                  tooltip: YtStrings.share,
                  onSelected: (withTime) => unawaited(_copyLink(withTime: withTime)),
                  itemBuilder: (_) => [
                    PopupMenuItem(value: false, child: Text(YtStrings.copyLink)),
                    if (_position >= 1)
                      PopupMenuItem(value: true, child: Text(YtStrings.copyLinkAt(_formatTime(_position)))),
                  ],
                  child: const SizedBox(
                    width: 48,
                    height: 48,
                    child: Center(
                      child: AppIcon(
                        Symbols.share_rounded,
                        fill: 1,
                        color: Colors.white,
                        retro: true,
                        retroSoft: true,
                        retroGlow: false,
                      ),
                    ),
                  ),
                ),
              ),
            if (_show('openOnYouTube'))
              _PlayerButton(
                icon: Symbols.open_in_new_rounded,
                tooltip: YtStrings.openOnYouTube,
                onPressed: () => unawaited(_openOnYouTube()),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildBottomBar(BuildContext context) {
    final style = PlayerStyle.of(context);
    final accent = playerActiveColor(context);
    final highlight = _highlight;
    final chapter = _chapterAt(_position);
    final visibleSegments = _settings.showSegmentsOnTimeline ? _segments : const <SponsorSegment>[];
    final hasNext = _index < _queue.length - 1;
    final hasPrevious = _index > 0;
    final timeline = Focus(
      focusNode: _timelineFocus,
      canRequestFocus: _tv && _duration > 0,
      skipTraversal: !_tv,
      onKeyEvent: _onTimelineKey,
      child: _Timeline(
        position: _position,
        duration: _duration,
        buffered: _buffered,
        chapters: _chapters,
        segments: visibleSegments,
        gradient: style.progressGradient ?? [accent, accent],
        thumbGlow: style.progressGlow ?? accent,
        storyboard: _storyboard,
        onSeek: _seek,
        onHoverChanged: (hovering) => _pointerOnControls = hovering,
      ),
    );

    return Padding(
      padding: const EdgeInsets.fromLTRB(28, 0, 28, 18),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (_show('rating') || (_hype != null && _show('hype')))
            Align(
              alignment: Alignment.centerRight,
              child: Focus(
                focusNode: _ratingZone,
                canRequestFocus: false,
                skipTraversal: true,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  spacing: 8,
                  children: [
                    if (_hype case final hype? when _show('hype'))
                      _HypePill(
                        hype: hype,
                        busy: _hyping,
                        // Without YouTube's button it tells why (none left
                        // this week, or the video can't be hyped).
                        onPressed: hype.params == null
                            ? () => _snack(YtStrings.hypeUnavailable)
                            : () => unawaited(_hypeVideo()),
                        available: hype.params != null,
                      ),
                    if (_show('rating'))
                      _RatingPill(
                        likes: _likeCount,
                        dislikes: _votes?.dislikes,
                        enabled: _canRate,
                        rating: _rating,
                        accent: accent,
                        onLike: () => unawaited(_rateVideo('like')),
                        onDislike: () => unawaited(_rateVideo('dislike')),
                      ),
                  ],
                ),
              ),
            ),
          // Fork: selectable with the remote on a TV (Left/Right seek).
          if (_tv) _FocusRing(child: timeline) else timeline,
          const SizedBox(height: 6),
          // Fork: Left/Right walk the bar one control at a time (the
          // default search jumped or stuck on the wide gap in the middle).
          Focus(
            focusNode: _barZone,
            canRequestFocus: false,
            skipTraversal: true,
            onKeyEvent: _onBarKey,
            child: Row(
              children: [
                if (_show('back10'))
                  _PlayerButton(
                    icon: Symbols.replay_10_rounded,
                    tooltip: YtStrings.back10,
                    onPressed: () => _seekBy(-10),
                  ),
                const SizedBox(width: 4),
                _PlayButton(
                  playing: _playing,
                  fill: style.playButtonFill ?? accent,
                  iconColor: style.playButtonIcon ?? Colors.black,
                  tooltip: _playing ? YtStrings.pause : YtStrings.play,
                  onPressed: _togglePlay,
                  focusNode: _playFocus,
                ),
                const SizedBox(width: 4),
                if (_show('forward10'))
                  _PlayerButton(
                    icon: Symbols.forward_10_rounded,
                    tooltip: YtStrings.forward10,
                    onPressed: () => _seekBy(10),
                  ),
                if (_queue.length > 1 && _show('previousNext')) ...[
                  _PlayerButton(
                    icon: Symbols.skip_previous_rounded,
                    tooltip: YtStrings.previous,
                    onPressed: hasPrevious ? () => _playIndex(_index - 1) : null,
                  ),
                  _PlayerButton(
                    icon: Symbols.skip_next_rounded,
                    tooltip: hasNext ? YtStrings.upNext(_queue[_index + 1].title) : YtStrings.next,
                    onPressed: hasNext ? () => _playIndex(_index + 1) : null,
                  ),
                ],
                if (highlight != null && _settings.showSegmentsOnTimeline && _show('highlight'))
                  _PlayerButton(
                    icon: Symbols.star_rounded,
                    tooltip: YtStrings.jumpToHighlight,
                    onPressed: () => _seek(highlight.start),
                  ),
                const SizedBox(width: 10),
                Text(
                  '${_formatTime(_position)} / ${_formatTime(_duration)}',
                  style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600, fontSize: 14),
                ),
                if (chapter != null) ...[
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      '· ${chapter.title}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: Colors.white70, fontSize: 13),
                    ),
                  ),
                ] else
                  const Spacer(),
                if (chapter != null) const SizedBox(width: 12),
                if (_show('volume'))
                  _PlayerButton(
                    icon: _muted || _volume == 0 ? Symbols.volume_off_rounded : Symbols.volume_up_rounded,
                    tooltip: _muted ? YtStrings.unmute : YtStrings.mute,
                    onPressed: _toggleMute,
                  ),
                // Fork: no slider on a TV; the remote sets the volume.
                if (_show('volume') && !_tv)
                  SizedBox(
                    width: 110,
                    child: SliderTheme(
                      data: SliderTheme.of(context).copyWith(
                        trackHeight: 3,
                        trackShape: GappedTrackShape(activeGradient: style.progressGradient),
                        activeTrackColor: style.progressGradient?.last ?? accent,
                        inactiveTrackColor: Colors.white24,
                        thumbColor: Colors.white,
                        overlayShape: SliderComponentShape.noOverlay,
                        thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
                      ),
                      child: Slider(
                        value: (_muted ? 0 : _volume).clamp(0, _maxVolume).toDouble(),
                        max: _boostUnavailable ? 100 : _maxVolume.toDouble(),
                        onChanged: (v) => _setVolume(v.round()),
                      ),
                    ),
                  ),
                if (_qualities.isNotEmpty && _show('quality'))
                  _FocusRing(
                    child: PopupMenuButton<String>(
                      tooltip: YtStrings.quality,
                      onOpened: () => _hideTimer?.cancel(),
                      onCanceled: _scheduleHide,
                      onSelected: _selectQuality,
                      itemBuilder: (_) => [
                        for (final q in ['auto', ..._qualities])
                          CheckedPopupMenuItem(
                            value: q,
                            checked: q == _wantedQuality,
                            child: Text(
                              q == 'auto' ? YtStrings.qualityAuto : _qualityNames[q] ?? YtStrings.qualityLabel(q),
                            ),
                          ),
                      ],
                      child: SizedBox(
                        height: 48,
                        child: Center(
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 14),
                            child: Container(
                              height: 22,
                              padding: const EdgeInsets.symmetric(horizontal: 7),
                              alignment: Alignment.center,
                              decoration: BoxDecoration(
                                color: Colors.black.withValues(alpha: 0.35),
                                borderRadius: BorderRadius.circular(5),
                                border: Border.all(color: style.badge ?? accent, width: 1.5),
                              ),
                              child: Text(
                                _badgeLabel(),
                                style: TextStyle(
                                  color: style.badge ?? accent,
                                  fontWeight: FontWeight.w700,
                                  fontSize: 12,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                if (_show('speed'))
                  _FocusRing(
                    child: PopupMenuButton<double>(
                      tooltip: YtStrings.speed,
                      initialValue: _rate,
                      onSelected: _setRate,
                      itemBuilder: (_) => [
                        for (final s in _speeds)
                          PopupMenuItem(value: s, child: Text(s == 1 ? YtStrings.normalSpeed : '${_trim(s)}×')),
                        const PopupMenuDivider(),
                        CheckedPopupMenuItem(
                          value: -1,
                          checked: _settings.channelSpeed(_video.channelId) != null,
                          enabled: _video.channelId.isNotEmpty,
                          child: Text(YtStrings.speedForChannel),
                        ),
                      ],
                      child: SizedBox(
                        width: 48,
                        height: 48,
                        child: Center(
                          child: Text(
                            '${_trim(_rate)}×',
                            style: TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 13),
                          ),
                        ),
                      ),
                    ),
                  ),
                if (_audioTracks.length > 1 && _show('audio'))
                  _FocusRing(
                    child: PopupMenuButton<int>(
                      tooltip: YtStrings.audioLanguage,
                      onSelected: _selectAudio,
                      itemBuilder: (_) => [
                        for (var i = 0; i < _audioTracks.length; i++)
                          CheckedPopupMenuItem(
                            value: i,
                            checked: i == _audioCurrent,
                            child: Text(_audioTracks[i].name),
                          ),
                      ],
                      child: const SizedBox(
                        width: 48,
                        height: 48,
                        child: Center(
                          child: AppIcon(
                            Symbols.record_voice_over_rounded,
                            fill: 1,
                            color: Colors.white,
                            retro: true,
                            retroSoft: true,
                            retroGlow: false,
                          ),
                        ),
                      ),
                    ),
                  ),
                if (_show('audioOnly'))
                  _FocusRing(
                    child: PopupMenuButton<int>(
                      tooltip: YtStrings.audioOnly,
                      onSelected: _selectAudioOnly,
                      itemBuilder: (_) => [
                        CheckedPopupMenuItem(value: 0, checked: _audioOnly, child: Text(YtStrings.audioOnly)),
                        const PopupMenuDivider(),
                        CheckedPopupMenuItem(
                          value: 1,
                          checked: _settings.isAudioOnlyChannel(_video.channelId),
                          enabled: _video.channelId.isNotEmpty,
                          child: Text(YtStrings.speedForChannel),
                        ),
                      ],
                      child: SizedBox(
                        width: 48,
                        height: 48,
                        child: Center(
                          child: AppIcon(
                            Symbols.headphones_rounded,
                            fill: 1,
                            color: _audioOnly ? accent : Colors.white,
                            retro: true,
                            retroSoft: !_audioOnly,
                            retroGlow: false,
                          ),
                        ),
                      ),
                    ),
                  ),
                if (_show('captions'))
                  _FocusRing(
                    child: PopupMenuButton<int>(
                      tooltip: YtStrings.captions,
                      enabled: _ccTracks.isNotEmpty,
                      onSelected: _selectCaptions,
                      itemBuilder: (_) => [
                        CheckedPopupMenuItem(
                          value: -1,
                          checked: _ccCurrent == null,
                          child: Text(YtStrings.captionsOff),
                        ),
                        for (var i = 0; i < _ccTracks.length; i++)
                          CheckedPopupMenuItem(
                            value: i,
                            checked:
                                _ccCurrent != null &&
                                _ccCurrent!.tr == null &&
                                _ccCurrent!.code == _ccTracks[i].code &&
                                (_ccCurrent!.kind == 'asr') == (_ccTracks[i].kind == 'asr'),
                            child: Text(_captionLabel(_ccTracks[i])),
                          ),
                        if (_ccTranslations.isNotEmpty) const PopupMenuDivider(),
                        if (_ccTranslations.isNotEmpty)
                          CheckedPopupMenuItem(
                            value: -2,
                            checked: _ccCurrent?.tr != null,
                            child: Text(
                              _ccCurrent?.tr == null
                                  ? '${YtStrings.autoTranslate}…'
                                  : '${YtStrings.autoTranslate}: ${_ccTranslations.where((l) => l.code == _ccCurrent!.tr).firstOrNull?.name ?? _ccCurrent!.tr}',
                            ),
                          ),
                        const PopupMenuDivider(),
                        CheckedPopupMenuItem(
                          value: -3,
                          checked: _settings.channelCaptions(_video.channelId) != null,
                          enabled: _video.channelId.isNotEmpty,
                          child: Text(YtStrings.speedForChannel),
                        ),
                      ],
                      child: SizedBox(
                        width: 48,
                        height: 48,
                        child: Center(
                          child: AppIcon(
                            Symbols.closed_caption_rounded,
                            fill: 1,
                            color: _ccTracks.isEmpty ? Colors.white30 : (_ccCurrent != null ? accent : Colors.white),
                            size: RetroColors.isActive(context) ? 29 : null,
                            retro: true,
                            retroSoft: _ccCurrent == null,
                            retroGlow: false,
                          ),
                        ),
                      ),
                    ),
                  ),
                if (_show('sleep'))
                  _FocusRing(
                    child: PopupMenuButton<int>(
                      tooltip: _sleepLabel ?? YtStrings.sleepTimer,
                      onSelected: _setSleep,
                      itemBuilder: (_) => [
                        CheckedPopupMenuItem(
                          value: 0,
                          checked: _sleepAt == null && !_sleepAfterVideo,
                          child: Text(YtStrings.sleepOff),
                        ),
                        for (final m in const [15, 30, 45, 60, 90])
                          PopupMenuItem(value: m, child: Text(YtStrings.sleepMinutes(m))),
                        CheckedPopupMenuItem(
                          value: -1,
                          checked: _sleepAfterVideo,
                          child: Text(YtStrings.sleepEndOfVideo),
                        ),
                      ],
                      child: SizedBox(
                        width: 48,
                        height: 48,
                        child: Center(
                          child: AppIcon(
                            Symbols.bedtime_rounded,
                            fill: 1,
                            color: _sleepAt != null || _sleepAfterVideo ? accent : Colors.white,
                            size: RetroColors.isActive(context) ? 29 : null,
                            retro: true,
                            retroSoft: _sleepAt == null && !_sleepAfterVideo,
                            retroGlow: false,
                          ),
                        ),
                      ),
                    ),
                  ),
                if (_chapters.isNotEmpty && _show('chapters'))
                  _FocusRing(
                    child: PopupMenuButton<int>(
                      tooltip: YtStrings.chapters,
                      onSelected: (i) => _seek(_chapters[i].start),
                      itemBuilder: (_) => [
                        for (var i = 0; i < _chapters.length; i++)
                          PopupMenuItem(
                            value: i,
                            child: Row(
                              children: [
                                SizedBox(
                                  width: 64,
                                  child: Text(
                                    _formatTime(_chapters[i].start),
                                    style: TextStyle(color: _chapters[i] == chapter ? accent : null),
                                  ),
                                ),
                                Flexible(child: Text(_chapters[i].title, overflow: TextOverflow.ellipsis)),
                              ],
                            ),
                          ),
                      ],
                      child: SizedBox(
                        width: 48,
                        height: 48,
                        child: Center(
                          child: AppIcon(
                            Symbols.list_rounded,
                            size: RetroColors.isActive(context) ? 29 : null,
                            color: Colors.white,
                            retro: true,
                            retroSoft: true,
                            retroGlow: false,
                          ),
                        ),
                      ),
                    ),
                  ),
                if (_show('description'))
                  _PlayerButton(
                    icon: Symbols.description_rounded,
                    tooltip: YtStrings.description,
                    active: _panel == _SidePanel.description,
                    onPressed: () => _togglePanel(_SidePanel.description),
                  ),
                if (_hasFullscreen && _show('fullscreen'))
                  _PlayerButton(
                    icon: _fullscreen ? Symbols.fullscreen_exit_rounded : Symbols.fullscreen_rounded,
                    tooltip: _fullscreen ? YtStrings.exitFullscreen : YtStrings.fullscreen,
                    onPressed: () => unawaited(_toggleFullscreen()),
                  ),
                // Fork: every function switched off for the bar is here.
                ?_moreMenu(chapter),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ---- Fork: the ⋮ menu ----

  /// One choice from [options] in a short list (keys are returned).
  Future<T?> _pick<T>(String title, Map<T, String> options, {T? current}) {
    _hideTimer?.cancel();
    return showDialog<T>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text(title),
        children: [
          for (final e in options.entries)
            SimpleDialogOption(
              onPressed: () => Navigator.of(context).pop(e.key),
              child: Row(
                children: [
                  SizedBox(width: 28, child: e.key == current ? const AppIcon(Symbols.check_rounded, size: 18) : null),
                  Flexible(child: Text(e.value)),
                ],
              ),
            ),
        ],
      ),
    );
  }

  /// The player functions not shown as buttons (switched off under YouTube
  /// settings, player buttons), in one menu at the end of the bar. Null
  /// when there is nothing to put in it.
  Widget? _moreMenu(YtChapter? chapter) {
    final highlight = _highlight;
    final items = <(String, String)>[
      if (!_show('watchlist')) ('watchlist', YtStrings.watchlist),
      if (YouTubeTvAccount.instance.isSignedIn && !_show('accountWatchLater'))
        ('accountWatchLater', YtStrings.addToAccountWatchLater),
      if (_settings.isSignedIn && !_show('comments')) ('comments', YtStrings.comments),
      if (!_show('channelVideos')) ('channelVideos', YtStrings.moreFromChannel),
      if (!_show('openChannel')) ('openChannel', YtStrings.openChannel),
      if (!_show('description')) ('description', YtStrings.description),
      if (_chapters.isNotEmpty && !_show('chapters')) ('chapters', YtStrings.chapters),
      if (highlight != null && _settings.showSegmentsOnTimeline && !_show('highlight'))
        ('highlight', YtStrings.jumpToHighlight),
      if (_ccTracks.isNotEmpty && !_show('captions')) ('captions', YtStrings.captions),
      if (_audioTracks.length > 1 && !_show('audio')) ('audio', YtStrings.audioLanguage),
      if (!_show('speed')) ('speed', '${YtStrings.speed}: ${_trim(_rate)}×'),
      if (_qualities.isNotEmpty && !_show('quality')) ('quality', YtStrings.quality),
      if (!_show('audioOnly')) ('audioOnly', YtStrings.audioOnly),
      if (!_show('sleep')) ('sleep', _sleepLabel ?? YtStrings.sleepTimer),
      if (_hype?.params != null && !_show('hype')) ('hype', YtStrings.hypeVideo),
      if (!_show('volume')) ('volume', _muted ? YtStrings.unmute : YtStrings.mute),
      if (_hasFullscreen && !_show('fullscreen'))
        ('fullscreen', _fullscreen ? YtStrings.exitFullscreen : YtStrings.fullscreen),
      if (!_show('share')) ('share', YtStrings.copyLink),
      // Fork: saved for watching offline (Windows).
      if (YtDlpTool.isSupported) ('download', YtStrings.downloadVideo),
      if (!_show('openOnYouTube')) ('openOnYouTube', YtStrings.openOnYouTube),
      ('nerdStats', _nerdStats ? YtStrings.hideStatsForNerds : YtStrings.statsForNerds),
    ];
    if (items.isEmpty) return null;
    return _FocusRing(
      child: PopupMenuButton<String>(
        tooltip: YtStrings.more,
        onOpened: () => _hideTimer?.cancel(),
        onCanceled: _scheduleHide,
        onSelected: (id) => unawaited(_runMore(id, chapter)),
        itemBuilder: (_) => [for (final (id, label) in items) PopupMenuItem(value: id, child: Text(label))],
        child: const SizedBox(
          width: 48,
          height: 48,
          child: Center(
            child: AppIcon(
              Symbols.more_vert_rounded,
              color: Colors.white,
              retro: true,
              retroSoft: true,
              retroGlow: false,
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _runMore(String id, YtChapter? chapter) async {
    switch (id) {
      case 'nerdStats':
        setState(() => _nerdStats = !_nerdStats);
      case 'watchlist':
        _togglePanel(_SidePanel.queue);
      case 'accountWatchLater':
        await addToYouTubeWatchLater(context, _video);
      case 'hype':
        await _hypeVideo();
      case 'download':
        if (mounted) await downloadYouTubeVideo(context, _video);
      case 'comments':
        _togglePanel(_SidePanel.comments);
      case 'channelVideos':
        _togglePanel(_SidePanel.channel);
      case 'openChannel':
        await _openChannel();
      case 'description':
        _togglePanel(_SidePanel.description);
      case 'chapters':
        final i = await _pick(YtStrings.chapters, {
          for (var i = 0; i < _chapters.length; i++) i: '${_formatTime(_chapters[i].start)}  ${_chapters[i].title}',
        }, current: chapter == null ? null : _chapters.indexOf(chapter));
        if (i != null) _seek(_chapters[i].start);
      case 'highlight':
        final h = _highlight;
        if (h != null) _seek(h.start);
      case 'captions':
        final i = await _pick(YtStrings.captions, {
          -1: YtStrings.captionsOff,
          for (var i = 0; i < _ccTracks.length; i++) i: _captionLabel(_ccTracks[i]),
        });
        if (i != null) _selectCaptions(i);
      case 'audio':
        final i = await _pick(YtStrings.audioLanguage, {
          for (var i = 0; i < _audioTracks.length; i++) i: _audioTracks[i].name,
        }, current: _audioCurrent);
        if (i != null) _selectAudio(i);
      case 'speed':
        final v = await _pick(YtStrings.speed, {
          for (final s in _speeds) s: s == 1 ? YtStrings.normalSpeed : '${_trim(s)}×',
        }, current: _rate);
        if (v != null) _setRate(v);
      case 'quality':
        final q = await _pick(YtStrings.quality, {
          for (final q in ['auto', ..._qualities])
            q: q == 'auto' ? YtStrings.qualityAuto : _qualityNames[q] ?? YtStrings.qualityLabel(q),
        }, current: _wantedQuality);
        if (q != null) _selectQuality(q);
      case 'audioOnly':
        _selectAudioOnly(0);
      case 'sleep':
        final m = await _pick(YtStrings.sleepTimer, {
          0: YtStrings.sleepOff,
          for (final m in const [15, 30, 45, 60, 90]) m: YtStrings.sleepMinutes(m),
          -1: YtStrings.sleepEndOfVideo,
        });
        if (m != null) _setSleep(m);
      case 'volume':
        _toggleMute();
      case 'fullscreen':
        await _toggleFullscreen();
      case 'share':
        await _copyLink(withTime: false);
      case 'openOnYouTube':
        await _openOnYouTube();
    }
    if (mounted) _scheduleHide();
  }

  YtChapter? _chapterAt(double t) {
    YtChapter? current;
    for (final c in _chapters) {
      if (c.start <= t) current = c;
    }
    return current;
  }

  static String _trim(double v) => v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toString();
}

String _formatTime(double seconds) {
  if (seconds.isNaN || seconds < 0) seconds = 0;
  final total = seconds.floor();
  final h = total ~/ 3600;
  final m = (total % 3600) ~/ 60;
  final s = total % 60;
  final ss = s.toString().padLeft(2, '0');
  return h > 0 ? '$h:${m.toString().padLeft(2, '0')}:$ss' : '$m:$ss';
}

class _PlayerButton extends StatelessWidget {
  const _PlayerButton({required this.icon, required this.tooltip, required this.onPressed, this.active = false});

  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final accent = playerActiveColor(context);
    return IconButton(
      tooltip: tooltip,
      onPressed: onPressed,
      iconSize: 24,
      style: IconButton.styleFrom(
        fixedSize: const Size(48, 48),
        backgroundColor: active ? accent.withValues(alpha: 0.16) : Colors.transparent,
      ),
      icon: AppIcon(
        icon,
        fill: 1,
        size: RetroColors.isActive(context) ? 29 : null,
        color: onPressed == null ? Colors.white30 : (active ? accent : Colors.white),
        // Fork: the calm neon glyphs, the same as the in-app player.
        retro: true,
        retroSoft: !active,
        retroGlow: false,
      ),
    );
  }
}

class _PlayButton extends StatelessWidget {
  const _PlayButton({
    required this.playing,
    required this.fill,
    required this.iconColor,
    required this.tooltip,
    required this.onPressed,
    this.focusNode,
  });

  final FocusNode? focusNode;
  final bool playing;
  final Color fill;
  final Color iconColor;
  final String tooltip;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    // Fork: retrowave draws the neon play glyph on a dark disc, like the
    // in-app player.
    final retro = RetroColors.isActive(context);
    return _FocusRing(
      shape: BoxShape.circle,
      child: Tooltip(
        message: tooltip,
        child: RepaintBoundary(
          child: Material(
            color: retro ? const Color(0xE6140327) : fill,
            shape: retro ? CircleBorder(side: BorderSide(color: fill, width: 1.5)) : const CircleBorder(),
            elevation: 0,
            child: InkWell(
              focusNode: focusNode,
              customBorder: const CircleBorder(),
              onTap: onPressed,
              child: SizedBox(
                width: 38,
                height: 38,
                child: Center(
                  child: AppIcon(
                    playing ? Symbols.pause_rounded : Symbols.play_arrow_rounded,
                    fill: 1,
                    size: retro ? 24 : 20,
                    color: retro ? Colors.white : iconColor,
                    retro: true,
                    retroSoft: true,
                    retroGlow: false,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Fork: a bright accent ring and glow around a control while it (or
/// something in it) is selected with the remote or the keyboard.
class _FocusRing extends StatefulWidget {
  const _FocusRing({required this.child, this.shape = BoxShape.rectangle});

  final Widget child;
  final BoxShape shape;

  @override
  State<_FocusRing> createState() => _FocusRingState();
}

class _FocusRingState extends State<_FocusRing> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final accent = playerActiveColor(context);
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onFocusChange: (f) => setState(() => _focused = f),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 120),
        padding: const EdgeInsets.all(3),
        decoration: BoxDecoration(
          shape: widget.shape,
          borderRadius: widget.shape == BoxShape.circle ? null : BorderRadius.circular(24),
          border: Border.all(color: _focused ? accent : Colors.transparent, width: 3),
          boxShadow: _focused ? [BoxShadow(color: accent.withValues(alpha: 0.6), blurRadius: 14)] : null,
        ),
        child: widget.child,
      ),
    );
  }
}

/// Fork: the Hype button next to like / dislike, with the video's place and
/// points. Without [onPressed] it only shows them.
class _HypePill extends StatelessWidget {
  const _HypePill({required this.hype, required this.busy, required this.onPressed, this.available = true});

  final YtVideoHype hype;
  final bool busy;
  final VoidCallback? onPressed;

  /// False: YouTube offers no hype now; shown dimmed, a press says why.
  final bool available;

  @override
  Widget build(BuildContext context) {
    final rank = hype.rank;
    final label = [
      if (rank != null) '#$rank',
      hype.points.isEmpty ? YtStrings.hype : hype.points,
    ].join(' · ');
    final tooltip = [
      if (available) YtStrings.hypeVideo,
      if (hype.points.isNotEmpty) YtStrings.hypePoints(hype.points),
    ].join(' · ');
    final color = available ? Colors.white : Colors.white60;
    return _FocusRing(
      child: Tooltip(
        message: tooltip,
        child: Container(
          height: 40,
          decoration: BoxDecoration(
            color: Colors.black.withValues(alpha: 0.45),
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: Colors.white24),
          ),
          child: InkWell(
            onTap: busy ? null : onPressed,
            borderRadius: BorderRadius.circular(20),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (busy)
                    const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                  else
                    AppIcon(Symbols.rocket_launch_rounded, size: 20, color: color),
                  const SizedBox(width: 6),
                  Text(
                    label,
                    style: TextStyle(color: color, fontWeight: FontWeight.w600, fontSize: 13),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _RatingPill extends StatelessWidget {
  const _RatingPill({
    required this.likes,
    required this.dislikes,
    required this.enabled,
    required this.rating,
    required this.accent,
    required this.onLike,
    required this.onDislike,
  });

  final int? likes;
  final int? dislikes;
  final bool enabled;
  final String rating;
  final Color accent;
  final VoidCallback onLike;
  final VoidCallback onDislike;

  @override
  Widget build(BuildContext context) {
    final liked = rating == 'like';
    final disliked = rating == 'dislike';
    return _FocusRing(
      child: Container(
        height: 40,
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.45),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: Colors.white24),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Tooltip(
              message: YtStrings.like,
              child: InkWell(
                onTap: enabled ? onLike : null,
                borderRadius: const BorderRadius.horizontal(left: Radius.circular(20)),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  child: Row(
                    children: [
                      // Fork: a given rating fills the glyph instead of
                      // turning it into a plain accent-coloured icon.
                      AppIcon(
                        Symbols.thumb_up_rounded,
                        fill: liked ? 1 : 0,
                        size: 20,
                        color: liked && !RetroColors.isActive(context) ? accent : Colors.white,
                        retroFilled: liked,
                      ),
                      if (likes != null) ...[
                        const SizedBox(width: 6),
                        Text(
                          _compact(likes!),
                          style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600, fontSize: 13),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
            Container(width: 1, height: 22, color: Colors.white24),
            Tooltip(
              message: YtStrings.dislike,
              child: InkWell(
                onTap: enabled ? onDislike : null,
                borderRadius: const BorderRadius.horizontal(right: Radius.circular(20)),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  child: Row(
                    children: [
                      AppIcon(
                        Symbols.thumb_down_rounded,
                        fill: disliked ? 1 : 0,
                        size: 20,
                        color: disliked && !RetroColors.isActive(context) ? accent : Colors.white,
                        retroFilled: disliked,
                      ),
                      if (dislikes != null) ...[
                        const SizedBox(width: 6),
                        Text(
                          _compact(dislikes!),
                          style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600, fontSize: 13),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  static String _compact(int n) {
    if (n >= 1000000) return '${(n / 1000000).toStringAsFixed(n >= 10000000 ? 0 : 1)}M';
    if (n >= 1000) return '${(n / 1000).toStringAsFixed(n >= 10000 ? 0 : 1)}k';
    return '$n';
  }
}

class _NeonSkipButton extends StatelessWidget {
  const _NeonSkipButton({required this.label, required this.color, required this.onPressed, this.selected = false});

  final String label;
  final Color color;
  final VoidCallback onPressed;

  /// Fork: OK on the remote presses it (drawn like a selected control).
  final bool selected;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(10),
        boxShadow: [
          BoxShadow(
            color: color.withValues(alpha: selected ? 0.85 : 0.5),
            blurRadius: selected ? 28 : 20,
          ),
        ],
      ),
      child: OutlinedButton(
        onPressed: onPressed,
        style: OutlinedButton.styleFrom(
          minimumSize: const Size(0, 48),
          padding: const EdgeInsets.symmetric(horizontal: 22),
          backgroundColor: selected
              ? Color.lerp(PlayerChrome.of(context).scrim75, color, 0.35)
              : PlayerChrome.of(context).scrim75,
          foregroundColor: Colors.white,
          side: BorderSide(color: selected ? Colors.white : color, width: selected ? 3 : 2),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
          textStyle: const TextStyle(fontWeight: FontWeight.w700, letterSpacing: 1.2),
        ),
        child: Text(label),
      ),
    );
  }
}

/// Fork: Stats for nerds, like YouTube's: a panel over the video's top left
/// that updates every 2 s. Back or the ⋮ menu closes it; the close button is
/// for the mouse, so the remote's focus stays with the controls.
class _NerdStatsPanel extends StatelessWidget {
  const _NerdStatsPanel({required this.rows, required this.accent, required this.onClose});

  final List<(String, String)> rows;
  final Color accent;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    const label = TextStyle(color: Colors.white70, fontSize: 12, fontWeight: FontWeight.w600, height: 1.35);
    const value = TextStyle(color: Colors.white, fontSize: 12, fontFamily: 'monospace', height: 1.35);
    return Container(
      constraints: const BoxConstraints(maxWidth: 620),
      padding: const EdgeInsets.fromLTRB(14, 6, 6, 12),
      decoration: BoxDecoration(
        color: PlayerChrome.of(context).scrim90,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: accent.withValues(alpha: 0.6)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                YtStrings.statsForNerds,
                style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700),
              ),
              const SizedBox(width: 24),
              ExcludeFocus(
                child: IconButton(
                  tooltip: YtStrings.hideStatsForNerds,
                  visualDensity: VisualDensity.compact,
                  onPressed: onClose,
                  icon: const AppIcon(Symbols.close_rounded, color: Colors.white70, size: 18),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          IntrinsicWidth(
            child: Table(
              defaultColumnWidth: const IntrinsicColumnWidth(),
              children: [
                for (final (k, v) in rows)
                  TableRow(
                    children: [
                      Padding(
                        padding: const EdgeInsets.only(right: 14),
                        child: Text(k, style: label),
                      ),
                      Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 440),
                          child: Text(v, style: value),
                        ),
                      ),
                    ],
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _SkipToast extends StatelessWidget {
  const _SkipToast({required this.text, required this.accent, required this.onUndo});

  final String text;
  final Color accent;
  final VoidCallback onUndo;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
      decoration: BoxDecoration(
        color: PlayerChrome.of(context).scrim90,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: accent),
        boxShadow: [BoxShadow(color: accent.withValues(alpha: 0.35), blurRadius: 22)],
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            text,
            style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600),
          ),
          const SizedBox(width: 12),
          OutlinedButton(
            onPressed: onUndo,
            style: OutlinedButton.styleFrom(
              foregroundColor: Colors.white,
              side: const BorderSide(color: Colors.white38),
              minimumSize: const Size(0, 40),
            ),
            child: Text(YtStrings.undo),
          ),
        ],
      ),
    );
  }
}

class _CenterMessage extends StatelessWidget {
  const _CenterMessage({required this.text, required this.onOpen, this.onOpenInApp});

  final String text;

  /// Opens the video in the external browser.
  final VoidCallback onOpen;

  /// Opens it in the app's own browser, where that exists.
  final VoidCallback? onOpenInApp;

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: Colors.black,
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                text,
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.white, fontSize: 16),
              ),
              const SizedBox(height: 16),
              Wrap(
                alignment: WrapAlignment.center,
                spacing: 12,
                runSpacing: 12,
                children: [
                  if (onOpenInApp case final openInApp?)
                    FilledButton.icon(
                      autofocus: true,
                      onPressed: openInApp,
                      icon: const AppIcon(Symbols.public_rounded, size: 18),
                      label: Text(YtStrings.openInAppBrowser),
                    ),
                  if (onOpenInApp == null)
                    FilledButton.icon(
                      onPressed: onOpen,
                      icon: const AppIcon(Symbols.open_in_new_rounded, size: 18),
                      label: Text(YtStrings.openOnYouTube),
                    )
                  else
                    OutlinedButton.icon(
                      onPressed: onOpen,
                      icon: const AppIcon(Symbols.open_in_new_rounded, size: 18),
                      label: Text(YtStrings.openInExternalBrowser),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The seek bar: buffered range, the played part in the theme's gradient,
/// gaps at chapter starts, SponsorBlock segments and the highlight marker.
/// Hovering shows the time and chapter under the pointer.
class _Timeline extends StatefulWidget {
  const _Timeline({
    required this.position,
    required this.duration,
    required this.buffered,
    required this.chapters,
    required this.segments,
    required this.gradient,
    required this.thumbGlow,
    required this.storyboard,
    required this.onSeek,
    required this.onHoverChanged,
  });

  final double position;
  final double duration;
  final double buffered;
  final List<YtChapter> chapters;
  final List<SponsorSegment> segments;
  final List<Color> gradient;
  final Color thumbGlow;
  final _Storyboard? storyboard;
  final ValueChanged<double> onSeek;
  final ValueChanged<bool> onHoverChanged;

  @override
  State<_Timeline> createState() => _TimelineState();
}

class _TimelineState extends State<_Timeline> {
  double get _previewHalf => widget.storyboard == null ? 60 : 100;
  double? _hoverX;
  double? _dragFraction;

  double _fractionAt(double x, double width) => width <= 0 ? 0 : (x / width).clamp(0.0, 1.0);

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final duration = widget.duration;
        final hoverFraction = _hoverX == null ? null : _fractionAt(_hoverX!, width);
        final hoverTime = hoverFraction == null ? null : hoverFraction * duration;
        String? hoverChapter;
        if (hoverTime != null) {
          for (final c in widget.chapters) {
            if (c.start <= hoverTime) hoverChapter = c.title;
          }
        }
        final shownFraction = _dragFraction ?? (duration > 0 ? (widget.position / duration).clamp(0.0, 1.0) : 0.0);

        return MouseRegion(
          cursor: SystemMouseCursors.click,
          onEnter: (_) => widget.onHoverChanged(true),
          onExit: (_) {
            widget.onHoverChanged(false);
            setState(() => _hoverX = null);
          },
          onHover: (e) => setState(() => _hoverX = e.localPosition.dx),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapDown: (d) => widget.onSeek(_fractionAt(d.localPosition.dx, width) * duration),
            onHorizontalDragStart: (d) => setState(() => _dragFraction = _fractionAt(d.localPosition.dx, width)),
            onHorizontalDragUpdate: (d) => setState(() {
              _dragFraction = _fractionAt(d.localPosition.dx, width);
              _hoverX = d.localPosition.dx;
            }),
            onHorizontalDragEnd: (_) {
              final f = _dragFraction;
              setState(() => _dragFraction = null);
              if (f != null) widget.onSeek(f * duration);
            },
            child: SizedBox(
              // Low, so the like pill sits right above the bar; the hover
              // label draws outside it.
              height: 34,
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  Positioned.fill(
                    child: CustomPaint(
                      painter: _TimelinePainter(
                        fraction: shownFraction,
                        buffered: widget.buffered.clamp(0.0, 1.0),
                        duration: duration,
                        chapters: widget.chapters,
                        segments: widget.segments,
                        gradient: widget.gradient,
                        thumbGlow: widget.thumbGlow,
                        hovering: _hoverX != null,
                      ),
                    ),
                  ),
                  if (hoverTime != null && duration > 0)
                    Positioned(
                      left: (_hoverX!.clamp(_previewHalf, math.max(_previewHalf, width - _previewHalf))) - _previewHalf,
                      bottom: 30,
                      width: _previewHalf * 2,
                      child: IgnorePointer(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (widget.storyboard?.frameAt(hoverTime, duration) case final frame?)
                              Container(
                                margin: const EdgeInsets.only(bottom: 6),
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(6),
                                  border: Border.all(color: widget.thumbGlow, width: 2),
                                ),
                                child: ClipRRect(
                                  borderRadius: BorderRadius.circular(4),
                                  child: _StoryboardFrame(frame: frame, width: _previewHalf * 2 - 4),
                                ),
                              ),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                              decoration: BoxDecoration(
                                color: PlayerChrome.of(context).scrim90,
                                borderRadius: BorderRadius.circular(6),
                                border: Border.all(color: Colors.white24),
                              ),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  if (hoverChapter != null)
                                    Text(
                                      hoverChapter,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(color: Colors.white70, fontSize: 11),
                                    ),
                                  Text(
                                    _formatTime(hoverTime),
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 13,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ],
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
        );
      },
    );
  }
}

class _TimelinePainter extends CustomPainter {
  _TimelinePainter({
    required this.fraction,
    required this.buffered,
    required this.duration,
    required this.chapters,
    required this.segments,
    required this.gradient,
    required this.thumbGlow,
    required this.hovering,
  });

  final double fraction;
  final double buffered;
  final double duration;
  final List<YtChapter> chapters;
  final List<SponsorSegment> segments;
  final List<Color> gradient;
  final Color thumbGlow;
  final bool hovering;

  @override
  void paint(Canvas canvas, Size size) {
    final trackHeight = hovering ? 8.0 : 6.0;
    final y = size.height - 14;
    final track = Rect.fromLTWH(0, y - trackHeight / 2, size.width, trackHeight);
    final radius = Radius.circular(trackHeight / 2);

    // Chapter gaps: clip them out of every layer.
    canvas.save();
    if (duration > 0) {
      for (final c in chapters.skip(1)) {
        final x = c.start / duration * size.width;
        canvas.clipRect(Rect.fromLTWH(x - 1.5, 0, 3, size.height), clipOp: ui.ClipOp.difference);
      }
    }

    canvas.drawRRect(RRect.fromRectAndRadius(track, radius), Paint()..color = Colors.white.withValues(alpha: 0.18));
    if (buffered > 0) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(Rect.fromLTWH(0, track.top, size.width * buffered, trackHeight), radius),
        Paint()..color = Colors.white.withValues(alpha: 0.22),
      );
    }
    final played = Rect.fromLTWH(0, track.top, size.width * fraction, trackHeight);
    if (played.width > 0) {
      final colors = gradient.length >= 2 ? gradient : [gradient.first, gradient.first];
      canvas.drawRRect(
        RRect.fromRectAndRadius(played, radius),
        Paint()..shader = LinearGradient(colors: colors).createShader(played),
      );
    }

    if (duration > 0) {
      final segmentPaint = Paint()..color = Colors.white.withValues(alpha: 0.85);
      for (final s in segments) {
        if (s.isHighlight) continue;
        final left = s.start / duration * size.width;
        final right = s.end / duration * size.width;
        canvas.drawRect(Rect.fromLTRB(left, track.top, math.max(left + 2, right), track.bottom), segmentPaint);
      }
    }
    canvas.restore();

    if (duration > 0) {
      for (final s in segments) {
        if (!s.isHighlight) continue;
        final x = s.start / duration * size.width;
        canvas.drawRRect(
          RRect.fromRectAndRadius(Rect.fromLTWH(x - 2, track.top - 4, 4, trackHeight + 8), const Radius.circular(2)),
          Paint()
            ..color = RetroColors.ice
            ..maskFilter = const ui.MaskFilter.blur(ui.BlurStyle.solid, 3),
        );
      }
    }

    final thumbX = size.width * fraction;
    canvas.drawCircle(
      Offset(thumbX, y),
      hovering ? 9 : 8,
      Paint()
        ..color = thumbGlow.withValues(alpha: 0.6)
        ..maskFilter = const ui.MaskFilter.blur(ui.BlurStyle.normal, 8),
    );
    canvas.drawCircle(Offset(thumbX, y), hovering ? 8 : 7, Paint()..color = Colors.white);
  }

  @override
  bool shouldRepaint(_TimelinePainter old) =>
      old.fraction != fraction ||
      old.buffered != buffered ||
      old.duration != duration ||
      old.chapters != chapters ||
      old.segments != segments ||
      old.hovering != hovering ||
      old.gradient != gradient;
}

/// YouTube-style "More videos" row, in the player's look, from the channel
/// feed. Shown while paused and at the end.
class _ChannelStrip extends StatelessWidget {
  const _ChannelStrip({
    required this.title,
    required this.videos,
    required this.accent,
    required this.onPlay,
    required this.onOpenChannel,
    this.firstLabel,
  });

  final String title;
  final List<YouTubeVideo> videos;

  /// Fork: a badge on the first video ("Next in playlist").
  final String? firstLabel;
  final Color accent;
  final ValueChanged<YouTubeVideo> onPlay;
  final VoidCallback onOpenChannel;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            Text(
              title,
              style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 15),
            ),
            const SizedBox(width: 12),
            TextButton(
              onPressed: onOpenChannel,
              style: TextButton.styleFrom(foregroundColor: accent),
              child: Text(YtStrings.openChannel),
            ),
          ],
        ),
        const SizedBox(height: 6),
        SizedBox(
          height: 168,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            itemCount: videos.length,
            separatorBuilder: (_, _) => const SizedBox(width: 14),
            itemBuilder: (context, i) {
              final video = videos[i];
              return SizedBox(
                width: 210,
                child: InkWell(
                  onTap: () => onPlay(video),
                  borderRadius: BorderRadius.circular(10),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(10),
                        child: SizedBox(
                          width: 210,
                          height: 118,
                          child: Stack(
                            fit: StackFit.expand,
                            children: [
                              ColoredBox(color: PlayerChrome.of(context).surface),
                              if (video.thumbnailUrl != null)
                                CachedNetworkImage(
                                  imageUrl: video.thumbnailUrl!,
                                  fit: BoxFit.cover,
                                  memCacheWidth: 480,
                                  errorBuilder: (_, _, _) => const SizedBox.shrink(),
                                ),
                              if (i == 0 && firstLabel != null)
                                Positioned(
                                  left: 6,
                                  top: 6,
                                  right: 6,
                                  child: Align(
                                    alignment: Alignment.topLeft,
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                      decoration: BoxDecoration(
                                        color: accent.withValues(alpha: 0.9),
                                        borderRadius: BorderRadius.circular(4),
                                      ),
                                      child: Text(
                                        firstLabel!,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          color: Colors.white,
                                          fontSize: 11,
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              if (video.duration > Duration.zero)
                                Positioned(
                                  right: 6,
                                  bottom: 6,
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                    decoration: BoxDecoration(
                                      color: Colors.black.withValues(alpha: 0.75),
                                      borderRadius: BorderRadius.circular(4),
                                    ),
                                    child: Text(
                                      YtStrings.duration(video.duration),
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 11,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(height: 6),
                      Tooltip(
                        message: video.title,
                        triggerMode: TooltipTriggerMode.manual,
                        waitDuration: const Duration(milliseconds: 400),
                        child: Text(
                          video.title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w600),
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

/// YouTube's storyboard: sprite sheets of small frames for seek previews.
class _Storyboard {
  _Storyboard({
    required this.urlTemplate,
    required this.level,
    required this.width,
    required this.height,
    required this.count,
    required this.cols,
    required this.rows,
    required this.intervalMs,
    required this.name,
    required this.sigh,
  });

  final String urlTemplate;
  final int level;
  final int width;
  final int height;
  final int count;
  final int cols;
  final int rows;
  final int intervalMs;
  final String name;
  final String sigh;

  /// Parses "url|w#h#count#cols#rows#interval#name#sigh|…" and keeps the
  /// largest level.
  static _Storyboard? parse(String spec) {
    final parts = spec.split('|');
    if (parts.length < 2) return null;
    for (var i = parts.length - 1; i >= 1; i--) {
      final f = parts[i].split('#');
      if (f.length < 8) continue;
      final w = int.tryParse(f[0]);
      final h = int.tryParse(f[1]);
      final count = int.tryParse(f[2]);
      final cols = int.tryParse(f[3]);
      final rows = int.tryParse(f[4]);
      final interval = int.tryParse(f[5]);
      if (w == null || h == null || count == null || cols == null || rows == null || interval == null) continue;
      if (count <= 0 || cols <= 0 || rows <= 0) continue;
      return _Storyboard(
        urlTemplate: parts.first,
        level: i - 1,
        width: w,
        height: h,
        count: count,
        cols: cols,
        rows: rows,
        intervalMs: interval,
        name: f[6],
        sigh: f.sublist(7).join('#'),
      );
    }
    return null;
  }

  ({String url, int col, int row, int cols, int width, int height})? frameAt(double seconds, double duration) {
    if (duration <= 0) return null;
    final index = (intervalMs > 0 ? (seconds * 1000 / intervalMs) : (seconds / duration * count)).floor().clamp(
      0,
      count - 1,
    );
    final perSheet = cols * rows;
    final sheet = index ~/ perSheet;
    final within = index % perSheet;
    final n = name.contains(r'$M') ? name.replaceAll(r'$M', '$sheet') : name;
    var url = urlTemplate.replaceAll(r'$L', '$level').replaceAll(r'$N', n);
    if (sigh.isNotEmpty) url += '${url.contains('?') ? '&' : '?'}sigh=${Uri.encodeQueryComponent(sigh)}';
    return (url: url, col: within % cols, row: within ~/ cols, cols: cols, width: width, height: height);
  }
}

class _StoryboardFrame extends StatelessWidget {
  const _StoryboardFrame({required this.frame, required this.width});

  final ({String url, int col, int row, int cols, int width, int height}) frame;
  final double width;

  @override
  Widget build(BuildContext context) {
    final scale = width / frame.width;
    final height = frame.height * scale;
    return SizedBox(
      width: width,
      height: height,
      child: ClipRect(
        child: OverflowBox(
          alignment: Alignment.topLeft,
          minWidth: 0,
          minHeight: 0,
          maxWidth: double.infinity,
          maxHeight: double.infinity,
          child: Transform.translate(
            offset: Offset(-frame.col * width, -frame.row * height),
            child: CachedNetworkImage(
              imageUrl: frame.url,
              width: frame.cols * width,
              fit: BoxFit.fitWidth,
              alignment: Alignment.topLeft,
              fadeInDuration: Duration.zero,
              placeholder: (_, _) => ColoredBox(color: PlayerChrome.of(context).surface),
              errorBuilder: (_, _, _) => ColoredBox(color: PlayerChrome.of(context).surface),
            ),
          ),
        ),
      ),
    );
  }
}

/// An empty box that tells the native WebView where to sit, in physical
/// pixels of the Flutter view, whenever its layout changes.
class _VideoSurface extends StatefulWidget {
  const _VideoSurface({required this.host});

  final YouTubePlayerHost host;

  @override
  State<_VideoSurface> createState() => _VideoSurfaceState();
}

class _VideoSurfaceState extends State<_VideoSurface> {
  List<int>? _sent;

  @override
  void initState() {
    super.initState();
    videoSurfaceDetached.addListener(_onDetachedChanged);
  }

  @override
  void dispose() {
    videoSurfaceDetached.removeListener(_onDetachedChanged);
    super.dispose();
  }

  /// Back from the mini-player: the bar moved the WebView, so report again.
  void _onDetachedChanged() {
    if (videoSurfaceDetached.value) return;
    _sent = null;
    WidgetsBinding.instance.addPostFrameCallback((_) => _report());
  }

  void _report() {
    if (!mounted || videoSurfaceDetached.value) return;
    final box = context.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize || !box.attached) return;
    final position = box.localToGlobal(Offset.zero);
    final size = box.size;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final rect = [
      (position.dx * dpr).floor(),
      (position.dy * dpr).floor(),
      ((position.dx + size.width) * dpr).ceil(),
      ((position.dy + size.height) * dpr).ceil(),
    ];
    final sent = _sent;
    if (sent != null && sent[0] == rect[0] && sent[1] == rect[1] && sent[2] == rect[2] && sent[3] == rect[3]) {
      return;
    }
    _sent = rect;
    unawaited(widget.host.setRect(left: rect[0], top: rect[1], right: rect[2], bottom: rect[3]));
  }

  @override
  Widget build(BuildContext context) {
    // Fork: on Android the WebView shows inside this platform view; the
    // controls above take every touch and key.
    // Hybrid composition: the WebView (and its video) is drawn by Android
    // itself, not copied into a Flutter texture every frame, which kept the
    // GPU busy and made playback stutter on TV boxes.
    if (Platform.isAndroid) {
      const viewType = 'com.plezy.retrowave/youtube_player_view';
      return IgnorePointer(
        child: PlatformViewLink(
          viewType: viewType,
          surfaceFactory: (context, controller) => AndroidViewSurface(
            controller: controller as AndroidViewController,
            gestureRecognizers: const {},
            hitTestBehavior: PlatformViewHitTestBehavior.transparent,
          ),
          onCreatePlatformView: (params) {
            final controller = PlatformViewsService.initExpensiveAndroidView(
              id: params.id,
              viewType: viewType,
              layoutDirection: TextDirection.ltr,
              creationParamsCodec: const StandardMessageCodec(),
              onFocus: () => params.onFocusChanged(true),
            );
            controller.addOnPlatformViewCreatedListener(params.onPlatformViewCreated);
            unawaited(controller.create());
            return controller;
          },
        ),
      );
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        WidgetsBinding.instance.addPostFrameCallback((_) => _report());
        return const SizedBox.expand();
      },
    );
  }
}

class _YouTubeMiniSession implements VideoMiniSession, FloatingVideoClient {
  _YouTubeMiniSession(this._screen);

  final _YouTubePlayerScreenState _screen;

  @override
  String get kind => 'youtube';

  // Fork: on Android the notification's media session takes the media keys.
  @override
  bool get hasSystemMediaControls => Platform.isAndroid;

  @override
  bool get hasBar => !Platform.isAndroid;

  @override
  String get floatingKind => 'youtube';

  @override
  FloatingVideoState get floatingState {
    final (width, height) = _screen._videoShape;
    return (
      title: title,
      width: width,
      height: height,
      playing: isPlaying,
      hasPrevious: _screen._index > 0,
      hasNext: canNext,
      labels: {
        'play': YtStrings.play,
        'pause': YtStrings.pause,
        'previous': YtStrings.previous,
        'next': YtStrings.next,
      },
    );
  }

  @override
  void floatingExpand() => _screen._expand();

  @override
  void floatingClosed() => _screen._stopMinimized();

  @override
  void floatingCommand(String command) {
    if (_screen.mounted) _screen._floatingCommand(command);
  }

  @override
  String get title {
    final video = _screen._video;
    return _screen._settings.deArrowTitles ? DeArrow.instance.titleFor(video) : (_screen._info?.title ?? video.title);
  }

  @override
  String? get subtitle => _screen._video.channelTitle;

  @override
  bool get isPlaying => _screen._playing;

  @override
  Duration get position => Duration(milliseconds: (_screen._position * 1000).round());

  @override
  Duration get duration => Duration(milliseconds: (_screen._duration * 1000).round());

  @override
  bool get canNext => _screen._index < _screen._queue.length - 1;

  @override
  double get volume => _screen._muted ? 0 : math.min(1, _screen._volume / 100);

  @override
  void togglePlay() {
    if (_screen.mounted) _screen._togglePlay();
  }

  @override
  void seekBy(Duration delta) {
    if (_screen.mounted) _screen._seekBy(delta.inMilliseconds / 1000);
  }

  @override
  void next() {
    if (_screen.mounted && canNext) _screen._playIndex(_screen._index + 1);
  }

  @override
  void setVolume(double volume) {
    if (_screen.mounted) _screen._setVolume((volume * 100).round());
  }

  @override
  void placeVideo({required int left, required int top, required int right, required int bottom, required double dpr}) {
    unawaited(_screen._host.setRect(left: left, top: top, right: right, bottom: bottom));
  }

  @override
  void expand() => _screen._expand();

  @override
  void stop() => _screen._stopMinimized();
}

/// Fork: what the video area shows while a video plays as audio only.
class _AudioOnlyCover extends StatelessWidget {
  const _AudioOnlyCover({required this.videoId, required this.title, required this.channel});

  final String videoId;
  final String title;
  final String channel;

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        const ColoredBox(color: Colors.black),
        Opacity(
          opacity: 0.25,
          child: ImageFiltered(
            imageFilter: ui.ImageFilter.blur(sigmaX: 30, sigmaY: 30),
            child: CachedNetworkImage(
              imageUrl: 'https://i.ytimg.com/vi/$videoId/hqdefault.jpg',
              fit: BoxFit.cover,
              errorBuilder: (_, _, _) => const SizedBox.shrink(),
            ),
          ),
        ),
        Center(
          child: Padding(
            padding: const EdgeInsets.all(32),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(12),
                  child: SizedBox(
                    width: 320,
                    height: 180,
                    child: CachedNetworkImage(
                      imageUrl: 'https://i.ytimg.com/vi/$videoId/hqdefault.jpg',
                      fit: BoxFit.cover,
                      errorBuilder: (_, _, _) => const ColoredBox(color: Colors.black26),
                    ),
                  ),
                ),
                const SizedBox(height: 18),
                const AppIcon(Symbols.headphones_rounded, size: 28, color: Colors.white70, retro: true),
                const SizedBox(height: 8),
                Text(
                  title,
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 4),
                Text(channel, style: const TextStyle(color: Colors.white70)),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// Fork: reports its child's height after layout (the bottom controls, so
/// what floats above them stays clear when their rows change).
class _HeightReporter extends SingleChildRenderObjectWidget {
  const _HeightReporter({required this.onHeight, required super.child});

  final ValueChanged<double> onHeight;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderHeightReporter(onHeight);

  @override
  void updateRenderObject(BuildContext context, _RenderHeightReporter renderObject) {
    renderObject.onHeight = onHeight;
  }
}

class _RenderHeightReporter extends RenderProxyBox {
  _RenderHeightReporter(this.onHeight);

  ValueChanged<double> onHeight;
  double? _reported;

  @override
  void performLayout() {
    super.performLayout();
    final height = size.height;
    if (height == _reported) return;
    _reported = height;
    // Not during layout: the state changes after this frame.
    WidgetsBinding.instance.addPostFrameCallback((_) => onHeight(height));
  }
}
