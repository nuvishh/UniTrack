import 'package:flutter_test/flutter_test.dart';
import 'package:unitrack/models/provider_registry.dart';
import 'package:unitrack/models/saved_vehicle.dart';
import 'package:unitrack/models/vehicle.dart';
import 'package:unitrack/models/vehicle_category.dart';
import 'package:unitrack/services/fleet_import.dart';

/// A remote (registry) provider entry — fleet-capable like the
/// built-in fleet providers, since the generic client returns the
/// fleet when the device id is empty.
const _remoteEntry = RegistryEntry(
  key: 'testfleet',
  displayName: 'Test Fleet',
  baseUrl: 'https://example.invalid/api',
  auth: RegistryAuth(style: 'header', headerName: 'x-api-key'),
  deviceIdLabel: 'Device ID',
  deviceIdHint: '',
  secretLabel: 'API Key',
  secretHint: '',
  authKind: 'apiKey',
  supportsHistory: false,
  verified: false,
  genericCompatible: true,
  overrideBuiltin: false,
  timeoutSeconds: 20,
  minPollIntervalSeconds: 60,
  rateLimitNote: '',
  fleetEndpoint: RegistryEndpoint(method: 'GET', path: '/vehicles'),
  fields: RegistryFieldMapping(id: 'id', displayName: 'name'),
);

Vehicle _vehicle({
  required String id,
  required String displayName,
  String? imei,
}) => Vehicle(
  id: id,
  displayName: displayName,
  providerKey: 'aargee',
  imei: imei,
);

SavedVehicle _saved({
  required String id,
  required String providerKey,
  required String deviceId,
  String? regNo,
}) => SavedVehicle(
  id: id,
  providerKey: providerKey,
  deviceId: deviceId,
  regNo: regNo,
);

void main() {
  group('supportsFleetImportFor', () {
    test('fleet-capable built-ins return true', () {
      for (final key in [
        'aargee',
        'transight',
        'avlview',
        'voltysoft',
        'radiant',
        'hashtrace',
      ]) {
        expect(supportsFleetImportFor(key, null), isTrue, reason: key);
      }
    });

    test('per-vehicle-only built-ins return false', () {
      for (final key in ['mercydatrack', 'mercydatrack4g', 'pauldeatrack']) {
        expect(supportsFleetImportFor(key, null), isFalse, reason: key);
      }
    });

    test('unknown keys return false instead of throwing', () {
      expect(supportsFleetImportFor('no-such-provider', null), isFalse);
    });

    test('remote registry providers are fleet-capable', () {
      const registry = ProviderRegistry(version: 1, entries: [_remoteEntry]);
      expect(supportsFleetImportFor('testfleet', registry), isTrue);
    });
  });

  group('isVehicleAlreadySaved', () {
    test('matches by vehicle id', () {
      final saved = [_saved(id: 's1', providerKey: 'aargee', deviceId: '42')];
      expect(
        isVehicleAlreadySaved(
          _vehicle(id: '42', displayName: 'KL01AB1234'),
          saved,
          'aargee',
        ),
        isTrue,
      );
    });

    test('matches by IMEI when the saved id is the IMEI', () {
      final saved = [
        _saved(
          id: 's1',
          providerKey: 'aargee',
          deviceId: '864111111111111',
        ),
      ];
      expect(
        isVehicleAlreadySaved(
          _vehicle(
            id: '7',
            displayName: 'KL01AB1234',
            imei: '864111111111111',
          ),
          saved,
          'aargee',
        ),
        isTrue,
      );
    });

    test('matches by reg no, ignoring spaces and case', () {
      final saved = [
        _saved(
          id: 's1',
          providerKey: 'aargee',
          deviceId: 'other-id',
          regNo: 'KL 13 AD 8772',
        ),
      ];
      expect(
        isVehicleAlreadySaved(
          _vehicle(id: '9', displayName: 'KL13AD8772'),
          saved,
          'aargee',
        ),
        isTrue,
      );
    });

    test('does not match a vehicle saved under another provider', () {
      final saved = [
        _saved(id: 's1', providerKey: 'transight', deviceId: '42'),
      ];
      expect(
        isVehicleAlreadySaved(
          _vehicle(id: '42', displayName: 'KL01AB1234'),
          saved,
          'aargee',
        ),
        isFalse,
      );
    });

    test('does not match when nothing lines up', () {
      final saved = [_saved(id: 's1', providerKey: 'aargee', deviceId: '1')];
      expect(
        isVehicleAlreadySaved(
          _vehicle(id: '2', displayName: 'KL01AB1234', imei: '864222222222222'),
          saved,
          'aargee',
        ),
        isFalse,
      );
    });
  });

  group('savedVehicleForImport', () {
    test('maps the fleet vehicle to a saved vehicle', () {
      final saved = savedVehicleForImport(
        providerKey: 'aargee',
        vehicle: _vehicle(
          id: '42',
          displayName: 'KL01AB1234',
          imei: '864111111111111',
        ),
        uniqueId: 'import_1_0',
      );
      expect(saved.id, 'import_1_0');
      expect(saved.providerKey, 'aargee');
      // The provider-local id is the device id — this is what the
      // tracker polls and matches on after import.
      expect(saved.deviceId, '42');
      expect(saved.displayName, 'KL01AB1234');
      expect(saved.regNo, 'KL01AB1234');
      expect(saved.category, VehicleCategory.other);
    });

    test('each batch entry keeps its own id', () {
      final first = savedVehicleForImport(
        providerKey: 'aargee',
        vehicle: _vehicle(id: '1', displayName: 'A'),
        uniqueId: 'import_1_0',
      );
      final second = savedVehicleForImport(
        providerKey: 'aargee',
        vehicle: _vehicle(id: '2', displayName: 'B'),
        uniqueId: 'import_1_1',
      );
      expect(first.id, isNot(second.id));
    });

    test('uses the provider-reported type when one exists', () {
      // SimplyTrack reports vehicleType in its raw JSON (see its
      // client test fixtures: "vehicleType": "BUS").
      final saved = savedVehicleForImport(
        providerKey: 'voltysoft',
        vehicle: const Vehicle(
          id: '860000000000001',
          displayName: 'KL01AB1234',
          providerKey: 'voltysoft',
          rawJson: {'vehicleType': 'BUS'},
        ),
        uniqueId: 'import_2_0',
      );
      expect(saved.category, VehicleCategory.bus);
    });
  });

  group('inferCategoryFromType', () {
    test('bus spellings', () {
      for (final raw in ['BUS', 'Bus', 'Mini Bus', 'minibus', 'coach']) {
        expect(
          inferCategoryFromType(raw),
          VehicleCategory.bus,
          reason: raw,
        );
      }
    });

    test('car spellings', () {
      for (final raw in ['CAR', 'Car', 'Sedan', 'SUV', 'suv']) {
        expect(
          inferCategoryFromType(raw),
          VehicleCategory.car,
          reason: raw,
        );
      }
    });

    test('truck spellings', () {
      for (final raw in ['TRUCK', 'Truck', 'Lorry', 'lorry']) {
        expect(
          inferCategoryFromType(raw),
          VehicleCategory.truck,
          reason: raw,
        );
      }
    });

    test('bike spellings', () {
      for (final raw in ['BIKE', 'Bike', 'Motorcycle', 'Scooter']) {
        expect(
          inferCategoryFromType(raw),
          VehicleCategory.bike,
          reason: raw,
        );
      }
    });

    test('unknown, missing and empty types are other', () {
      for (final raw in [null, '', '   ', 'Tractor', 'Auto', 'Unknown']) {
        expect(
          inferCategoryFromType(raw),
          VehicleCategory.other,
          reason: '$raw',
        );
      }
    });
  });

  group('inferCategory', () {
    test('reads vehicleType from the raw JSON', () {
      const vehicle = Vehicle(
        id: '1',
        displayName: 'KL01AB1234',
        providerKey: 'voltysoft',
        rawJson: {'vehicleType': 'BUS'},
      );
      expect(inferCategory(vehicle), VehicleCategory.bus);
    });

    test('no type field means other (e.g. AVLView, Aargee)', () {
      // AVLView snapshots carry plate/imei/speed but no type field.
      const vehicle = Vehicle(
        id: '11111111-2222-3333-4444-555555555555',
        displayName: 'KL13AJ5707',
        providerKey: 'avlview',
        imei: '860000000000001',
        rawJson: {'plateNumber': 'KL13AJ5707', 'status': 'S'},
      );
      expect(inferCategory(vehicle), VehicleCategory.other);
    });
  });
}
