import 'package:flutter/foundation.dart';

import '../utils/tizen_build.dart';
import 'media_source_info.dart';

/// Audio a TV's own player cannot decode, and how playback works around it.
///
/// Every other build plays through mpv (or ExoPlayer/AVPlayer) and decodes
/// any audio codec, so none of this applies there. A Samsung TV plays through
/// its hardware media pipeline instead, and Samsung TVs from 2018 on have no
/// DTS decoder (and cannot pass DTS out over ARC/eARC either), no TrueHD
/// decoder, and no FLAC in video containers (Samsung's TV media
/// specifications list AC3, DD+, AAC, MP3, LPCM, Opus, Vorbis, WMA and AC-4).
/// Played directly, such a track is silent or the file fails to start.
///
/// The official Plex app's answer is the one used here: when the track that
/// would play is one of those, prefer another track in the same language the
/// TV can play ([compatibleAudioSibling]), and otherwise have the server copy
/// the video untouched and convert only the audio (to Dolby Digital or AAC,
/// keeping surround), which Plex calls Direct Stream.
class TvAudioSupport {
  TvAudioSupport._();

  @visibleForTesting
  static bool? debugLimitedOverride;

  /// Whether this build's player has the codec limits above.
  static bool get isLimited => debugLimitedOverride ?? kTizenBuild;

  /// Whether the player can decode [codec] (a server-reported codec name).
  /// An unknown or missing codec counts as decodable: only a known-bad codec
  /// may cost the user a conversion.
  static bool canDecode(String? codec) {
    if (!isLimited) return true;
    final name = codec?.trim().toLowerCase();
    if (name == null || name.isEmpty) return true;
    return !_undecodable(name);
  }

  static bool _undecodable(String name) =>
      name.startsWith('dts') || // dts, dts-hd, dts-ma, dtshd (Jellyfin, Emby)
      name.startsWith('dca') || // dca, dca-ma (Plex, FFmpeg)
      name == 'truehd' ||
      name == 'mlp' ||
      name == 'flac' ||
      name == 'alac';

  /// Audio codecs to list in a MediaBrowser HLS transcoding profile on this
  /// build: [all] with the undecodable ones removed, so the server never
  /// copies DTS or TrueHD into a stream the TV would play silent, and with
  /// AC3 first. The server encodes converted audio to the first codec in the
  /// list, and Dolby Digital keeps 5.1 intact through the TV's optical, ARC
  /// and eARC outputs, where multichannel AAC is mixed down to stereo, which
  /// is also why Plex picks AC3 for surround. A copyable source codec that is
  /// listed is still copied, whatever its place.
  static String transcodeAudioCodecs(String all) {
    if (!isLimited) return all;
    final codecs = all.split(',').where(canDecode).toList();
    if (codecs.remove('ac3')) codecs.insert(0, 'ac3');
    return codecs.join(',');
  }

  /// The track to play instead of [chosen] when the player cannot decode it:
  /// a decodable track in the same language, not a commentary, with the most
  /// channels. Null when [chosen] is fine or no such track exists (the server
  /// then converts the audio).
  static MediaAudioTrack? compatibleAudioSibling(MediaAudioTrack? chosen, List<MediaAudioTrack> tracks) {
    if (chosen == null || canDecode(chosen.codec)) return null;
    final language = _language(chosen);
    MediaAudioTrack? best;
    for (final track in tracks) {
      if (track.id == chosen.id || !canDecode(track.codec) || _isCommentary(track)) continue;
      if (_language(track) != language) continue;
      if (best == null || (track.channels ?? 0) > (best.channels ?? 0)) best = track;
    }
    return best;
  }

  static String? _language(MediaAudioTrack track) {
    final code = (track.languageCode ?? track.language)?.trim().toLowerCase();
    return code == null || code.isEmpty || code == 'und' ? null : code;
  }

  static bool _isCommentary(MediaAudioTrack track) {
    final label = '${track.title ?? ''} ${track.displayTitle ?? ''}'.toLowerCase();
    return label.contains('commentary');
  }
}
