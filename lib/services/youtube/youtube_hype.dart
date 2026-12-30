import 'package:flutter/foundation.dart';

import '../../utils/app_logger.dart';
import 'youtube_service.dart';
import 'youtube_tv_account.dart';

/// Fork: one row of the Hype leaderboard: the top 100 or a category.
class YtHypeShelf {
  YtHypeShelf({required this.title, required this.videos, this.playlistId});

  /// YouTube's English name ("Top 100", "Gaming").
  final String title;
  final List<YouTubeVideo> videos;

  /// The playlist with the whole list; the row holds only its first videos.
  final String? playlistId;
}

/// Fork: Hype on one video.
class YtVideoHype {
  const YtVideoHype({this.points = '', this.rank, this.params});

  /// As YouTube writes them ("19K"), empty when it names none.
  final String points;

  /// The place on the leaderboard, when the page names it.
  final int? rank;

  /// What the Hype button sends; null when this video can't be hyped.
  final String? params;
}

/// Fork: YouTube's answer to a hype.
class YtHypeResult {
  const YtHypeResult({required this.added, this.points = '', this.message = ''});

  /// Points the hype gave; 0 when YouTube didn't take it.
  final int added;

  /// The video's points afterwards ("19K").
  final String points;

  /// YouTube's note, e.g. that this week's hypes are used up.
  final String message;
}

/// Fork: the videos viewers hyped most in the account's country, as
/// youtube.com shows them under /feed/hype (sign-in with a code).
class YouTubeHype extends ChangeNotifier {
  YouTubeHype._();

  static final YouTubeHype instance = YouTubeHype._();

  /// YouTube renews the list every few minutes.
  static const maxAge = Duration(minutes: 10);

  List<YtHypeShelf> _shelves = const [];
  Map<String, int> _ranks = const {};
  DateTime? _readAt;
  bool loading = false;

  List<YtHypeShelf> get shelves => _shelves;

  /// The video's place in the top 100, if it has one.
  int? rankOf(String videoId) => _ranks[videoId];

  bool get stale {
    final at = _readAt;
    return at == null || DateTime.now().difference(at) >= maxAge;
  }

  /// False when the leaderboard could not be read; the last one stays.
  Future<bool> refresh() async {
    if (loading) return true;
    loading = true;
    notifyListeners();
    try {
      final page = await YouTubeTvAccount.instance.hypeLeaderboard();
      if (page == null) return false;
      final read = parse(page);
      appLogger.d('YouTube hype: ${read.shelves.length} rows, ${read.ranks.length} ranked videos');
      if (read.shelves.isEmpty) return false;
      _shelves = read.shelves;
      _ranks = read.ranks;
      _readAt = DateTime.now();
      return true;
    } catch (e) {
      appLogger.d('YouTube hype failed', error: e);
      return false;
    } finally {
      loading = false;
      notifyListeners();
    }
  }

  /// Videos can be hyped in their first week.
  static const window = Duration(days: 7);

  /// Points and button of a video; null when it has neither.
  Future<YtVideoHype?> ofVideo(String videoId) async {
    try {
      final rank = _ranks[videoId];
      final page = await YouTubeTvAccount.instance.webWatchPage(videoId);
      final own = page == null ? null : parseWatchPage(page, rank: rank);
      _log(videoId, 'account', page, own);
      if (own?.params != null) return own;
      // The account's answer left the button out: the public page may have it.
      final public = await YouTubeService.instance.publicWatchPage(videoId);
      final other = public == null ? null : parseWatchPage(public, rank: rank);
      _log(videoId, 'public', public, other);
      if (own == null || other == null) return own ?? other;
      return YtVideoHype(
        points: own.points.isNotEmpty ? own.points : other.points,
        rank: own.rank ?? other.rank,
        params: other.params,
      );
    } catch (e) {
      appLogger.d('YouTube hype of $videoId failed', error: e);
      return null;
    }
  }

  void _log(String videoId, String source, Map<String, dynamic>? page, YtVideoHype? hype) {
    final context = page?['responseContext'];
    final web = context is Map ? context['mainAppWebResponseContext'] : null;
    appLogger.d(
      'YouTube hype of $videoId, $source page (${YouTubeService.webVersion}): '
      '${page == null ? 'not read' : 'signed ${web is Map && web['loggedOut'] == false ? 'in' : 'out'}'}, '
      'points ${hype == null || hype.points.isEmpty ? 'none' : hype.points}, '
      'button ${hype?.params == null ? 'no' : 'yes'}',
    );
  }

  /// Hypes a video with [YtVideoHype.params]. Null when no answer came: the
  /// hype may or may not have counted, so it is never sent again by itself.
  Future<YtHypeResult?> send(String params) async {
    try {
      final answer = await YouTubeTvAccount.instance.sendHype(params);
      if (answer == null) return null;
      final result = parseAnswer(answer);
      appLogger.d('YouTube hype sent: ${result.added} points added, "${result.message}"');
      return result;
    } catch (e) {
      appLogger.d('YouTube hype failed', error: e);
      return null;
    }
  }

  @visibleForTesting
  static YtVideoHype? parseWatchPage(Map<String, dynamic> page, {int? rank}) {
    final contents = page['contents'];
    final watch = contents is Map ? contents['twoColumnWatchNextResults'] : null;
    // Not the related videos beside it.
    final own = watch is Map ? watch['results'] : null;
    String? params;
    var points = '';
    var place = rank;
    _walk(own, (o) {
      // "Thanks" (paid) opens through the same command: only the entry with
      // the Hype star is taken.
      final icon = o['icon'];
      final name = icon is Map ? icon['iconType'] : o['iconName'];
      if (params == null && name == 'STAR_SHOOTING') {
        _walk(o, (inner) {
          final command = inner['getPdgBuyFlowCommand'];
          final value = command is Map ? command['params'] : null;
          if (params == null && value is String && value.isNotEmpty) params = value;
        });
      }
      final link = o['superTitleLink'];
      if (link is Map) {
        final text = _text(link);
        points = RegExp(r'([\d.,]+[KMB]?) hype points?', caseSensitive: false).firstMatch(text)?.group(1) ?? points;
        if (text.toLowerCase().contains('hype')) {
          place ??= int.tryParse(RegExp(r'#(\d+)').firstMatch(text)?.group(1) ?? '');
        }
      }
    });
    if (params == null && points.isEmpty) return null;
    return YtVideoHype(points: points, rank: place, params: params);
  }

  @visibleForTesting
  static YtHypeResult parseAnswer(Map<String, dynamic> answer) {
    var added = 0;
    var points = '';
    var message = '';
    int? number(Object? node) => node is Map ? int.tryParse('${node['value']}') : null;
    _walk(answer, (o) {
      final entity = o['hypePointsEntity'];
      if (entity is Map) {
        final from = number(entity['expandedRollFromNumber'] ?? entity['compactRollFromNumber']);
        final to = number(entity['expandedRollToNumber'] ?? entity['compactRollToNumber']);
        if (from != null && to != null && to > from) added = to - from;
        final compact = entity['compactRollToNumber'];
        if (compact is Map && compact['text'] is String) points = compact['text'] as String;
      }
      final note = o['belowButtonText'];
      if (note is Map && note['content'] is String) message = note['content'] as String;
    });
    return YtHypeResult(added: added, points: points, message: message);
  }

  @visibleForTesting
  static ({List<YtHypeShelf> shelves, Map<String, int> ranks}) parse(Map<String, dynamic> page) {
    final shelves = <YtHypeShelf>[];
    final ranks = <String, int>{};
    _walk(page['contents'], (o) {
      final shelf = o['shelfRenderer'];
      if (shelf is! Map<String, dynamic>) return;
      final videos = <YouTubeVideo>[];
      _walk(shelf['content'], (item) {
        final r = item['gridVideoRenderer'];
        if (r is! Map<String, dynamic>) return;
        final video = _video(r);
        if (video == null) return;
        videos.add(video);
        final rank = _rank(r['badges']);
        if (rank != null) ranks[video.id] = rank;
      });
      if (videos.isEmpty) return;
      String? playlistId;
      _walk(shelf['menu'], (m) {
        final browse = m['browseEndpoint'];
        final id = browse is Map ? browse['browseId'] : null;
        if (playlistId == null && id is String && id.startsWith('VL')) playlistId = id.substring(2);
      });
      shelves.add(YtHypeShelf(title: _text(shelf['title']), videos: videos, playlistId: playlistId));
    });
    return (shelves: shelves, ranks: ranks);
  }

  static YouTubeVideo? _video(Map<String, dynamic> r) {
    final id = r['videoId'];
    if (id is! String || id.isEmpty) return null;
    // The feed knows the upload time and views; the leaderboard names neither.
    final known = YouTubeService.instance.feedVideo(id);
    var channelId = '';
    _walk(r['shortBylineText'], (o) {
      final browse = o['browseEndpoint'];
      final browseId = browse is Map ? browse['browseId'] : null;
      if (channelId.isEmpty && browseId is String && browseId.startsWith('UC')) channelId = browseId;
    });
    var seconds = 0;
    _walk(r['thumbnailOverlays'], (o) {
      final time = o['thumbnailOverlayTimeStatusRenderer'];
      if (seconds == 0 && time is Map) seconds = _clock(_text(time['text']));
    });
    return YouTubeVideo(
      id: id,
      title: _text(r['title']),
      channelId: channelId,
      channelTitle: _text(r['shortBylineText']),
      thumbnailUrl: 'https://i.ytimg.com/vi/$id/hqdefault.jpg',
      publishedAt: known?.publishedAt ?? DateTime.now(),
      publishedKnown: known?.publishedKnown ?? false,
      viewCount: known?.viewCount ?? 0,
      isShort: false,
      duration: Duration(seconds: seconds),
      hasDetails: seconds > 0,
    );
  }

  /// "#12 hyped".
  static int? _rank(Object? badges) {
    int? rank;
    _walk(badges, (o) {
      final label = o['label'];
      if (rank != null || label is! String) return;
      final digits = RegExp(r'^#(\d+)\b').firstMatch(label)?.group(1);
      if (digits != null) rank = int.parse(digits);
    });
    return rank;
  }

  static int _clock(String text) {
    var seconds = 0;
    for (final part in text.split(':')) {
      final n = int.tryParse(part.trim());
      if (n == null) return 0;
      seconds = seconds * 60 + n;
    }
    return seconds;
  }

  static String _text(Object? node) {
    if (node is! Map) return '';
    final simple = node['simpleText'];
    if (simple is String) return simple;
    final runs = node['runs'];
    return runs is List ? runs.map((r) => r is Map ? '${r['text'] ?? ''}' : '').join() : '';
  }

  static void _walk(Object? node, void Function(Map<String, dynamic>) visit) {
    if (node is Map<String, dynamic>) {
      visit(node);
      for (final value in node.values) {
        _walk(value, visit);
      }
    } else if (node is List) {
      for (final value in node) {
        _walk(value, visit);
      }
    }
  }
}
