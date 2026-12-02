import 'dart:async';
import 'dart:math';

import 'package:app/commands/commands.dart';
import 'package:app/services/movement_limits.dart';
import 'package:app/services/movement_settings.dart';
import 'package:app/services/phone_orientation.dart';
import 'package:app/services/robot_wifi.dart';
import 'package:app/services/send_to_esp.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

typedef OrientationState = ({PhoneOrientation? reading, bool unavailable});

class RobotController extends ChangeNotifier {
  RobotController({
    required UdpHexapodClient client,
    required MovementSettings movement,
    required MovementLimits limits,
    required bool enablePhoneControls,
    required ValueChanged<String> onWifiMessage,
  }) : _client = client,
       _movement = movement,
       _limits = limits,
       _onWifiMessage = onWifiMessage {
    if (enablePhoneControls) {
      _wifi = RobotWifi(client, onDisconnected: _onWifiDisconnected)
        ..addListener(notifyListeners);
      _orientationSubscription = phoneOrientationEvents().listen(
        _onOrientation,
        onError: (Object error, StackTrace stack) => _orientationUnavailable(),
        onDone: _orientationUnavailable,
      );
    }
  }

  static const movementInterval = Duration(milliseconds: 50);
  static const _tiltDeadZone = 5.0;
  static const _tiltFullStick = 25.0;
  static const _tiltReadingTimeout = Duration(milliseconds: 300);
  static final _keyboardDirections = {
    LogicalKeyboardKey.keyW: const Offset(0, -1),
    LogicalKeyboardKey.keyA: const Offset(-1, 0),
    LogicalKeyboardKey.keyS: const Offset(0, 1),
    LogicalKeyboardKey.keyD: const Offset(1, 0),
  };

  final UdpHexapodClient _client;
  final ValueChanged<String> _onWifiMessage;
  final _orientation = ValueNotifier<OrientationState>((
    reading: null,
    unavailable: false,
  ));
  final _walkKeys = <LogicalKeyboardKey>{};
  MovementSettings _movement;
  MovementLimits _limits;
  StreamSubscription<PhoneOrientation>? _orientationSubscription;
  RobotWifi? _wifi;
  Timer? _keyboardTimer;
  Timer? _tiltTimeout;
  PhoneOrientation? _tiltNeutral;
  bool _joystickStopped = true;
  bool _tiltEnabled = false;
  bool _tiltWalking = false;
  bool _disposed = false;

  MovementSettings get movement => _movement;
  MovementLimits get limits => _limits;
  bool get wifiConnected => _wifi?.connected ?? false;
  bool get wifiBusy => _wifi?.busy ?? false;
  bool get tiltEnabled => _tiltEnabled;
  ValueListenable<OrientationState> get orientation => _orientation;

  WalkGait get _activeGait =>
      _limits.bipodEnabled ? _movement.gait : WalkGait.tripod;

  Future<void> toggleWifi() async {
    final wifi = _wifi;
    if (wifi == null || wifi.busy) return;
    if (wifi.connected) {
      _joystickStopped = true;
      _disableTilt(sendStop: false);
    }
    final message = await wifi.toggle();
    if (!_disposed && message != null) _onWifiMessage(message);
  }

  void _onWifiDisconnected() {
    _disableTilt();
    _onWifiMessage('Robot Wi-Fi disconnected.');
  }

  void stop() {
    _joystickStopped = true;
    if (!_disableTilt() && !stopKeyboard()) {
      unawaited(_client.sendCommand(StopCommand()));
    }
  }

  void bob() {
    stopKeyboard();
    _disableTilt(sendStop: false);
    unawaited(
      _client.sendCommand(
        BobUpDown(
          periodMs: _limits.limit(
            MotionControl.bobSpeed,
            _movement.bobPeriodMs,
          ),
        ),
      ),
    );
  }

  void rotate(RotationDirection direction) {
    stopKeyboard();
    _disableTilt(sendStop: false);
    _joystickStopped = true;
    unawaited(
      _client.sendCommand(
        Rotate(
          direction: direction,
          stepMs: _limits.limit(
            MotionControl.rotateSpeed,
            _movement.rotateStepMs,
          ),
        ),
      ),
    );
  }

  void startJoystick() {
    stopKeyboard();
    _disableTilt(sendStop: false);
    _joystickStopped = false;
  }

  void updateJoystick(double x, double y) {
    if (!_joystickStopped) _sendWalk(x, y);
  }

  void releaseJoystick() {
    _joystickStopped = true;
    if (_keyboardTimer == null && !_tiltEnabled) {
      unawaited(_client.sendStopBurst());
    }
  }

  bool handleWalkKey(KeyEvent event) {
    final key = event.logicalKey;
    if (!_keyboardDirections.containsKey(key)) return false;

    final changed = switch (event) {
      KeyDownEvent(synthesized: false) => _walkKeys.add(key),
      KeyUpEvent() => _walkKeys.remove(key),
      _ => false,
    };
    if (changed) _sendKeyboardWalk();
    return true;
  }

  void _sendKeyboardWalk() {
    var direction = Offset.zero;
    for (final key in _walkKeys) {
      direction += _keyboardDirections[key]!;
    }
    if (direction == Offset.zero) {
      stopKeyboard(clearKeys: false);
      return;
    }
    _joystickStopped = true;
    _sendWalk(direction.dx, direction.dy);
    _keyboardTimer ??= Timer.periodic(
      movementInterval,
      (_) => _sendKeyboardWalk(),
    );
  }

  bool stopKeyboard({bool clearKeys = true}) {
    if (clearKeys) _walkKeys.clear();
    final timer = _keyboardTimer;
    if (timer == null) return false;
    timer.cancel();
    _keyboardTimer = null;
    unawaited(_client.sendStopBurst());
    return true;
  }

  void setTiltEnabled(bool enabled) {
    if (!enabled) {
      _disableTilt();
    } else if (_joystickStopped &&
        _orientation.value.reading != null &&
        !wifiBusy) {
      _tiltEnabled = true;
      _awaitTiltReading();
      notifyListeners();
    }
  }

  void _onOrientation(PhoneOrientation reading) {
    _orientation.value = (reading: reading, unavailable: false);
    if (!_tiltEnabled || !_joystickStopped) return;

    final neutral = _tiltNeutral ??= reading;
    if (reading.rotation != neutral.rotation) {
      _disableTilt();
      return;
    }

    _awaitTiltReading();
    final x = _tiltAxis(reading.roll - neutral.roll);
    final y = _tiltAxis(neutral.pitch - reading.pitch);
    if (x == 0 && y == 0) {
      _stopTiltWalk();
      return;
    }
    _tiltWalking = true;
    _sendWalk(x, y);
  }

  static double _tiltAxis(double degrees) {
    final delta = (degrees + 180) % 360 - 180;
    final magnitude =
        (delta.abs() - _tiltDeadZone) / (_tiltFullStick - _tiltDeadZone);
    return delta.sign * magnitude.clamp(0.0, 1.0);
  }

  void _orientationUnavailable() {
    _orientation.value = (reading: null, unavailable: true);
    _disableTilt();
  }

  void _awaitTiltReading() {
    _tiltTimeout?.cancel();
    _tiltTimeout = Timer(_tiltReadingTimeout, () {
      _orientation.value = (reading: null, unavailable: false);
      _disableTilt();
    });
  }

  bool _disableTilt({bool sendStop = true}) {
    if (!_tiltEnabled) return false;
    _tiltTimeout?.cancel();
    _tiltNeutral = null;
    _tiltEnabled = false;
    final sentStop = _stopTiltWalk(sendStop: sendStop);
    notifyListeners();
    return sentStop;
  }

  bool _stopTiltWalk({bool sendStop = true}) {
    if (!_tiltWalking) return false;
    _tiltWalking = false;
    if (sendStop) unawaited(_client.sendStopBurst());
    return sendStop;
  }

  void pauseInput() {
    stopKeyboard();
    _disableTilt();
  }

  void _sendWalk(double x, double y) {
    final gait = _activeGait;
    final isBipod = gait == WalkGait.bipod;
    if (isBipod && x == 0 && y == 0) return;

    unawaited(
      _client.sendCommand(
        Move(
          theta: 360.0 - atan2(x, y) * 180 / pi,
          stepMs: _limits.limit(
            gait.stepTimeControl,
            isBipod ? _movement.bipodStepMs : _movement.tripodStepMs,
          ),
          liftMm: _limits.limit(
            gait.stepHeightControl,
            isBipod ? _movement.bipodLiftMm : _movement.tripodLiftMm,
          ),
          gait: gait,
        ),
      ),
    );
  }

  Future<void> saveLimits(MovementLimits limits) async {
    await limits.save();
    if (_disposed) return;
    final leavingBipod = _activeGait == WalkGait.bipod && !limits.bipodEnabled;
    _limits = limits;
    if (leavingBipod) {
      _joystickStopped = true;
      _movement = (
        bobPeriodMs: _movement.bobPeriodMs,
        rotateStepMs: _movement.rotateStepMs,
        tripodStepMs: _movement.tripodStepMs,
        bipodStepMs: _movement.bipodStepMs,
        tripodLiftMm: _movement.tripodLiftMm,
        bipodLiftMm: _movement.bipodLiftMm,
        gait: WalkGait.tripod,
      );
      await _client.sendStopBurst();
    }
  }

  Future<bool> saveSettings(MovementSettings settings) async {
    if (settings == _movement) return true;
    final previous = _movement;
    _movement = settings;
    try {
      await saveMovementSettings(previous: previous, settings: settings);
      return true;
    } catch (error) {
      debugPrint('Could not save movement settings: $error');
      return false;
    }
  }

  @override
  void dispose() {
    _disposed = true;
    stopKeyboard();
    _tiltTimeout?.cancel();
    _stopTiltWalk();
    unawaited(_orientationSubscription?.cancel());
    _orientation.dispose();
    _wifi?.dispose();
    super.dispose();
  }
}
