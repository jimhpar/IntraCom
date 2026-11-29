import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';

class NativeAlertService {
  static const MethodChannel _channel = MethodChannel('com.intracom/native_alerts');

  static bool get _isAndroid => !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  static Future<void> initAndStartBackgroundService() async {
    if (!_isAndroid) return;
    try {
      await Permission.notification.request();
    } catch (_) {}
    try {
      await _channel.invokeMethod('startKeepAliveService');
    } catch (_) {}
  }

  static Future<void> stopBackgroundService() async {
    if (!_isAndroid) return;
    try {
      await _channel.invokeMethod('stopKeepAliveService');
    } catch (_) {}
  }

  static Future<bool> isDeviceLocked() async {
    if (!_isAndroid) return false;
    try {
      final res = await _channel.invokeMethod<bool>('isDeviceLocked');
      return res ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<void> showIncomingCallNotification({
    required String callerName,
    required String callerNumber,
    required bool isVideo,
  }) async {
    if (!_isAndroid) return;
    try {
      await _channel.invokeMethod('showIncomingCallNotification', {
        'callerName': callerName,
        'callerNumber': callerNumber,
        'isVideo': isVideo,
      });
    } catch (_) {}
  }

  static Future<void> cancelIncomingCallNotification() async {
    if (!_isAndroid) return;
    try {
      await _channel.invokeMethod('cancelIncomingCallNotification');
      await _channel.invokeMethod('setShowWhenLocked', {'enable': false});
    } catch (_) {}
  }

  static Future<void> showMessageNotification({
    required String senderName,
    required String text,
  }) async {
    if (!_isAndroid) return;
    try {
      await _channel.invokeMethod('showMessageNotification', {
        'senderName': senderName,
        'text': text,
      });
    } catch (_) {}
  }
}
