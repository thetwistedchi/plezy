import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import '../../../i18n/retro_strings.dart';
import '../../../utils/app_logger.dart';
import '../../retrowave/json_store.dart';
import '../../youtube/yt_dlp_tool.dart';
import '../browser_controller.dart';
import '../browser_native.dart';
import '../browser_settings.dart';
import 'dash_manifest.dart';
import 'hls_playlist.dart';
import 'video_muxer.dart';
import 'video_tracks.dart';
import 'webvtt.dart';

export '../../youtube/yt_dlp_tool.dart' show YouTubeDownloadQuality, YtDlpTool;
export 'video_tracks.dart';

/// Why a page video can't be downloaded.
enum VideoDownloadProblem {
  /// Copy protected (DRM, SAMPLE-AES): only licensed players may open it.
  protected,

  /// A live stream (no end).
  live,

  /// The address didn't lead to a video.
  notVideo,

  /// The server couldn't be reached or refused.
  unreachable,
}

class VideoDownloadException implements Exception {
  const VideoDownloadException(this.problem, [this.detail]);
  final VideoDownloadProblem problem;
  final String? detail;

  @override
  String toString() => 'VideoDownloadException(${problem.name}${detail == null ? '' : ': $detail'})';
}

/// Fork: downloads a web page's video (licence-free, DRM-free) for the
/// in-app browser.
///
/// * Plain files directly; HLS and DASH piece by piece (AES-128 pieces with
///   their key next to the stream are decrypted).
/// * Picture and sound from separate streams (most HLS with several
///   languages, every DASH video) are fetched both and joined into one file
///   ([VideoMuxer]); MPEG-TS is repackaged as MP4.
/// * Chosen subtitles are saved as `.srt` next to the video.
/// * Copy-protected and live streams are refused.
///
/// Downloads show in the browser's downloads list with negative ids. Parts
/// live with the app's data until done, then move: Windows to the browser's
/// download folder, Android to Movies/Plezy.
class VideoDownloader {
  VideoDownloader._();

  static final VideoDownloader instance = VideoDownloader._();

  static const _userAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) '
      'Chrome/131.0.0.0 Safari/537.36';

  /// Pieces fetched at once per download.
  static const _parallel = 4;

  /// How far fetching may run ahead of writing (bounds memory).
  static const _ahead = 12;

  final Map<int, _Task> _tasks = {};
  int _nextId = -1;
  Future<void>? _restored;

  static const _storeKey = 'video_downloads';

  static Map<String, String> headersFor(String? referer) {
    final ref = referer == null ? null : Uri.tryParse(referer);
    final web = ref != null && (ref.isScheme('http') || ref.isScheme('https'));
    return {'User-Agent': _userAgent, 'Accept': '*/*', if (web) 'Referer': referer!, if (web) 'Origin': ref.origin};
  }

  static bool _pathEnds(String url, String ext) => Uri.tryParse(url)?.path.toLowerCase().endsWith(ext) ?? false;

  // ---- Checking a page video ----

  /// Checks [url] (a video the page loaded) and lists its qualities, sound
  /// tracks and subtitles. Throws [VideoDownloadException] when it can't be
  /// downloaded.
  Future<PreparedVideo> prepare(String url, {String? referer, required String title}) async {
    final uri = Uri.tryParse(url);
    if (uri == null || !(uri.isScheme('http') || uri.isScheme('https'))) {
      throw const VideoDownloadException(VideoDownloadProblem.notVideo);
    }
    final headers = headersFor(referer);
    final client = http.Client();
    try {
      final (response, at) = await _send(client, uri, headers, timeout: const Duration(seconds: 20));
      if (response.statusCode >= 400) {
        await response.stream.drain<void>().catchError((_) {});
        throw VideoDownloadException(VideoDownloadProblem.unreachable, 'HTTP ${response.statusCode}');
      }
      final type = (response.headers['content-type'] ?? '').toLowerCase();
      // The first bytes decide when the address and type don't: players
      // often get playlists and files without an extension or with a
      // generic type (text/plain, application/octet-stream).
      final it = StreamIterator(response.stream);
      final head = BytesBuilder(copy: false);
      while (head.length < 512 && await it.moveNext()) {
        head.add(it.current);
      }
      final first = head.toBytes();
      final start = utf8.decode(first.take(256).toList(), allowMalformed: true).trimLeft();

      final isHls = _pathEnds(url, '.m3u8') || type.contains('mpegurl') || start.startsWith('#EXTM3U');
      final isDash = !isHls && (_pathEnds(url, '.mpd') || type.contains('dash+xml') || start.contains('<MPD'));
      if (isHls || isDash) {
        final rest = BytesBuilder(copy: false)..add(first);
        while (await it.moveNext()) {
          rest.add(it.current);
          if (rest.length > 16 * 1024 * 1024) throw const VideoDownloadException(VideoDownloadProblem.notVideo);
        }
        final text = utf8.decode(rest.takeBytes(), allowMalformed: true);
        if (isDash) return _prepareDash(text, at, headers, title);
        final playlist = HlsPlaylist.parse(text, at);
        if (playlist == null) throw const VideoDownloadException(VideoDownloadProblem.notVideo);
        return await _prepareHls(playlist, at, headers, title, client);
      }
      await it.cancel();
      // A plain file: its type from the address, the server or its bytes.
      final ext = _extensionFor(at, type) ?? _extensionOfBytes(first);
      if (ext == null) {
        appLogger.d('Video download: no video at $at (type "$type")');
        throw const VideoDownloadException(VideoDownloadProblem.notVideo);
      }
      return PreparedVideo(
        source: at,
        choices: [VideoChoice(label: '', track: TrackRef.file(at), estimatedBytes: response.contentLength)],
        headers: headers,
        title: title,
        extension: ext,
        innerUrls: {at.toString()},
      );
    } on VideoDownloadException {
      rethrow;
    } on Exception catch (e) {
      throw VideoDownloadException(VideoDownloadProblem.unreachable, '$e');
    } finally {
      client.close();
    }
  }

  static Future<String> _readText(Stream<List<int>> stream) async {
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in stream) {
      bytes.add(chunk);
      // Playlists are small; anything this big isn't one.
      if (bytes.length > 16 * 1024 * 1024) throw const VideoDownloadException(VideoDownloadProblem.notVideo);
    }
    return utf8.decode(bytes.takeBytes(), allowMalformed: true);
  }

  /// The container by its first bytes (MP4/MOV, Matroska/WebM, MPEG-TS).
  static String? _extensionOfBytes(Uint8List b) {
    if (b.length >= 12 && String.fromCharCodes(b.sublist(4, 8)) == 'ftyp') return 'mp4';
    if (b.length >= 4 && b[0] == 0x1A && b[1] == 0x45 && b[2] == 0xDF && b[3] == 0xA3) return 'mkv';
    if (b.length >= 189 && b[0] == 0x47 && b[188] == 0x47) return 'ts';
    return null;
  }

  static String? _extensionFor(Uri uri, String type) {
    final path = uri.path.toLowerCase();
    for (final ext in const ['mp4', 'm4v', 'webm', 'mkv', 'mov', 'ts']) {
      if (path.endsWith('.$ext')) return ext == 'm4v' ? 'mp4' : ext;
    }
    if (type.contains('video/mp4')) return 'mp4';
    if (type.contains('video/webm')) return 'webm';
    if (type.contains('matroska')) return 'mkv';
    if (type.contains('quicktime')) return 'mov';
    if (type.contains('mp2t')) return 'ts';
    if (type.startsWith('video/')) return 'mp4';
    return null;
  }

  /// "Deutsch", "English (AD)", or the language code.
  static String _trackLabel(String? name, String? language, int index) {
    final n = name?.trim();
    if (n != null && n.isNotEmpty) return n;
    final l = language?.trim();
    if (l != null && l.isNotEmpty) return l;
    return '${index + 1}';
  }

  Future<PreparedVideo> _prepareHls(
    HlsPlaylist playlist,
    Uri url,
    Map<String, String> headers,
    String title,
    http.Client client,
  ) async {
    Future<HlsMedia> media(Uri u) async {
      final (text, at) = await _getText(client, u, headers);
      final parsed = HlsPlaylist.parse(text, at);
      if (parsed is! HlsMedia) throw const VideoDownloadException(VideoDownloadProblem.notVideo);
      return parsed;
    }

    void check(HlsMedia m) {
      if (m.isProtected) throw const VideoDownloadException(VideoDownloadProblem.protected);
      if (!m.ended) throw const VideoDownloadException(VideoDownloadProblem.live);
      if (m.segments.isEmpty) throw const VideoDownloadException(VideoDownloadProblem.notVideo);
    }

    switch (playlist) {
      case final HlsMedia single:
        check(single);
        return PreparedVideo(
          source: url,
          choices: [VideoChoice(label: '', track: TrackRef.hls(url))],
          headers: headers,
          title: title,
          extension: single.isFragmentedMp4 ? 'mp4' : 'ts',
          duration: single.duration,
          innerUrls: {url.toString()},
        );
      case final HlsMaster master:
        final pictures = master.variants.where((v) => !v.isAudioOnly).toList();
        if (pictures.isEmpty) throw const VideoDownloadException(VideoDownloadProblem.notVideo);
        // The best quality's pieces stand for all: protection, live, length.
        final best = await media(pictures.first.uri);
        check(best);
        final seconds = best.duration;
        final audioRenditions = master.renditions.where((r) => r.type == 'AUDIO').toList();
        final subtitleRenditions = master.renditions.where((r) => r.type == 'SUBTITLES').toList();
        return PreparedVideo(
          source: url,
          choices: [
            for (final v in pictures)
              VideoChoice(
                label: v.label,
                track: TrackRef.hls(v.uri),
                estimatedBytes: v.bandwidth == null || seconds <= 0 ? null : (v.bandwidth! * seconds / 8).round(),
                audioGroup: v.audioGroup,
                separateAudio: master.hasSeparateAudio(v),
                codec: videoCodecName(v.codecs),
              ),
          ],
          audios: [
            for (final (i, r) in audioRenditions.indexed)
              AudioChoice(
                label: _trackLabel(r.name, r.language, i),
                track: TrackRef.hls(r.uri),
                language: r.language,
                group: r.group,
                isDefault: r.isDefault,
              ),
          ],
          subtitles: [
            for (final (i, r) in subtitleRenditions.indexed)
              SubtitleChoice(
                label: _trackLabel(r.name, r.language, i),
                track: TrackRef.hls(r.uri),
                language: r.language,
                forced: r.forced,
              ),
          ],
          headers: headers,
          title: title,
          extension: best.isFragmentedMp4 ? 'mp4' : 'ts',
          duration: seconds,
          innerUrls: {
            url.toString(),
            for (final v in master.variants) v.uri.toString(),
            for (final r in master.renditions) r.uri.toString(),
          },
        );
    }
  }

  PreparedVideo _prepareDash(String text, Uri url, Map<String, String> headers, String title) {
    final mpd = DashManifest.parse(text, url);
    if (mpd == null) throw const VideoDownloadException(VideoDownloadProblem.notVideo);
    if (mpd.isLive) throw const VideoDownloadException(VideoDownloadProblem.live);
    if (mpd.isProtected) throw const VideoDownloadException(VideoDownloadProblem.protected);

    final videos = mpd.videos.toList()
      ..sort((a, b) {
        final h = (b.height ?? 0).compareTo(a.height ?? 0);
        if (h != 0) return h;
        final c = videoCodecRank(a.codecs).compareTo(videoCodecRank(b.codecs));
        return c != 0 ? c : (b.bandwidth ?? 0).compareTo(a.bandwidth ?? 0);
      });
    final seenHeights = <int?>{};
    final pictures = [
      for (final v in videos)
        if (v.height == null || seenHeights.add(v.height)) v,
    ];
    if (pictures.isEmpty) throw const VideoDownloadException(VideoDownloadProblem.notVideo);
    // Addressing this parser doesn't know shows up here, not mid-download.
    try {
      pictures.first.segments();
    } on FormatException {
      throw const VideoDownloadException(VideoDownloadProblem.notVideo);
    }

    // Per language (and name), the best sound; AAC where there is one.
    final audiosByKey = <String, DashRepresentation>{};
    final sounds = mpd.audios.toList()
      ..sort((a, b) {
        final c = audioCodecRank(a.codecs).compareTo(audioCodecRank(b.codecs));
        return c != 0 ? c : (b.bandwidth ?? 0).compareTo(a.bandwidth ?? 0);
      });
    for (final a in sounds) {
      audiosByKey.putIfAbsent('${a.language}|${a.label}|${a.roles.join(',')}', () => a);
    }
    final audios = audiosByKey.values.toList();
    final seconds = mpd.duration;
    int? estimate(int? bandwidth) => bandwidth == null || seconds <= 0 ? null : (bandwidth * seconds / 8).round();
    final bestAudio = audios.firstOrNull?.bandwidth ?? 0;

    return PreparedVideo(
      source: url,
      choices: [
        for (final v in pictures)
          VideoChoice(
            label: v.qualityLabel,
            track: TrackRef.dash(url, v.id),
            estimatedBytes: estimate(v.bandwidth == null ? null : v.bandwidth! + bestAudio),
            separateAudio: audios.isNotEmpty,
            codec: videoCodecName(v.codecs),
          ),
      ],
      audios: [
        for (final (i, a) in audios.indexed)
          AudioChoice(
            label: _trackLabel(a.label, a.language, i) + (a.roles.contains('description') ? ' (AD)' : ''),
            track: TrackRef.dash(url, a.id),
            language: a.language,
            isDefault: a.roles.contains('main') || i == 0,
            estimatedBytes: estimate(a.bandwidth),
          ),
      ],
      subtitles: [
        for (final (i, s) in mpd.texts.indexed)
          SubtitleChoice(
            label: _trackLabel(s.label, s.language, i),
            track: TrackRef.dash(url, s.id),
            language: s.language,
            forced: s.roles.contains('forced-subtitle'),
          ),
      ],
      headers: headers,
      title: title,
      extension: pictures.first.extension,
      duration: seconds,
      innerUrls: {url.toString()},
    );
  }

  // ---- Downloads ----

  /// Starts downloading [selection] of [video]; it shows in the browser's
  /// list. [mayFetchFfmpeg]: Windows may download ffmpeg to join the files.
  /// [convert]: other formats become H.264 with AAC afterwards (Windows).
  Future<void> start(
    PreparedVideo video,
    VideoSelection selection, {
    bool mayFetchFfmpeg = true,
    bool convert = false,
  }) async {
    await restore();
    final id = _nextId--;
    final dir = await _workDir();
    final stamp = '${-id}_${DateTime.now().millisecondsSinceEpoch}';
    String part(String what) => '${dir.path}${Platform.pathSeparator}$stamp.$what.part';
    final needsJoin = selection.audio != null || video.extension == 'ts';
    final ext = needsJoin ? 'mp4' : video.extension;
    final name = cleanVideoFileName(
      video.title,
      selection.video.label,
      ext,
      host: Uri.tryParse(video.headers['Referer'] ?? '')?.host,
    );
    final jobs = [
      _Job(kind: _JobKind.video, track: selection.video.track, path: part('v'), extension: video.extension),
      if (selection.audio case final audio?)
        _Job(kind: _JobKind.audio, track: audio.track, path: part('a'), extension: 'm4a', language: audio.language),
      for (final (i, s) in selection.subtitles.indexed)
        _Job(
          kind: _JobKind.subtitle,
          track: s.track,
          path: part('s$i'),
          extension: 'vtt',
          language: s.language,
          forced: s.forced,
        ),
    ];
    final estimate = (selection.video.estimatedBytes ?? 0) + (selection.audio?.estimatedBytes ?? 0);
    final download = BrowserDownload(
      id,
      url: video.source.toString(),
      path: jobs.first.path,
      name: name,
      mime: _mimeFor(ext),
    )..total = estimate;
    final task = _Task(this, download, video.headers, jobs, mayFetchFfmpeg: mayFetchFfmpeg, convert: convert);
    _tasks[id] = task;
    BrowserController.instance.addVideoDownload(download);
    unawaited(task.run());
    _save();
  }

  /// Fork: saves a YouTube video with yt-dlp (Windows); it shows in the
  /// browser's downloads list like a page video.
  Future<void> startYouTube({
    required String videoId,
    required String title,
    required YouTubeDownloadQuality quality,
    bool mayFetchFfmpeg = true,
  }) async {
    await restore();
    final id = _nextId--;
    final dir = await _workDir();
    final stamp = '${-id}_${DateTime.now().millisecondsSinceEpoch}';
    final canJoin = await FfmpegTool.find() != null || mayFetchFfmpeg;
    final format = canJoin ? quality.format : quality.singleFileFormat;
    final label = switch (quality) {
      YouTubeDownloadQuality.best => '',
      YouTubeDownloadQuality.p1080 => '1080p',
      YouTubeDownloadQuality.p720 => '720p',
      YouTubeDownloadQuality.audio => '',
    };
    final job = _Job(
      kind: _JobKind.video,
      track: TrackRef.ytdlp(Uri.https('www.youtube.com', '/watch', {'v': videoId}), format),
      path: '${dir.path}${Platform.pathSeparator}$stamp.v.part',
      extension: quality.extension,
    );
    final download = BrowserDownload(
      id,
      url: job.track.url.toString(),
      path: job.path,
      name: cleanVideoFileName(title, label, quality.extension),
      mime: _mimeFor(quality.extension),
    );
    final task = _Task(this, download, const {}, [job], mayFetchFfmpeg: mayFetchFfmpeg);
    _tasks[id] = task;
    BrowserController.instance.addVideoDownload(download);
    unawaited(task.run());
    _save();
  }

  /// Brings back downloads the app was closed during: those that were
  /// running continue, paused ones stay paused. Parts no download needs
  /// any more are removed.
  Future<void> restore() => _restored ??= _restore();

  Future<void> _restore() async {
    final keep = <String>{};
    try {
      final raw = await JsonStore.read(_storeKey);
      final list = raw == null ? const [] : jsonDecode(raw) as List;
      for (final m in list.whereType<Map<String, dynamic>>().toList().reversed) {
        final task = _Task.fromJson(this, m);
        if (task == null) continue;
        keep.addAll(task.jobs.map((j) => j.path));
        _tasks[task.download.id] = task;
        if (task.download.id <= _nextId) _nextId = task.download.id - 1;
        BrowserController.instance.addVideoDownload(task.download);
        if (m['running'] == true) unawaited(task.run());
      }
    } catch (e) {
      appLogger.w('Restoring video downloads failed', error: e);
    }
    try {
      final dir = await _workDir();
      await for (final f in dir.list()) {
        if (f is File && !keep.contains(f.path)) await f.delete().catchError((_) => f);
      }
    } catch (_) {}
    _save();
  }

  Timer? _saveTimer;

  /// Writes the unfinished downloads (soon; [now] at once).
  void _save({bool now = false}) {
    _saveTimer?.cancel();
    if (!now) {
      _saveTimer = Timer(const Duration(seconds: 2), () => _save(now: true));
      return;
    }
    _saveTimer = null;
    final list = [for (final t in _tasks.values) t.toJson()];
    unawaited(JsonStore.write(_storeKey, jsonEncode(list)).catchError((Object _) {}));
  }

  Future<void> pause(int id) async {
    _tasks[id]?.pause();
    _save(now: true);
  }

  Future<void> resume(int id) async {
    final task = _tasks[id];
    if (task == null || task.download.state != BrowserDownloadState.paused) return;
    unawaited(task.run());
    _save(now: true);
  }

  Future<void> cancel(int id) async {
    final task = _tasks.remove(id);
    if (task == null) return;
    _save(now: true);
    await task.cancel();
  }

  /// Opens a finished video: Windows in the app's player is done by the
  /// caller; Android hands it to the app chosen for videos.
  Future<bool> open(BrowserDownload d) => BrowserNative.instance.openVideo(d.path, d.mime ?? 'video/*');

  /// Unfinished parts live with the app's data (kept across restarts).
  static Future<Directory> _workDir() async {
    final dir = Directory('${(await getApplicationSupportDirectory()).path}${Platform.pathSeparator}video_downloads');
    if (!await dir.exists()) await dir.create(recursive: true);
    // Parts from versions that kept them in the temporary folder.
    unawaited(() async {
      try {
        final old = Directory('${(await getTemporaryDirectory()).path}${Platform.pathSeparator}plezy_video_downloads');
        if (await old.exists()) await old.delete(recursive: true);
      } catch (_) {}
    }());
    return dir;
  }

  static String _mimeFor(String ext) => switch (ext) {
    'mp4' => 'video/mp4',
    'm4a' => 'audio/mp4',
    'webm' => 'video/webm',
    'mkv' => 'video/x-matroska',
    'mov' => 'video/quicktime',
    'ts' => 'video/mp2t',
    _ => 'video/*',
  };

  /// Moves the finished [main] file into place, with [extras] (subtitles,
  /// a separate sound file) next to it under the same name plus their
  /// suffix, in [folder] (empty: the Windows Downloads folder). Returns
  /// where the main file is now.
  static Future<String> _finish(
    File main,
    String name,
    String mime,
    List<({File file, String suffix, String mime})> extras, {
    required String folder,
  }) async {
    if (Platform.isAndroid) {
      return BrowserNative.instance.saveVideo(
        main.path,
        name,
        mime,
        extras: [for (final e in extras) (path: e.file.path, suffix: e.suffix, mime: e.mime)],
      );
    }
    final dir = folder.isNotEmpty
        ? Directory(folder)
        : (await getDownloadsDirectory()) ?? await getTemporaryDirectory();
    if (!await dir.exists()) await dir.create(recursive: true);
    final dot = name.lastIndexOf('.');
    final base = dot < 0 ? name : name.substring(0, dot);
    final ext = dot < 0 ? '' : name.substring(dot);
    String at(String file) => '${dir.path}${Platform.pathSeparator}$file';
    // One free name for the video and everything next to it.
    var chosen = base;
    for (
      var n = 2;
      await File(at('$chosen$ext')).exists() || await _anyExists([for (final e in extras) at('$chosen${e.suffix}')]);
      n++
    ) {
      chosen = '$base ($n)';
    }
    final target = at('$chosen$ext');
    await _move(main, target);
    for (final e in extras) {
      await _move(e.file, at('$chosen${e.suffix}'));
    }
    return target;
  }

  static Future<bool> _anyExists(List<String> paths) async {
    for (final p in paths) {
      if (await File(p).exists()) return true;
    }
    return false;
  }

  static Future<void> _move(File from, String to) async {
    try {
      await from.rename(to);
    } on FileSystemException {
      // Another drive: copy, then remove the part.
      await from.copy(to);
      await from.delete();
    }
    // Fork: marked as downloaded from the internet, like the browser's own
    // downloads (Windows then checks the file before it runs).
    if (Platform.isWindows) {
      try {
        await File('$to:Zone.Identifier').writeAsString('[ZoneTransfer]\r\nZoneId=3\r\n');
      } catch (_) {}
    }
  }

  void _changed() => BrowserController.instance.videoDownloadChanged();
}

/// A file name from the page title: the site's name and clutter removed
/// ("Clip title | Site" → "Clip title" when [host] is that site's), the
/// quality added.
String cleanVideoFileName(String title, String label, String ext, {String? host}) {
  // "(3) Title": an unread count.
  var base = title.replaceAll(RegExp(r'\s+'), ' ').trim().replaceFirst(RegExp(r'^\(\d+\)\s*'), '');
  // The site's name as the first or last part ("Title | Site", "Site - Title").
  final site = _siteName(host);
  if (site != null) {
    final parts = base.split(RegExp(r'\s+[-–—·|]\s+'));
    String letters(String s) => s.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
    bool isSite(String part) {
      final p = letters(part);
      return p.length >= 3 && p.length <= site.length + 12 && (p.contains(site) || site.contains(p));
    }

    if (parts.length > 1 && isSite(parts.last)) parts.removeLast();
    if (parts.length > 1 && isSite(parts.first)) parts.removeAt(0);
    base = parts.join(' - ').trim();
  }
  base = base.replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), ' ').replaceAll(RegExp(r'\s+'), ' ').trim();
  if (base.length > 120) base = base.substring(0, 120).trim();
  if (base.isEmpty) base = 'video';
  return label.isEmpty || label.contains('kbit') ? '$base.$ext' : '$base ($label).$ext';
}

/// "vimeo" for "player.vimeo.com", "bbc" for "www.bbc.co.uk".
String? _siteName(String? host) {
  if (host == null || host.isEmpty) return null;
  final labels = host.toLowerCase().split('.').where((l) => l.isNotEmpty).toList();
  if (labels.length < 2) return labels.firstOrNull;
  // Second-level country domains (co.uk, com.au).
  final short = labels.length >= 3 && labels[labels.length - 2].length <= 3 && labels.last.length == 2;
  final name = labels[labels.length - (short ? 3 : 2)];
  return name.length < 3 ? null : name;
}

enum _JobKind { video, audio, subtitle }

/// One track of a download: its pieces go into [path].
class _Job {
  _Job({
    required this.kind,
    required this.track,
    required this.path,
    required this.extension,
    this.language,
    this.forced = false,
    this.done = false,
    this.written = 0,
    this.partBytes = 0,
  });

  final _JobKind kind;
  final TrackRef track;
  final String path;

  /// Container of the pieces (set once they are known).
  String extension;
  final String? language;
  final bool forced;
  bool done;

  /// Pieces written, and the bytes of [path] that hold them.
  int written;
  int partBytes;

  /// Share of the progress bar.
  double get weight => switch (kind) {
    _JobKind.video => 1,
    _JobKind.audio => 0.2,
    _JobKind.subtitle => 0.02,
  };

  File get file => File(path);

  Map<String, dynamic> toJson() => {
    'kind': kind.name,
    'track': track.toJson(),
    'path': path,
    'ext': extension,
    'lang': ?language,
    'forced': forced,
    'done': done,
    'written': written,
    'partBytes': partBytes,
  };

  static _Job? fromJson(Object? json) {
    if (json is! Map) return null;
    final kind = _JobKind.values.where((k) => k.name == json['kind']).firstOrNull;
    final track = TrackRef.fromJson(json['track']);
    final path = json['path'];
    if (kind == null || track == null || path is! String) return null;
    return _Job(
      kind: kind,
      track: track,
      path: path,
      extension: json['ext'] as String? ?? 'mp4',
      language: json['lang'] as String?,
      forced: json['forced'] == true,
      done: json['done'] == true,
      written: (json['written'] as int?) ?? 0,
      partBytes: (json['partBytes'] as int?) ?? 0,
    );
  }
}

/// One download's work; [run] again after [pause] continues where it stopped.
class _Task {
  _Task(this.owner, this.download, this.headers, this.jobs, {this.mayFetchFfmpeg = true, this.convert = false});

  final VideoDownloader owner;
  final BrowserDownload download;
  final Map<String, String> headers;
  final List<_Job> jobs;
  final bool mayFetchFfmpeg;

  /// Page videos in other formats become H.264 with AAC when done.
  final bool convert;

  http.Client? _client;
  bool _stopped = false;
  bool _cancelled = false;
  bool _running = false;
  bool _runAgain = false;

  final Map<Uri, Uint8List> _keys = {};
  final Map<HlsInit, Uint8List> _inits = {};

  Timer? _notify;

  /// Progress of the job running now, 0..1.
  double _jobFraction = 0;

  Map<String, dynamic> toJson() => {
    'v': 2,
    'id': download.id,
    'path': download.path,
    'url': download.url,
    'name': download.name,
    'mime': download.mime,
    'total': download.total,
    'received': download.received,
    'fraction': download.fraction,
    'running': download.state == BrowserDownloadState.running,
    'headers': headers,
    'ffmpeg': mayFetchFfmpeg,
    'convert': convert,
    'jobs': [for (final j in jobs) j.toJson()],
  };

  static _Task? fromJson(VideoDownloader owner, Map<String, dynamic> m) {
    final id = m['id'];
    final path = m['path'];
    if (id is! int || id >= 0 || path is! String) return null;
    final headers = {for (final e in ((m['headers'] as Map?) ?? const {}).entries) '${e.key}': '${e.value}'};
    var jobs = [for (final j in (m['jobs'] as List?) ?? const []) _Job.fromJson(j)].nonNulls.toList();
    // Downloads saved by 1.5 and earlier: one picture track.
    if (m['v'] != 2) {
      final url = Uri.tryParse(m['url'] as String? ?? '');
      if (url == null) return null;
      jobs = [
        _Job(
          kind: _JobKind.video,
          track: m['isHls'] == true ? TrackRef.hls(url) : TrackRef.file(url),
          path: path,
          extension: m['ext'] as String? ?? 'mp4',
          written: (m['written'] as int?) ?? 0,
          partBytes: (m['partBytes'] as int?) ?? 0,
        ),
      ];
    }
    if (jobs.isEmpty) return null;
    final download =
        BrowserDownload(
            id,
            url: m['url'] as String? ?? '',
            path: path,
            name: m['name'] as String?,
            mime: m['mime'] as String?,
          )
          ..total = (m['total'] as int?) ?? 0
          ..received = (m['received'] as int?) ?? 0
          ..fraction = (m['fraction'] as num?)?.toDouble()
          ..state = BrowserDownloadState.paused;
    return _Task(owner, download, headers, jobs, mayFetchFfmpeg: m['ffmpeg'] != false, convert: m['convert'] == true);
  }

  void _changed() {
    _notify ??= Timer(const Duration(milliseconds: 250), () {
      _notify = null;
      owner._changed();
    });
  }

  void _progress() {
    final all = jobs.fold<double>(0, (sum, j) => sum + j.weight);
    var done = 0.0;
    for (final j in jobs) {
      if (j.done) {
        done += j.weight;
      } else {
        done += j.weight * _jobFraction;
        break;
      }
    }
    // The last few percent are for joining.
    download.fraction = all == 0 ? null : (done / all * 0.97).clamp(0.0, 0.97);
    _changed();
    owner._save();
  }

  Future<void> run() async {
    if (_cancelled) return;
    if (_running) {
      // Resumed before the pause took hold: on again once it did.
      if (_stopped) {
        _runAgain = true;
        download.state = BrowserDownloadState.running;
        owner._changed();
      }
      return;
    }
    _running = true;
    _runAgain = false;
    _stopped = false;
    final client = _client = http.Client();
    download
      ..state = BrowserDownloadState.running
      ..note = null;
    owner._changed();
    try {
      for (final job in jobs) {
        if (job.done) continue;
        _jobFraction = 0;
        if (job.track.type == 'ytdlp') {
          await _runYtDlp(job);
        } else if (job.track.isFile) {
          await _runFile(client, job);
        } else {
          await _runSegments(client, job);
        }
        if (_stopped) return;
        job.done = true;
        owner._save(now: true);
      }
      if (_stopped) return;
      if (!await _finishAll() || _cancelled) return;
      owner._tasks.remove(download.id);
      owner._save(now: true);
      appLogger.d('Video download done: ${download.fileName}');
    } catch (e) {
      if (_stopped) return;
      appLogger.w('Video download failed: ${download.fileName}', error: e);
      download
        ..state = BrowserDownloadState.failed
        ..note = null;
      owner._tasks.remove(download.id);
      owner._save(now: true);
      await _deleteParts();
    } finally {
      _running = false;
      client.close();
      _notify?.cancel();
      _notify = null;
      owner._changed();
      if (_runAgain && download.state == BrowserDownloadState.running) unawaited(run());
    }
  }

  Future<void> _deleteParts() async {
    for (final j in jobs) {
      await j.file.delete().catchError((_) => j.file);
      // yt-dlp's own pieces next to it.
      if (j.track.type == 'ytdlp') await _deleteYtDlpPieces(j);
    }
  }

  // ---- YouTube (yt-dlp) ----

  Process? _process;

  /// yt-dlp writes `<stamp>.yt.<ext>` (and `.part` / format pieces while
  /// working) next to the job's part.
  String _ytBase(_Job job) => job.path.replaceFirst(RegExp(r'\.v\.part$'), '.yt');

  Future<void> _deleteYtDlpPieces(_Job job) async {
    final base = _ytBase(job);
    final dir = File(base).parent;
    final name = base.split(RegExp(r'[\\/]')).last;
    try {
      await for (final f in dir.list()) {
        if (f is File && f.uri.pathSegments.last.startsWith(name)) await f.delete().catchError((_) => f);
      }
    } catch (_) {}
  }

  Future<void> _runYtDlp(_Job job) async {
    download.note = null;
    final ytdlp = await YtDlpTool.ensure(
      onProgress: (f) {
        download.note = RetroStrings.videoFetchingYtDlp;
        download.fraction = f * 0.05;
        _changed();
      },
    );
    String? ffmpeg = await FfmpegTool.find();
    if (ffmpeg == null && mayFetchFfmpeg) {
      download.note = RetroStrings.videoFetchingJoinTool;
      _changed();
      try {
        ffmpeg = await FfmpegTool.install(
          onProgress: (f) {
            download.fraction = 0.05 + f * 0.05;
            _changed();
          },
        );
      } catch (e) {
        appLogger.w('ffmpeg download failed', error: e);
      }
    }
    download.note = null;
    if (_stopped) return;
    final format = ffmpeg == null && job.track.representation!.contains('+')
        ? (job.extension == 'm4a' ? 'ba[ext=m4a]/ba' : 'b')
        : job.track.representation!;
    final base = _ytBase(job);
    final args = [
      job.track.url.toString(),
      '-f', format, //
      '--no-playlist',
      '--newline',
      '--no-mtime',
      '--no-colors',
      '-o', '$base.%(ext)s',
      if (job.extension != 'm4a') ...['--merge-output-format', 'mp4'],
      if (ffmpeg != null) ...['--ffmpeg-location', ffmpeg],
      '--progress-template',
      'download:PLEZY %(progress.downloaded_bytes)s %(progress.total_bytes)s %(progress.total_bytes_estimate)s',
    ];
    final process = _process = await Process.start(ytdlp, args);
    if (_stopped) unawaited(_killProcess());
    // Picture and sound come one after the other; each restarts at 0.
    var stage = 0;
    var lastFraction = 0.0;
    final errors = StringBuffer();
    final out = process.stdout.transform(const SystemEncoding().decoder).transform(const LineSplitter()).listen((line) {
      if (!line.startsWith('PLEZY ')) return;
      final parts = line.split(' ');
      final done = int.tryParse(parts.elementAtOrNull(1) ?? '') ?? 0;
      final total =
          int.tryParse(parts.elementAtOrNull(2) ?? '') ?? double.tryParse(parts.elementAtOrNull(3) ?? '')?.round() ?? 0;
      if (total <= 0) return;
      final f = (done / total).clamp(0.0, 1.0);
      if (f + 0.2 < lastFraction) stage++;
      lastFraction = f;
      download.received = done;
      // The picture is most of it; the sound and joining the rest.
      _jobFraction = (stage == 0 ? f * 0.85 : 0.85 + f * 0.1).clamp(0.0, 0.95);
      _progress();
    });
    final err = process.stderr.transform(const SystemEncoding().decoder).listen(errors.write);
    final code = await process.exitCode;
    await out.cancel();
    await err.cancel();
    _process = null;
    if (_stopped) return;
    if (code != 0) throw ProcessException(ytdlp, const [], errors.toString().trim(), code);
    // The finished file: <base>.<ext> without a .part.
    final name = base.split(RegExp(r'[\\/]')).last;
    File? result;
    await for (final f in File(base).parent.list()) {
      final file = f.uri.pathSegments.last;
      if (f is File && file.startsWith('$name.') && !file.endsWith('.part') && !file.endsWith('.ytdl')) {
        result = f;
        break;
      }
    }
    if (result == null) throw const FileSystemException('yt-dlp left no file');
    job.extension = result.path.split('.').last;
    await result.rename(job.path);
  }

  /// Ends yt-dlp with everything it started: yt-dlp.exe runs itself once
  /// more as a second process, which would go on downloading.
  Future<void> _killProcess() async {
    final process = _process;
    if (process == null) return;
    if (Platform.isWindows) {
      try {
        final result = await Process.run('taskkill', ['/PID', '${process.pid}', '/T', '/F']);
        if (result.exitCode == 0) return;
      } catch (_) {}
    }
    process.kill();
  }

  void pause() {
    if (!_running) return;
    _stopped = true;
    _runAgain = false;
    _client?.close();
    unawaited(_killProcess());
    download.state = BrowserDownloadState.paused;
    owner._changed();
  }

  Future<void> cancel() async {
    _cancelled = true;
    _stopped = true;
    _client?.close();
    BrowserController.instance.removeVideoDownload(download);
    await _killProcess();
    // Give a running write a moment to let go of the file.
    await Future<void>.delayed(const Duration(milliseconds: 300));
    await _deleteParts();
  }

  // ---- Joining and saving ----

  /// False when it was paused or cancelled before the video was ready.
  Future<bool> _finishAll() async {
    final video = jobs.firstWhere((j) => j.kind == _JobKind.video);
    final audio = jobs.where((j) => j.kind == _JobKind.audio).firstOrNull;
    final subtitles = jobs.where((j) => j.kind == _JobKind.subtitle).toList();
    final extras = <({File file, String suffix, String mime})>[];
    var name = download.fileName;
    final dot = name.lastIndexOf('.');
    final base = dot < 0 ? name : name.substring(0, dot);

    File main = video.file;
    var mainExt = video.extension;
    final join = audio != null || video.extension == 'ts';
    if (join || convert) {
      if (Platform.isWindows && await VideoMuxer.needsDownload && mayFetchFfmpeg) {
        download.note = RetroStrings.videoFetchingJoinTool;
        _changed();
        try {
          await FfmpegTool.install(
            onProgress: (f) {
              download.fraction = 0.97 * f;
              _changed();
            },
          );
        } catch (e) {
          appLogger.w('ffmpeg download failed', error: e);
        }
      }
      final output = video.path.replaceFirst(RegExp(r'\.v\.part$'), '.joined');
      File? joined;
      // Paused while ffmpeg was fetched.
      if (convert && _stopped) {
        download.note = null;
        return false;
      }
      if (convert) {
        joined = await VideoMuxer.convert(
          video: video.path,
          audio: audio?.path,
          output: output,
          extension: video.extension,
          isStopped: () => _stopped,
          onStart: (process) {
            _process = process;
            download.note = RetroStrings.videoConverting;
            if (_stopped) unawaited(_killProcess());
          },
          onProgress: (f) {
            download.fraction = f;
            _changed();
          },
        );
        _process = null;
        // Paused: the parts stay, converting starts over on resume.
        if (joined == null && _stopped) {
          download.note = null;
          return false;
        }
      }
      if (joined == null && join) {
        download.note = RetroStrings.videoJoining;
        download.fraction = 0.98;
        _changed();
        joined = await VideoMuxer.mux(video: video.path, audio: audio?.path, output: output);
      }
      if (_cancelled) {
        await joined?.delete().catchError((_) => joined!);
        return false;
      }
      if (joined != null) {
        main = joined;
        mainExt = joined.path.split('.').last;
        await video.file.delete().catchError((_) => video.file);
        if (audio != null) await audio.file.delete().catchError((_) => audio.file);
      } else if (audio != null) {
        // Couldn't join: the sound is saved next to the picture.
        extras.add((
          file: audio.file,
          suffix: '.audio.${audio.extension}',
          mime: VideoDownloader._mimeFor(audio.extension),
        ));
      }
    }
    name = '$base.$mainExt';

    final usedSuffixes = <String>{};
    for (final s in subtitles) {
      final srt = File(s.path.replaceFirst(RegExp(r'\.part$'), '.srt'));
      try {
        await srt.writeAsString(webVttToSrt(await s.file.readAsString()));
        await s.file.delete().catchError((_) => s.file);
      } catch (e) {
        appLogger.d('Subtitle conversion failed', error: e);
        continue;
      }
      final lang = (s.language ?? '').replaceAll(RegExp(r'[^A-Za-z0-9-]'), '');
      var suffix = '.${lang.isEmpty ? 'sub' : lang}${s.forced ? '.forced' : ''}';
      for (var n = 2; !usedSuffixes.add(suffix); n++) {
        suffix = '$suffix$n';
      }
      extras.add((file: srt, suffix: '$suffix.srt', mime: 'application/x-subrip'));
    }

    final mime = VideoDownloader._mimeFor(mainExt);
    // Page videos can have a folder of their own.
    final settings = BrowserSettings.instance;
    final ownFolder = video.track.type != 'ytdlp' && settings.videoFolder.isNotEmpty;
    final location = await VideoDownloader._finish(
      main,
      name,
      mime,
      extras,
      folder: ownFolder ? settings.videoFolder : settings.downloadFolder,
    );
    download
      ..path = location
      ..name = Platform.isAndroid ? name : null
      ..mime = mime
      ..fraction = null
      ..note = null
      ..total = download.received
      ..state = BrowserDownloadState.completed;
    return true;
  }

  // ---- Plain file ----

  Future<void> _runFile(http.Client client, _Job job, {Uri? url}) async {
    final part = job.file;
    var have = await part.exists() ? await part.length() : 0;
    final before = download.received - have;
    final response = (await _send(client, url ?? job.track.url, {
      ...headers,
      if (have > 0) 'Range': 'bytes=$have-',
    })).$1;
    // Everything was there already, only not marked as done.
    if (response.statusCode == 416 && response.headers['content-range'] == 'bytes */$have') {
      await response.stream.drain<void>().catchError((_) {});
      return;
    }
    if (response.statusCode >= 400) throw HttpException('HTTP ${response.statusCode}');
    // 200 to a range request: the server starts over, so do we.
    final append = have > 0 && response.statusCode == 206;
    if (!append) have = 0;
    final length = response.contentLength;
    final total = length == null ? null : have + length;
    if (total != null && job.kind == _JobKind.video && jobs.length == 1) download.total = total;
    download.received = (before < 0 ? 0 : before) + have;
    final sink = part.openWrite(mode: append ? FileMode.append : FileMode.write);
    var got = have;
    try {
      await for (final chunk in response.stream) {
        if (_stopped) break;
        sink.add(chunk);
        got += chunk.length;
        download.received += chunk.length;
        download.fetched += chunk.length;
        if (total != null && total > 0) _jobFraction = got / total;
        _progress();
      }
    } finally {
      await sink.flush();
      await sink.close();
    }
    if (_stopped) return;
    if (total != null && got < total) throw const HttpException('Download incomplete');
  }

  // ---- HLS and DASH pieces ----

  /// GET that counts the bytes as they arrive (for the speed).
  Future<({int statusCode, Uint8List bytes})> _load(http.Client client, Uri uri, Map<String, String> headers) async {
    final response = await client.send(http.Request('GET', uri)..headers.addAll(headers));
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in response.stream) {
      bytes.add(chunk);
      download.fetched += chunk.length;
    }
    return (statusCode: response.statusCode, bytes: bytes.takeBytes());
  }

  Future<Uint8List> _get(http.Client client, Uri uri, {HlsRange? range}) async {
    Object? last;
    for (var attempt = 0; attempt < 4; attempt++) {
      if (_stopped) throw const _Stopped();
      try {
        final h = {...headers, if (range != null) 'Range': range.header};
        final response = await _load(client, uri, h).timeout(const Duration(seconds: 45));
        if (response.statusCode < 400) {
          final bytes = response.bytes;
          // A server that ignores ranges sends the whole file every time.
          if (range != null && response.statusCode == 200 && bytes.length > range.length) {
            return bytes.sublist(range.offset, range.offset + range.length);
          }
          return bytes;
        }
        last = HttpException('HTTP ${response.statusCode}', uri: uri);
      } catch (e) {
        if (_stopped) throw const _Stopped();
        last = e;
      }
      await Future<void>.delayed(Duration(seconds: 1 << attempt));
    }
    throw last ?? HttpException('Failed', uri: uri);
  }

  Future<Uint8List> _decrypt(http.Client client, HlsSegment s, Uint8List data) async {
    final key = s.key;
    if (key == null || key.isNone) return data;
    final keyBytes = _keys[key.uri!] ??= await _get(client, key.uri!);
    final iv = key.iv ?? (Uint8List(16)..buffer.asByteData().setUint64(8, s.sequence));
    final aes = AesCbc.with128bits(macAlgorithm: MacAlgorithm.empty);
    final clear = await aes.decrypt(
      SecretBox(data, nonce: iv, mac: Mac.empty),
      secretKey: SecretKey(keyBytes),
    );
    return Uint8List.fromList(clear);
  }

  /// The pieces of [job]'s track, read again from the server (playlists and
  /// manifests are small; addresses may carry tokens that expire).
  Future<List<HlsSegment>> _segmentsOf(http.Client client, _Job job) async {
    final (text, at) = await _getText(client, job.track.url, headers);
    if (job.track.type == 'dash') {
      final mpd = DashManifest.parse(text, at);
      final rep = mpd?.byId(job.track.representation ?? '');
      if (rep == null) throw const HttpException('Stream no longer in the manifest');
      if (job.kind != _JobKind.subtitle) {
        job.extension = rep.extension == 'webm' ? 'webm' : (job.kind == _JobKind.audio ? 'm4a' : 'mp4');
      }
      return rep.segments();
    }
    final parsed = HlsPlaylist.parse(text, at);
    if (parsed is! HlsMedia || parsed.segments.isEmpty) throw const HttpException('Not a playlist');
    if (parsed.isProtected) throw const VideoDownloadException(VideoDownloadProblem.protected);
    if (job.kind != _JobKind.subtitle) {
      job.extension = parsed.isFragmentedMp4 ? (job.kind == _JobKind.audio ? 'm4a' : 'mp4') : 'ts';
    }
    return parsed.segments;
  }

  Future<void> _runSegments(http.Client client, _Job job) async {
    final segments = await _segmentsOf(client, job);
    // The whole track as one file (common with DASH): streamed to disk, not
    // held in memory as one piece.
    if (segments.length == 1 && job.kind != _JobKind.subtitle) {
      final only = segments.single;
      if (only.range == null && only.init == null && (only.key?.isNone ?? true)) {
        return _runFile(client, job, url: only.uri);
      }
    }
    final part = job.file;
    if (job.written > segments.length) job.written = 0;
    // Continue after a pause or a restart: drop anything past the last
    // whole piece.
    if (await part.exists()) {
      final length = await part.length();
      if (job.written == 0 || length < job.partBytes) {
        job
          ..written = 0
          ..partBytes = 0;
        await part.delete();
      } else if (length > job.partBytes) {
        final f = await part.open(mode: FileMode.append);
        await f.truncate(job.partBytes);
        await f.close();
      }
    } else {
      job
        ..written = 0
        ..partBytes = 0;
    }
    var lastInit = job.written > 0 ? segments[job.written - 1].init : null;
    final sink = part.openWrite(mode: FileMode.append);
    final ready = <int, Uint8List>{};
    var next = job.written;
    Object? failure;

    Future<void> flush() async {
      while (ready.containsKey(job.written)) {
        final s = segments[job.written];
        final init = s.init;
        if (init != null && init != lastInit) {
          final bytes = _inits[init] ??= await _get(client, init.uri, range: init.range);
          sink.add(bytes);
          download.received += bytes.length;
          job.partBytes += bytes.length;
          lastInit = init;
        }
        final data = ready.remove(job.written)!;
        sink.add(data);
        download.received += data.length;
        job
          ..partBytes += data.length
          ..written += 1;
        // On disk before the progress is saved (see [toJson]).
        await sink.flush();
        _jobFraction = job.written / segments.length;
        _progress();
      }
    }

    var flushing = Future<void>.value();
    Future<void> worker() async {
      while (!_stopped && failure == null) {
        if (next >= segments.length) return;
        // Don't run far ahead of the writing (memory).
        if (next - job.written >= VideoDownloader._ahead) {
          await Future<void>.delayed(const Duration(milliseconds: 150));
          continue;
        }
        final index = next++;
        try {
          final s = segments[index];
          final data = await _decrypt(client, s, await _get(client, s.uri, range: s.range));
          ready[index] = data;
          flushing = flushing.then((_) => flush());
          await flushing;
        } on _Stopped {
          return;
        } catch (e) {
          failure ??= e;
          return;
        }
      }
    }

    try {
      await Future.wait([for (var i = 0; i < VideoDownloader._parallel; i++) worker()]);
      await flushing;
    } finally {
      await sink.flush();
      await sink.close();
    }
    if (_stopped) {
      // Pieces fetched but not written are fetched again on resume.
      ready.clear();
      return;
    }
    if (failure != null) throw failure!;
    if (job.written < segments.length) throw const HttpException('Download incomplete');
  }
}

class _Stopped implements Exception {
  const _Stopped();
}

/// GET following redirects by hand, so relative addresses in a playlist
/// resolve against where it really came from. Returns the answer and that
/// final address.
Future<(http.StreamedResponse, Uri)> _send(
  http.Client client,
  Uri uri,
  Map<String, String> headers, {
  Duration timeout = const Duration(seconds: 30),
}) async {
  var current = uri;
  for (var hop = 0; hop < 6; hop++) {
    final request = http.Request('GET', current)
      ..headers.addAll(headers)
      ..followRedirects = false;
    final response = await client.send(request).timeout(timeout);
    final location = response.headers['location'];
    if (response.statusCode >= 300 && response.statusCode < 400 && location != null) {
      await response.stream.drain<void>().catchError((_) {});
      current = current.resolve(location);
      continue;
    }
    return (response, current);
  }
  throw HttpException('Too many redirects', uri: uri);
}

Future<(String, Uri)> _getText(http.Client client, Uri uri, Map<String, String> headers) async {
  final (response, at) = await _send(client, uri, headers);
  if (response.statusCode >= 400) {
    await response.stream.drain<void>().catchError((_) {});
    throw VideoDownloadException(VideoDownloadProblem.unreachable, 'HTTP ${response.statusCode}');
  }
  return (await VideoDownloader._readText(response.stream), at);
}
