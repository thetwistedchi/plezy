import 'dart:io' show Platform;
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../utils/platform_detector.dart';

/// Fork: on Android phones and tablets the system bars are hidden and come
/// back with a swipe from the top or bottom edge. That swipe also reached
/// the page and scrolled it. A thin strip along both edges takes vertical
/// swipes that start there; taps and sideways swipes still go through.
class EdgeSwipeGuard extends StatelessWidget {
  const EdgeSwipeGuard({super.key, required this.child});

  final Widget child;

  static Widget _strip() => GestureDetector(
    behavior: HitTestBehavior.translucent,
    excludeFromSemantics: true,
    onVerticalDragStart: (_) {},
    onVerticalDragUpdate: (_) {},
    onVerticalDragEnd: (_) {},
  );

  @override
  Widget build(BuildContext context) {
    if (!Platform.isAndroid || PlatformDetector.isTV()) return child;
    final insets = MediaQuery.systemGestureInsetsOf(context);
    // The system's own gesture areas, at least a finger's edge wide.
    final top = math.max(insets.top, 24.0);
    final bottom = math.max(insets.bottom, 24.0);
    return Stack(
      textDirection: TextDirection.ltr,
      children: [
        Positioned.fill(child: child),
        Positioned(top: 0, left: 0, right: 0, height: top, child: _strip()),
        Positioned(bottom: 0, left: 0, right: 0, height: bottom, child: _strip()),
      ],
    );
  }
}
