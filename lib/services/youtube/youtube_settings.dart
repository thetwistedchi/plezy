import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as pathlib;
import 'package:path_provider/path_provider.dart';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import '../../utils/app_logger.dart';
import '../retrowave/json_store.dart';
import 'secure_token_store.dart';

/// What happens when playback reaches a SponsorBlock segment.
enum SegmentMode { auto, button, off }

/// SponsorBlock categories offered in the settings, with their defaults.
const Map<String, SegmentMode> sponsorBlockDefaults = {
  'sponsor': SegmentMode.auto,
  'selfpromo': SegmentMode.button,
  'interaction': SegmentMode.button,
  'intro': SegmentMode.button,
  'outro': SegmentMode.button,
  'preview': SegmentMode.button,
  'filler': SegmentMode.off,
  'music_offtopic': SegmentMode.off,
};

/// Persisted YouTube settings and the small amount of local watch history the
/// subscriptions screen uses (which videos were opened, how often each channel
/// was opened). Kept apart from [SettingsService] so the fork's YouTube
/// feature stays self-contained. The Google refresh token is kept encrypted
/// in [SecureTokenStore], not in the preferences.
class YouTubeSettings extends ChangeNotifier {
  YouTubeSettings._();

  static final YouTubeSettings instance = YouTubeSettings._();

  static const _kClientId = 'youtube_client_id';
  static const _kClientSecret = 'youtube_client_secret';
  static const _kLegacyRefreshToken = 'youtube_refresh_token';
  static const _kAccountName = 'youtube_account_name';
  static const _kAccountChannelId = 'youtube_account_channel_id';
  static const _kGrantedScopes = 'youtube_granted_scopes';
  static const _kShowShorts = 'youtube_show_shorts';
  static const _kShowPremieres = 'youtube_show_premieres';
  static const _kRefreshMinutes = 'youtube_refresh_minutes';
  static const _kWatched = 'youtube_watched_ids';
  static const _kChannelOpens = 'youtube_channel_opens';
  static const _kBannerDismissed = 'youtube_hidden_banner_dismissed';
  static const _kSbEnabled = 'youtube_sponsorblock_enabled';
  static const _kSbModes = 'youtube_sponsorblock_modes';
  static const _kSbShowSegments = 'youtube_sponsorblock_show_segments';
  static const _kVolume = 'youtube_player_volume';
  static const _kCacheLimitMb = 'youtube_player_cache_mb';
  static const _kProgress = 'youtube_progress';
  static const _kLastVideo = 'youtube_last_video';
  static const _kPlaylistSessions = 'youtube_playlist_sessions';
  static const _kResumeDismissed = 'youtube_resume_dismissed';
  static const _kQuality = 'youtube_preferred_quality';
  static const _kSpeed = 'youtube_playback_speed';
  static const _kCcEnabled = 'youtube_captions_enabled';
  static const _kCcLanguage = 'youtube_captions_language';
  static const _kCcAuto = 'youtube_captions_allow_auto';
  static const _kCcTranslate = 'youtube_captions_translate';
  static const _kAudioLanguage = 'youtube_audio_language';
  static const _kHiddenVideos = 'youtube_hidden_videos';
  static const _kMutedChannels = 'youtube_muted_channels';
  // Fork: comments hidden one by one, and people whose comments are hidden.
  static const _kHiddenComments = 'youtube_hidden_comments';
  static const _kHiddenCommenters = 'youtube_hidden_commenters';
  static const _kFavoriteChannels = 'youtube_favorite_channels';
  static const _kNotify = 'youtube_notify_favorites';
  // Fork: set when Google ended the login (invalid_grant), cleared on sign-in.
  static const _kLoginExpired = 'youtube_login_expired';
  static const _kDeArrowTitles = 'youtube_dearrow_titles';
  static const _kDeArrowThumbs = 'youtube_dearrow_thumbnails';
  static const _kRyd = 'youtube_return_dislikes';
  static const _kSmoothGaming = 'youtube_smooth_while_gaming';
  static const _kRaiseActiveOnly = 'youtube_raise_quality_active_only';
  static const _kHistorySync = 'youtube_history_sync';
  static const _kHistorySynced = 'youtube_history_synced';
  static const _kHiddenButtons = 'youtube_hidden_player_buttons';
  static const _kChannelStrip = 'youtube_show_channel_strip';
  static const _kRecommended = 'youtube_show_recommended';
  static const _kRecommendedSubsOnly = 'youtube_recommended_subscribed_only';
  // Fork: feed length filter, "new since last visit" and per-channel speed.
  static const _kMinMinutes = 'youtube_min_minutes';
  static const _kFeedSeenAt = 'youtube_feed_seen_at';
  static const _kChannelSpeeds = 'youtube_channel_speeds';
  static const _kTitleFilters = 'youtube_title_filters';
  static const _kChannelCaptions = 'youtube_channel_captions';
  static const _kAudioOnlyChannels = 'youtube_audio_only_channels';
  // Fork: the sound plays on with the screen off (Android phones, tablets).
  static const _kBackgroundPlay = 'youtube_background_play';
  // Fork: cast screen for the YouTube apps. The ids are this device's own
  // (kept out of backups, see ForkBackup), the name is set per device too.
  static const _kCastEnabled = 'youtube_cast_enabled';
  static const _kCastName = 'youtube_cast_name';
  static const _kCastScreenId = 'youtube_cast_id_screen';
  static const _kCastScreenSecret = 'youtube_cast_id_secret';
  static const _kCastDeviceId = 'youtube_cast_id_device';
  static const _kCastDialId = 'youtube_cast_id_dial';
  static const List<int> minMinutesChoices = [0, 1, 3, 5, 10, 20];

  /// Player controls that can be hidden in the settings, in display order.
  static final List<String> playerButtons = [
    'watchlist',
    'accountWatchLater',
    'comments',
    'channelVideos',
    'openChannel',
    'share',
    'openOnYouTube',
    'rating',
    'hype',
    'back10',
    'forward10',
    'previousNext',
    'highlight',
    'volume',
    'quality',
    'speed',
    'audio',
    'captions',
    'audioOnly',
    'sleep',
    'chapters',
    'description',
    // Fork: no window to switch to fullscreen there.
    if (!Platform.isAndroid) 'fullscreen',
  ];

  static const List<double> speedChoices = [0.25, 0.5, 0.75, 1.0, 1.1, 1.2, 1.25, 1.5, 1.75, 2.0];
  static const int _maxProgress = 2000;

  static const int defaultCacheLimitMb = 300;
  static const int minCacheLimitMb = 50;
  static const int maxCacheLimitMb = 20000;

  static const int _maxWatched = 3000;
  static const List<int> refreshChoices = [15, 30, 60];

  final SecureTokenStore _tokenStore = SecureTokenStore('youtube_refresh_token');

  SharedPreferences? _prefs;
  Future<void>? _loading;
  String _refreshToken = '';
  Set<String>? _watched;
  Map<String, int>? _channelOpens;
  final Map<String, SegmentMode> _sbModes = Map.of(sponsorBlockDefaults);

  Set<String> _hiddenVideos = {};

  /// channelId → title, for the settings list.
  Map<String, String> _mutedChannels = {};
  Map<String, String> _favoriteChannels = {};

  Set<String> _hiddenComments = {};

  /// authorChannelId → name, for the settings list.
  Map<String, String> _hiddenCommenters = {};

  /// videoId → [position, duration] in seconds, most recent last.
  Map<String, List<double>> _progress = {};

  bool get isLoaded => _prefs != null;

  Future<void> load() => _loading ??= _load();

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    _watched = (prefs.getStringList(_kWatched) ?? const <String>[]).toSet();
    try {
      final raw = prefs.getString(_kChannelOpens);
      final decoded = raw == null ? const <String, dynamic>{} : jsonDecode(raw) as Map<String, dynamic>;
      _channelOpens = {for (final e in decoded.entries) e.key: (e.value as num).toInt()};
    } catch (_) {
      _channelOpens = {};
    }
    try {
      final raw = prefs.getString(_kSbModes);
      final decoded = raw == null ? const <String, dynamic>{} : jsonDecode(raw) as Map<String, dynamic>;
      for (final e in decoded.entries) {
        final mode = SegmentMode.values.where((m) => m.name == e.value).firstOrNull;
        if (mode != null && sponsorBlockDefaults.containsKey(e.key)) _sbModes[e.key] = mode;
      }
    } catch (_) {}

    _progress = await _readProgress(prefs);

    try {
      final raw = prefs.getString(_kLastVideo);
      _lastVideo = raw == null ? null : jsonDecode(raw) as Map<String, dynamic>;
    } catch (_) {
      _lastVideo = null;
    }
    try {
      final raw = await JsonStore.read(_kPlaylistSessions);
      _sessions = [
        if (raw != null)
          for (final e in jsonDecode(raw) as List)
            if (e is Map<String, dynamic>) e,
      ];
    } catch (_) {
      _sessions = const [];
    }
    _hiddenVideos = (prefs.getStringList(_kHiddenVideos) ?? const <String>[]).toSet();
    _mutedChannels = _readMap(prefs.getString(_kMutedChannels));
    // Fork: an entry without a channel id (muted from a TV tile) becomes a
    // name entry.
    final unnamed = _mutedChannels.remove('');
    if (unnamed != null) {
      if (unnamed.isNotEmpty) _mutedChannels[_nameKey(unnamed)] = unnamed;
      unawaited(prefs.setString(_kMutedChannels, jsonEncode(_mutedChannels)));
    }
    _favoriteChannels = _readMap(prefs.getString(_kFavoriteChannels));
    _hiddenComments = (prefs.getStringList(_kHiddenComments) ?? const <String>[]).toSet();
    _hiddenCommenters = _readMap(prefs.getString(_kHiddenCommenters));

    // Move a refresh token from the old unencrypted preference.
    final legacy = prefs.getString(_kLegacyRefreshToken);
    if (legacy != null && legacy.isNotEmpty) {
      try {
        await _tokenStore.write(legacy);
        await prefs.remove(_kLegacyRefreshToken);
      } catch (_) {}
      _refreshToken = legacy;
    } else {
      _refreshToken = await _tokenStore.read() ?? '';
    }
    _prefs = prefs;
    notifyListeners();
  }

  static Map<String, String> _readMap(String? raw) {
    try {
      final decoded = raw == null ? const <String, dynamic>{} : jsonDecode(raw) as Map<String, dynamic>;
      return {for (final e in decoded.entries) e.key: e.value.toString()};
    } catch (_) {
      return {};
    }
  }

  /// Fork: on Android (phone and TV) the player starts tidy: the less used
  /// buttons wait in its ⋮ menu until switched on in the settings.
  static const List<String> androidMenuButtons = [
    'share',
    'openOnYouTube',
    'openChannel',
    'highlight',
    'volume',
    'quality',
    'speed',
    'audio',
    'audioOnly',
    'sleep',
    'chapters',
    'description',
  ];

  List<String> get _hiddenButtons =>
      _prefs?.getStringList(_kHiddenButtons) ?? (Platform.isAndroid ? androidMenuButtons : const <String>[]);

  /// Whether the button sits in the player's bar; off, it is in the ⋮ menu.
  bool showButton(String id) => !_hiddenButtons.contains(id);

  Future<void> setShowButton(String id, bool show) async {
    await load();
    final hidden = _hiddenButtons.toSet();
    if (show) {
      hidden.remove(id);
    } else {
      hidden.add(id);
    }
    await _prefs!.setStringList(_kHiddenButtons, hidden.toList());
    notifyListeners();
  }

  /// The "More from this channel" row while paused and at the end.
  bool get showChannelStrip => _prefs?.getBool(_kChannelStrip) ?? true;
  Future<void> setShowChannelStrip(bool v) => _setBool(_kChannelStrip, v);

  /// Fork: the row of youtube.com's recommendations above the feed.
  bool get showRecommended => _prefs?.getBool(_kRecommended) ?? true;
  Future<void> setShowRecommended(bool v) => _setBool(_kRecommended, v);

  /// Fork: the Recommended row without channels you don't follow.
  bool get recommendedSubscribedOnly => _prefs?.getBool(_kRecommendedSubsOnly) ?? false;
  Future<void> setRecommendedSubscribedOnly(bool v) => _setBool(_kRecommendedSubsOnly, v);

  bool get deArrowTitles => _prefs?.getBool(_kDeArrowTitles) ?? true;
  bool get deArrowThumbnails => _prefs?.getBool(_kDeArrowThumbs) ?? true;
  bool get returnDislikes => _prefs?.getBool(_kRyd) ?? true;
  bool get notifyFavorites => _prefs?.getBool(_kNotify) ?? true;

  /// Fork: the stored login was rejected by Google; shown until signing in again.
  bool get loginExpired => _prefs?.getBool(_kLoginExpired) ?? false;
  Future<void> setLoginExpired(bool v) => _setBool(_kLoginExpired, v);

  Future<void> setDeArrowTitles(bool v) => _setBool(_kDeArrowTitles, v);
  Future<void> setDeArrowThumbnails(bool v) => _setBool(_kDeArrowThumbs, v);
  Future<void> setReturnDislikes(bool v) => _setBool(_kRyd, v);

  /// Fork: while a video plays, the player's browser processes get a higher
  /// CPU and GPU priority, so a full-screen game doesn't make it stutter
  /// (Windows).
  bool get smoothWhileGaming => _prefs?.getBool(_kSmoothGaming) ?? true;
  Future<void> setSmoothWhileGaming(bool v) => _setBool(_kSmoothGaming, v);

  /// Fork: Auto quality raises the level only while the app is the active
  /// window; a change empties the buffer, and a game in front keeps the PC
  /// busy.
  bool get raiseQualityOnlyWhenActive => _prefs?.getBool(_kRaiseActiveOnly) ?? true;
  Future<void> setRaiseQualityOnlyWhenActive(bool v) => _setBool(_kRaiseActiveOnly, v);

  /// Adds watched videos to the account's YouTube history (a report through
  /// the sign-in with a code, see YouTubeWebView.addToHistory) and takes
  /// over positions reached on other devices. Fork: on unless switched off
  /// (it only acts with the sign-in with a code); off on one device meant
  /// that device neither told nor heard how far a video got.
  bool get syncHistory => _prefs?.getBool(_kHistorySync) ?? true;
  Future<void> setSyncHistory(bool v) => _setBool(_kHistorySync, v);

  /// Fork: a video plays on as sound with the screen off or the app in the
  /// background (Android phones and tablets).
  bool get backgroundPlay => _prefs?.getBool(_kBackgroundPlay) ?? true;
  Future<void> setBackgroundPlay(bool v) => _setBool(_kBackgroundPlay, v);

  /// Fork: Plezy shows up as a screen to cast to in the YouTube apps.
  bool get castEnabled => _prefs?.getBool(_kCastEnabled) ?? false;
  Future<void> setCastEnabled(bool v) => _setBool(_kCastEnabled, v);

  /// The screen's name in the YouTube apps ('' for the default).
  String get castName => _prefs?.getString(_kCastName) ?? '';
  Future<void> setCastName(String v) => _setString(_kCastName, v.trim());

  String? get castScreenId => _prefs?.getString(_kCastScreenId);
  String? get castScreenSecret => _prefs?.getString(_kCastScreenSecret);

  Future<void> setCastScreen(String id, String secret) async {
    await _setString(_kCastScreenSecret, secret);
    await _setString(_kCastScreenId, id);
  }

  /// A stable id for this device (created on first use).
  Future<String> castId({required bool dial}) async {
    await load();
    final key = dial ? _kCastDialId : _kCastDeviceId;
    final existing = _prefs!.getString(key);
    if (existing != null && existing.isNotEmpty) return existing;
    final id = const Uuid().v4();
    await _prefs!.setString(key, id);
    return id;
  }

  /// Videos already added to the YouTube history (kept to the last 3000).
  /// Fork: video id → seconds it was put into the YouTube history at.
  /// Entries are "id@seconds"; a bare id (older app versions) counts as
  /// synced without a known position and is left alone.
  Map<String, double?> get historySynced => {
    for (final entry in _prefs?.getStringList(_kHistorySynced) ?? const <String>[])
      if (entry.lastIndexOf('@') case final at when at > 0)
        entry.substring(0, at): double.tryParse(entry.substring(at + 1))
      else
        entry: null,
  };

  Future<void> markHistorySynced(String videoId, double position) => _markHistorySynced({videoId: position});

  Future<void> _markHistorySynced(Map<String, double> positions) async {
    await load();
    final list = [
      for (final e in _prefs!.getStringList(_kHistorySynced) ?? const <String>[])
        if (!positions.containsKey(e.contains('@') ? e.substring(0, e.lastIndexOf('@')) : e)) e,
      for (final p in positions.entries) '${p.key}@${p.value.floor()}',
    ];
    await _prefs!.setStringList(_kHistorySynced, list.length > 3000 ? list.sublist(list.length - 3000) : list);
  }

  /// Fork: forgets which videos reached the YouTube history, so every
  /// watched video is sent again (fallback for a sync that went wrong).
  Future<void> resetHistorySynced() async {
    await load();
    await _prefs!.remove(_kHistorySynced);
    notifyListeners();
  }

  /// Videos watched in the app for at least 30 seconds.
  int get watchedForHistoryCount => _progress.entries.where((e) => e.value[0] >= 30 && isWatched(e.key)).length;

  /// Fork: whether the YouTube history should hear about [position] of
  /// [videoId]: never sent, or at least a minute further than last time
  /// (a video left at a third and finished later gets its end too).
  static bool historyNeedsUpdate(double? syncedAt, bool known, double position) =>
      !known || (syncedAt != null && position >= syncedAt + 60);

  /// Videos watched in the app for at least 30 seconds whose YouTube
  /// history is missing or behind, oldest first, with where to open them.
  /// Fork: only those opened on this device: the positions also hold what
  /// other devices watched, which the account knows from them.
  Future<List<(String, double)>> historyBacklog() async {
    await load();
    final synced = historySynced;
    return [
      for (final e in _progress.entries)
        if (e.value[0] >= 30 && isWatched(e.key))
          if ((e.value[1] > 10 && e.value[0] >= e.value[1] * 0.95 ? e.value[1] - 5 : e.value[0]) case final position
              when historyNeedsUpdate(synced[e.key], synced.containsKey(e.key), position))
            (e.key, position),
    ];
  }

  Future<void> setNotifyFavorites(bool v) => _setBool(_kNotify, v);

  bool isHidden(String videoId) => _hiddenVideos.contains(videoId);

  /// Fork: a channel muted from a list that didn't know its id (TV tiles)
  /// is kept by name; an empty id never matches (one such entry had hidden
  /// every video without an id).
  bool isMuted(String channelId, [String? title]) =>
      (channelId.isNotEmpty && _mutedChannels.containsKey(channelId)) ||
      (title != null && title.isNotEmpty && _mutedChannels.containsKey(_nameKey(title)));

  static String _nameKey(String title) => 'name:${title.toLowerCase()}';
  bool isFavorite(String channelId) => _favoriteChannels.containsKey(channelId);
  Map<String, String> get mutedChannels => Map.unmodifiable(_mutedChannels);
  Map<String, String> get favoriteChannels => Map.unmodifiable(_favoriteChannels);
  int get hiddenVideoCount => _hiddenVideos.length;

  Future<void> hideVideo(String videoId) async {
    await load();
    _hiddenVideos.add(videoId);
    if (_hiddenVideos.length > 5000) _hiddenVideos = _hiddenVideos.skip(_hiddenVideos.length - 5000).toSet();
    await _prefs!.setStringList(_kHiddenVideos, _hiddenVideos.toList());
    notifyListeners();
  }

  Future<void> unhideAllVideos() async {
    await load();
    _hiddenVideos.clear();
    await _prefs!.setStringList(_kHiddenVideos, const []);
    notifyListeners();
  }

  /// Fork: comments hidden in the app only; YouTube still shows them.
  bool isCommentHidden(String commentId, String authorChannelId) =>
      _hiddenComments.contains(commentId) ||
      (authorChannelId.isNotEmpty && _hiddenCommenters.containsKey(authorChannelId));
  Map<String, String> get hiddenCommenters => Map.unmodifiable(_hiddenCommenters);
  int get hiddenCommentCount => _hiddenComments.length;

  Future<void> hideComment(String commentId) async {
    await load();
    _hiddenComments.add(commentId);
    if (_hiddenComments.length > 5000) _hiddenComments = _hiddenComments.skip(_hiddenComments.length - 5000).toSet();
    await _prefs!.setStringList(_kHiddenComments, _hiddenComments.toList());
    notifyListeners();
  }

  Future<void> unhideAllComments() async {
    await load();
    _hiddenComments.clear();
    await _prefs!.setStringList(_kHiddenComments, const []);
    notifyListeners();
  }

  Future<void> setCommenterHidden(String authorChannelId, String name, bool hidden) async {
    if (authorChannelId.isEmpty) return;
    await load();
    if (hidden) {
      _hiddenCommenters[authorChannelId] = name;
    } else {
      _hiddenCommenters.remove(authorChannelId);
    }
    await _prefs!.setString(_kHiddenCommenters, jsonEncode(_hiddenCommenters));
    notifyListeners();
  }

  Future<void> setMuted(String channelId, String title, bool muted) async {
    await load();
    if (channelId.isEmpty) {
      if (title.isEmpty) return;
      channelId = _nameKey(title);
    }
    if (muted) {
      _mutedChannels[channelId] = title;
    } else {
      _mutedChannels.remove(channelId);
    }
    await _prefs!.setString(_kMutedChannels, jsonEncode(_mutedChannels));
    notifyListeners();
  }

  Future<void> setFavorite(String channelId, String title, bool favorite) async {
    await load();
    if (favorite) {
      _favoriteChannels[channelId] = title;
    } else {
      _favoriteChannels.remove(channelId);
    }
    await _prefs!.setString(_kFavoriteChannels, jsonEncode(_favoriteChannels));
    notifyListeners();
  }

  String get clientId => _prefs?.getString(_kClientId) ?? '';
  String get clientSecret => _prefs?.getString(_kClientSecret) ?? '';
  String get refreshToken => _refreshToken;
  String get accountName => _prefs?.getString(_kAccountName) ?? '';
  String get accountChannelId => _prefs?.getString(_kAccountChannelId) ?? '';
  String get grantedScopes => _prefs?.getString(_kGrantedScopes) ?? '';
  bool get showShorts => _prefs?.getBool(_kShowShorts) ?? false;
  bool get showPremieres => _prefs?.getBool(_kShowPremieres) ?? false;

  /// One of [refreshChoices]; anything else (an old or restored value) falls
  /// back to 30, never to a zero-length refresh timer.
  int get refreshMinutes {
    final stored = _prefs?.getInt(_kRefreshMinutes);
    return refreshChoices.contains(stored) ? stored! : 30;
  }

  bool get hiddenBannerDismissed => _prefs?.getBool(_kBannerDismissed) ?? false;
  bool get sponsorBlockEnabled => _prefs?.getBool(_kSbEnabled) ?? true;
  bool get showSegmentsOnTimeline => _prefs?.getBool(_kSbShowSegments) ?? true;
  int get playerCacheLimitMb => _prefs?.getInt(_kCacheLimitMb) ?? defaultCacheLimitMb;

  /// YouTube quality id (hd1080, hd720, …) or 'auto'.
  String get preferredQuality => _prefs?.getString(_kQuality) ?? 'auto';

  /// Speed new videos start at; the last speed picked in the player.
  double get playbackSpeed => _prefs?.getDouble(_kSpeed) ?? 1.0;
  bool get captionsEnabled => _prefs?.getBool(_kCcEnabled) ?? false;

  /// Language code of the preferred captions, e.g. de or en.
  String get captionsLanguage => _prefs?.getString(_kCcLanguage) ?? 'en';

  /// Use auto-generated captions when there are no creator captions.
  bool get captionsAllowAuto => _prefs?.getBool(_kCcAuto) ?? true;

  /// Auto-translate other captions into [captionsLanguage] as a last resort.
  bool get captionsTranslate => _prefs?.getBool(_kCcTranslate) ?? false;

  /// 'original' (default: the creator's own audio, no AI dubs) or a language code.
  String get audioLanguage => _prefs?.getString(_kAudioLanguage) ?? 'original';

  int get playerVolume => _prefs?.getInt(_kVolume) ?? 100;

  SegmentMode segmentMode(String category) => _sbModes[category] ?? SegmentMode.off;

  bool get hasCredentials => clientId.isNotEmpty;
  bool get isSignedIn => _refreshToken.isNotEmpty;

  /// Whether the sign-in includes write access (rating, comments).
  bool get canWrite => grantedScopes.contains('youtube.force-ssl');

  Future<void> _setString(String key, String value) async {
    await load();
    if (value.isEmpty) {
      await _prefs!.remove(key);
    } else {
      await _prefs!.setString(key, value);
    }
    notifyListeners();
  }

  Future<void> _setBool(String key, bool value) async {
    await load();
    await _prefs!.setBool(key, value);
    notifyListeners();
  }

  Future<void> setClientId(String value) => _setString(_kClientId, value.trim());
  Future<void> setClientSecret(String value) => _setString(_kClientSecret, value.trim());
  Future<void> setAccountName(String value) => _setString(_kAccountName, value);
  Future<void> setAccountChannelId(String value) => _setString(_kAccountChannelId, value);
  Future<void> setGrantedScopes(String value) => _setString(_kGrantedScopes, value);

  Future<void> setRefreshToken(String value) async {
    await load();
    await _tokenStore.write(value);
    _refreshToken = value;
    notifyListeners();
  }

  Future<void> setShowShorts(bool value) => _setBool(_kShowShorts, value);
  Future<void> setShowPremieres(bool value) => _setBool(_kShowPremieres, value);

  /// Videos shorter than this many minutes are left out of the feed (0 = all).
  int get minMinutes => _prefs?.getInt(_kMinMinutes) ?? 0;
  Future<void> setMinMinutes(int value) async {
    await load();
    await _prefs!.setInt(_kMinMinutes, value);
    notifyListeners();
  }

  /// When the feed was last opened; newer videos get a "new" marker.
  DateTime? get feedSeenAt {
    final ms = _prefs?.getInt(_kFeedSeenAt);
    return ms == null ? null : DateTime.fromMillisecondsSinceEpoch(ms);
  }

  Future<void> markFeedSeen() async {
    await load();
    await _prefs!.setInt(_kFeedSeenAt, DateTime.now().millisecondsSinceEpoch);
  }

  /// Fork: words that hide a feed video when its title contains one
  /// (case does not matter).
  List<String> get titleFilters => _prefs?.getStringList(_kTitleFilters) ?? const [];

  Future<void> setTitleFilters(List<String> words) async {
    await load();
    final clean = {
      for (final w in words)
        if (w.trim().isNotEmpty) w.trim(),
    }.toList();
    await _prefs!.setStringList(_kTitleFilters, clean);
    notifyListeners();
  }

  bool matchesTitleFilter(String title) {
    final filters = titleFilters;
    if (filters.isEmpty) return false;
    final lower = title.toLowerCase();
    return filters.any((w) => lower.contains(w.toLowerCase()));
  }

  Map<String, dynamic> _jsonMap(String key) {
    try {
      return Map<String, dynamic>.from(jsonDecode(_prefs?.getString(key) ?? '{}') as Map);
    } catch (_) {
      return {};
    }
  }

  Future<void> _setInJsonMap(String key, String id, Object? value) async {
    await load();
    final map = _jsonMap(key);
    if (value == null) {
      map.remove(id);
    } else {
      map[id] = value;
    }
    await _prefs!.setString(key, jsonEncode(map));
    notifyListeners();
  }

  /// Fork: captions remembered for a channel: a language code, `off`, or
  /// null (the general caption setting applies).
  String? channelCaptions(String channelId) => _jsonMap(_kChannelCaptions)[channelId] as String?;

  Future<void> setChannelCaptions(String channelId, String? value) =>
      _setInJsonMap(_kChannelCaptions, channelId, value);

  /// Fork: channels played as audio only (picture hidden, lowest quality).
  bool isAudioOnlyChannel(String channelId) => _jsonMap(_kAudioOnlyChannels)[channelId] == true;

  Future<void> setAudioOnlyChannel(String channelId, bool on) =>
      _setInJsonMap(_kAudioOnlyChannels, channelId, on ? true : null);

  /// Speed remembered for a channel, else null (the default speed applies).
  double? channelSpeed(String channelId) {
    final raw = _prefs?.getString(_kChannelSpeeds);
    if (raw == null) return null;
    try {
      final value = (jsonDecode(raw) as Map<String, dynamic>)[channelId];
      return value is num ? value.toDouble() : null;
    } catch (_) {
      return null;
    }
  }

  Future<void> setChannelSpeed(String channelId, double? speed) async {
    await load();
    Map<String, dynamic> map;
    try {
      map = jsonDecode(_prefs!.getString(_kChannelSpeeds) ?? '{}') as Map<String, dynamic>;
    } catch (_) {
      map = {};
    }
    if (speed == null) {
      map.remove(channelId);
    } else {
      map[channelId] = speed;
    }
    await _prefs!.setString(_kChannelSpeeds, jsonEncode(map));
    notifyListeners();
  }

  Future<void> dismissHiddenBanner() => _setBool(_kBannerDismissed, true);
  Future<void> setSponsorBlockEnabled(bool value) => _setBool(_kSbEnabled, value);
  Future<void> setShowSegmentsOnTimeline(bool value) => _setBool(_kSbShowSegments, value);

  Future<void> setSegmentMode(String category, SegmentMode mode) async {
    await load();
    _sbModes[category] = mode;
    await _prefs!.setString(_kSbModes, jsonEncode({for (final e in _sbModes.entries) e.key: e.value.name}));
    notifyListeners();
  }

  Future<void> setPlayerCacheLimitMb(int value) async {
    await load();
    await _prefs!.setInt(_kCacheLimitMb, value.clamp(minCacheLimitMb, maxCacheLimitMb));
    notifyListeners();
  }

  Future<void> setPreferredQuality(String value) async {
    await load();
    await _prefs!.setString(_kQuality, value);
  }

  Future<void> setPlaybackSpeed(double value) async {
    await load();
    await _prefs!.setDouble(_kSpeed, value);
    notifyListeners();
  }

  Future<void> setCaptions({bool? enabled, String? language, bool? allowAuto, bool? translate}) async {
    await load();
    if (enabled != null) await _prefs!.setBool(_kCcEnabled, enabled);
    if (language != null) await _prefs!.setString(_kCcLanguage, language);
    if (allowAuto != null) await _prefs!.setBool(_kCcAuto, allowAuto);
    if (translate != null) await _prefs!.setBool(_kCcTranslate, translate);
    notifyListeners();
  }

  Future<void> setAudioLanguage(String value) async {
    await load();
    await _prefs!.setString(_kAudioLanguage, value);
    notifyListeners();
  }

  Future<void> setPlayerVolume(int value) async {
    await load();
    // Fork: up to 150 % (boost in the player).
    await _prefs!.setInt(_kVolume, value.clamp(0, 150));
  }

  Future<void> setRefreshMinutes(int value) async {
    await load();
    await _prefs!.setInt(_kRefreshMinutes, value);
    notifyListeners();
  }

  /// Where playback of [videoId] stopped, if it is worth resuming: more than
  /// 10 seconds in and not within the last 30 seconds.
  double? resumePosition(String videoId) {
    final p = _progress[videoId];
    if (p == null) return null;
    final position = p[0];
    final duration = p[1];
    if (position < 10) return null;
    if (duration > 0 && position > duration - 30) return null;
    return position;
  }

  Map<String, dynamic>? _lastVideo;

  /// The last video opened (as `YouTubeVideo.toJson`), for the Resume card.
  Map<String, dynamic>? get lastVideoJson => _lastVideo;

  Future<void> setLastVideo(Map<String, dynamic> json) async {
    await load();
    // The title counts too: a video opened from a link gets its real one
    // later (and a known title isn't replaced by an empty one).
    final title = json['title'];
    if (_lastVideo?['id'] == json['id'] && (title == '' || _lastVideo?['title'] == title)) return;
    _lastVideo = json;
    await _prefs!.setString(_kLastVideo, jsonEncode(json));
    notifyListeners();
  }

  /// Fork: the playlists played last (newest first, up to 5), each with its
  /// id, title and videos (as `YouTubeVideo.toJson`), so resuming one of its
  /// videos later continues in the playlist.
  List<Map<String, dynamic>> get playlistSessions => _sessions;

  // In a file of its own (JsonStore): up to 5 × 500 videos are too much for
  // the preferences, which are written whole with every change.
  List<Map<String, dynamic>> _sessions = const [];

  Future<void> savePlaylistSession(String id, String title, List<Map<String, dynamic>> videos) async {
    await load();
    _sessions = [
      {'id': id, 'title': title, 'videos': videos.length > 500 ? videos.sublist(0, 500) : videos},
      ..._sessions.where((s) => s['id'] != id).take(4),
    ];
    await JsonStore.write(_kPlaylistSessions, jsonEncode(_sessions));
  }

  /// Videos whose Resume card was dismissed (kept small).
  List<String> get dismissedResumes => _prefs?.getStringList(_kResumeDismissed) ?? const [];

  Future<void> dismissResume(String videoId) async {
    await load();
    final list = [...dismissedResumes.where((id) => id != videoId), videoId];
    await _prefs!.setStringList(_kResumeDismissed, list.length > 150 ? list.sublist(list.length - 150) : list);
    notifyListeners();
  }

  /// Fork: closing the Resume card closes it for every unfinished video seen
  /// so far, not only the one shown (the next one took its place). A video
  /// played afterwards offers resuming again.
  Future<void> dismissAllResumes() async {
    await load();
    final ids = <String>{...dismissedResumes, ...recentProgressIds.take(100), ?_lastVideo?['id']?.toString()};
    final list = ids.toList();
    await _prefs!.setStringList(_kResumeDismissed, list.length > 150 ? list.sublist(list.length - 150) : list);
    notifyListeners();
  }

  /// Video ids with saved progress, most recently saved first.
  Iterable<String> get recentProgressIds => _progress.keys.toList().reversed;

  /// Saved position and length of [videoId] in seconds.
  ({double position, double duration})? progressOf(String videoId) {
    final p = _progress[videoId];
    if (p == null || p[1] <= 0) return null;
    return (position: p[0], duration: p[1]);
  }

  /// Fraction of [videoId] watched, for the progress bar on its thumbnail.
  double? progressFraction(String videoId) {
    final p = _progress[videoId];
    if (p == null || p[1] <= 0) return null;
    return (p[0] / p[1]).clamp(0.0, 1.0);
  }

  /// Records where [videoId] is. Kept in memory and written to its own file
  /// at most every 30 s (or right away with [flush]: pause, video change,
  /// close), so playback does not rewrite the whole settings file every few
  /// seconds. Listeners hear about it when it is written, or at once when the
  /// video becomes watched.
  Future<void> saveProgress(String videoId, double position, double duration, {bool flush = false}) async {
    await load();
    // Watched again: it may be offered for resuming again.
    if (dismissedResumes.contains(videoId)) {
      await _prefs!.setStringList(_kResumeDismissed, [...dismissedResumes.where((id) => id != videoId)]);
    }
    final wasWatched = (progressFraction(videoId) ?? 0) >= 0.95;
    _progress.remove(videoId);
    if (duration > 0 && position >= duration * 0.95) {
      _progress[videoId] = [duration, duration];
    } else {
      _progress[videoId] = [position, duration];
    }
    while (_progress.length > _maxProgress) {
      _progress.remove(_progress.keys.first);
    }
    final nowWatched = (progressFraction(videoId) ?? 0) >= 0.95;
    _progressDirty = true;
    if (flush || nowWatched != wasWatched) {
      await flushProgress();
    } else {
      _progressTimer ??= Timer(const Duration(seconds: 30), () => unawaited(flushProgress()));
    }
  }

  /// Fork: positions from the account's history ([items] newest first).
  /// Taken over when the video has no position here or the account is
  /// further along; returns how many were.
  Future<int> mergeAccountProgress(List<({String id, double percent, int seconds})> items) async {
    await load();
    var changed = 0;
    // Fork: what the account's history holds never goes back to it (it would
    // count as watched again just now).
    final synced = historySynced;
    final inHistory = <String, double>{};
    // Oldest first, so the newest ends up most recent.
    for (final i in items.reversed) {
      if (i.percent <= 0) continue;
      final local = progressOf(i.id);
      final duration = i.seconds > 0 ? i.seconds.toDouble() : local?.duration ?? 0;
      if (duration <= 0) continue;
      final position = i.percent >= 95 ? duration : duration * i.percent / 100;
      final sent = synced[i.id];
      if (!synced.containsKey(i.id) || (sent != null && position.floor() > sent)) inHistory[i.id] = position;
      if (local != null && local.position + 15 >= position) continue;
      if (dismissedResumes.contains(i.id) && i.percent < 95) continue;
      _progress.remove(i.id);
      _progress[i.id] = [position, duration];
      changed++;
    }
    if (inHistory.isNotEmpty) await _markHistorySynced(inHistory);
    if (changed == 0) return 0;
    while (_progress.length > _maxProgress) {
      _progress.remove(_progress.keys.first);
    }
    _progressDirty = true;
    await flushProgress();
    return changed;
  }

  /// Fork: takes [videoId] out of Continue watching (its saved position
  /// goes; it stays marked as opened).
  Future<void> removeProgress(String videoId) async {
    await load();
    if (_progress.remove(videoId) == null) return;
    _progressDirty = true;
    await flushProgress();
  }

  /// Fork: empties Continue watching: every unfinished position goes,
  /// finished videos keep theirs (their "watched" bar).
  Future<int> clearUnfinishedProgress() async {
    await load();
    final unfinished = [
      for (final e in _progress.entries)
        if (e.value[1] > 0 && e.value[0] > 0 && e.value[0] / e.value[1] < 0.95) e.key,
    ];
    if (unfinished.isEmpty) return 0;
    for (final id in unfinished) {
      _progress.remove(id);
    }
    _progressDirty = true;
    await flushProgress();
    return unfinished.length;
  }

  bool _progressDirty = false;
  Timer? _progressTimer;

  /// Saves run one after another: two of them never share the temporary file.
  Future<void> _progressSaves = Future.value();

  /// Writes pending progress to disk and tells listeners.
  Future<void> flushProgress() {
    _progressTimer?.cancel();
    _progressTimer = null;
    if (!_progressDirty) return _progressSaves;
    _progressDirty = false;
    notifyListeners();
    return _progressSaves = _progressSaves.then((_) => _writeProgress());
  }

  Future<void> _writeProgress() async {
    try {
      final file = await _progressFile();
      final tmp = File('${file.path}.tmp');
      await tmp.writeAsString(jsonEncode(_progress), flush: true);
      await tmp.rename(file.path);
    } catch (e) {
      _progressDirty = true;
      appLogger.w('YouTube progress not saved', error: e);
    }
  }

  static Future<File> _progressFile() async {
    final dir = await getApplicationSupportDirectory();
    return File(pathlib.join(dir.path, 'youtube_progress.json'));
  }

  static Map<String, List<double>> _decodeProgress(String? raw) {
    try {
      final decoded = raw == null ? const <String, dynamic>{} : jsonDecode(raw) as Map<String, dynamic>;
      return {
        for (final e in decoded.entries)
          if (e.value is List && (e.value as List).length == 2)
            e.key: [((e.value as List)[0] as num).toDouble(), ((e.value as List)[1] as num).toDouble()],
      };
    } catch (_) {
      return {};
    }
  }

  /// From its own file; moves an older copy out of the settings file.
  static Future<Map<String, List<double>>> _readProgress(SharedPreferences prefs) async {
    try {
      final file = await _progressFile();
      if (await file.exists()) return _decodeProgress(await file.readAsString());
      final legacy = prefs.getString(_kProgress);
      if (legacy == null) return {};
      final progress = _decodeProgress(legacy);
      await file.writeAsString(jsonEncode(progress), flush: true);
      await prefs.remove(_kProgress);
      return progress;
    } catch (_) {
      return _decodeProgress(prefs.getString(_kProgress));
    }
  }

  bool isWatched(String videoId) => _watched?.contains(videoId) ?? false;

  int channelOpens(String channelId) => _channelOpens?[channelId] ?? 0;

  /// Records that [videoId] from [channelId] was opened.
  Future<void> markOpened(String videoId, String channelId) async {
    await load();
    final watched = _watched!;
    if (watched.add(videoId)) {
      if (watched.length > _maxWatched) {
        final trimmed = watched.toList().sublist(watched.length - _maxWatched);
        _watched = trimmed.toSet();
      }
      await _prefs!.setStringList(_kWatched, _watched!.toList());
      final opens = _channelOpens!;
      opens[channelId] = (opens[channelId] ?? 0) + 1;
      await _prefs!.setString(_kChannelOpens, jsonEncode(opens));
    }
    notifyListeners();
  }
}
