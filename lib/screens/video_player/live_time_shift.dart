import '../../mpv/player/player.dart';
import '../../mpv/player/player_native.dart';
import '../../utils/app_logger.dart';

/// Where a relative skip (skip button, FF/RW key, hidden-chrome arrow) goes.
enum RelativeSkipRoute {
  /// Video on demand, DVR recordings included: the player's own timeline.
  playerTimeline,

  /// Time-shifted live TV: the epoch accumulator that re-opens the transcode.
  liveEpoch,

  /// Live TV with no capture buffer: there is no window to step through.
  drop,
}

/// Route a relative skip. Live TV without a capture buffer has nothing to
/// seek through; handing that skip to the player timeline made a non-mpv
/// player (Tizen's native player reports the live window as a duration)
/// jump around inside the live edge — a rewind could land ahead of the
/// picture. The screen's own transport handler already drops it; the
/// controls now agree.
RelativeSkipRoute relativeSkipRoute({required bool isLive, required bool hasLiveSeek}) {
  if (!isLive) return RelativeSkipRoute.playerTimeline;
  return hasLiveSeek ? RelativeSkipRoute.liveEpoch : RelativeSkipRoute.drop;
}

/// After a time-shifted live re-open on a player other than mpv, move to the
/// first segment of the replacement playlist.
///
/// A time-shift seek re-opens a Plex transcode that starts at the requested
/// offset and grows faster than real time. mpv is told to start at its first
/// segment (`live_start_index=0`, #2282); other players start an HLS live
/// playlist near its live edge, which by then lies ahead of the requested
/// point — so a skip back played later content than what was on screen
/// (#2100 on non-mpv players). The clock for those players is anchored on the
/// requested epoch at position zero, so position zero is where they must
/// start.
///
/// Returns whether a seek was issued.
Future<bool> startTimeShiftedLiveAtFirstSegment(Player player, {required bool timeShifted}) async {
  if (!timeShifted || player is PlayerNative) return false;
  appLogger.i('Live time-shift: starting the replacement playlist at its first segment (${player.playerType})');
  try {
    await player.seek(Duration.zero);
    return true;
  } catch (e) {
    appLogger.w('Live time-shift: first-segment seek failed: $e');
    return false;
  }
}
