import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/services/youtube/youtube_hype.dart';

Map<String, dynamic> _menuItem(String text, String icon, String params) => {
  'menuServiceItemRenderer': {
    'text': {'simpleText': text},
    'icon': {'iconType': icon},
    'serviceEndpoint': {
      'getPdgBuyFlowCommand': {'params': params},
    },
  },
};

Map<String, dynamic> _watchPage(List<Map<String, dynamic>> items, {String? title}) => {
  'contents': {
    'twoColumnWatchNextResults': {
      'results': {
        'items': items,
        if (title != null)
          'superTitleLink': {
            'runs': [
              {'text': title},
            ],
          },
      },
    },
  },
};

void main() {
  test('takes the Hype entry, never the paid Thanks one', () {
    final both = [_menuItem('Thanks', 'MONEY_HEART', 'PAID'), _menuItem('Hype', 'STAR_SHOOTING', 'FREE')];
    final hype = YouTubeHype.parseWatchPage(_watchPage(both, title: '19K hype points'));
    expect(hype?.params, 'FREE');
    expect(hype?.points, '19K');

    expect(YouTubeHype.parseWatchPage(_watchPage([both.first])), isNull);
  });

  test('reads the points a hype added', () {
    final result = YouTubeHype.parseAnswer({
      'hypePointsEntity': {
        'expandedRollFromNumber': {'text': '19,580', 'value': '19580'},
        'expandedRollToNumber': {'text': '19,800', 'value': '19800'},
        'compactRollToNumber': {'text': '19K', 'value': '19800'},
      },
    });
    expect(result.added, 220);
    expect(result.points, '19K');
    expect(YouTubeHype.parseAnswer(const {}).added, 0);
  });

  test('reads the leaderboard rows with their ranks', () {
    final page = YouTubeHype.parse({
      'contents': {
        'shelfRenderer': {
          'title': {'simpleText': 'Gaming'},
          'content': {
            'items': [
              {
                'gridVideoRenderer': {
                  'videoId': 'abc',
                  'title': {'simpleText': 'Title'},
                  'badges': [
                    {
                      'metadataBadgeRenderer': {'label': '#7 hyped'},
                    },
                  ],
                },
              },
            ],
          },
          'menu': {
            'browseEndpoint': {'browseId': 'VLlist'},
          },
        },
      },
    });
    expect(page.shelves.single.title, 'Gaming');
    expect(page.shelves.single.playlistId, 'list');
    expect(page.ranks['abc'], 7);
  });
}
