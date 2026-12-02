import 'package:app/commands/commands.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

typedef MovementSettings = ({
  int bobPeriodMs,
  int rotateStepMs,
  int tripodStepMs,
  int bipodStepMs,
  int tripodLiftMm,
  int bipodLiftMm,
  WalkGait gait,
});

final MovementSettings defaultMovementSettings = (
  bobPeriodMs: BobUpDown.defaultPeriodMs,
  rotateStepMs: Rotate.defaultStepMs,
  tripodStepMs: Move.defaultStepMs,
  bipodStepMs: Move.defaultStepMs,
  tripodLiftMm: WalkGait.tripod.defaultLiftMm,
  bipodLiftMm: WalkGait.bipod.defaultLiftMm,
  gait: WalkGait.tripod,
);

const _bobPeriodKey = 'bob_period_ms';
const _rotateStepKey = 'rotate_step_ms';
const _tripodStepKey = 'tripod_step_ms';
const _bipodStepKey = 'bipod_step_ms';
const _tripodLiftKey = 'tripod_lift_mm';
const _bipodLiftKey = 'bipod_lift_mm';
const _legacyWalkStepKey = 'walk_step_ms';

Future<MovementSettings> loadMovementSettings() async {
  late final preferences = SharedPreferencesAsync();

  Future<int> load(String key, int fallback, int min, int max) async {
    try {
      final saved = await preferences.getInt(key);
      if (saved != null && saved >= min && saved <= max) return saved;
    } catch (error) {
      debugPrint('Could not load $key: $error');
    }
    return fallback;
  }

  final bobPeriodMs = await load(
    _bobPeriodKey,
    BobUpDown.defaultPeriodMs,
    BobUpDown.minPeriodMs,
    BobUpDown.maxPeriodMs,
  );
  // Seed each gait from the old shared value until that gait is edited.
  final legacyStepMs = await load(
    _legacyWalkStepKey,
    Move.defaultStepMs,
    Move.minStepMs,
    Move.maxStepMs,
  );
  return (
    bobPeriodMs: bobPeriodMs,
    rotateStepMs: await load(
      _rotateStepKey,
      Rotate.defaultStepMs,
      Rotate.minStepMs,
      Rotate.maxStepMs,
    ),
    tripodStepMs: await load(
      _tripodStepKey,
      legacyStepMs,
      Move.minStepMs,
      Move.maxStepMs,
    ),
    bipodStepMs: await load(
      _bipodStepKey,
      legacyStepMs,
      Move.minStepMs,
      Move.maxStepMs,
    ),
    tripodLiftMm: await load(
      _tripodLiftKey,
      WalkGait.tripod.defaultLiftMm,
      WalkGait.tripod.minLiftMm,
      WalkGait.tripod.maxLiftMm,
    ),
    bipodLiftMm: await load(
      _bipodLiftKey,
      WalkGait.bipod.defaultLiftMm,
      WalkGait.bipod.minLiftMm,
      WalkGait.bipod.maxLiftMm,
    ),
    gait: WalkGait.tripod,
  );
}

Future<void> saveMovementSettings({
  required MovementSettings previous,
  required MovementSettings settings,
}) async {
  final changed = {
    if (settings.bobPeriodMs != previous.bobPeriodMs)
      _bobPeriodKey: settings.bobPeriodMs,
    if (settings.rotateStepMs != previous.rotateStepMs)
      _rotateStepKey: settings.rotateStepMs,
    if (settings.tripodStepMs != previous.tripodStepMs)
      _tripodStepKey: settings.tripodStepMs,
    if (settings.bipodStepMs != previous.bipodStepMs)
      _bipodStepKey: settings.bipodStepMs,
    if (settings.tripodLiftMm != previous.tripodLiftMm)
      _tripodLiftKey: settings.tripodLiftMm,
    if (settings.bipodLiftMm != previous.bipodLiftMm)
      _bipodLiftKey: settings.bipodLiftMm,
  };
  if (changed.isEmpty) return;
  final preferences = SharedPreferencesAsync();
  await Future.wait(
    changed.entries.map((entry) => preferences.setInt(entry.key, entry.value)),
  );
}
