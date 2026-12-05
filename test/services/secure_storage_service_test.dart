import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:unitrack/models/saved_vehicle.dart';
import 'package:unitrack/models/vehicle_category.dart';
import 'package:unitrack/services/secure_storage_service.dart';

// All values below are FAKE examples — never real reg numbers, IMEIs,
// vehicle ids or keys.

/// In-memory stand-in for the flutter_secure_storage platform channel,
/// recording every call so tests can prove a secret was (not) touched.
class _FakeSecureStorage {
  final values = <String, String>{};
  final calls = <String>[];

  void install() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      (call) async {
        final args = call.arguments as Map?;
        final key = args?['key'] as String?;
        calls.add('${call.method}:${key ?? ''}');
        switch (call.method) {
          case 'read':
            return values[key];
          case 'write':
            values[key!] = args!['value'] as String;
            return null;
          case 'delete':
            values.remove(key);
            return null;
          case 'deleteAll':
            values.clear();
            return null;
          case 'readAll':
            return Map<String, String>.from(values);
          case 'containsKey':
            return values.containsKey(key);
        }
        return null;
      },
    );
  }

  void uninstall() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      null,
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const vehiclesKey = 'unitrack_saved_vehicles_v1';

  late _FakeSecureStorage fakeSecure;

  setUp(() {
    fakeSecure = _FakeSecureStorage()..install();
    fakeSecure.values['unitrack_secret_v1'] = 'fake-secret-1';
  });

  tearDown(() => fakeSecure.uninstall());

  Future<void> seedVehicles(List<SavedVehicle> vehicles) async {
    SharedPreferences.setMockInitialValues({
      vehiclesKey: jsonEncode(vehicles.map((v) => v.toJson()).toList()),
    });
  }

  test('updateVehicle changes fields, keeps the id, leaves the secret alone',
      () async {
    await seedVehicles([
      const SavedVehicle(
        id: 'v1',
        providerKey: 'avlview',
        deviceId: '10001',
        regNo: 'KL13AJ5707',
        displayName: 'KL13AJ5707',
      ),
    ]);
    final storage = SecureStorageService();
    fakeSecure.calls.clear();

    await storage.updateVehicle(
      const SavedVehicle(
        id: 'v1',
        providerKey: 'avlview',
        deviceId: '10001',
        regNo: 'KL13AJ5707',
        displayName: 'School Bus 7',
        category: VehicleCategory.bus,
      ),
    );

    final loaded = await storage.loadVehicles();
    expect(loaded, hasLength(1));
    expect(loaded.first.id, 'v1');
    expect(loaded.first.displayName, 'School Bus 7');
    expect(loaded.first.category, VehicleCategory.bus);
    // The secret was never re-written or deleted by the update.
    expect(fakeSecure.values['unitrack_secret_v1'], 'fake-secret-1');
    expect(
      fakeSecure.calls.where(
        (c) => c.startsWith('write:unitrack_secret_v1'),
      ),
      isEmpty,
    );
    expect(
      fakeSecure.calls.where(
        (c) => c.startsWith('delete:unitrack_secret_v1'),
      ),
      isEmpty,
    );
  });

  test('updateVehicle on an unknown id leaves the list unchanged', () async {
    await seedVehicles([
      const SavedVehicle(
        id: 'v1',
        providerKey: 'avlview',
        deviceId: '10001',
      ),
    ]);
    final storage = SecureStorageService();

    await storage.updateVehicle(
      const SavedVehicle(
        id: 'nope',
        providerKey: 'avlview',
        deviceId: '10001',
        category: VehicleCategory.bus,
      ),
    );

    final loaded = await storage.loadVehicles();
    expect(loaded, hasLength(1));
    expect(loaded.first.id, 'v1');
    expect(loaded.first.category, VehicleCategory.other);
  });
}
