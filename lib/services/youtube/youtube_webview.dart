import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../../utils/app_logger.dart';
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

  static String get tabLabel => Platform.isAndroid ? 'YouTube (beta)' : 'YouTube';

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
  static bool _backfillStarted = false;

  /// Once per app run with the setting on: the videos watched in the app
  /// before (at least 30 seconds) go into the YouTube history too, one
  /// after another in the background.
  static Future<int> backfillHistory({bool now = false}) async {
    if (!(isSupported || YouTubeTvAccount.instance.usedForLists) || (_backfillStarted && !now)) return 0;
    final settings = YouTubeSettings.instance;
    await settings.load();
    if (!settings.syncHistory) return 0;
    _backfillStarted = true;
    final backlog = await settings.historyBacklog();
    if (backlog.isEmpty) return 0;
    // A visit that failed before may be tried again.
    if (now) {
      for (final (id, _) in backlog) {
        _historyDone.remove(id);
      }
    }
    appLogger.i('YouTube history: adding ${backlog.length} earlier videos in the background');
    for (final (id, position) in backlog) {
      addToHistory(id, position);
    }
    return backlog.length;
  }

  /// Adds [videoId] to the signed-in account's YouTube history: YouTube does
  /// not count plays in the embedded player, so the watch page is opened
  /// once in a hidden, muted WebView on the player's profile, at
  /// [position] seconds, and closed again after a few seconds. One video at
  /// a time; skipped while the sign-in page is open.
  static void addToHistory(String videoId, double position) {
    final tv = YouTubeTvAccount.instance;
    if (!(isSupported || tv.usedForLists) || videoId.isEmpty) return;
    // Fork: once per video, unless it was watched a minute further since
    // (left at a third, finished later: YouTube gets the end too).
    final sent = _historyDone[videoId];
    if (sent != null && position < sent + 60) return;
    _historyDone[videoId] = position;
    // Fork: with the sign-in with a code, a direct report instead of a
    // hidden visit of the watch page.
    if (tv.usedForLists) {
      _historyChain = _historyChain.then((_) async {
        if (!YouTubeSettings.instance.syncHistory) return;
        if (await tv.reportWatched(videoId, position)) {
          await YouTubeSettings.instance.markHistorySynced(videoId, position);
        }
      });
      return;
    }
    _historyQueued++;
    _roundTotal++;
    _publishProgress();
    _historyChain = _historyChain.then((_) async {
      // Likes go first: the history can wait, a click should not.
      while (_likesWaiting > 0) {
        await Future<void>.delayed(const Duration(milliseconds: 300));
      }
      if (_signInOpen || !YouTubeSettings.instance.syncHistory) return;
      while (hiddenVisitBlockers.value > 0) {
        await Future<void>.delayed(const Duration(seconds: 1));
      }
      await _withHiddenView(() async {
        var interrupted = false;
        try {
          final url = Uri.https('www.youtube.com', '/watch', {
            'v': videoId,
            if (position >= 1) 't': '${position.floor()}s',
          });
          await _channel.invokeMethod<void>('authVisit', {...await _profileArgs(), 'url': url.toString()});
          Future<String?> run(String script) async {
            final raw = await _channel.invokeMethod<String>('authScript', {'script': script}).catchError((_) => null);
            final value = raw == null ? null : jsonDecode(raw);
            return value is String ? value : null;
          }

          var reported = false;
          String? last;
          // Fork: first the way yt-dlp marks videos watched: the page's own
          // tracking links (from the player response) are called with the
          // position, signed in, without playing anything. The page player
          // is moved to the same position and paused first, so its own
          // reports (also the one when the page closes) can't send an early
          // position after ours.
          var trackingMissing = false;
          for (var i = 0; i < 40; i++) {
            if (_likesWaiting > 0 || hiddenVisitBlockers.value > 0) {
              interrupted = true;
              break;
            }
            await Future<void>.delayed(const Duration(milliseconds: 500));
            last = await run(_historyTrackingScript(videoId, position));
            if (last == 'sent') {
              // Give the requests a moment before the page closes.
              await Future<void>.delayed(const Duration(seconds: 2));
              reported = true;
              break;
            }
            if (last == 'none' || last == 'error') {
              trackingMissing = true;
              break;
            }
          }
          // Fallback: play the page player at the position and let it report.
          if (!interrupted && !reported) {
            appLogger.d(
              'YouTube history: tracking links ${trackingMissing ? last : 'timed out'}, playing the page instead',
            );
            var playing = false;
            var nearEnd = false;
            var playingTicks = 0;
            for (var i = 0; i < 150; i++) {
              if (_likesWaiting > 0 || hiddenVisitBlockers.value > 0) {
                interrupted = true;
                break;
              }
              await Future<void>.delayed(const Duration(milliseconds: 500));
              if (!playing) {
                last = await run(_historySeekScript(position));
                if (last == 'playing' || last == 'playing-end') {
                  playing = true;
                  nearEnd = last == 'playing-end';
                }
                continue;
              }
              playingTicks++;
              final state = await run(_historyStateScript);
              if (state == 'ended') {
                await Future<void>.delayed(const Duration(seconds: 3));
                reported = true;
                break;
              }
              if (playingTicks >= 30) {
                if (!nearEnd) {
                  await run(_historyPauseScript);
                  await Future<void>.delayed(const Duration(seconds: 3));
                }
                reported = true;
                break;
              }
            }
          }
          if (interrupted || !reported) {
            // Tried again on the next backfill.
            _historyDone.remove(videoId);
            appLogger.d(
              interrupted
                  ? 'YouTube history: visit cut short'
                  : 'YouTube history: page player did not get there (last state: ${last ?? 'none'})',
            );
          } else {
            await YouTubeSettings.instance.markHistorySynced(videoId, position);
            _historyToVerify[videoId] = position;
            appLogger.d('YouTube history: position ${position.floor()} s sent');
          }
        } catch (e) {
          appLogger.d('YouTube history visit failed', error: e);
        } finally {
          if (!_signInOpen) await closeSignIn().catchError((_) {});
        }
      });
    }).whenComplete(() {
      _historyQueued--;
      _roundDone++;
      // The round is done: check what YouTube stored.
      if (_historyQueued == 0 && _historyToVerify.isNotEmpty) {
        _checking = true;
        _scheduleHistoryCheck();
      }
      _publishProgress();
    });
  }

  /// Fork: progress of the running history sync for the settings page;
  /// null while none runs.
  static final ValueNotifier<({int done, int total, bool checking})?> historySyncProgress = ValueNotifier(null);
  static int _roundTotal = 0;
  static int _roundDone = 0;
  static bool _checking = false;

  static void _publishProgress() {
    if (_historyQueued == 0 && !_checking) {
      _roundTotal = 0;
      _roundDone = 0;
      historySyncProgress.value = null;
      return;
    }
    historySyncProgress.value = (done: _roundDone, total: _roundTotal, checking: _checking);
  }

  /// Visits queued or running.
  static int _historyQueued = 0;

  /// Fork: videos visited this round, with the position sent, until the
  /// YouTube history has been read back.
  static final Map<String, double> _historyToVerify = {};

  /// Videos already sent a second time after a mismatch.
  static final Set<String> _historyRetried = {};

  static void _scheduleHistoryCheck() {
    _historyChain = _historyChain
        .then((_) => _verifyHistory())
        .catchError((Object e) {
          appLogger.d('YouTube history check failed', error: e);
        })
        .whenComplete(() {
          _checking = false;
          _publishProgress();
        });
  }

  /// Fork: reads the account's YouTube history and compares each video
  /// visited this round with how far it was watched in the app (10 points of
  /// difference allowed). A video YouTube shows less of is sent once more;
  /// after that it stays as it is.
  /// Videos not on the history page (too far down) are accepted unchecked.
  static Future<void> _verifyHistory() async {
    if (_historyToVerify.isEmpty || _signInOpen) return;
    final sent = Map<String, double>.of(_historyToVerify);
    _historyToVerify.clear();
    final list = await accountProgress();
    if (list == null) {
      appLogger.d('YouTube history check: history could not be read, ${sent.length} videos left unchecked');
      return;
    }
    final onYouTube = {for (final i in list) i.id: i};
    final settings = YouTubeSettings.instance;
    var ok = 0;
    var unchecked = 0;
    final retry = <String, double>{};
    for (final MapEntry(key: id, value: position) in sent.entries) {
      final yt = onYouTube[id];
      if (yt == null) {
        unchecked++;
        continue;
      }
      final double duration = settings.progressOf(id)?.duration ?? yt.seconds.toDouble();
      if (duration <= 0) {
        unchecked++;
        continue;
      }
      final expected = (position / duration * 100).clamp(0.0, 100.0);
      // A video played to its end may show as a full bar or as 95+ %.
      if (yt.percent >= expected - 10 || yt.percent >= 95) {
        ok++;
        continue;
      }
      appLogger.d(
        'YouTube history check: $id shows ${yt.percent.round()} % on YouTube, ${expected.round()} % in the app',
      );
      // Sent once more; a second miss is left as it is. YouTube only takes
      // the full position from real playback (watching in the app), so a
      // video sent without playing may stay at its "started" mark, and
      // sending it again on every launch would not change that.
      if (_historyRetried.add(id)) {
        await settings.unmarkHistorySynced(id);
        _historyDone.remove(id);
        retry[id] = position;
      }
    }
    appLogger.i(
      'YouTube history check: $ok match, ${sent.length - ok - unchecked} behind'
      '${retry.isEmpty ? '' : ' (${retry.length} sent again)'}, $unchecked not checked',
    );
    for (final MapEntry(key: id, value: position) in retry.entries) {
      addToHistory(id, position);
    }
  }

  /// Fork: on the watch page of [videoId], calls the player response's
  /// playback and watch-time tracking links with [position] (as yt-dlp's
  /// --mark-watched does), signed in through the page's cookies. Before that
  /// the page player is moved to the position and paused. Returns 'wait',
  /// 'sending', 'sent', 'none' (no tracking links) or 'error'.
  static String _historyTrackingScript(String videoId, double position) => '''(function(){
  var w=window,k='__plezyHist_${videoId.replaceAll("'", '')}';
  if(w[k])return w[k];
  var p=document.getElementById('movie_player');
  var r=(p&&p.getPlayerResponse&&p.getPlayerResponse())||w.ytInitialPlayerResponse;
  if(!r||!r.videoDetails||r.videoDetails.videoId!=='${videoId.replaceAll("'", '')}')return 'wait';
  var t=r.playbackTracking;
  if(!t||!t.videostatsWatchtimeUrl||!t.videostatsPlaybackUrl)return 'none';
  var len=parseFloat(r.videoDetails.lengthSeconds)||0;
  var pos=Math.max(0,${position.toStringAsFixed(1)});
  if(len>2)pos=Math.min(pos,len-1);
  try{if(p.mute)p.mute();if(p.seekTo)p.seekTo(pos,true);if(p.pauseVideo)p.pauseVideo();}catch(e){}
  w[k]='sending';
  var a='abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_',cpn='';
  for(var i=0;i<16;i++)cpn+=a.charAt(Math.floor(Math.random()*64));
  function link(base,full){
    var x=new URL(base,location.href);
    x.searchParams.set('ver','2');
    x.searchParams.set('cpn',cpn);
    x.searchParams.set('cmt',pos.toFixed(3));
    x.searchParams.set('el','detailpage');
    if(len>0&&!x.searchParams.get('len'))x.searchParams.set('len',String(len));
    if(full){x.searchParams.set('st','0');x.searchParams.set('et',pos.toFixed(3));}
    return x.toString();
  }
  setTimeout(function(){
    try{if(p&&p.pauseVideo)p.pauseVideo();}catch(e){}
    fetch(link(t.videostatsPlaybackUrl.baseUrl,false),{credentials:'include',mode:'no-cors'})
      .then(function(){return fetch(link(t.videostatsWatchtimeUrl.baseUrl,true),{credentials:'include',mode:'no-cors'});})
      .then(function(){w[k]='sent';},function(){w[k]='error';});
  },1500);
  return 'sending';
})()''';

  /// Fork: on the watch page, skips or waits out an ad, then seeks the
  /// page's player to [position] (3 s before the end at most) and plays it
  /// muted. 'playing', or 'playing-end' when that is the last few seconds.
  static String _historySeekScript(double position) => '''(function(){
  var p=document.getElementById('movie_player');
  if(!p||!p.getDuration||!p.getPlayerState)return 'wait';
  if(p.classList.contains('ad-showing')||p.classList.contains('ad-interrupting')){
    var b=document.querySelector('.ytp-skip-ad-button,.ytp-ad-skip-button,.ytp-ad-skip-button-modern');
    if(b)b.click();
    return 'ad';
  }
  var d=p.getDuration();
  if(!(d>0))return 'wait';
  if(p.mute)p.mute();
  var target=Math.max(0,Math.min(${position.toStringAsFixed(1)},d-3));
  if(Math.abs(p.getCurrentTime()-target)>4){p.seekTo(target,true);return 'seek';}
  if(p.getPlayerState()!==1){p.playVideo();return 'start';}
  return target>=d-10?'playing-end':'playing';
})()''';

  static const String _historyStateScript = '''(function(){
  var p=document.getElementById('movie_player');
  if(!p||!p.getPlayerState)return 'gone';
  var s=p.getPlayerState();
  return s===0?'ended':(s===1?'playing':'other');
})()''';

  static const String _historyPauseScript = '''(function(){
  var p=document.getElementById('movie_player');
  if(p&&p.pauseVideo)p.pauseVideo();
  return 'paused';
})()''';

  /// Fork: screens that show a native view where the hidden history view
  /// would show through (the in-app browser, the browser's video player).
  /// Visits wait while one is open and stop when one opens.
  static final ValueNotifier<int> hiddenVisitBlockers = ValueNotifier(0);

  /// One user of the hidden view at a time (history visits, comment likes).
  // Fork: jobs for the hidden view, one at a time. Ones the user waits for
  // (opening History or Watch later) go before background work such as the
  // history sync, which can take minutes.
  static final List<Future<void> Function()> _hiddenJobs = [];

  /// Clicks waiting for the hidden view (likes, History, Watch later): a
  /// history visit in progress stops early for them.
  static int _likesWaiting = 0;
  static int _urgentJobs = 0;
  static bool _hiddenBusy = false;

  static Future<T> _withHiddenView<T>(Future<T> Function() body, {bool urgent = false}) {
    final done = Completer<T>();
    if (urgent) _likesWaiting++;
    Future<void> job() async {
      if (urgent) _likesWaiting--;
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
  static String _likeScript(String commentId, bool like) => r'''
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
'''.replaceAll('__CID__', commentId.replaceAll(RegExp(r"[^A-Za-z0-9_.\-]"), '')).replaceAll('__LIKE__', '$like');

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
    _likesWaiting++;
    appLogger.d('YouTube comment ${like ? 'like' : 'unlike'}: queued');
    try {
      return await _withHiddenView(urgent: true, () async {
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
    } finally {
      _likesWaiting--;
    }
  }

  /// Script for [fetchLikedComments]: reads the first pages of the video's
  /// comments with the page's own sign-in and lists the ones liked by the
  /// account. Answers "wait" until done, then a JSON object.
  static String _likedScript(int pages) => r'''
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
'''.replaceAll('__PAGES__', '$pages');

  /// Fork: reads the account's Watch later list ('wl') or its subscriptions
  /// with their bell setting ('bells') through youtube.com's own requests,
  /// with the page's sign-in. Answers "wait" until done, then a JSON object.
  static String _importScript(String mode) => r'''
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
    const clock = (t) => {
      const m = /^(?:(\d+):)?(\d+):(\d\d)$/.exec((t || '').trim());
      return m ? (Number(m[1] || 0) * 3600 + Number(m[2]) * 60 + Number(m[3])) : 0;
    };
    // Fork: recommendations: view counts and ages from the shown texts
    // (English or German), shorts and ads left out.
    const views = (t) => {
      const m = /([\d.,]+)\s*(K|M|B|Mio\.?|Mrd\.?|Tsd\.?)?/i.exec(t || '');
      if (!m) return 0;
      const unit = (m[2] || '').toLowerCase();
      const mult = unit.startsWith('k') || unit.startsWith('tsd') ? 1e3 : unit.startsWith('m') && !unit.startsWith('mrd') ? 1e6 : unit.startsWith('b') || unit.startsWith('mrd') ? 1e9 : 1;
      return mult === 1 ? Number(m[1].replace(/[.,]/g, '')) || 0 : Math.round(parseFloat(m[1].replace(',', '.')) * mult) || 0;
    };
    // Seconds since posting, -1 when no age is found. Units by word start,
    // so 'mo'/'Monat' (months) never read as minutes.
    const age = (t) => {
      const re = /(\d+)\s*([a-zA-ZäöüÄÖÜ]+)/g;
      let m;
      while ((m = re.exec(t || ''))) {
        const u = m[2].toLowerCase();
        const n = Number(m[1]);
        if (u.startsWith('mo')) return n * 2592000;
        if (u.startsWith('min')) return n * 60;
        if (u.startsWith('sec') || u.startsWith('sek')) return n;
        if (u.startsWith('hour') || u === 'h' || u.startsWith('std') || u.startsWith('stund')) return n * 3600;
        if (u.startsWith('day') || u === 'd' || u.startsWith('tag')) return n * 86400;
        if (u.startsWith('week') || u === 'w' || u.startsWith('woche')) return n * 604800;
        if (u.startsWith('year') || u === 'y' || u.startsWith('jahr')) return n * 31536000;
      }
      return -1;
    };
    const browseIdFor = (m) => m === 'wl' ? 'VLWL' : m === 'hist' ? 'FEhistory' : m === 'rec' ? 'FEwhat_to_watch' : 'FEchannels';
    let data = await browse({ browseId: browseIdFor(mode) });
    for (let page = 0; page < (mode === 'hist' ? 6 : mode === 'rec' ? 6 : 60) && data; page++) {
      let next = null;
      walk(data, (o) => {
        if (mode === 'wl' && o.playlistVideoRenderer) {
          const v = o.playlistVideoRenderer;
          if (!v.videoId || seen.has(v.videoId)) return;
          seen.add(v.videoId);
          const by = (v.shortBylineText && v.shortBylineText.runs && v.shortBylineText.runs[0]) || {};
          const ep = by.navigationEndpoint && by.navigationEndpoint.browseEndpoint;
          out.push({ id: v.videoId, t: text(v.title), c: by.text || '', ci: (ep && ep.browseId) || '', s: Number(v.lengthSeconds || 0) });
        }
        if (mode === 'wl' && o.lockupViewModel && o.lockupViewModel.contentId) {
          const l = o.lockupViewModel;
          if (l.contentType !== 'LOCKUP_CONTENT_TYPE_VIDEO' || seen.has(l.contentId)) return;
          seen.add(l.contentId);
          let title = '';
          walk(l, (x) => { if (!title && x.lockupMetadataViewModel) title = text(x.lockupMetadataViewModel.title); });
          out.push({ id: l.contentId, t: title, c: '', ci: '', s: 0 });
        }
        if (mode === 'hist' && o.videoRenderer && o.videoRenderer.videoId) {
          const v = o.videoRenderer;
          if (seen.has(v.videoId)) return;
          seen.add(v.videoId);
          let p = -1;
          walk(v, (x) => { if (p < 0 && x.thumbnailOverlayResumePlaybackRenderer) p = Number(x.thumbnailOverlayResumePlaybackRenderer.percentDurationWatched || 0); });
          // Fork: every entry (also without a progress bar) with its title
          // and channel, for the History view; p -1 = no bar.
          const by = ((v.ownerText || v.shortBylineText || v.longBylineText || {}).runs || [])[0] || {};
          const ep = by.navigationEndpoint && by.navigationEndpoint.browseEndpoint;
          out.push({ id: v.videoId, p, s: clock(text(v.lengthText)), t: text(v.title), c: by.text || '', ci: (ep && ep.browseId) || '' });
        }
        if (mode === 'hist' && o.lockupViewModel && o.lockupViewModel.contentId) {
          const l = o.lockupViewModel;
          if (l.contentType !== 'LOCKUP_CONTENT_TYPE_VIDEO' || seen.has(l.contentId)) return;
          seen.add(l.contentId);
          let p = -1;
          let len = 0;
          let title = '';
          let channel = '';
          let channelId = '';
          walk(l, (x) => {
            if (p < 0 && x.thumbnailOverlayProgressBarViewModel) p = Number(x.thumbnailOverlayProgressBarViewModel.startPercent || 0);
            if (!len && x.thumbnailBadgeViewModel) len = clock(x.thumbnailBadgeViewModel.text);
            if (!title && x.lockupMetadataViewModel) title = text(x.lockupMetadataViewModel.title);
            if (!channel && x.contentMetadataViewModel) {
              const row = (x.contentMetadataViewModel.metadataRows || [])[0];
              const part = row && (row.metadataParts || [])[0];
              if (part) channel = text(part.text);
            }
            if (!channelId && x.browseEndpoint && /^UC/.test(x.browseEndpoint.browseId || '')) channelId = x.browseEndpoint.browseId;
          });
          out.push({ id: l.contentId, p, s: len, t: title, c: channel, ci: channelId });
        }
        if (mode === 'rec' && o.videoRenderer && o.videoRenderer.videoId) {
          const v = o.videoRenderer;
          if (seen.has(v.videoId)) return;
          seen.add(v.videoId);
          const by = ((v.ownerText || v.shortBylineText || {}).runs || [])[0] || {};
          const ep = by.navigationEndpoint && by.navigationEndpoint.browseEndpoint;
          out.push({
            id: v.videoId, t: text(v.title), c: by.text || '', ci: (ep && ep.browseId) || '',
            s: clock(text(v.lengthText)), v: views(text(v.viewCountText)), a: age(text(v.publishedTimeText)),
          });
        }
        if (mode === 'rec' && o.lockupViewModel && o.lockupViewModel.contentId) {
          const l = o.lockupViewModel;
          if (l.contentType !== 'LOCKUP_CONTENT_TYPE_VIDEO' || seen.has(l.contentId)) return;
          seen.add(l.contentId);
          let title = '';
          let channel = '';
          let channelId = '';
          let len = 0;
          const parts = [];
          walk(l, (x) => {
            if (!title && x.lockupMetadataViewModel) title = text(x.lockupMetadataViewModel.title);
            if (x.contentMetadataViewModel && !parts.length) {
              for (const row of (x.contentMetadataViewModel.metadataRows || [])) {
                for (const part of (row.metadataParts || [])) parts.push(text(part.text));
              }
            }
            if (!len && x.thumbnailBadgeViewModel) len = clock(x.thumbnailBadgeViewModel.text);
            if (!channelId && x.browseEndpoint && /^UC/.test(x.browseEndpoint.browseId || '')) channelId = x.browseEndpoint.browseId;
          });
          channel = parts[0] || '';
          const rest = parts.slice(1).join(' ');
          out.push({ id: l.contentId, t: title, c: channel, ci: channelId, s: len, v: views(parts[1] || ''), a: age(rest) });
        }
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
'''.replaceAll('__MODE__', mode);

  /// Fork: runs [_importScript] in the hidden view. Null when it failed;
  /// the result's `r` says why ("signedout", "error").
  static Future<Map<String, dynamic>?> _import(String mode, {bool urgent = false}) =>
      _runHidden(Uri.https('www.youtube.com', '/feed/channels'), _importScript(mode), mode, urgent: urgent);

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
          appLogger.d('YouTube import $mode: ${result is Map ? result['r'] : '?'} after ${watch.elapsedMilliseconds} ms');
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

  /// Fork: the account's Watch later videos (id, title, channel, seconds).
  static Future<List<Map<String, dynamic>>?> watchLater() async {
    final r = await _import('wl', urgent: true);
    if (r == null || r['r'] != 'ok') return null;
    return [for (final i in r['items'] as List) if (i is Map<String, dynamic>) i];
  }

  /// Fork: the videos youtube.com recommends to the signed-in account on its
  /// home page (id, title, channel, channel id, seconds, views, age in
  /// seconds). Shorts and ads are not included.
  static Future<List<Map<String, dynamic>>?> recommended() async {
    final r = await _import('rec');
    if (r == null || r['r'] != 'ok') return null;
    return [for (final i in r['items'] as List) if (i is Map<String, dynamic>) i];
  }

  /// Fork: how far the account got in recently watched videos (its YouTube
  /// history, newest first): id, percent watched, length in seconds (0 when
  /// unknown).
  static Future<List<({String id, double percent, int seconds})>?> accountProgress() async {
    final r = await _import('hist');
    if (r == null || r['r'] != 'ok') return null;
    return [
      for (final i in r['items'] as List)
        if (i is Map<String, dynamic> && i['id'] is String && ((i['p'] as num?) ?? -1) >= 0)
          (id: i['id'] as String, percent: (i['p'] as num?)?.toDouble() ?? 0, seconds: (i['s'] as num?)?.toInt() ?? 0),
    ];
  }

  /// Fork: the account's YouTube history, newest first (id, title, channel,
  /// channel id, seconds, percent watched or -1).
  static Future<List<Map<String, dynamic>>?> history() async {
    final r = await _import('hist', urgent: true);
    if (r == null || r['r'] != 'ok') return null;
    return [for (final i in r['items'] as List) if (i is Map<String, dynamic>) i];
  }

  static bool _progressSynced = false;

  /// Once per app run with history sync on: positions reached on other
  /// devices (the account's history) come into Continue watching. A video
  /// is only moved forward, never back.
  static Future<int> syncAccountProgress({bool now = false}) async {
    if (!isSupported || (_progressSynced && !now)) return 0;
    final settings = YouTubeSettings.instance;
    await settings.load();
    if (!settings.syncHistory) return 0;
    _progressSynced = true;
    final list = await accountProgress();
    if (list == null) return 0;
    final changed = await settings.mergeAccountProgress(list);
    appLogger.d('YouTube account progress: ${list.length} videos, $changed taken over');
    return changed;
  }

  /// Fork: adds [videoId] to the signed-in account's Watch later on
  /// youtube.com (the API may not change that list). Runs in the hidden view
  /// like the comment likes; false when it could not be done.
  static Future<bool> addToAccountWatchLater(String videoId) => _editWatchLater(videoId, add: true);

  /// Fork: removes [videoId] from the account's Watch later on youtube.com.
  static Future<bool> removeFromAccountWatchLater(String videoId) => _editWatchLater(videoId, add: false);

  static Future<bool> _editWatchLater(String videoId, {required bool add}) async {
    // Goes into the script as text: only a plain video id.
    if (!RegExp(r'^[A-Za-z0-9_-]{6,20}$').hasMatch(videoId)) return false;
    final action = add
        ? "{ addedVideoId: '$videoId', action: 'ACTION_ADD_VIDEO' }"
        : "{ removedVideoId: '$videoId', action: 'ACTION_REMOVE_VIDEO_BY_VIDEO_ID' }";
    final r = await _runHidden(
      Uri.https('www.youtube.com', '/'),
      _watchLaterEditScript.replaceAll('__ACTION__', action),
      add ? 'watch later add' : 'watch later remove',
    );
    return r != null && r['r'] == 'ok';
  }

  static const _watchLaterEditScript = r'''
(() => {
  const S = window.__plezyWl || (window.__plezyWl = { state: 'idle' });
  if (S.state === 'running') return 'wait';
  if (S.state === 'done') return S.result;
  if (!window.ytcfg || !window.ytcfg.get || !window.ytcfg.get('INNERTUBE_API_KEY')) return 'wait';
  S.state = 'running';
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
    const res = await fetch('/youtubei/v1/browse/edit_playlist?key=' + cfg.get('INNERTUBE_API_KEY') + '&prettyPrint=false', {
      method: 'POST',
      credentials: 'include',
      headers,
      body: JSON.stringify({
        context: cfg.get('INNERTUBE_CONTEXT'),
        playlistId: 'WL',
        actions: [__ACTION__],
      }),
    });
    if (!res.ok) return JSON.stringify({ r: 'http', s: res.status });
    const data = await res.json();
    return JSON.stringify({ r: data.status === 'STATUS_SUCCEEDED' ? 'ok' : 'failed', s: data.status || '' });
  };
  run()
    .then((v) => { S.result = v; })
    .catch((e) => { S.result = JSON.stringify({ r: 'error', e: String(e) }); })
    .finally(() => { S.state = 'done'; });
  return 'wait';
})()
''';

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

  static Uri playerUrl(String videoId, {double start = 0, String language = 'en'}) =>
      Uri.https(host, '/player.html', {
        'v': videoId,
        'hl': language,
        if (start > 0) 't': start.floor().toString(),
      });

  /// Injected into every document of the player's WebView, including the
  /// YouTube embed frame, where it reaches the real <video> element and the
  /// player's internal API: any playback speed (1.1×, 1.2×) and quality
  /// selection, which the IFrame API no longer offers. Talks to the host page
  /// with window.postMessage.
  static const String frameScript = r'''(function(){
  if (location.hostname.indexOf('youtube.com') < 0 || location.pathname.indexOf('/embed/') !== 0) return;
  var desiredRate = null;
  // Hide YouTube's own overlays: the "More videos" shelf, end screen cards
  // and the title bar. The player shows its own channel videos instead. The
  // YouTube logo stays.
  var css = '.ytp-pause-overlay,.ytp-pause-overlay-container,.ytp-endscreen-content,.ytp-ce-element,' +
    '.ytp-chrome-top,.ytp-gradient-top,.ytp-show-cards-title,.ytp-cards-teaser,.ytp-cards-button,' +
    '.ytp-suggested-action,.ytp-paid-content-overlay,' +
    // Fork: the "Includes paid promotion" label, whatever the embed build
    // calls it (it showed in the mini player), also by its aria text.
    '[class*="paid-content" i],[class*="paid_content" i],[class*="PaidContent" i],' +
    '[aria-label*="paid promotion" i],[aria-label*="bezahlte werbung" i],' +
    // Newer embed builds draw the title bar (channel avatar, title) with
    // these instead of .ytp-chrome-top.
    '.ytp-title,.ytp-title-channel,.ytp-title-channel-logo,.ytp-title-expanded-overlay,.ytp-chrome-top-buttons,' +
    '.ytp-overlay-top-left,.ytp-overlay-top-right,.ytp-impression-link,.ytPlayerOverlayVideoDetailsRendererHost' +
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
  window.addEventListener('message', function(e){
    var m = e.data;
    if (!m || !m.plezy) return;
    var p = player();
    if (m.plezy === 'rate') { desiredRate = m.r; applyRate(); }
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
setInterval(function(){
  if (!ready) return;
  try {
    post({t: 'time', cur: player.getCurrentTime(), dur: player.getDuration(), buf: player.getVideoLoadedFraction(),
      vol: player.getVolume(), muted: player.isMuted()});
  } catch (e) {}
}, 250);
window.chrome.webview.addEventListener('message', function(e){
  var m = e.data;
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
    currentLabel: e.data.currentLabel, data: e.data.data, cc: e.data.cc, audio: e.data.audio});
});
document.addEventListener('keydown', function(e){
  post({t: 'key', k: e.key, shift: e.shiftKey});
  e.preventDefault();
});
</script></body></html>''';
}
