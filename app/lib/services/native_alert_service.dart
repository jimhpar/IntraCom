import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';

class NativeAlertService {
  static const MethodChannel _channel = MethodChannel('com.intracom/native_alerts');
  static VoidCallback? _onCallAccepted;
  static VoidCallback? _onCallDeclined;
  static ValueChanged<String>? _onVoipToken;
  static bool _handlerRegistered = false;

  static void setCallKitCallbacks({
    required VoidCallback onAccept,
    required VoidCallback onDecline,
    ValueChanged<String>? onVoipToken,
  }) {
    _onCallAccepted = onAccept;
    _onCallDeclined = onDecline;
    _onVoipToken = onVoipToken;
    if (!_handlerRegistered) {
      _handlerRegistered = true;
      _channel.setMethodCallHandler((call) async {
        if (call.method == 'onCallAccepted') {
          _onCallAccepted?.call();
        } else if (call.method == 'onCallDeclined') {
          _onCallDeclined?.call();
        } else if (call.method == 'onVoipToken') {
          final tok = call.arguments?.toString() ?? '';
          if (tok.isNotEmpty) {
            _onVoipToken?.call(tok);
          }
        }
      });
    }
  }

  static Future<String?> getVoipToken() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.iOS) return null;
    try {
      return await _channel.invokeMethod<String>('getVoipToken');
    } catch (_) {
      return null;
    }
  }

  static bool get _isMobileNative =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS);

  static Future<void> initAndStartBackgroundService() async {
    if (!_isMobileNative) return;
    try {
      await Permission.notification.request();
    } catch (_) {}
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      try {
        await Permission.ignoreBatteryOptimizations.request();
      } catch (_) {}
    }
    try {
      await _channel.invokeMethod('startKeepAliveService');
    } catch (_) {}
  }

  static Future<void> setSpeakerphoneOn(bool enable) async {
    if (!_isMobileNative) return;
    try {
      await _channel.invokeMethod('setSpeakerphoneOn', {'enable': enable});
    } catch (_) {}
  }

  static Future<void> startRingback() async {
    if (!_isMobileNative) return;
    try {
      await _channel.invokeMethod('startRingback');
    } catch (_) {}
  }

  static Future<void> stopRingback() async {
    if (!_isMobileNative) return;
    try {
      await _channel.invokeMethod('stopRingback');
    } catch (_) {}
  }

  static Future<void> stopBackgroundService() async {
    if (!_isMobileNative) return;
    try {
      await _channel.invokeMethod('stopKeepAliveService');
    } catch (_) {}
  }

  static Future<bool> isDeviceLocked() async {
    if (!_isMobileNative) return false;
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
    if (!_isMobileNative) return;
    try {
      await _channel.invokeMethod('showIncomingCallNotification', {
        'callerName': callerName,
        'callerNumber': callerNumber,
        'isVideo': isVideo,
      });
    } catch (_) {}
  }

  static Future<void> cancelIncomingCallNotification() async {
    if (!_isMobileNative) return;
    try {
      await _channel.invokeMethod('cancelIncomingCallNotification');
      await _channel.invokeMethod('setShowWhenLocked', {'enable': false});
    } catch (_) {}
  }

  static Future<void> showMessageNotification({
    required String senderName,
    required String text,
  }) async {
    if (!_isMobileNative) return;
    try {
      await _channel.invokeMethod('showMessageNotification', {
        'senderName': senderName,
        'text': text,
      });
    } catch (_) {}
  }
}
