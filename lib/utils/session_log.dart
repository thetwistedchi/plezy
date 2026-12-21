import 'dart:async';
import 'dart:io';

import 'package:logger/logger.dart';
import 'package:path_provider/path_provider.dart';

import 'app_logger.dart';
import 'tizen_build.dart';

/// Fork: the app's log, written to a file as it runs, so a session that
/// ended in a crash leaves its log behind. The previous session's file is
/// kept as `previous.log` (Settings › Logs shows it); on desktop a session
/// that ended without a clean exit counts as crashed.
///
/// Lines are batched and written once a second, warnings and errors at once
/// (synchronously), so the last moments before a native crash are on disk.
/// The file is capped at 4 MB (older half dropped).
class SessionLog {
  SessionLog._();

  static const _cleanExit = '--- clean exit ---';
  static const _maxBytes = 4 * 1024 * 1024;

  static RandomAccessFile? _file;
  static String? _dir;
  static final StringBuffer _pending = StringBuffer();
  static Timer? _flushTimer;
  static int _written = 0;

  /// Whether the previous session ended without a clean exit (desktop).
  static bool previousCrashed = false;

  /// Text of the previous session's log, or null when there is none.
  static Future<String?> previous() async {
    final dir = _dir;
    if (dir == null) return null;
    final file = File('$dir${Platform.pathSeparator}previous.log');
    if (!await file.exists()) return null;
    try {
      return await file.readAsString();
    } catch (_) {
      return null;
    }
  }

  static Future<void> start() async {
    if (_file != null) return;
    try {
      final base = await getApplicationSupportDirectory();
      final dir = Directory('${base.path}${Platform.pathSeparator}logs');
      if (!await dir.exists()) await dir.create(recursive: true);
      _dir = dir.path;
      final current = File('${dir.path}${Platform.pathSeparator}session.log');
      if (await current.exists()) {
        final text = await current.readAsString().catchError((_) => '');
        final desktop = Platform.isWindows || Platform.isMacOS || isLinuxDesktop(Platform.isLinux);
        previousCrashed = desktop && text.isNotEmpty && !text.trimRight().endsWith(_cleanExit);
        final previousFile = File('${dir.path}${Platform.pathSeparator}previous.log');
        if (await previousFile.exists()) await previousFile.delete();
        await current.rename(previousFile.path);
      }
      _file = await current.open(mode: FileMode.write);
      _write('--- session ${DateTime.now().toIso8601String()} · ${Platform.operatingSystem} ---\n');
    } catch (e) {
      // Logging to a file is a help, never a reason to fail.
      _file = null;
      appLogger.w('The log can not be written to a file', error: e);
    }
  }

  /// Called for every log entry (see [MemoryAwareLogPrinter]).
  static void add(LogEntry entry) {
    if (_file == null) return;
    final time = entry.timestamp.toIso8601String().substring(11, 23);
    final level = entry.level.name.substring(0, 1).toUpperCase();
    _pending.write('$time [$level] ${entry.message}\n');
    if (entry.error != null) _pending.write('    ${entry.error}\n');
    if (entry.stackTrace != null) _pending.write('${entry.stackTrace}\n');
    if (entry.level.index >= Level.warning.index) {
      flush();
    } else {
      _flushTimer ??= Timer(const Duration(seconds: 1), flush);
    }
  }

  static void flush() {
    _flushTimer?.cancel();
    _flushTimer = null;
    if (_pending.isEmpty) return;
    final text = _pending.toString();
    _pending.clear();
    _write(text);
  }

  static void _write(String text) {
    final file = _file;
    if (file == null) return;
    try {
      if (_written + text.length > _maxBytes) _trim(file);
      file.writeStringSync(text);
      _written += text.length;
    } catch (_) {}
  }

  /// Keeps the newer half of the file.
  static void _trim(RandomAccessFile file) {
    final length = file.lengthSync();
    final keep = length ~/ 2;
    file.setPositionSync(length - keep);
    final tail = file.readSync(keep);
    file
      ..setPositionSync(0)
      ..truncateSync(0)
      ..writeFromSync(tail);
    _written = tail.length;
  }

  /// The app is closing normally (not a crash).
  static void markCleanExit() {
    flush();
    _write('$_cleanExit\n');
    try {
      _file?.flushSync();
    } catch (_) {}
  }
}
