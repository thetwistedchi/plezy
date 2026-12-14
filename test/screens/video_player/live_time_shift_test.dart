import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/mpv/mpv.dart';
import 'package:plezy/screens/video_player/live_time_shift.dart';

/// Records seeks; everything else is unused by the code under test.
class _SeekRecordingPlayer implements Player {
  final seeks = <Duration>[];
  bool throwOnSeek = false;

  @override
  String get playerType => 'tizen';

  @override
  Future<void> seek(Duration position) async {
    if (throwOnSeek) throw StateError('native seek refused');
    seeks.add(position);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  group('relativeSkipRoute', () {
    test('video on demand and DVR recordings use the player timeline', () {
      expect(relativeSkipRoute(isLive: false, hasLiveSeek: false), RelativeSkipRoute.playerTimeline);
      expect(relativeSkipRoute(isLive: false, hasLiveSeek: true), RelativeSkipRoute.playerTimeline);
    });

    test('time-shifted live TV uses the epoch accumulator', () {
      expect(relativeSkipRoute(isLive: true, hasLiveSeek: true), RelativeSkipRoute.liveEpoch);
    });

    test('live TV without a capture buffer drops the skip instead of seeking the player', () {
      expect(relativeSkipRoute(isLive: true, hasLiveSeek: false), RelativeSkipRoute.drop);
    });
  });

  group('startTimeShiftedLiveAtFirstSegment', () {
    test('a time-shifted open on a non-mpv player starts at the first segment', () async {
      final player = _SeekRecordingPlayer();

      expect(await startTimeShiftedLiveAtFirstSegment(player, timeShifted: true), isTrue);
      expect(player.seeks, [Duration.zero]);
    });

    test('an open at the live edge is left at the live edge', () async {
      final player = _SeekRecordingPlayer();

      expect(await startTimeShiftedLiveAtFirstSegment(player, timeShifted: false), isFalse);
      expect(player.seeks, isEmpty);
    });

    test('a refused seek does not fail the open', () async {
      final player = _SeekRecordingPlayer()..throwOnSeek = true;

      expect(await startTimeShiftedLiveAtFirstSegment(player, timeShifted: true), isFalse);
    });
  });
}
