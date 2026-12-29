import 'dart:async';
import 'dart:convert';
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

  static const _textSubtitles = {'subrip', 'ass', 'ssa', 'webvtt', 'mov_text', 'text'};

  /// H.264 encoders to try in turn with their options and the picture format
  /// they take: the graphics card's first (fast), then those of the
  /// processor. Which ones exist depends on the PC and the ffmpeg build.
  static List<({String name, String pixels, List<String> options})> _encoders(int bitrate) => [
    (name: 'h264_nvenc', pixels: 'yuv420p', options: ['-preset', 'p5', '-rc', 'vbr', '-cq', '21', '-b:v', '0']),
    (
      name: 'h264_amf',
      pixels: 'nv12',
      options: ['-quality', 'quality', '-rc', 'cqp', '-qp_i', '20', '-qp_p', '22', '-qp_b', '24'],
    ),
    (name: 'h264_qsv', pixels: 'nv12', options: ['-global_quality', '21']),
    (name: 'libx264', pixels: 'yuv420p', options: ['-preset', 'medium', '-crf', '20']),
    (name: 'h264_mf', pixels: 'nv12', options: ['-rate_control', 'quality', '-quality', '75']),
    (name: 'libopenh264', pixels: 'yuv420p', options: ['-b:v', '$bitrate']),
  ];

  /// Turns [video] (joined with [audio]) into H.264 with AAC (Windows);
  /// tracks that are in that format already are copied.
  /// [extension] is the container [video] came in. Returns null when
  /// there is nothing to convert, it was stopped or it couldn't be done.
  /// HDR stays as it is: made SDR this way, its colours would look washed out.
  static Future<File?> convert({
    required String video,
    String? audio,
    required String output,
    required String extension,
    required bool Function() isStopped,
    required void Function(Process process) onStart,
    void Function(double fraction)? onProgress,
  }) async {
    if (!Platform.isWindows) return null;
    try {
      final ffmpeg = await FfmpegTool.find();
      if (ffmpeg == null) return null;
      final info = await _describe(ffmpeg, video);
      final sounds = audio == null ? info.audios : (await _describe(ffmpeg, audio)).audios.take(1).toList();
      final copyVideo = info.isPlainH264;
      if (info.videoCodec == null || (!copyVideo && info.isHdr)) return null;
      final soundsFit = sounds.every((a) => a.codec == 'aac');
      // Joining and MPEG-TS are left to [mux], which copies.
      final container = audio == null && extension != 'mp4' && extension != 'ts';
      if (copyVideo && soundsFit && !container) return null;

      // MP4 can't hold picture subtitles; MKV can.
      final subtitles = extension == 'ts' ? const <String>[] : info.subtitles;
      final ext = subtitles.every(_textSubtitles.contains) ? 'mp4' : 'mkv';
      final target = '$output.$ext';
      final bytes = await File(video).length();
      final bitrate = info.seconds <= 0 ? 6000000 : (bytes * 8 / info.seconds * 1.5).round();
      final encoders = copyVideo
          ? const [(name: 'copy', pixels: '', options: <String>[])]
          : _encoders(bitrate.clamp(1000000, 20000000));
      for (final encoder in encoders) {
        if (isStopped()) return null;
        final args = [
          '-y', '-nostdin', '-hide_banner', '-loglevel', 'error', '-nostats', '-progress', 'pipe:1', //
          '-i', video,
          if (audio != null) ...['-i', audio],
          '-map', '0:v:0', '-map', audio == null ? '0:a?' : '1:a:0', //
          if (subtitles.isNotEmpty) ...['-map', '0:s', '-c:s', ext == 'mp4' ? 'mov_text' : 'copy'],
          '-c:v', encoder.name, ...encoder.options,
          // H.264 needs even sizes.
          if (!copyVideo) ...['-vf', 'scale=trunc(iw/2)*2:trunc(ih/2)*2,format=${encoder.pixels}'],
          for (final (i, a) in sounds.indexed)
            if (a.codec == 'aac') ...[
              '-c:a:$i',
              'copy',
            ] else ...[
              '-c:a:$i', 'aac', '-b:a:$i', a.surround ? '384k' : '192k', //
            ],
          if (ext == 'mp4') ...['-movflags', '+faststart'],
          target,
        ];
        final process = await Process.start(ffmpeg, args);
        onStart(process);
        var reached = 0.0;
        final errors = StringBuffer();
        final out = process.stdout.transform(const SystemEncoding().decoder).transform(const LineSplitter()).listen((
          line,
        ) {
          if (!line.startsWith('out_time_us=')) return;
          final us = int.tryParse(line.substring(12));
          if (us == null || us <= 0) return;
          reached = us / 1000000;
          if (info.seconds > 0) onProgress?.call((reached / info.seconds).clamp(0.0, 1.0));
        });
        final err = process.stderr.transform(const SystemEncoding().decoder).listen(errors.write);
        final code = await process.exitCode;
        await out.cancel();
        await err.cancel();
        if (code == 0 && await File(target).exists()) return File(target);
        await File(target).delete().catchError((_) => File(target));
        if (isStopped()) return null;
        appLogger.d('Video conversion with ${encoder.name} failed: $errors');
        // It got going, so the encoder isn't the problem (disk full, broken file).
        if (reached > 5) return null;
      }
    } catch (e) {
      appLogger.w('Video conversion failed', error: e);
    }
    return null;
  }

  static Future<MediaFileInfo> _describe(String ffmpeg, String path) async {
    // Ends with an error for want of an output file; the description is in it.
    final result = await Process.run(ffmpeg, ['-hide_banner', '-i', path], stderrEncoding: utf8);
    return MediaFileInfo.parse('${result.stderr}');
  }
}

/// Fork: what a file holds, read from ffmpeg's description of it.
class MediaFileInfo {
  const MediaFileInfo({
    required this.videoCodec,
    required this.pixelFormat,
    required this.isHdr,
    required this.audios,
    required this.subtitles,
    required this.seconds,
  });

  /// ffmpeg's codec names ("h264", "vp9"); null without a picture.
  final String? videoCodec;
  final String? pixelFormat;
  final bool isHdr;
  final List<({String codec, bool surround})> audios;
  final List<String> subtitles;

  /// 0 when unknown.
  final double seconds;

  /// H.264 as every player decodes it (8 bit, 4:2:0).
  bool get isPlainH264 => videoCodec == 'h264' && (pixelFormat == 'yuv420p' || pixelFormat == 'yuvj420p');

  /// Reads the output of `ffmpeg -i file`.
  static MediaFileInfo parse(String output) {
    String? video;
    String? pixels;
    var hdr = false;
    final audios = <({String codec, bool surround})>[];
    final subtitles = <String>[];
    final stream = RegExp(r'^\s*Stream #\d+:\d+.*?: (Video|Audio|Subtitle): (\w+)(.*)$');
    for (final line in const LineSplitter().convert(output)) {
      final m = stream.firstMatch(line);
      if (m == null) continue;
      final codec = m.group(2)!;
      final rest = m.group(3)!;
      switch (m.group(1)) {
        case 'Video' when video == null && !rest.contains('attached pic'):
          video = codec;
          pixels = RegExp(r', ((?:yuv|nv|p0|gbr|rgb|bgr|gray)\w*)').firstMatch(rest)?.group(1);
          hdr = rest.contains('smpte2084') || rest.contains('arib-std-b67');
        case 'Audio':
          audios.add((codec: codec, surround: RegExp(r'[5-7]\.1').hasMatch(rest)));
        case 'Subtitle':
          subtitles.add(codec);
      }
    }
    final d = RegExp(r'Duration: (\d+):(\d+):(\d+(?:\.\d+)?)').firstMatch(output);
    return MediaFileInfo(
      videoCodec: video,
      pixelFormat: pixels,
      isHdr: hdr,
      audios: audios,
      subtitles: subtitles,
      seconds: d == null ? 0 : int.parse(d.group(1)!) * 3600 + int.parse(d.group(2)!) * 60 + double.parse(d.group(3)!),
    );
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
