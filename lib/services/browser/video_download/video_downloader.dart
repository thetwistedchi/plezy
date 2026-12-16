import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import '../../../utils/app_logger.dart';
import '../../retrowave/json_store.dart';
import '../browser_controller.dart';
import '../browser_native.dart';
import '../browser_settings.dart';
import 'hls_playlist.dart';

/// Why a page video can't be downloaded.
enum VideoDownloadProblem {
  /// Copy protected (DRM, SAMPLE-AES): only licensed players may open it.
  protected,

  /// A live stream (no end).
  live,

  /// Picture and sound come from separate streams (would need joining).
  separateAudio,

  /// DASH (`.mpd`), not supported.
  dash,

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

/// One quality the user can pick.
class VideoChoice {
  const VideoChoice({required this.label, required this.url, this.estimatedBytes});

  /// "1080p"; empty for a single plain file.
  final String label;

  /// The file, or the quality's HLS media playlist.
  final Uri url;
  final int? estimatedBytes;
}

/// A page video, checked and ready to download ([VideoDownloader.prepare]).
class PreparedVideo {
  const PreparedVideo({
    required this.isHls,
    required this.choices,
    required this.headers,
    required this.title,
    required this.extension,
  });

  final bool isHls;

  /// Best first; a plain file has one.
  final List<VideoChoice> choices;
  final Map<String, String> headers;
  final String title;

  /// "mp4", "ts", "webm", …
  final String extension;
}

/// Fork: downloads a web page's video (licence-free, DRM-free) for the
/// in-app browser: plain files directly, HLS streams piece by piece, joined
/// into one file. AES-128 pieces (key delivered with the stream) are
/// decrypted; copy-protected, live, DASH and split-audio streams are refused.
///
/// Downloads show in the browser's downloads list with negative ids. The
/// file is written to the app's temporary folder and moved when done:
/// Windows to the browser's download folder, Android to Movies/Plezy.
class VideoDownloader {
  VideoDownloader._();

  static final VideoDownloader instance = VideoDownloader._();

  static const _userAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) '
      'Chrome/131.0.0.0 Safari/537.36';

  /// Pieces fetched at once per HLS download.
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
    return {
      'User-Agent': _userAgent,
      'Accept': '*/*',
      if (web) 'Referer': referer!,
      if (web) 'Origin': ref.origin,
    };
  }

  static bool _looksHls(String url) => Uri.tryParse(url)?.path.toLowerCase().endsWith('.m3u8') ?? false;

  /// Checks [url] (the video the page plays) and lists its qualities.
  /// Throws [VideoDownloadException] when it can't be downloaded.
  Future<PreparedVideo> prepare(String url, {String? referer, required String title}) async {
    final uri = Uri.tryParse(url);
    if (uri == null || !(uri.isScheme('http') || uri.isScheme('https'))) {
      throw const VideoDownloadException(VideoDownloadProblem.notVideo);
    }
    if (uri.path.toLowerCase().endsWith('.mpd')) throw const VideoDownloadException(VideoDownloadProblem.dash);
    final headers = headersFor(referer);
    final client = http.Client();
    try {
      final (response, at) = await _send(client, uri, headers, timeout: const Duration(seconds: 20));
      if (response.statusCode >= 400) {
        throw VideoDownloadException(VideoDownloadProblem.unreachable, 'HTTP ${response.statusCode}');
      }
      final type = (response.headers['content-type'] ?? '').toLowerCase();
      if (type.contains('dash+xml')) throw const VideoDownloadException(VideoDownloadProblem.dash);
      // The first bytes decide when the address and type don't: players
      // often get playlists and files without an extension or with a
      // generic type (text/plain, application/octet-stream).
      final it = StreamIterator(response.stream);
      final head = BytesBuilder(copy: false);
      while (head.length < 512 && await it.moveNext()) {
        head.add(it.current);
      }
      final first = head.toBytes();
      final playlistStart = utf8.decode(first.take(16).toList(), allowMalformed: true).trimLeft();
      if (_looksHls(url) || type.contains('mpegurl') || playlistStart.startsWith('#EXTM3U')) {
        final rest = BytesBuilder(copy: false)..add(first);
        while (await it.moveNext()) {
          rest.add(it.current);
          if (rest.length > 8 * 1024 * 1024) throw const VideoDownloadException(VideoDownloadProblem.notVideo);
        }
        final playlist = HlsPlaylist.parse(utf8.decode(rest.takeBytes(), allowMalformed: true), at);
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
      final size = response.contentLength;
      return PreparedVideo(
        isHls: false,
        choices: [VideoChoice(label: '', url: at, estimatedBytes: size)],
        headers: headers,
        title: title,
        extension: ext,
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
      if (bytes.length > 8 * 1024 * 1024) throw const VideoDownloadException(VideoDownloadProblem.notVideo);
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
          isHls: true,
          choices: [VideoChoice(label: '', url: url)],
          headers: headers,
          title: title,
          extension: single.isFragmentedMp4 ? 'mp4' : 'ts',
        );
      case final HlsMaster master:
        final usable = [
          for (final v in master.variants)
            if (!master.hasSeparateAudio(v)) v,
        ];
        if (usable.isEmpty) {
          throw VideoDownloadException(
            master.variants.isEmpty ? VideoDownloadProblem.notVideo : VideoDownloadProblem.separateAudio,
          );
        }
        // The best quality's pieces stand for all: protection, live, length.
        final best = await media(usable.first.uri);
        check(best);
        final seconds = best.duration;
        return PreparedVideo(
          isHls: true,
          choices: [
            for (final v in usable)
              VideoChoice(
                label: v.label,
                url: v.uri,
                estimatedBytes: v.bandwidth == null || seconds <= 0 ? null : (v.bandwidth! * seconds / 8).round(),
              ),
          ],
          headers: headers,
          title: title,
          extension: best.isFragmentedMp4 ? 'mp4' : 'ts',
        );
    }
  }

  /// Starts downloading [choice] of [video]; it shows in the browser's list.
  Future<void> start(PreparedVideo video, VideoChoice choice) async {
    await restore();
    final id = _nextId--;
    final name = _fileName(video.title, choice.label, video.extension);
    final dir = await _workDir();
    final download = BrowserDownload(
      id,
      url: choice.url.toString(),
      path: '${dir.path}${Platform.pathSeparator}${-id}_${DateTime.now().millisecondsSinceEpoch}.part',
      name: name,
      mime: _mimeFor(video.extension),
    )..total = choice.estimatedBytes ?? 0;
    final task = _Task(this, download, video, choice);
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
        if (task == null || !await task._part.exists()) continue;
        keep.add(task._part.path);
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

  static String _fileName(String title, String label, String ext) {
    var base = title.replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), ' ').replaceAll(RegExp(r'\s+'), ' ').trim();
    if (base.length > 120) base = base.substring(0, 120).trim();
    if (base.isEmpty) base = 'video';
    return label.isEmpty ? '$base.$ext' : '$base ($label).$ext';
  }

  static String _mimeFor(String ext) => switch (ext) {
    'mp4' => 'video/mp4',
    'webm' => 'video/webm',
    'mkv' => 'video/x-matroska',
    'mov' => 'video/quicktime',
    'ts' => 'video/mp2t',
    _ => 'video/*',
  };

  /// Moves the finished part into place; returns where it is now.
  static Future<String> _finish(File part, String name, String mime) async {
    if (Platform.isAndroid) return BrowserNative.instance.saveVideo(part.path, name, mime);
    final folder = BrowserSettings.instance.downloadFolder;
    final dir = folder.isNotEmpty ? Directory(folder) : (await getDownloadsDirectory()) ?? await getTemporaryDirectory();
    if (!await dir.exists()) await dir.create(recursive: true);
    final dot = name.lastIndexOf('.');
    final base = dot < 0 ? name : name.substring(0, dot);
    final ext = dot < 0 ? '' : name.substring(dot);
    var target = File('${dir.path}${Platform.pathSeparator}$name');
    for (var n = 2; await target.exists(); n++) {
      target = File('${dir.path}${Platform.pathSeparator}$base ($n)$ext');
    }
    try {
      await part.rename(target.path);
    } on FileSystemException {
      // Another drive: copy, then remove the part.
      await part.copy(target.path);
      await part.delete();
    }
    // Fork: marked as downloaded from the internet, like the browser's own
    // downloads (Windows then checks the file before it runs).
    if (Platform.isWindows) {
      try {
        await File('${target.path}:Zone.Identifier').writeAsString('[ZoneTransfer]\r\nZoneId=3\r\n');
      } catch (_) {}
    }
    return target.path;
  }

  void _changed() => BrowserController.instance.videoDownloadChanged();
}

/// One download's work; [run] again after [pause] continues where it stopped.
class _Task {
  _Task(this.owner, this.download, this.video, this.choice);

  final VideoDownloader owner;
  final BrowserDownload download;
  final PreparedVideo video;
  final VideoChoice choice;

  http.Client? _client;
  bool _stopped = false;
  bool _cancelled = false;
  bool _running = false;

  // HLS progress kept across pauses.
  HlsMedia? _media;
  int _written = 0;
  HlsInit? _lastInit;
  final Map<Uri, Uint8List> _keys = {};
  final Map<HlsInit, Uint8List> _inits = {};

  Timer? _notify;

  File get _part => File(download.path);

  /// Bytes of [_part] that hold the first [_written] HLS pieces.
  int _partBytes = 0;

  Map<String, dynamic> toJson() => {
    'id': download.id,
    'path': download.path,
    'name': download.name,
    'mime': download.mime,
    'total': download.total,
    'received': download.received,
    'fraction': download.fraction,
    'running': download.state == BrowserDownloadState.running,
    'isHls': video.isHls,
    'headers': video.headers,
    'title': video.title,
    'ext': video.extension,
    'label': choice.label,
    'url': choice.url.toString(),
    'estimate': choice.estimatedBytes,
    'written': _written,
    'partBytes': _partBytes,
  };

  static _Task? fromJson(VideoDownloader owner, Map<String, dynamic> m) {
    final id = m['id'];
    final path = m['path'];
    final url = Uri.tryParse(m['url'] as String? ?? '');
    if (id is! int || id >= 0 || path is! String || url == null) return null;
    final choice = VideoChoice(label: m['label'] as String? ?? '', url: url, estimatedBytes: m['estimate'] as int?);
    final video = PreparedVideo(
      isHls: m['isHls'] == true,
      choices: [choice],
      headers: {for (final e in ((m['headers'] as Map?) ?? const {}).entries) '${e.key}': '${e.value}'},
      title: m['title'] as String? ?? '',
      extension: m['ext'] as String? ?? 'mp4',
    );
    final download =
        BrowserDownload(id, url: url.toString(), path: path, name: m['name'] as String?, mime: m['mime'] as String?)
          ..total = (m['total'] as int?) ?? 0
          ..received = (m['received'] as int?) ?? 0
          ..fraction = (m['fraction'] as num?)?.toDouble()
          ..state = BrowserDownloadState.paused;
    return _Task(owner, download, video, choice)
      .._written = (m['written'] as int?) ?? 0
      .._partBytes = (m['partBytes'] as int?) ?? 0;
  }

  void _changed() {
    _notify ??= Timer(const Duration(milliseconds: 250), () {
      _notify = null;
      owner._changed();
    });
  }

  Future<void> run() async {
    if (_running || _cancelled) return;
    _running = true;
    _stopped = false;
    final client = _client = http.Client();
    download.state = BrowserDownloadState.running;
    owner._changed();
    try {
      if (video.isHls) {
        await _runHls(client);
      } else {
        await _runFile(client);
      }
      if (_stopped) return;
      final location = await VideoDownloader._finish(_part, download.fileName, download.mime ?? 'video/*');
      download
        ..path = location
        ..fraction = null
        ..total = download.received
        ..state = BrowserDownloadState.completed;
      owner._tasks.remove(download.id);
      owner._save(now: true);
      appLogger.d('Video download done: ${download.fileName}');
    } catch (e) {
      if (_stopped) return;
      appLogger.w('Video download failed: ${download.fileName}', error: e);
      download.state = BrowserDownloadState.failed;
      owner._tasks.remove(download.id);
      owner._save(now: true);
      await _part.delete().catchError((_) => _part);
    } finally {
      _running = false;
      client.close();
      _notify?.cancel();
      _notify = null;
      owner._changed();
    }
  }

  void pause() {
    if (!_running) return;
    _stopped = true;
    _client?.close();
    download.state = BrowserDownloadState.paused;
    owner._changed();
  }

  Future<void> cancel() async {
    _cancelled = true;
    _stopped = true;
    _client?.close();
    BrowserController.instance.removeVideoDownload(download);
    // Give a running write a moment to let go of the file.
    await Future<void>.delayed(const Duration(milliseconds: 300));
    await _part.delete().catchError((_) => _part);
  }

  // ---- Plain file ----

  Future<void> _runFile(http.Client client) async {
    final part = _part;
    var have = await part.exists() ? await part.length() : 0;
    final response = (await _send(client, choice.url, {...video.headers, if (have > 0) 'Range': 'bytes=$have-'})).$1;
    if (response.statusCode >= 400) throw HttpException('HTTP ${response.statusCode}');
    // 200 to a range request: the server starts over, so do we.
    final append = have > 0 && response.statusCode == 206;
    if (!append) have = 0;
    final length = response.contentLength;
    if (length != null) download.total = have + length;
    download.received = have;
    final sink = part.openWrite(mode: append ? FileMode.append : FileMode.write);
    try {
      await for (final chunk in response.stream) {
        if (_stopped) break;
        sink.add(chunk);
        download.received += chunk.length;
        _changed();
        owner._save();
      }
    } finally {
      await sink.flush();
      await sink.close();
    }
    if (_stopped) return;
    if (download.total > 0 && download.received < download.total) throw const HttpException('Download incomplete');
  }

  // ---- HLS ----

  Future<Uint8List> _get(http.Client client, Uri uri, {HlsRange? range}) async {
    Object? last;
    for (var attempt = 0; attempt < 4; attempt++) {
      if (_stopped) throw const _Stopped();
      try {
        final headers = {...video.headers, if (range != null) 'Range': range.header};
        final response = await client.get(uri, headers: headers).timeout(const Duration(seconds: 45));
        if (response.statusCode < 400) return response.bodyBytes;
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
    final clear = await aes.decrypt(SecretBox(data, nonce: iv, mac: Mac.empty), secretKey: SecretKey(keyBytes));
    return Uint8List.fromList(clear);
  }

  Future<void> _runHls(http.Client client) async {
    final media = _media ??= await () async {
      final (text, at) = await _getText(client, choice.url, video.headers);
      final parsed = HlsPlaylist.parse(text, at);
      if (parsed is! HlsMedia || parsed.segments.isEmpty) throw const HttpException('Not a playlist');
      if (parsed.isProtected) throw const VideoDownloadException(VideoDownloadProblem.protected);
      return parsed;
    }();
    final segments = media.segments;
    final part = _part;
    if (_written > segments.length) _written = 0;
    // Continue after a pause or a restart: drop anything past the last
    // whole piece.
    if (await part.exists()) {
      final length = await part.length();
      if (_written == 0 || length < _partBytes) {
        _written = 0;
        _partBytes = 0;
        await part.delete();
      } else if (length > _partBytes) {
        final f = await part.open(mode: FileMode.append);
        await f.truncate(_partBytes);
        await f.close();
      }
    } else {
      _written = 0;
      _partBytes = 0;
    }
    download.received = _written == 0 ? 0 : _partBytes;
    _lastInit = _written > 0 ? segments[_written - 1].init : null;
    final sink = part.openWrite(mode: FileMode.append);
    final ready = <int, Uint8List>{};
    var next = _written;
    Object? failure;

    Future<void> flush() async {
      while (ready.containsKey(_written)) {
        final s = segments[_written];
        final init = s.init;
        if (init != null && init != _lastInit) {
          final bytes = _inits[init] ??= await _get(client, init.uri, range: init.range);
          sink.add(bytes);
          download.received += bytes.length;
          _partBytes += bytes.length;
          _lastInit = init;
        }
        final data = ready.remove(_written)!;
        sink.add(data);
        download.received += data.length;
        _partBytes += data.length;
        _written++;
        // On disk before the progress is saved (see [toJson]).
        await sink.flush();
        download.fraction = _written / segments.length;
        _changed();
        owner._save();
      }
    }

    var flushing = Future<void>.value();
    Future<void> worker() async {
      while (!_stopped && failure == null) {
        if (next >= segments.length) return;
        // Don't run far ahead of the writing (memory).
        if (next - _written >= VideoDownloader._ahead) {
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
    if (_written < segments.length) throw const HttpException('Download incomplete');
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
