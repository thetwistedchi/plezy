import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../theme/page_backdrop.dart';
import '../theme/retrowave_colors.dart';

/// The 1 px line under the last frosted bar (violet in retrowave).
Color frostedBarEdge(BuildContext context) => RetroColors.isActive(context)
    ? RetroColors.violet.withValues(alpha: 0.55)
    : Theme.of(context).colorScheme.outlineVariant;

/// Fork: the background of bars that content scrolls under (a page's top
/// bar, its filter bar): the page colour, partly see-through over a blur,
/// so both bars look the same and titles stay readable.
class FrostedBar extends StatelessWidget {
  const FrostedBar({super.key, this.child});

  final Widget? child;

  @override
  Widget build(BuildContext context) {
    return ClipRect(
      child: BackdropFilter(
        filter: ui.ImageFilter.blur(sigmaX: 14, sigmaY: 14),
        child: ColoredBox(
          color: Theme.of(context).pageColor.withValues(alpha: 0.78),
          child: child ?? const SizedBox.expand(),
        ),
      ),
    );
  }
}
