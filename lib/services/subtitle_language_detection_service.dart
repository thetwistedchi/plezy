import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../media/media_source_info.dart';
import '../mpv/mpv.dart';
import '../utils/app_logger.dart';
import '../utils/codec_utils.dart';
import '../utils/text_language_detector.dart';
import '../utils/track_label_builder.dart';
import 'retrowave/json_store.dart';
import 'track_selection_service.dart';

/// Fork: guesses the language of text subtitles that carry no language tag
/// (and whose name or file name doesn't say it either), so the track list can
/// show "German · detected" instead of "SRT".
///
/// Two ways in:
/// * **External files** (Plex/Jellyfin sidecars, downloaded files): the file
///   is read (at most [_maxBytes]) as soon as the track list is shown.
/// * **Embedded tracks** (inside the MKV): the server won't hand these out on
///   their own, so the lines the player shows are collected while such a
///   track is on (primary or secondary). After enough lines the guess is in.
///
/// Image subtitles (PGS, VobSub) and audio are never guessed.
///
/// Results are saved, so the next playback, the details page and the
/// automatic subtitle choice know them right away. [revision] ticks when a
/// new result arrives so open lists can redraw.
class SubtitleLanguageDetectionService {
  SubtitleLanguageDetectionService._() {
    MediaSubtitleTrack.detectedLanguageLookup = detectedLanguageForSource;
    MediaSubtitleTrack.chosenLanguageLookup = chosenLanguageForSource;
  }

  /// Saved values starting with this were set by the user (a corrected
  /// guess), not detected.
  static const _manualMark = '!';

  static final SubtitleLanguageDetectionService instance = SubtitleLanguageDetectionService._();

  static const _storeKey = 'retro_subtitle_languages';
  static const _maxEntries = 4000;
  static const _maxBytes = 192 * 1024;
  static const _timeout = Duration(seconds: 10);
  static const _maxParallelFetches = 2;

  /// Sampling of embedded tracks: how often the shown line is read, and how
  /// much text is collected before (and between) attempts.
  static const _sampleInterval = Duration(milliseconds: 1500);
  static const _firstAttemptLines = 25;
  static const _attemptEveryLines = 15;
  static const _giveUpLines = 400;

  final ValueNotifier<int> revision = ValueNotifier(0);

  /// Saved results: key → ISO 639-1 code. Insertion order = age.
  Map<String, String> _saved = {};
  bool _loaded = false;
  Future<void>? _loading;

  /// Keys tried this session without a clear result (not saved, so a later
  /// session can try again, e.g. with more lines).
  final Set<String> _noResult = {};
  final Map<String, Future<void>> _pending = {};
  int _activeFetches = 0;
  final List<Completer<void>> _fetchQueue = [];

  // ── Store ────────────────────────────────────────────────────────────

  Future<void> load() => _loading ??= () async {
    try {
      final raw = await JsonStore.read(_storeKey);
      final decoded = raw == null || raw.isEmpty ? null : json.decode(raw);
      if (decoded is Map) {
        _saved = {
          for (final entry in decoded.entries)
            if (entry.key is String && entry.value is String) entry.key as String: entry.value as String,
          ..._saved, // anything found while loading
        };
      }
    } catch (e) {
      appLogger.d('Subtitle languages: could not read the saved results', error: e);
    }
    _loaded = true;
    if (_saved.isNotEmpty) revision.value++;
  }();

  void _remember(String key, String language) {
    _saved.remove(key);
    _saved[key] = language;
    while (_saved.length > _maxEntries) {
      _saved.remove(_saved.keys.first);
    }
    revision.value++;
    if (!_loaded) {
      // Save once the file is read, so this doesn't overwrite it.
      unawaited(load().then((_) => _persist()));
    } else {
      _persist();
    }
  }

  void _persist() {
    unawaited(
      JsonStore.write(_storeKey, json.encode(_saved)).catchError((Object e) {
        appLogger.d('Subtitle languages: could not save', error: e);
      }),
    );
  }

  // ── Keys ─────────────────────────────────────────────────────────────

  /// A server stream: its id (on Jellyfin with its file, see
  /// [MediaSubtitleTrack.idScope]) is unique on its server, and a downloaded
  /// copy keeps it; the codec guards against the rare clash between two
  /// servers.
  static String _sourceKey(MediaSubtitleTrack track) {
    final scope = track.idScope;
    return 'src|${scope == null ? '' : '$scope:'}${track.id}|${(track.codec ?? '').toLowerCase()}';
  }

  /// A file without a server stream behind it: its address without the query
  /// (tokens change, the file doesn't).
  static String _uriKey(String uri) {
    final parsed = Uri.tryParse(uri);
    final base = parsed == null ? uri : parsed.replace(query: '').toString().replaceFirst(RegExp(r'\?$'), '');
    return 'uri|$base';
  }

  // ── Playback binding ─────────────────────────────────────────────────

  Player? _player;
  List<MediaSubtitleTrack> Function()? _sourceTracks;
  Timer? _sampler;
  final Map<String, _Sample> _samples = {};

  /// Called by the player's track manager; [sourceTracks] gives the current
  /// item's server streams (changes with the episode).
  void attach(Player player, List<MediaSubtitleTrack> Function() sourceTracks) {
    _player = player;
    _sourceTracks = sourceTracks;
    _samples.clear();
    unawaited(load());
    _sampler?.cancel();
    _sampler = Timer.periodic(_sampleInterval, (_) => unawaited(_sampleTick()));
  }

  void detach(Player player) {
    if (!identical(_player, player)) return;
    _sampler?.cancel();
    _sampler = null;
    _player = null;
    _sourceTracks = null;
    _samples.clear();
  }

  MediaSubtitleTrack? _sourceFor(SubtitleTrack track) {
    final sources = _sourceTracks?.call() ?? const <MediaSubtitleTrack>[];
    if (sources.isEmpty) return null;
    try {
      return findPlexTrackForMpvSubtitle(track, sources, allMpvTracks: _player?.state.tracks.subtitle);
    } catch (_) {
      return null;
    }
  }

  /// Where a result for [track] is kept: its server stream when it maps to
  /// one (so the details page finds it too), else its file, else its slot in
  /// this file's track list.
  String? _keyFor(SubtitleTrack track) {
    final source = _sourceFor(track);
    if (source != null) return _sourceKey(source);
    final uri = track.uri;
    if (uri != null && uri.isNotEmpty) return _uriKey(uri);
    return null;
  }

  // ── Lookups ──────────────────────────────────────────────────────────

  String? _savedFor(SubtitleTrack track) {
    if (!isUndeterminedLanguage(track.language)) return null;
    final key = _keyFor(track);
    return key == null ? null : _saved[key];
  }

  String? _savedForSource(MediaSubtitleTrack track) {
    if (!isUndeterminedLanguage(track.languageCode) || !isUndeterminedLanguage(track.language)) return null;
    return _saved[_sourceKey(track)];
  }

  static String? _detectedOnly(String? saved) => saved == null || saved.startsWith(_manualMark) ? null : saved;

  static String? _chosenOnly(String? saved) =>
      saved != null && saved.startsWith(_manualMark) ? saved.substring(_manualMark.length) : null;

  /// The saved guess for a player track, or null.
  String? detectedLanguageFor(SubtitleTrack track) => _detectedOnly(_savedFor(track));

  /// The language the user set for a player track ("und": none), or null.
  String? chosenLanguageFor(SubtitleTrack track) => _chosenOnly(_savedFor(track));

  /// The saved guess for a server stream (details page, track choice).
  String? detectedLanguageForSource(MediaSubtitleTrack track) => _detectedOnly(_savedForSource(track));

  /// The language the user set for a server stream, or null.
  String? chosenLanguageForSource(MediaSubtitleTrack track) => _chosenOnly(_savedForSource(track));

  /// Whether [track] carries a guess or a correction that can be changed.
  bool canCorrect(SubtitleTrack track) => _savedFor(track) != null;

  /// Fork: the user corrects a guess: [language] (ISO code), or "und" for
  /// none. Kept like a detection result, and never detected over.
  void correct(SubtitleTrack track, String language) {
    final key = _keyFor(track);
    if (key == null) return;
    _remember(key, '$_manualMark$language');
  }

  /// What a player track's language is taken to be: tag, name, file name,
  /// then a saved guess.
  String? effectiveLanguageFor(SubtitleTrack track) => effectiveTrackLanguage(
    language: chosenLanguageFor(track) ?? track.language,
    title: track.title,
    uri: track.uri,
    detectedLanguage: detectedLanguageFor(track),
  );

  // ── Detection of external files ──────────────────────────────────────

  /// Starts detection for every external text track still unknown.
  void detectAll(Iterable<SubtitleTrack> tracks) {
    for (final track in tracks) {
      if (!_needsGuess(track)) continue;
      final uri = track.uri;
      if (!track.isExternal || uri == null || uri.isEmpty) continue;
      if (!_isText(track.codec, uri)) continue;
      final key = _keyFor(track);
      if (key == null || _saved.containsKey(key) || _noResult.contains(key)) continue;
      unawaited(_pending[key] ??= _detectFile(uri, key));
    }
  }

  /// Starts detection for a title's server streams before playback (details
  /// page). [urlFor] gives a fetchable address, or null where the server
  /// can't hand the stream out on its own (Plex embedded tracks). Completes
  /// with true when at least one new language was found.
  Future<bool> detectSources(
    Iterable<MediaSubtitleTrack> tracks,
    String? Function(MediaSubtitleTrack track) urlFor,
  ) async {
    await load();
    final runs = <Future<void>>[];
    final keys = <String>[];
    for (final track in tracks) {
      if (effectiveTrackLanguage(
            language: track.languageCode ?? track.language,
            title: track.title ?? track.displayTitle,
          ) !=
          null) {
        continue;
      }
      if (!_isText(track.codec, null)) continue;
      final key = _sourceKey(track);
      if (_saved.containsKey(key) || _noResult.contains(key)) continue;
      final url = urlFor(track);
      if (url == null || url.isEmpty) continue;
      keys.add(key);
      runs.add(_pending[key] ??= _detectFile(url, key));
    }
    if (runs.isEmpty) return false;
    await Future.wait(runs);
    return keys.any(_saved.containsKey);
  }

  bool _needsGuess(SubtitleTrack track) =>
      track.id != SubtitleTrack.off.id &&
      track.id != SubtitleTrack.auto.id &&
      effectiveTrackLanguage(language: track.language, title: track.title, uri: track.uri) == null;

  bool _isText(String? codec, String? uri) {
    if (codec != null && codec.isNotEmpty) return CodecUtils.isTextSubtitleCodec(codec);
    final path = (uri == null ? '' : Uri.tryParse(uri)?.path ?? uri).toLowerCase();
    return const ['.srt', '.vtt', '.ass', '.ssa'].any(path.endsWith);
  }

  Future<void> _detectFile(String uri, String key) async {
    try {
      final text = await _readFile(uri);
      final result = text == null ? null : TextLanguageDetector.detect(extractSubtitleText(text));
      appLogger.d('Subtitle language detection: ${result ?? 'no clear result'} ($key)');
      if (result != null) {
        _remember(key, result);
      } else {
        _noResult.add(key);
      }
    } catch (e) {
      appLogger.d('Subtitle language detection failed ($key)', error: e);
    } finally {
      _pending.remove(key)?.ignore();
    }
  }

  Future<String?> _readFile(String uri) async {
    final parsed = Uri.tryParse(uri);
    final scheme = parsed?.scheme.toLowerCase() ?? '';
    List<int>? bytes;
    if (scheme == 'http' || scheme == 'https') {
      bytes = await _withFetchSlot(() => _download(parsed!));
    } else if (!kIsWeb && (scheme == 'file' || scheme.isEmpty || scheme.length == 1)) {
      // file:// and plain paths ("C:\..." parses with scheme "c").
      final file = File(scheme == 'file' ? parsed!.toFilePath() : uri);
      if (await file.exists()) {
        final handle = await file.open();
        try {
          bytes = await handle.read(_maxBytes);
        } finally {
          await handle.close();
        }
      }
    }
    return bytes == null ? null : decodeSubtitleBytes(bytes);
  }

  /// At most [_maxParallelFetches] downloads at once, so a title with twenty
  /// sidecars doesn't compete with the video for the connection.
  Future<T> _withFetchSlot<T>(Future<T> Function() task) async {
    if (_activeFetches >= _maxParallelFetches) {
      final ticket = Completer<void>();
      _fetchQueue.add(ticket);
      await ticket.future;
    }
    _activeFetches++;
    try {
      return await task();
    } finally {
      _activeFetches--;
      if (_fetchQueue.isNotEmpty) _fetchQueue.removeAt(0).complete();
    }
  }

  Future<List<int>?> _download(Uri uri) async {
    final client = http.Client();
    try {
      final response = await client.send(http.Request('GET', uri)).timeout(_timeout);
      if (response.statusCode != 200) return null;
      final bytes = <int>[];
      await for (final chunk in response.stream.timeout(_timeout)) {
        bytes.addAll(chunk);
        if (bytes.length >= _maxBytes) break;
      }
      return bytes;
    } finally {
      client.close();
    }
  }

  // ── Detection of embedded tracks (lines on screen) ───────────────────

  Future<void> _sampleTick() async {
    final player = _player;
    if (player == null || !player.state.isActive) return;
    await _sampleSlot(player, player.state.track.subtitle, 'sub-text');
    await _sampleSlot(player, player.state.track.secondarySubtitle, 'secondary-sub-text');
  }

  Future<void> _sampleSlot(Player player, SubtitleTrack? track, String property) async {
    if (track == null || track.isExternal || !_needsGuess(track)) return;
    if (track.codec != null && track.codec!.isNotEmpty && !CodecUtils.isTextSubtitleCodec(track.codec)) return;
    // Only with a server stream behind it: mpv's track numbers repeat in
    // every file, so they can't carry a saved result.
    final source = _sourceFor(track);
    if (source == null) return;
    final key = _sourceKey(source);
    if (_saved.containsKey(key) || _noResult.contains(key)) return;

    String? text;
    try {
      text = await player.getProperty(property);
    } catch (_) {
      return; // backend without this property
    }
    final line = text?.trim();
    if (line == null || line.isEmpty) return;

    final sample = _samples.putIfAbsent(key, _Sample.new);
    if (!sample.add(line)) return;
    final count = sample.lines.length;
    if (count < _firstAttemptLines || (count - _firstAttemptLines) % _attemptEveryLines != 0) return;

    final result = TextLanguageDetector.detect(sample.lines.join('\n'));
    if (result != null) {
      appLogger.d('Subtitle language detection from playback: $result ($key, $count lines)');
      _samples.remove(key);
      _remember(key, result);
    } else if (count >= _giveUpLines) {
      _samples.remove(key);
      _noResult.add(key);
    }
  }
}

class _Sample {
  final List<String> lines = [];
  final Set<String> _seen = {};

  /// False for a line already collected (the same line is read several times
  /// while it is on screen).
  bool add(String line) {
    if (!_seen.add(line)) return false;
    lines.add(line);
    return true;
  }
}

/// UTF-8, or Windows-1252/Latin-1 for older files that aren't (the Plex URL
/// already asks for UTF-8; local and other servers' files may not be).
@visibleForTesting
String decodeSubtitleBytes(List<int> bytes) {
  final utf = utf8.decode(bytes, allowMalformed: true);
  final broken = '\uFFFD'.allMatches(utf).length;
  if (broken > 0 && broken * 100 > utf.length) return latin1.decode(bytes, allowInvalid: true);
  return utf;
}

/// Dialogue text of an SRT / WebVTT / ASS file: cue numbers, timings,
/// headers, styling tags and ASS override blocks removed.
@visibleForTesting
String extractSubtitleText(String raw) {
  final out = StringBuffer();
  final isAss = raw.contains('[Script Info]') || raw.contains('\nDialogue:');
  for (var line in const LineSplitter().convert(raw)) {
    line = line.trim();
    if (line.isEmpty) continue;
    if (isAss) {
      if (!line.startsWith('Dialogue:')) continue;
      // Text is everything after the 9th comma.
      var commas = 0, i = 0;
      while (i < line.length && commas < 9) {
        if (line.codeUnitAt(i) == 0x2C) commas++;
        i++;
      }
      line = line.substring(i).replaceAll(RegExp(r'\{[^}]*\}'), '').replaceAll(RegExp(r'\\[Nnh]'), ' ');
    } else {
      if (line.contains('-->')) continue;
      if (RegExp(r'^\d+$').hasMatch(line)) continue;
      if (line.startsWith('WEBVTT') || line.startsWith('NOTE') || line.startsWith('STYLE')) continue;
      line = line.replaceAll(RegExp(r'<[^>]*>'), '').replaceAll(RegExp(r'\{[^}]*\}'), '');
    }
    if (line.isNotEmpty) out.writeln(line);
  }
  return out.toString();
}
