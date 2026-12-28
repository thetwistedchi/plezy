import 'package:xml/xml.dart';

import 'hls_playlist.dart';

/// Fork: the parts of a DASH manifest (`.mpd`) the video downloader needs.
///
/// Picture, sound and subtitles are separate streams in DASH
/// ([DashRepresentation]); the downloader fetches the chosen ones and joins
/// them. Pieces are listed the same way as HLS pieces ([HlsSegment]), so one
/// download loop handles both.
class DashManifest {
  DashManifest._({
    required this.representations,
    required this.isLive,
    required this.isProtected,
    required this.duration,
  });

  final List<DashRepresentation> representations;

  /// `type="dynamic"`: a live stream.
  final bool isLive;

  /// Copy protection (`ContentProtection`) on a picture or sound stream.
  final bool isProtected;

  /// Seconds.
  final double duration;

  Iterable<DashRepresentation> get videos => representations.where((r) => r.kind == DashKind.video);
  Iterable<DashRepresentation> get audios => representations.where((r) => r.kind == DashKind.audio);
  Iterable<DashRepresentation> get texts => representations.where((r) => r.kind == DashKind.text);

  DashRepresentation? byId(String id) => representations.where((r) => r.id == id).firstOrNull;

  /// Parses [text], fetched from [base]. Returns null when it isn't DASH.
  static DashManifest? parse(String text, Uri base) {
    final XmlDocument doc;
    try {
      doc = XmlDocument.parse(text);
    } catch (_) {
      return null;
    }
    final mpd = doc.rootElement;
    if (mpd.localName != 'MPD') return null;
    final isLive = mpd.getAttribute('type') == 'dynamic';
    final total = parseIsoDuration(mpd.getAttribute('mediaPresentationDuration'));
    final mpdBase = _baseUrl(mpd, base);

    final reps = <DashRepresentation>[];
    var isProtected = false;
    // The first period holds the programme; later ones are usually ads or
    // bumpers with their own streams.
    final period = _children(mpd, 'Period').firstOrNull;
    if (period == null) return null;
    final periodDuration = parseIsoDuration(period.getAttribute('duration')) ?? total ?? 0;
    final periodBase = _baseUrl(period, mpdBase);

    for (final set in _children(period, 'AdaptationSet')) {
      final setBase = _baseUrl(set, periodBase);
      final setProtected = _children(set, 'ContentProtection').isNotEmpty;
      for (final rep in _children(set, 'Representation')) {
        final mime = rep.getAttribute('mimeType') ?? set.getAttribute('mimeType') ?? '';
        final contentType = set.getAttribute('contentType') ?? '';
        final codecs = rep.getAttribute('codecs') ?? set.getAttribute('codecs') ?? '';
        final kind = _kindOf(mime, contentType, codecs);
        if (kind == null) continue;
        final protectedRep = setProtected || _children(rep, 'ContentProtection').isNotEmpty;
        if (protectedRep && kind != DashKind.text) isProtected = true;
        reps.add(
          DashRepresentation._(
            id: rep.getAttribute('id') ?? '${reps.length}',
            kind: kind,
            mime: mime,
            codecs: codecs,
            bandwidth: int.tryParse(rep.getAttribute('bandwidth') ?? ''),
            width: int.tryParse(rep.getAttribute('width') ?? set.getAttribute('width') ?? ''),
            height: int.tryParse(rep.getAttribute('height') ?? set.getAttribute('height') ?? ''),
            language: set.getAttribute('lang') ?? rep.getAttribute('lang'),
            label: _labelOf(set) ?? _labelOf(rep),
            roles: [for (final r in _children(set, 'Role')) r.getAttribute('value') ?? ''],
            isProtected: protectedRep,
            element: rep,
            set: set,
            period: period,
            base: _baseUrl(rep, setBase),
            periodDuration: periodDuration,
          ),
        );
      }
    }
    return DashManifest._(representations: reps, isLive: isLive, isProtected: isProtected, duration: periodDuration);
  }

  static DashKind? _kindOf(String mime, String contentType, String codecs) {
    final m = mime.toLowerCase();
    final c = contentType.toLowerCase();
    if (m.startsWith('video/') || c == 'video') return DashKind.video;
    if (m.startsWith('audio/') || c == 'audio') return DashKind.audio;
    // Plain WebVTT files only; subtitles packed in MP4 (wvtt, stpp/TTML)
    // are skipped.
    if (m == 'text/vtt' || (c == 'text' && codecs.toLowerCase() == 'vtt')) return DashKind.text;
    return null;
  }

  static String? _labelOf(XmlElement e) {
    final label = _children(e, 'Label').firstOrNull?.innerText.trim();
    return label == null || label.isEmpty ? e.getAttribute('label') : label;
  }
}

enum DashKind { video, audio, text }

class DashRepresentation {
  DashRepresentation._({
    required this.id,
    required this.kind,
    required this.mime,
    required this.codecs,
    required this.bandwidth,
    required this.width,
    required this.height,
    required this.language,
    required this.label,
    required this.roles,
    required this.isProtected,
    required XmlElement element,
    required XmlElement set,
    required XmlElement period,
    required this.base,
    required double periodDuration,
    // Named parameters can't be private: public names for the private fields.
    // ignore: prefer_initializing_formals
  }) : _element = element,
       // ignore: prefer_initializing_formals
       _set = set,
       // ignore: prefer_initializing_formals
       _period = period,
       // ignore: prefer_initializing_formals
       _periodDuration = periodDuration;

  final String id;
  final DashKind kind;
  final String mime;
  final String codecs;
  final int? bandwidth;
  final int? width;
  final int? height;
  final String? language;
  final String? label;
  final List<String> roles;
  final bool isProtected;
  final Uri base;

  final XmlElement _element;
  final XmlElement _set;
  final XmlElement _period;
  final double _periodDuration;

  /// "1080p", or the bitrate when the size isn't given.
  String get qualityLabel {
    if (height != null) return '${height}p';
    if (bandwidth != null) return '${(bandwidth! / 1000).round()} kbit/s';
    return '?';
  }

  /// Container of the pieces: "mp4" or "webm".
  String get extension => mime.toLowerCase().contains('webm') ? 'webm' : 'mp4';

  /// The pieces in order, init section attached. Throws [FormatException]
  /// for addressing this parser doesn't know.
  List<HlsSegment> segments() {
    final template = _inherited('SegmentTemplate');
    if (template != null) return _fromTemplate(template);
    final list = _inherited('SegmentList');
    if (list != null) return _fromList(list);
    // SegmentBase or a bare BaseURL: one whole file.
    return [HlsSegment(uri: base, duration: _periodDuration, sequence: 0)];
  }

  /// The element on the representation, else its set, else the period;
  /// attributes missing below are taken from above.
  _Merged? _inherited(String name) {
    final levels = [
      _children(_element, name).firstOrNull,
      _children(_set, name).firstOrNull,
      _children(_period, name).firstOrNull,
    ].nonNulls.toList();
    return levels.isEmpty ? null : _Merged(levels);
  }

  String _fill(String pattern, {int? number, int? time}) {
    return pattern.replaceAllMapped(RegExp(r'\$(RepresentationID|Number|Time|Bandwidth)?(%0(\d+)d)?\$'), (m) {
      final name = m.group(1);
      if (name == null) return r'$';
      final width = int.tryParse(m.group(3) ?? '') ?? 0;
      final value = switch (name) {
        'RepresentationID' => id,
        'Number' => '${number ?? 0}',
        'Time' => '${time ?? 0}',
        _ => '${bandwidth ?? 0}',
      };
      return name == 'RepresentationID' ? value : value.padLeft(width, '0');
    });
  }

  List<HlsSegment> _fromTemplate(_Merged t) {
    final timescale = int.tryParse(t.attr('timescale') ?? '') ?? 1;
    final startNumber = int.tryParse(t.attr('startNumber') ?? '') ?? 1;
    final media = t.attr('media');
    if (media == null) throw const FormatException('SegmentTemplate without media');
    final initPattern = t.attr('initialization');
    final init = initPattern == null ? null : HlsInit(base.resolve(_fill(initPattern)), null);

    final segments = <HlsSegment>[];
    final timeline = t.child('SegmentTimeline');
    if (timeline != null) {
      var time = 0;
      var number = startNumber;
      for (final s in _children(timeline, 'S')) {
        final d = int.tryParse(s.getAttribute('d') ?? '');
        if (d == null || d <= 0) continue;
        final start = int.tryParse(s.getAttribute('t') ?? '');
        if (start != null) time = start;
        var repeat = int.tryParse(s.getAttribute('r') ?? '') ?? 0;
        if (repeat < 0) {
          // Repeat until the end of the period.
          final end = (_periodDuration * timescale).round();
          repeat = d == 0 ? 0 : ((end - time) / d).ceil() - 1;
        }
        for (var i = 0; i <= repeat; i++) {
          segments.add(
            HlsSegment(
              uri: base.resolve(_fill(media, number: number, time: time)),
              duration: d / timescale,
              sequence: number,
              init: init,
            ),
          );
          time += d;
          number++;
        }
      }
      return segments;
    }

    final duration = int.tryParse(t.attr('duration') ?? '');
    if (duration == null || duration <= 0 || _periodDuration <= 0) {
      throw const FormatException('SegmentTemplate without a length');
    }
    final count = (_periodDuration * timescale / duration).ceil();
    for (var i = 0; i < count; i++) {
      final number = startNumber + i;
      segments.add(
        HlsSegment(
          uri: base.resolve(_fill(media, number: number, time: i * duration)),
          duration: duration / timescale,
          sequence: number,
          init: init,
        ),
      );
    }
    return segments;
  }

  List<HlsSegment> _fromList(_Merged l) {
    final timescale = int.tryParse(l.attr('timescale') ?? '') ?? 1;
    final duration = int.tryParse(l.attr('duration') ?? '') ?? 0;
    final initElement = l.child('Initialization');
    HlsInit? init;
    if (initElement != null) {
      final source = initElement.getAttribute('sourceURL');
      init = HlsInit(source == null ? base : base.resolve(source), _range(initElement.getAttribute('range')));
    }
    final segments = <HlsSegment>[];
    var number = 0;
    for (final u in l.children('SegmentURL')) {
      final media = u.getAttribute('media');
      segments.add(
        HlsSegment(
          uri: media == null ? base : base.resolve(media),
          duration: timescale == 0 ? 0 : duration / timescale,
          sequence: number++,
          range: _range(u.getAttribute('mediaRange')),
          init: init,
        ),
      );
    }
    return segments;
  }

  static HlsRange? _range(String? spec) {
    if (spec == null) return null;
    final parts = spec.split('-');
    if (parts.length != 2) return null;
    final from = int.tryParse(parts[0]);
    final to = int.tryParse(parts[1]);
    if (from == null || to == null || to < from) return null;
    return HlsRange(from, to - from + 1);
  }
}

/// A segment element merged over its levels (representation first).
class _Merged {
  _Merged(this.levels);
  final List<XmlElement> levels;

  String? attr(String name) {
    for (final e in levels) {
      final v = e.getAttribute(name);
      if (v != null) return v;
    }
    return null;
  }

  XmlElement? child(String name) {
    for (final e in levels) {
      final c = _children(e, name).firstOrNull;
      if (c != null) return c;
    }
    return null;
  }

  Iterable<XmlElement> children(String name) {
    for (final e in levels) {
      final found = _children(e, name).toList();
      if (found.isNotEmpty) return found;
    }
    return const [];
  }
}

Iterable<XmlElement> _children(XmlElement e, String name) => e.childElements.where((c) => c.localName == name);

Uri _baseUrl(XmlElement e, Uri parent) {
  final text = _children(e, 'BaseURL').firstOrNull?.innerText.trim();
  return text == null || text.isEmpty ? parent : parent.resolve(text);
}

/// Seconds of an ISO 8601 duration ("PT1H2M3.5S", "P1DT2H").
double? parseIsoDuration(String? value) {
  if (value == null) return null;
  final m = RegExp(
    r'^P(?:(\d+(?:\.\d+)?)D)?(?:T(?:(\d+(?:\.\d+)?)H)?(?:(\d+(?:\.\d+)?)M)?(?:(\d+(?:\.\d+)?)S)?)?$',
  ).firstMatch(value.trim());
  if (m == null) return null;
  double part(int i) => double.tryParse(m.group(i) ?? '') ?? 0;
  return part(1) * 86400 + part(2) * 3600 + part(3) * 60 + part(4);
}
