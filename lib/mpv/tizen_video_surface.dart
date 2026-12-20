import 'package:flutter/material.dart';
import 'package:video_player_videohole/video_player.dart' as vh;

import 'player/platform/player_tizen.dart';
import 'tizen_subtitle_style.dart';

/// Hosts the native player's hole-punch [vh.VideoPlayer] for a [PlayerTizen] and draws
/// the text captions the native player decodes from the selected subtitle track.
class TizenVideoSurface extends StatelessWidget {
  const TizenVideoSurface({super.key, required this.player});

  final PlayerTizen player;

  @override
  Widget build(BuildContext context) {
    if (player.audioOnly) return const SizedBox.expand();
    return ValueListenableBuilder<vh.VideoPlayerController?>(
      valueListenable: player.controller,
      builder: (context, controller, _) {
        if (controller == null) return const SizedBox.expand();
        return Stack(
          fit: StackFit.expand,
          children: [
            _ScaledVideo(player: player, controller: controller),
            _Captions(player: player, controller: controller),
          ],
        );
      },
    );
  }
}

class _ScaledVideo extends StatelessWidget {
  const _ScaledVideo({required this.player, required this.controller});

  final PlayerTizen player;
  final vh.VideoPlayerController controller;

  @override
  Widget build(BuildContext context) {
    // The hole widget reports its own laid-out box (localToGlobal + size) to
    // the hardware plane, so the fit is computed here as real layout rather
    // than through a FittedBox/Transform, whose scale the plane never sees.
    return ListenableBuilder(
      listenable: Listenable.merge([player.boxFitMode, player.videoZoom, controller]),
      builder: (context, _) {
        return LayoutBuilder(
          builder: (context, constraints) {
            final box = constraints.biggest;
            final size = controller.value.size;
            final mode = player.boxFitMode.value;
            final zoom = player.videoZoom.value;
            final video = vh.VideoPlayer(controller);
            if (size.width <= 0 || size.height <= 0 || mode == 2 || !box.isFinite) {
              return SizedBox.expand(child: video);
            }
            final videoAspect = size.width / size.height;
            final boxAspect = box.width / box.height;
            final widthLimited = mode == 1 ? videoAspect < boxAspect : videoAspect > boxAspect;
            var w = widthLimited ? box.width : box.height * videoAspect;
            var h = widthLimited ? box.width / videoAspect : box.height;
            w *= zoom;
            h *= zoom;
            return OverflowBox(
              minWidth: w,
              maxWidth: w,
              minHeight: h,
              maxHeight: h,
              child: SizedBox(width: w, height: h, child: video),
            );
          },
        );
      },
    );
  }
}

class _Captions extends StatelessWidget {
  const _Captions({required this.player, required this.controller});

  static Duration _cueEnd(vh.Caption caption) {
    if (caption.end > caption.start) return caption.end;
    final ms = (1500 + 70 * caption.text.trim().length).clamp(1500, 7000);
    return caption.start + Duration(milliseconds: ms);
  }

  final PlayerTizen player;
  final vh.VideoPlayerController controller;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([player.captionsVisible, player.subtitleStyle, controller]),
      builder: (context, _) {
        if (!player.captionsVisible.value) return const SizedBox.shrink();
        final v = controller.value;
        final caption = v.caption;
        // The plugin drops the native cue duration (caption.end == start), so
        // hold each cue for a reading-time estimate; the next cue replaces it.
        if (caption.text.trim().isEmpty || v.position < caption.start || v.position > _cueEnd(caption)) {
          return const SizedBox.shrink();
        }
        final text = caption.text.trim();
        if (text.isEmpty) return const SizedBox.shrink();
        return TizenCaptionOverlay(text: text, style: player.subtitleStyle.value);
      },
    );
  }
}

/// Renders a single Tizen caption cue using [TizenSubtitleStyle].
///
/// Exposed directly so widget tests can verify size, placement, background box,
/// color, border, bold, and italic mapping without a native videohole player.
class TizenCaptionOverlay extends StatelessWidget {
  const TizenCaptionOverlay({super.key, required this.text, required this.style});

  final String text;
  final TizenSubtitleStyle style;

  @override
  Widget build(BuildContext context) {
    final height = MediaQuery.sizeOf(context).height;
    final placement = style.resolvePlacement(height);
    final bgColor = style.resolveBackgroundColor();
    final textWidget = Text(
      text,
      textAlign: TextAlign.center,
      style: TextStyle(
        color: style.resolveTextColor(),
        fontSize: style.resolveFontSize(height),
        fontWeight: style.bold ? FontWeight.bold : FontWeight.normal,
        fontStyle: style.italic ? FontStyle.italic : FontStyle.normal,
        height: 1.2,
        shadows: style.resolveShadows(),
      ),
    );

    return Padding(
      padding: placement.padding,
      child: Align(
        alignment: placement.alignment,
        child: bgColor != null
            ? DecoratedBox(
                decoration: BoxDecoration(color: bgColor, borderRadius: const BorderRadius.all(Radius.circular(6))),
                child: Padding(padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6), child: textWidget),
              )
            : textWidget,
      ),
    );
  }
}
