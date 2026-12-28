import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/services/youtube/youtube_player_stamp.dart';

void main() {
  test('the player version is read with escaped and plain slashes', () {
    expect(
      YouTubePlayerStamp.playerIdIn(
        r"var scriptUrl = 'https:\/\/www.youtube.com\/s\/player\/0004de42\/www-widgetapi.vflset\/www-widgetapi.js';",
      ),
      '0004de42',
    );
    expect(YouTubePlayerStamp.playerIdIn('"/s/player/8c3fda2d/tv-player-ias.vflset/tv-player-ias.js"'), '8c3fda2d');
    expect(YouTubePlayerStamp.playerIdIn('<html></html>'), isNull);
  });

  test("the TV player's stamp has eight digits", () {
    expect(YouTubePlayerStamp.stampIn('h.Mb={signatureTimestamp:20788001,cpn:"x"}'), 20788001);
    // The web player's five digits, as the TV player has them.
    expect(YouTubePlayerStamp.stampIn('a={signatureTimestamp:20795,b:1}'), 20795001);
    expect(YouTubePlayerStamp.stampIn('{sts: 20795}'), 20795001);
  });

  test('a stamp cut off at the end of a piece waits for the rest', () {
    expect(YouTubePlayerStamp.stampIn('a={signatureTimestamp:20788'), isNull);
    expect(YouTubePlayerStamp.stampIn('a={signatureTimestamp:2078800'), isNull);
    expect(YouTubePlayerStamp.stampIn('nothing here'), isNull);
  });
}
