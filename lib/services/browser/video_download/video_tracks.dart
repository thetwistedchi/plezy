/// Fork: what a page video offers (qualities, sound tracks, subtitles) and
/// where each track's data comes from.
library;

/// Where one track's data comes from. Kept with an unfinished download, so
/// it can be read again after a restart.
class TrackRef {
  const TrackRef._(this.type, this.url, [this.representation]);

  /// A whole file.
  const TrackRef.file(Uri url) : this._('file', url);

  /// An HLS media playlist (its pieces).
  const TrackRef.hls(Uri url) : this._('hls', url);

  /// One stream of a DASH manifest.
  const TrackRef.dash(Uri manifest, String representation) : this._('dash', manifest, representation);

  /// A YouTube video saved with yt-dlp; [format] is its format selection.
  const TrackRef.ytdlp(Uri watchUrl, String format) : this._('ytdlp', watchUrl, format);

  /// "file", "hls", "dash" or "ytdlp".
  final String type;
  final Uri url;

  /// DASH representation id.
  final String? representation;

  bool get isFile => type == 'file';

  Map<String, dynamic> toJson() => {'type': type, 'url': url.toString(), 'rep': ?representation};

  static TrackRef? fromJson(Object? json) {
    if (json is! Map) return null;
    final url = Uri.tryParse('${json['url'] ?? ''}');
    if (url == null) return null;
    return switch (json['type']) {
      'file' => TrackRef.file(url),
      'hls' => TrackRef.hls(url),
      'dash' when json['rep'] is String => TrackRef.dash(url, json['rep'] as String),
      'ytdlp' when json['rep'] is String => TrackRef.ytdlp(url, json['rep'] as String),
      _ => null,
    };
  }
}

/// One quality the user can pick.
class VideoChoice {
  const VideoChoice({
    required this.label,
    required this.track,
    this.estimatedBytes,
    this.audioGroup,
    this.separateAudio = false,
  });

  /// "1080p"; empty for a single plain file.
  final String label;
  final TrackRef track;
  final int? estimatedBytes;

  /// HLS: the AUDIO group this quality's sound comes from.
  final String? audioGroup;

  /// The picture has no sound of its own; one of the sound tracks is joined in.
  final bool separateAudio;
}

/// A sound track in its own stream (other language, audio description…).
class AudioChoice {
  const AudioChoice({
    required this.label,
    required this.track,
    this.language,
    this.group,
    this.isDefault = false,
    this.estimatedBytes,
  });

  final String label;
  final TrackRef track;
  final String? language;

  /// HLS AUDIO group.
  final String? group;
  final bool isDefault;
  final int? estimatedBytes;
}

/// A subtitle track (WebVTT), saved as `.srt` next to the video.
class SubtitleChoice {
  const SubtitleChoice({required this.label, required this.track, this.language, this.forced = false});

  final String label;
  final TrackRef track;
  final String? language;
  final bool forced;
}

/// A page video, checked and ready to download.
class PreparedVideo {
  const PreparedVideo({
    required this.source,
    required this.choices,
    required this.headers,
    required this.title,
    required this.extension,
    this.audios = const [],
    this.subtitles = const [],
    this.duration = 0,
    this.innerUrls = const {},
  });

  /// The address the page loaded (playlist, manifest or file).
  final Uri source;

  /// Best first; a plain file has one.
  final List<VideoChoice> choices;
  final List<AudioChoice> audios;
  final List<SubtitleChoice> subtitles;
  final Map<String, String> headers;
  final String title;

  /// Container of the picture's pieces: "mp4", "ts", "webm", …
  final String extension;

  /// Seconds; 0 when unknown.
  final double duration;

  /// Addresses inside it (qualities, sound tracks), to drop them from the
  /// page's list when this one is listed already.
  final Set<String> innerUrls;

  /// Sound tracks that fit [choice] (HLS: its AUDIO group), default first.
  List<AudioChoice> audiosFor(VideoChoice choice) {
    if (!choice.separateAudio) return const [];
    final group = choice.audioGroup;
    final fitting = group == null ? audios : audios.where((a) => a.group == group).toList();
    final list = fitting.isEmpty ? audios : fitting;
    return [...list.where((a) => a.isDefault), ...list.where((a) => !a.isDefault)];
  }
}

/// What the user picked in a [PreparedVideo].
class VideoSelection {
  const VideoSelection(this.video, {this.audio, this.subtitles = const []});

  final VideoChoice video;
  final AudioChoice? audio;
  final List<SubtitleChoice> subtitles;
}
