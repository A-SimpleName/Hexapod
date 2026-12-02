import 'package:flutter/services.dart';

typedef PhoneOrientation = ({
  double yaw,
  double pitch,
  double roll,
  int rotation,
});

Stream<PhoneOrientation> phoneOrientationEvents() =>
    const EventChannel('hexapod/orientation').receiveBroadcastStream().map(
      (data) => switch (data) {
        [double yaw, double pitch, double roll, int rotation]
            when yaw.isFinite && pitch.isFinite && roll.isFinite =>
          (yaw: yaw, pitch: pitch, roll: roll, rotation: rotation),
        _ => throw const FormatException('Invalid orientation reading.'),
      },
    );
