import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../../utils/app_logger.dart';
import 'browser_controller.dart';
import 'browser_native.dart';
import 'crx_file.dart';

/// Fork: an installed browser extension.
class BrowserExtension {
  const BrowserExtension({
    required this.id,
    required this.name,
    required this.enabled,
    this.popup,
    this.options,
    this.iconPath,
  });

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

/// Fork: Chrome extensions in the browser (Windows only). They are added from
/// a .crx or .zip file or an unpacked folder; the browser engine keeps them
/// in its profile. Proton Pass and Proton VPN can be fetched from the Chrome
/// Web Store.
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

  Future<void> refresh() async {
    if (!supported) return;
    try {
      await BrowserController.instance.ensureEngine();
      final list = await BrowserNative.instance.extensionList();
      final root = await _root();
      try {
        final order = jsonDecode(await File('${root.path}${Platform.pathSeparator}order.json').readAsString());
        if (order is List) _order = order.whereType<String>().toList();
      } catch (_) {}
      final items = <BrowserExtension>[];
      for (final e in list) {
        final id = '${e['id']}';
        final pages = await _pagesOf(_folders[id] ?? await _folderFor(root, id));
        items.add(
          BrowserExtension(
            id: id,
            name: '${e['name']}',
            enabled: e['enabled'] == true,
            popup: pages.popup,
            options: pages.options,
            iconPath: pages.icon,
          ),
        );
      }
      _items = items;
      notifyListeners();
    } catch (e) {
      appLogger.w('Browser extensions: list failed', error: e);
    }
  }

  Future<String?> _folderFor(Directory root, String id) async {
    final file = File('${root.path}${Platform.pathSeparator}ids.json');
    try {
      final map = jsonDecode(await file.readAsString());
      if (map is Map && map[id] is String) return map[id] as String;
    } catch (_) {}
    return null;
  }

  Future<void> _rememberFolder(String id, String folder) async {
    _folders[id] = folder;
    final root = await _root();
    await root.create(recursive: true);
    final file = File('${root.path}${Platform.pathSeparator}ids.json');
    Map<String, Object?> map = {};
    try {
      final read = jsonDecode(await file.readAsString());
      if (read is Map) map = Map<String, Object?>.from(read);
    } catch (_) {}
    map[id] = folder;
    await file.writeAsString(jsonEncode(map));
  }

  /// The extension's window and settings pages, from its manifest.
  static Future<({String? popup, String? options, String? icon})> _pagesOf(String? folder) async {
    const none = (popup: null, options: null, icon: null);
    if (folder == null) return none;
    try {
      final manifest = jsonDecode(await File('$folder${Platform.pathSeparator}manifest.json').readAsString());
      if (manifest is! Map) return none;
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
      final archive = ZipDecoder().decodeBytes(package.zip);
      final root = await _root();
      final safe = name.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
      final folder = Directory('${root.path}${Platform.pathSeparator}$safe');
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
      return await addFolder(folder.path);
    } catch (e) {
      appLogger.w('Browser extensions: unpack failed', error: e);
      return '$e';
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
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 30);
    try {
      final uri = Uri.parse(
        'https://clients2.google.com/service/update2/crx?response=redirect&prodversion=140.0'
        '&acceptformat=crx2,crx3&x=${Uri.encodeQueryComponent('id=$id&uc')}',
      );
      final request = await client.getUrl(uri);
      final response = await request.close().timeout(const Duration(seconds: 30));
      if (response.statusCode != 200) return 'Download failed (HTTP ${response.statusCode})';
      final bytes = await consolidateHttpClientResponseBytes(response).timeout(const Duration(minutes: 3));
      return await addPackage(bytes, name);
    } catch (e) {
      appLogger.w('Browser extensions: web store download failed', error: e);
      return '$e';
    } finally {
      client.close();
      installing = null;
      notifyListeners();
    }
  }

  Future<void> remove(String id) async {
    try {
      await BrowserNative.instance.extensionRemove(id);
    } catch (e) {
      appLogger.w('Browser extensions: remove failed', error: e);
    }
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
