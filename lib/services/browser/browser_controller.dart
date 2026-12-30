import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../utils/app_logger.dart';
import '../fullscreen_state_manager.dart';
import 'adblock_lists.dart';
import 'browser_bookmarks.dart';
import 'browser_history.dart';
import 'browser_extensions.dart';
import 'browser_native.dart';
import 'download_speed.dart';
import 'extension_popup_size.dart';
import 'video_download/video_downloader.dart';
import 'browser_settings.dart';

class BrowserTabState {
  BrowserTabState(this.id, {this.url, this.title = '', this.isPrivate = false});

  final int id;

  /// InPrivate: no cookies, history or saved tab once it closes.
  final bool isPrivate;
  bool muted = false;

  /// Requests the ad blocker stopped on the current page.
  int blockedCount = 0;

  /// A page the ad blocker kept from opening (on a filter list).
  String? blockedPage;

  /// The site's icon as PNG, when it has one.
  Uint8List? favicon;

  /// Null while the tab shows the new tab page.
  String? url;
  String title;
  bool loading = false;
  bool canGoBack = false;
  bool canGoForward = false;
  bool audio = false;
  bool fullscreen = false;
  bool crashed = false;

  /// The native WebView exists. Restored tabs get theirs when first shown.
  bool live = false;
  bool suspended = false;
  DateTime lastShown = DateTime.now();

  /// The http address a failed https upgrade came from.
  String? upgradedFrom;

  /// Fork: the last video stream the page or one of its frames loaded, and
  /// the Referer it was loaded with ("Play in app player").
  String? mediaUrl;
  String? mediaReferer;

  /// Fork: every video stream or file the page and its frames loaded (in
  /// order, at most [maxPageMedia]), for "Download video".
  final List<({String url, String? referer})> pageMedia = [];
  static const maxPageMedia = 40;

  static bool _isManifest(String url) {
    final path = Uri.tryParse(url)?.path.toLowerCase() ?? '';
    return path.endsWith('.m3u8') || path.endsWith('.mpd');
  }

  /// Fork: notes a stream the page loaded. The first manifest stays the
  /// one to play (usually the master with every quality).
  void noteMedia(String url, String? referer, {bool manifest = false}) {
    if (!pageMedia.any((m) => m.url == url) && pageMedia.length < maxPageMedia) {
      pageMedia.add((url: url, referer: referer));
    }
    final current = mediaUrl;
    final isManifest = manifest || _isManifest(url);
    if (current == null || (isManifest && !_mediaIsManifest)) {
      mediaUrl = url;
      mediaReferer = referer;
      _mediaIsManifest = isManifest;
    }
  }

  bool _mediaIsManifest = false;

  void clearMedia() {
    mediaUrl = null;
    mediaReferer = null;
    _mediaIsManifest = false;
    pageMedia.clear();
  }

  /// One of the app's own pages (settings, filter lists), shown by Flutter.
  bool get isInternal => url?.startsWith('plezy://') ?? false;

  bool get isSecure => url?.startsWith('https://') ?? true;
  String get host => Uri.tryParse(url ?? '')?.host ?? '';
}

enum BrowserDownloadState { running, paused, completed, failed }

class BrowserDownload {
  BrowserDownload(this.id, {required this.url, required this.path, this.name, this.mime});

  /// Positive: the browser engine's download. Negative: a page video the
  /// app downloads itself ([VideoDownloader]).
  final int id;
  String url;

  /// Where the file is (Android videos: a content URI once saved).
  String path;

  /// Shown name when [path] doesn't carry one (a content URI).
  String? name;
  String? mime;
  int received = 0;
  int total = 0;

  /// Fork: page videos: bytes that came over the network since the app
  /// started ([received] only grows with every finished piece).
  int fetched = 0;

  /// Fork: measured once a second while it runs.
  final DownloadSpeed speed = DownloadSpeed();

  /// Progress by other means than bytes (HLS: pieces done), 0..1.
  double? fraction;

  /// Fork: what a page video download is doing besides fetching
  /// ("Joining picture and sound…").
  String? note;
  BrowserDownloadState state = BrowserDownloadState.running;

  bool get isVideo => id < 0;
  String get fileName => name ?? path.split(RegExp(r'[\\/]')).last;
  double? get progress => fraction ?? (total > 0 ? (received / total).clamp(0.0, 1.0) : null);
  bool get active => state == BrowserDownloadState.running || state == BrowserDownloadState.paused;
}

/// Something the browser page asks the user.
sealed class BrowserPrompt {
  const BrowserPrompt(this.tab);
  final int tab;
}

class PermissionPrompt extends BrowserPrompt {
  const PermissionPrompt(super.tab, this.request, this.kind, this.url);
  final int request;
  final int kind;
  final String url;

  String get site => Uri.tryParse(url)?.host ?? url;
}

/// Fork: a right click on the page. [commands] are the engine's own items
/// (by their fixed names, e.g. "copy", "saveImageAs") with their ids.
class ContextMenuPrompt extends BrowserPrompt {
  const ContextMenuPrompt(
    super.tab, {
    required this.request,
    required this.kind,
    required this.editable,
    required this.link,
    required this.linkText,
    required this.source,
    required this.selection,
    required this.page,
    required this.x,
    required this.y,
    required this.commands,
  });
  final int request;

  /// 0 page, 1 image, 2 selected text, 3 audio, 4 video.
  final int kind;
  final bool editable;
  final String link;
  final String linkText;
  final String source;
  final String selection;
  final String page;

  /// Physical pixels in the app window.
  final int x;
  final int y;
  final Map<String, int> commands;
}

class DownloadPrompt extends BrowserPrompt {
  const DownloadPrompt(super.tab, this.request, this.url, this.path, this.size);
  final int request;
  final String url;
  final String path;
  final int size;
}

/// Fork: an extension allowed in private tabs did not start there.
class PrivateExtensionsNotice extends BrowserPrompt {
  const PrivateExtensionsNotice() : super(0);
}

class PopupBlockedNotice extends BrowserPrompt {
  const PopupBlockedNotice(super.tab, this.url, this.site, {this.redirect = false});
  final String url;

  /// The site that tried to open it.
  final String site;

  /// The page tried to leave for [url] right after opening a pop-up.
  final bool redirect;
}

class HttpFallbackNotice extends BrowserPrompt {
  const HttpFallbackNotice(super.tab, this.httpUrl);
  final String httpUrl;
}

class BlockedSchemeNotice extends BrowserPrompt {
  const BlockedSchemeNotice(super.tab, this.url);
  final String url;
}

class CrashedNotice extends BrowserPrompt {
  const CrashedNotice(super.tab);
}

class UnresponsiveNotice extends BrowserPrompt {
  const UnresponsiveNotice(super.tab);
}

/// Tabs of the in-app browser. Only the shown tab runs; the others are
/// suspended after [BrowserSettings.suspendMinutes], unless they play audio.
class BrowserController extends ChangeNotifier with WidgetsBindingObserver {
  BrowserController._() {
    _native.events.listen(_onEvent);
    WidgetsBinding.instance.addObserver(this);
  }

  static final BrowserController instance = BrowserController._();

  static const _tabsKey = 'browser.tabs';

  /// After the browser was closed this long, its WebViews are released
  /// completely. The tabs stay and load again when shown.
  static const releaseAfter = Duration(minutes: 30);

  final _native = BrowserNative.instance;
  final _settings = BrowserSettings.instance;
  final List<BrowserTabState> tabs = [];
  final StreamController<BrowserPrompt> _prompts = StreamController<BrowserPrompt>.broadcast();
  final StreamController<String> _shortcuts = StreamController<String>.broadcast();

  Stream<BrowserPrompt> get prompts => _prompts.stream;

  final StreamController<void> _pageFocus = StreamController<void>.broadcast();

  /// The user clicked into the page (it took the keyboard focus).
  Stream<void> get pageFocused => _pageFocus.stream;

  final StreamController<void> _extensionPopupClosed = StreamController<void>.broadcast();

  /// Fork: the extension popup asked to close.
  Stream<void> get extensionPopupClosed => _extensionPopupClosed.stream;

  final StreamController<ExtensionPopupSize> _extensionPopupSize = StreamController<ExtensionPopupSize>.broadcast();

  /// Fork: the size the open extension popup needs for its content.
  Stream<ExtensionPopupSize> get extensionPopupSize => _extensionPopupSize.stream;

  final StreamController<void> _leavePage = StreamController<void>.broadcast();

  /// Android TV: the remote's Up at the top of the page, back to the toolbar.
  Stream<void> get pageLeft => _leavePage.stream;

  final StreamController<void> _remoteConnected = StreamController<void>.broadcast();

  /// The phone remote's page was opened on a phone.
  Stream<void> get remoteConnected => _remoteConnected.stream;

  Future<String?> startPhoneRemote() => _native.remoteStart();
  Future<void> stopPhoneRemote() => _native.remoteStop();

  final StreamController<void> _focusAddress = StreamController<void>.broadcast();

  /// Android TV: Up three times quickly on the page, to the address bar.
  Stream<void> get addressRequested => _focusAddress.stream;

  /// Moves the remote's focus from the page to the toolbar.
  void leavePage() => _leavePage.add(null);

  /// Whether private tabs can open (Android needs a recent System WebView).
  bool get privateTabsSupported => _native.privateTabs;

  /// Opens a finished download: Android hands it to the app for its type.
  Future<bool> openDownload(BrowserDownload d) => _native.openDownload(d.path);

  /// Android: the system's downloads list.
  Future<void> showDownloadsFolder() => _native.showDownloads();

  /// Android: ends a page's video fullscreen (the Back key); true when one was shown.
  Future<bool> exitPageFullscreen() => _native.exitFullscreen();

  final Map<int, (Rect, double)> _cutouts = {};
  bool _cutoutsQueued = false;

  /// Marks where Flutter content (a popup) lies over the page, in physical
  /// pixels; null removes it. The page gets a hole there, so the popup takes
  /// the clicks while the page stays visible around it.
  void setCutout(int id, Rect? rect, {double radius = 0}) {
    if (rect == null) {
      if (_cutouts.remove(id) == null) return;
    } else {
      if (_cutouts[id] == (rect, radius)) return;
      _cutouts[id] = (rect, radius);
    }
    if (_cutoutsQueued) return;
    _cutoutsQueued = true;
    scheduleMicrotask(() {
      _cutoutsQueued = false;
      unawaited(
        _native.setCutouts([
          for (final (r, radius) in _cutouts.values) ...[
            r.left.floor(),
            r.top.floor(),
            r.right.ceil(),
            r.bottom.ceil(),
            radius.round(),
          ],
        ]),
      );
    });
  }

  /// Ctrl+T, Ctrl+W, Ctrl+L, Ctrl+Tab, Alt+arrows pressed inside a page.
  Stream<String> get shortcuts => _shortcuts.stream;

  /// Downloads of this session, newest first.
  final List<BrowserDownload> downloads = [];

  /// Recently closed tabs (addresses), newest last.
  final List<({String url, String title})> _closed = [];
  bool get canReopen => _closed.isNotEmpty;

  /// Recently closed tabs, newest first.
  List<({String url, String title})> get closedTabs => _closed.reversed.toList();

  bool _ownsFullscreen = false;

  int _nextId = 1;
  int? _activeId;
  bool _shown = false;
  bool _loaded = false;
  Timer? _sweep;
  Timer? _release;
  Timer? _saveTimer;
  DateTime? _hiddenSince;

  BrowserTabState? get active => _byId(_activeId);

  BrowserTabState? _byId(int? id) {
    if (id == null) return null;
    for (final t in tabs) {
      if (t.id == id) return t;
    }
    return null;
  }

  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    await _settings.load();
    await BrowserHistory.instance.load();
    // "Delete cookies when the app closes": done at the next start, before
    // the browser engine runs.
    if (_settings.clearSiteDataOnExit) {
      await BrowserNative.deleteSiteData();
      appLogger.d('Browser: cookies and site data cleared at start');
    }
    if (_settings.restoreTabs) {
      try {
        final prefs = await SharedPreferences.getInstance();
        final saved = jsonDecode(prefs.getString(_tabsKey) ?? '{}');
        if (saved is Map && saved['tabs'] is List) {
          for (final entry in saved['tabs'] as List) {
            if (entry is! Map) continue;
            final url = entry['url'];
            tabs.add(
              BrowserTabState(
                _nextId++,
                url: url is String && url.isNotEmpty ? url : null,
                title: entry['title'] is String ? entry['title'] as String : '',
              ),
            );
          }
          final index = saved['active'];
          if (index is int && index >= 0 && index < tabs.length) _activeId = tabs[index].id;
        }
      } catch (e) {
        appLogger.d('Browser tabs restore: $e');
      }
    }
    if (tabs.isEmpty) tabs.add(BrowserTabState(_nextId++, url: _homeUrl()));
    _activeId ??= tabs.first.id;
    notifyListeners();
  }

  String? _homeUrl() {
    if (_settings.newTabPage != BrowserNewTabPage.custom) return null;
    return resolveInput(_settings.customNewTab);
  }

  /// Whether the browser page is on screen. Hidden, every tab counts as not
  /// shown and suspends on schedule.
  Future<void> setShown(bool shown) async {
    if (_shown == shown) return;
    _shown = shown;
    appLogger.d(
      'Browser: ${shown ? 'shown' : 'hidden'} (${tabs.length} tabs, ${tabs.where((t) => t.live).length} running)',
    );
    if (shown) {
      _hiddenSince = null;
      _release?.cancel();
      _sweep ??= Timer.periodic(const Duration(seconds: 30), (_) => _suspendIdle());
      final tab = active;
      if (tab != null) await _show(tab);
    } else {
      _hiddenSince = DateTime.now();
      active?.lastShown = DateTime.now();
      if (_ownsFullscreen) unawaited(_syncFullscreen(false));
      _release?.cancel();
      _release = Timer(releaseAfter, _releaseAll);
    }
    await _applyVisibility();
    notifyListeners();
  }

  /// The native page shows only for a live tab without a blocked-page warning.
  Future<void> _applyVisibility() {
    final tab = active;
    return _native.setVisible(
      _shown && tab != null && tab.live && tab.url != null && !tab.isInternal && tab.blockedPage == null,
    );
  }

  static const settingsPage = 'plezy://settings';
  static const filtersPage = 'plezy://filters';
  static const historyPage = 'plezy://history';

  /// Shows one of the app's own pages in a tab, reusing an open one.
  Future<void> openInternal(String page) async {
    final open = tabs.where((t) => t.url == page).firstOrNull;
    if (open != null) return select(open.id);
    final current = active;
    // An empty new tab is used instead of opening another one.
    if (current != null && current.url == null && !current.isPrivate) {
      current.url = page;
      notifyListeners();
      await _applyVisibility();
      return;
    }
    await newTab(url: page);
  }

  /// Opens the page the ad blocker kept closed, once, in [tab].
  Future<void> proceedBlocked(BrowserTabState tab) async {
    final url = tab.blockedPage;
    if (url == null) return;
    tab.blockedPage = null;
    notifyListeners();
    if (tab.live) await _native.proceedBlocked(tab.id, url);
    await _applyVisibility();
  }

  /// Leaves the warning: back to the page before, or the new tab page.
  Future<void> leaveBlocked(BrowserTabState tab) async {
    tab.blockedPage = null;
    if (!tab.canGoBack) tab.url = null;
    notifyListeners();
    await _applyVisibility();
  }

  /// Creates or wakes the WebView of [tab] and makes it the shown one.
  Future<void> _show(BrowserTabState tab) async {
    tab.lastShown = DateTime.now();
    final url = tab.url;
    if (url == null || tab.isInternal) {
      await _native.setVisible(false);
      return;
    }
    try {
      await _startEngine();
      await _native.setPopupSites(_settings.popupSites);
      if (Platform.isAndroid) {
        _sentPointer = null;
        _syncPointer();
      }
      if (!tab.live) {
        // Open private tabs share one profile: the first one decides.
        if (tab.isPrivate) {
          _privateExtensions = privateWithExtensions;
          if (_privateExtensions) await BrowserExtensions.instance.privateOpened();
        }
        tab.live = true;
        tab.loading = true;
        notifyListeners();
        final created = DateTime.now();
        await _native.createTab(tab.id, url, private: tab.isPrivate, extensions: tab.isPrivate && _privateExtensions);
        if (tab.muted) await _native.setMuted(tab.id, true);
        appLogger.d('Browser tab ${tab.id}: created in ${DateTime.now().difference(created).inMilliseconds} ms');
      } else if (tab.suspended) {
        appLogger.d('Browser tab ${tab.id}: resumed');
        await _native.resume(tab.id);
      }
      if (tab.suspended) {
        tab.suspended = false;
        notifyListeners();
      }
      if (_activeId != tab.id) return;
      await _native.setActive(tab.id);
      await _applyVisibility();
    } catch (e) {
      appLogger.w('Browser tab ${tab.id} could not start', error: e);
      tab.live = false;
      tab.loading = false;
      tab.crashed = true;
      notifyListeners();
    }
  }

  Future<void> select(int id) async {
    final tab = _byId(id);
    if (tab == null) return;
    active?.lastShown = DateTime.now();
    _activeId = id;
    notifyListeners();
    _scheduleSave();
    _syncPointer();
    if (_shown) await _show(tab);
  }

  /// Fork: starts the browser engine without showing a page (extensions).
  Future<void> ensureEngine() async {
    await load();
    await _startEngine();
  }

  Future<void>? _engine;

  /// Starts the engine with all that pages need from the first one on (dark
  /// mode, ad blocking, extensions), whoever asks for it first.
  Future<void> _startEngine() {
    // Ended meanwhile (closed, or its process died).
    if (!_native.isReady) _engine = null;
    return _engine ??= _setUpEngine().catchError((Object e) {
      _engine = null;
      throw e;
    });
  }

  Future<void> _setUpEngine() async {
    final started = DateTime.now();
    await _native.ensureReady(
      httpsUpgrade: _settings.httpsUpgrade,
      cacheLimitMb: _settings.cacheLimitMb,
      tracking: _settings.trackingLevel,
    );
    appLogger.i(
      'Browser: engine started in ${DateTime.now().difference(started).inMilliseconds} ms '
      '(cache limit ${_settings.cacheLimitMb} MB'
      '${Platform.isWindows && !_settings.hardwareVideo ? ', hardware video decoding off' : ''})',
    );
    await _syncDark();
    unawaited(AdblockManager.instance.start());
    try {
      await BrowserExtensions.instance.engineStarted().timeout(const Duration(seconds: 10));
    } catch (e) {
      appLogger.w('Browser extensions: start', error: e);
    }
  }

  bool _privateExtensions = false;

  /// Whether private tabs run the extensions allowed there: as the open ones
  /// do, else as the next one will.
  bool get privateWithExtensions =>
      tabs.any((t) => t.isPrivate && t.live) ? _privateExtensions : BrowserExtensions.instance.anyInPrivate;

  /// Fork: drags a tab to another place in the strip.
  void moveTab(int from, int to) {
    if (from < 0 || from >= tabs.length) return;
    final tab = tabs.removeAt(from);
    tabs.insert(to.clamp(0, tabs.length), tab);
    notifyListeners();
    _scheduleSave();
  }

  /// Fork: puts a background tab to sleep now (frees its memory; it loads
  /// again when shown).
  void sleepTab(int id) {
    final tab = _byId(id);
    if (tab == null || !tab.live || tab.suspended || (_shown && id == _activeId)) return;
    tab.suspended = true;
    unawaited(_native.suspend(tab.id));
    notifyListeners();
  }

  Future<void> selectRelative(int delta) async {
    if (tabs.length < 2) return;
    final index = tabs.indexWhere((t) => t.id == _activeId);
    await select(tabs[(index + delta) % tabs.length].id);
  }

  /// Opens a new tab next to the shown one, with [url] or the new tab page.
  Future<void> newTab({String? url, bool background = false, bool private = false}) async {
    final tab = BrowserTabState(_nextId++, url: url ?? _homeUrl(), isPrivate: private);
    final index = tabs.indexWhere((t) => t.id == _activeId);
    tabs.insert(index < 0 ? tabs.length : index + 1, tab);
    if (background) {
      tab.lastShown = DateTime.now();
      notifyListeners();
      _scheduleSave();
      return;
    }
    // The private new tab page tells which extensions run in private tabs.
    if (private && url == null) unawaited(BrowserExtensions.instance.refresh());
    await select(tab.id);
  }

  Future<void> close(int id) async {
    final index = tabs.indexWhere((t) => t.id == id);
    if (index < 0) return;
    final tab = tabs.removeAt(index);
    final closedUrl = tab.url;
    if (!tab.isPrivate && closedUrl != null) {
      _closed.add((url: closedUrl, title: tab.title));
      if (_closed.length > 20) _closed.removeAt(0);
    }
    if (tab.live) await _native.closeTab(id);
    if (tabs.isEmpty) tabs.add(BrowserTabState(_nextId++, url: _homeUrl()));
    if (_activeId == id) {
      _activeId = null;
      await select(tabs[index.clamp(0, tabs.length - 1)].id);
    } else {
      notifyListeners();
      _scheduleSave();
    }
  }

  /// Reopens the closed tab [index] places back from the newest (0 = the
  /// last one closed).
  Future<void> reopenClosed([int index = 0]) async {
    if (index < 0 || index >= _closed.length) return;
    final entry = _closed.removeAt(_closed.length - 1 - index);
    await newTab(url: entry.url);
  }

  /// Reopens every recently closed tab, oldest first; the newest is shown.
  Future<void> reopenAllClosed() async {
    final entries = [..._closed];
    _closed.clear();
    for (final entry in entries.take(entries.length - 1)) {
      await newTab(url: entry.url, background: true);
    }
    if (entries.isNotEmpty) await newTab(url: entries.last.url);
  }

  Future<void> duplicate(int id) async {
    final tab = _byId(id);
    if (tab == null) return;
    await newTab(url: tab.url, private: tab.isPrivate);
  }

  Future<void> closeOthers(int id) async {
    for (final tab in [...tabs]) {
      if (tab.id != id) await close(tab.id);
    }
  }

  /// Fork: closes the tabs after [id] in the strip.
  Future<void> closeToTheRight(int id) async {
    final index = tabs.indexWhere((t) => t.id == id);
    if (index < 0) return;
    for (final tab in tabs.sublist(index + 1)) {
      await close(tab.id);
    }
  }

  Future<void> setMuted(int id, bool muted) async {
    final tab = _byId(id);
    if (tab == null) return;
    tab.muted = muted;
    notifyListeners();
    if (tab.live) await _native.setMuted(id, muted);
  }

  /// Fork: pauses the page's video (frames included) before the app's
  /// player takes over.
  Future<void> pauseMedia(int id) async {
    final tab = _byId(id);
    if (tab != null && tab.live) await _native.pauseMedia(id);
  }

  String? _darkLibrary;

  /// Dark mode for websites: Dark Reader runs in every page unless the site
  /// is excluded. Kept out of the page's view (no global DarkReader), and out
  /// of the windows extensions show in a page (a password manager's list).
  Future<String> _darkScript() async {
    if (!_settings.darkMode) return '';
    final lib = _darkLibrary ??= await rootBundle.loadString('assets/browser/darkreader.min.js');
    final excluded = jsonEncode(_settings.darkExcluded);
    return '(()=>{if(location.protocol==="chrome-extension:")return;'
        // A frame follows the page it is in.
        'const hosts=[location.hostname];'
        'try{const a=location.ancestorOrigins;if(a.length)hosts.push(new URL(a[a.length-1]).hostname);}catch(e){}'
        'const light=hosts.some(n=>{const h=n.replace(/^www\\./,"");'
        'return $excluded.some(s=>h===s||h.endsWith("."+s));});'
        'try{if(window.__plezyDark){window.__plezyDark.disable(!light);}}catch(e){}'
        'if(light)return;'
        // A "chrome" of its own: Dark Reader replaces chrome.runtime.sendMessage
        // with one that returns nothing, which broke extensions' messages.
        'var exports={},module={exports:{}},define=undefined,chrome={};\n'
        '$lib\n'
        ';const D=exports;try{D.setFetchMethod(window.fetch.bind(window));}catch(e){}'
        'const opts={brightness:${_settings.darkBrightness},contrast:${_settings.darkContrast},sepia:0};'
        // Switched off in the page: its frames too, unless it starts again.
        'let off=false;const P={disable(again){off=true;try{D.disable();}catch(e){}if(again)return;'
        'for(const f of document.querySelectorAll("iframe")){'
        'try{f.contentWindow.postMessage("plezy-dark-off","*");}catch(e){}}}};'
        'addEventListener("message",e=>{if(e.data==="plezy-dark-off")P.disable();});'
        'try{Object.defineProperty(window,"__plezyDark",{value:P,configurable:true});}catch(e){}'
        // At the very start the page has no <html> yet, which Dark Reader
        // needs: it starts as soon as that is there, before anything is drawn.
        'const on=()=>{if(!off)D.enable(opts);};'
        'if(document.documentElement)on();else new MutationObserver((_,o)=>{'
        'if(document.documentElement){o.disconnect();on();}}).observe(document,{childList:true});'
        // Fork: some sites (e.g. React or Next.js pages) replace the head
        // while they start and drop Dark Reader's styles; it is switched on
        // again when its styles are missing after loading.
        'const check=()=>{try{if(off||window.__plezyDark!==P)return;'
        'if(!document.querySelector("style.darkreader")){D.disable();D.enable(opts);}}catch(e){}};'
        'if(document.readyState!=="complete")window.addEventListener("load",()=>setTimeout(check,50),{once:true});'
        'document.addEventListener("DOMContentLoaded",()=>setTimeout(check,50),{once:true});'
        'setTimeout(check,1500);setTimeout(check,4000);'
        '})();';
  }

  Future<void> _syncDark() async {
    try {
      await _native.setDarkScript(await _darkScript(), _settings.darkExcluded);
    } catch (e) {
      appLogger.w('Browser dark mode', error: e);
    }
  }

  /// Applies changed dark mode settings to open and new pages.
  Future<void> setDarkMode({bool? enabled, int? brightness, int? contrast}) async {
    await _settings.update(darkMode: enabled, darkBrightness: brightness, darkContrast: contrast);
    await _syncDark();
  }

  Future<void> setDarkExcluded(String site, bool excluded) async {
    await _settings.setDarkExcluded(site, excluded);
    await _syncDark();
  }

  /// Android TV: pointer or element selection for the remote.
  Future<void> setTvPointer(bool value) async {
    await _settings.update(tvPointer: value);
    _syncPointer(force: true);
    notifyListeners();
  }

  /// The pointer for the website in the active tab: remembered per site,
  /// else the setting.
  bool get pointerForActive {
    final host = _host(active?.url);
    return _settings.pointerSites[host] ?? _settings.tvPointer;
  }

  bool? _sentPointer;

  void _syncPointer({bool force = false}) {
    if (!Platform.isAndroid) return;
    final value = pointerForActive;
    if (!force && value == _sentPointer) return;
    _sentPointer = value;
    unawaited(_native.setPointer(value));
  }

  /// ⋮ menu: pointer on or off for the website in the active tab.
  Future<void> togglePointerForSite() async {
    final host = _host(active?.url);
    final value = !pointerForActive;
    if (host.isEmpty) {
      await setTvPointer(value);
      return;
    }
    await _settings.setPointerForSite(host, value);
    _syncPointer();
    notifyListeners();
  }

  Future<void> setTrackingLevel(int level) async {
    await _settings.update(trackingLevel: level);
    await _native.setTrackingPrevention(level);
  }

  /// Deletes cookies and site data; signs out of every website.
  Future<void> clearSiteData() => _restartEngine(BrowserNative.deleteSiteData);

  bool get hasActiveDownloads => downloads.any((d) => d.active);

  Future<void> cancelDownload(int id) => id < 0 ? VideoDownloader.instance.cancel(id) : _native.cancelDownload(id);
  Future<void> pauseDownload(int id) => id < 0 ? VideoDownloader.instance.pause(id) : _native.pauseDownload(id);
  Future<void> resumeDownload(int id) => id < 0 ? VideoDownloader.instance.resume(id) : _native.resumeDownload(id);

  /// Whether [d] can pause (the app's own video downloads always can).
  bool canPause(BrowserDownload d) => d.isVideo || _native.pauseDownloads;

  /// Fork: adds a page video download ([VideoDownloader]) to the list.
  void addVideoDownload(BrowserDownload d) {
    downloads.insert(0, d);
    _measureSpeed();
    notifyListeners();
  }

  /// Fork: a cancelled video download leaves the list.
  void removeVideoDownload(BrowserDownload d) {
    downloads.remove(d);
    notifyListeners();
  }

  /// Fork: a video download's progress or state changed.
  void videoDownloadChanged() {
    _measureSpeed();
    notifyListeners();
  }

  Timer? _speedTimer;
  final Stopwatch _speedClock = Stopwatch()..start();

  /// Fork: reads every running download's speed once a second, also when no
  /// more data arrives (the speed then drops to zero). Stops with the last one.
  void _measureSpeed() {
    if (_speedTimer != null || !downloads.any((d) => d.state == BrowserDownloadState.running)) return;
    _speedTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      var running = false;
      for (final d in downloads) {
        // Joining and converting load nothing.
        if (d.state == BrowserDownloadState.running && d.note == null) {
          d.speed.add(_speedClock.elapsed, d.fetched > 0 ? d.fetched : d.received);
        } else {
          d.speed.reset();
        }
        running |= d.state == BrowserDownloadState.running;
      }
      if (!running) {
        timer.cancel();
        _speedTimer = null;
      }
      notifyListeners();
    });
  }

  void clearFinishedDownloads() {
    downloads.removeWhere((d) => !d.active);
    notifyListeners();
  }

  /// Opens what was typed in the address bar: an address or a search.
  Future<void> go(String input, {BrowserTabState? tab, bool allowHttp = false}) async {
    final target = tab ?? active;
    final url = allowHttp ? input : resolveInput(input);
    if (target == null || url == null) return;
    target
      ..crashed = false
      ..blockedPage = null;
    if (url.startsWith('plezy://')) {
      target.url = url;
      notifyListeners();
      await _applyVisibility();
      return;
    }
    if (!target.live) {
      target.url = url;
      target.title = '';
      notifyListeners();
      if (target.id == _activeId && _shown) await _show(target);
      return;
    }
    target.loading = true;
    notifyListeners();
    await _native.navigate(target.id, url, allowHttp: allowHttp);
    await _applyVisibility();
  }

  Future<void> back() async {
    final tab = active;
    if (tab != null && tab.live) await _native.back(tab.id);
  }

  Future<void> forward() async {
    final tab = active;
    if (tab != null && tab.live) await _native.forward(tab.id);
  }

  Future<void> reload() async {
    final tab = active;
    if (tab == null || tab.url == null) return;
    if (tab.crashed || !tab.live) {
      if (tab.live) await _native.closeTab(tab.id);
      tab
        ..live = false
        ..crashed = false;
      await _show(tab);
      return;
    }
    await _native.reload(tab.id);
  }

  Future<void> stop() async {
    final tab = active;
    if (tab != null && tab.live) await _native.stop(tab.id);
  }

  Future<void> focusPage() async {
    final tab = active;
    if (tab != null && tab.live) await _native.focus(tab.id);
  }

  Future<void> blurPage() => _native.blur();

  Future<void> setHttpsUpgrade(bool value) => _native.setHttpsUpgrade(value);

  /// Allows or blocks pop-ups from [site] from now on.
  Future<void> setPopupAllowed(String site, bool allowed) async {
    await _settings.setPopupAllowed(site, allowed);
    await _native.setPopupSites(_settings.popupSites);
  }

  /// Fork: shows a page outside the tab strip (Free on plex.tv's player
  /// page, Windows) as tab [id]. The tabs' events ignore it.
  Future<void> showStandalone(int id, String url) async {
    await load();
    await _native.ensureReady(
      httpsUpgrade: _settings.httpsUpgrade,
      cacheLimitMb: _settings.cacheLimitMb,
      tracking: _settings.trackingLevel,
    );
    await _native.createTab(id, url);
    await _native.setActive(id);
    await _native.setVisible(true);
  }

  /// Fork: closes a page opened with [showStandalone].
  Future<void> closeStandalone(int id) async {
    await _native.closeTab(id);
    await _native.setVisible(false);
    final tab = active;
    if (tab != null && tab.live) await _native.setActive(tab.id);
  }

  Future<void> navigateStandalone(int id, String url) => _native.navigate(id, url);

  /// Where the page goes, in physical pixels of the Flutter view.
  Future<void> setPageRect({required int left, required int top, required int right, required int bottom}) =>
      _native.setRect(left: left, top: top, right: right, bottom: bottom);

  Future<void> answerPermission(int request, bool allow) => _native.answerPermission(request, allow);
  Future<void> answerContextMenu(int request, int command) => _native.answerContextMenu(request, command);
  Future<void> answerDownload(int request, bool allow, {String? path}) =>
      _native.answerDownload(request, allow, path: path);

  /// Only the host goes into the log, not the full address.
  static String _host(String? url) => Uri.tryParse(url ?? '')?.host ?? '';

  void _log(BrowserEvent e) {
    final t = 'Browser tab ${e.tab}';
    switch (e.type) {
      case 'loading':
        appLogger.d('$t: loading ${_host(e.str('url'))}');
      case 'loaded':
        if (e.flag('ok')) {
          appLogger.d('$t: loaded');
        } else if (e.integer('error') != 14) {
          appLogger.i('$t: load failed (${_host(_byId(e.tab)?.url)}, error ${e.integer('error')})');
        }
      case 'upgraded':
        appLogger.d('$t: upgraded ${_host(e.str('url'))} to https');
      case 'blockedScheme':
        appLogger.i('$t: blocked a local file or script address');
      case 'openTab':
        appLogger.d('$t: opens ${_host(e.str('url'))} in a new tab');
      case 'popupBlocked':
        appLogger.i(
          '$t: ${e.flag('redirect') ? 'tab-under' : 'pop-up'} from ${e.str('site')} to ${_host(e.str('url'))} blocked',
        );
      case 'permission':
        appLogger.d('$t: permission ${e.integer('kind')} requested by ${_host(e.str('url'))}');
      case 'download':
        final name = (e.str('path') ?? '').split(RegExp(r'[\\/]')).last;
        final ext = name.contains('.') ? name.split('.').last : '?';
        appLogger.d('$t: download requested (.$ext, ${e.integer('size')} bytes)');
      case 'adblockStats':
        final ms = (e.data['ms'] as num?)?.toDouble() ?? 0;
        appLogger.d(
          '$t: ad blocker checked ${e.integer('checked')} requests, blocked ${e.integer('blocked')}, '
          'checking took ${ms.toStringAsFixed(1)} ms',
        );
      case 'crashed':
        appLogger.w(
          '$t: WebView2 process failed: ${_failKind(e.integer('kind'))}, reason ${e.integer('reason')}, '
          'exit code ${e.integer('exitCode')}',
        );
      case 'fullscreen':
        appLogger.d('$t: fullscreen ${e.flag('value')}');
    }
  }

  static String _failKind(int kind) => switch (kind) {
    0 => 'browser process exited',
    1 => 'page process exited',
    2 => 'page not responding',
    3 => 'frame process exited',
    4 => 'utility process exited',
    5 => 'sandbox helper exited',
    6 => 'GPU process exited',
    _ => 'kind $kind',
  };

  void _onEvent(BrowserEvent e) {
    if (e.type == 'pageFocus') {
      _pageFocus.add(null);
      return;
    }
    // Fork: an extension's popup closed itself, or opened a link.
    if (e.type == 'extensionPopupClosed') {
      _extensionPopupClosed.add(null);
      return;
    }
    if (e.type == 'extensionPopupSize') {
      final size = ExtensionPopupSize.parse(e.str('size') ?? '');
      if (size != null) _extensionPopupSize.add(size);
      return;
    }
    if (e.type == 'extensionOpenTab') {
      final url = e.str('url');
      if (url != null && url.isNotEmpty) {
        _extensionPopupClosed.add(null);
        // An extension sends the user to the browser's page of extensions:
        // here that is a part of the browser settings.
        if (url.startsWith('chrome://extensions') || url.startsWith('edge://extensions')) {
          unawaited(openInternal(settingsPage));
        } else {
          unawaited(newTab(url: url, private: e.flag('private')));
        }
      }
      return;
    }
    if (e.type == 'privateCleared') {
      unawaited(BrowserExtensions.instance.privateCleared());
      return;
    }
    if (e.type == 'privateExtensionsReady') {
      unawaited(BrowserExtensions.instance.privateReady());
      return;
    }
    if (e.type == 'privateExtensionsFailed') {
      appLogger.w('Browser: an extension did not start in private tabs');
      _prompts.add(const PrivateExtensionsNotice());
      return;
    }
    if (e.type == 'leavePage') {
      _leavePage.add(null);
      return;
    }
    if (e.type == 'focusAddress') {
      _focusAddress.add(null);
      return;
    }
    if (e.type == 'togglePointer') {
      unawaited(togglePointerForSite());
      return;
    }
    if (e.type == 'remoteConnected') {
      _remoteConnected.add(null);
      return;
    }
    if (e.type == 'remoteUrl') {
      final url = e.str('url');
      appLogger.d('Browser: address from the phone remote (${url?.length ?? 0} characters)');
      if (url != null && url.trim().isNotEmpty) unawaited(go(url));
      return;
    }
    if (e.type == 'downloadState') {
      // Also for downloads of tabs that have closed since.
      _onDownload(e);
      notifyListeners();
      return;
    }
    if (e.type == 'adblockReady') {
      AdblockManager.instance.onReady(e.flag('ok'), e.integer('ms'));
      return;
    }
    final tab = _byId(e.tab);
    if (tab == null) return;
    _log(e);
    switch (e.type) {
      case 'state':
        final url = e.str('url');
        if (url != null && url.isNotEmpty) tab.url = url;
        if (tab.id == _activeId) _syncPointer();
        tab
          ..title = e.str('title') ?? tab.title
          ..canGoBack = e.flag('canGoBack')
          ..canGoForward = e.flag('canGoForward');
        // Also catches pages that change their address without loading.
        if (!tab.isPrivate && !tab.loading && tab.url != null) BrowserHistory.instance.visit(tab.url!, tab.title);
        _scheduleSave();
      case 'loading':
        tab.loading = true;
        tab.clearMedia();
        final url = e.str('url');
        if (url != null && url.isNotEmpty) tab.url = url;
      case 'media':
        final url = e.str('url');
        if (url != null && url.isNotEmpty) {
          final referer = e.str('referer');
          tab.noteMedia(url, referer == null || referer.isEmpty ? null : referer, manifest: e.flag('manifest'));
        }
      case 'loaded':
        tab.loading = false;
        // 14 = cancelled, e.g. the http load the https upgrade replaced.
        if (e.integer('error') == 14 && !e.flag('ok')) break;
        final from = tab.upgradedFrom;
        tab.upgradedFrom = null;
        if (!e.flag('ok') && from != null) _prompts.add(HttpFallbackNotice(tab.id, from));
        if (!tab.isPrivate && e.flag('ok') && tab.url != null) BrowserHistory.instance.visit(tab.url!, tab.title);
      case 'upgraded':
        tab.upgradedFrom = e.str('url');
      case 'blockedScheme':
        _prompts.add(BlockedSchemeNotice(tab.id, e.str('url') ?? ''));
      case 'openTab':
        final url = e.str('url');
        if (url != null && url.isNotEmpty) unawaited(newTab(url: url));
      case 'popupBlocked':
        final url = e.str('url');
        final site = e.str('site') ?? '';
        // Fork: sites set to "Never show for this site" stay blocked quietly.
        if (url != null && url.isNotEmpty && !_settings.popupQuietSites.contains(site)) {
          _prompts.add(PopupBlockedNotice(tab.id, url, site, redirect: e.flag('redirect')));
        }
      // Nobody to ask while the browser is closed: denied.
      case 'permission':
        final site = Uri.tryParse(e.str('url') ?? '')?.host ?? '';
        final remembered = tab.isPrivate ? null : _settings.permissionFor(site, e.integer('kind'));
        if (remembered != null) {
          unawaited(answerPermission(e.integer('request'), remembered));
        } else if (_prompts.hasListener) {
          _prompts.add(PermissionPrompt(tab.id, e.integer('request'), e.integer('kind'), e.str('url') ?? ''));
        } else {
          unawaited(answerPermission(e.integer('request'), false));
        }
      case 'contextMenu':
        final raw = e.data['commands'];
        final commands = <String, int>{
          if (raw is Map)
            for (final entry in raw.entries)
              if (entry.key is String && entry.value is num) entry.key as String: (entry.value as num).toInt(),
        };
        if (_prompts.hasListener) {
          _prompts.add(
            ContextMenuPrompt(
              tab.id,
              request: e.integer('request'),
              kind: e.integer('kind'),
              editable: e.flag('editable'),
              link: e.str('link') ?? '',
              linkText: e.str('linkText') ?? '',
              source: e.str('source') ?? '',
              selection: e.str('selection') ?? '',
              page: e.str('page') ?? '',
              x: e.integer('x'),
              y: e.integer('y'),
              commands: commands,
            ),
          );
        } else {
          unawaited(answerContextMenu(e.integer('request'), -1));
        }
      case 'download':
        if (_prompts.hasListener) {
          _prompts.add(
            DownloadPrompt(tab.id, e.integer('request'), e.str('url') ?? '', e.str('path') ?? '', e.integer('size')),
          );
        } else {
          unawaited(answerDownload(e.integer('request'), false));
        }
      case 'fullscreen':
        tab.fullscreen = e.flag('value');
        unawaited(_syncFullscreen(tab.fullscreen));
      case 'favicon':
        final data = e.data['data'];
        tab.favicon = data is Uint8List && data.isNotEmpty ? data : null;
        // Fork: bookmarks and pinned sites take the page's favicon.
        final pageUrl = tab.url;
        if (data is Uint8List && data.isNotEmpty && pageUrl != null && !tab.isPrivate) {
          unawaited(BrowserBookmarks.instance.setIcon(pageUrl, data));
        }
      case 'blocked':
        tab.blockedCount = e.integer('count');
      case 'pageBlocked':
        tab
          ..blockedPage = e.str('url')
          ..loading = false;
        appLogger.i('Browser tab ${tab.id}: page on a filter list kept closed (${_host(e.str('url'))})');
        unawaited(_applyVisibility());
      case 'audio':
        tab.audio = e.flag('value');
      case 'crashed':
        switch (e.integer('kind')) {
          // The page's own process ended: the tab shows the reload page.
          case 1:
            tab
              ..crashed = true
              ..loading = false;
            _prompts.add(CrashedNotice(tab.id));
          // The page hangs: it may still recover, so the user decides.
          case 2:
            _prompts.add(UnresponsiveNotice(tab.id));
          // The whole browser ended: every tab starts again when shown.
          case 0:
            for (final t in tabs) {
              t
                ..live = false
                ..suspended = false
                ..loading = false;
            }
            unawaited(
              _native.dispose().then((_) async {
                final shown = active;
                if (_shown && shown != null) await _show(shown);
              }),
            );
          // A frame (often an ad), the GPU or a helper process: Chromium
          // restarts these itself and the page keeps working.
          default:
            break;
        }
      case 'shortcut':
        final key = e.str('key');
        if (key != null) _shortcuts.add(key);
    }
    notifyListeners();
  }

  void _onDownload(BrowserEvent e) {
    final id = e.integer('download');
    var d = downloads.where((x) => x.id == id).firstOrNull;
    if (d == null) {
      d = BrowserDownload(id, url: e.str('url') ?? '', path: e.str('path') ?? '');
      downloads.insert(0, d);
    }
    d
      ..received = e.integer('received')
      ..total = e.integer('total')
      ..path = e.str('path') ?? d.path
      ..state = switch (e.str('state')) {
        'completed' => BrowserDownloadState.completed,
        'paused' => BrowserDownloadState.paused,
        'failed' => BrowserDownloadState.failed,
        _ => BrowserDownloadState.running,
      };
    _measureSpeed();
    if (d.state == BrowserDownloadState.completed || d.state == BrowserDownloadState.failed) {
      appLogger.d('Browser download $id: ${d.state.name}');
    }
  }

  /// Video fullscreen in a page makes the app window fullscreen too, and
  /// leaving it restores the window, unless the app was fullscreen before.
  Future<void> _syncFullscreen(bool value) async {
    final manager = FullscreenStateManager();
    if (value && !manager.isFullscreen) {
      _ownsFullscreen = true;
      await manager.enterFullscreen();
    } else if (!value && _ownsFullscreen) {
      _ownsFullscreen = false;
      await manager.exitFullscreen();
    }
  }

  /// Suspends tabs not shown for [BrowserSettings.suspendMinutes].
  void _suspendIdle({bool all = false}) {
    final minutes = _settings.suspendMinutes;
    if (minutes <= 0 && !all) return;
    final now = DateTime.now();
    var changed = false;
    for (final tab in tabs) {
      if (!tab.live || tab.suspended) continue;
      final isShown = _shown && tab.id == _activeId;
      if (isShown) continue;
      if (_settings.keepPlayingAwake && tab.audio) continue;
      if (!all && now.difference(tab.lastShown).inMinutes < minutes) continue;
      tab.suspended = true;
      changed = true;
      unawaited(_native.suspend(tab.id));
      appLogger.d('Browser: suspended tab ${tab.id}');
    }
    if (changed) notifyListeners();
  }

  @override
  void didHaveMemoryPressure() {
    if (tabs.any((t) => t.live)) _suspendIdle(all: true);
  }

  Future<void> _releaseAll() async {
    final since = _hiddenSince;
    if (_shown || since == null) return;
    if (hasActiveDownloads || tabs.any((t) => t.live && t.audio && _settings.keepPlayingAwake)) {
      _release = Timer(releaseAfter, _releaseAll);
      return;
    }
    await _closeEngine();
    appLogger.d('Browser: released after ${releaseAfter.inMinutes} minutes closed');
  }

  /// Ends every WebView and the browser processes; tabs load again when shown.
  Future<void> _closeEngine() async {
    _sweep?.cancel();
    _sweep = null;
    for (final tab in tabs) {
      tab
        ..live = false
        ..suspended = false
        ..loading = false;
    }
    await _native.dispose();
  }

  /// Clears the disk cache and keeps cookies and site sign-ins. Open tabs
  /// load again; a new cache limit applies from now on.
  Future<void> clearCache() => _restartEngine(BrowserNative.deleteCache);

  /// Ends the engine, runs [between] once its processes are gone, and shows
  /// the current tab again.
  Future<void> _restartEngine([Future<void> Function()? between]) async {
    await _closeEngine();
    // Let the browser processes exit and release their files.
    await Future<void>.delayed(const Duration(milliseconds: 1500));
    await between?.call();
    if (_shown) {
      _sweep ??= Timer.periodic(const Duration(seconds: 30), (_) => _suspendIdle());
      final tab = active;
      if (tab != null) await _show(tab);
    }
    notifyListeners();
  }

  /// Fork: who decodes videos on pages, the graphics card or the processor.
  /// The engine only takes this when it starts, so a running one restarts
  /// and open pages load again. False while a browser download isn't
  /// finished (a restart would end it): then it applies at the next start.
  Future<bool> setHardwareVideo(bool value) async {
    await _settings.update(hardwareVideo: value);
    if (!_native.isReady) return true;
    if (downloads.any((d) => !d.isVideo && d.active)) return false;
    await _restartEngine();
    return true;
  }

  void _scheduleSave() {
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(seconds: 1), () => unawaited(_save()));
  }

  Future<void> _save() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final index = tabs.where((t) => !t.isPrivate && !t.isInternal).toList().indexWhere((t) => t.id == _activeId);
      await prefs.setString(
        _tabsKey,
        jsonEncode({
          'active': index,
          'tabs': [
            for (final t in tabs.where((t) => !t.isPrivate && !t.isInternal)) {'url': t.url ?? '', 'title': t.title},
          ],
        }),
      );
    } catch (e) {
      appLogger.d('Browser tabs save: $e');
    }
  }

  /// Turns address bar input into an address, searching when it isn't one.
  String? resolveInput(String input) {
    final text = input.trim();
    if (text.isEmpty) return null;
    final lower = text.toLowerCase();
    if (lower.startsWith('http://') || lower.startsWith('https://') || lower.startsWith('about:')) return text;
    // Fork: an extension's own pages.
    if (lower.startsWith('chrome-extension://')) return text;
    if (lower == settingsPage || lower == filtersPage || lower == historyPage) return lower;
    if (!text.contains(' ')) {
      final uri = Uri.tryParse('http://$text');
      final host = uri?.host ?? '';
      if (host.isNotEmpty) {
        if (_isLocal(host) && (host.contains('.') || host == 'localhost' || uri!.hasPort)) return 'http://$text';
        if (host.contains('.') && RegExp(r'\.[a-z]{2,}$|\.xn--[a-z0-9-]+$').hasMatch(host.toLowerCase())) {
          return 'https://$text';
        }
      }
    }
    return _settings.searchUrl(text);
  }

  static bool _isLocal(String host) {
    final h = host.toLowerCase();
    if (h == 'localhost' || !h.contains('.')) return true;
    if (h.endsWith('.local') || h.endsWith('.lan') || h.endsWith('.home.arpa')) return true;
    final parts = h.split('.').map(int.tryParse).toList();
    if (parts.length != 4 || parts.any((p) => p == null)) return false;
    final a = parts[0]!;
    final b = parts[1]!;
    return a == 10 || a == 127 || (a == 192 && b == 168) || (a == 172 && b >= 16 && b <= 31) || (a == 169 && b == 254);
  }
}
