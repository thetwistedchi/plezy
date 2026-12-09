import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../navigation/profile_navigation_scope.dart';
import '../services/settings_service.dart';
import '../theme/retrowave_colors.dart';
import '../widgets/app_icon.dart';
import 'layout_constants.dart';
import 'platform_detector.dart';

/// Global key for the root ScaffoldMessenger, allowing snackbars to survive navigation.
final rootScaffoldMessengerKey = GlobalKey<ScaffoldMessengerState>();

/// Types of snackbars available in the app
enum SnackBarType { info, success, error }

const double _kDesktopSnackBarMaxWidth = 480.0;
const double _kDesktopSnackBarHorizontalInset = 16.0;
const EdgeInsets _kDismissibleSnackBarPadding = EdgeInsets.symmetric(horizontal: 16, vertical: 14);

/// Fork: how long a message with a button stays, from the setting (5 s by
/// default). Flutter keeps such messages until closed unless told otherwise.
({Duration duration, bool persist}) actionSnackBarTiming() {
  final seconds = SettingsService.instance.read(SettingsService.actionMessageSeconds);
  return seconds <= 0
      ? (duration: const Duration(days: 1), persist: true)
      : (duration: Duration(seconds: seconds), persist: false);
}

/// Utility functions for showing snackbars throughout the application

SnackBar _buildSnackBar(
  BuildContext context,
  ScaffoldMessengerState messenger, {
  required Widget content,
  required Color? backgroundColor,
  required Duration duration,
  bool? dismissible,
  ShapeBorder? shape,
}) {
  final isDesktop = PlatformDetector.isDesktopOS();
  final tapToDismiss = dismissible ?? isDesktop;
  final body = tapToDismiss
      ? MouseRegion(
          cursor: SystemMouseCursors.click,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => messenger.hideCurrentSnackBar(reason: SnackBarClosedReason.dismiss),
            child: Padding(padding: _kDismissibleSnackBarPadding, child: content),
          ),
        )
      : content;

  return SnackBar(
    content: body,
    backgroundColor: backgroundColor,
    duration: duration,
    behavior: isDesktop ? SnackBarBehavior.floating : null,
    width: isDesktop ? _desktopSnackBarWidth(context) : null,
    padding: tapToDismiss ? EdgeInsets.zero : null,
    shape: shape,
  );
}

/// Fork: success and error messages in the theme's own colours (instead of
/// plain green and red bars), with a check mark or a warning sign before the
/// text and a thin rim in that colour.
Color _tone(BuildContext context, SnackBarType type) {
  final retro = RetroColors.isActive(context);
  return switch (type) {
    SnackBarType.success => retro ? const Color(0xFF00E5FF) : const Color(0xFF4CAF50),
    SnackBarType.error => retro ? const Color(0xFFFF4D6D) : const Color(0xFFEF5350),
    SnackBarType.info => Colors.transparent,
  };
}

Widget _messageContent(BuildContext context, String message, SnackBarType type) {
  if (type == SnackBarType.info) return Text(message);
  final tone = _tone(context, type);
  return Row(
    children: [
      AppIcon(
        type == SnackBarType.success ? Symbols.check_circle_rounded : Symbols.error_rounded,
        fill: 1,
        size: 20,
        color: tone,
        // The neon check on retrowave; the warning sign keeps its colour.
        retro: type == SnackBarType.success,
        retroGlow: false,
      ),
      const SizedBox(width: 12),
      Expanded(child: Text(message)),
    ],
  );
}

ShapeBorder? _messageShape(BuildContext context, SnackBarType type) {
  if (type == SnackBarType.info) return null;
  return RoundedRectangleBorder(
    borderRadius: const BorderRadius.all(Radius.circular(12)),
    side: BorderSide(color: _tone(context, type).withValues(alpha: 0.75)),
  );
}

double _desktopSnackBarWidth(BuildContext context) {
  final windowWidth = MediaQuery.maybeSizeOf(context)?.width;
  if (windowWidth == null) return _kDesktopSnackBarMaxWidth;

  final insetPadding = SnackBarTheme.of(context).insetPadding;
  final horizontalInset = insetPadding == null
      ? _kDesktopSnackBarHorizontalInset * 2
      : insetPadding.left + insetPadding.right;
  final availableWidth = windowWidth - horizontalInset;
  final width = availableWidth > 0 ? availableWidth : windowWidth;
  return width < _kDesktopSnackBarMaxWidth ? width : _kDesktopSnackBarMaxWidth;
}

(Color?, Duration) _snackBarStyle(SnackBarType type) => switch (type) {
  SnackBarType.info => (null, AppDurations.snackBarDefault),
  SnackBarType.success => (null, AppDurations.snackBarDefault),
  SnackBarType.error => (null, AppDurations.snackBarLong),
};

void showSnackBar(
  BuildContext context,
  String message, {
  SnackBarType type = SnackBarType.info,
  Duration? duration,
  bool? dismissible,
}) {
  if (!context.mounted) return;

  final (backgroundColor, defaultDuration) = _snackBarStyle(type);
  final messenger = ScaffoldMessenger.of(context);
  messenger.showSnackBar(
    _buildSnackBar(
      context,
      messenger,
      content: _messageContent(context, message, type),
      backgroundColor: backgroundColor,
      duration: duration ?? defaultDuration,
      dismissible: dismissible,
      shape: _messageShape(context, type),
    ),
  );
}

void showAppSnackBar(BuildContext context, String message, {Duration? duration}) {
  showSnackBar(context, message, type: SnackBarType.info, duration: duration);
}

void showErrorSnackBar(BuildContext context, String message) {
  showSnackBar(context, message, type: SnackBarType.error);
}

/// Shows an error snackbar using the root ScaffoldMessenger (survives navigation).
void showGlobalErrorSnackBar(String message) {
  final messenger = rootScaffoldMessengerKey.currentState;
  if (messenger == null) return;
  messenger.showSnackBar(
    _buildSnackBar(
      messenger.context,
      messenger,
      content: _messageContent(messenger.context, message, SnackBarType.error),
      backgroundColor: null,
      duration: AppDurations.snackBarLong,
      shape: _messageShape(messenger.context, SnackBarType.error),
    ),
  );
}

/// Shows an info snackbar through the main-screen messenger when available
/// (so it floats above the mobile NavigationBar), falling back to the root
/// messenger when the main screen is not mounted.
void showMainSnackBar(String message, {Duration duration = AppDurations.snackBarDefault}) {
  final messenger = profileNavigationRegistry.mainScaffoldMessenger ?? rootScaffoldMessengerKey.currentState;
  if (messenger == null) return;
  messenger
    ..removeCurrentSnackBar()
    ..showSnackBar(
      _buildSnackBar(messenger.context, messenger, content: Text(message), backgroundColor: null, duration: duration),
    );
}

void showSuccessSnackBar(BuildContext context, String message) {
  showSnackBar(context, message, type: SnackBarType.success);
}
