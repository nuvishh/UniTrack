import '../models/provider_registry.dart';
import '../models/saved_vehicle.dart';
import '../models/vehicle.dart';
import '../models/vehicle_category.dart';
import '../utils/parsing.dart';
import 'providers/gps_provider_client.dart';
import 'providers/provider_client_factory.dart';

/// Easy Fleet Import: pure helpers (no widgets, no I/O) so they are
/// unit-testable without a device.
///
/// Flow: for a fleet-capable provider the wizard fetches the whole
/// fleet with an empty device id (the provider clients already return
/// the fleet then — Aargee, Transight, AVLView, SimplyTrack, LiveTrace,
/// HashTrace and remote registry clients), shows the vehicles as a
/// checklist, and saves each selected one with the same account
/// secret. MercyDataTrack (2G/4G) and PauldeaTrack have no fleet
/// endpoint, so they stay one-by-one.

/// True when [providerKey] can list its whole fleet from the account
/// credentials alone (empty device id). Unknown keys return false
/// instead of throwing, so the wizard simply hides the import option.
bool supportsFleetImportFor(String providerKey, ProviderRegistry? registry) {
  try {
    return clientForSavedVehicle(providerKey, registry).supportsFleetImport;
  } on ProviderException {
    return false;
  }
}

/// True when [vehicle] is already saved under [providerKey] — same
/// provider + device id. Uses the tracker's own matching rule
/// (see TrackerService.fetchHistoryFor): the saved device id equals
/// the vehicle id or IMEI, or the saved reg no equals the vehicle
/// name/plate (normalised, so "KL 13 AD 8772" matches "KL13AD8772").
bool isVehicleAlreadySaved(
  Vehicle vehicle,
  List<SavedVehicle> saved,
  String providerKey,
) {
  final reg = normalizeRegNo(vehicle.displayName);
  return saved.any(
    (s) =>
        s.providerKey == providerKey &&
        (s.deviceId == vehicle.id ||
            (vehicle.imei != null && s.deviceId == vehicle.imei) ||
            (s.regNo != null && normalizeRegNo(s.regNo!) == reg)),
  );
}

/// Infers the vehicle category from a provider-reported type string,
/// e.g. SimplyTrack's `vehicleType` ("BUS"). Matching is
/// case-insensitive and tolerant of compounds ("Mini Bus", "BUS").
/// Anything unrecognised — including null or empty — is
/// [VehicleCategory.other].
VehicleCategory inferCategoryFromType(String? rawType) {
  final type = rawType?.trim().toLowerCase() ?? '';
  if (type.isEmpty) return VehicleCategory.other;
  if (type.contains('bus') || type.contains('coach')) {
    return VehicleCategory.bus;
  }
  if (type.contains('truck') || type.contains('lorry')) {
    return VehicleCategory.truck;
  }
  if (type.contains('bike') ||
      type.contains('motorcycle') ||
      type.contains('scooter')) {
    return VehicleCategory.bike;
  }
  if (type.contains('car') ||
      type.contains('sedan') ||
      type.contains('suv')) {
    return VehicleCategory.car;
  }
  return VehicleCategory.other;
}

/// The category a fleet [vehicle] imports as, from the type its
/// provider reports in [Vehicle.rawJson]. Only SimplyTrack reports a
/// type today (`vehicleType` — see its client test fixtures); every
/// other fleet provider has no type field in its response shape, so
/// those import as [VehicleCategory.other] and the user fixes the
/// type with Edit.
VehicleCategory inferCategory(Vehicle vehicle) =>
    inferCategoryFromType(vehicle.rawJson['vehicleType']?.toString());

/// The [SavedVehicle] an imported fleet [vehicle] is stored as.
///
/// The provider-local id becomes the device id — exactly what the
/// tracker polls and matches on for a manually added vehicle, so an
/// imported vehicle behaves identically after import. The
/// provider-reported name/plate is kept as both reg no and display
/// name, and the category is inferred from the provider-reported
/// type where one exists (SimplyTrack only — see [inferCategory]);
/// otherwise it is [VehicleCategory.other] and the user fixes it
/// with Edit.
///
/// [uniqueId] must be unique per saved vehicle in one import batch
/// (e.g. `'import_<millis>_<index>'`) — two vehicles saved with the
/// same id would overwrite each other in storage.
SavedVehicle savedVehicleForImport({
  required String providerKey,
  required Vehicle vehicle,
  required String uniqueId,
}) {
  return SavedVehicle(
    id: uniqueId,
    providerKey: providerKey,
    deviceId: vehicle.id,
    regNo: vehicle.displayName,
    displayName: vehicle.displayName,
    category: inferCategory(vehicle),
  );
}
