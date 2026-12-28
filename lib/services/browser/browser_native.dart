import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../../utils/app_logger.dart';
import 'browser_settings.dart';

/// One event from a native browser tab (windows/runner/browser).
class BrowserEvent {
  BrowserEvent(this.type, this.tab, this.data);

  final String type;
  final int tab;
  final Map<Object?, Object?> data;

  String? str(String key) => data[key] as String?;
  bool flag(String key) => data[key] == true;
  int integer(String key) => (data[key] as num?)?.toInt() ?? 0;
}

/// The in-app browser's WebView2 tabs, hosted natively as child windows of
/// the Flutter view. Each tab has its own WebView; only the active one is
/// shown. The browser uses its own profile, separate from YouTube's.
class BrowserNative {
  BrowserNative._() {
    _events.receiveBroadcastStream().listen((event) {
      if (event is! Map) return;
      final type = event['type'];
      final tab = event['tab'];
      if (type is! String || tab is! int) return;
      _stream.add(BrowserEvent(type, tab, event));
    }, onError: (Object e) => appLogger.d('Browser event: $e'));
    if (Platform.isAndroid) {
      privateTabs = false;
      pauseDownloads = false;
      unawaited(
        _channel.invokeMapMethod<String, Object?>('capabilities').then((caps) {
          privateTabs = caps?['privateTabs'] == true;
          pauseDownloads = caps?['pauseDownloads'] == true;
        }, onError: (_) {}),
      );
    }
  }

  static final BrowserNative instance = BrowserNative._();

  static bool get isSupported => Platform.isWindows || Platform.isAndroid;

  /// Android's platform view the page shows in (android/.../browser).
  static const androidViewType = 'plezy/browser_page';

  /// What this platform's browser can do. Windows: everything. Android:
  /// private tabs need a recent System WebView, downloads can't pause.
  bool privateTabs = true;
  bool pauseDownloads = true;

  static const MethodChannel _channel = MethodChannel('com.plezy.retrowave/browser');
  static const EventChannel _events = EventChannel('com.plezy.retrowave/browser/events');

  final StreamController<BrowserEvent> _stream = StreamController<BrowserEvent>.broadcast();
  Stream<BrowserEvent> get events => _stream.stream;

  Future<void>? _ready;

  /// The browser engine runs (tabs or the ad blocker can be used).
  bool get isReady => _ready != null;
  Map<String, int>? _rect;
  bool _visible = false;

  /// The cache limit the running browser was started with, in MB.
  int? activeCacheLimitMb;

  static const _cacheFolders = {'Cache', 'Code Cache', 'GPUCache', 'Service Worker', 'DawnCache', 'ShaderCache'};

  Future<void> ensureReady({required bool httpsUpgrade, required int cacheLimitMb, required int tracking}) {
    final ready = _ready ??= _init(httpsUpgrade, cacheLimitMb, tracking);
    return ready.catchError((Object e) {
      _ready = null;
      throw e;
    });
  }

  static Future<Directory> _profileDir() async {
    final support = await getApplicationSupportDirectory();
    return Directory('${support.path}${Platform.pathSeparator}browser_webview');
  }

  Future<void> _init(bool httpsUpgrade, int cacheLimitMb, int tracking) async {
    final profile = await _profileDir();
    await profile.create(recursive: true);
    await _channel.invokeMethod<bool>('initialize', {
      'userDataFolder': profile.path,
      'httpsUpgrade': httpsUpgrade,
      'tracking': tracking,
      'arguments': [
        '--disk-cache-size=${cacheLimitMb * 1024 * 1024}',
        // Fork: Chromium's switch that blocks third-party cookies.
        if (BrowserSettings.instance.blockThirdPartyCookies) '--test-third-party-cookie-phaseout',
        // Fork: videos are decoded by the processor (BrowserSettings.hardwareVideo).
        if (!BrowserSettings.instance.hardwareVideo) '--disable-accelerated-video-decode',
      ].join(' '),
    });
    activeCacheLimitMb = cacheLimitMb;
    final rect = _rect;
    if (rect != null) await _channel.invokeMethod<void>('setRect', rect);
    await _channel.invokeMethod<void>('setVisible', {'visible': _visible});
  }

  Future<void> _call(String method, [Map<String, Object?>? args]) async {
    if (_ready == null) return;
    try {
      await _channel.invokeMethod<void>(method, args);
    } catch (e) {
      appLogger.d('Browser $method: $e');
    }
  }

  /// Creates the WebView for tab [id] and loads [url]. Throws when WebView2
  /// could not start.
  ///
  /// [extensions]: a private tab that runs the allowed extensions, in a
  /// profile Plezy clears itself (InPrivate can't run any).
  Future<void> createTab(int id, String url, {bool private = false, bool extensions = false}) =>
      _channel.invokeMethod<bool>('createTab', {'id': id, 'url': url, 'private': private, 'extensions': extensions});
  Future<void> setMuted(int id, bool value) => _call('setMuted', {'id': id, 'value': value});
  Future<void> pauseMedia(int id) => _call('pauseMedia', {'id': id});
  Future<void> setCutouts(List<int> rects) => _call('setCutouts', {'rects': rects});
  Future<void> adblockLoad(String config) => _call('adblockLoad', {'config': config});
  Future<void> adblockSetEnabled(bool value) => _call('adblockSetEnabled', {'value': value});
  Future<void> adblockSetOffSites(List<String> sites) => _call('adblockSetOffSites', {'sites': sites});
  Future<void> proceedBlocked(int id, String url) => _call('proceedBlocked', {'id': id, 'url': url});

  /// [excluded]: sites that stay light, also behind the page while it loads.
  Future<void> setDarkScript(String script, List<String> excluded) =>
      _call('setDarkScript', {'script': script, 'excluded': excluded});
  Future<void> setTrackingPrevention(int level) => _call('setTrackingPrevention', {'level': level});
  Future<void> cancelDownload(int download) => _call('cancelDownload', {'download': download});
  Future<void> pauseDownload(int download) => _call('pauseDownload', {'download': download});
  Future<void> resumeDownload(int download) => _call('resumeDownload', {'download': download});

  Future<void> closeTab(int id) => _call('closeTab', {'id': id});

  // Fork: browser extensions (Windows).
  Future<List<Map<Object?, Object?>>> extensionList() async =>
      ((await _channel.invokeMethod<List<Object?>>('extensionList')) ?? const [])
          .whereType<Map<Object?, Object?>>()
          .toList();

  /// Fork: loads an extension's popup window out of sight; it reports the size
  /// it needs (`extensionPopupSize`) and is shown by [extensionPopupPlace].
  /// [private]: the extension as it runs in private tabs. [allowed]: what it
  /// is told when it asks whether it may run there.
  Future<void> extensionPopupOpen(String url, {bool private = false, bool allowed = false}) =>
      _channel.invokeMethod<void>('extensionPopupOpen', {'url': url, 'private': private, 'allowed': allowed});

  /// Shows or moves it to [rect] (physical pixels of the app window).
  Future<void> extensionPopupPlace(Rect rect) => _channel.invokeMethod<void>('extensionPopupPlace', {
    'left': rect.left.round(),
    'top': rect.top.round(),
    'width': rect.width.round(),
    'height': rect.height.round(),
  });
  Future<void> extensionPopupClose() => _call('extensionPopupClose', const {});
  Future<String?> extensionAdd(String folder) => _channel.invokeMethod<String>('extensionAdd', {'path': folder});
  Future<void> extensionRemove(String id) => _channel.invokeMethod<void>('extensionRemove', {'id': id});

  /// The extensions private tabs run: id, folder (empty: no longer) and
  /// enabled. Applies to the next private tab opened while there is none.
  Future<void> extensionsInPrivate(List<Map<String, Object>> extensions) =>
      _call('extensionsInPrivate', {'extensions': extensions});

  /// Clears what private tabs left when the app ended before they closed.
  Future<void> privateClear() => _call('privateClear', const {});

  /// The browser engine's version, or "".
  Future<String> engineVersion() async =>
      await _channel.invokeMethod<String>('engineVersion').catchError((_) => '') ?? '';
  Future<void> extensionSetEnabled(String id, bool enabled) =>
      _channel.invokeMethod<void>('extensionSetEnabled', {'id': id, 'enabled': enabled});
  Future<void> navigate(int id, String url, {bool allowHttp = false}) =>
      _call('navigate', {'id': id, 'url': url, 'allowHttp': allowHttp});
  Future<void> back(int id) => _call('back', {'id': id});
  Future<void> forward(int id) => _call('forward', {'id': id});
  Future<void> reload(int id) => _call('reload', {'id': id});
  Future<void> stop(int id) => _call('stop', {'id': id});
  Future<void> focus(int id) => _call('focus', {'id': id});

  /// Flutter's focus left the page.
  Future<void> blur() => _call('blur', const {});
  Future<void> suspend(int id) => _call('suspend', {'id': id});
  Future<void> resume(int id) => _call('resume', {'id': id});
  Future<void> setActive(int id) => _call('setActive', {'id': id});
  Future<void> setPointer(bool value) => _call('setPointer', {'value': value});
  Future<void> setPopupSites(List<String> sites) => _call('setPopupSites', {'sites': sites});
  Future<void> setHttpsUpgrade(bool value) => _call('setHttpsUpgrade', {'value': value});

  /// Fork: the picked engine command of a right-click menu, -1 for none.
  Future<void> answerContextMenu(int request, int command) =>
      _call('answerContextMenu', {'request': request, 'command': command});
  Future<void> answerPermission(int request, bool allow) =>
      _call('answerPermission', {'request': request, 'allow': allow});
  Future<void> answerDownload(int request, bool allow, {String? path}) =>
      _call('answerDownload', {'request': request, 'allow': allow, 'path': ?path});

  /// Places the tabs, in physical pixels of the Flutter view.
  Future<void> setRect({required int left, required int top, required int right, required int bottom}) {
    final rect = {'left': left, 'top': top, 'right': right, 'bottom': bottom};
    _rect = rect;
    return _call('setRect', rect);
  }

  Future<void> setVisible(bool visible) {
    if (_visible == visible) return Future<void>.value();
    _visible = visible;
    return _call('setVisible', {'visible': visible});
  }

  /// Closes every tab and the browser processes.
  Future<void> dispose() async {
    await _call('dispose');
    _ready = null;
    activeCacheLimitMb = null;
  }

  static Iterable<File> _cacheFiles(List<FileSystemEntity> entities) =>
      entities.whereType<File>().where((f) => f.path.split(Platform.pathSeparator).any(_cacheFolders.contains));

  /// Android: opens a finished download with the app for its type.
  Future<bool> openDownload(String path) async =>
      await _channel.invokeMethod<bool>('openDownload', {'path': path}).catchError((_) => false) ?? false;

  /// Android TV: starts the phone remote's web server; its address for the
  /// QR code, or null without a network.
  Future<String?> remoteStart() => _channel.invokeMethod<String>('remoteStart').catchError((_) => null);

  Future<void> remoteStop() => _channel.invokeMethod<void>('remoteStop').catchError((_) {});

  /// Android: the system's downloads list.
  Future<void> showDownloads() => _channel.invokeMethod<void>('showDownloads').catchError((_) {});

  /// Android: moves a downloaded video into Movies/Plezy; returns where it
  /// is now (a content URI, or a file path before Android 10). Throws when
  /// it couldn't be saved.
  ///
  /// Fork: [extras] (subtitle files) are saved next to it under the same
  /// name as the video ended up with, plus their `suffix` (".de.srt").
  Future<String> saveVideo(
    String path,
    String name,
    String mime, {
    List<({String path, String suffix, String mime})> extras = const [],
  }) async => (await _channel.invokeMethod<String>('saveVideo', {
    'path': path,
    'name': name,
    'mime': mime,
    'extras': [
      for (final e in extras) {'path': e.path, 'suffix': e.suffix, 'mime': e.mime},
    ],
  }))!;

  /// Fork, Android: joins picture and sound files into one MP4 (or WebM for
  /// VP8/VP9 with Opus/Vorbis) with the system's muxer, without re-encoding.
  /// [output] has no extension; returns the written file, or null.
  Future<String?> muxVideo(List<String> inputs, String output) =>
      _channel.invokeMethod<String>('muxVideo', {'inputs': inputs, 'output': output}).catchError((_) => null);

  /// Android: opens a video saved by [saveVideo] in the app chosen for it.
  Future<bool> openVideo(String location, String mime) async =>
      await _channel.invokeMethod<bool>('openVideo', {'location': location, 'mime': mime}).catchError((_) => false) ??
      false;

  /// Android: leaves a page's video fullscreen; true when there was one.
  Future<bool> exitFullscreen() async =>
      await _channel.invokeMethod<bool>('exitFullscreen').catchError((_) => false) ?? false;

  /// Bytes used by the browser's caches (not its cookies or site sign-ins).
  static Future<int> cacheSize() async {
    if (Platform.isAndroid) {
      try {
        return await _channel.invokeMethod<int>('cacheSize') ?? 0;
      } catch (_) {
        return 0;
      }
    }
    final profile = await _profileDir();
    if (!await profile.exists()) return 0;
    var total = 0;
    try {
      final entities = await profile.list(recursive: true, followLinks: false).toList();
      for (final f in _cacheFiles(entities)) {
        try {
          total += await f.length();
        } catch (_) {}
      }
    } catch (e) {
      appLogger.d('Browser cache size: $e');
    }
    return total;
  }

  /// Cookies and what sites store on the PC (logins, site settings).
  static const _siteDataFolders = {
    'Network',
    'Cookies',
    'Local Storage',
    'Session Storage',
    'IndexedDB',
    'Service Worker',
    'File System',
    'WebStorage',
    'databases',
    'Shared Dictionary',
    'blob_storage',
  };

  /// Deletes the cache folders. Only while no browser process uses them.
  static Future<void> deleteCache() =>
      Platform.isAndroid ? _channel.invokeMethod<void>('clearCache').catchError((_) {}) : _deleteFolders(_cacheFolders);

  /// Deletes cookies and site data. Only while no browser process uses them.
  static Future<void> deleteSiteData() => Platform.isAndroid
      ? _channel.invokeMethod<void>('clearSiteData').catchError((_) {})
      : _deleteFolders(_siteDataFolders);

  static Future<void> _deleteFolders(Set<String> names) async {
    final profile = await _profileDir();
    if (!await profile.exists()) return;
    final dirs = <Directory>[];
    final files = <File>[];
    await for (final entity in profile.list(recursive: true, followLinks: false)) {
      final name = entity.path.split(Platform.pathSeparator).last;
      if (!names.contains(name)) continue;
      // Not inside an already listed folder.
      if (dirs.any((d) => entity.path.startsWith('${d.path}${Platform.pathSeparator}'))) continue;
      if (entity is Directory) dirs.add(entity);
      if (entity is File) files.add(entity);
    }
    for (final file in files) {
      try {
        await file.delete();
      } catch (e) {
        appLogger.d('Browser data delete ${file.path}: $e');
      }
    }
    for (final dir in dirs) {
      try {
        if (await dir.exists()) await dir.delete(recursive: true);
      } catch (e) {
        appLogger.d('Browser cache delete ${dir.path}: $e');
      }
    }
  }
}
