import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../services/update_checker.dart';

/// The update checker used by the auto-check. A plain [Provider] so
/// tests can override it with a fake HTTP client + package info.
final updateCheckerProvider = Provider<UpdateChecker>(
  (ref) => UpdateChecker(),
);

/// Whether in-app updates apply on this platform (Android only —
/// GitHub APKs cannot install elsewhere). A provider so tests can
/// override it on the host, where [UpdateChecker.isSupported] is
/// false.
final updateSupportedProvider = Provider<bool>(
  (ref) => UpdateChecker.isSupported,
);

/// Automatic update check: at most once a day, only on Android.
///
/// The [FutureProvider] runs once per app lifetime (Riverpod caches
/// it); the shared_preferences timestamp throttles across restarts.
/// The result is the [UpdateAvailable] release when one exists, and
/// null otherwise — up-to-date and failed checks stay silent, so the
/// home screen only ever has to handle "an update is available".
/// A manual check from Settings calls [UpdateChecker.check] directly
/// and also records the timestamp (see [recordManualCheck]).
final updateCheckProvider = FutureProvider<UpdateAvailable?>((ref) async {
  if (!ref.read(updateSupportedProvider)) return null;
  final prefs = await SharedPreferences.getInstance();
  final lastCheck = prefs.getInt(UpdateChecker.lastCheckPrefsKey);
  final nowMs = DateTime.now().millisecondsSinceEpoch;
  if (!UpdateChecker.shouldAutoCheck(lastCheck, nowMs)) return null;
  final result = await ref.read(updateCheckerProvider).check();
  await prefs.setInt(UpdateChecker.lastCheckPrefsKey, nowMs);
  return result is UpdateAvailable ? result : null;
});

/// Records a manual check (from Settings) so the auto-check does not
/// immediately re-run after it.
Future<void> recordManualCheck() async {
  final prefs = await SharedPreferences.getInstance();
  await prefs.setInt(
    UpdateChecker.lastCheckPrefsKey,
    DateTime.now().millisecondsSinceEpoch,
  );
}
