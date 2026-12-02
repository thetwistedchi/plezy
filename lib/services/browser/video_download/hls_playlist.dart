import 'dart:typed_data';

/// Fork: the parts of an HLS playlist (RFC 8216) the video downloader needs.
/// A master playlist lists qualities ([HlsVariant]); a media playlist lists
/// the pieces of one quality ([HlsSegment]).
sealed class HlsPlaylist {
  const HlsPlaylist();

  /// Parses [text], fetched from [base]. Returns null when it isn't HLS.
  static HlsPlaylist? parse(String text, Uri base) {
    final lines = text.split(RegExp(r'\r?\n')).map((l) => l.trim()).where((l) => l.isNotEmpty).toList();
    if (lines.isEmpty || !lines.first.startsWith('#EXTM3U')) return null;
    if (lines.any((l) => l.startsWith('#EXT-X-STREAM-INF'))) return HlsMaster._parse(lines, base);
    return HlsMedia._parse(lines, base);
  }
}

/// One `KEY=value` attribute list (`#EXT-X-…:A=1,B="x,y"`).
Map<String, String> _attributes(String line) {
  final colon = line.indexOf(':');
  final text = colon < 0 ? '' : line.substring(colon + 1);
  final result = <String, String>{};
  final pattern = RegExp(r'([A-Z0-9-]+)=("[^"]*"|[^,]*)');
  for (final m in pattern.allMatches(text)) {
    var value = m.group(2)!;
    if (value.length >= 2 && value.startsWith('"') && value.endsWith('"')) {
      value = value.substring(1, value.length - 1);
    }
    result[m.group(1)!] = value;
  }
  return result;
}

class HlsVariant {
  HlsVariant({required this.uri, this.bandwidth, this.width, this.height, this.audioGroup});

  final Uri uri;
  final int? bandwidth;
  final int? width;
  final int? height;

  /// The AUDIO group this quality plays its sound from, if any.
  final String? audioGroup;

  /// "1080p", or the bitrate when the size isn't given.
  String get label {
    if (height != null) return '${height}p';
    if (bandwidth != null) return '${(bandwidth! / 1000).round()} kbit/s';
    return '?';
  }
}

class HlsMaster extends HlsPlaylist {
  HlsMaster(this.variants, this.separateAudioGroups);

  /// Best first.
  final List<HlsVariant> variants;

  /// AUDIO groups whose sound comes from its own playlist (not in the video).
  final Set<String> separateAudioGroups;

  /// Whether [v]'s sound is in a separate playlist (needs joining).
  bool hasSeparateAudio(HlsVariant v) => v.audioGroup != null && separateAudioGroups.contains(v.audioGroup);

  static HlsMaster _parse(List<String> lines, Uri base) {
    final variants = <HlsVariant>[];
    final audioWithUri = <String>{};
    final audioWithoutUri = <String>{};
    for (var i = 0; i < lines.length; i++) {
      final line = lines[i];
      if (line.startsWith('#EXT-X-MEDIA:')) {
        final a = _attributes(line);
        if (a['TYPE'] != 'AUDIO') continue;
        final group = a['GROUP-ID'];
        if (group == null) continue;
        (a['URI'] != null ? audioWithUri : audioWithoutUri).add(group);
      } else if (line.startsWith('#EXT-X-STREAM-INF')) {
        final a = _attributes(line);
        // The next line that isn't a tag is the quality's playlist.
        var j = i + 1;
        while (j < lines.length && lines[j].startsWith('#')) {
          j++;
        }
        if (j >= lines.length) break;
        final resolution = a['RESOLUTION']?.split('x');
        variants.add(
          HlsVariant(
            uri: base.resolve(lines[j]),
            bandwidth: int.tryParse(a['AVERAGE-BANDWIDTH'] ?? a['BANDWIDTH'] ?? ''),
            width: resolution?.length == 2 ? int.tryParse(resolution![0]) : null,
            height: resolution?.length == 2 ? int.tryParse(resolution![1]) : null,
            audioGroup: a['AUDIO'],
          ),
        );
        i = j;
      }
    }
    variants.sort((a, b) {
      final h = (b.height ?? 0).compareTo(a.height ?? 0);
      return h != 0 ? h : (b.bandwidth ?? 0).compareTo(a.bandwidth ?? 0);
    });
    // Same size twice (e.g. two bitrates of 720p): keep the better one.
    final seen = <String>{};
    final unique = [
      for (final v in variants)
        if (v.height == null || seen.add('${v.height}')) v,
    ];
    // A group with a rendition inside the video counts as muxed.
    return HlsMaster(unique, audioWithUri.difference(audioWithoutUri));
  }
}

/// How a piece is encrypted (`#EXT-X-KEY`).
class HlsKey {
  HlsKey({required this.method, this.uri, this.iv, this.keyFormat});

  /// NONE, AES-128 or SAMPLE-AES(-CTR).
  final String method;
  final Uri? uri;
  final Uint8List? iv;
  final String? keyFormat;

  bool get isNone => method == 'NONE';

  /// Plain AES-128 with its key next to the stream: decryptable. Anything
  /// else (SAMPLE-AES, FairPlay/Widevine key formats) is copy protection.
  bool get isPlainAes =>
      method == 'AES-128' && uri != null && (keyFormat == null || keyFormat == 'identity');
}

/// A byte range within a file (`#EXT-X-BYTERANGE` / `BYTERANGE=`).
class HlsRange {
  const HlsRange(this.offset, this.length);
  final int offset;
  final int length;

  String get header => 'bytes=$offset-${offset + length - 1}';
}

/// The start of the video data (`#EXT-X-MAP`, for fragmented MP4 streams).
class HlsInit {
  const HlsInit(this.uri, this.range);
  final Uri uri;
  final HlsRange? range;

  @override
  bool operator ==(Object other) =>
      other is HlsInit && other.uri == uri && other.range?.offset == range?.offset && other.range?.length == range?.length;

  @override
  int get hashCode => Object.hash(uri, range?.offset, range?.length);
}

class HlsSegment {
  HlsSegment({required this.uri, required this.duration, required this.sequence, this.range, this.key, this.init});

  final Uri uri;
  final double duration;

  /// Media sequence number (the default decryption IV).
  final int sequence;
  final HlsRange? range;
  final HlsKey? key;
  final HlsInit? init;
}

class HlsMedia extends HlsPlaylist {
  HlsMedia({required this.segments, required this.ended});

  final List<HlsSegment> segments;

  /// `#EXT-X-ENDLIST`: a finished video, not a live stream.
  final bool ended;

  double get duration => segments.fold(0, (sum, s) => sum + s.duration);

  /// Fragmented MP4 pieces (with an init section) rather than MPEG-TS.
  bool get isFragmentedMp4 => segments.any((s) => s.init != null);

  /// A piece encrypted in a way only a licensed player can open.
  bool get isProtected => segments.any((s) => s.key != null && !s.key!.isNone && !s.key!.isPlainAes);

  static HlsRange? _range(String spec, int nextOffset) {
    final parts = spec.split('@');
    final length = int.tryParse(parts[0]);
    if (length == null) return null;
    final offset = parts.length > 1 ? int.tryParse(parts[1]) ?? nextOffset : nextOffset;
    return HlsRange(offset, length);
  }

  static Uint8List? _iv(String? hex) {
    if (hex == null) return null;
    var h = hex.toLowerCase();
    if (h.startsWith('0x')) h = h.substring(2);
    h = h.padLeft(32, '0');
    if (h.length != 32) return null;
    final bytes = Uint8List(16);
    for (var i = 0; i < 16; i++) {
      final b = int.tryParse(h.substring(i * 2, i * 2 + 2), radix: 16);
      if (b == null) return null;
      bytes[i] = b;
    }
    return bytes;
  }

  static HlsMedia _parse(List<String> lines, Uri base) {
    final segments = <HlsSegment>[];
    var sequence = 0;
    var ended = false;
    double? duration;
    HlsRange? range;
    HlsKey? key;
    HlsInit? init;
    final rangeEnds = <Uri, int>{};
    for (final line in lines) {
      if (line.startsWith('#EXT-X-MEDIA-SEQUENCE:')) {
        sequence = int.tryParse(line.substring(22)) ?? 0;
      } else if (line.startsWith('#EXTINF:')) {
        duration = double.tryParse(line.substring(8).split(',').first) ?? 0;
      } else if (line.startsWith('#EXT-X-BYTERANGE:')) {
        range = _range(line.substring(17), -1);
      } else if (line.startsWith('#EXT-X-KEY:')) {
        final a = _attributes(line);
        final method = a['METHOD'] ?? 'NONE';
        key = method == 'NONE'
            ? null
            : HlsKey(
                method: method,
                uri: a['URI'] == null ? null : base.resolve(a['URI']!),
                iv: _iv(a['IV']),
                keyFormat: a['KEYFORMAT'],
              );
      } else if (line.startsWith('#EXT-X-MAP:')) {
        final a = _attributes(line);
        final uri = a['URI'];
        if (uri != null) init = HlsInit(base.resolve(uri), a['BYTERANGE'] == null ? null : _range(a['BYTERANGE']!, 0));
      } else if (line.startsWith('#EXT-X-ENDLIST')) {
        ended = true;
      } else if (!line.startsWith('#')) {
        final uri = base.resolve(line);
        var r = range;
        // A range without an offset continues after the previous one.
        if (r != null && r.offset < 0) r = HlsRange(rangeEnds[uri] ?? 0, r.length);
        if (r != null) rangeEnds[uri] = r.offset + r.length;
        segments.add(HlsSegment(uri: uri, duration: duration ?? 0, sequence: sequence, range: r, key: key, init: init));
        sequence++;
        duration = null;
        range = null;
      }
    }
    return HlsMedia(segments: segments, ended: ended);
  }
}
