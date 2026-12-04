import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../media/media_backend.dart';
import '../theme/retrowave_colors.dart';
import 'retro_glyphs.dart';

/// Tiny SVG badge for a [MediaBackend] (Plex chevron / Jellyfin or Emby mark).
/// All assets render in `currentColor` so they pick up whatever foreground
/// the parent provides — pass [color] to override, otherwise inherits from
/// [DefaultTextStyle] / `IconTheme`.
class BackendBadge extends StatelessWidget {
  final MediaBackend backend;
  final double size;
  final Color? color;

  const BackendBadge({super.key, required this.backend, this.size = 16, this.color, this.retroOpacity});

  /// Fork: the neon version's opacity (the sidebar dims it like its icons).
  final double? retroOpacity;

  @override
  Widget build(BuildContext context) {
    final tint =
        color ??
        DefaultTextStyle.of(context).style.color ??
        IconTheme.of(context).color ??
        Theme.of(context).colorScheme.onSurface;
    // Fork: neon versions in the retrowave theme.
    if (RetroColors.isActive(context)) {
      return RetroGlyph(
        switch (backend) {
          MediaBackend.plex => RetroGlyphs.plexServer,
          MediaBackend.jellyfin => RetroGlyphs.jellyfinServer,
          MediaBackend.emby => RetroGlyphs.embyServer,
        },
        size: size,
        opacity: retroOpacity ?? 1,
        glow: size >= 16,
      );
    }
    final asset = switch (backend) {
      MediaBackend.plex => 'assets/plex_chevron.svg',
      MediaBackend.jellyfin => 'assets/jellyfin_icon.svg',
      MediaBackend.emby => 'assets/emby_icon.svg',
    };
    return SvgPicture.asset(
      asset,
      width: size,
      height: size,
      theme: SvgTheme(currentColor: tint),
    );
  }
}
