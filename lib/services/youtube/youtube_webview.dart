import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../../utils/app_logger.dart';
import 'youtube_service.dart';
import 'youtube_settings.dart';
import 'youtube_tv_account.dart';

/// Shared WebView2 setup for the YouTube player and the YouTube web sign-in.
///
/// Both use one browser profile (its own folder in the app's support
/// directory), so signing in to youtube.com once gives the embedded player
/// the account's YouTube Premium. The player page is served from a virtual
/// https host, because YouTube refuses embeds without a proper origin.
class YouTubeWebView {
  YouTubeWebView._();

  static const String host = 'plezy-yt.local';

  /// The cache limit the running browser was started with, in MB. Changing
  /// the setting takes effect at the next app start.
  static int? activeCacheLimitMb;

  /// The player's browser profile folder and Chromium arguments, set by
  /// [ensureReady]. Every WebView on this profile must use the same ones.
  static String? profilePath;
  static String? browserArguments;

  static const _cacheFolders = {'Cache', 'Code Cache', 'GPUCache', 'Service Worker', 'DawnCache', 'ShaderCache'};
  static Future<String>? _ready;

  /// The hidden youtube.com views (player sign-in, history, likes): Windows.
  static bool get isSupported => Platform.isWindows;

  /// Fork: the in-app player: WebView2 on Windows, the Android WebView
  /// (android/.../youtube/YouTubeWebPlugin.kt) on Android.
  static bool get hasPlayer => Platform.isWindows || Platform.isAndroid;

  // Fork: the YouTube tab also runs on Android (beta); the account lists
  // come from the sign-in with a code there.
  static bool get tabSupported => Platform.isWindows || Platform.isAndroid;

  static String get tabLabel => Platform.isAndroid ? 'YouTube (Beta)' : 'YouTube';

  /// Initializes the WebView2 environment once and writes the player page.
  /// Returns the folder the virtual host serves.
  static Future<String> ensureReady() => _ready ??= _init();

  static Future<String> _init() async {
    final support = await getApplicationSupportDirectory();
    final sep = Platform.pathSeparator;
    final profile = Directory('${support.path}${sep}youtube_webview');
    final pageDir = Directory('${support.path}${sep}youtube_player');
    await profile.create(recursive: true);
    await pageDir.create(recursive: true);
    await File('${pageDir.path}${sep}player.html').writeAsString(playerHtml, flush: true);
    await YouTubeSettings.instance.load();
    final limitMb = YouTubeSettings.instance.playerCacheLimitMb;
    activeCacheLimitMb = limitMb;
    profilePath = profile.path;
    // Chromium pauses or throttles pages it thinks are hidden or covered;
    // its occlusion check gets confused with several monitors.
    browserArguments = [
      '--autoplay-policy=no-user-gesture-required',
      '--disk-cache-size=${limitMb * 1024 * 1024}',
      '--disable-background-timer-throttling',
      '--disable-renderer-backgrounding',
      '--disable-backgrounding-occluded-windows',
      '--disable-features=CalculateNativeWinOcclusion',
    ].join(' ');
    return pageDir.path;
  }

  static Future<Directory> _profileDir() async {
    final support = await getApplicationSupportDirectory();
    return Directory('${support.path}${Platform.pathSeparator}youtube_webview');
  }

  /// Bytes used by the player's browser caches (not its cookies/sign-in).
  static Future<int> cacheSize() async {
    final profile = await _profileDir();
    if (!await profile.exists()) return 0;
    var total = 0;
    try {
      await for (final entity in profile.list(recursive: true, followLinks: false)) {
        if (entity is! File) continue;
        final parts = entity.path.split(Platform.pathSeparator);
        if (!parts.any(_cacheFolders.contains)) continue;
        try {
          total += await entity.length();
        } catch (_) {}
      }
    } catch (e) {
      appLogger.d('WebView2 cache size: $e');
    }
    return total;
  }

  static const MethodChannel _channel = MethodChannel('com.plezy.retrowave/youtube_web');

  /// The installed WebView2 runtime's version, or null without one.
  static Future<String?> runtimeVersion() async {
    try {
      return await _channel.invokeMethod<String>('runtimeVersion');
    } catch (_) {
      return null;
    }
  }

  static Future<Map<String, String?>> _profileArgs() async {
    await ensureReady();
    return {'userDataFolder': profilePath, 'arguments': browserArguments};
  }

  /// Clears the player's browser cache and keeps the YouTube sign-in.
  static Future<void> clearCache() => _authRun('clearCache');

  /// Removes the player's YouTube cookies (signs out).
  static Future<void> clearCookies() => _authRun('clearCookies');

  /// Runs [action] on the sign-in view, or on a hidden one opened for it and
  /// closed afterwards (the native side says which).
  static Future<void> _authRun(String action) async {
    final bool? temporary;
    try {
      temporary = await _channel.invokeMethod<bool>('authRun', {...await _profileArgs(), 'action': action});
    } catch (_) {
      if (!_signInOpen) await closeSignIn().catchError((_) {});
      rethrow;
    }
    if (temporary == true && !_signInOpen) {
      // Outside the WebView's callback, so closing it is safe.
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await closeSignIn();
    }
  }

  /// Opens the interactive sign-in view on the player's profile at [url].
  static Future<void> openSignIn(Uri url) async {
    _signInOpen = true;
    await _channel.invokeMethod<void>('authOpen', {...await _profileArgs(), 'url': url.toString()});
  }

  static bool _signInOpen = false;

  static Future<void> _historyChain = Future<void>.value();

  /// Video id → position sent this run (a later, further one is sent again).
  static final Map<String, double> _historyDone = {};
  static DateTime? _backfilledAt;

  /// Reports YouTube refused this run, per video: one it never takes
  /// (removed, private) isn't tried forever.
  static final Map<String, int> _historyFailed = {};
  static const _historyTries = 4;

  /// Failures logged this round: the first few say enough.
  static int _historyWarnings = 0;
  static Timer? _historyRetry;
  static int _historyRetries = 0;

  /// With the setting on: the videos watched in the app (at least 30
  /// seconds) that the YouTube history doesn't have yet go there, one after
  /// another in the background. At the start, when the YouTube page comes
  /// back into view (at most every 10 minutes) and after a failed report
  /// ([retry]): a tablet is often offline or put aside right after watching.
  static Future<int> backfillHistory({bool now = false, bool retry = false}) async {
    if (!YouTubeTvAccount.instance.isSignedIn) return 0;
    final last = _backfilledAt;
    if (!now && !retry && last != null && DateTime.now().difference(last) < const Duration(minutes: 10)) return 0;
    final settings = YouTubeSettings.instance;
    await settings.load();
    if (!settings.syncHistory) return 0;
    _backfilledAt = DateTime.now();
    if (now) _historyFailed.clear();
    final backlog = [
      for (final entry in await settings.historyBacklog())
        if ((_historyFailed[entry.$1] ?? 0) < _historyTries) entry,
    ];
    if (backlog.isEmpty) return 0;
    if (now) {
      for (final (id, _) in backlog) {
        _historyDone.remove(id);
      }
    }
    appLogger.i('YouTube history: adding ${backlog.length} earlier videos in the background');
    _historyWarnings = 0;
    for (final (id, position) in backlog) {
      addToHistory(id, position, earlier: true);
    }
    return backlog.length;
  }

  /// Adds [videoId] at [position] seconds to the account's YouTube history.
  /// Fork: through the sign-in with a code, as a direct report (YouTube does
  /// not count plays in the embedded player); one video at a time.
  /// [ended]: watched to the end, which counts however short the last bit was.
  /// [earlier]: one of many caught up on ([backfillHistory]).
  static void addToHistory(String videoId, double position, {bool ended = false, bool earlier = false}) {
    final tv = YouTubeTvAccount.instance;
    if (!tv.isSignedIn || videoId.isEmpty) return;
    // Once per video, unless it was watched further since (left at a third,
    // finished later: YouTube gets the end too).
    final sent = _historyDone[videoId];
    if (sent != null && position < sent + (ended ? 1 : 15)) return;
    _historyDone[videoId] = position;
    _historyQueued++;
    _roundTotal++;
    _publishProgress();
    _historyChain = _historyChain
        .then((_) async {
          if (!YouTubeSettings.instance.syncHistory) return;
          var ok = false;
          var answered = true;
          try {
            ok = await tv.reportWatched(videoId, position);
          } catch (e) {
            // Fork: no connection (a tablet just woken up): before, the video
            // counted as sent.
            answered = false;
            tv.refusal = '$e';
          }
          if (!ok && (!earlier || _historyWarnings++ < 3)) {
            appLogger.w('YouTube history: $videoId not added (${tv.refusal})');
          } else if (ok && !earlier) {
            appLogger.i('YouTube history: $videoId added at ${position.floor()} s');
          }
          if (ok) {
            _historyRetries = 0;
            _historyFailed.remove(videoId);
            await YouTubeSettings.instance.markHistorySynced(videoId, position);
          } else {
            _historyDone.remove(videoId);
            if (answered && !tv.refusesAll) _historyFailed.update(videoId, (n) => n + 1, ifAbsent: () => 1);
            _retryHistoryLater();
          }
        })
        .catchError((Object e) {
          appLogger.d('YouTube history not updated', error: e);
        })
        .whenComplete(() {
          _historyQueued--;
          _roundDone++;
          _publishProgress();
        });
  }

  /// Fork: what didn't reach YouTube is sent again after 1, 4, 9... minutes.
  static void _retryHistoryLater() {
    if (_historyRetry?.isActive ?? false) return;
    _historyRetries = (_historyRetries + 1).clamp(1, 5);
    _historyRetry = Timer(
      Duration(minutes: _historyRetries * _historyRetries),
      () => unawaited(backfillHistory(retry: true)),
    );
  }

  /// Fork: progress of the running history sync for the settings page;
  /// null while none runs.
  static final ValueNotifier<({int done, int total})?> historySyncProgress = ValueNotifier(null);
  static int _roundTotal = 0;
  static int _roundDone = 0;

  /// Reports queued or running.
  static int _historyQueued = 0;

  static void _publishProgress() {
    if (_historyQueued == 0) {
      _roundTotal = 0;
      _roundDone = 0;
      historySyncProgress.value = null;
      return;
    }
    historySyncProgress.value = (done: _roundDone, total: _roundTotal);
  }

  /// One user of the hidden view at a time (comment likes, bell channels,
  /// the sign-in check). Fork: clicks (likes) go before background work.
  static final List<Future<void> Function()> _hiddenJobs = [];

  static int _urgentJobs = 0;
  static bool _hiddenBusy = false;

  static Future<T> _withHiddenView<T>(Future<T> Function() body, {bool urgent = false}) {
    final done = Completer<T>();
    Future<void> job() async {
      try {
        done.complete(await body());
      } catch (e, stackTrace) {
        done.completeError(e, stackTrace);
      }
    }

    if (urgent) {
      _hiddenJobs.insert(_urgentJobs++, job);
    } else {
      _hiddenJobs.add(job);
    }
    unawaited(_pumpHiddenJobs());
    return done.future;
  }

  static Future<void> _pumpHiddenJobs() async {
    if (_hiddenBusy) return;
    _hiddenBusy = true;
    try {
      while (_hiddenJobs.isNotEmpty) {
        final job = _hiddenJobs.removeAt(0);
        if (_urgentJobs > 0) _urgentJobs--;
        await job();
      }
    } finally {
      _hiddenBusy = false;
    }
  }

  /// Likes added (+1) or removed (-1) from the app this run, per comment, on
  /// top of the count the API reported (which already holds earlier likes).
  static final Map<String, int> likeCountChange = {};

  /// Fork: comments liked from the app this run, so the thumbs stay filled.
  static final ValueNotifier<Set<String>> likedComments = ValueNotifier(const {});

  /// Script polled in the hidden view. It likes the comment through the
  /// same internal requests youtube.com itself sends, with the page's own
  /// sign-in, so it needs neither a rendered page nor the comment on screen:
  /// the watch page's comments continuation (opened with `&lc=`, so the
  /// comment comes first), the comment's like action token, then
  /// `comment/perform_comment_action`. The first call starts that work; later
  /// calls answer "wait" until it ends with "liked", "unliked" or a reason.
  static String _likeScript(String commentId, bool like) =>
      r'''
(() => {
  const S = window.__plezyLike || (window.__plezyLike = { state: 'idle' });
  if (S.state === 'running') return 'wait';
  if (S.state === 'done') return S.result;
  const video = document.querySelector('video');
  if (video) { video.muted = true; if (!video.paused) video.pause(); }
  if (!window.ytcfg || !window.ytInitialData || !window.ytcfg.get('INNERTUBE_API_KEY')) return 'wait';
  S.state = 'running';
  const commentId = '__CID__';
  const wantLike = __LIKE__;
  const walk = (o, fn, path) => {
    if (!o || typeof o !== 'object') return;
    fn(o, path);
    for (const k in o) walk(o[k], fn, path.concat(k));
  };
  const run = async () => {
    const cfg = window.ytcfg;
    const key = cfg.get('INNERTUBE_API_KEY');
    const cookie = (n) => {
      const c = document.cookie.split('; ').find((x) => x.startsWith(n + '='));
      return c ? c.substring(n.length + 1) : '';
    };
    const sapisid = cookie('SAPISID') || cookie('__Secure-3PAPISID');
    if (!sapisid) return JSON.stringify({ r: 'signedout' });
    const ts = Math.floor(Date.now() / 1000);
    const digest = await crypto.subtle.digest('SHA-1', new TextEncoder().encode(ts + ' ' + sapisid + ' ' + location.origin));
    const hex = Array.from(new Uint8Array(digest)).map((b) => b.toString(16).padStart(2, '0')).join('');
    const headers = {
      'Content-Type': 'application/json',
      'Authorization': 'SAPISIDHASH ' + ts + '_' + hex,
      'X-Origin': location.origin,
      'X-Goog-AuthUser': String(cfg.get('SESSION_INDEX') || 0),
      'X-Youtube-Client-Name': String(cfg.get('INNERTUBE_CONTEXT_CLIENT_NAME') || 1),
      'X-Youtube-Client-Version': String(cfg.get('INNERTUBE_CLIENT_VERSION') || ''),
    };
    // A channel on a brand account acts through the page id; without it the
    // requests act as the Google account itself, which may have no channel.
    const pageId = cfg.get('DELEGATED_SESSION_ID');
    if (pageId) headers['X-Goog-PageId'] = String(pageId);
    const visitor = cfg.get('VISITOR_DATA');
    if (visitor) headers['X-Goog-Visitor-Id'] = String(visitor);
    const post = async (path, body) => {
      const r = await fetch('/youtubei/v1/' + path + '?key=' + key + '&prettyPrint=false', {
        method: 'POST',
        credentials: 'include',
        headers,
        body: JSON.stringify(Object.assign({ context: cfg.get('INNERTUBE_CONTEXT') }, body)),
      });
      if (!r.ok) throw new Error(path + ' HTTP ' + r.status);
      return r.json();
    };
    let token = null;
    walk(window.ytInitialData, (o) => {
      if (token || !o.itemSectionRenderer || o.itemSectionRenderer.targetId !== 'comments-section') return;
      walk(o, (x) => {
        if (!token && x.continuationCommand && x.continuationCommand.token) token = x.continuationCommand.token;
      }, []);
    }, []);
    if (!token) return JSON.stringify({ r: 'nocomments' });
    const data = await post('next', { continuation: token });
    const decode = (t) => {
      try {
        return atob(decodeURIComponent(t).replace(/-/g, '+').replace(/_/g, '/'));
      } catch (e) {
        return '';
      }
    };
    let action = null;
    let via = 'none';
    // Current responses: the comment's view model names its toolbar entities;
    // the surface one carries likeCommand / unlikeCommand, the state one the
    // current like state.
    let surfaceKey = null;
    let stateKey = null;
    walk(data, (o) => {
      if (surfaceKey || o.commentId !== commentId || !o.toolbarSurfaceKey) return;
      surfaceKey = o.toolbarSurfaceKey;
      stateKey = o.toolbarStateKey || null;
    }, []);
    const likeState = (d) => {
      let state = null;
      if (!stateKey) return null;
      walk(d, (o) => {
        if (state || o.entityKey !== stateKey || !o.payload) return;
        const p = o.payload.engagementToolbarStateEntityPayload;
        if (p && p.likeState) state = p.likeState;
      }, []);
      return state;
    };
    const before = likeState(data);
    if (before && (before === 'TOOLBAR_LIKE_STATE_LIKED') === wantLike) {
      return JSON.stringify({ r: wantLike ? 'liked' : 'unliked', via: 'already', before: before });
    }
    let surfacePayload = null;
    if (surfaceKey) {
      walk(data, (o) => {
        if (surfacePayload || o.entityKey !== surfaceKey || !o.payload) return;
        surfacePayload = o.payload;
      }, []);
    }
    if (surfacePayload) {
      walk(surfacePayload, (x, path) => {
        const ep = x.performCommentActionEndpoint;
        if (action || !ep || !ep.action) return;
        const p = path.join('/').toLowerCase();
        if (!p.includes('like') || p.includes('dislike')) return;
        if (p.includes('unlike') === wantLike) return;
        action = ep.action;
        via = 'entity:' + p;
      }, []);
    }
    // Older responses (and a fallback): the action token that names the comment.
    walk(data, (o, path) => {
      const ep = o.performCommentActionEndpoint;
      if (action || !ep || !ep.action) return;
      const p = path.join('/').toLowerCase();
      // Only like buttons: the same token kind also translates or reports.
      if (!(p.includes('like') || p.includes('toggle')) || p.includes('dislike')) return;
      const isUnlike = p.includes('unlike') || p.includes('toggledserviceendpoint');
      if (isUnlike === wantLike) return;
      if (!decode(ep.action).includes(commentId)) return;
      action = ep.action;
      via = 'token:' + p;
    }, []);
    if (!action && surfacePayload && JSON.stringify(surfacePayload).includes('channelCreation')) {
      // YouTube offers "create a channel" instead of a like: the signed-in
      // account (or the account selected on youtube.com) has no channel.
      return JSON.stringify({ r: 'nochannel', pageId: !!pageId });
    }
    if (!action) {
      return JSON.stringify({
        r: 'noaction',
        loggedIn: cfg.get('LOGGED_IN'),
        surfaceKey: !!surfaceKey,
        surface: surfacePayload ? JSON.stringify(surfacePayload).slice(0, 1500) : null,
      });
    }
    const res = await post('comment/perform_comment_action', { actions: [action] });
    const status = res && res.actionResults && res.actionResults[0] ? res.actionResults[0].status : null;
    // Read the state back to be sure the like landed.
    // YouTube can take a moment to show its own change: read twice.
    let after = null;
    const reached = (state) => (state === 'TOOLBAR_LIKE_STATE_LIKED') === wantLike;
    for (const delay of [400, 1600]) {
      await new Promise((resolve) => setTimeout(resolve, delay));
      try {
        after = likeState(await post('next', { continuation: token }));
      } catch (e) {}
      if (after && reached(after)) break;
    }
    let landed = after ? reached(after) : status === 'STATUS_SUCCEEDED';
    // Accepted but not shown yet: report it as done, marked unconfirmed.
    const unconfirmed = !landed && status === 'STATUS_SUCCEEDED';
    if (unconfirmed) landed = true;
    return JSON.stringify({
      r: landed ? (wantLike ? 'liked' : 'unliked') : 'rejected',
      unconfirmed: unconfirmed,
      via: via,
      status: status,
      error: res && res.error ? (res.error.message || res.error.status || 'error') : null,
      before: before,
      after: after,
    });
  };
  run().then(
    (r) => { S.result = r; S.state = 'done'; },
    (e) => { S.result = JSON.stringify({ r: 'error', error: String(e && e.message ? e.message : e) }); S.state = 'done'; },
  );
  return 'wait';
})()
'''
          .replaceAll('__CID__', commentId.replaceAll(RegExp(r"[^A-Za-z0-9_.\-]"), ''))
          .replaceAll('__LIKE__', '$like');

  /// Likes (or un-likes) a comment with the signed-in account: the comment's
  /// page opens in the hidden, muted view, the like button is pressed there
  /// and the view closes again. YouTube's API cannot like comments. Shares
  /// the queue of the history visits; fails while the sign-in page is open.
  /// Whether the last failed like failed because the account on youtube.com
  /// has no channel (YouTube then offers to create one instead).
  static bool lastLikeNeedsChannel = false;

  static Future<bool> setCommentLiked(String videoId, String commentId, {required bool like}) async {
    if (!isSupported || videoId.isEmpty || commentId.isEmpty) return false;
    lastLikeNeedsChannel = false;
    appLogger.d('YouTube comment ${like ? 'like' : 'unlike'}: queued');
    return _withHiddenView(urgent: true, () async {
      if (_signInOpen) return false;
      var ok = false;
      final watch = Stopwatch()..start();
      try {
        final url = Uri.https('www.youtube.com', '/watch', {'v': videoId, 'lc': commentId});
        await _channel.invokeMethod<void>('authVisit', {...await _profileArgs(), 'url': url.toString()});
        String? last;
        while (watch.elapsed < const Duration(seconds: 25)) {
          await Future<void>.delayed(const Duration(milliseconds: 700));
          final raw = await _channel.invokeMethod<String>('authScript', {'script': _likeScript(commentId, like)});
          // ExecuteScript hands back the script's value as JSON: "wait", or
          // a JSON string holding the result object.
          final value = raw == null ? null : jsonDecode(raw);
          if (value is! String || value == 'wait') continue;
          last = value;
          final result = jsonDecode(value);
          final r = result is Map ? result['r'] : null;
          ok = r == 'liked' || r == 'unliked';
          if (r == 'nochannel') lastLikeNeedsChannel = true;
          break;
        }
        appLogger.d(
          'YouTube comment ${like ? 'like' : 'unlike'}: ${ok ? 'done' : 'failed'} after ${watch.elapsedMilliseconds} ms: $last',
        );
      } catch (e) {
        appLogger.d('YouTube comment like failed', error: e);
      } finally {
        if (!_signInOpen) await closeSignIn().catchError((_) {});
      }
      if (ok) {
        final next = {...likedComments.value};
        if (like) {
          next.add(commentId);
        } else {
          next.remove(commentId);
        }
        likeCountChange[commentId] = (likeCountChange[commentId] ?? 0) + (like ? 1 : -1);
        likedComments.value = next;
      }
      return ok;
    });
  }

  /// Script for [fetchLikedComments]: reads the first pages of the video's
  /// comments with the page's own sign-in and lists the ones liked by the
  /// account. Answers "wait" until done, then a JSON object.
  static String _likedScript(int pages) =>
      r'''
(() => {
  const S = window.__plezyLiked || (window.__plezyLiked = { state: 'idle' });
  if (S.state === 'running') return 'wait';
  if (S.state === 'done') return S.result;
  const video = document.querySelector('video');
  if (video) { video.muted = true; if (!video.paused) video.pause(); }
  if (!window.ytcfg || !window.ytInitialData || !window.ytcfg.get('INNERTUBE_API_KEY')) return 'wait';
  S.state = 'running';
  const maxPages = __PAGES__;
  const walk = (o, fn, path) => {
    if (!o || typeof o !== 'object') return;
    fn(o, path);
    for (const k in o) walk(o[k], fn, path.concat(k));
  };
  const run = async () => {
    const cfg = window.ytcfg;
    const cookie = (n) => {
      const c = document.cookie.split('; ').find((x) => x.startsWith(n + '='));
      return c ? c.substring(n.length + 1) : '';
    };
    const sapisid = cookie('SAPISID') || cookie('__Secure-3PAPISID');
    if (!sapisid) return JSON.stringify({ r: 'signedout' });
    const ts = Math.floor(Date.now() / 1000);
    const digest = await crypto.subtle.digest('SHA-1', new TextEncoder().encode(ts + ' ' + sapisid + ' ' + location.origin));
    const hex = Array.from(new Uint8Array(digest)).map((b) => b.toString(16).padStart(2, '0')).join('');
    const headers = {
      'Content-Type': 'application/json',
      'Authorization': 'SAPISIDHASH ' + ts + '_' + hex,
      'X-Origin': location.origin,
      'X-Goog-AuthUser': String(cfg.get('SESSION_INDEX') || 0),
      'X-Youtube-Client-Name': String(cfg.get('INNERTUBE_CONTEXT_CLIENT_NAME') || 1),
      'X-Youtube-Client-Version': String(cfg.get('INNERTUBE_CLIENT_VERSION') || ''),
    };
    const pageId = cfg.get('DELEGATED_SESSION_ID');
    if (pageId) headers['X-Goog-PageId'] = String(pageId);
    const visitor = cfg.get('VISITOR_DATA');
    if (visitor) headers['X-Goog-Visitor-Id'] = String(visitor);
    const post = async (body) => {
      const r = await fetch('/youtubei/v1/next?key=' + cfg.get('INNERTUBE_API_KEY') + '&prettyPrint=false', {
        method: 'POST',
        credentials: 'include',
        headers,
        body: JSON.stringify(Object.assign({ context: cfg.get('INNERTUBE_CONTEXT') }, body)),
      });
      if (!r.ok) throw new Error('next HTTP ' + r.status);
      return r.json();
    };
    let token = null;
    walk(window.ytInitialData, (o) => {
      if (token || !o.itemSectionRenderer || o.itemSectionRenderer.targetId !== 'comments-section') return;
      walk(o, (x) => {
        if (!token && x.continuationCommand && x.continuationCommand.token) token = x.continuationCommand.token;
      }, []);
    }, []);
    if (!token) return JSON.stringify({ r: 'nocomments' });
    const liked = [];
    let seen = 0;
    for (let page = 0; page < maxPages && token; page++) {
      const data = await post({ continuation: token });
      const stateOf = {};
      walk(data, (o) => {
        if (!o.entityKey || !o.payload || !o.payload.engagementToolbarStateEntityPayload) return;
        stateOf[o.entityKey] = o.payload.engagementToolbarStateEntityPayload.likeState;
      }, []);
      walk(data, (o) => {
        if (!o.commentId || !o.toolbarStateKey) return;
        seen++;
        if (stateOf[o.toolbarStateKey] === 'TOOLBAR_LIKE_STATE_LIKED' && !liked.includes(o.commentId)) liked.push(o.commentId);
      }, []);
      // The next page of top-level comments (reply threads have their own).
      let next = null;
      walk(data, (o, path) => {
        if (!o.continuationItemRenderer) return;
        if (path.join('/').toLowerCase().includes('replies')) return;
        const ep = o.continuationItemRenderer.continuationEndpoint;
        const cmd = ep && ep.continuationCommand;
        if (cmd && cmd.token) next = cmd.token;
      }, []);
      token = next;
    }
    return JSON.stringify({ r: 'ok', seen: seen, liked: liked });
  };
  run().then(
    (r) => { S.result = r; S.state = 'done'; },
    (e) => { S.result = JSON.stringify({ r: 'error', error: String(e && e.message ? e.message : e) }); S.state = 'done'; },
  );
  return 'wait';
})()
'''
          .replaceAll('__PAGES__', '$pages');

  /// Fork: reads the account's subscriptions with their bell setting
  /// through youtube.com's own requests, with the page's sign-in (the
  /// sign-in with a code can't see bells). Answers "wait" until done, then
  /// a JSON object.
  static String _importScript(String mode) =>
      r'''
(() => {
  const S = window.__plezyImport || (window.__plezyImport = { state: 'idle' });
  if (S.state === 'running') return 'wait';
  if (S.state === 'done') return S.result;
  const video = document.querySelector('video');
  if (video) { video.muted = true; try { video.pause(); } catch (_) {} }
  const cfg = window.ytcfg;
  if (!cfg || !cfg.get || !cfg.get('INNERTUBE_API_KEY')) return 'wait';
  S.state = 'running';
  const mode = '__MODE__';
  const walk = (o, fn) => {
    if (!o || typeof o !== 'object') return;
    fn(o);
    for (const k in o) walk(o[k], fn);
  };
  const text = (t) => !t ? '' : (t.simpleText || (t.runs || []).map((r) => r.text).join('') || t.content || '');
  const run = async () => {
    const cookie = (n) => {
      const c = document.cookie.split('; ').find((x) => x.startsWith(n + '='));
      return c ? c.substring(n.length + 1) : '';
    };
    const sapisid = cookie('SAPISID') || cookie('__Secure-3PAPISID');
    if (!sapisid) return JSON.stringify({ r: 'signedout' });
    const ts = Math.floor(Date.now() / 1000);
    const digest = await crypto.subtle.digest('SHA-1', new TextEncoder().encode(ts + ' ' + sapisid + ' ' + location.origin));
    const hex = Array.from(new Uint8Array(digest)).map((b) => b.toString(16).padStart(2, '0')).join('');
    const headers = {
      'Content-Type': 'application/json',
      'Authorization': 'SAPISIDHASH ' + ts + '_' + hex,
      'X-Origin': location.origin,
      'X-Goog-AuthUser': String(cfg.get('SESSION_INDEX') || 0),
      'X-Youtube-Client-Name': String(cfg.get('INNERTUBE_CONTEXT_CLIENT_NAME') || 1),
      'X-Youtube-Client-Version': String(cfg.get('INNERTUBE_CLIENT_VERSION') || ''),
    };
    const pageId = cfg.get('DELEGATED_SESSION_ID');
    if (pageId) headers['X-Goog-PageId'] = String(pageId);
    const browse = async (body) => {
      const r = await fetch('/youtubei/v1/browse?key=' + cfg.get('INNERTUBE_API_KEY') + '&prettyPrint=false', {
        method: 'POST',
        credentials: 'include',
        headers,
        body: JSON.stringify(Object.assign({ context: cfg.get('INNERTUBE_CONTEXT') }, body)),
      });
      if (!r.ok) throw new Error('browse HTTP ' + r.status);
      return r.json();
    };
    const out = [];
    const seen = new Set();
    let data = await browse({ browseId: 'FEchannels' });
    for (let page = 0; page < 60 && data; page++) {
      let next = null;
      walk(data, (o) => {
        if (mode === 'bells' && o.channelRenderer) {
          const c = o.channelRenderer;
          if (!c.channelId || seen.has(c.channelId)) return;
          seen.add(c.channelId);
          let icon = '';
          walk(c, (x) => {
            const t = x.subscriptionNotificationToggleButtonRenderer;
            if (!t) return;
            for (const st of (t.states || [])) {
              if (st.stateId !== t.currentStateId) continue;
              walk(st, (y) => { if (!icon && y.iconType) icon = y.iconType; });
            }
          });
          out.push({ id: c.channelId, t: text(c.title), b: icon });
        }
        if (o.continuationItemRenderer) {
          const ep = o.continuationItemRenderer.continuationEndpoint;
          const cmd = ep && ep.continuationCommand;
          if (cmd && cmd.token) next = cmd.token;
        }
      });
      if (!next) break;
      data = await browse({ continuation: next });
    }
    return JSON.stringify({ r: 'ok', items: out });
  };
  run().then(
    (r) => { S.result = r; S.state = 'done'; },
    (e) => { S.result = JSON.stringify({ r: 'error', error: String(e && e.message ? e.message : e) }); S.state = 'done'; },
  );
  return 'wait';
})()
'''
          .replaceAll('__MODE__', mode);

  /// Fork: runs [_importScript] in the hidden view. Null when it failed;
  /// the result's `r` says why ("signedout", "error").
  static Future<Map<String, dynamic>?> _import(String mode) =>
      _runHidden(Uri.https('www.youtube.com', '/feed/channels'), _importScript(mode), mode);

  /// Fork: whether the player's YouTube profile is signed in; null while
  /// unknown. Checked with [checkPlayerSignIn].
  static final ValueNotifier<bool?> playerSignedIn = ValueNotifier(null);

  static Future<void> checkPlayerSignIn() async {
    const script = r'''
(() => {
  const c = window.ytcfg;
  if (!c || !c.get || c.get('LOGGED_IN') === undefined) return 'wait';
  return JSON.stringify({ r: 'ok', in: !!c.get('LOGGED_IN') });
})()
''';
    final r = await _runHidden(Uri.https('www.youtube.com', '/'), script, 'sign-in check');
    if (r != null && r['r'] == 'ok') playerSignedIn.value = r['in'] == true;
  }

  static Future<Map<String, dynamic>?> _runHidden(Uri url, String script, String mode, {bool urgent = false}) async {
    if (!isSupported) return null;
    return _withHiddenView(urgent: urgent, () async {
      if (_signInOpen) return null;
      final watch = Stopwatch()..start();
      try {
        await _channel.invokeMethod<void>('authVisit', {...await _profileArgs(), 'url': url.toString()});
        while (watch.elapsed < const Duration(seconds: 60)) {
          await Future<void>.delayed(const Duration(milliseconds: 700));
          final raw = await _channel.invokeMethod<String>('authScript', {'script': script});
          final value = raw == null ? null : jsonDecode(raw);
          if (value is! String || value == 'wait') continue;
          final result = jsonDecode(value);
          appLogger.d(
            'YouTube import $mode: ${result is Map ? result['r'] : '?'} after ${watch.elapsedMilliseconds} ms',
          );
          return result is Map<String, dynamic> ? result : null;
        }
      } catch (e) {
        appLogger.d('YouTube import $mode failed', error: e);
      } finally {
        if (!_signInOpen) await closeSignIn().catchError((_) {});
      }
      return null;
    });
  }

  static DateTime? _progressSyncedAt;
  static DateTime? _deepSyncedAt;

  /// With history sync on: positions reached on other devices (the
  /// account's history, through the sign-in with a code) come into Continue
  /// watching. A video is only moved forward, never back. Fork: at most once
  /// a minute (a TV app runs for days, so once per run missed later plays).
  static Future<int> syncAccountProgress({bool now = false}) =>
      _progressSync ??= _syncAccountProgress(now: now).whenComplete(() => _progressSync = null);

  /// The running one: whoever asks meanwhile gets its result.
  static Future<int>? _progressSync;

  /// Fork: both directions, the account first: what it already has doesn't
  /// go back to it.
  static Future<int> syncBothWays({bool now = false}) async {
    await syncAccountProgress(now: now);
    return backfillHistory(now: now);
  }

  static Future<int> _syncAccountProgress({required bool now}) async {
    final tv = YouTubeTvAccount.instance;
    if (!tv.isSignedIn) return 0;
    final last = _progressSyncedAt;
    if (!now && last != null && DateTime.now().difference(last) < const Duration(minutes: 1)) return 0;
    final settings = YouTubeSettings.instance;
    await settings.load();
    if (!settings.syncHistory) return 0;
    _progressSyncedAt = DateTime.now();
    // Fork: the long history (many pages of the TV list, a few videos
    // each) at start, when asked, and every 20 minutes; between those the
    // first pages (the most recent videos) when a video opens. (The web
    // client's history answers HTTP 400 to this sign-in.)
    final deepAt = _deepSyncedAt;
    final deep = now || deepAt == null || DateTime.now().difference(deepAt) > const Duration(minutes: 20);
    List<Map<String, dynamic>>? raw;
    try {
      raw = await tv.browse('FEhistory', pages: deep ? 40 : 3);
    } catch (e) {
      appLogger.d('YouTube history could not be read', error: e);
    }
    if (raw == null) return 0;
    if (deep) _deepSyncedAt = DateTime.now();
    final source = deep ? 'long history' : 'latest history';
    var list = [
      for (final i in raw)
        if (((i['p'] as num?) ?? -1) >= 0)
          (id: i['id'] as String, percent: (i['p'] as num).toDouble(), seconds: (i['s'] as num?)?.toInt() ?? 0),
    ];
    // A length the list didn't show: from the subscription feed.
    final lengths = {
      for (final v in YouTubeService.instance.videos)
        if (v.duration > Duration.zero) v.id: v.duration.inSeconds,
    };
    list = [for (final i in list) i.seconds > 0 ? i : (id: i.id, percent: i.percent, seconds: lengths[i.id] ?? 0)];
    final changed = await settings.mergeAccountProgress(list);
    final summary = 'YouTube account progress ($source): ${list.length} videos, $changed taken over';
    deep ? appLogger.i(summary) : appLogger.d(summary);
    return changed;
  }

  /// Fork: subscribed channels whose bell is set to "All".
  static Future<List<({String id, String title})>?> bellChannels() async {
    final r = await _import('bells');
    if (r == null || r['r'] != 'ok') return null;
    return [
      for (final i in r['items'] as List)
        if (i is Map && i['b'] == 'NOTIFICATIONS_ACTIVE') (id: i['id'] as String, title: i['t'] as String? ?? ''),
    ];
  }

  static final Set<String> _likesFetched = {};

  /// Marks the comments of [videoId] the signed-in account already liked
  /// (also on youtube.com) in [likedComments]. Reads the first [pages] pages
  /// of comments in the hidden view, once per video and run; waits behind
  /// likes and history visits.
  static Future<void> fetchLikedComments(String videoId, {int pages = 3}) async {
    if (!isSupported || videoId.isEmpty || !_likesFetched.add(videoId)) return;
    await _withHiddenView(() async {
      if (_signInOpen) return;
      final watch = Stopwatch()..start();
      String? last;
      try {
        final url = Uri.https('www.youtube.com', '/watch', {'v': videoId});
        await _channel.invokeMethod<void>('authVisit', {...await _profileArgs(), 'url': url.toString()});
        while (watch.elapsed < const Duration(seconds: 30)) {
          await Future<void>.delayed(const Duration(milliseconds: 700));
          final raw = await _channel.invokeMethod<String>('authScript', {'script': _likedScript(pages)});
          final value = raw == null ? null : jsonDecode(raw);
          if (value is! String || value == 'wait') continue;
          last = value;
          final result = jsonDecode(value);
          if (result is Map && result['liked'] is List) {
            final ids = (result['liked'] as List).whereType<String>();
            if (ids.isNotEmpty) likedComments.value = {...likedComments.value, ...ids};
          }
          break;
        }
        appLogger.d('YouTube liked comments after ${watch.elapsedMilliseconds} ms: $last');
      } catch (e) {
        _likesFetched.remove(videoId);
        appLogger.d('YouTube liked comments failed', error: e);
      } finally {
        if (!_signInOpen) await closeSignIn().catchError((_) {});
      }
    });
  }

  /// Places the sign-in view, in physical pixels of the Flutter view.
  static Future<void> setSignInRect({required int left, required int top, required int right, required int bottom}) =>
      _channel.invokeMethod<void>('authRect', {'left': left, 'top': top, 'right': right, 'bottom': bottom});

  static Future<void> closeSignIn() {
    _signInOpen = false;
    return _channel.invokeMethod<void>('authClose');
  }

  /// Fork: YouTube's own watch page, for videos whose creator blocks the
  /// embedded player. The frame script shows only the video there and
  /// connects it like the player page (it acts only with plezy=1).
  static Uri watchUrl(String videoId, {double start = 0}) =>
      Uri.https('www.youtube.com', '/watch', {'v': videoId, if (start > 0) 't': '${start.floor()}s', 'plezy': '1'});

  static Uri playerUrl(String videoId, {double start = 0, String language = 'en'}) =>
      Uri.https(host, '/player.html', {'v': videoId, 'hl': language, if (start > 0) 't': start.floor().toString()});

  /// Injected into every document of the player's WebView, including the
  /// YouTube embed frame, where it reaches the real <video> element and the
  /// player's internal API: any playback speed (1.1×, 1.2×) and quality
  /// selection, which the IFrame API no longer offers. Talks to the host page
  /// with window.postMessage.
  static const String frameScript = r'''(function(){
  // Fork: YouTube's consent step on the way to the fallback watch page
  // (EU, no cookie yet): answer "reject all" and go on.
  if (window.top === window && location.hostname === 'consent.youtube.com') {
    var cont = '';
    try { cont = new URLSearchParams(location.search).get('continue') || ''; } catch (e) {}
    if (cont.indexOf('plezy=1') >= 0) {
      document.cookie = 'SOCS=CAI; domain=.youtube.com; path=/; max-age=33696000; secure; samesite=lax';
      location.replace(cont);
    }
    return;
  }
  // Fork: the watch page is the fallback for videos whose creator blocks
  // the embedded player (see watchUrl).
  var watch = window.top === window && (location.hostname === 'www.youtube.com' || location.hostname === 'm.youtube.com') &&
    location.pathname === '/watch' && location.search.indexOf('plezy=1') >= 0;
  if (!watch && (location.hostname.indexOf('youtube.com') < 0 || location.pathname.indexOf('/embed/') !== 0)) return;
  var desiredRate = null;
  // Hide YouTube's own overlays: the "More videos" shelf and the title bar.
  // The player shows its own channel videos instead. The YouTube logo stays.
  // Fork: the end screen cards stay; the player makes them clickable.
  var css = '.ytp-pause-overlay,.ytp-pause-overlay-container,.ytp-endscreen-content,' +
    '.ytp-chrome-top,.ytp-gradient-top,.ytp-show-cards-title,.ytp-cards-teaser,.ytp-cards-button,' +
    '.ytp-suggested-action,.ytp-paid-content-overlay,' +
    // Fork: the "Includes paid promotion" label, whatever the embed build
    // calls it (it showed in the mini player), also by its aria text.
    '[class*="paid-content" i],[class*="paid_content" i],[class*="PaidContent" i],' +
    '[aria-label*="paid promotion" i],[aria-label*="bezahlte werbung" i],' +
    // Newer embed builds draw the title bar (channel avatar, title) with
    // these instead of .ytp-chrome-top.
    '.ytp-title,.ytp-title-channel,.ytp-title-channel-logo,.ytp-title-expanded-overlay,.ytp-chrome-top-buttons,' +
    '.ytp-overlay-top-left,.ytp-overlay-top-right,.ytp-impression-link,.ytPlayerOverlayVideoDetailsRendererHost,' +
    // Fork: YouTube's big play button and the play/pause flash; the app has
    // its own controls, and the mini player shows only the video.
    '.ytp-large-play-button,.ytp-bezel,.ytp-bezel-text-wrapper' +
    '{display:none!important}';
  function addStyle(){
    if (document.getElementById('plezy-style')) return;
    var s = document.createElement('style');
    s.id = 'plezy-style';
    s.textContent = css;
    (document.head || document.documentElement).appendChild(s);
  }
  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', addStyle); else addStyle();
  function player(){ return document.getElementById('movie_player'); }
  function video(){ return document.querySelector('video'); }
  function applyRate(){ var v = video(); if (v && desiredRate !== null && Math.abs(v.playbackRate - desiredRate) > 0.001) v.playbackRate = desiredRate; }
  document.addEventListener('ratechange', applyRate, true);
  document.addEventListener('loadeddata', applyRate, true);
  // Fork: volume above 100 % through Web Audio. The video is routed through
  // a gain only once the audio context runs (else it would go silent); a
  // context that can't start is reported, and the player stays at 100 %.
  var boostGain = 1, boostCtx = null, boostNode = null, boostVideo = null, boostStarting = false;
  function applyBoost(){
    var v = video();
    if (!v || (boostGain <= 1 && !boostNode)) return;
    try {
      if (!boostCtx) boostCtx = new (window.AudioContext || window.webkitAudioContext)();
      if (boostCtx.state !== 'running') {
        if (boostStarting) return;
        boostStarting = true;
        boostCtx.resume().then(function(){
          boostStarting = false;
          window.parent.postMessage({plezyFrame: 'boostState', state: boostCtx.state}, '*');
          if (boostCtx.state === 'running') applyBoost();
        }, function(){
          boostStarting = false;
          window.parent.postMessage({plezyFrame: 'boostState', state: 'failed'}, '*');
        });
        return;
      }
      if (boostVideo !== v) {
        var src = boostCtx.createMediaElementSource(v);
        boostNode = boostCtx.createGain();
        src.connect(boostNode);
        boostNode.connect(boostCtx.destination);
        boostVideo = v;
      }
      boostNode.gain.value = boostGain;
    } catch (err) {
      window.parent.postMessage({plezyFrame: 'boostState', state: 'failed'}, '*');
    }
  }
  window.addEventListener('message', function(e){
    var m = e.data;
    if (!m || !m.plezy) return;
    var p = player();
    if (m.plezy === 'rate') { desiredRate = m.r; applyRate(); }
    if (m.plezy === 'boost') { boostGain = Math.max(1, Math.min(1.5, m.g || 1)); applyBoost(); }
    if (m.plezy === 'cc' && p) {
      try { p.loadModule('captions'); } catch (err) {}
      if (m.off) {
        try { p.setOption('captions', 'track', {}); } catch (err) {}
      } else {
        try {
          var list = [];
          try { list = p.getOption('captions', 'tracklist', {includeAsr: true}) || []; } catch (err) {}
          var found = null;
          for (var i = 0; i < list.length; i++) {
            var t = list[i];
            if (t.languageCode === m.code && ((t.kind || '') === (m.kind || ''))) { found = t; break; }
          }
          var track = found ? Object.assign({}, found) : {languageCode: m.code};
          if (!found && m.kind) track.kind = m.kind;
          if (m.tr) track.translationLanguage = {languageCode: m.tr};
          p.setOption('captions', 'track', track);
        } catch (err) {}
      }
    }
    if (m.plezy === 'audio' && p) {
      try {
        var tracks = p.getAvailableAudioTracks() || [];
        if (tracks[m.index]) p.setAudioTrack(tracks[m.index]);
      } catch (err) {}
    }
    if (m.plezy === 'quality' && p) {
      try { if (p.setPlaybackQualityRange) p.setPlaybackQualityRange(m.q, m.q); } catch (err) {}
      try { if (p.setPlaybackQuality) p.setPlaybackQuality(m.q); } catch (err) {}
    }
  });
  var ccLoaded = false;
  var lastReport = '';
  function captionInfo(p){
    var list = [], cur = null, trans = [];
    try { list = p.getOption('captions', 'tracklist', {includeAsr: true}) || []; } catch (err) {}
    if (!list.length) { try { list = p.getOption('captions', 'tracklist') || []; } catch (err) {} }
    try { cur = p.getOption('captions', 'track') || null; } catch (err) {}
    try { trans = p.getOption('captions', 'translationLanguages') || []; } catch (err) {}
    return {
      tracks: list.map(function(t){ return {code: t.languageCode || '', name: t.displayName || t.languageName || t.languageCode || '', kind: t.kind || ''}; }),
      current: cur && cur.languageCode ? {code: cur.languageCode, kind: cur.kind || '',
        tr: cur.translationLanguage ? cur.translationLanguage.languageCode : null} : null,
      translations: trans.map(function(l){ return {code: l.languageCode, name: l.languageName}; })
    };
  }
  function audioInfo(p){
    var out = [], current = -1;
    try {
      var tracks = p.getAvailableAudioTracks ? (p.getAvailableAudioTracks() || []) : [];
      var active = p.getAudioTrack ? p.getAudioTrack() : null;
      var activeId = null;
      try { activeId = active && active.getLanguageInfo ? active.getLanguageInfo().getId() : null; } catch (err) {}
      tracks.forEach(function(t, i){
        var info = null, name = '', id = '';
        try { info = t.getLanguageInfo ? t.getLanguageInfo() : null; } catch (err) {}
        try { name = info && info.getName ? info.getName() : (t.name || ''); } catch (err) {}
        try { id = info && info.getId ? info.getId() : (t.id || ''); } catch (err) {}
        out.push({name: String(name || id || ('Track ' + (i + 1))), id: String(id || '')});
        if (active === t || (activeId !== null && activeId === id)) current = i;
      });
    } catch (err) {}
    return {tracks: out, current: current};
  }
  function storyboard(p){
    try { if (p.getStoryboardFormat) { var f = p.getStoryboardFormat(); if (f) return String(f); } } catch (err) {}
    try {
      var r = p.getPlayerResponse ? p.getPlayerResponse() : null;
      var s = r && r.storyboards && r.storyboards.playerStoryboardSpecRenderer;
      if (s && s.spec) return s.spec;
    } catch (err) {}
    return '';
  }
  setInterval(function(){
    var p = player();
    if (!p || !p.getAvailableQualityLevels) return;
    if (!ccLoaded) {
      // The track list only exists once the captions module is loaded;
      // load it, then switch captions off until Flutter picks a track.
      ccLoaded = true;
      try { p.loadModule('captions'); } catch (err) {}
      setTimeout(function(){ try { p.setOption('captions', 'track', {}); } catch (err) {} }, 300);
    }
    try {
      var data = [];
      if (p.getAvailableQualityData) {
        data = p.getAvailableQualityData().map(function(d){ return {q: d.quality, label: d.qualityLabel || ''}; });
      }
      var payload = {plezyFrame: 'quality', levels: p.getAvailableQualityLevels(), current: p.getPlaybackQuality(),
        currentLabel: p.getPlaybackQualityLabel ? p.getPlaybackQualityLabel() : '', data: data,
        cc: captionInfo(p), audio: audioInfo(p), sb: storyboard(p)};
      // Only report changes; most seconds nothing changes.
      var text = JSON.stringify(payload);
      if (text === lastReport) return;
      lastReport = text;
      window.parent.postMessage(payload, '*');
    } catch (err) {}
  }, 1000);
  // Fork: YouTube's end screen cards (videos, channels, playlists) as
  // spots the player can make clickable: where they are, as parts of the
  // view, and where they lead. Also keeps the volume boost on a new video
  // element.
  var lastCards = '';
  setInterval(function(){
    applyBoost();
    var cards = [];
    try {
      // Any visible link in the player to a video, channel or playlist
      // (embed builds name the cards differently), but not the YouTube
      // logo (it links to this video) or the control bar.
      var W = window.innerWidth, H = window.innerHeight;
      var root = player() || document;
      var here = '';
      try { here = (player().getVideoData() || {}).video_id || ''; } catch (err) {}
      var byHref = {};
      root.querySelectorAll('a[href]').forEach(function(a){
        var href = a.href || '';
        if (!/(youtube\.com\/(watch|shorts|live|playlist|@|channel\/|c\/|user\/)|youtu\.be\/)/.test(href)) return;
        if (here && href.indexOf(here) >= 0) return;
        if (a.closest('.ytp-chrome-bottom,.ytp-chrome-top,.ytp-youtube-button,.ytp-pause-overlay')) return;
        var r = a.getBoundingClientRect();
        if (!W || !H || r.width < 30 || r.height < 20 || r.width * r.height > W * H * 0.6) return;
        if (r.right <= 0 || r.bottom <= 0 || r.left >= W || r.top >= H) return;
        var st = window.getComputedStyle(a);
        if (st.visibility === 'hidden' || st.display === 'none' || Number(st.opacity) === 0) return;
        var old = byHref[href];
        if (old && old.w * old.h >= r.width * r.height) return;
        byHref[href] = {href: href, l: r.left / W, t: r.top / H, w: r.width / W, h: r.height / H};
      });
      for (var k in byHref) cards.push(byHref[k]);
    } catch (err) {}
    var key = JSON.stringify(cards);
    if (key === lastCards) return;
    lastCards = key;
    window.parent.postMessage({plezyFrame: 'cards', cards: cards}, '*');
  }, 1000);
  // Fork: playback health for the log (stalls, dropped frames, network):
  // the video element's own counts plus YouTube's "Stats for nerds".
  setInterval(function(){
    var p = player(), v = video();
    if (!p || !v) return;
    try {
      var s = {plezyFrame: 'stats', size: v.videoWidth + 'x' + v.videoHeight};
      if (v.getVideoPlaybackQuality) {
        var q = v.getVideoPlaybackQuality();
        s.dropped = q.droppedVideoFrames;
        s.total = q.totalVideoFrames;
      }
      var ahead = 0;
      for (var i = 0; i < v.buffered.length; i++) {
        if (v.buffered.start(i) <= v.currentTime + 0.5 && v.buffered.end(i) > v.currentTime) ahead = v.buffered.end(i) - v.currentTime;
      }
      s.ahead = Math.round(ahead * 10) / 10;
      if (p.getStatsForNerds) {
        var n = p.getStatsForNerds() || {}, keep = {};
        for (var k in n) {
          var val = n[k];
          // Fork: all of it, for the Stats for nerds panel (the log keeps
          // only the playback health keys).
          if ((typeof val === 'string' || typeof val === 'number') && !/^debug|mystery/i.test(k)) keep[k] = String(val).slice(0, 120);
        }
        s.nerd = keep;
      }
      window.parent.postMessage(s, '*');
    } catch (err) {}
  }, 2000);
  if (watch) watchPage();

  // Fork: the watch page shows only the video, and talks to Flutter the
  // way the player page does (same messages, same commands).
  function watchPage(){
    var wcss = 'html,body{background:#000!important;overflow:hidden!important}' +
      '#masthead-container,ytd-masthead,#guide,tp-yt-app-drawer,ytd-mini-guide-renderer,#secondary,#below,#chat,' +
      'ytd-watch-metadata,#related,#comments,#panels,ytd-popup-container,tp-yt-iron-overlay-backdrop,' +
      'ytm-mobile-topbar-renderer,ytm-pivot-bar-renderer,#header-bar{display:none!important}' +
      'ytd-app,ytd-page-manager,ytd-watch-flexy,#columns,#primary,#primary-inner,#player,#player-container-outer,' +
      '#player-container-inner,#player-container,#ytd-player,#container{transform:none!important;contain:none!important;filter:none!important}' +
      '#movie_player{position:fixed!important;left:0!important;top:0!important;width:100vw!important;height:100vh!important;' +
      'z-index:2147483646!important;background:#000!important}' +
      '#movie_player .ytp-chrome-bottom,#movie_player .ytp-gradient-bottom,.ytp-large-play-button,.ytp-bezel,' +
      '.ytp-autonav-endscreen,.ytp-autonav-endscreen-countdown-overlay,.ytp-contextmenu,.ytp-tooltip{display:none!important}' +
      '#movie_player video{width:100vw!important;height:100vh!important;left:0!important;top:0!important;object-fit:contain!important}';
    function addWatchStyle(){
      if (document.getElementById('plezy-watch-style')) return;
      var s = document.createElement('style');
      s.id = 'plezy-watch-style';
      s.textContent = wcss;
      (document.head || document.documentElement).appendChild(s);
    }
    addWatchStyle();
    document.addEventListener('DOMContentLoaded', addWatchStyle);

    var bridge = window.chrome && window.chrome.webview;
    function post(m){
      try {
        if (bridge) bridge.postMessage(m);
        else if (window.PlezyYtNative) window.PlezyYtNative.post(JSON.stringify(m));
      } catch (e) {}
    }
    var startId = new URLSearchParams(location.search).get('v');
    var p = null, ready = false;
    function onCmd(m){
      if (!m || !ready || !p) return;
      try {
        switch (m.cmd) {
          case 'play': p.playVideo(); break;
          case 'pause': p.pauseVideo(); break;
          case 'seek': p.seekTo(m.t, true); break;
          case 'volume': p.setVolume(m.v); break;
          case 'mute': if (m.on) p.mute(); else p.unMute(); break;
          case 'rate': p.setPlaybackRate(m.r); break;
          case 'load':
            location.replace('https://www.youtube.com/watch?v=' + encodeURIComponent(m.id) + '&t=' + Math.floor(m.t || 0) + 's&plezy=1');
            break;
          case 'frame': window.postMessage(m.msg, '*'); break;
        }
      } catch (e) {}
    }
    if (bridge) bridge.addEventListener('message', function(e){ onCmd(e.data); });
    window.__plezyYtDispatch = onCmd;
    window.addEventListener('message', function(e){
      var d = e.data;
      if (d && d.plezyFrame === 'quality') post({t: 'quality', levels: d.levels, current: d.current,
        currentLabel: d.currentLabel, data: d.data, cc: d.cc, audio: d.audio, sb: d.sb});
      if (d && d.plezyFrame === 'stats') post({t: 'stats', size: d.size, dropped: d.dropped, total: d.total,
        ahead: d.ahead, nerd: d.nerd});
      if (d && d.plezyFrame === 'cards') post({t: 'cards', cards: d.cards});
      if (d && d.plezyFrame === 'boostState') post({t: 'boostState', state: d.state});
    });
    document.addEventListener('keydown', function(e){
      post({t: 'key', k: e.key, shift: e.shiftKey});
      e.preventDefault();
      e.stopPropagation();
    }, true);
    var hook = setInterval(function(){
      var el = player();
      if (!el || typeof el.getPlayerState !== 'function') return;
      clearInterval(hook);
      p = el;
      try { p.addEventListener('onStateChange', function(s){ post({t: 'state', s: s}); }); } catch (e) {}
      try { p.addEventListener('onError', function(c){ post({t: 'error', code: c}); }); } catch (e) {}
      ready = true;
      post({t: 'ready'});
      try { window.dispatchEvent(new Event('resize')); } catch (e) {}
      setTimeout(function(){ try { if (p.getPlayerState() !== 1) p.playVideo(); } catch (e) {} }, 1500);
    }, 200);
    var lastTime = '';
    setInterval(function(){
      if (!ready) return;
      try {
        // YouTube's own autoplay went on to another video: Plezy decides.
        var now = new URLSearchParams(location.search).get('v');
        if (startId && now && now !== startId) { p.pauseVideo(); return; }
        var m = {t: 'time', cur: p.getCurrentTime(), dur: p.getDuration(), buf: p.getVideoLoadedFraction(),
          vol: p.getVolume(), muted: p.isMuted()};
        if (p.getPlayerState() !== 1) {
          var key = JSON.stringify(m);
          if (key === lastTime) return;
          lastTime = key;
        } else {
          lastTime = '';
        }
        post(m);
      } catch (e) {}
    }, 250);
  }
})();''';

  /// The page hosting the YouTube IFrame player with YouTube's own controls
  /// hidden. It reports state to Flutter with chrome.webview.postMessage and
  /// takes commands from postWebMessage.
  static const String playerHtml = r'''<!doctype html>
<html><head><meta charset="utf-8"><meta name="referrer" content="strict-origin-when-cross-origin">
<style>html,body{margin:0;height:100%;background:#000;overflow:hidden}#p{position:absolute;left:0;top:0;width:100%;height:100%;border:0}</style>
</head><body><div id="p"></div>
<script>
var q = new URLSearchParams(location.search);
var player = null, ready = false;
function post(m){ try { window.chrome.webview.postMessage(m); } catch (e) {} }
var tag = document.createElement('script');
tag.src = 'https://www.youtube.com/iframe_api';
document.head.appendChild(tag);
function onYouTubeIframeAPIReady(){
  player = new YT.Player('p', {
    width: '100%', height: '100%', videoId: q.get('v') || undefined,
    playerVars: { controls: 0, autoplay: 1, rel: 0, playsinline: 1, iv_load_policy: 3, disablekb: 1, fs: 0,
      start: Math.floor(+(q.get('t') || 0)), origin: location.origin, enablejsapi: 1, hl: q.get('hl') || 'en' },
    events: {
      onReady: function(){ ready = true; post({t: 'ready'}); if (q.get('v')) player.playVideo(); },
      onStateChange: function(e){ post({t: 'state', s: e.data}); },
      onError: function(e){ post({t: 'error', code: e.data}); },
      onPlaybackRateChange: function(e){ post({t: 'rate', r: e.data}); }
    }
  });
}
var lastTime = '';
setInterval(function(){
  if (!ready) return;
  try {
    var m = {t: 'time', cur: player.getCurrentTime(), dur: player.getDuration(), buf: player.getVideoLoadedFraction(),
      vol: player.getVolume(), muted: player.isMuted()};
    // Fork: while nothing plays (paused, or the kept page without a video)
    // only changes are sent, not four messages a second.
    if (player.getPlayerState() !== 1) {
      var key = JSON.stringify(m);
      if (key === lastTime) return;
      lastTime = key;
    } else {
      lastTime = '';
    }
    post(m);
  } catch (e) {}
}, 250);
// Fork: the player keeps the largest size it had for this video; a smaller
// view (side panel, leaving fullscreen, a smaller window, the mini player)
// only scales it down. YouTube picks the quality by the player's size, so
// it doesn't switch down and pause to load. A new video starts at the
// view's size.
// Fork: as Android's small window (`fit`, with the picture's shape) the
// picture fills the view, not the player with its black bars around it.
var keepSize = null, fitRatio = 0;
function viewSize(){ return {w: window.innerWidth, h: window.innerHeight}; }
function fitKept(){
  var f = document.getElementById('p');
  var v = viewSize();
  if (!f || v.w < 1 || v.h < 1) return;
  if (!keepSize || v.w * v.h > keepSize.w * keepSize.h) keepSize = v;
  if (keepSize.w === v.w && keepSize.h === v.h) {
    f.style.width = '100%'; f.style.height = '100%'; f.style.transform = '';
    return;
  }
  var pw = keepSize.w, ph = keepSize.h;
  if (fitRatio > 0) { pw = Math.min(pw, ph * fitRatio); ph = pw / fitRatio; }
  var k = Math.min(v.w / pw, v.h / ph);
  f.style.width = keepSize.w + 'px';
  f.style.height = keepSize.h + 'px';
  f.style.transformOrigin = '0 0';
  f.style.transform = 'translate(' + ((v.w - keepSize.w * k) / 2) + 'px,' + ((v.h - keepSize.h * k) / 2) + 'px) scale(' + k + ')';
}
window.addEventListener('resize', fitKept);
fitKept();
window.chrome.webview.addEventListener('message', function(e){
  var m = e.data;
  if (m && m.cmd === 'load') { if (!fitRatio) keepSize = null; fitKept(); }
  if (m && m.cmd === 'fit') { fitRatio = m.ratio || 0; fitKept(); return; }
  if (!player || !ready || !m) return;
  switch (m.cmd) {
    case 'play': player.playVideo(); break;
    case 'pause': player.pauseVideo(); break;
    case 'seek': player.seekTo(m.t, true); break;
    case 'volume': player.setVolume(m.v); break;
    case 'mute': if (m.on) player.mute(); else player.unMute(); break;
    case 'rate': player.setPlaybackRate(m.r); break;
    case 'load': player.loadVideoById({videoId: m.id, startSeconds: m.t || 0}); break;
    case 'frame':
      var f = document.getElementById('p');
      if (f && f.contentWindow) f.contentWindow.postMessage(m.msg, '*');
      break;
  }
});
window.addEventListener('message', function(e){
  if (e.data && e.data.plezyFrame === 'quality') post({t: 'quality', levels: e.data.levels, current: e.data.current,
    currentLabel: e.data.currentLabel, data: e.data.data, cc: e.data.cc, audio: e.data.audio, sb: e.data.sb});
  if (e.data && e.data.plezyFrame === 'stats') post({t: 'stats', size: e.data.size, dropped: e.data.dropped,
    total: e.data.total, ahead: e.data.ahead, nerd: e.data.nerd});
  if (e.data && e.data.plezyFrame === 'cards') post({t: 'cards', cards: e.data.cards});
  if (e.data && e.data.plezyFrame === 'boostState') post({t: 'boostState', state: e.data.state});
});
document.addEventListener('keydown', function(e){
  post({t: 'key', k: e.key, shift: e.shiftKey});
  e.preventDefault();
});
</script></body></html>''';
}
