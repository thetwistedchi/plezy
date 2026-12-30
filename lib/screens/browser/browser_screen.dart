import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../focus/dpad_navigator.dart';
import '../../focus/focusable_text_field.dart';
import '../../i18n/retro_strings.dart';
import '../../services/browser/adblock_lists.dart';
import '../../services/file_picker_service.dart';
import '../../services/browser/browser_bookmarks.dart';
import '../../services/browser/browser_controller.dart';
import '../../services/browser/browser_extensions.dart';
import '../../services/browser/browser_history.dart';
import '../../services/browser/browser_native.dart';
import '../../services/browser/browser_settings.dart';
import '../../services/browser/extension_popup_size.dart';
import '../../theme/mono_tokens.dart';
import '../../theme/page_backdrop.dart';
import '../../theme/retrowave_colors.dart';
import '../../utils/app_logger.dart';
import '../../utils/dialogs.dart';
import '../../utils/platform_detector.dart';
import '../../widgets/app_icon.dart';
import '../../widgets/remote_shortcuts_dialog.dart';
import '../../widgets/mini_player/video_mini_player.dart' show MinimizableRoute;
import 'address_completion.dart';
import 'browser_icon.dart';
import 'adblock_lists_screen.dart';
import 'browser_history_page.dart';
import 'browser_settings_screen.dart';
import '../../services/browser/clean_url.dart';
import '../../services/browser/page_extract.dart';
import '../../services/browser/video_download/video_downloader.dart';
import '../../services/browser/video_download/video_muxer.dart';
import 'reader_screen.dart';
import 'web_video_player_screen.dart';
import '../youtube/youtube_player_screen.dart';
import '../../services/youtube/youtube_service.dart';

/// The in-app browser: tabs, address bar, bookmarks. Each tab's page is a
/// native WebView2 placed beneath the transparent [_PageSlot].
class BrowserScreen extends StatefulWidget {
  const BrowserScreen({super.key});

  static Future<void> open(BuildContext context, {String? url}) async {
    final controller = BrowserController.instance;
    await controller.load();
    if (url != null) await controller.newTab(url: url);
    if (!context.mounted) return;
    await Navigator.of(context).push(
      NoPageBackdropRoute<void>(
        settings: const RouteSettings(name: 'browser'),
        builder: (_) => const BrowserScreen(),
      ),
    );
  }

  @override
  State<BrowserScreen> createState() => _BrowserScreenState();
}

class _Notice {
  const _Notice(
    this.text, {
    this.action,
    this.onAction,
    this.action2,
    this.onAction2,
    this.action3,
    this.onAction3,
    this.warning = false,
  });
  final String text;
  final String? action;
  final VoidCallback? onAction;
  final String? action2;
  final VoidCallback? onAction2;
  final String? action3;
  final VoidCallback? onAction3;
  final bool warning;
}

const _riskyExtensions = {
  'exe',
  'msi',
  'msix',
  'appx',
  'bat',
  'cmd',
  'com',
  'ps1',
  'psm1',
  'vbs',
  'vbe',
  'js',
  'jse',
  'wsf',
  'scr',
  'pif',
  'hta',
  'cpl',
  'reg',
  'lnk',
  'jar',
  'apk',
  'dll',
  'iso',
  'img',
  'vhd',
  'vhdx',
};

class _BrowserScreenState extends State<BrowserScreen> {
  final _controller = BrowserController.instance;
  final _settings = BrowserSettings.instance;
  final _bookmarks = BrowserBookmarks.instance;
  final _address = TextEditingController();
  final _addressFocus = FocusNode(debugLabel: 'browser-address');
  final _keys = FocusNode(debugLabel: 'browser');
  final _toolbarFocus = FocusNode(debugLabel: 'browser-toolbar', canRequestFocus: false, skipTraversal: true);
  final List<StreamSubscription<Object?>> _subs = [];
  _Notice? _notice;
  int _overlays = 0;
  final _addressLink = LayerLink();
  final _suggestPortal = OverlayPortalController();
  List<_Suggestion> _suggestions = const [];
  int _highlighted = -1;
  late final _completion = AddressCompletion(_address);
  bool? _routeCurrent;

  @override
  void initState() {
    super.initState();
    _controller.addListener(_onChanged);
    _bookmarks.addListener(_onChanged);
    _settings.addListener(_onChanged);
    BrowserHistory.instance.addListener(_onChanged);
    AdblockManager.instance.addListener(_onChanged);
    MinimizableRoute.minimizedRevision.addListener(_onChanged);
    _subs.add(_controller.prompts.listen(_onPrompt));
    _subs.add(_controller.shortcuts.listen(_onShortcut));
    _subs.add(
      _controller.pageFocused.listen((_) {
        // A click into the page: close what lies over it.
        final popup = _popupContext;
        if (popup != null && popup.mounted) Navigator.pop(popup);
        if (_addressFocus.hasFocus) _addressFocus.unfocus();
      }),
    );
    // Android TV: Up at the top of the page returns to the toolbar.
    _subs.add(
      _controller.pageLeft.listen((_) {
        final first = _toolbarFocus.traversalDescendants.where((n) => n.canRequestFocus).firstOrNull;
        appLogger.d('Browser: back to the toolbar (${first?.debugLabel ?? 'no button'})');
        (first ?? _keys).requestFocus();
      }),
    );
    _subs.add(
      _controller.addressRequested.listen((_) {
        _addressFocus.requestFocus();
        _address.selection = TextSelection(baseOffset: 0, extentOffset: _address.text.length);
      }),
    );
    _addressFocus.addListener(_onAddressFocus);
    _address.addListener(_onAddressText);
    unawaited(_bookmarks.load());
    _syncAddress();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_controller.active?.url == null) _addressFocus.requestFocus();
    });
  }

  @override
  void dispose() {
    for (final s in _subs) {
      unawaited(s.cancel());
    }
    _controller.removeListener(_onChanged);
    _bookmarks.removeListener(_onChanged);
    _settings.removeListener(_onChanged);
    BrowserHistory.instance.removeListener(_onChanged);
    AdblockManager.instance.removeListener(_onChanged);
    MinimizableRoute.minimizedRevision.removeListener(_onChanged);
    unawaited(_controller.setShown(false));
    if (_remoteStarted) unawaited(_controller.stopPhoneRemote());
    _address.dispose();
    _addressFocus.dispose();
    _keys.dispose();
    _toolbarFocus.dispose();
    super.dispose();
  }

  void _onChanged() {
    if (!mounted) return;
    _syncAddress();
    setState(() {});
  }

  void _syncAddress() {
    if (_addressFocus.hasFocus) return;
    final url = _controller.active?.url ?? '';
    if (_address.text != url) _address.text = url;
  }

  /// The first click into the address bar selects the whole address, like
  /// in other browsers; a further click places the cursor.
  bool _selectOnTap = false;

  void _selectAddress() {
    _address.selection = TextSelection(baseOffset: 0, extentOffset: _address.text.length);
  }

  void _onAddressTap() {
    if (!_selectOnTap) return;
    _selectOnTap = false;
    // After the text field has placed the cursor for this click.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_addressFocus.hasFocus) _selectAddress();
    });
  }

  void _onAddressFocus() {
    if (_addressFocus.hasFocus) {
      _selectOnTap = true;
      _selectAddress();
    } else {
      _selectOnTap = false;
      if (_suggestions.isNotEmpty) _setSuggestions(const []);
      _syncAddress();
    }
  }

  /// Shows the active page only while nothing of Flutter's covers it: the
  /// native view would sit on top of dialogs' input.
  void _syncVisibility() {
    if (!mounted) return;
    unawaited(_controller.setShown((_routeCurrent ?? true) && _overlays == 0));
  }

  Future<T?> _overlay<T>(Future<T?> Function() show) async {
    _overlays++;
    _syncVisibility();
    try {
      return await show();
    } finally {
      _overlays--;
      _overlayClosed = DateTime.now();
      _syncVisibility();
    }
  }

  /// When a dialog or popup last closed: the Back press that closed it (on
  /// key down) must not also leave the browser (Android's Back on key up).
  DateTime _overlayClosed = DateTime(0);

  bool get _overlayJustClosed => DateTime.now().difference(_overlayClosed) < const Duration(milliseconds: 700);

  // ---- Suggestions ----

  void _onAddressText() {
    // A suggestion shown in the field: nothing was typed.
    if (_completion.isShown) return;
    if (!_addressFocus.hasFocus) return _setSuggestions(const []);
    final query = _address.text.trim().toLowerCase();
    if (query.length < 3 || query == (_controller.active?.url ?? '').toLowerCase()) {
      return _setSuggestions(const []);
    }
    final seen = <String>{};
    final starts = <_Suggestion>[];
    final contains = <_Suggestion>[];
    void consider(String url, String title, bool bookmark) {
      final key = url.endsWith('/') ? url.substring(0, url.length - 1) : url;
      if (!seen.add(key)) return;
      final bare = key.toLowerCase().replaceFirst(RegExp(r'^https?://(www\.)?'), '');
      final t = title.toLowerCase();
      final s = _Suggestion(url: url, title: title, bookmark: bookmark);
      if (bare.startsWith(query)) {
        starts.add(s);
      } else if (bare.contains(query) || t.contains(query)) {
        contains.add(s);
      }
    }

    for (final b in _bookmarks.items) {
      consider(b.url, b.title, true);
    }
    for (final p in BrowserHistory.instance.recent(BrowserHistory.maxEntries)) {
      consider(p.url, p.title, false);
    }
    _setSuggestions([...starts, ...contains].take(6).toList());
  }

  void _setSuggestions(List<_Suggestion> list) {
    _completion.forget();
    if (list.isEmpty && _suggestions.isEmpty) return;
    final wasShown = _suggestions.isNotEmpty;
    _suggestions = list;
    _highlighted = -1;
    if (list.isNotEmpty) {
      if (!wasShown) _suggestPortal.show();
    } else {
      _suggestPortal.hide();
    }
    if (mounted) setState(() {});
  }

  /// Shows suggestion [index] in the address bar: the one under the mouse, or
  /// picked with the arrow keys.
  void _showSuggestion(int index, {required bool byMouse}) {
    if (index < 0 || index >= _suggestions.length) return;
    if (index == _highlighted && _completion.isShown) return;
    if (_completion.show(_suggestions[index].url, byMouse: byMouse)) setState(() => _highlighted = index);
  }

  /// The mouse left the suggestions, or typing goes on.
  void _hideSuggestion() {
    if (!_completion.isShown) return;
    setState(() => _highlighted = -1);
    _completion.restore();
  }

  KeyEventResult _onAddressKey(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    // TV: the on-screen keyboard moves the caret, so Left and Right always
    // leave the field.
    if (PlatformDetector.isTV() && (key == LogicalKeyboardKey.arrowLeft || key == LogicalKeyboardKey.arrowRight)) {
      _addressFocus.focusInDirection(
        key == LogicalKeyboardKey.arrowLeft ? TraversalDirection.left : TraversalDirection.right,
      );
      return KeyEventResult.handled;
    }
    if (_suggestions.isEmpty) return KeyEventResult.ignored;
    if (key == LogicalKeyboardKey.arrowDown || key == LogicalKeyboardKey.arrowUp) {
      final n = _suggestions.length;
      final next = key == LogicalKeyboardKey.arrowDown
          ? (_highlighted + 1) % n
          : (_highlighted <= 0 ? n - 1 : _highlighted - 1);
      if (PlatformDetector.isTV()) {
        setState(() => _highlighted = next);
      } else {
        _showSuggestion(next, byMouse: false);
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.escape) {
      _hideSuggestion();
      _setSuggestions(const []);
      return KeyEventResult.handled;
    }
    // Typing goes on although the mouse rests on a suggestion: with the typed
    // text, not in the middle of the shown address.
    if (_completion.isMouse && !_keysBesideTyping.contains(key)) _hideSuggestion();
    return KeyEventResult.ignored;
  }

  /// Enter opens the shown address; the others type nothing by themselves.
  static final _keysBesideTyping = {
    LogicalKeyboardKey.enter,
    LogicalKeyboardKey.numpadEnter,
    LogicalKeyboardKey.shiftLeft,
    LogicalKeyboardKey.shiftRight,
    LogicalKeyboardKey.controlLeft,
    LogicalKeyboardKey.controlRight,
    LogicalKeyboardKey.altLeft,
    LogicalKeyboardKey.altRight,
    LogicalKeyboardKey.metaLeft,
    LogicalKeyboardKey.metaRight,
  };

  Widget _buildSuggestions(BuildContext context) {
    final t = tokens(context);
    final box = _addressLink.leaderSize;
    return CompositedTransformFollower(
      link: _addressLink,
      targetAnchor: Alignment.bottomLeft,
      offset: const Offset(0, 4),
      showWhenUnlinked: false,
      child: Align(
        alignment: Alignment.topLeft,
        child: TextFieldTapRegion(
          child: _Cutout(
            radius: t.radiusMd,
            child: SizedBox(
              width: box?.width ?? 600,
              child: _NeonPanel(
                child: MouseRegion(
                  onExit: (_) {
                    if (_completion.isMouse) _hideSuggestion();
                  },
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (var i = 0; i < _suggestions.length; i++)
                        // Only when the mouse moves: a list opening under a
                        // resting mouse changes nothing.
                        MouseRegion(
                          onHover: (_) => _showSuggestion(i, byMouse: true),
                          child: InkWell(
                            onTap: () {
                              final url = _suggestions[i].url;
                              _setSuggestions(const []);
                              unawaited(_submit(url));
                            },
                            child: Container(
                              color: i == _highlighted ? t.accent.withValues(alpha: 0.16) : null,
                              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
                              child: Row(
                                children: [
                                  BrowserIcon(
                                    _suggestions[i].bookmark ? Symbols.bookmark_rounded : Symbols.history_rounded,
                                    size: 16,
                                  ),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    child: Text.rich(
                                      TextSpan(
                                        children: [
                                          if (_suggestions[i].title.isNotEmpty)
                                            TextSpan(
                                              text: '${_suggestions[i].title}  ',
                                              style: TextStyle(color: t.text),
                                            ),
                                          TextSpan(
                                            text: _suggestions[i].url,
                                            style: TextStyle(color: t.textMuted, fontSize: 12),
                                          ),
                                        ],
                                      ),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(fontSize: 13),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  void _setNotice(_Notice? notice) {
    if (mounted) setState(() => _notice = notice);
  }

  // ---- Prompts ----

  Future<void> _onPrompt(BrowserPrompt prompt) async {
    switch (prompt) {
      case PermissionPrompt(:final request, :final kind, :final url, :final site, :final tab):
        final private = _controller.tabs.where((t) => t.id == tab).firstOrNull?.isPrivate ?? false;
        final answer = await _overlay(() => _askPermission(kind, url, canRemember: !private));
        final allow = answer?.$1 ?? false;
        if (answer != null && answer.$2) await _settings.setPermission(site, kind, allow);
        await _controller.answerPermission(request, allow);
      case ContextMenuPrompt():
        await _pageContextMenu(prompt);
      case DownloadPrompt(:final request, :final url, :final path, :final size):
        final target = await _overlay(() => _askDownload(url, path, size));
        await _controller.answerDownload(
          request,
          target != null,
          path: target == null || target.isEmpty ? null : target,
        );
      case PopupBlockedNotice(:final url, :final site, :final redirect):
        final target = Uri.tryParse(url)?.host ?? url;
        _setNotice(
          _Notice(
            redirect
                ? '${RetroStrings.redirectBlocked(site)}: $target'
                : (site.isEmpty
                      ? '${RetroStrings.popupBlocked}: $target'
                      : '${RetroStrings.popupBlockedFrom(site)}: $target'),
            action: RetroStrings.openAnyway,
            onAction: () => unawaited(_controller.newTab(url: url)),
            action2: site.isEmpty ? null : RetroStrings.alwaysAllow,
            onAction2: site.isEmpty ? null : () => unawaited(_controller.setPopupAllowed(site, true)),
            action3: site.isEmpty ? null : RetroStrings.popupNeverHere,
            onAction3: site.isEmpty ? null : () => unawaited(_settings.setPopupQuiet(site, true)),
          ),
        );
      case HttpFallbackNotice(:final tab, :final httpUrl):
        _setNotice(
          _Notice(
            RetroStrings.httpsFailed,
            action: RetroStrings.loadOverHttp,
            warning: true,
            onAction: () {
              final target = _controller.tabs.where((t) => t.id == tab).firstOrNull;
              unawaited(_controller.go(httpUrl, tab: target, allowHttp: true));
            },
          ),
        );
      case PrivateExtensionsNotice():
        _setNotice(_Notice(RetroStrings.privateExtensionsFailed, warning: true));
      case BlockedSchemeNotice():
        _setNotice(_Notice(RetroStrings.schemeBlocked, warning: true));
      case UnresponsiveNotice(:final tab):
        if (tab == _controller.active?.id) {
          _setNotice(
            _Notice(
              RetroStrings.tabUnresponsive,
              action: RetroStrings.reload,
              warning: true,
              onAction: () => unawaited(_controller.reload()),
              action2: RetroStrings.wait,
              onAction2: () {},
            ),
          );
        }
      case CrashedNotice(:final tab):
        if (tab == _controller.active?.id) {
          _setNotice(
            _Notice(
              RetroStrings.tabCrashed,
              action: RetroStrings.reload,
              warning: true,
              onAction: () => unawaited(_controller.reload()),
            ),
          );
        }
    }
  }

  /// The answer and whether to remember it for the site.
  Future<(bool, bool)?> _askPermission(int kind, String url, {required bool canRemember}) {
    final host = Uri.tryParse(url)?.host ?? url;
    var remember = false;
    return showScopedDialog<(bool, bool)>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialog) => AlertDialog(
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(RetroStrings.permissionAsk(host, RetroStrings.permissionKind(kind))),
              if (canRemember) ...[
                const SizedBox(height: 12),
                CheckboxListTile(
                  value: remember,
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  title: Text(RetroStrings.rememberForSite),
                  onChanged: (v) => setDialog(() => remember = v ?? false),
                ),
              ],
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, (false, remember)), child: Text(RetroStrings.block)),
            FilledButton(onPressed: () => Navigator.pop(context, (true, remember)), child: Text(RetroStrings.allow)),
          ],
        ),
      ),
    );
  }

  /// A free file name in [dir]: "name.ext", else "name (1).ext" and so on.
  static String _uniquePath(String dir, String name) {
    final sep = Platform.pathSeparator;
    var path = '$dir$sep$name';
    if (!File(path).existsSync()) return path;
    final dot = name.lastIndexOf('.');
    final base = dot > 0 ? name.substring(0, dot) : name;
    final ext = dot > 0 ? name.substring(dot) : '';
    for (var i = 1; i < 1000; i++) {
      path = '$dir$sep$base ($i)$ext';
      if (!File(path).existsSync()) break;
    }
    return path;
  }

  /// Asks before a download. Returns where to save it ('' = the browser's
  /// own choice in the Windows Downloads folder), or null to cancel.
  Future<String?> _askDownload(String url, String path, int size) {
    final name = path.split(RegExp(r'[\\/]')).last;
    final ext = name.contains('.') ? name.split('.').last.toLowerCase() : '';
    final risky = _riskyExtensions.contains(ext);
    final host = Uri.tryParse(url)?.host ?? '';
    final t = tokens(context);
    final folder = _settings.downloadFolder;
    final defaultFolder = path.contains(Platform.pathSeparator)
        ? path.substring(0, path.lastIndexOf(Platform.pathSeparator))
        : '';
    final shownFolder = Platform.isAndroid ? RetroStrings.downloads : (folder.isNotEmpty ? folder : defaultFolder);
    return showScopedDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(RetroStrings.downloadTitle),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(name.isEmpty ? url : name, style: const TextStyle(fontWeight: FontWeight.w600)),
            const SizedBox(height: 4),
            Text(
              [if (host.isNotEmpty) RetroStrings.downloadFrom(host), if (size > 0) _formatSize(size)].join(' · '),
              style: TextStyle(color: t.textMuted),
            ),
            if (!_settings.askWhereToSave && shownFolder.isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(RetroStrings.saveTo(shownFolder), style: TextStyle(color: t.textMuted)),
            ],
            if (risky) ...[
              const SizedBox(height: 12),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const BrowserIcon(Symbols.warning_amber_rounded, size: 20),
                  const SizedBox(width: 8),
                  Expanded(child: Text(RetroStrings.downloadRisky)),
                ],
              ),
            ],
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: Text(RetroStrings.cancel)),
          if (!Platform.isAndroid)
            TextButton(
              onPressed: () async {
                final picked = await FilePickerService.instance.saveFile(
                  dialogTitle: RetroStrings.saveAs,
                  fileName: name.isEmpty ? null : name,
                );
                if (picked != null && context.mounted) Navigator.pop(context, picked);
              },
              child: Text(RetroStrings.saveAs),
            ),
          if (!_settings.askWhereToSave || Platform.isAndroid)
            FilledButton(
              onPressed: () => Navigator.pop(
                context,
                !Platform.isAndroid && folder.isNotEmpty && name.isNotEmpty ? _uniquePath(folder, name) : '',
              ),
              child: Text(RetroStrings.download),
            ),
        ],
      ),
    );
  }

  static String _formatSize(int bytes) {
    if (bytes < 1024 * 1024) return '${(bytes / 1024).ceil()} KB';
    if (bytes < 1024 * 1024 * 1024) return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
  }

  // ---- Actions ----

  void _onShortcut(String key) {
    switch (key) {
      case 'newTab':
        _newTab();
      case 'newPrivateTab':
        _newTab(private: true);
      case 'reopenTab':
        unawaited(_controller.reopenClosed());
      case 'closeTab':
        _closeActive();
      case 'address':
        _addressFocus.requestFocus();
      case 'nextTab':
        unawaited(_controller.selectRelative(1));
      case 'prevTab':
        unawaited(_controller.selectRelative(-1));
      case 'back':
        unawaited(_controller.back());
      case 'forward':
        unawaited(_controller.forward());
    }
  }

  void _newTab({bool private = false}) {
    if (private && !_controller.privateTabsSupported) {
      _setNotice(_Notice(RetroStrings.privateTabsUnsupported, warning: true));
      return;
    }
    unawaited(_controller.newTab(private: private));
    if (_settings.newTabPage != BrowserNewTabPage.custom) _addressFocus.requestFocus();
  }

  void _closeActive() {
    final id = _controller.active?.id;
    if (id != null) unawaited(_controller.close(id));
  }

  Future<void> _submit(String text) async {
    _setNotice(null);
    if (_suggestions.isNotEmpty) _setSuggestions(const []);
    await _controller.go(text);
    _addressFocus.unfocus();
    _keys.requestFocus();
    await _controller.focusPage();
  }

  /// The address bar's menu: the usual entries, with "Copy clean link" after
  /// Copy and "Paste and go" after Paste.
  List<ContextMenuButtonItem> _addressMenuItems(EditableTextState editable) {
    final address = _address.text.trim();
    final copyClean = ContextMenuButtonItem(
      label: RetroStrings.copyCleanLink,
      onPressed: () {
        editable.hideToolbar();
        unawaited(Clipboard.setData(ClipboardData(text: cleanUrl(address))));
      },
    );
    final pasteAndGo = ContextMenuButtonItem(
      label: RetroStrings.pasteAndGo,
      onPressed: () {
        editable.hideToolbar();
        unawaited(_pasteAndGo());
      },
    );
    final items = editable.contextMenuButtonItems;
    final hasCopy = items.any((i) => i.type == ContextMenuButtonType.copy);
    return [
      if (!hasCopy && isWebUrl(address)) copyClean,
      for (final item in items) ...[
        item,
        if (item.type == ContextMenuButtonType.copy && isWebUrl(address)) copyClean,
        if (item.type == ContextMenuButtonType.paste) pasteAndGo,
      ],
    ];
  }

  /// Opens the address in the clipboard, or searches for its text.
  Future<void> _pasteAndGo() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = (data?.text ?? '').replaceAll(RegExp(r'\s+'), ' ').trim();
    if (text.isEmpty || !mounted) return;
    await _submit(text);
  }

  Future<void> _toggleBookmark() async {
    final tab = _controller.active;
    final url = tab?.url;
    if (tab == null || url == null) return;
    if (_bookmarks.contains(url)) {
      await _bookmarks.remove(url);
    } else {
      await _bookmarks.add(Bookmark(title: tab.title.isEmpty ? tab.host : tab.title, url: url, icon: tab.favicon));
    }
  }

  bool _remoteStarted = false;

  /// Android TV: a QR code for the phone remote (PhoneRemoteServer).
  Future<void> _showPhoneRemote() async {
    final url = await _controller.startPhoneRemote();
    if (!mounted) return;
    if (url == null) {
      _setNotice(_Notice(RetroStrings.phoneRemoteNoNetwork, warning: true));
      return;
    }
    _remoteStarted = true;
    BuildContext? dialog;
    final sub = _controller.remoteConnected.listen((_) {
      final d = dialog;
      if (d != null && d.mounted) Navigator.pop(d);
      if (mounted) _setNotice(_Notice(RetroStrings.phoneRemoteConnected));
    });
    try {
      await _overlay(
        () => showScopedDialog<void>(
          context: context,
          builder: (dialogContext) {
            dialog = dialogContext;
            return AlertDialog(
              title: Text(RetroStrings.phoneRemote),
              content: SizedBox(
                width: 360,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    ClipRRect(
                      borderRadius: const BorderRadius.all(Radius.circular(8)),
                      child: QrImageView(data: url, size: 220, backgroundColor: Colors.white),
                    ),
                    const SizedBox(height: 12),
                    SelectableText(url, style: TextStyle(color: tokens(context).textMuted, fontSize: 12)),
                    const SizedBox(height: 12),
                    Text(RetroStrings.phoneRemoteHint),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () {
                    _remoteStarted = false;
                    unawaited(_controller.stopPhoneRemote());
                    Navigator.pop(dialogContext);
                  },
                  child: Text(RetroStrings.stopRemote),
                ),
                FilledButton(
                  autofocus: true,
                  onPressed: () => Navigator.pop(dialogContext),
                  child: Text(RetroStrings.close),
                ),
              ],
            );
          },
        ),
      );
    } finally {
      dialog = null;
      await sub.cancel();
    }
  }

  Future<void> _openSettings() => _controller.openInternal(BrowserController.settingsPage);

  Rect? _rectOf(BuildContext anchor) {
    final box = anchor.findRenderObject() as RenderBox?;
    if (box == null || !box.attached) return null;
    return box.localToGlobal(Offset.zero) & box.size;
  }

  Future<void> _showBookmarks(Rect anchor) async {
    String? editing;
    final name = TextEditingController();
    final url = await _popup<String>(
      anchor,
      width: 380,
      (context) => StatefulBuilder(
        builder: (context, setPanel) => ListenableBuilder(
          listenable: _bookmarks,
          builder: (context, _) {
            final t = tokens(context);
            final items = _bookmarks.items;
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _popupHeader(Symbols.bookmarks_rounded, RetroStrings.bookmarks),
                if (items.isEmpty)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                    child: Text(RetroStrings.noBookmarks, style: TextStyle(color: t.textMuted)),
                  ),
                for (final b in items)
                  if (editing == b.url)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(12, 4, 4, 4),
                      child: Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: name,
                              autofocus: true,
                              decoration: const InputDecoration(isDense: true),
                              onSubmitted: (v) {
                                unawaited(_bookmarks.rename(b.url, v));
                                setPanel(() => editing = null);
                              },
                            ),
                          ),
                          IconButton(
                            icon: const BrowserIcon(Symbols.check_rounded, size: 18),
                            tooltip: RetroStrings.save,
                            onPressed: () {
                              unawaited(_bookmarks.rename(b.url, name.text));
                              setPanel(() => editing = null);
                            },
                          ),
                          IconButton(
                            icon: const BrowserIcon(Symbols.delete_rounded, size: 18),
                            tooltip: RetroStrings.delete,
                            onPressed: () {
                              unawaited(_bookmarks.remove(b.url));
                              setPanel(() => editing = null);
                            },
                          ),
                        ],
                      ),
                    )
                  else
                    ListTile(
                      dense: true,
                      leading: _bookmarkIcon(b, 18),
                      title: Text(b.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                      subtitle: Text(b.host, maxLines: 1, overflow: TextOverflow.ellipsis),
                      onTap: () => Navigator.pop(context, b.url),
                      trailing: IconButton(
                        icon: const BrowserIcon(Symbols.edit_rounded, size: 16),
                        tooltip: RetroStrings.renameBookmark,
                        onPressed: () => setPanel(() {
                          editing = b.url;
                          name.text = b.title;
                        }),
                      ),
                    ),
                const SizedBox(height: 6),
              ],
            );
          },
        ),
      ),
    );
    name.dispose();
    if (url != null) await _submit(url);
  }

  Future<String?> _menu(Rect anchor, List<_MenuEntry> items, {bool alignLeft = false}) => _popup<String>(
    anchor,
    width: 280,
    alignLeft: alignLeft,
    (context) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final item in items)
            if (item.value == null)
              const Divider(height: 9)
            else
              InkWell(
                onTap: item.enabled ? () => Navigator.pop(context, item.value) : null,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                  child: Row(
                    children: [
                      BrowserIcon(item.icon, size: 18, opacity: item.enabled ? 1 : 0.4),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          item.label,
                          style: TextStyle(color: item.enabled ? null : tokens(context).textMuted),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
        ],
      ),
    ),
  );

  _MenuEntry _menuItem(String value, IconData icon, String label, {bool enabled = true}) =>
      _MenuEntry(value, icon, label, enabled: enabled);

  /// The recently closed tabs to pick from, plus "reopen all".
  Future<void> _closedMenu(Rect anchor, {bool alignLeft = false}) async {
    final closed = _controller.closedTabs.take(10).toList();
    if (closed.isEmpty) return;
    String label(({String url, String title}) e) {
      if (e.url == BrowserController.settingsPage) return RetroStrings.browserSettings;
      if (e.url == BrowserController.filtersPage) return RetroStrings.filterLists;
      if (e.url == BrowserController.historyPage) return RetroStrings.history;
      if (e.title.isNotEmpty) return e.title;
      return Uri.tryParse(e.url)?.host ?? e.url;
    }

    final picked = await _menu(anchor, alignLeft: alignLeft, [
      for (var i = 0; i < closed.length; i++) _menuItem('$i', Symbols.history_rounded, label(closed[i])),
      if (closed.length > 1) ...[
        _MenuEntry.divider,
        _menuItem('all', Symbols.add_rounded, RetroStrings.reopenAllClosed(_controller.closedTabs.length)),
      ],
    ]);
    if (picked == null) return;
    if (picked == 'all') {
      await _controller.reopenAllClosed();
    } else {
      await _controller.reopenClosed(int.parse(picked));
    }
  }

  Future<void> _tabMenu(BrowserTabState tab, Offset position) async {
    final picked = await _menu(position & const Size(1, 1), alignLeft: true, [
      _menuItem('reload', Symbols.refresh_rounded, RetroStrings.reload, enabled: tab.url != null),
      _menuItem('duplicate', Symbols.add_rounded, RetroStrings.duplicateTab),
      // Fork: free a background tab's memory now instead of after the timeout.
      _menuItem(
        'sleep',
        Symbols.bedtime_rounded,
        RetroStrings.sleepTabNow,
        enabled: tab.live && !tab.suspended && tab.id != _controller.active?.id,
      ),
      _menuItem(
        'mute',
        tab.muted ? Symbols.volume_up_rounded : Symbols.volume_off_rounded,
        tab.muted ? RetroStrings.unmuteTab : RetroStrings.muteTab,
      ),
      _MenuEntry.divider,
      // Fork: the page of this tab as a bookmark, pinned site or address.
      _menuItem(
        'bookmark',
        Symbols.bookmark_add_rounded,
        _bookmarks.contains(tab.url) ? RetroStrings.removeBookmark : RetroStrings.addBookmark,
        enabled: tab.url != null && !tab.isInternal,
      ),
      _menuItem(
        'pin',
        Symbols.push_pin_rounded,
        _bookmarks.isPinned(tab.url) ? RetroStrings.unpinFromNewTab : RetroStrings.pinToNewTab,
        enabled: tab.url != null && !tab.isInternal,
      ),
      _menuItem(
        'copy',
        Symbols.link_rounded,
        RetroStrings.copyPageAddress,
        enabled: tab.url != null && !tab.isInternal,
      ),
      _menuItem(
        'copyClean',
        Symbols.cleaning_services_rounded,
        RetroStrings.copyCleanLink,
        enabled: tab.url != null && !tab.isInternal,
      ),
      _MenuEntry.divider,
      _menuItem('reopen', Symbols.history_rounded, RetroStrings.recentlyClosed, enabled: _controller.canReopen),
      _menuItem(
        'right',
        Symbols.close_rounded,
        RetroStrings.closeTabsToRight,
        enabled: _controller.tabs.indexWhere((t) => t.id == tab.id) < _controller.tabs.length - 1,
      ),
      _menuItem('others', Symbols.close_rounded, RetroStrings.closeOtherTabs, enabled: _controller.tabs.length > 1),
      _menuItem('close', Symbols.close_rounded, RetroStrings.closeTab),
    ]);
    switch (picked) {
      case 'reload':
        await _controller.select(tab.id);
        await _controller.reload();
      case 'duplicate':
        await _controller.duplicate(tab.id);
      case 'sleep':
        _controller.sleepTab(tab.id);
      case 'mute':
        await _controller.setMuted(tab.id, !tab.muted);
      case 'reopen':
        await _closedMenu(position & const Size(1, 1), alignLeft: true);
      case 'bookmark':
        final url = tab.url;
        if (url != null) {
          if (_bookmarks.contains(url)) {
            await _bookmarks.remove(url);
          } else {
            await _bookmarks.add(
              Bookmark(title: tab.title.isEmpty ? tab.host : tab.title, url: url, icon: tab.favicon),
            );
          }
        }
      case 'pin':
        final url = tab.url;
        if (url != null) {
          if (_bookmarks.isPinned(url)) {
            await _bookmarks.unpin(url);
          } else {
            await _bookmarks.pin(
              Bookmark(title: tab.title.isEmpty ? tab.host : tab.title, url: url, icon: tab.favicon),
            );
          }
        }
      case 'copy':
        final url = tab.url;
        if (url != null) await Clipboard.setData(ClipboardData(text: url));
      case 'copyClean':
        final url = tab.url;
        if (url != null) await Clipboard.setData(ClipboardData(text: cleanUrl(url)));
      case 'right':
        await _controller.closeToTheRight(tab.id);
      case 'others':
        await _controller.closeOthers(tab.id);
      case 'close':
        await _controller.close(tab.id);
    }
  }

  /// Fork: finds the page's video and plays it in the app's player.
  Future<void> _playPageVideo(String url) async {
    final messenger = ScaffoldMessenger.of(context);
    final tab = _controller.active;
    final title = tab?.title ?? url;
    // YouTube pages and embeds go to the app's YouTube player.
    if (tab != null) await _controller.pauseMedia(tab.id);
    if (!mounted) return;
    final youTubeId = PageExtract.youTubeVideoId(url);
    if (youTubeId != null) {
      await _playYouTube(youTubeId, title);
      return;
    }
    try {
      // A stream the page has already started (also inside embedded
      // players from other sites) beats reading the page's markup.
      var video = tab?.mediaUrl;
      var referer = tab?.mediaReferer ?? url;
      if (video == null && PageExtract.isMediaUrl(url)) video = url;
      if (video == null) {
        final html = await PageExtract.fetchHtml(url);
        final found = PageExtract.findVideoUrls(html, url);
        if (found.map(PageExtract.youTubeVideoId).nonNulls.firstOrNull case final id?) {
          if (mounted) await _playYouTube(id, title);
          return;
        }
        video = found.where(PageExtract.isMediaUrl).firstOrNull;
        referer = url;
      }
      if (!mounted) return;
      if (video == null) {
        messenger.showSnackBar(SnackBar(content: Text(RetroStrings.noVideoFound)));
        return;
      }
      await WebVideoPlayerScreen.open(context, url: video, title: title, referer: referer);
    } catch (_) {
      messenger.showSnackBar(SnackBar(content: Text(RetroStrings.noVideoFound)));
    }
  }

  /// Fork: the page's videos for a download: every stream and file the page
  /// and its frames loaded, the address itself, or ones named in its markup.
  /// Several: a list to pick from; then quality, sound and subtitles.
  /// YouTube is left out.
  Future<void> _downloadPageVideo(String url, Rect anchor) async {
    final messenger = ScaffoldMessenger.of(context);
    void say(String text) => messenger.showSnackBar(SnackBar(content: Text(text)));
    final tab = _controller.active;
    final title = tab?.title ?? url;
    if (PageExtract.youTubeVideoId(url) != null) return say(RetroStrings.videoYouTubeNoDownload);
    say(RetroStrings.checkingVideo);
    try {
      final candidates = <({String url, String referer})>[
        for (final m in tab?.pageMedia ?? const <({String url, String? referer})>[])
          (url: m.url, referer: m.referer ?? url),
      ];
      if (candidates.isEmpty && PageExtract.isMediaUrl(url)) candidates.add((url: url, referer: url));
      if (candidates.isEmpty) {
        final found = PageExtract.findVideoUrls(await PageExtract.fetchHtml(url), url);
        if (found.any((v) => PageExtract.youTubeVideoId(v) != null) && !found.any(PageExtract.isMediaUrl)) {
          return say(RetroStrings.videoYouTubeNoDownload);
        }
        candidates.addAll([for (final v in found.where(PageExtract.isMediaUrl)) (url: v, referer: url)]);
      }
      if (candidates.isEmpty) return say(RetroStrings.noVideoFound);

      final (videos, firstProblem) = await _prepareAll(candidates, title);
      if (!mounted) return;
      messenger.hideCurrentSnackBar();
      if (videos.isEmpty) throw firstProblem ?? const VideoDownloadException(VideoDownloadProblem.notVideo);
      final video = videos.length == 1 ? videos.single : await _pickPageVideo(videos, anchor);
      if (video == null || !mounted) return;
      final selection = await _pickVideoChoice(video, anchor);
      if (selection == null || !mounted) return;
      if (video.choices.length > 1) unawaited(BrowserSettings.instance.rememberVideoQuality(selection.video.label));
      var mayFetchFfmpeg = true;
      final convert = Platform.isWindows && BrowserSettings.instance.convertVideos;
      final needsFfmpeg = selection.audio != null || video.extension == 'ts' || convert;
      if (needsFfmpeg && await VideoMuxer.needsDownload) {
        if (!mounted) return;
        mayFetchFfmpeg = await showConfirmDialog(
          context,
          title: RetroStrings.videoNeedsFfmpegTitle,
          message: RetroStrings.videoNeedsFfmpeg,
          confirmText: RetroStrings.videoFfmpegDownload,
          cancelText: RetroStrings.videoSaveWithout,
        );
      }
      await VideoDownloader.instance.start(video, selection, mayFetchFfmpeg: mayFetchFfmpeg, convert: convert);
      say(RetroStrings.videoDownloadStarted);
    } on VideoDownloadException catch (e) {
      appLogger.d('Video download refused: $e');
      messenger.hideCurrentSnackBar();
      say(switch (e.problem) {
        VideoDownloadProblem.protected => RetroStrings.videoProtected,
        VideoDownloadProblem.live => RetroStrings.videoLive,
        VideoDownloadProblem.notVideo => RetroStrings.noVideoFound,
        VideoDownloadProblem.unreachable => RetroStrings.videoUnreachable,
      });
    } catch (e) {
      appLogger.d('Video download: $e');
      messenger.hideCurrentSnackBar();
      say(RetroStrings.noVideoFound);
    }
  }

  /// Checks every candidate (a few at a time). Streams already inside
  /// another one (its qualities and sound tracks) and duplicates are
  /// dropped; the first refusal is kept to explain an empty result.
  Future<(List<PreparedVideo>, VideoDownloadException?)> _prepareAll(
    List<({String url, String referer})> candidates,
    String title,
  ) async {
    final results = List<PreparedVideo?>.filled(candidates.length, null);
    VideoDownloadException? problem;
    var next = 0;
    Future<void> worker() async {
      while (next < candidates.length) {
        final i = next++;
        final c = candidates[i];
        try {
          results[i] = await VideoDownloader.instance
              .prepare(c.url, referer: c.referer, title: title)
              .timeout(const Duration(seconds: 25));
        } on VideoDownloadException catch (e) {
          problem ??= e;
        } catch (_) {}
      }
    }

    await Future.wait([for (var i = 0; i < 3; i++) worker()]);
    final found = results.nonNulls.toList();
    final inner = <String>{
      for (final v in found)
        for (final u in v.innerUrls)
          if (u != v.source.toString()) u,
    };
    final seen = <String>{};
    final list = [
      for (final v in found)
        if (!inner.contains(v.source.toString()) && seen.add(v.source.toString())) v,
    ];
    // Longest first: the programme before trailers and adverts.
    list.sort((a, b) => b.duration.compareTo(a.duration));
    return (list, problem);
  }

  static String _clock(double seconds) {
    final s = seconds.round();
    String two(int v) => v.toString().padLeft(2, '0');
    return s >= 3600 ? '${s ~/ 3600}:${two(s % 3600 ~/ 60)}:${two(s % 60)}' : '${s ~/ 60}:${two(s % 60)}';
  }

  /// Several videos on the page: which one.
  Future<PreparedVideo?> _pickPageVideo(List<PreparedVideo> videos, Rect anchor) {
    return _popup<PreparedVideo>(anchor, width: 420, (context) {
      final t = tokens(context);
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _popupHeader(Symbols.video_library_rounded, RetroStrings.videosOnPage),
          for (final (i, v) in videos.indexed)
            ListTile(
              autofocus: i == 0,
              dense: true,
              leading: const BrowserIcon(Symbols.movie_rounded, size: 20),
              title: Text(
                [
                  if (v.choices.first.label.isNotEmpty) v.choices.first.label else v.extension.toUpperCase(),
                  if (v.duration > 0) _clock(v.duration),
                  if ((v.choices.first.estimatedBytes ?? 0) > 0) '~${_formatSize(v.choices.first.estimatedBytes!)}',
                ].join(' · '),
              ),
              subtitle: Text(
                v.source.host,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: t.textMuted, fontSize: 12),
              ),
              onTap: () => Navigator.pop(context, v),
            ),
          const SizedBox(height: 8),
        ],
      );
    });
  }

  /// Index of the choice matching the last picked quality: the same label,
  /// else the best one not above it (choices are best first). Nothing picked
  /// yet: the best H.264 one, which plays nearly everywhere.
  static int _preferredChoice(List<VideoChoice> choices, String last) {
    if (choices.length < 2) return 0;
    if (last.isEmpty) return math.max(0, choices.indexWhere((c) => c.codec == null || c.codec == 'H.264'));
    final exact = choices.indexWhere((c) => c.label == last);
    if (exact >= 0) return exact;
    int? height(String label) => int.tryParse(RegExp(r'^(\d+)p$').firstMatch(label)?.group(1) ?? '');
    final want = height(last);
    if (want == null) return 0;
    final below = choices.indexWhere((c) => (height(c.label) ?? 1 << 30) <= want);
    return below >= 0 ? below : choices.length - 1;
  }

  /// A tick for the picked entries; the same room left empty for the rest.
  static Widget _mark(bool on) =>
      on ? const BrowserIcon(Symbols.check_rounded, size: 20) : const SizedBox(width: 20, height: 20);

  /// Quality, sound track and subtitles in one pop-out (same as the
  /// downloads list and the page menu). With nothing to choose, a single
  /// Download entry confirms.
  Future<VideoSelection?> _pickVideoChoice(PreparedVideo video, Rect anchor) {
    String size(int? bytes) => bytes == null || bytes <= 0 ? '' : '~${_formatSize(bytes)}';
    var quality = _preferredChoice(video.choices, BrowserSettings.instance.videoQuality);
    AudioChoice? audio;
    final subtitles = <SubtitleChoice>{};
    return _popup<VideoSelection>(anchor, width: 420, (context) {
      return StatefulBuilder(
        builder: (context, setState) {
          final t = tokens(context);
          final choice = video.choices[quality];
          final audios = video.audiosFor(choice);
          if (audio == null || !audios.contains(audio)) audio = audios.firstOrNull;
          Widget section(String label) => Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 2),
            child: Text(label, style: TextStyle(color: t.textMuted, fontSize: 12)),
          );
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _popupHeader(Symbols.video_frame_save_rounded, RetroStrings.downloadVideo),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
                child: Text(
                  video.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: t.textMuted),
                ),
              ),
              if (video.choices.length > 1) ...[
                section(RetroStrings.videoQuality),
                for (final (i, c) in video.choices.indexed)
                  ListTile(
                    autofocus: i == quality,
                    selected: i == quality,
                    dense: true,
                    leading: _mark(i == quality),
                    // Named only when it isn't the usual H.264.
                    title: Text(c.codec == null || c.codec == 'H.264' ? c.label : '${c.label} · ${c.codec}'),
                    trailing: size(c.estimatedBytes).isEmpty
                        ? null
                        : Text(size(c.estimatedBytes), style: TextStyle(color: t.textMuted, fontSize: 12)),
                    onTap: () => setState(() => quality = i),
                  ),
              ],
              if (audios.length > 1) ...[
                section(RetroStrings.videoAudio),
                for (final a in audios)
                  ListTile(
                    selected: a == audio,
                    dense: true,
                    leading: _mark(a == audio),
                    title: Text(a.label),
                    onTap: () => setState(() => audio = a),
                  ),
              ],
              if (video.subtitles.isNotEmpty) ...[
                section(RetroStrings.videoSubtitles),
                for (final s in video.subtitles)
                  ListTile(
                    selected: subtitles.contains(s),
                    dense: true,
                    leading: _mark(subtitles.contains(s)),
                    title: Text(s.label),
                    onTap: () => setState(() => subtitles.contains(s) ? subtitles.remove(s) : subtitles.add(s)),
                  ),
              ],
              const SizedBox(height: 4),
              ListTile(
                autofocus: video.choices.length < 2,
                leading: const BrowserIcon(Symbols.download_rounded, size: 20),
                title: Text(
                  video.choices.length > 1 || choice.label.isNotEmpty
                      ? '${RetroStrings.download} · ${choice.label}'
                      : '${RetroStrings.download} · ${RetroStrings.videoOriginal} · ${video.extension.toUpperCase()}',
                ),
                trailing: size(choice.estimatedBytes).isEmpty || video.choices.length > 1
                    ? null
                    : Text(size(choice.estimatedBytes), style: TextStyle(color: t.textMuted, fontSize: 12)),
                onTap: () => Navigator.pop(
                  context,
                  VideoSelection(
                    choice,
                    audio: audio,
                    subtitles: [
                      for (final s in video.subtitles)
                        if (subtitles.contains(s)) s,
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 8),
            ],
          );
        },
      );
    });
  }

  Future<void> _playYouTube(String id, String pageTitle) async {
    final found = await YouTubeService.instance.search(id, limit: 5).catchError((Object _) => <YouTubeVideo>[]);
    final video =
        found.where((v) => v.id == id).firstOrNull ??
        YouTubeVideo(
          id: id,
          title: pageTitle.replaceFirst(RegExp(r'\s*-\s*YouTube$'), ''),
          channelId: '',
          channelTitle: '',
          thumbnailUrl: 'https://i.ytimg.com/vi/$id/hqdefault.jpg',
          publishedAt: DateTime.now(),
          publishedKnown: false,
          viewCount: 0,
          isShort: false,
        );
    if (!mounted) return;
    await YouTubePlayerScreen.open(context, [video]);
  }

  Future<void> _moreMenu(Rect anchor) async {
    final url = _controller.active?.url;
    final internal = _controller.active?.isInternal ?? false;
    final picked = await _menu(anchor, [
      _menuItem('new', Symbols.add_rounded, RetroStrings.newTab),
      _menuItem(
        'private',
        Symbols.visibility_off_rounded,
        RetroStrings.newPrivateTab,
        enabled: _controller.privateTabsSupported,
      ),
      _menuItem('reopen', Symbols.history_rounded, RetroStrings.recentlyClosed, enabled: _controller.canReopen),
      _MenuEntry.divider,
      // Fork: reader view and the page's video in the app's player.
      _menuItem(
        'reader',
        Symbols.chrome_reader_mode_rounded,
        RetroStrings.readerView,
        enabled: url != null && !internal,
      ),
      _menuItem(
        'video',
        Symbols.smart_display_rounded,
        RetroStrings.playInAppPlayer,
        enabled: url != null && !internal,
      ),
      _menuItem(
        'videoDownload',
        Symbols.video_frame_save_rounded,
        RetroStrings.downloadVideo,
        enabled: url != null && !internal,
      ),
      // Fork: the page as a tile on the new tab page.
      _menuItem(
        'pin',
        Symbols.push_pin_rounded,
        _bookmarks.isPinned(url) ? RetroStrings.unpinFromNewTab : RetroStrings.pinToNewTab,
        enabled: url != null && !internal,
      ),
      _MenuEntry.divider,
      _menuItem('history', Symbols.history_rounded, RetroStrings.history),
      _menuItem('downloads', Symbols.download_rounded, RetroStrings.downloads),
      if (Platform.isAndroid && PlatformDetector.isTV()) ...[
        _menuItem(
          'pointer',
          _controller.pointerForActive ? Symbols.toggle_on_rounded : Symbols.toggle_off_rounded,
          RetroStrings.tvPointerHere,
        ),
        _menuItem('remote', Symbols.phone_android_rounded, RetroStrings.phoneRemote),
        _menuItem('shortcuts', Symbols.settings_remote_rounded, RetroStrings.remoteShortcuts),
      ],
      if (!Platform.isAndroid)
        _menuItem(
          'external',
          Symbols.open_in_new_rounded,
          RetroStrings.openInDefaultBrowser,
          enabled: url != null && !internal,
        ),
      _MenuEntry.divider,
      _menuItem('settings', Symbols.settings_rounded, RetroStrings.browserSettings),
    ]);
    switch (picked) {
      case 'new':
        _newTab();
      case 'private':
        _newTab(private: true);
      case 'reopen':
        await _closedMenu(anchor);
      case 'reader':
        if (url != null && mounted) await ReaderScreen.open(context, url);
      case 'video':
        if (url != null) await _playPageVideo(url);
      case 'videoDownload':
        if (url != null) await _downloadPageVideo(url, anchor);
      case 'pin':
        final tab = _controller.active;
        if (url != null && tab != null) {
          if (_bookmarks.isPinned(url)) {
            await _bookmarks.unpin(url);
          } else {
            await _bookmarks.pin(
              Bookmark(title: tab.title.isEmpty ? tab.host : tab.title, url: url, icon: tab.favicon),
            );
          }
        }
      case 'history':
        await _controller.openInternal(BrowserController.historyPage);
      case 'downloads':
        await _showDownloads(anchor);
      case 'remote':
        await _showPhoneRemote();
      case 'shortcuts':
        await _overlay(() => showRemoteShortcuts(context));
      case 'pointer':
        await _controller.togglePointerForSite();
      case 'external':
        final uri = Uri.tryParse(url ?? '');
        if (uri != null) await launchUrl(uri, mode: LaunchMode.externalApplication);
      case 'settings':
        await _openSettings();
    }
  }

  String _siteOf(BrowserTabState? tab) {
    final host = (tab?.host ?? '').toLowerCase().replaceFirst(RegExp(r'^www\.'), '');
    final labels = host.split('.');
    if (labels.length <= 2) return host;
    final keep = labels.last.length == 2 && labels[labels.length - 2].length <= 3 ? 3 : 2;
    return labels.length <= keep ? host : labels.sublist(labels.length - keep).join('.');
  }

  /// Fork: "Download video" for the page's videos, with a dot so it is
  /// noticed when it appears.
  Widget _buildPageVideoButton(MonoTokens t, BrowserTabState tab) {
    return Stack(
      clipBehavior: Clip.none,
      alignment: Alignment.center,
      children: [
        Builder(
          builder: (anchor) => _iconButton(Symbols.video_frame_save_rounded, RetroStrings.downloadVideo, () {
            final rect = _rectOf(anchor);
            final url = tab.url;
            if (rect != null && url != null) unawaited(_downloadPageVideo(url, rect));
          }),
        ),
        Positioned(
          right: 3,
          top: 3,
          child: IgnorePointer(
            child: Container(
              width: 7,
              height: 7,
              decoration: BoxDecoration(color: t.accent, shape: BoxShape.circle),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildShieldButton(MonoTokens t, BrowserTabState? tab) {
    final adblock = AdblockManager.instance;
    final site = _siteOf(tab);
    final active = adblock.enabled && (site.isEmpty || !adblock.isOffFor(site));
    final count = tab?.blockedCount ?? 0;
    return Stack(
      clipBehavior: Clip.none,
      alignment: Alignment.center,
      children: [
        Builder(
          builder: (anchor) => IconButton(
            icon: BrowserIcon(Symbols.shield_rounded, size: 20, opacity: active ? 1 : 0.35),
            tooltip: RetroStrings.adblock,
            onPressed: () {
              final rect = _rectOf(anchor);
              if (rect != null) unawaited(_showShield(rect));
            },
            visualDensity: VisualDensity.compact,
          ),
        ),
        if (active && count > 0)
          Positioned(
            right: 2,
            bottom: 4,
            child: IgnorePointer(
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                decoration: BoxDecoration(color: t.accent, borderRadius: BorderRadius.circular(8)),
                child: Text(
                  count > 999 ? '999+' : '$count',
                  style: TextStyle(
                    fontSize: 9,
                    fontWeight: FontWeight.w700,
                    // Readable on light and dark accents of every theme.
                    color: t.accent.computeLuminance() > 0.5 ? Colors.black : Colors.white,
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  /// The open popup's context, to close it when the user clicks the page.
  BuildContext? _popupContext;

  /// A small panel under [anchor] (a toolbar button, global coordinates),
  /// like a browser's extension popup. It lies over the live page: the page
  /// gets a hole under it ([_Cutout]), so the panel takes the clicks.
  Future<T?> _popup<T>(Rect anchor, WidgetBuilder builder, {double width = 340, bool alignLeft = false}) async {
    if (_popupContext != null) Navigator.pop(_popupContext!);
    final result = await showGeneralDialog<T>(
      context: context,
      barrierDismissible: true,
      barrierLabel: RetroStrings.close,
      barrierColor: Colors.transparent,
      transitionDuration: const Duration(milliseconds: 120),
      pageBuilder: (context, _, _) {
        _popupContext = context;
        final screen = MediaQuery.sizeOf(context);
        final t = tokens(context);
        final left = (alignLeft ? anchor.left : anchor.right - width).clamp(
          8.0,
          math.max<double>(8.0, screen.width - width - 8),
        );
        // Fork: little room below (a right click near the bottom): open
        // upwards instead.
        final up = screen.height - anchor.bottom < 320 && anchor.top > screen.height - anchor.bottom;
        return _PopupFocus(
          child: Stack(
            children: [
              Positioned(
                left: left,
                top: up ? null : anchor.bottom + 4,
                bottom: up ? screen.height - anchor.top + 4 : null,
                width: width,
                child: _Cutout(
                  radius: t.radiusMd,
                  child: _NeonPanel(
                    child: ConstrainedBox(
                      constraints: BoxConstraints(maxHeight: up ? anchor.top - 24 : screen.height - anchor.bottom - 24),
                      child: SingleChildScrollView(child: builder(context)),
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
      },
      transitionBuilder: (context, animation, _, child) => FadeTransition(opacity: animation, child: child),
    );
    _popupContext = null;
    _overlayClosed = DateTime.now();
    return result;
  }

  Widget _popupHeader(IconData icon, String title) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
    child: Row(
      children: [
        BrowserIcon(icon, size: 20),
        const SizedBox(width: 10),
        Expanded(
          child: Text(title, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
        ),
      ],
    ),
  );

  Widget _popupLink(BuildContext context, String label, String page) => Align(
    alignment: Alignment.centerRight,
    child: Padding(
      padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
      child: TextButton(
        onPressed: () {
          Navigator.pop(context);
          unawaited(_controller.openInternal(page));
        },
        child: Text(label),
      ),
    ),
  );

  Future<void> _showShield(Rect anchor) async {
    final adblock = AdblockManager.instance;
    await _popup<void>(
      anchor,
      (context) => ListenableBuilder(
        listenable: Listenable.merge([adblock, _controller]),
        builder: (context, _) {
          final t = tokens(context);
          final tab = _controller.active;
          final site = _siteOf(tab);
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _popupHeader(Symbols.shield_rounded, RetroStrings.adblock),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                child: Text(
                  adblock.enabled
                      ? RetroStrings.adblockCount(tab?.blockedCount ?? 0)
                      : RetroStrings.adblockOffEverywhere,
                  style: TextStyle(color: t.textMuted),
                ),
              ),
              if (adblock.enabled && site.isNotEmpty && !(tab?.isInternal ?? false))
                SwitchListTile(
                  dense: true,
                  title: Text(RetroStrings.adblockOnSite(site)),
                  value: !adblock.isOffFor(site),
                  onChanged: (v) async {
                    await adblock.setOffForSite(site, !v);
                    await _controller.reload();
                  },
                ),
              _popupLink(context, RetroStrings.filterLists, BrowserController.filtersPage),
            ],
          );
        },
      ),
    );
  }

  /// Fork: the extensions: Dark Reader (built in) and the installed ones. A
  /// click opens the extension's window, the cog its settings.
  Future<void> _showExtensions(Rect anchor) async {
    final extensions = BrowserExtensions.instance;
    if (BrowserExtensions.supported) unawaited(extensions.refresh());
    // In a private tab: the extensions running there.
    final private = _controller.active?.isPrivate ?? false;
    final picked = await _popup<String>(
      anchor,
      (context) => ListenableBuilder(
        listenable: Listenable.merge([_settings, extensions]),
        builder: (context, _) {
          final t = tokens(context);
          final shown = !private
              ? extensions.shown
              : _controller.privateWithExtensions
              ? extensions.shown.where((e) => e.inPrivate).toList()
              : const <BrowserExtension>[];
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _popupHeader(Symbols.extension_rounded, RetroStrings.extensions),
              ListTile(
                dense: true,
                leading: BrowserIcon(Symbols.dark_mode_rounded, size: 18, opacity: _settings.darkMode ? 1 : 0.45),
                title: const Text('Dark Reader'),
                subtitle: Text(_settings.darkMode ? RetroStrings.on : RetroStrings.off),
                onTap: () => Navigator.pop(context, 'dark'),
              ),
              // Switched-off extensions and the engine's built-in ones
              // (nothing to open) stay out. Drag to change the order.
              ReorderableListView(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                buildDefaultDragHandles: false,
                onReorderItem: (from, to) => unawaited(extensions.move(from, to)),
                proxyDecorator: (child, _, _) => Material(color: Colors.transparent, child: child),
                children: [
                  for (final (i, e) in shown.indexed)
                    ReorderableDragStartListener(
                      key: ValueKey(e.id),
                      index: i,
                      enabled: !private,
                      child: ListTile(
                        dense: true,
                        leading: _extensionIcon(e),
                        title: Text(e.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                        onTap: () =>
                            Navigator.pop(context, e.popupUrl != null ? 'popup:${e.popupUrl}' : 'open:${e.openUrl}'),
                        trailing: e.popupUrl != null && e.optionsUrl != null
                            ? IconButton(
                                tooltip: RetroStrings.extensionSettings,
                                icon: const BrowserIcon(Symbols.settings_rounded, size: 16),
                                visualDensity: VisualDensity.compact,
                                onPressed: () => Navigator.pop(context, 'open:${e.optionsUrl}'),
                              )
                            : null,
                      ),
                    ),
                ],
              ),
              if (BrowserExtensions.supported && shown.isEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                  child: Text(
                    extensions.shown.isEmpty ? RetroStrings.noExtensions : RetroStrings.noExtensionsInPrivate,
                    style: TextStyle(color: t.textMuted, fontSize: 12),
                  ),
                ),
              _popupLink(context, RetroStrings.browserSettings, BrowserController.settingsPage),
            ],
          );
        },
      ),
    );
    if (!mounted || picked == null) return;
    if (picked == 'dark') {
      await _showDark(anchor);
    } else if (picked.startsWith('popup:')) {
      await _showExtensionPopup(anchor, picked.substring(6), private: private);
    } else if (picked.startsWith('open:')) {
      await _controller.newTab(url: picked.substring(5), private: private);
    }
  }

  /// Fork: the extension's icon, or the default one when it has none.
  Widget _extensionIcon(BrowserExtension e) {
    final path = e.iconPath;
    const fallback = BrowserIcon(Symbols.extension_rounded, size: 18);
    if (path == null) return fallback;
    return Image.file(
      File(path),
      width: 20,
      height: 20,
      filterQuality: FilterQuality.medium,
      errorBuilder: (_, _, _) => fallback,
    );
  }

  /// Fork: the extension's window (as Chrome shows it from the toolbar),
  /// under the extensions button. A click outside or the extension itself
  /// closes it.
  Future<void> _showExtensionPopup(Rect anchor, String url, {bool private = false}) async {
    final sub = _controller.extensionPopupClosed.listen((_) {
      final popup = _popupContext;
      if (popup != null && popup.mounted) Navigator.pop(popup);
    });
    if (_popupContext != null) Navigator.pop(_popupContext!);
    try {
      await showGeneralDialog<void>(
        context: context,
        barrierDismissible: true,
        barrierLabel: RetroStrings.close,
        barrierColor: Colors.transparent,
        transitionDuration: Duration.zero,
        pageBuilder: (context, _, _) {
          _popupContext = context;
          return _ExtensionPopup(url: url, anchor: anchor, private: private);
        },
      );
    } finally {
      _popupContext = null;
      _overlayClosed = DateTime.now();
      await sub.cancel();
    }
  }

  Future<void> _showDark(Rect anchor) async {
    await _popup<void>(
      anchor,
      (context) => ListenableBuilder(
        listenable: Listenable.merge([_settings, _controller]),
        builder: (context, _) {
          final site = _siteOf(_controller.active);
          final internal = _controller.active?.isInternal ?? false;
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _popupHeader(Symbols.dark_mode_rounded, 'Dark Reader'),
              SwitchListTile(
                dense: true,
                title: Text(RetroStrings.darkMode),
                value: _settings.darkMode,
                onChanged: (v) => unawaited(_controller.setDarkMode(enabled: v)),
              ),
              if (_settings.darkMode && site.isNotEmpty && !internal)
                SwitchListTile(
                  dense: true,
                  title: Text(RetroStrings.darkOnSite(site)),
                  value: !_settings.isDarkExcluded(site),
                  onChanged: (v) => unawaited(_controller.setDarkExcluded(site, !v)),
                ),
              if (_settings.darkMode) ...[
                BrowserSliderTile(
                  label: RetroStrings.darkBrightness,
                  value: _settings.darkBrightness,
                  onChanged: (v) => unawaited(_controller.setDarkMode(brightness: v)),
                ),
                BrowserSliderTile(
                  label: RetroStrings.darkContrast,
                  value: _settings.darkContrast,
                  onChanged: (v) => unawaited(_controller.setDarkMode(contrast: v)),
                ),
              ],
              _popupLink(context, RetroStrings.browserSettings, BrowserController.settingsPage),
            ],
          );
        },
      ),
    );
  }

  Widget _buildDownloadsButton(MonoTokens t) {
    final active = _controller.downloads.where((d) => d.active).toList();
    final total = active.fold<int>(0, (sum, d) => sum + d.total);
    final received = active.fold<int>(0, (sum, d) => sum + d.received);
    return Stack(
      alignment: Alignment.center,
      children: [
        Builder(
          builder: (anchor) => _iconButton(Symbols.download_rounded, RetroStrings.downloads, () {
            final rect = _rectOf(anchor);
            if (rect != null) unawaited(_showDownloads(rect));
          }),
        ),
        if (active.isNotEmpty)
          IgnorePointer(
            child: SizedBox(
              width: 30,
              height: 30,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                value: total > 0 ? (received / total).clamp(0.0, 1.0) : null,
                color: t.accent,
              ),
            ),
          ),
      ],
    );
  }

  Future<void> _showDownloads(Rect anchor) async {
    await _popup<void>(
      anchor,
      width: 460,
      (context) => ListenableBuilder(
        listenable: _controller,
        builder: (context, _) {
          final t = tokens(context);
          final items = _controller.downloads;
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _popupHeader(Symbols.download_rounded, RetroStrings.downloads),
              if (items.isEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                  child: Text(RetroStrings.noDownloads, style: TextStyle(color: t.textMuted)),
                )
              else
                for (final d in items) _DownloadRow(download: d),
              if (items.any((d) => !d.active))
                Align(
                  alignment: Alignment.centerRight,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
                    child: TextButton(
                      onPressed: _controller.clearFinishedDownloads,
                      child: Text(RetroStrings.clearList),
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }

  // ---- Build ----

  @override
  Widget build(BuildContext context) {
    // A minimized player above the browser sits in its own bar below the
    // pages, so the browser stays shown (and usable) beside it.
    final route = ModalRoute.of(context);
    final current = route == null || MinimizableRoute.isCurrentOrUnderMinimized(route);
    if (current != _routeCurrent) {
      _routeCurrent = current;
      WidgetsBinding.instance.addPostFrameCallback((_) => _syncVisibility());
    }
    final tab = _controller.active;
    final fullscreen = tab?.fullscreen ?? false;
    final t = tokens(context);
    final chrome = BoxDecoration(color: Theme.of(context).pageColor);
    // A clear mark on the focused button, for the TV remote and the keyboard.
    final focusRing = ButtonStyle(
      side: WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.focused) ? BorderSide(color: t.accent, width: 2.5) : null,
      ),
      backgroundColor: WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.focused) ? t.accent.withValues(alpha: 0.3) : null,
      ),
    );
    final theme = Theme.of(context);
    final browserTheme = theme.copyWith(
      iconButtonTheme: IconButtonThemeData(style: focusRing.merge(theme.iconButtonTheme.style)),
      textButtonTheme: TextButtonThemeData(style: focusRing.merge(theme.textButtonTheme.style)),
      outlinedButtonTheme: OutlinedButtonThemeData(style: focusRing.merge(theme.outlinedButtonTheme.style)),
      filledButtonTheme: FilledButtonThemeData(style: focusRing.merge(theme.filledButtonTheme.style)),
    );

    // Android's Back key: leaves a page's video fullscreen, then goes back in
    // the tab, and only then closes the browser.
    // Fork: the same on Windows for the mouse's back button (and other
    // app-wide Back), like in a browser. The Home button still leaves
    // straight away.
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        if (_overlays > 0 || _overlayJustClosed) return;
        final popup = _popupContext;
        if (popup != null && popup.mounted) {
          Navigator.pop(popup);
          return;
        }
        if (await _controller.exitPageFullscreen()) return;
        if (_controller.active?.canGoBack ?? false) {
          await _controller.back();
          return;
        }
        if (context.mounted) Navigator.of(context).pop();
      },
      child: Listener(
        // Fork: the mouse's forward button goes forward in the tab.
        behavior: HitTestBehavior.translucent,
        onPointerDown: (event) {
          if ((event.buttons & kForwardMouseButton) != 0) unawaited(_controller.forward());
        },
        child: Theme(
          data: browserTheme,
          child: Scaffold(
            // Transparent: the native page shows through the page area.
            backgroundColor: Colors.transparent,
            body: CallbackShortcuts(
              bindings: {
                const SingleActivator(LogicalKeyboardKey.keyT, control: true): _newTab,
                const SingleActivator(LogicalKeyboardKey.keyT, control: true, shift: true): () =>
                    unawaited(_controller.reopenClosed()),
                const SingleActivator(LogicalKeyboardKey.keyN, control: true, shift: true): () =>
                    _newTab(private: true),
                const SingleActivator(LogicalKeyboardKey.keyW, control: true): _closeActive,
                const SingleActivator(LogicalKeyboardKey.keyL, control: true): _addressFocus.requestFocus,
                const SingleActivator(LogicalKeyboardKey.tab, control: true): () =>
                    unawaited(_controller.selectRelative(1)),
                const SingleActivator(LogicalKeyboardKey.tab, control: true, shift: true): () =>
                    unawaited(_controller.selectRelative(-1)),
                const SingleActivator(LogicalKeyboardKey.arrowLeft, alt: true): () => unawaited(_controller.back()),
                const SingleActivator(LogicalKeyboardKey.arrowRight, alt: true): () => unawaited(_controller.forward()),
                const SingleActivator(LogicalKeyboardKey.f5): () => unawaited(_controller.reload()),
              },
              child: Focus(
                focusNode: _keys,
                autofocus: true,
                // Remote or keyboard arrows while nothing in the browser has the
                // focus (e.g. after the page let go of it): start at the toolbar.
                onKeyEvent: (node, event) {
                  if (event is! KeyDownEvent || !_keys.hasPrimaryFocus) return KeyEventResult.ignored;
                  final key = event.logicalKey;
                  if (key != LogicalKeyboardKey.arrowUp &&
                      key != LogicalKeyboardKey.arrowDown &&
                      key != LogicalKeyboardKey.arrowLeft &&
                      key != LogicalKeyboardKey.arrowRight) {
                    return KeyEventResult.ignored;
                  }
                  final first = _toolbarFocus.traversalDescendants.where((n) => n.canRequestFocus).firstOrNull;
                  if (first == null) return KeyEventResult.ignored;
                  first.requestFocus();
                  return KeyEventResult.handled;
                },
                child: Column(
                  children: [
                    if (!fullscreen)
                      DecoratedBox(
                        decoration: chrome,
                        child: Column(
                          children: [
                            _buildTabStrip(context, t),
                            _buildToolbar(context, t, tab),
                            if (_settings.bookmarksBar && _bookmarks.items.isNotEmpty) _buildBookmarksBar(context, t),
                            SizedBox(
                              height: 2,
                              child: (tab?.loading ?? false)
                                  ? LinearProgressIndicator(
                                      minHeight: 2,
                                      backgroundColor: Colors.transparent,
                                      color: t.accent,
                                    )
                                  : null,
                            ),
                            if (_notice case final notice?) _buildNotice(context, t, notice),
                          ],
                        ),
                      ),
                    Expanded(child: _buildPage(context, tab)),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildPage(BuildContext context, BrowserTabState? tab) {
    if (tab == null || tab.url == null) {
      return DecoratedBox(
        decoration: pageDecoration(Theme.of(context)),
        child: _NewTabPage(onOpen: (url) => unawaited(_submit(url)), isPrivate: tab?.isPrivate ?? false),
      );
    }
    if (tab.isInternal) {
      return DecoratedBox(
        decoration: pageDecoration(Theme.of(context)),
        child: switch (tab.url) {
          BrowserController.filtersPage => const AdblockListsScreen(),
          BrowserController.historyPage => const BrowserHistoryPage(),
          _ => const BrowserSettingsScreen(),
        },
      );
    }
    if (tab.blockedPage case final blocked?) {
      final t = tokens(context);
      return DecoratedBox(
        decoration: pageDecoration(Theme.of(context)),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: Padding(
              padding: const EdgeInsets.all(32),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const BrowserIcon(Symbols.shield_rounded, size: 64),
                  const SizedBox(height: 20),
                  Text(RetroStrings.pageBlockedTitle, style: Theme.of(context).textTheme.titleLarge),
                  const SizedBox(height: 12),
                  Text(
                    RetroStrings.pageBlockedText(Uri.tryParse(blocked)?.host ?? blocked),
                    textAlign: TextAlign.center,
                    style: TextStyle(color: t.textMuted),
                  ),
                  const SizedBox(height: 6),
                  SelectableText(
                    blocked,
                    textAlign: TextAlign.center,
                    style: TextStyle(color: t.textMuted, fontSize: 12),
                  ),
                  const SizedBox(height: 24),
                  Wrap(
                    spacing: 12,
                    children: [
                      FilledButton(
                        onPressed: () => unawaited(_controller.leaveBlocked(tab)),
                        child: Text(RetroStrings.goBack),
                      ),
                      OutlinedButton(
                        onPressed: () => unawaited(_controller.proceedBlocked(tab)),
                        child: Text(RetroStrings.proceedOnce),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }
    if (tab.crashed) {
      return DecoratedBox(
        decoration: pageDecoration(Theme.of(context)),
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(RetroStrings.tabCrashed),
              const SizedBox(height: 12),
              FilledButton(onPressed: () => unawaited(_controller.reload()), child: Text(RetroStrings.reload)),
            ],
          ),
        ),
      );
    }
    // While Flutter content covers the page, the page is hidden.
    // (Android keeps its platform view in place, so it isn't rebuilt.)
    if (_overlays > 0 && !Platform.isAndroid) {
      return DecoratedBox(decoration: pageDecoration(Theme.of(context)), child: const _PageSlot());
    }
    return const _PageSlot();
  }

  Widget _iconButton(IconData icon, String tooltip, VoidCallback? onPressed, {double size = 20}) {
    return IconButton(
      icon: BrowserIcon(icon, size: size, opacity: onPressed == null ? 0.35 : 1),
      tooltip: tooltip,
      onPressed: onPressed,
      visualDensity: VisualDensity.compact,
    );
  }

  Widget _buildTabStrip(BuildContext context, MonoTokens t) {
    final tabs = _controller.tabs;
    final activeId = _controller.active?.id;
    return SizedBox(
      height: 44,
      child: Row(
        children: [
          const SizedBox(width: 4),
          Tooltip(
            message: RetroStrings.leaveBrowser,
            child: TextButton.icon(
              // Straight out of the browser; Back (maybePop) goes back in the tab first.
              onPressed: () => Navigator.of(context).pop(),
              icon: const BrowserIcon(Symbols.home_rounded, size: 20),
              label: Text(RetroStrings.home, style: TextStyle(color: t.text)),
              style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
            ),
          ),
          const SizedBox(width: 4),
          Expanded(
            child: LayoutBuilder(
              builder: (context, constraints) {
                // Fork: tabs can be dragged to a new place with the left
                // mouse button held (a plain click still selects).
                final width = ((constraints.maxWidth - 44) / tabs.length).clamp(96.0, 220.0);
                return Row(
                  children: [
                    Flexible(
                      child: ReorderableListView.builder(
                        scrollDirection: Axis.horizontal,
                        shrinkWrap: true,
                        buildDefaultDragHandles: false,
                        itemCount: tabs.length,
                        onReorderItem: _controller.moveTab,
                        proxyDecorator: (child, _, _) => Material(color: Colors.transparent, child: child),
                        itemBuilder: (context, i) {
                          final tab = tabs[i];
                          return ReorderableDragStartListener(
                            key: ValueKey(tab.id),
                            index: i,
                            child: _TabChip(
                              tab: tab,
                              width: width,
                              active: tab.id == activeId,
                              onTap: () => unawaited(_controller.select(tab.id)),
                              onClose: () => unawaited(_controller.close(tab.id)),
                              onMute: () => unawaited(_controller.setMuted(tab.id, !tab.muted)),
                              onMenu: (position) => unawaited(_tabMenu(tab, position)),
                            ),
                          );
                        },
                      ),
                    ),
                    _iconButton(Symbols.add_rounded, RetroStrings.newTab, _newTab),
                  ],
                );
              },
            ),
          ),
          const SizedBox(width: 4),
        ],
      ),
    );
  }

  Widget _buildToolbar(BuildContext context, MonoTokens t, BrowserTabState? tab) {
    final internal = tab?.isInternal ?? false;
    final hasPage = tab?.url != null && !internal;
    final loading = tab?.loading ?? false;
    final bookmarked = _bookmarks.contains(tab?.url);
    final secure = tab?.isSecure ?? true;
    final addressDecoration = InputDecoration(
      isDense: true,
      hintText: RetroStrings.addressHint(_settings.searchLabel),
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      filled: true,
      fillColor: t.surface,
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(18), borderSide: BorderSide.none),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(18),
        borderSide: BorderSide(color: t.accent.withValues(alpha: 0.6)),
      ),
      prefixIcon: internal
          ? const Padding(
              padding: EdgeInsets.symmetric(horizontal: 10),
              child: BrowserIcon(Symbols.settings_rounded, size: 16),
            )
          : hasPage
          ? Tooltip(
              message: secure ? RetroStrings.secureConnection : RetroStrings.insecureConnection,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 10),
                child: secure
                    ? const BrowserIcon(Symbols.lock_rounded, size: 16)
                    : AppIcon(Symbols.lock_open_rounded, size: 16, color: Theme.of(context).colorScheme.error),
              ),
            )
          : const Padding(
              padding: EdgeInsets.symmetric(horizontal: 10),
              child: BrowserIcon(Symbols.search_rounded, size: 16),
            ),
      prefixIconConstraints: const BoxConstraints(minWidth: 36),
      suffixIcon: hasPage
          ? IconButton(
              icon: BrowserIcon(
                bookmarked ? Symbols.bookmark_rounded : Symbols.bookmark_add_rounded,
                size: 18,
                fill: bookmarked ? 1 : null,
              ),
              tooltip: bookmarked ? RetroStrings.removeBookmark : RetroStrings.addBookmark,
              onPressed: () => unawaited(_toggleBookmark()),
              visualDensity: VisualDensity.compact,
            )
          : null,
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 6, 8, 6),
      child: Focus(
        focusNode: _toolbarFocus,
        // Down from the toolbar: into the page (Android TV).
        onKeyEvent: (node, event) {
          if (!Platform.isAndroid || event is! KeyDownEvent || event.logicalKey != LogicalKeyboardKey.arrowDown) {
            return KeyEventResult.ignored;
          }
          if (_suggestions.isNotEmpty) return KeyEventResult.ignored;
          return _focusBelowToolbar() ? KeyEventResult.handled : KeyEventResult.ignored;
        },
        child: Row(
          children: [
            _iconButton(
              Symbols.arrow_back_rounded,
              RetroStrings.goBack,
              (tab?.canGoBack ?? false) ? () => unawaited(_controller.back()) : null,
            ),
            _iconButton(
              Symbols.arrow_forward_rounded,
              RetroStrings.forward,
              (tab?.canGoForward ?? false) ? () => unawaited(_controller.forward()) : null,
            ),
            loading
                ? _iconButton(Symbols.close_rounded, RetroStrings.stopLoading, () => unawaited(_controller.stop()))
                : _iconButton(
                    Symbols.refresh_rounded,
                    RetroStrings.reload,
                    hasPage ? () => unawaited(_controller.reload()) : null,
                  ),
            const SizedBox(width: 6),
            Expanded(
              child: CompositedTransformTarget(
                link: _addressLink,
                child: OverlayPortal(
                  controller: _suggestPortal,
                  overlayChildBuilder: _buildSuggestions,
                  child: Focus(
                    canRequestFocus: false,
                    skipTraversal: true,
                    onKeyEvent: _onAddressKey,
                    child: SizedBox(
                      height: 36,
                      child: PlatformDetector.isTV()
                          // TV: the remote's arrows leave the field, OK opens the keyboard.
                          ? FocusableTextField(
                              controller: _address,
                              focusNode: _addressFocus,
                              keyboardType: TextInputType.url,
                              textInputAction: TextInputAction.go,
                              autocorrect: false,
                              style: const TextStyle(fontSize: 14),
                              decoration: addressDecoration,
                              onSubmitted: (v) => unawaited(_submit(v)),
                              onNavigateUp: () => _addressFocus.focusInDirection(TraversalDirection.up),
                              onNavigateDown: () {
                                if (!_focusBelowToolbar()) _addressFocus.focusInDirection(TraversalDirection.down);
                              },
                              onNavigateLeft: () => _addressFocus.focusInDirection(TraversalDirection.left),
                              onNavigateRight: () => _addressFocus.focusInDirection(TraversalDirection.right),
                            )
                          : TextField(
                              controller: _address,
                              focusNode: _addressFocus,
                              onSubmitted: (v) => unawaited(
                                _submit(
                                  _highlighted >= 0 && _highlighted < _suggestions.length
                                      ? _suggestions[_highlighted].url
                                      : v,
                                ),
                              ),
                              onTap: _onAddressTap,
                              // The menu's own buttons sit in a cutout, so it lies over the
                              // live page and takes the clicks.
                              contextMenuBuilder: (context, editable) => DesktopTextSelectionToolbar(
                                anchor: editable.contextMenuAnchors.primaryAnchor,
                                children: [
                                  _Cutout(
                                    // The toolbar's own frame: 8 above and below, rounded.
                                    margin: const EdgeInsets.symmetric(vertical: 8),
                                    radius: 7,
                                    // As wide as the menu: the whole row reacts.
                                    child: SizedBox(
                                      width: double.infinity,
                                      child: Column(
                                        mainAxisSize: MainAxisSize.min,
                                        crossAxisAlignment: CrossAxisAlignment.stretch,
                                        children: AdaptiveTextSelectionToolbar.getAdaptiveButtons(
                                          context,
                                          _addressMenuItems(editable),
                                        ).toList(),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              onTapOutside: (_) => _addressFocus.unfocus(),
                              keyboardType: TextInputType.url,
                              textInputAction: TextInputAction.go,
                              autocorrect: false,
                              style: const TextStyle(fontSize: 14),
                              decoration: addressDecoration,
                            ),
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 4),
            if (Platform.isAndroid && PlatformDetector.isTV())
              _iconButton(Symbols.phone_android_rounded, RetroStrings.phoneRemote, () => unawaited(_showPhoneRemote())),
            // Fork: appears as soon as the page has loaded a video.
            if (tab != null &&
                tab.pageMedia.isNotEmpty &&
                !tab.isInternal &&
                PageExtract.youTubeVideoId(tab.url ?? '') == null)
              _buildPageVideoButton(t, tab),
            _buildDownloadsButton(t),
            _buildShieldButton(t, tab),
            // Fork: extensions (with Dark Reader among them) in place of the
            // dark mode button.
            Builder(
              builder: (anchor) => _iconButton(Symbols.extension_rounded, RetroStrings.extensions, () {
                final rect = _rectOf(anchor);
                if (rect != null) unawaited(_showExtensions(rect));
              }),
            ),
            Builder(
              builder: (anchor) => _iconButton(Symbols.bookmarks_rounded, RetroStrings.bookmarks, () {
                final rect = _rectOf(anchor);
                if (rect != null) unawaited(_showBookmarks(rect));
              }),
            ),
            Builder(
              builder: (anchor) => _iconButton(Symbols.more_vert_rounded, RetroStrings.moreActions, () {
                final rect = _rectOf(anchor);
                if (rect != null) unawaited(_moreMenu(rect));
              }),
            ),
          ],
        ),
      ),
    );
  }

  /// Fork: the bookmarks as a row under the address bar. A click opens the
  /// page here, a middle click or the menu in a new tab.
  Widget _buildBookmarksBar(BuildContext context, MonoTokens t) {
    final items = _bookmarks.items;
    return SizedBox(
      height: 32,
      // Fork: drag a bookmark (left mouse held) to reorder.
      child: ReorderableListView.builder(
        scrollDirection: Axis.horizontal,
        buildDefaultDragHandles: false,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        itemCount: items.length,
        onReorderItem: (from, to) => unawaited(_bookmarks.move(from, to)),
        proxyDecorator: (child, _, _) => Material(color: Colors.transparent, child: child),
        itemBuilder: (context, i) {
          final b = items[i];
          return ReorderableDragStartListener(
            key: ValueKey(b.url),
            index: i,
            child: Listener(
              onPointerDown: (e) {
                if (e.buttons == kMiddleMouseButton) unawaited(_controller.newTab(url: b.url, background: true));
              },
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 3),
                child: Tooltip(
                  message: b.url,
                  waitDuration: const Duration(milliseconds: 600),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(t.radiusSm),
                    onTap: () => unawaited(_submit(b.url)),
                    onSecondaryTapDown: (d) => unawaited(_bookmarkBarMenu(b, d.globalPosition)),
                    onLongPress: () {
                      final box = context.findRenderObject() as RenderBox?;
                      if (box != null) {
                        unawaited(_bookmarkBarMenu(b, box.localToGlobal(box.size.bottomLeft(Offset.zero))));
                      }
                    },
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          _bookmarkIcon(b, 14),
                          const SizedBox(width: 6),
                          ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 180),
                            child: Text(
                              b.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 12.5, color: t.text),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  /// Fork: the right-click menu of the page, with the usual browser items
  /// for links, images, videos, selected text, text fields and the page.
  /// Items of the engine (copy, paste, save as, print...) run there.
  Future<void> _pageContextMenu(ContextMenuPrompt p) async {
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final at = Offset(p.x / dpr, p.y / dpr);
    final has = p.commands.containsKey;
    final selection = p.selection.trim();
    final short = selection.length > 30 ? '${selection.substring(0, 30)}…' : selection;
    final selectionUrl = selection.isNotEmpty && !selection.contains(' ') ? _controller.resolveInput(selection) : null;
    final isAddress = selectionUrl != null && selectionUrl != _settings.searchUrl(selection);
    final tab = _controller.active;
    final pageUrl = p.page.isNotEmpty ? p.page : tab?.url;
    final groups = <List<_MenuEntry>>[
      if (p.link.isNotEmpty)
        [
          _menuItem('linkNew', Symbols.open_in_new_rounded, RetroStrings.openLinkInNewTab),
          _menuItem('linkBackground', Symbols.tab_rounded, RetroStrings.openLinkInBackground),
          if (_controller.privateTabsSupported)
            _menuItem('linkPrivate', Symbols.visibility_off_rounded, RetroStrings.openLinkInPrivateTab),
        ],
      if (p.link.isNotEmpty)
        [
          _menuItem('linkCopy', Symbols.link_rounded, RetroStrings.copyLinkAddress),
          if (isWebUrl(p.link))
            _menuItem('linkCopyClean', Symbols.cleaning_services_rounded, RetroStrings.copyCleanLink),
          if (p.linkText.trim().isNotEmpty && p.kind != 1)
            _menuItem('linkCopyText', Symbols.content_copy_rounded, RetroStrings.copyLinkText),
          _menuItem('linkBookmark', Symbols.bookmark_add_rounded, RetroStrings.bookmarkLink),
          if (has('saveLinkAs')) _menuItem('cmd:saveLinkAs', Symbols.download_rounded, RetroStrings.saveLinkAs),
        ],
      if (p.kind == 1 && p.source.isNotEmpty)
        [
          _menuItem('imageNew', Symbols.image_rounded, RetroStrings.openImageInNewTab),
          if (has('saveImageAs')) _menuItem('cmd:saveImageAs', Symbols.download_rounded, RetroStrings.saveImageAs),
          if (has('copyImage')) _menuItem('cmd:copyImage', Symbols.content_copy_rounded, RetroStrings.copyImage),
          _menuItem('sourceCopy', Symbols.link_rounded, RetroStrings.copyImageAddress),
        ],
      if ((p.kind == 3 || p.kind == 4) && p.source.isNotEmpty)
        [
          _menuItem('sourceNew', Symbols.open_in_new_rounded, RetroStrings.openVideoInNewTab),
          if (has('saveMediaAs')) _menuItem('cmd:saveMediaAs', Symbols.download_rounded, RetroStrings.saveVideoAs),
          _menuItem('sourceCopy', Symbols.link_rounded, RetroStrings.copyVideoAddress),
          if (pageUrl != null) _menuItem('video', Symbols.smart_display_rounded, RetroStrings.playInAppPlayer),
        ],
      if (p.editable)
        [
          if (has('undo')) _menuItem('cmd:undo', Symbols.undo_rounded, RetroStrings.undoText),
          if (has('redo')) _menuItem('cmd:redo', Symbols.redo_rounded, RetroStrings.redoText),
        ],
      if (p.editable)
        [
          if (has('cut')) _menuItem('cmd:cut', Symbols.content_cut_rounded, RetroStrings.cutText),
          if (has('copy')) _menuItem('cmd:copy', Symbols.content_copy_rounded, RetroStrings.copyText),
          if (has('paste')) _menuItem('cmd:paste', Symbols.content_paste_rounded, RetroStrings.pasteText),
          if (has('pasteAndMatchStyle'))
            _menuItem('cmd:pasteAndMatchStyle', Symbols.content_paste_rounded, RetroStrings.pastePlain),
          if (has('selectAll')) _menuItem('cmd:selectAll', Symbols.select_all_rounded, RetroStrings.selectAllText),
          if (has('emoji')) _menuItem('cmd:emoji', Symbols.mood_rounded, RetroStrings.emojiText),
        ]
      else if (selection.isNotEmpty)
        [
          if (has('copy')) _menuItem('cmd:copy', Symbols.content_copy_rounded, RetroStrings.copyText),
          if (isAddress)
            _menuItem('selectionGo', Symbols.open_in_new_rounded, RetroStrings.openAsAddress)
          else
            _menuItem(
              'selectionSearch',
              Symbols.search_rounded,
              RetroStrings.searchForText(_settings.searchLabel, short),
            ),
        ],
      if (p.link.isEmpty && selection.isEmpty && !p.editable && p.kind == 0) ...[
        [
          _menuItem('back', Symbols.arrow_back_rounded, RetroStrings.goBack, enabled: tab?.canGoBack ?? false),
          _menuItem(
            'forward',
            Symbols.arrow_forward_rounded,
            RetroStrings.forward,
            enabled: tab?.canGoForward ?? false,
          ),
          _menuItem('reload', Symbols.refresh_rounded, RetroStrings.reload),
        ],
        [
          _menuItem(
            'bookmarkPage',
            Symbols.bookmark_add_rounded,
            _bookmarks.contains(pageUrl) ? RetroStrings.removeBookmark : RetroStrings.bookmarkPage,
          ),
          _menuItem(
            'pin',
            Symbols.push_pin_rounded,
            _bookmarks.isPinned(pageUrl) ? RetroStrings.unpinFromNewTab : RetroStrings.pinToNewTab,
          ),
          _menuItem('pageCopy', Symbols.link_rounded, RetroStrings.copyPageAddress),
          _menuItem('pageCopyClean', Symbols.cleaning_services_rounded, RetroStrings.copyCleanLink),
        ],
        [
          if (has('saveAs')) _menuItem('cmd:saveAs', Symbols.save_rounded, RetroStrings.savePageAs),
          if (has('print')) _menuItem('cmd:print', Symbols.print_rounded, RetroStrings.printPage),
          _menuItem('reader', Symbols.chrome_reader_mode_rounded, RetroStrings.readerView),
          if (has('selectAll')) _menuItem('cmd:selectAll', Symbols.select_all_rounded, RetroStrings.selectAllText),
        ],
      ],
    ];
    final items = <_MenuEntry>[];
    for (final g in groups.where((g) => g.isNotEmpty)) {
      if (items.isNotEmpty) items.add(_MenuEntry.divider);
      items.addAll(g);
    }
    if (items.isEmpty) {
      await _controller.answerContextMenu(p.request, -1);
      return;
    }
    final picked = await _menu(at & const Size(1, 1), items, alignLeft: true);
    // The engine's own items run there; everything else is done here.
    if (picked != null && picked.startsWith('cmd:')) {
      await _controller.answerContextMenu(p.request, p.commands[picked.substring(4)] ?? -1);
      return;
    }
    await _controller.answerContextMenu(p.request, -1);
    if (!mounted) return;
    switch (picked) {
      case 'linkNew':
        await _controller.newTab(url: p.link);
      case 'linkBackground':
        await _controller.newTab(url: p.link, background: true);
      case 'linkPrivate':
        await _controller.newTab(url: p.link, private: true);
      case 'linkCopy':
        await Clipboard.setData(ClipboardData(text: p.link));
      case 'linkCopyClean':
        await Clipboard.setData(ClipboardData(text: cleanUrl(p.link)));
      case 'linkCopyText':
        await Clipboard.setData(ClipboardData(text: p.linkText.trim()));
      case 'linkBookmark':
        final title = p.linkText.trim();
        await _bookmarks.add(
          Bookmark(title: title.isEmpty ? (Uri.tryParse(p.link)?.host ?? p.link) : title, url: p.link),
        );
      case 'imageNew' || 'sourceNew':
        await _controller.newTab(url: p.source);
      case 'sourceCopy':
        await Clipboard.setData(ClipboardData(text: p.source));
      case 'video':
        if (pageUrl != null) await _playPageVideo(pageUrl);
      case 'selectionGo':
        if (selectionUrl != null) await _controller.newTab(url: selectionUrl);
      case 'selectionSearch':
        await _controller.newTab(url: _settings.searchUrl(selection));
      case 'back':
        await _controller.back();
      case 'forward':
        await _controller.forward();
      case 'reload':
        await _controller.reload();
      case 'bookmarkPage':
        await _toggleBookmark();
      case 'pin':
        if (pageUrl != null) {
          if (_bookmarks.isPinned(pageUrl)) {
            await _bookmarks.unpin(pageUrl);
          } else {
            await _bookmarks.pin(
              Bookmark(
                title: tab?.title.isNotEmpty == true ? tab!.title : (tab?.host ?? pageUrl),
                url: pageUrl,
                icon: tab?.favicon,
              ),
            );
          }
        }
      case 'pageCopy':
        if (pageUrl != null) await Clipboard.setData(ClipboardData(text: pageUrl));
      case 'pageCopyClean':
        if (pageUrl != null) await Clipboard.setData(ClipboardData(text: cleanUrl(pageUrl)));
      case 'reader':
        if (pageUrl != null) await ReaderScreen.open(context, pageUrl);
    }
  }

  /// Fork: the bookmark's favicon, or the bookmark icon while it has none.
  Widget _bookmarkIcon(Bookmark b, double size) {
    final icon = b.icon;
    if (icon == null) return BrowserIcon(Symbols.bookmark_rounded, size: size, fill: 1);
    return Image.memory(
      icon,
      width: size + 2,
      height: size + 2,
      gaplessPlayback: true,
      filterQuality: FilterQuality.medium,
      errorBuilder: (_, _, _) => BrowserIcon(Symbols.bookmark_rounded, size: size, fill: 1),
    );
  }

  /// Fork: changes the name a bookmark shows.
  Future<void> _renameBookmark(Bookmark b) async {
    final controller = TextEditingController(text: b.title);
    try {
      final name = await _overlay(
        () => showDialog<String>(
          context: context,
          builder: (context) => AlertDialog(
            title: Text(RetroStrings.renameBookmark),
            content: TextField(controller: controller, autofocus: true, onSubmitted: (v) => Navigator.pop(context, v)),
            actions: [
              TextButton(onPressed: () => Navigator.pop(context), child: Text(RetroStrings.cancel)),
              FilledButton(onPressed: () => Navigator.pop(context, controller.text), child: Text(RetroStrings.save)),
            ],
          ),
        ),
      );
      if (name != null) await _bookmarks.rename(b.url, name);
    } finally {
      controller.dispose();
    }
  }

  Future<void> _bookmarkBarMenu(Bookmark b, Offset position) async {
    final picked = await _menu(position & const Size(1, 1), alignLeft: true, [
      _menuItem('open', Symbols.open_in_browser_rounded, RetroStrings.open),
      _menuItem('newTab', Symbols.add_rounded, RetroStrings.openInNewTab),
      if (_controller.privateTabsSupported)
        _menuItem('private', Symbols.visibility_off_rounded, RetroStrings.openLinkInPrivateTab),
      _MenuEntry.divider,
      _menuItem('rename', Symbols.edit_rounded, RetroStrings.renameBookmark),
      _menuItem('copy', Symbols.link_rounded, RetroStrings.copyLinkAddress),
      _menuItem(
        'pin',
        Symbols.push_pin_rounded,
        _bookmarks.isPinned(b.url) ? RetroStrings.unpinFromNewTab : RetroStrings.pinToNewTab,
      ),
      _MenuEntry.divider,
      _menuItem('remove', Symbols.delete_rounded, RetroStrings.removeBookmark),
    ]);
    switch (picked) {
      case 'open':
        await _submit(b.url);
      case 'newTab':
        await _controller.newTab(url: b.url);
      case 'private':
        await _controller.newTab(url: b.url, private: true);
      case 'copy':
        await Clipboard.setData(ClipboardData(text: b.url));
      case 'rename':
        await _renameBookmark(b);
      case 'pin':
        if (_bookmarks.isPinned(b.url)) {
          await _bookmarks.unpin(b.url);
        } else {
          await _bookmarks.pin(b);
        }
      case 'remove':
        await _bookmarks.remove(b.url);
    }
  }

  Widget _buildNotice(BuildContext context, MonoTokens t, _Notice notice) {
    final error = Theme.of(context).colorScheme.error;
    return Container(
      height: 40,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      color: notice.warning ? error.withValues(alpha: 0.12) : t.surface,
      child: Row(
        children: [
          BrowserIcon(notice.warning ? Symbols.warning_amber_rounded : Symbols.public_rounded, size: 18),
          const SizedBox(width: 10),
          Expanded(child: Text(notice.text, maxLines: 1, overflow: TextOverflow.ellipsis)),
          if (notice.action case final action?)
            TextButton(
              onPressed: () {
                _setNotice(null);
                notice.onAction?.call();
              },
              child: Text(action),
            ),
          if (notice.action2 case final action2?)
            TextButton(
              onPressed: () {
                _setNotice(null);
                notice.onAction2?.call();
              },
              child: Text(action2),
            ),
          if (notice.action3 case final action3?)
            TextButton(
              onPressed: () {
                _setNotice(null);
                notice.onAction3?.call();
              },
              child: Text(action3),
            ),
          _iconButton(Symbols.close_rounded, RetroStrings.close, () => _setNotice(null), size: 16),
        ],
      ),
    );
  }
}

/// Fork: an extension's popup: a frame under the extensions button, with the
/// native window inside. It is as large as the extension's content needs and
/// follows when that changes. Shown once the size is known.
class _ExtensionPopup extends StatefulWidget {
  const _ExtensionPopup({required this.url, required this.anchor, required this.private});

  final String url;

  /// The extension as it runs in private tabs.
  final bool private;

  /// The extensions button.
  final Rect anchor;

  @override
  State<_ExtensionPopup> createState() => _ExtensionPopupState();
}

class _ExtensionPopupState extends State<_ExtensionPopup> {
  static const double _border = 1.5;

  final _inside = GlobalKey();
  late final StreamSubscription<ExtensionPopupSize> _sizes;
  Timer? _patience;

  /// The size to show; [_reported] is the page's last word on it.
  ExtensionPopupSize? _size;
  ExtensionPopupSize? _reported;
  Rect? _placed;
  String? _error;

  @override
  void initState() {
    super.initState();
    _sizes = BrowserController.instance.extensionPopupSize.listen((size) {
      _reported = size;
      if (_size == null && size.isEmpty) return;
      _patience?.cancel();
      setState(() => _size = size);
    });
    // After a popup this one replaces is gone (closing it closes the window).
    WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(_open()));
  }

  Future<void> _open() async {
    if (!mounted) return;
    try {
      await BrowserNative.instance.extensionPopupOpen(
        widget.url,
        private: widget.private,
        allowed: BrowserExtensions.instance.items.any((e) => e.inPrivate && e.popupUrl == widget.url),
      );
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
      return;
    }
    if (!mounted || _size != null) return;
    // A page that doesn't tell its size is shown all the same. In private
    // tabs the extension may first have to be installed.
    _patience = Timer(Duration(milliseconds: widget.private ? 4000 : 700), () {
      if (mounted) setState(() => _size ??= _reported ?? const ExtensionPopupSize(620, 600));
    });
  }

  /// Puts the native window where the frame's inside is.
  void _place() {
    final box = _inside.currentContext?.findRenderObject() as RenderBox?;
    if (!mounted || _error != null || box == null || !box.hasSize || !box.attached) return;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final rect = box.localToGlobal(Offset.zero) & box.size;
    final physical = Rect.fromLTRB(rect.left * dpr, rect.top * dpr, rect.right * dpr, rect.bottom * dpr);
    if (physical == _placed) return;
    _placed = physical;
    unawaited(
      BrowserNative.instance.extensionPopupPlace(physical).catchError((Object e) {
        appLogger.w('Browser: extension popup', error: e);
      }),
    );
  }

  @override
  void dispose() {
    _patience?.cancel();
    unawaited(_sizes.cancel());
    unawaited(BrowserNative.instance.extensionPopupClose());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final size = _size;
    final error = _error;
    if (size == null && error == null) return const SizedBox.shrink();
    final t = tokens(context);
    final screen = MediaQuery.sizeOf(context);
    final room = Size(
      math.max(48, screen.width - 16 - 2 * _border),
      math.max(48, screen.height - widget.anchor.bottom - 24 - 2 * _border),
    );
    final inside = error != null || size == null
        ? Size(math.min(320, room.width), math.min(140, room.height))
        : size.fit(room, MediaQuery.devicePixelRatioOf(context));
    final width = inside.width + 2 * _border;
    WidgetsBinding.instance.addPostFrameCallback((_) => _place());
    // Not the usual panel: the native view lies under the app's drawing, so
    // the inside stays see-through and only the frame is drawn.
    return Stack(
      children: [
        Positioned(
          left: (widget.anchor.right - width).clamp(8.0, math.max<double>(8.0, screen.width - width - 8)),
          top: widget.anchor.bottom + 4,
          width: width,
          height: inside.height + 2 * _border,
          child: _Cutout(
            radius: t.radiusMd,
            child: DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(t.radiusMd),
                border: Border.all(color: t.accent.withValues(alpha: 0.8), width: _border),
              ),
              child: Padding(
                padding: const EdgeInsets.all(_border),
                child: SizedBox.expand(
                  key: _inside,
                  child: error == null
                      ? null
                      : Center(
                          child: Padding(
                            padding: const EdgeInsets.all(16),
                            child: Text(error, textAlign: TextAlign.center),
                          ),
                        ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _Suggestion {
  const _Suggestion({required this.url, required this.title, required this.bookmark});
  final String url;
  final String title;
  final bool bookmark;
}

/// Flutter content lying over the native page (a popup, a menu, the
/// suggestions). Reports its area, so the page gets a hole there and this
/// content takes the clicks while the page stays visible around it.
class _Cutout extends StatefulWidget {
  const _Cutout({required this.child, this.margin = EdgeInsets.zero, this.radius = 0});

  final Widget child;

  /// Extra room around the child, for borders drawn outside it.
  final EdgeInsets margin;

  /// The child's corner radius: the hole is rounded the same way.
  final double radius;

  @override
  State<_Cutout> createState() => _CutoutState();
}

class _CutoutState extends State<_Cutout> {
  static int _next = 0;
  final int _id = _next++;

  void _report() {
    if (!mounted) return;
    final box = context.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize || !box.attached) return;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final rect = widget.margin.inflateRect(box.localToGlobal(Offset.zero) & box.size);
    BrowserController.instance.setCutout(
      _id,
      Rect.fromLTRB(rect.left * dpr, rect.top * dpr, rect.right * dpr, rect.bottom * dpr),
      radius: widget.radius * dpr,
    );
  }

  @override
  void dispose() {
    BrowserController.instance.setCutout(_id, null);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    WidgetsBinding.instance.addPostFrameCallback((_) => _report());
    return NotificationListener<SizeChangedLayoutNotification>(
      onNotification: (_) {
        WidgetsBinding.instance.addPostFrameCallback((_) => _report());
        return false;
      },
      child: SizeChangedLayoutNotifier(child: widget.child),
    );
  }
}

/// A popup's frame: a thin neon edge (the retrowave cyan to magenta fade,
/// the theme's accent elsewhere) inside its own bounds, so nothing is drawn
/// over the page around it. Static, so it costs nothing per frame.
class _NeonPanel extends StatelessWidget {
  const _NeonPanel({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final t = tokens(context);
    final radius = BorderRadius.circular(t.radiusMd);
    final retro = RetroColors.isActive(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: radius,
        gradient: retro
            ? const LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [Color(0xFF3FDDF0), Color(0xFFEC4FC4)],
              )
            : null,
        color: retro ? null : t.accent.withValues(alpha: 0.7),
      ),
      child: Padding(
        padding: const EdgeInsets.all(1.5),
        child: Material(
          color: t.surface,
          borderRadius: BorderRadius.circular((t.radiusMd - 1.5).clamp(0, 999)),
          clipBehavior: Clip.antiAlias,
          child: child,
        ),
      ),
    );
  }
}

class _MenuEntry {
  const _MenuEntry(this.value, this.icon, this.label, {this.enabled = true});

  static const divider = _MenuEntry(null, Symbols.close_rounded, '');

  final String? value;
  final IconData icon;
  final String label;
  final bool enabled;
}

class _TabChip extends StatefulWidget {
  const _TabChip({
    required this.tab,
    required this.width,
    required this.active,
    required this.onTap,
    required this.onClose,
    required this.onMute,
    required this.onMenu,
  });

  final BrowserTabState tab;
  final double width;
  final bool active;
  final VoidCallback onTap;
  final VoidCallback onClose;
  final VoidCallback onMute;
  final ValueChanged<Offset> onMenu;

  @override
  State<_TabChip> createState() => _TabChipState();
}

class _TabChipState extends State<_TabChip> {
  final _chipFocus = FocusNode(debugLabel: 'browser-tab');
  final _closeFocus = FocusNode(debugLabel: 'browser-tab-close');

  BrowserTabState get tab => widget.tab;
  bool get active => widget.active;
  double get width => widget.width;
  VoidCallback get onTap => widget.onTap;
  VoidCallback get onClose => widget.onClose;
  VoidCallback get onMute => widget.onMute;
  ValueChanged<Offset> get onMenu => widget.onMenu;

  @override
  void dispose() {
    _chipFocus.dispose();
    _closeFocus.dispose();
    super.dispose();
  }

  /// The remote: Right from a tab goes to its own close button first, Left
  /// from there back to the tab (both lie inside the tab, so the arrows'
  /// normal search would skip the button).
  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (event.logicalKey == LogicalKeyboardKey.arrowRight && _chipFocus.hasPrimaryFocus) {
      _closeFocus.requestFocus();
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowLeft && _closeFocus.hasPrimaryFocus) {
      _chipFocus.requestFocus();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final t = tokens(context);
    final title = tab.url == null
        ? (tab.isPrivate ? RetroStrings.privateTab : RetroStrings.newTab)
        : tab.url == BrowserController.settingsPage
        ? RetroStrings.browserSettings
        : tab.url == BrowserController.filtersPage
        ? RetroStrings.filterLists
        : tab.url == BrowserController.historyPage
        ? RetroStrings.history
        : (tab.title.isNotEmpty ? tab.title : tab.host);
    final favicon = tab.favicon;
    Widget icon;
    if (tab.loading) {
      icon = SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 1.6, color: t.accent));
    } else if (tab.isInternal) {
      icon = BrowserIcon(
        switch (tab.url) {
          BrowserController.filtersPage => Symbols.shield_rounded,
          BrowserController.historyPage => Symbols.history_rounded,
          _ => Symbols.settings_rounded,
        },
        size: 15,
        opacity: active ? 1 : 0.6,
      );
    } else if (favicon != null) {
      icon = Image.memory(favicon, width: 16, height: 16, gaplessPlayback: true, filterQuality: FilterQuality.medium);
    } else {
      icon = BrowserIcon(Symbols.public_rounded, size: 15, opacity: active ? 1 : 0.6);
    }
    return Listener(
      // Middle click closes, like in other browsers.
      onPointerDown: (e) {
        if (e.buttons == kMiddleMouseButton) onClose();
      },
      child: Tooltip(
        message: tab.suspended ? '${tab.url ?? title}\n${RetroStrings.tabSleeping}' : (tab.url ?? title),
        waitDuration: const Duration(milliseconds: 600),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(2, 6, 2, 4),
          child: Material(
            color: active ? t.surface : Colors.transparent,
            borderRadius: BorderRadius.circular(t.radiusSm),
            shape: tab.isPrivate
                ? RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(t.radiusSm),
                    side: BorderSide(color: t.accent.withValues(alpha: 0.55)),
                  )
                : null,
            child: Focus(
              canRequestFocus: false,
              skipTraversal: true,
              onKeyEvent: _onKey,
              child: InkWell(
                focusNode: _chipFocus,
                focusColor: t.accent.withValues(alpha: 0.3),
                borderRadius: BorderRadius.circular(t.radiusSm),
                onTap: onTap,
                onSecondaryTapDown: (d) => onMenu(d.globalPosition),
                onLongPress: () {
                  final box = context.findRenderObject() as RenderBox?;
                  onMenu(box == null ? Offset.zero : box.localToGlobal(box.size.bottomLeft(Offset.zero)));
                },
                child: SizedBox(
                  width: width,
                  child: Row(
                    children: [
                      const SizedBox(width: 10),
                      // A sleeping tab (paused in the background) looks faded,
                      // like Edge's sleeping tabs.
                      Opacity(opacity: tab.suspended ? 0.45 : 1, child: icon),
                      if (tab.isPrivate) ...[
                        const SizedBox(width: 4),
                        BrowserIcon(Symbols.visibility_off_rounded, size: 13, opacity: active ? 1 : 0.6),
                      ],
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13,
                            color: (active ? t.text : t.textMuted).withValues(alpha: tab.suspended ? 0.5 : 1),
                          ),
                        ),
                      ),
                      if (tab.audio || tab.muted)
                        IconButton(
                          icon: BrowserIcon(
                            tab.muted ? Symbols.volume_off_rounded : Symbols.volume_up_rounded,
                            size: 14,
                            opacity: active ? 1 : 0.6,
                          ),
                          tooltip: tab.muted ? RetroStrings.unmuteTab : RetroStrings.muteTab,
                          onPressed: onMute,
                          visualDensity: VisualDensity.compact,
                          padding: EdgeInsets.zero,
                          constraints: const BoxConstraints(minWidth: 24, minHeight: 28),
                        ),
                      IconButton(
                        focusNode: _closeFocus,
                        icon: BrowserIcon(Symbols.close_rounded, size: 14, opacity: active ? 1 : 0.6),
                        tooltip: RetroStrings.closeTab,
                        onPressed: onClose,
                        visualDensity: VisualDensity.compact,
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                      ),
                      const SizedBox(width: 2),
                    ],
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

class _DownloadRow extends StatelessWidget {
  const _DownloadRow({required this.download});

  final BrowserDownload download;

  static String _size(int bytes) {
    if (bytes < 1024 * 1024) return '${(bytes / 1024).ceil()} KB';
    if (bytes < 1024 * 1024 * 1024) return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
  }

  @override
  Widget build(BuildContext context) {
    final t = tokens(context);
    final d = download;
    final controller = BrowserController.instance;
    final status = switch (d.state) {
      BrowserDownloadState.completed => '${RetroStrings.downloadDone} · ${_size(d.total > 0 ? d.total : d.received)}',
      BrowserDownloadState.failed => RetroStrings.downloadFailed,
      BrowserDownloadState.paused => '${RetroStrings.downloadPaused} · ${_size(d.received)}',
      // Fork: joining picture and sound, or fetching the tool for it.
      BrowserDownloadState.running when d.note != null => '${d.note} · ${(d.progress ?? 0) * 100 ~/ 1} %',
      // Fork: HLS videos count pieces; their size is only an estimate.
      BrowserDownloadState.running when d.fraction != null => '${_size(d.received)} · ${(d.fraction! * 100).floor()} %',
      BrowserDownloadState.running => d.total > 0 ? '${_size(d.received)} / ${_size(d.total)}' : _size(d.received),
    };
    final done = d.state == BrowserDownloadState.completed;
    final speed = d.state == BrowserDownloadState.running && d.note == null ? d.speed.bytesPerSecond : null;
    return ListTile(
      leading: BrowserIcon(done ? Symbols.check_circle_rounded : Symbols.download_rounded, size: 22),
      title: Text(d.fileName.isEmpty ? d.url : d.fileName, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (d.active) ...[
            const SizedBox(height: 6),
            LinearProgressIndicator(value: d.progress, minHeight: 3, color: t.accent),
            const SizedBox(height: 4),
          ],
          Text(
            speed == null ? status : '$status · ${_size(speed)}/s',
            style: TextStyle(color: t.textMuted, fontSize: 12),
          ),
        ],
      ),
      onTap: done
          ? () => unawaited(switch ((d.isVideo, Platform.isAndroid)) {
              // Fork: the app's own video downloads.
              (true, true) => VideoDownloader.instance.open(d),
              (true, false) => WebVideoPlayerScreen.open(context, url: d.path, title: d.fileName),
              (false, true) => controller.openDownload(d),
              (false, false) => launchUrl(Uri.file(d.path)),
            })
          : null,
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (done && !(d.isVideo && Platform.isAndroid))
            IconButton(
              icon: const BrowserIcon(Symbols.folder_rounded, size: 18),
              tooltip: Platform.isAndroid ? RetroStrings.openDownloads : RetroStrings.showInFolder,
              onPressed: () => unawaited(
                Platform.isAndroid
                    ? controller.showDownloadsFolder()
                    : Process.run('explorer.exe', ['/select,', d.path]),
              ),
            ),
          if (d.state == BrowserDownloadState.running && controller.canPause(d))
            IconButton(
              icon: const BrowserIcon(Symbols.pause_rounded, size: 18),
              tooltip: RetroStrings.pause,
              onPressed: () => unawaited(controller.pauseDownload(d.id)),
            ),
          if (d.state == BrowserDownloadState.paused)
            IconButton(
              icon: const BrowserIcon(Symbols.play_arrow_rounded, size: 18),
              tooltip: RetroStrings.resume,
              onPressed: () => unawaited(controller.resumeDownload(d.id)),
            ),
          if (d.active)
            IconButton(
              icon: const BrowserIcon(Symbols.close_rounded, size: 18),
              tooltip: RetroStrings.cancel,
              onPressed: () => unawaited(controller.cancelDownload(d.id)),
            ),
        ],
      ),
    );
  }
}

/// The recently visited pages, or an empty page, by the new tab setting.
class _NewTabPage extends StatelessWidget {
  const _NewTabPage({required this.onOpen, required this.isPrivate});

  final ValueChanged<String> onOpen;
  final bool isPrivate;

  Future<void> _menu(BuildContext context, VisitedPage page, Offset position) async {
    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox;
    final picked = await showMenu<String>(
      context: context,
      position: RelativeRect.fromRect(position & const Size(1, 1), Offset.zero & overlay.size),
      items: [
        PopupMenuItem(value: 'open', child: Text(RetroStrings.open)),
        PopupMenuItem(value: 'pin', child: Text(RetroStrings.pinToNewTab)),
        PopupMenuItem(value: 'remove', child: Text(RetroStrings.removeFromList)),
      ],
    );
    if (picked == 'open') onOpen(page.url);
    if (picked == 'pin') {
      await BrowserBookmarks.instance.pin(Bookmark(title: page.title.isEmpty ? page.host : page.title, url: page.url));
    }
    if (picked == 'remove') await BrowserHistory.instance.remove(page.url);
  }

  /// Fork: menu of a pinned site.
  Future<void> _pinnedMenu(BuildContext context, Bookmark site, Offset position) async {
    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox;
    final picked = await showMenu<String>(
      context: context,
      position: RelativeRect.fromRect(position & const Size(1, 1), Offset.zero & overlay.size),
      items: [
        PopupMenuItem(value: 'open', child: Text(RetroStrings.open)),
        PopupMenuItem(value: 'unpin', child: Text(RetroStrings.unpinFromNewTab)),
      ],
    );
    if (picked == 'open') onOpen(site.url);
    if (picked == 'unpin') await BrowserBookmarks.instance.unpin(site.url);
  }

  /// What is kept of private tabs, which extensions run there, and whether
  /// the VPN covers them.
  static String _privateHint() {
    final extensions = BrowserExtensions.instance.items.where((e) => e.enabled).toList();
    final running = BrowserController.instance.privateWithExtensions
        ? extensions.where((e) => e.inPrivate).toList()
        : const <BrowserExtension>[];
    bool isVpn(BrowserExtension e) => e.id == BrowserExtensions.protonVpnId;
    return [
      running.isEmpty
          ? RetroStrings.privateTabHint
          : RetroStrings.privateTabExtensions(running.map((e) => e.name).join(', ')),
      if (running.any(isVpn))
        RetroStrings.privateTabOwnVpn
      else if (extensions.any(isVpn))
        RetroStrings.privateTabNoVpn,
    ].join('\n\n');
  }

  @override
  Widget build(BuildContext context) {
    final t = tokens(context);
    final settings = BrowserSettings.instance;
    if (isPrivate) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const BrowserIcon(Symbols.visibility_off_rounded, size: 56),
              const SizedBox(height: 20),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 520),
                child: ListenableBuilder(
                  listenable: BrowserExtensions.instance,
                  builder: (context, _) => Text(
                    _privateHint(),
                    textAlign: TextAlign.center,
                    style: TextStyle(color: t.textMuted),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }
    if (settings.newTabPage == BrowserNewTabPage.blank) return const SizedBox.expand();
    final pages = BrowserHistory.instance.recent(settings.recentCount);
    final pinned = BrowserBookmarks.instance.pinned;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 900),
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.all(32),
          children: [
            const Center(child: BrowserIcon(Symbols.public_rounded, size: 56)),
            const SizedBox(height: 24),
            // Fork: pinned sites above the recent pages.
            if (pinned.isNotEmpty) ...[
              Text(
                RetroStrings.pinnedSites,
                textAlign: TextAlign.center,
                style: TextStyle(color: t.textMuted),
              ),
              const SizedBox(height: 12),
              Wrap(
                alignment: WrapAlignment.center,
                spacing: 12,
                runSpacing: 12,
                children: [
                  // Fork: drag a pinned site onto another to move it there.
                  for (final (i, site) in pinned.indexed)
                    DragTarget<int>(
                      onWillAcceptWithDetails: (d) => d.data != i,
                      onAcceptWithDetails: (d) => unawaited(BrowserBookmarks.instance.movePinned(d.data, i)),
                      builder: (context, candidates, _) {
                        // One focus node can sit in one place only: the
                        // drag copies get none.
                        _PageTile tileWith(FocusNode? focus) => _PageTile(
                          focusNode: focus,
                          title: site.title,
                          host: site.host,
                          onOpen: () => onOpen(site.url),
                          onMenu: (position) => unawaited(_pinnedMenu(context, site, position)),
                        );
                        final tile = tileWith(i == 0 ? _newTabFirstFocus : null);
                        return Draggable<int>(
                          data: i,
                          feedback: Material(
                            color: Colors.transparent,
                            child: Opacity(opacity: 0.85, child: tileWith(null)),
                          ),
                          childWhenDragging: Opacity(opacity: 0.3, child: tileWith(null)),
                          child: candidates.isEmpty
                              ? tile
                              : DecoratedBox(
                                  decoration: BoxDecoration(
                                    border: Border.all(color: t.accent, width: 2),
                                    borderRadius: BorderRadius.circular(t.radiusMd),
                                  ),
                                  child: tile,
                                ),
                        );
                      },
                    ),
                ],
              ),
              const SizedBox(height: 28),
            ],
            if (pages.isEmpty)
              Text(
                RetroStrings.recentEmpty,
                textAlign: TextAlign.center,
                style: TextStyle(color: t.textMuted),
              )
            else
              Wrap(
                alignment: WrapAlignment.center,
                spacing: 12,
                runSpacing: 12,
                children: [
                  for (final (i, p) in pages.indexed)
                    _PageTile(
                      focusNode: i == 0 && pinned.isEmpty ? _newTabFirstFocus : null,
                      title: p.title.isEmpty ? p.host : p.title,
                      host: p.host,
                      onOpen: () => onOpen(p.url),
                      onMenu: (position) => unawaited(_menu(context, p, position)),
                    ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}

class _PageTile extends StatelessWidget {
  const _PageTile({
    this.focusNode,
    required this.title,
    required this.host,
    required this.onOpen,
    required this.onMenu,
  });

  final FocusNode? focusNode;

  final String title;
  final String host;
  final VoidCallback onOpen;
  final ValueChanged<Offset> onMenu;

  @override
  Widget build(BuildContext context) {
    final t = tokens(context);
    final letter = host.isEmpty ? '?' : host.characters.first.toUpperCase();
    return SizedBox(
      width: 132,
      child: Material(
        color: t.surface,
        borderRadius: BorderRadius.circular(t.radiusMd),
        child: InkWell(
          focusNode: focusNode,
          borderRadius: BorderRadius.circular(t.radiusMd),
          focusColor: t.accent.withValues(alpha: 0.35),
          onTap: onOpen,
          onSecondaryTapDown: (d) => onMenu(d.globalPosition),
          onLongPress: () {
            final box = context.findRenderObject() as RenderBox?;
            onMenu(box == null ? Offset.zero : box.localToGlobal(box.size.center(Offset.zero)));
          },
          child: Padding(
            padding: const EdgeInsets.fromLTRB(10, 14, 10, 12),
            child: Column(
              children: [
                CircleAvatar(
                  radius: 20,
                  backgroundColor: t.accent.withValues(alpha: 0.18),
                  child: Text(
                    letter,
                    style: TextStyle(color: t.text, fontWeight: FontWeight.w600),
                  ),
                ),
                const SizedBox(height: 10),
                Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13)),
                Text(
                  host,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11, color: t.textMuted),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The page's focus on Android (the remote's Down from the toolbar).
final FocusNode _browserPageFocus = FocusNode(debugLabel: 'browser-page');

/// Whether the page's platform view is on screen (not the new-tab page or a
/// notice): only then does Down go to [_browserPageFocus]. A node keeps its
/// last context after its widget is gone, so that can't tell.
bool get _pageSlotShown => _browserPageFocus.context?.mounted ?? false;

/// The new-tab page's first recent page, for the remote's Down from the toolbar.
final FocusNode _newTabFirstFocus = FocusNode(debugLabel: 'browser-newtab-first');

/// Down from the toolbar or the address bar: into the page, or onto the
/// new-tab page's recent pages. False when neither is on screen.
bool _focusBelowToolbar() {
  if (_pageSlotShown) {
    _browserPageFocus.requestFocus();
    return true;
  }
  if (_newTabFirstFocus.context?.mounted ?? false) {
    _newTabFirstFocus.requestFocus();
    return true;
  }
  return false;
}

/// Popups (menus, panels): the remote lands on their first entry. Back
/// closes them through the route (the browser's PopScope checks for an open
/// popup first); handling the key here as well went back a page too.
class _PopupFocus extends StatefulWidget {
  const _PopupFocus({required this.child});

  final Widget child;

  @override
  State<_PopupFocus> createState() => _PopupFocusState();
}

class _PopupFocusState extends State<_PopupFocus> {
  final _node = FocusNode(debugLabel: 'browser-popup');

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !PlatformDetector.isTV()) return;
      final first = _node.traversalDescendants.where((n) => n.canRequestFocus).firstOrNull;
      (first ?? _node).requestFocus();
    });
  }

  @override
  void dispose() {
    _node.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Focus(
      focusNode: _node,
      onKeyEvent: (node, event) {
        if (event is KeyDownEvent && node.hasPrimaryFocus && event.logicalKey.isDpadDirection) {
          final first = node.traversalDescendants.where((n) => n.canRequestFocus).firstOrNull;
          if (first != null) {
            first.requestFocus();
            return KeyEventResult.handled;
          }
        }
        return KeyEventResult.ignored;
      },
      child: widget.child,
    );
  }
}

/// Reports where the native page goes, in physical pixels.
class _PageSlot extends StatefulWidget {
  const _PageSlot();

  @override
  State<_PageSlot> createState() => _PageSlotState();
}

class _PageSlotState extends State<_PageSlot> {
  List<int>? _sent;

  void _report() {
    if (!mounted) return;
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
    if (sent != null && sent[0] == rect[0] && sent[1] == rect[1] && sent[2] == rect[2] && sent[3] == rect[3]) return;
    _sent = rect;
    unawaited(BrowserController.instance.setPageRect(left: rect[0], top: rect[1], right: rect[2], bottom: rect[3]));
  }

  @override
  Widget build(BuildContext context) {
    if (Platform.isAndroid) {
      // The page is a platform view; focusing it (the remote's Down from the
      // toolbar) hands the keys to the page and its pointer.
      return Focus(
        focusNode: _browserPageFocus,
        onFocusChange: (focused) {
          unawaited(focused ? BrowserController.instance.focusPage() : BrowserController.instance.blurPage());
        },
        // Flutter sees every key first; keys it leaves unhandled go on to the
        // native page. While the page is focused, the arrows and OK must go
        // there (its pointer), not to Flutter's focus traversal.
        onKeyEvent: (node, event) {
          final key = event.logicalKey;
          if (key == LogicalKeyboardKey.arrowUp ||
              key == LogicalKeyboardKey.arrowDown ||
              key == LogicalKeyboardKey.arrowLeft ||
              key == LogicalKeyboardKey.arrowRight ||
              key == LogicalKeyboardKey.select ||
              key == LogicalKeyboardKey.enter ||
              key == LogicalKeyboardKey.numpadEnter ||
              key == LogicalKeyboardKey.gameButtonA) {
            if (event is KeyDownEvent && event is! KeyRepeatEvent) {
              unawaited(BrowserController.instance.focusPage());
            }
            return KeyEventResult.skipRemainingHandlers;
          }
          return KeyEventResult.ignored;
        },
        child: AndroidView(
          viewType: BrowserNative.androidViewType,
          creationParamsCodec: const StandardMessageCodec(),
          // The page takes every touch, drags (scrolling) included; without
          // this, Flutter only passes it taps.
          gestureRecognizers: <Factory<OneSequenceGestureRecognizer>>{
            Factory<OneSequenceGestureRecognizer>(EagerGestureRecognizer.new),
          },
        ),
      );
    }
    MediaQuery.devicePixelRatioOf(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        WidgetsBinding.instance.addPostFrameCallback((_) => _report());
        return const SizedBox.expand();
      },
    );
  }
}
