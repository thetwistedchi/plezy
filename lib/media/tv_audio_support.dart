import 'package:flutter/foundation.dart';

import '../services/retrowave/series_skip.dart';
import '../services/settings_service.dart';
import '../utils/tizen_build.dart';
import 'media_item.dart';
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
  ///
  /// [convertAac] also refuses AAC (see [convertsAac]).
  static bool canDecode(String? codec, {bool convertAac = false}) {
    if (!isLimited) return true;
    if (convertAac && isAac(codec)) return false;
    final name = codec?.trim().toLowerCase();
    if (name == null || name.isEmpty) return true;
    return !_undecodable(name);
  }

  static bool isAac(String? codec) => codec?.trim().toLowerCase().startsWith('aac') ?? false;

  /// Where the sound repair is kept for [item]: its series, or the item itself
  /// for a movie.
  static String _titleKey(MediaItem item) => SeriesSkip.keyOf(item) ?? item.globalKey;

  /// Whether AAC sound of [item] is converted. Samsung's AAC decoder can go
  /// silent at a fixed spot of a track every other player handles, and stays
  /// silent until the next seek; Dolby Digital plays through. The TV reports
  /// no error for it, so the viewer switches this on.
  static bool convertsAac(MediaItem item) {
    if (!isLimited) return false;
    final settings = SettingsService.instanceOrNull;
    if (settings == null) return false;
    return settings.read(SettingsService.convertAacAlways) ||
        settings.read(SettingsService.convertAacTitles).contains(_titleKey(item));
  }

  /// Switches the sound repair on or off for the series or movie of [item].
  static Future<void> setConvertsAac(MediaItem item, bool enabled) async {
    final key = _titleKey(item);
    final settings = SettingsService.instance;
    await settings.write(SettingsService.convertAacTitles, [
      for (final other in settings.read(SettingsService.convertAacTitles))
        if (other != key) other,
      if (enabled) key,
    ]);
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
  static MediaAudioTrack? compatibleAudioSibling(
    MediaAudioTrack? chosen,
    List<MediaAudioTrack> tracks, {
    bool convertAac = false,
  }) {
    if (chosen == null || canDecode(chosen.codec, convertAac: convertAac)) return null;
    final language = _language(chosen);
    MediaAudioTrack? best;
    for (final track in tracks) {
      if (track.id == chosen.id || !canDecode(track.codec, convertAac: convertAac) || _isCommentary(track)) continue;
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
