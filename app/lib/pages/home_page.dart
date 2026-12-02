import 'package:app/commands/commands.dart';
import 'package:app/logic/robot_controller.dart';
import 'package:app/pages/settings.dart';
import 'package:app/services/movement_limits.dart';
import 'package:app/services/movement_settings.dart';
import 'package:app/services/send_to_esp.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_joystick/flutter_joystick.dart';

class HomePage extends StatefulWidget {
  final String title;
  final UdpHexapodClient client;
  final MovementSettings initialMovement;
  final MovementLimits initialLimits;

  const HomePage({
    super.key,
    required this.title,
    required this.client,
    required this.initialMovement,
    required this.initialLimits,
  });

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  final _isAndroid = !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
  final _useKeyboard =
      !kIsWeb && defaultTargetPlatform == TargetPlatform.windows;
  late final RobotController _robot;
  AppLifecycleListener? _lifecycle;

  @override
  void initState() {
    super.initState();
    _robot = RobotController(
      client: widget.client,
      movement: widget.initialMovement,
      limits: widget.initialLimits,
      enablePhoneControls: _isAndroid,
      onWifiMessage: _showWifiMessage,
    );
    if (_isAndroid || _useKeyboard) {
      _lifecycle = AppLifecycleListener(
        onStateChange: (state) {
          if (state != AppLifecycleState.resumed) _robot.pauseInput();
        },
      );
    }
  }

  @override
  void dispose() {
    _lifecycle?.dispose();
    _robot.dispose();
    super.dispose();
  }

  void _showWifiMessage(String message) {
    final messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _openSettings() async {
    _robot.pauseInput();
    final settings = await Navigator.push<MovementSettings>(
      context,
      MaterialPageRoute(
        builder: (_) => SettingsPage(
          initialSettings: _robot.movement,
          initialLimits: _robot.limits,
          onSaveLimits: _robot.saveLimits,
        ),
      ),
    );
    if (!mounted || settings == null) return;
    final saved = await _robot.saveSettings(settings);
    if (!saved && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Could not save movement settings for next launch.'),
        ),
      );
    }
  }

  KeyEventResult _onWalkKey(FocusNode node, KeyEvent event) {
    if (WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed ||
        ModalRoute.of(context)?.isCurrent != true) {
      return KeyEventResult.ignored;
    }
    return _robot.handleWalkKey(event)
        ? KeyEventResult.handled
        : KeyEventResult.ignored;
  }

  Widget _wifiButton() {
    final connected = _robot.wifiConnected;
    final busy = _robot.wifiBusy;
    final label = switch ((connected, busy)) {
      (true, true) => 'Disconnecting…',
      (false, true) => 'Connecting…',
      (true, false) => 'Disconnect Wi-Fi',
      (false, false) => 'Connect Wi-Fi',
    };
    return TextButton.icon(
      onPressed: busy ? null : _robot.toggleWifi,
      icon: Icon(connected ? Icons.wifi : Icons.wifi_off),
      label: Text(label),
    );
  }

  Widget _motionButtons() => SizedBox(
    width: 180,
    height: double.infinity,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: ElevatedButton(
            onPressed: _robot.stop,
            style: ElevatedButton.styleFrom(backgroundColor: Colors.red),
            child: const Text('Stop'),
          ),
        ),
        const SizedBox(height: 12),
        SizedBox(
          height: 56,
          child: ElevatedButton.icon(
            onPressed: _robot.bob,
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
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                      ),
                      onPressed: () => _robot.rotate(direction),
                      icon: Icon(
                        direction == RotationDirection.left
                            ? Icons.rotate_left
                            : Icons.rotate_right,
                      ),
                      label: Text(
                        direction == RotationDirection.left ? 'L' : 'R',
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ],
    ),
  );

  Widget _joystick() => SizedBox(
    width: 260,
    height: 260,
    child: Joystick(
      mode: JoystickMode.all,
      onStickDragStart: _robot.startJoystick,
      listener: (details) => _robot.updateJoystick(details.x, details.y),
      period: RobotController.movementInterval,
      onStickDragEnd: _robot.releaseJoystick,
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
  );

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _robot,
    builder: (context, _) {
      final page = Scaffold(
        appBar: AppBar(
          title: Text(widget.title),
          actions: [
            if (_isAndroid) _wifiButton(),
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
                _motionButtons(),
                if (_isAndroid)
                  Expanded(
                    child: _OrientationReadout(
                      orientation: _robot.orientation,
                      tiltEnabled: _robot.tiltEnabled,
                      onTiltChanged: _robot.wifiBusy
                          ? null
                          : _robot.setTiltEnabled,
                    ),
                  )
                else
                  const Spacer(),
                _joystick(),
              ],
            ),
          ),
        ),
      );
      if (!_useKeyboard) return page;
      return Focus(
        autofocus: true,
        onKeyEvent: _onWalkKey,
        onFocusChange: (focused) {
          if (!focused) _robot.stopKeyboard();
        },
        child: page,
      );
    },
  );
}

class _OrientationReadout extends StatelessWidget {
  const _OrientationReadout({
    required this.orientation,
    required this.tiltEnabled,
    required this.onTiltChanged,
  });

  final ValueListenable<OrientationState> orientation;
  final bool tiltEnabled;
  final ValueChanged<bool>? onTiltChanged;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Card(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: SizedBox(
              width: 176,
              child: ValueListenableBuilder(
                valueListenable: orientation,
                builder: (context, state, _) {
                  final reading = state.reading;
                  final status = switch (reading) {
                    null =>
                      state.unavailable
                          ? 'Unavailable'
                          : 'Waiting for readings…',
                    _ =>
                      'Pitch ${reading.pitch.toStringAsFixed(2)}°\n'
                          'Roll ${reading.roll.toStringAsFixed(2)}°\n'
                          'Yaw (rel.) ${reading.yaw.toStringAsFixed(2)}°',
                  };
                  return Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text('Phone orientation\n$status'),
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Tilt steering'),
                        value: tiltEnabled,
                        onChanged: reading != null ? onTiltChanged : null,
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}
