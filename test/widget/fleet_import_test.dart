import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:unitrack/models/saved_vehicle.dart';
import 'package:unitrack/providers/storage_provider.dart';
import 'package:unitrack/screens/add_vehicle_screen.dart';
import 'package:unitrack/services/secure_storage_service.dart';
import 'package:unitrack/theme/app_theme.dart';

/// In-memory stand-in for [SecureStorageService]: no storage, no
/// network.
class _FakeStorage extends SecureStorageService {
  @override
  Future<List<SavedVehicle>> loadVehicles() async => const [];

  @override
  Future<Duration> getRefreshInterval() async =>
      const Duration(seconds: 60);

  @override
  Future<void> setRefreshInterval(Duration interval) async {}

  @override
  Future<String?> readSecret(String vehicleId) async => null;
}

Future<void> _pumpWizard(WidgetTester tester) async {
  // Tall viewport: the mode selector sits below nine provider cards,
  // so a phone-sized viewport would need scrolling to reach it.
  tester.view.physicalSize = const Size(360, 3000);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues({});
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        secureStorageServiceProvider.overrideWithValue(_FakeStorage()),
      ],
      child: MaterialApp(
        theme: AppTheme.light,
        home: const AddVehicleScreen(),
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 100));
}

void main() {
  group('fleet import mode', () {
    testWidgets('mode selector shows for Aargee', (tester) async {
      await _pumpWizard(tester);

      expect(find.text('Add one vehicle'), findsOneWidget);
      expect(find.text('Import whole fleet'), findsOneWidget);
    });

    testWidgets('mode selector is hidden for MercyDataTrack', (
      tester,
    ) async {
      await _pumpWizard(tester);

      await tester.tap(find.text('Mercydatrack'));
      await tester.pumpAndSettle();

      expect(find.text('Add one vehicle'), findsNothing);
      expect(find.text('Import whole fleet'), findsNothing);
    });

    testWidgets('import mode hides the per-vehicle fields', (tester) async {
      await _pumpWizard(tester);

      await tester.tap(find.text('Import whole fleet'));
      await tester.pump();
      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();

      // Only the account secret is asked for — no device id, reg no,
      // display name or vehicle type.
      expect(find.text('IMEI / Vehicle ID'), findsNothing);
      expect(find.text('Registration number (optional)'), findsNothing);
      expect(find.text('Display name (optional)'), findsNothing);
      expect(find.text('Vehicle type'), findsNothing);
      expect(find.text('API Key'), findsOneWidget);
      expect(find.textContaining('Only the account secret'), findsOneWidget);
    });

    testWidgets('import mode requires the secret before continuing', (
      tester,
    ) async {
      await _pumpWizard(tester);

      await tester.tap(find.text('Import whole fleet'));
      await tester.pump();
      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();

      // Empty secret blocks the move to the test step.
      await tester.tap(find.text('Continue'));
      await tester.pump();
      expect(find.text('Required'), findsOneWidget);
      expect(find.text('Test connection'), findsNothing);
    });
  });
}
