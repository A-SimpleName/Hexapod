import 'package:app/services/send_to_esp.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

class RobotWifi extends ChangeNotifier {
  RobotWifi(this._client, {required VoidCallback onDisconnected}) {
    _channel.setMethodCallHandler((call) async {
      if (call.method != 'disconnected' || _disposed) return;
      _client.robotWifiSender = null;
      _connected = false;
      onDisconnected();
      notifyListeners();
    });
  }

  static const _channel = MethodChannel('hexapod/wifi');

  final UdpHexapodClient _client;
  bool _connected = false;
  bool _busy = false;
  bool _disposed = false;

  bool get connected => _connected;
  bool get busy => _busy;

  Future<String?> toggle() async {
    if (_busy || _disposed) return null;
    _busy = true;
    notifyListeners();
    try {
      if (_connected) {
        await _client.sendStopBurst();
        await _channel.invokeMethod<void>('disconnect');
        if (_disposed) return null;
        _client.robotWifiSender = null;
        _connected = false;
        return null;
      }

      await _channel.invokeMethod<void>('connect', {
        'host': _client.espIp.address,
        'port': _client.espPort,
      });
      if (_disposed) return null;
      _client.robotWifiSender = (packet) async =>
          await _channel.invokeMethod<bool>('send', packet) ?? false;
      _connected = true;
      return 'Connected to Hexapod-ESP32.';
    } on PlatformException catch (error) {
      return error.message ?? 'Could not connect to the robot.';
    } on MissingPluginException {
      return 'In-app Wi-Fi is unavailable on this device.';
    } finally {
      if (!_disposed) {
        _busy = false;
        notifyListeners();
      }
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _channel.setMethodCallHandler(null);
    _client.robotWifiSender = null;
    super.dispose();
  }
}
