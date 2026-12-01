import 'dart:async';
import 'dart:io';

import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Fork: caches kept in files of their own instead of the shared preferences,
/// which are held in memory whole and rewritten whole on every change of any
/// setting. A key that is still in the shared preferences (older versions)
/// is moved over on first read.
abstract final class JsonStore {
  static Future<File> _file(String key) async {
    final dir = await getApplicationSupportDirectory();
    return File('${dir.path}${Platform.pathSeparator}$key.json');
  }

  static Future<String?> read(String key) async {
    final file = await _file(key);
    if (await file.exists()) return file.readAsString();
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(key);
    if (raw != null) {
      await write(key, raw);
      await prefs.remove(key);
    }
    return raw;
  }

  /// The last write of each key: writes of one key run one after another,
  /// so two of them never share the temporary file.
  static final Map<String, Future<void>> _writes = {};

  /// Through a temporary file, so a crash mid-write keeps the old file.
  static Future<void> write(String key, String content) {
    final previous = _writes[key] ?? Future<void>.value();
    final next = previous.catchError((Object _) {}).then((_) async {
      final file = await _file(key);
      final tmp = File('${file.path}.tmp');
      await tmp.writeAsString(content, flush: true);
      await tmp.rename(file.path);
    });
    _writes[key] = next;
    // Forget finished chains (the map stays small).
    unawaited(next.catchError((Object _) {}).whenComplete(() {
      if (identical(_writes[key], next)) _writes.remove(key);
    }));
    return next;
  }
}
