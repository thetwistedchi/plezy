import 'dart:io' show Platform;

import 'package:flutter/services.dart';

import '../../focus/dpad_select_long_press_controller.dart';
import '../../utils/app_logger.dart';
import '../settings_service.dart';

/// Fork: switches the HDMI-CEC hold workaround (android/.../CecHoldFilter.kt)
/// and the longer hold time it needs.
class CecHold {
  CecHold._();

  static const _channel = MethodChannel('com.plezy.retrowave/input');

  static Future<void> apply(bool on) async {
    if (!Platform.isAndroid) return;
    DpadSelectLongPressController.cecHold = on;
    try {
      await _channel.invokeMethod<void>('setCecHold', {'enabled': on});
    } catch (e) {
      appLogger.d('CEC hold: $e');
    }
  }

  /// At start, from the stored setting.
  static Future<void> applyStored(SettingsService settings) => apply(settings.read(SettingsService.cecOkHold));
}
