import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_joystick/flutter_joystick.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

import 'package:app/commands/commands.dart';
import 'package:app/main.dart';
import 'package:app/services/movement_limits.dart';
import 'package:app/services/movement_settings.dart';
import 'package:app/services/send_to_esp.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const orientation = MethodChannel('hexapod/orientation');
  final messenger = binding.defaultBinaryMessenger;

  setUp(() {
    messenger.setMockMethodCallHandler(orientation, (_) async => null);
  });

  testWidgets(
    'Phone orientation shows angles in degrees and a sensor error',
    (tester) async {
      await tester.pumpWidget(MyApp(client: UdpHexapodClient('127.0.0.1')));
      expect(
        find.text('Phone orientation\nWaiting for readings…'),
        findsOneWidget,
      );
      await tester.pump(const Duration(seconds: 2));

      final codec = orientation.codec;
      final reading = codec.encodeSuccessEnvelope([41.25, -20.0, 3.125, 1]);
      await messenger.handlePlatformMessage(orientation.name, reading, null);
      await tester.pump();
      expect(
        find.text(
          'Phone orientation\nPitch -20.00°\nRoll 3.13°\nYaw (rel.) 41.25°',
        ),
        findsOneWidget,
      );

      final unavailable = codec.encodeErrorEnvelope(code: 'unavailable');
      await messenger.handlePlatformMessage(
        orientation.name,
        unavailable,
        null,
      );
      await tester.pump();
      expect(find.text('Phone orientation\nUnavailable'), findsOneWidget);
    },
    variant: const TargetPlatformVariant({TargetPlatform.android}),
  );

  testWidgets(
    'Tilt steering maps the active range, stops at neutral and yields to the joystick',
    (tester) async {
      tester.view.physicalSize = const Size(800, 400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final packets = <Map<String, dynamic>>[];
      final client = UdpHexapodClient('127.0.0.1')
        ..robotWifiSender = (bytes) async {
          packets.add(jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>);
          return true;
        };

      Future<void> orient(double pitch, double roll) async {
        await messenger.handlePlatformMessage(
          orientation.name,
          orientation.codec.encodeSuccessEnvelope([0.0, pitch, roll, 1]),
          null,
        );
        await tester.pump();
      }

      Future<void> finishStopBurst() async {
        await tester.pump(const Duration(milliseconds: 30));
        await tester.pump(const Duration(milliseconds: 30));
        expect(
          packets.reversed.take(3).map((p) => p['id']),
          List.filled(3, 'stop'),
        );
      }

      final tiltSwitch = find.byType(SwitchListTile);
      await tester.pumpWidget(MyApp(client: client));
      await tester.pump(const Duration(seconds: 2));
      expect(tester.widget<SwitchListTile>(tiltSwitch).onChanged, isNull);
      await orient(2.0, 3.0);
      await tester.tap(find.text('Tilt steering'));
      await tester.pump();
      await orient(2.0, 3.0);
      await orient(6.9, 8.0);
      expect(packets, isEmpty);

      await orient(17.0, 13.0);
      expect(packets.last['theta'], closeTo(206.565, 0.001));
      expect(packets.last['step_ms'], Move.defaultStepMs);
      await orient(17.0, 38.0);
      expect(packets.last['theta'], closeTo(243.435, 0.001));
      await orient(2.0, 3.0);
      await finishStopBurst();
      expect(tester.widget<SwitchListTile>(tiltSwitch).value, isTrue);
      final stoppedCount = packets.length;
      await orient(2.0, 3.0);
      expect(packets, hasLength(stoppedCount));

      await orient(2.0, 13.0);
      expect(packets.last['theta'], 270.0);
      final drag = await tester.startGesture(
        tester.getCenter(find.byType(Joystick)),
      );
      await drag.moveBy(const Offset(-40, 0));
      await tester.pump(const Duration(milliseconds: 55));
      expect(packets.last['theta'], 450.0);
      expect(tester.widget<SwitchListTile>(tiltSwitch).value, isFalse);
      final joystickCount = packets.length;
      await orient(20.0, 3.0);
      expect(packets, hasLength(joystickCount));
      await drag.up();
      await tester.pump();
      await finishStopBurst();

      await tester.tap(find.text('Tilt steering'));
      await tester.pump();
      await orient(2.0, 3.0);
      await orient(20.0, 3.0);
      expect(packets.last['theta'], 180.0);
      await tester.pump(const Duration(milliseconds: 300));
      await finishStopBurst();
      expect(tester.widget<SwitchListTile>(tiltSwitch).value, isFalse);
    },
    variant: const TargetPlatformVariant({TargetPlatform.android}),
  );

  testWidgets(
    'Robot Wi-Fi retries, routes UDP, and clears the route on disconnect',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(800, 400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      const channel = MethodChannel('hexapod/wifi');
      final messenger = tester.binding.defaultBinaryMessenger;
      final client = UdpHexapodClient('192.168.4.1');
      final sent = <Map<String, dynamic>>[];
      var connectionAttempts = 0;
      var disconnected = false;
      messenger.setMockMethodCallHandler(channel, (call) async {
        switch (call.method) {
          case 'connect':
            expect(call.arguments, {
              'host': client.espIp.address,
              'port': 4210,
            });
            if (++connectionAttempts == 1) {
              throw PlatformException(
                code: 'permission_denied',
                message: 'Wi-Fi permission is needed to connect to the robot.',
              );
            }
            disconnected = false;
            return null;
          case 'send':
            sent.add(
              jsonDecode(utf8.decode(call.arguments as Uint8List))
                  as Map<String, dynamic>,
            );
            expect(disconnected, isFalse);
            return true;
          case 'disconnect':
            disconnected = true;
            return null;
          default:
            fail('Unexpected Wi-Fi method ${call.method}');
        }
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      await tester.pumpWidget(MyApp(client: client));
      await tester.pump(const Duration(seconds: 2));
      await tester.tap(find.text('Connect Wi-Fi'));
      await tester.pump();
      expect(
        find.text('Wi-Fi permission is needed to connect to the robot.'),
        findsOneWidget,
      );

      await tester.tap(find.text('Connect Wi-Fi'));
      await tester.pump();
      expect(find.text('Disconnect Wi-Fi'), findsOneWidget);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyW);
      await tester.pump(const Duration(milliseconds: 50));
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyW);
      expect(sent, isEmpty);
      await tester.tap(find.text('Stop'));
      await tester.pump();
      expect(sent.single['id'], 'stop');

      await tester.tap(find.text('Disconnect Wi-Fi'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 30));
      await tester.pump(const Duration(milliseconds: 30));
      expect(sent.map((packet) => packet['id']), List.filled(4, 'stop'));
      expect(disconnected, isTrue);
      expect(find.text('Connect Wi-Fi'), findsOneWidget);

      await tester.tap(find.text('Connect Wi-Fi'));
      await tester.pump();
      expect(client.robotWifiSender, isNotNull);
      await messenger.handlePlatformMessage(
        channel.name,
        channel.codec.encodeMethodCall(const MethodCall('disconnected')),
        null,
      );
      await tester.pump();
      expect(client.robotWifiSender, isNull);
      expect(find.text('Connect Wi-Fi'), findsOneWidget);
    },
    variant: const TargetPlatformVariant({TargetPlatform.android}),
  );

  testWidgets(
    'Windows WASD streams movement and stops on release, settings or focus loss',
    (tester) async {
      tester.view.physicalSize = const Size(800, 400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final packets = <Map<String, dynamic>>[];
      final client = UdpHexapodClient('127.0.0.1')
        ..robotWifiSender = (bytes) async {
          packets.add(jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>);
          return true;
        };
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpWidget(MyApp(client: client));
      await tester.pump();

      const w = LogicalKeyboardKey.keyW;
      const d = LogicalKeyboardKey.keyD;

      void expectMovement(double theta) {
        final move = Command.fromJson(packets.last) as Move;
        expect(move.theta, theta);
        expect(move.gait, WalkGait.tripod);
        expect(move.stepMs, Move.defaultStepMs);
        expect(move.liftMm, WalkGait.tripod.defaultLiftMm);
      }

      Future<void> finishStopBurst() async {
        await tester.pump(const Duration(milliseconds: 30));
        await tester.pump(const Duration(milliseconds: 30));
      }

      await tester.sendKeyDownEvent(w);
      expectMovement(180);
      await tester.pump(const Duration(milliseconds: 50));
      expect(packets, hasLength(2));
      expectMovement(180);
      await tester.sendKeyDownEvent(d);
      expectMovement(225);
      await tester.sendKeyUpEvent(w);
      expectMovement(270);
      await tester.sendKeyUpEvent(d);
      expect(packets.last['id'], 'stop');
      await finishStopBurst();
      expect(
        packets.skip(4).map((packet) => packet['id']),
        List.filled(3, 'stop'),
      );

      packets.clear();
      await tester.sendKeyDownEvent(w);
      await tester.sendKeyUpEvent(w);
      await tester.sendKeyDownEvent(d);
      expectMovement(270);
      final newMovementSequence = packets.last['seq'] as int;
      await finishStopBurst();
      final oldStops = packets.where((packet) => packet['id'] == 'stop');
      expect(oldStops, hasLength(3));
      expect(
        oldStops.map((packet) => packet['seq']),
        everyElement(lessThan(newMovementSequence)),
      );

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      expect(packets.last['id'], 'stop');
      await finishStopBurst();
      await tester.pump(const Duration(milliseconds: 100));
      expect(packets.last['id'], 'stop');
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.sendKeyUpEvent(d);

      await tester.sendKeyDownEvent(w);
      expectMovement(180);
      await tester.tap(find.byTooltip('Settings'));
      expect(packets.last['id'], 'stop');
      await finishStopBurst();
      await tester.pumpAndSettle();
      final countInSettings = packets.length;
      await tester.sendKeyDownEvent(d);
      await tester.pump(const Duration(milliseconds: 100));
      await tester.sendKeyUpEvent(d);
      expect(packets, hasLength(countInSettings));
      await tester.sendKeyUpEvent(w);
      await tester.tap(find.byTooltip('Close Settings'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.sendKeyDownEvent(w);
      expectMovement(180);
      await tester.sendKeyUpEvent(w);
      await finishStopBurst();
    },
    variant: const TargetPlatformVariant({TargetPlatform.windows}),
  );

  testWidgets('Movement settings and admin limits apply to joystick commands', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(800, 400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final originalPreferences = SharedPreferencesAsyncPlatform.instance;
    const oldStepMs = 520;
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.withData({'walk_step_ms': oldStepMs});
    addTearDown(() {
      SharedPreferencesAsyncPlatform.instance = originalPreferences;
    });

    late RawDatagramSocket receiver;
    late StreamController<Map<String, dynamic>> payloads;
    late StreamSubscription<RawSocketEvent> subscription;
    late StreamIterator<Map<String, dynamic>> commands;
    late UdpHexapodClient client;
    await tester.runAsync(() async {
      receiver = await RawDatagramSocket.bind(InternetAddress.loopbackIPv4, 0);
      payloads = StreamController<Map<String, dynamic>>();
      subscription = receiver.listen((event) {
        if (event == RawSocketEvent.read) {
          final datagram = receiver.receive();
          if (datagram != null) {
            payloads.add(
              jsonDecode(utf8.decode(datagram.data)) as Map<String, dynamic>,
            );
          }
        }
      });
      commands = StreamIterator(payloads.stream);
      client = UdpHexapodClient('127.0.0.1', espPort: receiver.port);
      await client.start();
    });
    addTearDown(
      () => tester.runAsync(() async {
        client.dispose();
        await commands.cancel();
        await subscription.cancel();
        receiver.close();
        await payloads.close();
      }),
    );

    Future<Map<String, dynamic>> receiveCommand() async {
      expect(
        await commands.moveNext().timeout(const Duration(seconds: 3)),
        isTrue,
      );
      return commands.current;
    }

    final initialMovement = await loadMovementSettings();
    expect(initialMovement.tripodStepMs, oldStepMs);
    expect(initialMovement.bipodStepMs, oldStepMs);
    expect(initialMovement.rotateStepMs, Rotate.defaultStepMs);
    expect(initialMovement.tripodLiftMm, WalkGait.tripod.defaultLiftMm);
    expect(initialMovement.bipodLiftMm, WalkGait.bipod.defaultLiftMm);
    await tester.pumpWidget(
      MyApp(client: client, initialMovement: initialMovement),
    );
    await tester.pump(const Duration(seconds: 2));
    await tester.tap(find.text('Bob up/down'));
    final bob = (await tester.runAsync(receiveCommand))!;
    final defaultCommand = Command.fromJson(bob) as BobUpDown;
    expect(defaultCommand.periodMs, BobUpDown.defaultPeriodMs);
    expect(bob['seq'], 1);

    await tester.tap(find.byTooltip('Settings'));
    await tester.pumpAndSettle();
    String bobTime(int ms) => 'Cycle time: ${(ms / 1000).toStringAsFixed(1)} s';
    expect(find.text(bobTime(BobUpDown.defaultPeriodMs)), findsOneWidget);
    expect(find.text('Bipod'), findsNothing);
    expect(find.byKey(const ValueKey('bipod-speed')), findsNothing);
    await tester.tap(find.text('Admin settings'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Enable Bipod'));
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect((await MovementLimits.load()).bipodEnabled, isTrue);
    await tester.tap(find.text('Bipod'));
    await tester.pumpAndSettle();
    final bobControl = find.byKey(const ValueKey('bob-speed'));
    await tester.ensureVisible(bobControl);
    final slider = tester.getRect(bobControl);
    await tester.tapAt(Offset(slider.right - 8, slider.center.dy));
    await tester.pumpAndSettle();
    expect(find.text(bobTime(BobUpDown.minPeriodMs)), findsOneWidget);
    expect(find.text('Step time: $oldStepMs ms'), findsNWidgets(2));
    final tripodSlider = tester.getRect(
      find.byKey(const ValueKey('tripod-speed')),
    );
    await tester.tapAt(Offset(tripodSlider.left + 8, tripodSlider.center.dy));
    await tester.pumpAndSettle();
    expect(find.text('Step time: ${Move.maxStepMs} ms'), findsOneWidget);
    expect(find.text('Step time: $oldStepMs ms'), findsOneWidget);
    final bipodSlider = tester.getRect(
      find.byKey(const ValueKey('bipod-speed')),
    );
    await tester.tapAt(Offset(bipodSlider.right - 8, bipodSlider.center.dy));
    await tester.pumpAndSettle();
    expect(find.text('Step time: ${Move.minStepMs} ms'), findsOneWidget);
    final tripodHeight = find.byKey(const ValueKey('tripod-height'));
    await tester.ensureVisible(tripodHeight);
    final tripodHeightSlider = tester.getRect(tripodHeight);
    await tester.tapAt(
      Offset(tripodHeightSlider.right - 8, tripodHeightSlider.center.dy),
    );
    await tester.pumpAndSettle();
    expect(find.text('Lift: ${WalkGait.tripod.maxLiftMm} mm'), findsOneWidget);
    expect(
      find.text('Lift: ${WalkGait.bipod.defaultLiftMm} mm'),
      findsOneWidget,
    );
    final bipodHeight = find.byKey(const ValueKey('bipod-height'));
    await tester.ensureVisible(bipodHeight);
    final bipodHeightSlider = tester.getRect(bipodHeight);
    await tester.tapAt(
      Offset(bipodHeightSlider.left + 8, bipodHeightSlider.center.dy),
    );
    await tester.pumpAndSettle();
    expect(find.text('Lift: ${WalkGait.bipod.minLiftMm} mm'), findsOneWidget);
    final rotateControl = find.byKey(const ValueKey('rotate-speed'));
    await tester.ensureVisible(rotateControl);
    final rotateSlider = tester.getRect(rotateControl);
    await tester.tapAt(Offset(rotateSlider.right - 8, rotateSlider.center.dy));
    await tester.pumpAndSettle();
    expect(find.text('Step time: ${Rotate.minStepMs} ms'), findsOneWidget);
    await tester.ensureVisible(find.text('Save'));
    await tester.tap(find.text('Save'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(
      await SharedPreferencesAsync().getInt('bob_period_ms'),
      BobUpDown.minPeriodMs,
    );
    final reloadedMovement = await loadMovementSettings();
    expect(reloadedMovement.rotateStepMs, Rotate.minStepMs);
    expect(reloadedMovement.tripodStepMs, Move.maxStepMs);
    expect(reloadedMovement.bipodStepMs, Move.minStepMs);
    expect(reloadedMovement.tripodLiftMm, WalkGait.tripod.maxLiftMm);
    expect(reloadedMovement.bipodLiftMm, WalkGait.bipod.minLiftMm);

    await tester.tap(find.text('Bob up/down'));
    final adjustedBob = (await tester.runAsync(receiveCommand))!;
    expect(adjustedBob['id'], 'bob_up_down');
    expect(adjustedBob['period_ms'], BobUpDown.minPeriodMs);
    expect(adjustedBob['seq'], 2);

    await tester.tap(find.text('Stop'));
    final stop = (await tester.runAsync(receiveCommand))!;
    expect(stop['id'], 'stop');
    expect(stop['seq'], 3);
    expect(stop['session'], bob['session']);

    for (final direction in RotationDirection.values) {
      await tester.tap(find.byTooltip('Rotate ${direction.name}'));
      final rotation = (await tester.runAsync(receiveCommand))!;
      expect(rotation['id'], 'rotate');
      expect(rotation['direction'], direction.wireValue);
      expect(rotation['step_ms'], Rotate.minStepMs);
      final command = Command.fromJson(rotation) as Rotate;
      expect(command.direction, direction);
      expect(command.stepMs, Rotate.minStepMs);
    }
    await tester.tap(find.text('Stop'));
    expect((await tester.runAsync(receiveCommand))!['id'], 'stop');

    Future<void> verifyWalk(
      String id,
      WalkGait gait,
      int stepMs,
      int liftMm,
    ) async {
      final drag = await tester.startGesture(
        tester.getCenter(find.byType(Joystick)),
      );
      await drag.moveBy(const Offset(40, 0));
      await tester.pump(const Duration(milliseconds: 55));
      final walk = (await tester.runAsync(receiveCommand))!;
      expect(walk['id'], id);
      final walkCommand = Command.fromJson(walk) as Move;
      expect(walkCommand.stepMs, stepMs);
      expect(walkCommand.liftMm, liftMm);
      expect(walkCommand.gait, gait);
      await tester.tap(find.text('Stop'), pointer: 2);
      await tester.pump(const Duration(milliseconds: 55));
      expect((await tester.runAsync(receiveCommand))!['id'], 'stop');
      await drag.up();
      await tester.pump();
      for (var i = 0; i < 3; i++) {
        if (i > 0) await tester.pump(const Duration(milliseconds: 30));
        final release = (await tester.runAsync(receiveCommand))!;
        expect(release['id'], 'stop');
      }
    }

    await verifyWalk(
      'move_bipod',
      WalkGait.bipod,
      Move.minStepMs,
      WalkGait.bipod.minLiftMm,
    );
    await tester.tap(find.byTooltip('Settings'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Admin settings'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Enable Bipod'));

    Future<void> setBound(String key, int value) async {
      final field = find.byKey(ValueKey(key));
      await tester.ensureVisible(field);
      await tester.enterText(field, '$value');
    }

    await setBound('tripodSpeed-min', 500);
    await setBound('tripodSpeed-max', 801);
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(
      find.text('Use ${Move.minStepMs}–${Move.maxStepMs}'),
      findsOneWidget,
    );
    await setBound('tripodSpeed-max', 499);
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(find.text('Below minimum'), findsOneWidget);
    expect((await MovementLimits.load()).bipodEnabled, isTrue);
    await setBound('tripodSpeed-max', 620);
    await setBound('tripodHeight-max', 18);
    await setBound('bobSpeed-min', 1225);
    await setBound('bobSpeed-max', 1225);
    await tester.tap(find.text('Save'));
    await tester.pump();
    for (var i = 0; i < 3; i++) {
      if (i > 0) await tester.pump(const Duration(milliseconds: 30));
      expect((await tester.runAsync(receiveCommand))!['id'], 'stop');
    }
    await tester.pumpAndSettle();
    expect(find.text('Bipod'), findsNothing);
    expect(find.byKey(const ValueKey('bipod-height')), findsNothing);
    expect(find.text('Step time: 620 ms'), findsOneWidget);
    await tester.ensureVisible(find.byKey(const ValueKey('bob-speed')));
    expect(find.text('Cycle time: 1.225 s'), findsOneWidget);
    expect(
      tester.widget<Slider>(find.byKey(const ValueKey('bob-speed'))).onChanged,
      isNull,
    );
    final limits = await MovementLimits.load();
    expect(limits.bipodEnabled, isFalse);
    expect(limits.rangeFor(MotionControl.tripodSpeed), (min: 500, max: 620));
    expect((await loadMovementSettings()).tripodStepMs, Move.maxStepMs);
    await tester.tap(find.byTooltip('Close Settings'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.text('Bob up/down'));
    expect((await tester.runAsync(receiveCommand))!['period_ms'], 1225);
    await verifyWalk('move', WalkGait.tripod, 620, 18);
    expect(tester.takeException(), isNull);
  });
}
