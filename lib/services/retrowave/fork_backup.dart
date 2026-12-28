import 'dart:io';

import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../utils/app_logger.dart';
import '../settings_service.dart';

/// Fork: the fork's own settings and lists in the settings backup (Settings
/// > Export / Import): filter sets, Home row designs, library languages,
/// Kids and Upcoming choices, YouTube channels and groups, browser
/// bookmarks, remembered tracks per title and so on.
///
/// Taken by key prefix from both preference stores the app uses, plus the
/// fork's own data files. Left out: sign-ins and keys (tokens, secrets,
/// sessions), account data the server or YouTube has anyway, caches that
/// are rebuilt (they end in a version like `_v2`), timestamps and update
/// state. Open browser tabs and history stay on the device, and so do the
/// cast screen's identity and name (each device is its own screen).
abstract final class ForkBackup {
  static const _prefixes = ['retrowave_', 'retro_', 'browser.', 'youtube_'];

  static final _excluded = RegExp(
    r'(token|secret|session|api_?key|client_id|client_secret|password|cookie|granted_scopes|login|'
    r'account_|tv_client|tv_account|_v\d+$|_at$|(^|_)cache($|_v)|last_run|update_|feed_seen|last_video|'
    r'history_synced|livetv_denied|cast_id|cast_name|^browser\.tabs|^browser\.history)',
    caseSensitive: false,
  );

  /// Data files (by name start) that hold choices rather than caches.
  static const _filePrefixes = ['retro_title_track_memory', 'retro_saved_filter_sets_', 'retro_subtitle_languages'];

  static bool isForkKey(String key) => _prefixes.any(key.startsWith) && !_excluded.hasMatch(key);

  static Future<Directory> _dataDir() => getApplicationSupportDirectory();

  /// The fork section of an export.
  static Future<Map<String, dynamic>> export() async {
    final prefs = <String, Map<String, dynamic>>{};
    void take(String store, String key, Object? value) {
      if (!isForkKey(key)) return;
      final entry = _encode(value);
      if (entry != null) prefs['$store:$key'] = entry;
    }

    final legacy = await SharedPreferences.getInstance();
    for (final key in legacy.getKeys()) {
      take('legacy', key, legacy.get(key));
    }
    final cache = (await SettingsService.getInstance()).prefs;
    for (final key in cache.keys) {
      take('cache', key, cache.get(key));
    }

    final files = <String, String>{};
    try {
      await for (final entity in (await _dataDir()).list()) {
        if (entity is! File || !entity.path.endsWith('.json')) continue;
        final name = entity.uri.pathSegments.last;
        if (!_filePrefixes.any(name.startsWith)) continue;
        files[name] = await entity.readAsString();
      }
    } catch (e) {
      appLogger.w('Fork backup: data files not read', error: e);
    }
    return {'prefs': prefs, 'files': files};
  }

  /// Writes an export's fork section back. Returns how many entries were
  /// taken over. Anything outside the fork's keys and files is ignored.
  static Future<int> import(Object? section) async {
    if (section is! Map) return 0;
    var count = 0;
    final legacy = await SharedPreferences.getInstance();
    final cache = (await SettingsService.getInstance()).prefs;
    final prefs = section['prefs'];
    if (prefs is Map) {
      for (final entry in prefs.entries) {
        final full = '${entry.key}';
        final colon = full.indexOf(':');
        if (colon < 0) continue;
        final store = full.substring(0, colon);
        final key = full.substring(colon + 1);
        if (!isForkKey(key) || entry.value is! Map) continue;
        final type = (entry.value as Map)['type'];
        final value = (entry.value as Map)['value'];
        try {
          final ok = store == 'cache'
              ? await _writeCache(cache, key, type, value)
              : await _writeLegacy(legacy, key, type, value);
          if (ok) count++;
        } catch (e) {
          appLogger.d('Fork backup: $key not restored', error: e);
        }
      }
    }
    final files = section['files'];
    if (files is Map) {
      final dir = await _dataDir();
      for (final entry in files.entries) {
        final name = '${entry.key}';
        // A plain file name of the fork's own, nothing else.
        if (!_filePrefixes.any(name.startsWith) || !RegExp(r'^[A-Za-z0-9_.-]+\.json$').hasMatch(name)) continue;
        if (entry.value is! String) continue;
        await File('${dir.path}${Platform.pathSeparator}$name').writeAsString(entry.value as String, flush: true);
        count++;
      }
    }
    return count;
  }

  static Map<String, dynamic>? _encode(Object? value) => switch (value) {
    final bool v => {'type': 'bool', 'value': v},
    final int v => {'type': 'int', 'value': v},
    final double v => {'type': 'double', 'value': v},
    final String v => {'type': 'string', 'value': v},
    final List<Object?> v when v.every((e) => e is String) => {'type': 'stringList', 'value': v},
    _ => null,
  };

  static Future<bool> _writeLegacy(SharedPreferences p, String key, Object? type, Object? value) async {
    return switch ((type, value)) {
      ('bool', final bool v) => p.setBool(key, v),
      ('int', final int v) => p.setInt(key, v),
      ('double', final num v) => p.setDouble(key, v.toDouble()),
      ('string', final String v) => p.setString(key, v),
      ('stringList', final List<Object?> v) when v.every((e) => e is String) => p.setStringList(key, v.cast<String>()),
      _ => Future.value(false),
    };
  }

  static Future<bool> _writeCache(SharedPreferencesWithCache p, String key, Object? type, Object? value) async {
    switch ((type, value)) {
      case ('bool', final bool v):
        await p.setBool(key, v);
      case ('int', final int v):
        await p.setInt(key, v);
      case ('double', final num v):
        await p.setDouble(key, v.toDouble());
      case ('string', final String v):
        await p.setString(key, v);
      case ('stringList', final List<Object?> v) when v.every((e) => e is String):
        await p.setStringList(key, v.cast<String>());
      default:
        return false;
    }
    return true;
  }
}
