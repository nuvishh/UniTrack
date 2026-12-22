import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../models/provider_credentials.dart';
import '../models/provider_registry.dart';
import '../models/saved_vehicle.dart';
import '../models/trip_report.dart';
import '../models/vehicle.dart';
import '../utils/parsing.dart';
import 'providers/gps_provider_client.dart';
import 'providers/provider_client_factory.dart';
import 'secure_storage_service.dart';

/// Aggregates live vehicles across all saved provider accounts.
///
/// Polls on a timer (default 60s). Each provider account is never polled
/// faster than its own [GpsProvider.minPollInterval], however short the
/// user sets the global interval — this is what keeps SimplyTrack inside
/// its 100 requests/hour limit and Aargee inside its daily limits.
///
/// State is exposed through [ValueNotifier]s so screens rebuild on
/// every refresh. A failure for one account never blocks the others;
/// per-account errors are collected in [lastError].
class TrackerService {
  TrackerService({required this.storage, this.httpClient});

  final SecureStorageService storage;

  /// Test seam: an injected HTTP client is passed through to providers.
  final http.Client? httpClient;

  /// All vehicles currently known, de-duplicated by provider + id.
  final ValueNotifier<List<Vehicle>> vehicles = ValueNotifier([]);

  final ValueNotifier<bool> isRefreshing = ValueNotifier(false);

  /// Human-readable per-account errors from the last refresh, or null.
  final ValueNotifier<String?> lastError = ValueNotifier(null);

  /// Downloaded provider registry, when one is available. Set by
  /// [TrackerNotifier] from [registryProvider]. Built-in clients are
  /// used whenever there is no registry; a registry entry only adds a
  /// provider or overrides a built-in under the rule in
  /// providers/README.md (see [clientForSavedVehicle]).
  ProviderRegistry? registry;

  Duration refreshInterval = const Duration(seconds: 60);

  final Map<String, DateTime> _lastFetchByAccount = {};
  Timer? _timer;

  Future<void> init() async {
    refreshInterval = await storage.getRefreshInterval();
  }

  void startPolling() {
    stopPolling();
    _timer = Timer.periodic(refreshInterval, (_) => refreshAll());
  }

  void stopPolling() {
    _timer?.cancel();
    _timer = null;
  }

  Future<void> setRefreshInterval(Duration interval) async {
    refreshInterval = interval;
    await storage.setRefreshInterval(interval);
    startPolling();
  }

  /// Re-stamps the saved categories onto the live vehicles already in
  /// memory — no network fetch. Used after editing a vehicle so the
  /// fleet list shows the new category immediately, even when the
  /// account is not due for a poll yet ([_refreshAccount]'s
  /// minimum-interval guard would otherwise keep the old category
  /// until the next poll).
  Future<void> restampCategories() async {
    final saved = await storage.loadVehicles();
    vehicles.value = vehicles.value.map((vehicle) {
      final account = _strictMatchingAccount(vehicle, saved);
      return account == null
          ? vehicle
          : vehicle.copyWith(category: account.category);
    }).toList();
  }

  /// The saved account a live [vehicle] belongs to: same provider,
  /// and the saved device id equals the vehicle id or IMEI, or the
  /// saved reg no equals the vehicle name/plate (normalised) — the
  /// same rule [fetchHistoryFor] uses, but WITHOUT its first-account
  /// fallback: stamping a category from the wrong account of the
  /// same provider would be worse than stamping none.
  SavedVehicle? _strictMatchingAccount(
    Vehicle vehicle,
    List<SavedVehicle> saved,
  ) {
    final reg = normalizeRegNo(vehicle.displayName);
    for (final account in saved) {
      if (account.providerKey != vehicle.providerKey) continue;
      if (account.deviceId == vehicle.id ||
          (vehicle.imei != null && account.deviceId == vehicle.imei) ||
          (account.regNo != null && normalizeRegNo(account.regNo!) == reg)) {
        return account;
      }
    }
    return null;
  }

  /// Refreshes every saved account that is due for a poll.
  Future<void> refreshAll() async {
    if (isRefreshing.value) return;
    isRefreshing.value = true;
    try {
      final saved = await storage.loadVehicles();
      final merged = <String, Vehicle>{
        for (final v in vehicles.value) '${v.providerKey}:${v.id}': v,
      };
      final errors = <String>[];
      for (final account in saved) {
        await _refreshAccount(account, merged, errors);
      }
      final sorted = merged.values.toList()
        ..sort((a, b) => a.displayName.compareTo(b.displayName));
      vehicles.value = sorted;
      lastError.value = errors.isEmpty ? null : errors.join('\n');
    } finally {
      isRefreshing.value = false;
    }
  }

  Future<void> _refreshAccount(
    SavedVehicle account,
    Map<String, Vehicle> merged,
    List<String> errors,
  ) async {
    final displayName = providerDisplayNameFor(account.providerKey, registry);
    final minInterval = minPollIntervalFor(account.providerKey, registry);
    final accountKey = '${account.providerKey}:${account.deviceId}';
    final lastFetch = _lastFetchByAccount[accountKey];
    if (lastFetch != null &&
        DateTime.now().difference(lastFetch) < minInterval) {
      return;
    }
    try {
      final secret = await storage.readSecret(account.id);
      if (secret == null || secret.isEmpty) {
        errors.add(
          '${account.displayName ?? account.deviceId}: no credentials saved.',
        );
        return;
      }
      final client = clientForSavedVehicle(account.providerKey, registry);
      final credentials = ProviderCredentials(
        deviceId: account.deviceId,
        secret: secret,
        regNo: account.regNo,
        displayName: account.displayName,
      );
      final fetched = await client.fetchLiveVehicles(
        credentials,
        httpClient: httpClient,
      );
      _lastFetchByAccount[accountKey] = DateTime.now();
      for (final vehicle in fetched) {
        // Stamp the saved vehicle's category on the live snapshot —
        // provider clients never know the vehicle type.
        merged['${vehicle.providerKey}:${vehicle.id}'] = vehicle.copyWith(
          category: account.category,
        );
      }
    } on ProviderException catch (e) {
      errors.add('$displayName: ${e.message}');
    } on UnsupportedError catch (e) {
      errors.add('$displayName: ${e.message}');
    } on TimeoutException {
      // A slow account used to abort the whole refresh (and leave the
      // fleet list stale); now it is just one error line and the next
      // refresh retries it.
      errors.add('$displayName: timed out — will retry next refresh.');
    } catch (e) {
      errors.add('$displayName: $e');
    }
  }

  /// Fetches history for [vehicle] between [from] and [to], using the
  /// saved account that matches it (by provider + device id / IMEI /
  /// reg no, falling back to the first account of that provider).
  /// Throws [UnsupportedError] for live-snapshot-only providers.
  Future<List<Vehicle>> fetchHistoryFor(
    Vehicle vehicle, {
    required DateTime from,
    required DateTime to,
  }) async {
    final resolved = await _resolveAccount(vehicle);
    return resolved.client.fetchHistory(
      resolved.credentials,
      from: from,
      to: to,
      httpClient: httpClient,
    );
  }

  /// Fetches a trip report (summary + timeline, no route) for
  /// [vehicle] — APM KingsTrack-style providers.
  Future<ProviderTripReport> fetchTripReportFor(
    Vehicle vehicle, {
    required DateTime from,
    required DateTime to,
  }) async {
    final resolved = await _resolveAccount(vehicle);
    return resolved.client.fetchTripReport(
      resolved.credentials,
      from: from,
      to: to,
      httpClient: httpClient,
    );
  }

  Future<({GpsProviderClient client, ProviderCredentials credentials})>
  _resolveAccount(Vehicle vehicle) async {
    final saved = await storage.loadVehicles();
    final sameProvider = saved
        .where((s) => s.providerKey == vehicle.providerKey)
        .toList();
    if (sameProvider.isEmpty) {
      throw ProviderException(
        'No saved ${vehicle.providerKey} account to fetch history from.',
      );
    }
    SavedVehicle? account;
    for (final candidate in sameProvider) {
      final matchesId = candidate.deviceId == vehicle.id;
      final matchesImei =
          vehicle.imei != null && candidate.deviceId == vehicle.imei;
      final matchesReg =
          candidate.regNo != null &&
          normalizeRegNo(candidate.regNo!) ==
              normalizeRegNo(vehicle.displayName);
      if (matchesId || matchesImei || matchesReg) {
        account = candidate;
        break;
      }
    }
    account ??= sameProvider.first;
    final secret = await storage.readSecret(account.id);
    if (secret == null || secret.isEmpty) {
      throw ProviderException('No credentials saved for this account.');
    }
    return (
      client: clientForSavedVehicle(account.providerKey, registry),
      credentials: ProviderCredentials(
        deviceId: account.deviceId,
        secret: secret,
        regNo: account.regNo,
        displayName: account.displayName,
      ),
    );
  }

  void dispose() {
    stopPolling();
    vehicles.dispose();
    isRefreshing.dispose();
    lastError.dispose();
  }
}
