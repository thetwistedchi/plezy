import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/services/retrowave/letterbox_memory.dart';

void main() {
  test('a file keeps its key whatever the sign-in in its address', () {
    final a = LetterboxMemory.keyFor('https://server:32400/library/parts/1/2/file.mkv?X-Plex-Token=a', 1920, 1080);
    final b = LetterboxMemory.keyFor('https://server:32400/library/parts/1/2/file.mkv?X-Plex-Token=b', 1920, 1080);
    expect(a, isNotNull);
    expect(a, b);
    expect(LetterboxMemory.keyFor(r'D:\Films\A.mkv', 1920, 1080), isNotNull);
  });

  test('a converted stream has no key: its address is the same for every title', () {
    expect(
      LetterboxMemory.keyFor('https://server:32400/video/:/transcode/universal/start.m3u8?path=%2F1', 1920, 1080),
      isNull,
    );
    expect(LetterboxMemory.keyFor(null, 1920, 1080), isNull);
  });
}
