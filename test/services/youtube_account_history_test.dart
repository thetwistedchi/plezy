import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/services/youtube/youtube_account_history.dart';

void main() {
  List<Map<String, dynamic>> videos(Iterable<int> ids, {num percent = 0}) => [
    for (final id in ids) {'id': 'v$id', 'p': percent},
  ];
  List<Object?> ids(List<Map<String, dynamic>> list) => [for (final i in list) i['id']];

  test('videos the account no longer lists stay, behind the ones it does', () {
    final merged = YouTubeAccountHistory.merge(videos([9, 8]), videos([7, 6, 5]));
    expect(ids(merged), ['v9', 'v8', 'v7', 'v6', 'v5']);
  });

  test('an empty answer keeps the list', () {
    expect(ids(YouTubeAccountHistory.merge(const [], videos([2, 1]))), ['v2', 'v1']);
  });

  test('a video watched again moves to the front once, with its new progress', () {
    final merged = YouTubeAccountHistory.merge(videos([1], percent: 80), videos([3, 2, 1], percent: 10));
    expect(ids(merged), ['v1', 'v3', 'v2']);
    expect(merged.first['p'], 80);
  });

  test('newer videos push out the oldest beyond 50', () {
    final merged = YouTubeAccountHistory.merge(videos([102, 101]), videos([for (var i = 100; i > 50; i--) i]));
    expect(merged, hasLength(YouTubeAccountHistory.maxItems));
    expect(ids(merged).first, 'v102');
    expect(ids(merged).last, 'v53');
  });
}
