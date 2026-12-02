import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:app/pages/settings.dart';
import 'package:app/services/movement_limits.dart';
import 'package:app/main.dart';
import 'package:app/commands/commands.dart';
import 'package:flutter_joystick/flutter_joystick.dart';
import 'package:shared_preferences/shared_preferences.dart';

typedef _Orientation = ({double yaw, double pitch, double roll});

class HomePage extends StatefulWidget {
  final String title;
  final MovementSettings initialMovement;
  final MovementLimits initialLimits;

  const HomePage({
    super.key,
    required this.title,
    required this.initialMovement,
    required this.initialLimits,
  });

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  static const _wifiChannel = MethodChannel('hexapod/wifi');
  static const _orientationChannel = EventChannel('hexapod/orientation');
  static const _movementInterval = Duration(milliseconds: 50);
  static final _keyboardDirections = {
    LogicalKeyboardKey.keyW: const Offset(0, -1),
    LogicalKeyboardKey.keyA: const Offset(-1, 0),
    LogicalKeyboardKey.keyS: const Offset(0, 1),
    LogicalKeyboardKey.keyD: const Offset(1, 0),
  };
  final _isAndroid = !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
  final _useKeyboard =
      !kIsWeb && defaultTargetPlatform == TargetPlatform.windows;
  late final _orientationEvents = _orientationChannel
      .receiveBroadcastStream()
      .map<_Orientation>(
        (data) => switch (data) {
          [double yaw, double pitch, double roll] => (
            yaw: yaw,
            pitch: pitch,
            roll: roll,
          ),
          _ => throw const FormatException('Expected yaw, pitch and roll.'),
        },
      );
  final _walkKeys = <LogicalKeyboardKey>{};
  AppLifecycleListener? _keyboardLifecycle;
  Timer? _keyboardTimer;
  bool _wifiConnected = false;
  bool _wifiBusy = false;
  bool _joystickStopped = false;

  late MovementSettings _movement = widget.initialMovement;
  late MovementLimits _limits = widget.initialLimits;

  @override
  void initState() {
    super.initState();
    if (_useKeyboard) {
      _keyboardLifecycle = AppLifecycleListener(
        onStateChange: (state) {
          if (state != AppLifecycleState.resumed) _stopKeyboard();
        },
      );
    }
    if (_isAndroid) {
      _wifiChannel.setMethodCallHandler((call) async {
        if (call.method == 'disconnected' && mounted) {
          udpClient.robotWifiSender = null;
          setState(() => _wifiConnected = false);
          _showWifiMessage('Robot Wi-Fi disconnected.');
        }
      });
    }
  }

  @override
  void dispose() {
    _keyboardLifecycle?.dispose();
    _stopKeyboard();
    if (_isAndroid) {
      _wifiChannel.setMethodCallHandler(null);
      udpClient.robotWifiSender = null;
    }
    super.dispose();
  }

  void _showWifiMessage(String message) {
    final messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _toggleRobotWifi() async {
    setState(() => _wifiBusy = true);
    try {
      if (_wifiConnected) {
        _joystickStopped = true;
        await udpClient.sendStopBurst();
        await _wifiChannel.invokeMethod<void>('disconnect');
        if (!mounted) return;
        udpClient.robotWifiSender = null;
        setState(() => _wifiConnected = false);
      } else {
        await _wifiChannel.invokeMethod<void>('connect', {
          'host': udpClient.espIp.address,
          'port': udpClient.espPort,
        });
        if (!mounted) return;
        udpClient.robotWifiSender = (packet) async =>
            await _wifiChannel.invokeMethod<bool>('send', packet) ?? false;
        setState(() => _wifiConnected = true);
        _showWifiMessage('Connected to Hexapod-ESP32.');
      }
    } on PlatformException catch (error) {
      if (mounted) {
        _showWifiMessage(error.message ?? 'Could not connect to the robot.');
      }
    } on MissingPluginException {
      if (mounted) {
        _showWifiMessage('In-app Wi-Fi is unavailable on this device.');
      }
    } finally {
      if (mounted) setState(() => _wifiBusy = false);
    }
  }

  WalkGait get _activeGait =>
      _limits.bipodEnabled ? _movement.gait : WalkGait.tripod;

  void _sendWalk(double x, double y) {
    final gait = _activeGait;
    final isBipod = gait == WalkGait.bipod;
    if (isBipod && x == 0 && y == 0) return;

    udpClient.sendCommand(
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
    );
  }

  KeyEventResult _onWalkKey(FocusNode node, KeyEvent event) {
    final key = event.logicalKey;
    if (!_keyboardDirections.containsKey(key) ||
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed ||
        ModalRoute.of(context)?.isCurrent != true) {
      return KeyEventResult.ignored;
    }

    final changed = switch (event) {
      KeyDownEvent(synthesized: false) => _walkKeys.add(key),
      KeyUpEvent() => _walkKeys.remove(key),
      _ => false,
    };
    if (changed) _sendKeyboardWalk();
    return KeyEventResult.handled;
  }

  void _sendKeyboardWalk() {
    var direction = Offset.zero;
    for (final key in _walkKeys) {
      direction += _keyboardDirections[key]!;
    }
    if (direction == Offset.zero) {
      _stopKeyboard(clearKeys: false);
      return;
    }
    _joystickStopped = true;
    _sendWalk(direction.dx, direction.dy);
    _keyboardTimer ??= Timer.periodic(
      _movementInterval,
      (_) => _sendKeyboardWalk(),
    );
  }

  bool _stopKeyboard({bool clearKeys = true}) {
    if (clearKeys) _walkKeys.clear();
    final timer = _keyboardTimer;
    if (timer == null) return false;
    timer.cancel();
    _keyboardTimer = null;
    unawaited(udpClient.sendStopBurst());
    return true;
  }

  Future<void> _saveLimits(MovementLimits limits) async {
    await limits.save();
    if (!mounted) return;
    final leavingBipod = _activeGait == WalkGait.bipod && !limits.bipodEnabled;
    setState(() {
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
      }
    });
    if (leavingBipod) await udpClient.sendStopBurst();
  }

  Future<void> _openSettings() async {
    _stopKeyboard();
    final settings = await Navigator.push<MovementSettings>(
      context,
      MaterialPageRoute(
        builder: (_) => SettingsPage(
          initialSettings: _movement,
          initialLimits: _limits,
          onSaveLimits: _saveLimits,
        ),
      ),
    );
    if (!mounted || settings == null || settings == _movement) {
      return;
    }
    final previous = _movement;
    setState(() => _movement = settings);
    final changed = {
      if (settings.bobPeriodMs != previous.bobPeriodMs)
        bobPeriodPreferenceKey: settings.bobPeriodMs,
      if (settings.rotateStepMs != previous.rotateStepMs)
        rotateStepPreferenceKey: settings.rotateStepMs,
      if (settings.tripodStepMs != previous.tripodStepMs)
        tripodStepPreferenceKey: settings.tripodStepMs,
      if (settings.bipodStepMs != previous.bipodStepMs)
        bipodStepPreferenceKey: settings.bipodStepMs,
      if (settings.tripodLiftMm != previous.tripodLiftMm)
        tripodLiftPreferenceKey: settings.tripodLiftMm,
      if (settings.bipodLiftMm != previous.bipodLiftMm)
        bipodLiftPreferenceKey: settings.bipodLiftMm,
    };
    if (changed.isEmpty) return;
    try {
      final preferences = SharedPreferencesAsync();
      await Future.wait(
        changed.entries.map(
          (entry) => preferences.setInt(entry.key, entry.value),
        ),
      );
    } catch (error) {
      debugPrint('Could not save movement settings: $error');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Could not save movement settings for next launch.'),
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final controller = Scaffold(
      appBar: AppBar(
        title: Text(widget.title),
        actions: <Widget>[
          if (_isAndroid)
            TextButton.icon(
              onPressed: _wifiBusy ? null : _toggleRobotWifi,
              icon: Icon(_wifiConnected ? Icons.wifi : Icons.wifi_off),
              label: Text(
                _wifiBusy
                    ? (_wifiConnected ? 'Disconnecting…' : 'Connecting…')
                    : (_wifiConnected ? 'Disconnect Wi-Fi' : 'Connect Wi-Fi'),
              ),
            ),
          IconButton(
            icon: const Icon(Icons.settings),
            tooltip: 'Settings',
            onPressed: _openSettings,
          ),
        ],
      ),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
            children: [
              SizedBox(
                width: 180,
                height: double.infinity,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(
                      child: ElevatedButton(
                        onPressed: () {
                          _joystickStopped = true;
                          if (!_stopKeyboard()) {
                            udpClient.sendCommand(StopCommand());
                          }
                        },
                        style: ElevatedButton.styleFrom(
                          backgroundColor: Colors.red,
                        ),
                        child: const Text('Stop'),
                      ),
                    ),
                    const SizedBox(height: 12),
                    SizedBox(
                      height: 56,
                      child: ElevatedButton.icon(
                        onPressed: () {
                          _stopKeyboard();
                          udpClient.sendCommand(
                            BobUpDown(
                              periodMs: _limits.limit(
                                MotionControl.bobSpeed,
                                _movement.bobPeriodMs,
                              ),
                            ),
                          );
                        },
                        icon: const Icon(Icons.height),
                        label: const Text('Bob up/down'),
                      ),
                    ),
                    const SizedBox(height: 8),
                    SizedBox(
                      height: 48,
                      child: Row(
                        spacing: 8,
                        children: [
                          for (final direction in RotationDirection.values)
                            Expanded(
                              child: Tooltip(
                                message: 'Rotate ${direction.name}',
                                child: ElevatedButton.icon(
                                  style: ElevatedButton.styleFrom(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                    ),
                                  ),
                                  onPressed: () {
                                    _stopKeyboard();
                                    _joystickStopped = true;
                                    udpClient.sendCommand(
                                      Rotate(
                                        direction: direction,
                                        stepMs: _limits.limit(
                                          MotionControl.rotateSpeed,
                                          _movement.rotateStepMs,
                                        ),
                                      ),
                                    );
                                  },
                                  icon: Icon(
                                    direction == RotationDirection.left
                                        ? Icons.rotate_left
                                        : Icons.rotate_right,
                                  ),
                                  label: Text(
                                    direction == RotationDirection.left
                                        ? 'L'
                                        : 'R',
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              if (_isAndroid)
                Expanded(child: _OrientationReadout(stream: _orientationEvents))
              else
                const Spacer(),
              SizedBox(
                width: 260,
                height: 260,
                child: Joystick(
                  mode: JoystickMode.all,
                  onStickDragStart: () {
                    _stopKeyboard();
                    _joystickStopped = false;
                  },
                  listener: (StickDragDetails details) {
                    if (!_joystickStopped) {
                      _sendWalk(details.x, details.y);
                    }
                  },
                  period: _movementInterval,
                  onStickDragEnd: () {
                    if (_keyboardTimer == null) udpClient.sendStopBurst();
                  },
                  stick: JoystickStick(
                    decoration: JoystickStickDecoration(
                      color: Colors.blueAccent,
                      shadowColor: Colors.black.withAlpha(100),
                    ),
                  ),
                  base: JoystickBase(
                    decoration: JoystickBaseDecoration(
                      color: Colors.black,
                      boxShadowColor: Colors.black.withAlpha(100),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    if (!_useKeyboard) return controller;
    return Focus(
      autofocus: true,
      onKeyEvent: _onWalkKey,
      onFocusChange: (focused) {
        if (!focused) _stopKeyboard();
      },
      child: controller,
    );
  }
}

class _OrientationReadout extends StatelessWidget {
  const _OrientationReadout({required this.stream});

  final Stream<_Orientation> stream;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Card(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: SizedBox(
              width: 144,
              child: StreamBuilder<_Orientation>(
                stream: stream,
                builder: (context, snapshot) {
                  final status = switch (snapshot) {
                    AsyncSnapshot(hasError: true) ||
                    AsyncSnapshot(
                      connectionState: ConnectionState.done,
                    ) => 'Unavailable',
                    AsyncSnapshot(data: final _Orientation reading) =>
                      'Pitch ${reading.pitch.toStringAsFixed(2)}°\n'
                          'Roll ${reading.roll.toStringAsFixed(2)}°\n'
                          'Yaw (rel.) ${reading.yaw.toStringAsFixed(2)}°',
                    _ => 'Waiting for readings…',
                  };
                  return Text('Phone orientation\n$status');
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}
