import 'package:flutter/services.dart';

/// Dart side of the Android Auto bridge (MethodChannel `trluc.top/android_auto`).
///
/// - [pushState] sends a snapshot of the journey / convoy state to the native
///   `CarBridge`, which refreshes the car screen (`JourneyCarScreen`).
/// - Button taps on the car display arrive through [setActionHandler]
///   (`start`, `stop`, `pause`, `resume`, `alert` + alert type name).
class AndroidAutoService {
  AndroidAutoService._();
  static final AndroidAutoService instance = AndroidAutoService._();

  static const MethodChannel _channel = MethodChannel('trluc.top/android_auto');

  String _lastSignature = '';

  void setActionHandler(Future<void> Function(String action, String? arg) handler) {
    _channel.setMethodCallHandler((call) async {
      if (call.method != 'onCarAction') return null;
      final args = call.arguments;
      if (args is! Map) return null;
      final action = args['action']?.toString() ?? '';
      final arg = args['arg']?.toString();
      if (action.isEmpty) return null;
      try {
        await handler(action, arg);
      } catch (_) {}
      return null;
    });
  }

  void clearActionHandler() {
    _channel.setMethodCallHandler(null);
  }

  /// Sends the state only when it changed (cheap to call on every provider tick).
  Future<void> pushState(Map<String, Object?> state) async {
    final signature = state.entries.map((e) => '${e.key}=${e.value}').join('|');
    if (signature == _lastSignature) return;
    _lastSignature = signature;
    try {
      await _channel.invokeMethod('updateState', state);
    } catch (_) {
      // Not on Android / no native side (tests): ignore.
      _lastSignature = '';
    }
  }
}
