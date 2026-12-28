import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import '../../utils/app_logger.dart';

/// Fork: yt-dlp for saving YouTube videos (Windows). The one on the PATH,
/// else a copy kept with the app's data, downloaded on first use from the
/// project's official release (checked against its published SHA-256) and
/// fetched again when it is two weeks old: YouTube changes often, and an
/// old yt-dlp stops working.
abstract final class YtDlpTool {
  static const _release = 'https://github.com/yt-dlp/yt-dlp/releases/latest/download';
  static const _exe = 'yt-dlp.exe';
  static const _maxAge = Duration(days: 14);

  /// For a connection that stopped sending.
  static const _timeout = Duration(seconds: 60);

  static bool get isSupported => Platform.isWindows;

  static Future<File> _ownCopy() async => File(
    '${(await getApplicationSupportDirectory()).path}${Platform.pathSeparator}tools${Platform.pathSeparator}$_exe',
  );

  /// A usable yt-dlp without downloading, or null.
  static Future<String?> find() async {
    if (!isSupported) return null;
    final own = await _ownCopy();
    if (await own.exists() && DateTime.now().difference(await own.lastModified()) < _maxAge) return own.path;
    try {
      final result = await Process.run('where', ['yt-dlp']);
      final first = '${result.stdout}'
          .split(RegExp(r'\r?\n'))
          .map((l) => l.trim())
          .where((l) => l.isNotEmpty)
          .firstOrNull;
      if (result.exitCode == 0 && first != null && await File(first).exists()) return first;
    } catch (_) {}
    return null;
  }

  static Future<String>? _installing;

  /// yt-dlp, downloaded (about 18 MB) when there is no current one. An old
  /// own copy is still used when the download fails.
  static Future<String> ensure({void Function(double fraction)? onProgress}) async {
    final found = await find();
    if (found != null) return found;
    return _installing ??= _install(onProgress).whenComplete(() {
      _installing = null;
    });
  }

  static Future<String> _install(void Function(double fraction)? onProgress) async {
    final target = await _ownCopy();
    await target.parent.create(recursive: true);
    final part = File('${target.path}.part');
    final client = http.Client();
    try {
      final response = await client.send(http.Request('GET', Uri.parse('$_release/$_exe'))).timeout(_timeout);
      if (response.statusCode != 200) throw HttpException('yt-dlp download: HTTP ${response.statusCode}');
      final total = response.contentLength ?? 0;
      var received = 0;
      final sink = part.openWrite();
      try {
        await for (final chunk in response.stream.timeout(_timeout)) {
          sink.add(chunk);
          received += chunk.length;
          if (total > 0) onProgress?.call(received / total);
        }
      } finally {
        await sink.close();
      }
      final sums = await client.get(Uri.parse('$_release/SHA2-256SUMS')).timeout(_timeout);
      if (sums.statusCode != 200) throw HttpException('yt-dlp checksums: HTTP ${sums.statusCode}');
      final line = sums.body.split('\n').where((l) => l.trim().endsWith(' $_exe')).firstOrNull;
      final expected = line?.trim().split(RegExp(r'\s+')).first.toLowerCase();
      final actual = (await sha256.bind(part.openRead()).first).toString();
      if (expected == null || expected != actual) throw const FormatException('yt-dlp download: checksum mismatch');
      if (await target.exists()) await target.delete();
      await part.rename(target.path);
      appLogger.i('yt-dlp installed at ${target.path}');
      return target.path;
    } catch (e) {
      await part.delete().catchError((_) => part);
      // An older own copy still beats none.
      if (await target.exists()) {
        appLogger.w('yt-dlp update failed, using the older copy', error: e);
        return target.path;
      }
      rethrow;
    } finally {
      client.close();
    }
  }
}

/// What to save of a YouTube video.
enum YouTubeDownloadQuality {
  best('bv*[height<=2160]+ba/b[height<=2160]', 'mp4'),
  p1080('bv*[height<=1080]+ba/b[height<=1080]', 'mp4'),
  p720('bv*[height<=720]+ba/b[height<=720]', 'mp4'),
  audio('ba[ext=m4a]/ba', 'm4a');

  const YouTubeDownloadQuality(this.format, this.extension);

  /// yt-dlp format selection (with ffmpeg to join picture and sound).
  final String format;
  final String extension;

  /// Without ffmpeg: one file that has both (YouTube offers these only in
  /// lower qualities).
  String get singleFileFormat => this == audio ? format : 'b[height<=${this == p720 ? 720 : 1080}]/b';
}
