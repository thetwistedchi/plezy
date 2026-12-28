import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../../utils/app_logger.dart';
import 'browser_controller.dart';
import 'browser_native.dart';
import 'crx_file.dart';
import 'extension_update.dart';

/// Fork: an installed browser extension.
class BrowserExtension {
  const BrowserExtension({
    required this.id,
    required this.name,
    required this.enabled,
    this.popup,
    this.options,
    this.iconPath,
    this.version = '',
    this.inPrivate = false,
    this.update,
  });

  final String version;

  /// Runs in private tabs too (with a sign-in of its own there).
  final bool inPrivate;

  /// A newer version, downloaded and waiting.
  final ExtensionUpdate? update;

  /// The extension's own icon (a file in its folder), when it has one.
  final String? iconPath;

  final String id;
  final String name;
  final bool enabled;

  /// The extension's window (its toolbar popup in Chrome), opened in a tab.
  final String? popup;

  /// The extension's settings page.
  final String? options;

  String? get popupUrl => popup == null ? null : 'chrome-extension://$id/$popup';
  String? get optionsUrl => options == null ? null : 'chrome-extension://$id/$options';

  /// What a click opens: the window, else the settings.
  String? get openUrl => popupUrl ?? optionsUrl;
}

/// Fork: a newer version of an extension, unpacked in [folder].
class ExtensionUpdate {
  const ExtensionUpdate(this.version, this.folder, this.permissions);

  final String version;
  final String folder;

  /// What it asks for that the installed one doesn't: with any, it waits for
  /// the user's yes. Without, it is installed when the browser next starts.
  final List<String> permissions;

  static ExtensionUpdate? fromJson(Object? json) => switch (json) {
    {'version': final String version, 'folder': final String folder, 'permissions': final List<Object?> permissions} =>
      ExtensionUpdate(version, folder, permissions.whereType<String>().toList()),
    _ => null,
  };

  Map<String, Object> toJson() => {'version': version, 'folder': folder, 'permissions': permissions};
}

/// Fork: Chrome extensions in the browser (Windows only). They are added from
/// a .crx or .zip file or an unpacked folder; the browser engine keeps them
/// in its profile. Proton Pass and Proton VPN can be fetched from the Chrome
/// Web Store. The engine neither updates extensions nor lets them run in
/// private tabs; both are done here.
class BrowserExtensions extends ChangeNotifier {
  BrowserExtensions._();

  static final BrowserExtensions instance = BrowserExtensions._();

  static const protonPassId = 'ghmbeldphafepmbegfdlkpapadhbakde';
  static const protonVpnId = 'jplgfhpmjnbigmhklmmbgecoobifkmpa';

  static bool get supported => Platform.isWindows;

  List<BrowserExtension> _items = const [];
  List<BrowserExtension> get items => _items;

  /// The extensions button: switched on, something to open, in the user's
  /// order (the engine's built-in ones have nothing to open).
  List<BrowserExtension> get shown {
    final list = _items.where((e) => e.enabled && e.openUrl != null).toList();
    int rank(BrowserExtension e) {
      final i = _order.indexOf(e.id);
      return i < 0 ? 1 << 20 : i;
    }

    list.sort((a, b) => rank(a).compareTo(rank(b)));
    return list;
  }

  List<String> _order = [];

  /// Moves an entry of [shown] (drag and drop).
  Future<void> move(int from, int to) async {
    final ids = shown.map((e) => e.id).toList();
    if (from < 0 || from >= ids.length) return;
    final id = ids.removeAt(from);
    ids.insert(to.clamp(0, ids.length), id);
    _order = ids;
    notifyListeners();
    try {
      final root = await _root();
      await root.create(recursive: true);
      await File('${root.path}${Platform.pathSeparator}order.json').writeAsString(jsonEncode(ids));
    } catch (_) {}
  }

  /// The id of the extension being fetched from the Chrome Web Store.
  String? installing;

  /// Extension id → unpacked folder, to read its manifest (the popup page).
  final Map<String, String> _folders = {};

  static Future<Directory> _root() async {
    final support = await getApplicationSupportDirectory();
    return Directory('${support.path}${Platform.pathSeparator}browser_extensions');
  }

  /// Extensions allowed in private tabs, every one ever allowed (so that they
  /// can be taken out there again), and the switched-off ones.
  Set<String> _private = {};
  Set<String> _privateKnown = {};
  Set<String> _disabled = {};

  /// The folders the extensions in private tabs were installed from there.
  Map<String, String> _privateInstalled = {};
  Map<String, ExtensionUpdate> _updates = {};
  DateTime? _checked;

  /// Private tabs with extensions left something to clear: the last one is
  /// still open, or an extension was taken out there.
  bool _privateDirty = false;
  bool _stateLoaded = false;

  /// Asking the store for newer versions.
  bool checking = false;

  static Future<File> _file(String name) async => File('${(await _root()).path}${Platform.pathSeparator}$name');

  Future<void> _loadState() async {
    if (_stateLoaded) return;
    _stateLoaded = true;
    try {
      final file = await _file('state.json');
      if (!await file.exists()) return;
      final state = jsonDecode(await file.readAsString());
      if (state is! Map) return;
      Set<String> ids(String key) => {...?(state[key] as List?)?.whereType<String>()};
      _private = ids('private');
      _privateKnown = ids('privateKnown');
      _disabled = ids('disabled');
      _privateInstalled = {
        for (final e in ((state['privateInstalled'] as Map?) ?? const {}).entries) '${e.key}': '${e.value}',
      };
      _privateDirty = state['privateDirty'] == true;
      _checked = DateTime.tryParse('${state['checked']}');
      _updates = {
        for (final e in ((state['updates'] as Map?) ?? const {}).entries)
          '${e.key}': ?ExtensionUpdate.fromJson(e.value),
      };
    } catch (e) {
      appLogger.w('Browser extensions: state not readable', error: e);
    }
  }

  Future<void> _saveState() async {
    try {
      final file = await _file('state.json');
      await file.parent.create(recursive: true);
      await file.writeAsString(
        jsonEncode({
          'private': _private.toList(),
          'privateKnown': _privateKnown.toList(),
          'disabled': _disabled.toList(),
          'privateInstalled': _privateInstalled,
          'privateDirty': _privateDirty,
          'checked': ?_checked?.toIso8601String(),
          'updates': {for (final e in _updates.entries) e.key: e.value.toJson()},
        }),
      );
    } catch (e) {
      appLogger.w('Browser extensions: state not saved', error: e);
    }
  }

  /// Whether private tabs run any extension.
  bool get anyInPrivate => _private.any((id) => !_disabled.contains(id));

  /// Called while the engine starts, before the first page: puts updates in
  /// place, so that no extension restarts while it is in use.
  Future<void> engineStarted() async {
    if (!supported) return;
    // Never used.
    if (!await (await _root()).exists()) return;
    await _loadState();
    for (final MapEntry(key: id, value: update) in _updates.entries.toList()) {
      if (update.permissions.isNotEmpty) continue;
      final error = await _install(id, update);
      if (error != null) appLogger.w('Browser extensions: update not installed: $error');
    }
    await _sendPrivate();
    unawaited(_later());
  }

  /// What can wait until the first page has loaded.
  Future<void> _later() async {
    await Future<void>.delayed(const Duration(seconds: 15));
    if (!BrowserNative.instance.isReady) return;
    try {
      if (_privateDirty) await BrowserNative.instance.privateClear();
      await _list();
      await _sweep();
      await checkUpdates();
    } catch (e) {
      appLogger.w('Browser extensions: start', error: e);
    }
  }

  Future<void> refresh() async {
    if (!supported) return;
    try {
      await BrowserController.instance.ensureEngine();
      await _loadState();
      await _list();
    } catch (e) {
      appLogger.w('Browser extensions: list failed', error: e);
    }
  }

  Future<void> _list() async {
    final list = await BrowserNative.instance.extensionList();
    final root = await _root();
    try {
      final order = jsonDecode(await File('${root.path}${Platform.pathSeparator}order.json').readAsString());
      if (order is List) _order = order.whereType<String>().toList();
    } catch (_) {}
    final items = <BrowserExtension>[];
    for (final e in list) {
      final id = '${e['id']}';
      final folder = _folders[id] ?? await _folderFor(id);
      final pages = await _pagesOf(folder);
      items.add(
        BrowserExtension(
          id: id,
          name: '${e['name']}',
          enabled: e['enabled'] == true,
          popup: pages.popup,
          options: pages.options,
          iconPath: pages.icon,
          version: '${(await _manifestOf(folder))?['version'] ?? ''}',
          inPrivate: _private.contains(id),
          update: _updates[id],
        ),
      );
    }
    _items = items;
    final disabled = {for (final e in items.where((e) => !e.enabled)) e.id};
    if (disabled.length != _disabled.length || !disabled.containsAll(_disabled)) {
      _disabled = disabled;
      await _saveState();
      await _sendPrivate();
    }
    notifyListeners();
  }

  Future<void> _sendPrivate() async {
    final ids = await _ids();
    await BrowserNative.instance.extensionsInPrivate([
      for (final id in _privateKnown)
        {
          'id': id,
          'folder': _private.contains(id) ? ids[id] ?? '' : '',
          'enabled': !_disabled.contains(id),
          'current': ids[id] != null && _privateInstalled[id] == ids[id],
        },
    ]);
  }

  /// Lets an extension run in private tabs, or no longer.
  Future<void> setInPrivate(String id, bool value) async {
    await _loadState();
    if (value) {
      _private.add(id);
      _privateKnown.add(id);
    } else {
      _private.remove(id);
      _privateDirty = true;
    }
    await _saveState();
    await _sendPrivate();
    // Taken out there with its sign-in, now or when the last private tab
    // closes.
    if (!value) await BrowserNative.instance.privateClear();
    await refresh();
  }

  /// The first private tab with extensions opens: from now on there is
  /// something to clear.
  Future<void> privateOpened() async {
    if (_privateDirty) return;
    _privateDirty = true;
    await _saveState();
  }

  /// Private tabs run what they should.
  Future<void> privateReady() async {
    final ids = await _ids();
    _privateInstalled = {
      for (final id in _private)
        if (!_disabled.contains(id)) id: ?ids[id],
    };
    await _saveState();
    await _sendPrivate();
  }

  Future<void> privateCleared() async {
    _privateDirty = false;
    _privateKnown = {..._private};
    _privateInstalled.removeWhere((id, _) => !_private.contains(id));
    await _saveState();
  }

  Future<String?> _folderFor(String id) async => (await _ids())[id];

  static Future<Map<String, String>> _ids() async => await _readIds() ?? {};

  /// Extension id → folder; null when that isn't known.
  static Future<Map<String, String>?> _readIds() async {
    try {
      final map = jsonDecode(await (await _file('ids.json')).readAsString());
      if (map is Map) {
        return {
          for (final e in map.entries)
            if (e.value is String) '${e.key}': e.value as String,
        };
      }
    } catch (_) {}
    return null;
  }

  static Future<void> _writeIds(Map<String, String> ids) async {
    final file = await _file('ids.json');
    await file.parent.create(recursive: true);
    await file.writeAsString(jsonEncode(ids));
  }

  Future<void> _rememberFolder(String id, String folder) async {
    _folders[id] = folder;
    await _writeIds({...await _ids(), id: folder});
  }

  static Future<Map<Object?, Object?>?> _manifestOf(String? folder) async {
    if (folder == null) return null;
    try {
      final manifest = jsonDecode(await File('$folder${Platform.pathSeparator}manifest.json').readAsString());
      return manifest is Map ? manifest : null;
    } catch (_) {
      return null;
    }
  }

  /// The extension's window and settings pages, from its manifest.
  static Future<({String? popup, String? options, String? icon})> _pagesOf(String? folder) async {
    const none = (popup: null, options: null, icon: null);
    if (folder == null) return none;
    try {
      final manifest = await _manifestOf(folder);
      if (manifest == null) return none;
      String? popup;
      Object? actionIcon;
      for (final key in ['action', 'browser_action']) {
        final action = manifest[key];
        if (action is Map) {
          if (action['default_popup'] is String) popup ??= action['default_popup'] as String;
          actionIcon ??= action['default_icon'];
        }
      }
      final ui = manifest['options_ui'];
      final options = manifest['options_page'] ?? (ui is Map ? ui['page'] : null);
      return (
        popup: popup,
        options: options is String ? options : null,
        icon: _iconFile(folder, manifest['icons']) ?? _iconFile(folder, actionIcon),
      );
    } catch (_) {
      return none;
    }
  }

  /// The icon closest to 48 px (a size map or one path), if the file exists.
  static String? _iconFile(String folder, Object? icons) {
    String? relative;
    if (icons is String) {
      relative = icons;
    } else if (icons is Map) {
      int score(int size) => size >= 32 ? size - 32 : 1000 - size;
      final sizes = [
        for (final e in icons.entries)
          if (int.tryParse('${e.key}') case final size? when e.value is String) (size, e.value as String),
      ]..sort((a, b) => score(a.$1).compareTo(score(b.$1)));
      relative = sizes.isEmpty ? null : sizes.first.$2;
    }
    if (relative == null || relative.isEmpty) return null;
    final clean = relative.startsWith('/') ? relative.substring(1) : relative;
    final path = '$folder${Platform.pathSeparator}${clean.replaceAll('/', Platform.pathSeparator)}';
    return File(path).existsSync() && !path.toLowerCase().endsWith('.svg') ? path : null;
  }

  /// Adds an unpacked extension folder. Returns null on success, else the error.
  Future<String?> addFolder(String folder) async {
    if (!File('$folder${Platform.pathSeparator}manifest.json').existsSync()) {
      return 'manifest.json not found';
    }
    try {
      await BrowserController.instance.ensureEngine();
      final id = await BrowserNative.instance.extensionAdd(folder);
      if (id != null && id.isNotEmpty) await _rememberFolder(id, folder);
      await refresh();
      return null;
    } catch (e) {
      appLogger.w('Browser extensions: add failed', error: e);
      return '$e';
    }
  }

  /// Adds an extension from a .crx or .zip file.
  Future<String?> addPackage(List<int> bytes, String name) async {
    final package = CrxFile.parse(bytes);
    if (package == null) return 'Not an extension file';
    try {
      return await addFolder(await _unpack(package, name));
    } catch (e) {
      appLogger.w('Browser extensions: unpack failed', error: e);
      return '$e';
    }
  }

  /// Unpacks into a folder of its own per version: the engine drops an
  /// extension when the files it runs from change.
  static Future<String> _unpack(CrxFile package, String name) async {
    final archive = ZipDecoder().decodeBytes(package.zip);
    var version = '';
    try {
      final manifest = jsonDecode(utf8.decode(archive.findFile('manifest.json')!.readBytes()!));
      version = '_${(manifest as Map)['version']}';
    } catch (_) {}
    final safe = '$name$version'.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    final folder = Directory('${(await _root()).path}${Platform.pathSeparator}$safe');
    _unpacked.add(folder.path.toLowerCase());
    if (await folder.exists()) await folder.delete(recursive: true);
    for (final file in archive) {
      if (!file.isFile) continue;
      // No paths out of the folder.
      if (file.name.contains('..') || file.name.startsWith('/') || file.name.contains(':')) continue;
      final out = File('${folder.path}${Platform.pathSeparator}${file.name.replaceAll('/', Platform.pathSeparator)}');
      await out.parent.create(recursive: true);
      await out.writeAsBytes(file.readBytes() ?? const <int>[]);
    }
    await _keepId(folder.path, package.publicKey);
    return folder.path;
  }

  /// Folders made since the app started, perhaps about to be installed.
  static final Set<String> _unpacked = {};

  /// Deletes the folders of earlier versions and removed extensions, in
  /// Plezy's own folder only.
  Future<void> _sweep() async {
    final ids = await _readIds();
    if (ids == null) return;
    final used = {
      for (final folder in [
        ...ids.values,
        for (final update in _updates.values) update.folder,
        // Private tabs get an update with the next one opened.
        ..._privateInstalled.values,
      ])
        folder.toLowerCase(),
    };
    final root = await _root();
    await for (final entry in root.list(followLinks: false)) {
      final path = entry.path.toLowerCase();
      if (entry is! Directory || used.contains(path) || _unpacked.contains(path)) continue;
      try {
        await entry.delete(recursive: true);
      } catch (_) {}
    }
  }

  /// Gives the unpacked extension its store id: without a key in the
  /// manifest the engine makes one up from the folder's path, and websites
  /// that talk to the extension (Proton's sign-in) no longer find it.
  static Future<void> _keepId(String folder, String? publicKey) async {
    if (publicKey == null) return;
    final file = File('$folder${Platform.pathSeparator}manifest.json');
    try {
      final manifest = jsonDecode(await file.readAsString());
      if (manifest is! Map<String, dynamic> || manifest['key'] != null) return;
      await file.writeAsString(jsonEncode({...manifest, 'key': publicKey}));
    } catch (e) {
      appLogger.d('Browser extensions: manifest left as it is', error: e);
    }
  }

  /// Downloads Proton Pass from the Chrome Web Store and adds it.
  Future<String?> addProtonPass() => addFromWebStore(protonPassId, 'proton-pass');

  /// The same for Proton VPN.
  Future<String?> addProtonVpn() => addFromWebStore(protonVpnId, 'proton-vpn');

  Future<String?> addFromWebStore(String id, String name) async {
    installing = id;
    notifyListeners();
    try {
      await BrowserController.instance.ensureEngine();
      final package = await _fromStore(id, await _engineVersion());
      return await addFolder(await _unpack(package, name));
    } catch (e) {
      appLogger.w('Browser extensions: web store download failed', error: e);
      return '$e';
    } finally {
      installing = null;
      notifyListeners();
    }
  }

  static Future<String> _engineVersion() async {
    final version = await BrowserNative.instance.engineVersion();
    return RegExp(r'^[0-9.]+').stringMatch(version) ?? '140.0';
  }

  static Future<CrxFile> _fromStore(String id, String engine) async {
    final package = CrxFile.parse(await _get(extensionStoreUri(id, engine: engine)));
    if (package == null) throw const FormatException('Not an extension file');
    if (package.id != id) throw const FormatException('The store sent another extension');
    return package;
  }

  static Future<Uint8List> _get(Uri uri) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 30);
    try {
      final request = await client.getUrl(uri);
      final response = await request.close().timeout(const Duration(seconds: 30));
      if (response.statusCode != 200) throw HttpException('Download failed (HTTP ${response.statusCode})');
      return await consolidateHttpClientResponseBytes(response).timeout(const Duration(minutes: 3));
    } finally {
      client.close();
    }
  }

  /// Asks the store for newer versions, once a day or when [now]. They are
  /// installed when the browser next starts. Returns how many were found, or
  /// null when the store didn't answer.
  Future<int?> checkUpdates({bool now = false}) async {
    if (!supported || checking) return 0;
    final checked = _checked;
    if (!now && checked != null && DateTime.now().difference(checked).abs() < const Duration(hours: 20)) return 0;
    checking = true;
    notifyListeners();
    var found = 0;
    var failed = false;
    try {
      if (now) await refresh();
      final engine = await _engineVersion();
      final ids = await _ids();
      for (final item in [..._items]) {
        final installed = await _manifestOf(ids[item.id]);
        if (installed == null || !_isFromStore(item.id, installed)) continue;
        try {
          final answer = await _get(extensionStoreUri(item.id, engine: engine, version: item.version, check: true));
          final offered = offeredVersion(utf8.decode(answer, allowMalformed: true));
          if (offered == null || !isNewerVersion(offered, item.version)) {
            _updates.remove(item.id);
            continue;
          }
          if (_updates[item.id]?.version == offered) {
            found++;
            continue;
          }
          final folder = await _unpack(await _fromStore(item.id, engine), item.id);
          final manifest = await _manifestOf(folder) ?? const {};
          _updates[item.id] = ExtensionUpdate(offered, folder, addedPermissions(installed, manifest));
          found++;
          appLogger.i('Browser extensions: ${item.name} $offered downloaded');
        } catch (e) {
          failed = true;
          appLogger.w('Browser extensions: update of ${item.name} failed', error: e);
        }
      }
      if (!failed) _checked = DateTime.now();
      await _saveState();
      await _list();
    } catch (e) {
      failed = true;
      appLogger.w('Browser extensions: update check failed', error: e);
    } finally {
      checking = false;
      notifyListeners();
    }
    return failed && found == 0 ? null : found;
  }

  static bool _isFromStore(String id, Map<Object?, Object?> manifest) =>
      id == protonPassId || id == protonVpnId || '${manifest['update_url']}'.contains('google.com/service/update2');

  /// Installs a waiting update right away (it restarts the extension).
  Future<String?> installUpdate(String id) async {
    final update = _updates[id];
    if (update == null) return null;
    await BrowserController.instance.ensureEngine();
    final error = await _install(id, update);
    await _sendPrivate();
    await refresh();
    return error;
  }

  Future<String?> _install(String id, ExtensionUpdate update) async {
    try {
      final added = await BrowserNative.instance.extensionAdd(update.folder);
      if (added != id) return 'Not the same extension';
      await _rememberFolder(id, update.folder);
      // Adding switches it on.
      if (_disabled.contains(id)) await BrowserNative.instance.extensionSetEnabled(id, false);
      _updates.remove(id);
      await _saveState();
      return null;
    } catch (e) {
      return '$e';
    }
  }

  Future<void> remove(String id) async {
    try {
      await BrowserNative.instance.extensionRemove(id);
    } catch (e) {
      appLogger.w('Browser extensions: remove failed', error: e);
    }
    _folders.remove(id);
    final wasInPrivate = _privateKnown.contains(id);
    _private.remove(id);
    _updates.remove(id);
    if (wasInPrivate) _privateDirty = true;
    await _writeIds((await _ids())..remove(id));
    await _saveState();
    await _sendPrivate();
    if (wasInPrivate) await BrowserNative.instance.privateClear();
    await refresh();
  }

  Future<void> setEnabled(String id, bool enabled) async {
    try {
      await BrowserNative.instance.extensionSetEnabled(id, enabled);
    } catch (e) {
      appLogger.w('Browser extensions: enable failed', error: e);
    }
    await refresh();
  }
}
