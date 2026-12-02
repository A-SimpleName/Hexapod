import 'package:app/pages/home_page.dart';
import 'package:app/services/movement_limits.dart';
import 'package:app/services/movement_settings.dart';
import 'package:app/services/send_to_esp.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  await SystemChrome.setPreferredOrientations([
    DeviceOrientation.landscapeLeft,
    DeviceOrientation.landscapeRight,
  ]);

  final client = UdpHexapodClient('192.168.4.1');
  try {
    await client.start();
  } catch (e) {
    debugPrint('[UDP] FEHLER beim Initialisieren des UDP-Clients: $e');
  }

  runApp(
    MyApp(
      client: client,
      initialMovement: await loadMovementSettings(),
      initialLimits: await MovementLimits.load(),
    ),
  );
}

class MyApp extends StatelessWidget {
  final UdpHexapodClient client;
  final MovementSettings? initialMovement;
  final MovementLimits initialLimits;

  const MyApp({
    super.key,
    required this.client,
    this.initialMovement,
    this.initialLimits = const MovementLimits.defaults(),
  });

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Flutter Demo',
    theme: ThemeData(
      colorScheme: ColorScheme.fromSeed(seedColor: Colors.deepPurple),
    ),
    initialRoute: 'HomePage',
    routes: {
      'HomePage': (context) => HomePage(
        title: 'Hexapod Controls',
        client: client,
        initialMovement: initialMovement ?? defaultMovementSettings,
        initialLimits: initialLimits,
      ),
    },
  );
}
