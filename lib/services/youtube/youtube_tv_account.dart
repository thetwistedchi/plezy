import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../../utils/app_logger.dart';
import 'secure_token_store.dart';
import 'youtube_channels.dart';
import 'youtube_player_stamp.dart';
import 'youtube_service.dart';

/// Fork: the YouTube account signed in the way YouTube's TV apps do it: the
/// app shows a code that is entered at google.com/device on a phone or PC.
/// Google's normal sign-in page refuses embedded browsers (Android's
/// WebView), this one doesn't, so the account lists (History, Watch later,
/// Recommended) work where the youtube.com sign-in of the player can't.
///
/// The client is the one of YouTube's own TV web app (youtube.com/tv), so
/// the same sign-in could later also sign in that app when it is used as
/// the player (YouTube Premium without ads): [clientId] and the refresh
/// token are kept together for that.
class YouTubeTvAccount extends ChangeNotifier {
  YouTubeTvAccount._();

  static final YouTubeTvAccount instance = YouTubeTvAccount._();

  // YouTube TV (TVHTML5), as on youtube.com/tv. Kept with the token: a
  // token only refreshes with the client it was issued to.
  static const defaultClientId = '861556708454-d6dlm3lh05idd8npek18k6be8ba3oc68.apps.googleusercontent.com';
  static const defaultClientSecret = 'SboVhoG9s0rNafixCSGGKXAT';
  static const _scope = 'http://gdata.youtube.com https://www.googleapis.com/auth/youtube-paid-content';
  static const _tvClientVersion = '7.20250219.14.00';
  static const _tvAgent = 'Mozilla/5.0 (ChromiumStylePlatform) Cobalt/Version';

  /// Fork: how the player request names the TV app, best first ([_tvApp] is
  /// the one YouTube took last). The lists stay with the older version, whose
  /// pages are the ones read here.
  static const _tvApps = [
    (
      version: '7.20260707.07.00',
      agent:
          'Mozilla/5.0 (ChromiumStylePlatform) Cobalt/25.lts.30.1034943-gold (unlike Gecko), '
          'Unknown_TV_Unknown_0/Unknown (Unknown, Unknown)',
    ),
    (version: _tvClientVersion, agent: _tvAgent),
  ];
  int _tvApp = 0;

  static const _kClient = 'youtube_tv_client';
  static const _kAccount = 'youtube_tv_account_name';

  final SecureTokenStore _tokenStore = SecureTokenStore('youtube_tv_refresh_token');
  final http.Client _http = http.Client();

  /// For a connection that stopped answering.
  static const _timeout = Duration(seconds: 30);
  SharedPreferences? _prefs;

  String _refreshToken = '';
  String clientId = defaultClientId;
  String clientSecret = defaultClientSecret;
  String? _accessToken;
  DateTime _accessExpiry = DateTime.fromMillisecondsSinceEpoch(0);

  /// The account's name, when YouTube reported one.
  String? accountName;

  bool get isSignedIn => _refreshToken.isNotEmpty;

  /// The running sign-in: the code to enter and where.
  final ValueNotifier<({String code, String url})?> pending = ValueNotifier(null);
  bool _cancelled = false;

  /// The refresh token, for signing in YouTube's TV web app as the player
  /// later (with [clientId]).
  String get refreshToken => _refreshToken;

  Future<void> load() async {
    if (_prefs != null) return;
    _prefs = await SharedPreferences.getInstance();
    _refreshToken = await _tokenStore.read() ?? '';
    final client = _prefs!.getString(_kClient);
    if (client != null && client.contains('|')) {
      final parts = client.split('|');
      clientId = parts[0];
      clientSecret = parts[1];
    }
    accountName = _prefs!.getString(_kAccount);
    notifyListeners();
  }

  /// Signs in with a code: [pending] shows the code until it was entered
  /// (or it timed out). Returns null on success, else the reason.
  Future<String?> signIn() async {
    await load();
    _cancelled = false;
    try {
      final r = await _http
          .post(
            Uri.parse('https://oauth2.googleapis.com/device/code'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({
              'client_id': clientId,
              'scope': _scope,
              'device_id': _deviceId(),
              'device_model': 'ytlr::',
            }),
          )
          .timeout(_timeout);
      final code = jsonDecode(r.body) as Map<String, dynamic>;
      final userCode = code['user_code'] as String?;
      final deviceCode = code['device_code'] as String?;
      if (r.statusCode != 200 || userCode == null || deviceCode == null) {
        return 'Google: ${code['error_description'] ?? code['error'] ?? r.statusCode}';
      }
      pending.value = (code: userCode, url: code['verification_url'] as String? ?? 'https://www.google.com/device');
      var interval = (code['interval'] as num?)?.toInt() ?? 5;
      final until = DateTime.now().add(Duration(seconds: (code['expires_in'] as num?)?.toInt() ?? 1800));
      while (DateTime.now().isBefore(until) && !_cancelled) {
        await Future<void>.delayed(Duration(seconds: interval));
        if (_cancelled) break;
        final http.Response t;
        try {
          t = await _http
              .post(
                Uri.parse('https://oauth2.googleapis.com/token'),
                headers: {'Content-Type': 'application/json'},
                body: jsonEncode({
                  'client_id': clientId,
                  'client_secret': clientSecret,
                  'device_code': deviceCode,
                  'grant_type': 'urn:ietf:params:oauth:grant-type:device_code',
                }),
              )
              .timeout(_timeout);
        } catch (e) {
          // A short network problem: the next round asks again.
          appLogger.d('YouTube TV sign-in: no answer this time', error: e);
          continue;
        }
        final token = jsonDecode(t.body) as Map<String, dynamic>;
        switch (token['error']) {
          case null:
            _accessToken = token['access_token'] as String?;
            _accessExpiry = DateTime.now().add(
              Duration(seconds: ((token['expires_in'] as num?)?.toInt() ?? 3600) - 60),
            );
            _refreshToken = token['refresh_token'] as String? ?? '';
            await _tokenStore.write(_refreshToken);
            await _prefs!.setString(_kClient, '$clientId|$clientSecret');
            unawaited(_loadAccountName());
            // Fork: the subscriptions fill the feed right away.
            if (_refreshToken.isNotEmpty) unawaited(importSubscriptions());
            notifyListeners();
            return _refreshToken.isEmpty ? 'Google sent no refresh token' : null;
          case 'authorization_pending':
            continue;
          case 'slow_down':
            interval += 5;
          case 'access_denied':
            return 'Access was denied';
          default:
            return 'Google: ${token['error_description'] ?? token['error']}';
        }
      }
      return _cancelled ? 'Cancelled' : 'The code expired';
    } catch (e) {
      appLogger.w('YouTube TV sign-in failed', error: e);
      return '$e';
    } finally {
      pending.value = null;
    }
  }

  void cancelSignIn() => _cancelled = true;

  Future<void> signOut() async {
    _gaiaId = null;
    await load();
    final token = _refreshToken;
    _refreshToken = '';
    _accessToken = null;
    accountName = null;
    await _tokenStore.write(null);
    await _prefs!.remove(_kAccount);
    notifyListeners();
    if (token.isNotEmpty) {
      unawaited(
        _http
            .post(Uri.parse('https://oauth2.googleapis.com/revoke'), body: {'token': token})
            .then((_) {}, onError: (_) {}),
      );
    }
  }

  static String _deviceId() {
    final r = Random.secure();
    String hex(int n) => List.generate(n, (_) => r.nextInt(16).toRadixString(16)).join();
    return '${hex(8)}-${hex(4)}-4${hex(3)}-a${hex(3)}-${hex(12)}';
  }

  Future<String?> _token() async {
    await load();
    if (!isSignedIn) return null;
    if (_accessToken != null && DateTime.now().isBefore(_accessExpiry)) return _accessToken;
    final r = await _http
        .post(
          Uri.parse('https://oauth2.googleapis.com/token'),
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode({
            'client_id': clientId,
            'client_secret': clientSecret,
            'refresh_token': _refreshToken,
            'grant_type': 'refresh_token',
          }),
        )
        .timeout(_timeout);
    final json = jsonDecode(r.body) as Map<String, dynamic>;
    if (json['error'] == 'invalid_grant') {
      appLogger.w('YouTube TV sign-in ended (invalid_grant)');
      await signOut();
      return null;
    }
    _accessToken = json['access_token'] as String?;
    _accessExpiry = DateTime.now().add(Duration(seconds: ((json['expires_in'] as num?)?.toInt() ?? 3600) - 60));
    return _accessToken;
  }

  /// InnerTube as YouTube's TV app, signed in.
  Future<Map<String, dynamic>?> _innertube(
    String endpoint,
    Map<String, dynamic> body, {
    bool web = false,
    String webVersion = _webClientVersion,
  }) async {
    final token = await _token();
    if (token == null) return null;
    // Fork: the same sign-in as the web client, for pages the TV app shows
    // with less (the bell's choices).
    if (web) {
      final r = await _webPost(endpoint, token, body, version: webVersion);
      if (r.statusCode != 200) {
        appLogger.d('YouTube web $endpoint: HTTP ${r.statusCode}');
        return null;
      }
      // Fork: web pages are large (history: several hundred KB each);
      // decoded off the UI thread so lists don't stutter meanwhile.
      return compute(_decodeJson, r.bodyBytes);
    }
    final r = await _tvPost(endpoint, token, body);
    if (r.statusCode != 200) {
      appLogger.d('YouTube TV $endpoint: HTTP ${r.statusCode}');
      return null;
    }
    return jsonDecode(utf8.decode(r.bodyBytes)) as Map<String, dynamic>;
  }

  Future<http.Response> _tvPost(
    String endpoint,
    String token,
    Map<String, dynamic> body, {
    String version = _tvClientVersion,
    String agent = _tvAgent,
  }) => _http
      .post(
        Uri.parse('https://www.youtube.com/youtubei/v1/$endpoint?prettyPrint=false'),
        headers: {
          'Content-Type': 'application/json',
          'Authorization': 'Bearer $token',
          'X-Youtube-Client-Name': '7',
          'X-Youtube-Client-Version': version,
          'User-Agent': agent,
        },
        body: jsonEncode({
          'context': {
            'client': {
              'clientName': 'TVHTML5',
              'clientVersion': version,
              // Fork: English, so counts and ages ("3 days ago") can be read.
              'hl': 'en',
            },
          },
          ...body,
        }),
      )
      .timeout(_timeout);

  static const _webClientVersion = '2.20251210.01.00';

  Future<http.Response> _webPost(
    String endpoint,
    String token,
    Map<String, dynamic> body, {
    String version = _webClientVersion,
  }) {
    return _http
        .post(
          Uri.parse('https://www.youtube.com/youtubei/v1/$endpoint?prettyPrint=false'),
          headers: {
            'Content-Type': 'application/json',
            'Authorization': 'Bearer $token',
            'X-Youtube-Client-Name': '1',
            'X-Youtube-Client-Version': version,
            'Origin': 'https://www.youtube.com',
          },
          body: jsonEncode({
            'context': {
              'client': {'clientName': 'WEB', 'clientVersion': version, 'hl': 'en'},
            },
            ...body,
          }),
        )
        .timeout(_timeout);
  }

  /// Fork: the access token of the sign-in (null when signed out), for the
  /// cast screen to connect as this account.
  Future<String?> accessToken() async {
    try {
      return await _token();
    } catch (e) {
      appLogger.d('YouTube TV token failed', error: e);
      return null;
    }
  }

  String? _gaiaId;

  /// Fork: the account's id as YouTube's cast channel names it
  /// ("obfuscatedGaiaId", from the account list); null when unknown.
  Future<String?> obfuscatedGaiaId() async {
    if (_gaiaId != null) return _gaiaId;
    final r = await _innertube('account/accounts_list', const {});
    String? id;
    _walk(r, (o) {
      final v = o['obfuscatedGaiaId'];
      if (id == null && v is String && v.isNotEmpty) id = v;
    });
    // The web client's datasync id starts with it ("id||…").
    if (id == null) {
      final datasync = (r?['responseContext'] as Map?)?['mainAppWebResponseContext'] as Map?;
      final value = datasync?['datasyncId'];
      if (value is String && value.contains('||')) id = value.split('||').first;
    }
    _gaiaId = id;
    return id;
  }

  Future<void> _loadAccountName() async {
    final r = await _innertube('account/accounts_list', const {});
    String? name;
    _walk(r, (o) {
      if (name == null && o['accountName'] is Map) name = _text(o['accountName']);
    });
    if (name != null && name!.isNotEmpty) {
      accountName = name;
      await _prefs?.setString(_kAccount, name!);
      notifyListeners();
    }
  }

  /// A list of the account (History "FEhistory", Watch later "VLWL",
  /// Recommended "FEwhat_to_watch"), up to [pages] pages: id, title,
  /// channel, channel id, seconds and percent watched (-1 for none), the
  /// same fields the youtube.com reading of Windows gives. Stops early once
  /// [atLeast] videos are read.
  Future<List<Map<String, dynamic>>?> browse(String browseId, {int pages = 5, int? atLeast}) async {
    var page = await _innertube('browse', {'browseId': browseId});
    if (page == null) return null;
    final out = <Map<String, dynamic>>[];
    final seen = <String>{};
    for (var i = 0; i < pages && page != null; i++) {
      String? continuation;
      _walk(page, (o) {
        final tile = o['tileRenderer'];
        if (tile is Map<String, dynamic>) {
          final item = _tile(tile);
          if (item != null && seen.add(item['id'] as String)) out.add(item);
        }
        final next = o['nextContinuationData'] ?? o['continuationCommand'];
        if (continuation == null && next is Map && next['continuation'] is String) {
          continuation = next['continuation'] as String;
        } else if (continuation == null && next is Map && next['token'] is String) {
          continuation = next['token'] as String;
        }
      });
      if (continuation == null || (atLeast != null && out.length >= atLeast)) break;
      page = await _innertube('browse', {'continuation': continuation});
    }
    appLogger.d('YouTube TV browse $browseId: ${out.length} videos');
    return out;
  }

  /// One video tile of the TV app's lists.
  static Map<String, dynamic>? _tile(Map<String, dynamic> tile) {
    // Playlists and channels have tiles of their own.
    final type = tile['contentType'];
    if (type is String && type != 'TILE_CONTENT_TYPE_VIDEO') return null;
    String? id;
    _walk(tile['onSelectCommand'], (o) {
      if (id == null && o['watchEndpoint'] is Map && o['watchEndpoint']['videoId'] is String) {
        id = o['watchEndpoint']['videoId'] as String;
      }
    });
    if (id == null) return null;
    final meta = tile['metadata']?['tileMetadataRenderer'];
    final title = meta is Map ? _text(meta['title']) : '';
    var channel = '';
    var channelId = '';
    if (meta is Map && meta['lines'] is List && (meta['lines'] as List).isNotEmpty) {
      final first = (meta['lines'] as List).first;
      // No `?[` inside a conditional: it reads as a second `? :`.
      final line = first is Map ? first['lineRenderer'] : null;
      final items = line is Map ? line['items'] : null;
      if (items is List && items.isNotEmpty) channel = _text(items.first['lineItemRenderer']?['text']);
    }
    _walk(tile['menu'], (o) {
      if (channelId.isEmpty && o['browseEndpoint'] is Map) {
        final b = o['browseEndpoint']['browseId'];
        if (b is String && b.startsWith('UC')) channelId = b;
      }
    });
    var percent = -1.0;
    var seconds = 0;
    _walk(tile['header'], (o) {
      final resume = o['thumbnailOverlayResumePlaybackRenderer'];
      if (percent < 0 && resume is Map) percent = (resume['percentDurationWatched'] as num?)?.toDouble() ?? 0;
      final time = o['thumbnailOverlayTimeStatusRenderer'];
      if (seconds == 0 && time is Map) seconds = _clock(_text(time['text']));
    });
    // Fork: views and age ("1.2M views", "3 days ago") from the other lines.
    var views = 0;
    var age = -1;
    _walk(meta is Map ? meta['lines'] : null, (o) {
      final item = o['lineItemRenderer'];
      if (item is! Map) return;
      final text = _text(item['text']);
      if (text.contains('view')) views = _count(text) ?? views;
      if (text.contains('ago')) age = _ageSeconds(text);
    });
    return {'id': id, 't': title, 'c': channel, 'ci': channelId, 's': seconds, 'p': percent, 'v': views, 'a': age};
  }

  static int? _count(String text) {
    final m = RegExp(r'([\d.,]+)\s*([KMB])?\b').firstMatch(text);
    if (m == null) return null;
    final raw = m.group(1)!;
    final suffix = m.group(2);
    if (suffix == null) return int.tryParse(raw.replaceAll(RegExp(r'[.,]'), ''));
    final value = double.tryParse(raw.replaceAll(',', '.')) ?? 0;
    return (value *
            switch (suffix) {
              'K' => 1e3,
              'M' => 1e6,
              _ => 1e9,
            })
        .round();
  }

  static int _ageSeconds(String text) {
    final m = RegExp(r'(\d+)\s+(second|minute|hour|day|week|month|year)').firstMatch(text);
    if (m == null) return -1;
    final n = int.parse(m.group(1)!);
    return n *
        switch (m.group(2)) {
          'second' => 1,
          'minute' => 60,
          'hour' => 3600,
          'day' => 86400,
          'week' => 604800,
          'month' => 2592000,
          _ => 31536000,
        };
  }

  // ---- Fork: likes, subscriptions, playlists, recommendations ----

  /// The account's rating of a video: 'like', 'dislike' or 'none'.
  Future<String?> myRating(String videoId) async {
    final page = await _innertube('next', {'videoId': videoId});
    if (page == null) return null;
    // Fork: the page also holds other videos (up next, related), some with
    // their own like status; the first one found was taken for this video.
    // The status counts only from this video's like button (its target is
    // this video), else from a button that names no other video.
    String? own;
    String? unnamed;
    final others = <String>{};
    _walk(page, (o) {
      final s = o['likeStatus'];
      if (s is! String) return;
      final target = o['target'];
      final id = target is Map ? target['videoId'] : o['videoId'];
      if (id == videoId) {
        own ??= s;
      } else if (id is String) {
        others.add(id);
      } else {
        unnamed ??= s;
      }
    });
    final status = own ?? unnamed;
    if (own == null && others.isNotEmpty) {
      appLogger.d('YouTube TV rating of $videoId: skipped ${others.length} other videos, own ${status ?? 'none'}');
    }
    return switch (status) {
      'LIKE' => 'like',
      'DISLIKE' => 'dislike',
      _ => 'none',
    };
  }

  /// Likes, dislikes ('like', 'dislike') or clears ('none') the rating.
  Future<bool> rate(String videoId, String rating) async {
    final endpoint = switch (rating) {
      'like' => 'like/like',
      'dislike' => 'like/dislike',
      _ => 'like/removelike',
    };
    final r = await _innertube(endpoint, {
      'target': {'videoId': videoId},
    });
    return r != null;
  }

  /// Fork: whether the account follows [channelId] and its bell setting
  /// ('all', 'personalized', 'none'), with what changing the bell takes.
  /// Null when the channel page couldn't be read.
  Future<YtChannelSubscription?> channelSubscription(String channelId) async {
    final page = await _innertube('browse', {'browseId': channelId});
    if (page == null) return null;
    final result = YtChannelSubscription._read(page);
    // The TV page may leave out the bell's choices; the web page has them.
    if (result.subscribed && result.bellParams.isEmpty) {
      final web = await _innertube('browse', {'browseId': channelId}, web: true);
      if (web != null) {
        final more = YtChannelSubscription._read(web);
        result.bellParams.addAll(more.bellParams);
        result.bell ??= more.bell;
      }
    }
    appLogger.d(
      'YouTube TV channel $channelId: subscribed ${result.subscribed}, bell ${result.bell}, '
      'choices ${result.bellParams.keys.join(',')}',
    );
    return result;
  }

  /// Sets the bell of a subscribed channel ([params] from
  /// [YtChannelSubscription.bellParams]).
  Future<bool> setBell(String params) async {
    final r = await _innertube('notification/modify_channel_preference', {'params': params});
    if (r == null) return false;
    var failed = false;
    _walk(r, (o) {
      if (o['status'] == 'STATUS_FAILED') failed = true;
    });
    return !failed;
  }

  /// Subscribes to or unsubscribes from a channel on the account.
  Future<bool> setSubscribed(String channelId, bool on) async {
    final r = await _innertube(on ? 'subscription/subscribe' : 'subscription/unsubscribe', {
      'channelIds': [channelId],
    });
    return r != null;
  }

  /// Why the last [reportWatched] failed, for the log.
  String refusal = '';

  /// Whether that was about the request, not about the video: YouTube takes
  /// none at the moment.
  bool refusesAll = false;
  int _refusedInARow = 0;
  DateTime? _refusedAt;

  /// Fork: the account's player answer for [videoId], which carries the
  /// addresses for [reportWatched]. YouTube only gives it to a TV app that
  /// names its current player ([YouTubePlayerStamp]).
  Future<Map<String, dynamic>?> _playerAnswer(String videoId) async {
    Map<String, dynamic>? answer;
    int? tried;
    for (final renew in const [false, true]) {
      final stamp = await YouTubePlayerStamp.read(_http, renew: renew);
      // The same player as before: asking again changes nothing.
      if (renew && stamp == tried) break;
      tried = stamp;
      for (var i = 0; i < _tvApps.length; i++) {
        final index = (_tvApp + i) % _tvApps.length;
        final token = await _token();
        if (token == null) {
          refusal = 'signed out';
          return null;
        }
        final body = {
          'videoId': videoId,
          'contentCheckOk': true,
          'racyCheckOk': true,
          if (stamp != null)
            'playbackContext': {
              'contentPlaybackContext': {'html5Preference': 'HTML5_PREF_WANTS', 'signatureTimestamp': stamp},
            },
        };
        final r = await _tvPost('player', token, body, version: _tvApps[index].version, agent: _tvApps[index].agent);
        if (r.statusCode != 200) {
          refusal = 'HTTP ${r.statusCode}';
          continue;
        }
        answer = jsonDecode(utf8.decode(r.bodyBytes)) as Map<String, dynamic>;
        if (answer['playbackTracking'] is Map) {
          _tvApp = index;
          refusesAll = false;
          return answer;
        }
        final status = answer['playabilityStatus'];
        final reason = status is Map ? '${status['reason'] ?? ''}' : '';
        refusal = '${status is Map ? status['status'] : 'no status'}: $reason (player ${stamp ?? 'unknown'})';
        refusesAll = reason.contains('reload');
        // This video can't be reported, whoever asks.
        if (!refusesAll) return answer;
      }
    }
    return answer;
  }

  /// Fork: marks a video as watched up to [position] seconds in the
  /// account's history, the way YouTube's own players report a play: the
  /// video's tracking addresses from the player request, then a playback
  /// and a watch-time report.
  Future<bool> reportWatched(String videoId, double position) async {
    // Refused several times just now: not every waiting video has to ask.
    final refusedAt = _refusedAt;
    if (_refusedInARow >= 3 &&
        refusedAt != null &&
        DateTime.now().difference(refusedAt) < const Duration(seconds: 50)) {
      return false;
    }
    refusal = 'no answer';
    refusesAll = false;
    final player = await _playerAnswer(videoId);
    if (refusesAll) {
      _refusedInARow++;
      _refusedAt = DateTime.now();
      return false;
    }
    _refusedInARow = 0;
    final tracking = player?['playbackTracking'];
    if (tracking is! Map) return false;
    String? base(String key) {
      final node = tracking[key];
      return node is Map ? node['baseUrl'] as String? : null;
    }

    final playback = base('videostatsPlaybackUrl');
    final watchtime = base('videostatsWatchtimeUrl');
    if (playback == null) {
      refusal = 'no tracking address';
      return false;
    }
    const alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_';
    final random = Random.secure();
    final cpn = String.fromCharCodes(List.generate(16, (_) => alphabet.codeUnitAt(random.nextInt(64))));
    final token = await _token();
    if (token == null) return false;
    final seconds = position.toStringAsFixed(3);
    final details = player?['videoDetails'];
    final length = details is Map ? details['lengthSeconds'] : null;
    Future<bool> ping(String url, Map<String, String> extra) async {
      final uri = Uri.parse(url);
      final r = await _http
          .get(
            uri.replace(
              queryParameters: {
                ...uri.queryParameters,
                'ver': '2',
                'cpn': cpn,
                // Counted as a normal video; without it as a Short.
                'el': 'detailpage',
                if (length != null) 'len': '$length',
                ...extra,
              },
            ),
            headers: {
              'Authorization': 'Bearer $token',
              // As the app that was given the address.
              'User-Agent': _tvApps[_tvApp].agent,
            },
          )
          .timeout(_timeout);
      refusal = 'HTTP ${r.statusCode}';
      return r.statusCode >= 200 && r.statusCode < 300;
    }

    try {
      // Fork: the second report carries how far it got; without it the video
      // is in the history but not where it stopped.
      final ok =
          await ping(playback, {'cmt': '0', 'fs': '0'}) &&
          (watchtime == null || await ping(watchtime, {'cmt': seconds, 'st': '0', 'et': seconds, 'state': 'paused'}));
      appLogger.d('YouTube TV: $videoId reported at $seconds s (${ok ? 'ok' : 'failed'})');
      return ok;
    } catch (e) {
      appLogger.d('YouTube TV report failed: $e');
      rethrow;
    }
  }

  /// What YouTube recommends to the account (its home page).
  Future<List<Map<String, dynamic>>?> recommended() => browse('FEwhat_to_watch', pages: 2);

  /// Fork: the web watch page of a video as the account sees it; only this
  /// one holds the Hype button and the points. Hype came to youtube.com in
  /// December 2026, so its requests name the current web version.
  Future<Map<String, dynamic>?> webWatchPage(String videoId) =>
      _innertube('next', {'videoId': videoId}, web: true, webVersion: YouTubeService.webVersion);

  /// Fork: what YouTube's Hype button sends ([params] from the watch page).
  Future<Map<String, dynamic>?> sendHype(String params) =>
      _innertube('pdg/get_pdg_buy_flow', {'params': params}, web: true, webVersion: YouTubeService.webVersion);

  /// Fork: the page with the most hyped videos; only the web client has it.
  Future<Map<String, dynamic>?> hypeLeaderboard() =>
      _innertube('browse', {'browseId': 'FEhype_leaderboard'}, web: true, webVersion: YouTubeService.webVersion);

  /// The account's own playlists (without Watch later and Liked videos).
  Future<List<({String id, String title, int count, String? thumbnail})>?> playlists() async {
    final page = await _innertube('browse', {'browseId': 'FEplaylist_aggregation'});
    if (page == null) return null;
    final out = <({String id, String title, int count, String? thumbnail})>[];
    final seen = <String>{};
    _walk(page, (o) {
      final tile = o['tileRenderer'];
      if (tile is! Map || tile['contentType'] != 'TILE_CONTENT_TYPE_PLAYLIST') return;
      String? id;
      _walk(tile['onSelectCommand'], (c) {
        final b = c['browseEndpoint'];
        final w = c['watchEndpoint'];
        if (id == null && b is Map && b['browseId'] is String && (b['browseId'] as String).startsWith('VL')) {
          id = (b['browseId'] as String).substring(2);
        } else if (id == null && w is Map && w['playlistId'] is String) {
          id = w['playlistId'] as String;
        }
      });
      final playlistId = id;
      if (playlistId == null || playlistId == 'WL' || playlistId == 'LL' || !seen.add(playlistId)) return;
      final meta = tile['metadata'];
      final tileMeta = meta is Map ? meta['tileMetadataRenderer'] : null;
      var count = 0;
      String? thumb;
      _walk(tile, (n) {
        final t = n['text'];
        if (t != null) {
          final text = _text(t);
          if (text.contains('video')) count = _count(text) ?? count;
        }
        if (n['url'] is String && (n['url'] as String).contains('ytimg')) thumb = n['url'] as String;
      });
      out.add((id: playlistId, title: tileMeta is Map ? _text(tileMeta['title']) : '', count: count, thumbnail: thumb));
    });
    return out;
  }

  /// Adds or removes a video in one of the account's playlists.
  Future<bool> editPlaylist(String playlistId, String videoId, {required bool add}) async {
    final r = await _innertube('browse/edit_playlist', {
      'playlistId': playlistId,
      'actions': [
        add
            ? {'addedVideoId': videoId, 'action': 'ACTION_ADD_VIDEO'}
            : {'removedVideoId': videoId, 'action': 'ACTION_REMOVE_VIDEO_BY_VIDEO_ID'},
      ],
    });
    return r != null && r['status'] == 'STATUS_SUCCEEDED';
  }

  /// Adds or removes a video in Watch later.
  Future<bool> editWatchLater(String videoId, {required bool add}) => editPlaylist('WL', videoId, add: add);

  /// Fork: the subscribed channels, from the TV app's Subscriptions page:
  /// its channel list on the side, plus the channels of the videos shown.
  Future<List<LocalChannel>?> subscriptions() async {
    final found = <String, String>{};
    var anyPage = false;
    // The channel list of the Subscriptions page, and the TV app's
    // channel page where it has one.
    for (final browseId in const ['FEsubscriptions', 'FEchannels']) {
      var page = await _innertube('browse', {'browseId': browseId});
      for (var i = 0; i < 5 && page != null; i++) {
        anyPage = true;
        final before = found.length;
        _collectChannels(page, found);
        String? continuation;
        _walk(page, (o) {
          final next = o['nextContinuationData'] ?? o['continuationCommand'];
          if (continuation == null && next is Map) {
            continuation = (next['continuation'] ?? next['token']) as String?;
          }
        });
        appLogger.d('YouTube TV subscriptions: $browseId page ${i + 1}, ${found.length - before} channels');
        if (continuation == null) break;
        page = await _innertube('browse', {'continuation': continuation});
      }
    }
    if (!anyPage) return null;
    return [for (final e in found.entries) LocalChannel(e.key, e.value.isEmpty ? e.key : e.value)];
  }

  /// Every channel id in a reply, with the best name found for it: a
  /// channel tile's or tab's title, else the channel line of a video tile.
  static void _collectChannels(Object? node, Map<String, String> found) {
    String? channelOf(Object? sub) {
      String? id;
      _walk(sub, (e) {
        final b = e['browseEndpoint'];
        if (id == null && b is Map && b['browseId'] is String && (b['browseId'] as String).startsWith('UC')) {
          id = b['browseId'] as String;
        }
      });
      return id;
    }

    void put(String id, String title) {
      final known = found[id];
      if (known == null || known.isEmpty) found[id] = title;
    }

    _walk(node, (o) {
      final tab = o['tabRenderer'];
      if (tab is Map) {
        final id = channelOf(tab['endpoint']);
        if (id != null) put(id, _text(tab['title']));
      }
      final tile = o['tileRenderer'];
      if (tile is Map<String, dynamic>) {
        final meta = tile['metadata'];
        final tileMeta = meta is Map ? meta['tileMetadataRenderer'] : null;
        if (tile['contentType'] == 'TILE_CONTENT_TYPE_CHANNEL') {
          final id = channelOf(tile['onSelectCommand']);
          if (id != null) put(id, tileMeta is Map ? _text(tileMeta['title']) : '');
        } else {
          final video = _tile(tile);
          final id = video?['ci'] as String? ?? '';
          if (id.startsWith('UC')) put(id, video?['c'] as String? ?? '');
        }
      }
      // Anything else that leads to a channel; named later.
      final b = o['browseEndpoint'];
      if (b is Map && b['browseId'] is String && (b['browseId'] as String).startsWith('UC')) {
        put(b['browseId'] as String, '');
      }
    });
  }

  /// Fork: adds the account's subscriptions to the followed channels, whose
  /// uploads then fill the feed. The number added, null when it failed.
  Future<int?> importSubscriptions() async {
    final channels = await subscriptions();
    if (channels == null) {
      appLogger.w('YouTube TV: subscriptions could not be read');
      return null;
    }
    // Names that weren't in the reply come from the channel's feed (only
    // for channels not followed yet).
    await YouTubeChannels.instance.load();
    final named = <LocalChannel>[];
    final queue = [
      for (final c in channels)
        if (!YouTubeChannels.instance.contains(c.id)) c,
    ];
    Future<void> worker() async {
      while (queue.isNotEmpty) {
        final c = queue.removeLast();
        if (c.title != c.id) {
          named.add(c);
          continue;
        }
        final feed = await YouTubeService.instance.channelFeed(c.id);
        final title = feed.isEmpty ? '' : feed.first.channelTitle;
        named.add(LocalChannel(c.id, title.isEmpty ? c.id : title));
      }
    }

    await Future.wait(List.generate(8, (_) => worker()));
    final added = await YouTubeChannels.instance.addAll(named);
    _lastImport = DateTime.now();
    appLogger.i('YouTube TV: ${channels.length} subscriptions, $added new');
    return added;
  }

  DateTime? _lastImport;

  /// Fork: keeps the followed channels in step with the account: new
  /// subscriptions are added at most every [every].
  Future<void> syncSubscriptions({Duration every = const Duration(hours: 12), bool force = false}) async {
    if (!isSignedIn) return;
    final last = _lastImport;
    if (!force && last != null && DateTime.now().difference(last) < every) return;
    await importSubscriptions();
  }

  static Map<String, dynamic> _decodeJson(List<int> bytes) => jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;

  static void _walk(Object? o, void Function(Map<String, dynamic>) fn) {
    if (o is Map<String, dynamic>) {
      fn(o);
      for (final v in o.values) {
        _walk(v, fn);
      }
    } else if (o is List) {
      for (final v in o) {
        _walk(v, fn);
      }
    }
  }

  static String _text(Object? t) {
    if (t is! Map) return '';
    if (t['simpleText'] is String) return t['simpleText'] as String;
    if (t['runs'] is List) return (t['runs'] as List).map((r) => r is Map ? r['text'] ?? '' : '').join();
    return '';
  }

  /// "1:02:03" or "4:05" in seconds.
  static int _clock(String s) {
    final parts = s.trim().split(':').map(int.tryParse).toList();
    if (parts.isEmpty || parts.any((p) => p == null)) return 0;
    return parts.fold<int>(0, (sum, p) => sum * 60 + p!);
  }
}

/// Fork: a channel's subscription on the account and its bell.
class YtChannelSubscription {
  YtChannelSubscription({required this.subscribed, this.bell, Map<String, String>? bellParams})
    : bellParams = bellParams ?? {};

  bool subscribed;

  /// 'all', 'personalized' or 'none'; null when unknown.
  String? bell;

  /// Each bell choice ('all', 'personalized', 'none') with the request
  /// parameters that set it.
  final Map<String, String> bellParams;

  static String? _bellOf(String? iconType) => switch (iconType) {
    'NOTIFICATIONS_ACTIVE' => 'all',
    'NOTIFICATIONS_NONE' => 'personalized',
    'NOTIFICATIONS_OFF' => 'none',
    _ => null,
  };

  static YtChannelSubscription _read(Map<String, dynamic> page) {
    final result = YtChannelSubscription(subscribed: false);
    var foundButton = false;
    void walk(Object? o) {
      if (o is Map) {
        final sub = o['subscribeButtonRenderer'];
        if (sub is Map && sub['subscribed'] is bool && !foundButton) {
          foundButton = true;
          result.subscribed = sub['subscribed'] as bool;
        }
        // Newer pages: a view model with the state.
        final model = o['subscribeButtonViewModel'];
        if (model is Map && !foundButton) {
          final state = model['subscribeButtonContent'] ?? model['stateEntityStoreKey'];
          if (state is Map && state['isSubscribed'] is bool) {
            foundButton = true;
            result.subscribed = state['isSubscribed'] as bool;
          }
        }
        // The bell button: its current state's icon.
        final toggle = o['subscriptionNotificationToggleButtonRenderer'];
        if (toggle is Map && result.bell == null) {
          final current = toggle['currentStateId'];
          for (final state in (toggle['states'] as List? ?? const [])) {
            if (state is! Map || state['stateId'] != current) continue;
            String? icon;
            void findIcon(Object? n) {
              if (n is Map) {
                if (icon == null && n['iconType'] is String) icon = n['iconType'] as String;
                n.values.forEach(findIcon);
              } else if (n is List) {
                n.forEach(findIcon);
              }
            }

            findIcon(state);
            result.bell = _bellOf(icon);
          }
        }
        // A bell choice: an item with an icon and the request that sets it.
        final icon = o['icon'];
        final iconType = icon is Map ? icon['iconType'] as String? : null;
        final choice = _bellOf(iconType);
        if (choice != null) {
          String? params;
          void findParams(Object? n) {
            if (n is Map) {
              final endpoint = n['modifyChannelNotificationPreferenceEndpoint'];
              if (params == null && endpoint is Map && endpoint['params'] is String) {
                params = endpoint['params'] as String;
              }
              n.values.forEach(findParams);
            } else if (n is List) {
              n.forEach(findParams);
            }
          }

          findParams(o['serviceEndpoint'] ?? o['command'] ?? o['navigationEndpoint']);
          final found = params;
          if (found != null) {
            result.bellParams.putIfAbsent(choice, () => found);
            if (o['isSelected'] == true) result.bell = choice;
          }
        }
        o.values.forEach(walk);
      } else if (o is List) {
        o.forEach(walk);
      }
    }

    walk(page);
    return result;
  }
}
