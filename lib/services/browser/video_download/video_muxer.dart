import 'dart:async';
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import '../../../utils/app_logger.dart';
import '../browser_native.dart';

/// Fork: joins separately downloaded picture and sound into one file and
/// repackages MPEG-TS into MP4, without re-encoding (fast, no quality loss).
///
/// Android uses the system's MediaMuxer. Windows uses ffmpeg: one already
/// installed on the PC, else a copy downloaded once on demand
/// ([FfmpegTool]).
class VideoMuxer {
  VideoMuxer._();

  /// Whether joining works right now without downloading anything.
  static Future<bool> get isReady async => Platform.isAndroid || await FfmpegTool.find() != null;

  /// Whether joining needs ffmpeg downloaded first (Windows without it).
  static Future<bool> get needsDownload async => Platform.isWindows && await FfmpegTool.find() == null;

  /// Joins [video] (and [audio]) into [output] (without extension).
  /// Returns the written file, or null when it couldn't be done.
  static Future<File?> mux({required String video, String? audio, required String output}) async {
    try {
      if (Platform.isAndroid) {
        final path = await BrowserNative.instance.muxVideo([video, ?audio], output);
        return path == null ? null : File(path);
      }
      final ffmpeg = await FfmpegTool.find();
      if (ffmpeg == null) return null;
      // MP4 first; MKV takes any codec when MP4 refuses one.
      for (final ext in const ['mp4', 'mkv']) {
        final target = '$output.$ext';
        final args = [
          '-y', '-hide_banner', '-loglevel', 'error', //
          '-i', video,
          if (audio != null) ...['-i', audio],
          if (audio != null) ...['-map', '0:v:0', '-map', '1:a:0'] else ...['-map', '0'],
          '-c', 'copy',
          if (ext == 'mp4') ...['-movflags', '+faststart'],
          target,
        ];
        final result = await Process.run(ffmpeg, args);
        if (result.exitCode == 0 && await File(target).exists()) return File(target);
        appLogger.d('Video join to $ext failed: ${result.stderr}');
        await File(target).delete().catchError((_) => File(target));
      }
    } catch (e) {
      appLogger.w('Video join failed', error: e);
    }
    return null;
  }
}

/// Fork: ffmpeg for Windows: the one on the PATH, else a copy kept with the
/// app's data. [install] downloads the official LGPL build once (verified
/// against its published checksum) and keeps only `ffmpeg.exe`.
class FfmpegTool {
  FfmpegTool._();

  static const _zipName = 'ffmpeg-master-latest-win64-lgpl.zip';
  static const _release = 'https://github.com/BtbN/FFmpeg-Builds/releases/download/latest';

  /// For a connection that stopped sending.
  static const _timeout = Duration(seconds: 60);

  static String? _found;

  static Future<File> _ownCopy() async => File(
    '${(await getApplicationSupportDirectory()).path}${Platform.pathSeparator}tools${Platform.pathSeparator}ffmpeg.exe',
  );

  /// The ffmpeg to use, or null when there is none yet.
  static Future<String?> find() async {
    if (!Platform.isWindows) return null;
    final known = _found;
    if (known != null && await File(known).exists()) return known;
    final own = await _ownCopy();
    if (await own.exists()) return _found = own.path;
    try {
      final result = await Process.run('where', ['ffmpeg']);
      final first = '${result.stdout}'
          .split(RegExp(r'\r?\n'))
          .map((l) => l.trim())
          .where((l) => l.isNotEmpty)
          .firstOrNull;
      if (result.exitCode == 0 && first != null && await File(first).exists()) return _found = first;
    } catch (_) {}
    return null;
  }

  static Future<String>? _installing;

  /// Downloads ffmpeg (about 100 MB once). [onProgress] gets 0..1.
  static Future<String> install({void Function(double fraction)? onProgress}) {
    return _installing ??= _install(onProgress).whenComplete(() {
      _installing = null;
    });
  }

  static Future<String> _install(void Function(double fraction)? onProgress) async {
    final target = await _ownCopy();
    await target.parent.create(recursive: true);
    final zip = File('${target.parent.path}${Platform.pathSeparator}ffmpeg.zip.part');
    final client = http.Client();
    try {
      final response = await client.send(http.Request('GET', Uri.parse('$_release/$_zipName'))).timeout(_timeout);
      if (response.statusCode != 200) throw HttpException('ffmpeg download: HTTP ${response.statusCode}');
      final total = response.contentLength ?? 0;
      var received = 0;
      final sink = zip.openWrite();
      try {
        await for (final chunk in response.stream.timeout(_timeout)) {
          sink.add(chunk);
          received += chunk.length;
          if (total > 0) onProgress?.call(received / total * 0.95);
        }
      } finally {
        await sink.close();
      }

      // The release lists a SHA-256 for every file.
      final sums = await client.get(Uri.parse('$_release/checksums.sha256')).timeout(_timeout);
      if (sums.statusCode == 200) {
        final line = sums.body.split('\n').where((l) => l.trim().endsWith(_zipName)).firstOrNull;
        final expected = line?.trim().split(RegExp(r'\s+')).first.toLowerCase();
        final actual = (await sha256.bind(zip.openRead()).first).toString();
        if (expected == null || expected != actual) throw const FormatException('ffmpeg download: checksum mismatch');
      } else {
        appLogger.w('ffmpeg checksums unavailable (HTTP ${sums.statusCode})');
      }

      final input = InputFileStream(zip.path);
      try {
        final archive = ZipDecoder().decodeStream(input);
        final exe = archive.files
            .where((f) => f.isFile && f.name.toLowerCase().endsWith('/bin/ffmpeg.exe'))
            .firstOrNull;
        if (exe == null) throw const FormatException('ffmpeg.exe not in the download');
        final temp = '${target.path}.part';
        final out = OutputFileStream(temp);
        exe.writeContent(out);
        out.closeSync();
        await File(temp).rename(target.path);
      } finally {
        input.closeSync();
      }
      onProgress?.call(1);
      appLogger.i('ffmpeg installed at ${target.path}');
      return _found = target.path;
    } finally {
      client.close();
      await zip.delete().catchError((_) => zip);
    }
  }
}
