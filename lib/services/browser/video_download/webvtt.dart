/// Fork: turns WebVTT subtitles (also several pieces joined, as HLS and
/// DASH deliver them) into one SubRip (`.srt`) file, which every player
/// reads next to a video.
String webVttToSrt(String vtt) {
  final cues = <({String start, String end, String text})>[];
  final seen = <String>{};
  final lines = vtt.replaceAll('\r\n', '\n').replaceAll('\r', '\n').split('\n');
  final timing = RegExp(r'^\s*((?:\d+:)?\d{1,2}:\d{2}[.,]\d{1,3})\s+-->\s+((?:\d+:)?\d{1,2}:\d{2}[.,]\d{1,3})');
  for (var i = 0; i < lines.length; i++) {
    final m = timing.firstMatch(lines[i]);
    if (m == null) continue;
    final text = <String>[];
    var j = i + 1;
    while (j < lines.length && lines[j].trim().isNotEmpty) {
      text.add(_cleanText(lines[j]));
      j++;
    }
    i = j;
    final body = text.where((t) => t.isNotEmpty).join('\n');
    if (body.isEmpty) continue;
    final start = _srtTime(m.group(1)!);
    final end = _srtTime(m.group(2)!);
    // Pieces often repeat a cue that spans their border.
    if (!seen.add('$start|$end|$body')) continue;
    cues.add((start: start, end: end, text: body));
  }
  final out = StringBuffer();
  for (final (i, c) in cues.indexed) {
    out
      ..writeln(i + 1)
      ..writeln('${c.start} --> ${c.end}')
      ..writeln(c.text)
      ..writeln();
  }
  return out.toString();
}

/// "01:02.5" / "1:02:03.456" → "00:01:02,500" / "01:02:03,456".
String _srtTime(String t) {
  final parts = t.replaceAll(',', '.').split(':');
  final h = parts.length == 3 ? int.parse(parts[0]) : 0;
  final m = int.parse(parts[parts.length - 2]);
  final secParts = parts.last.split('.');
  final s = int.parse(secParts[0]);
  final ms = int.parse(secParts.length > 1 ? secParts[1].padRight(3, '0').substring(0, 3) : '0');
  String two(int v) => v.toString().padLeft(2, '0');
  return '${two(h)}:${two(m)}:${two(s)},${ms.toString().padLeft(3, '0')}';
}

/// Keeps italic, bold and underline; drops voice, class and karaoke tags.
String _cleanText(String line) => line
    .replaceAll(RegExp(r'<(?!/?[ibu]>)[^>]*>'), '')
    .replaceAll('&amp;', '&')
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&nbsp;', ' ')
    .trim();
