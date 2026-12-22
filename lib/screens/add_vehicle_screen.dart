import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../l10n/app_localizations.dart';
import '../models/provider_credentials.dart';
import '../models/provider_descriptor.dart';
import '../models/saved_vehicle.dart';
import '../models/vehicle.dart';
import '../models/vehicle_category.dart';
import '../providers/registry_provider.dart';
import '../providers/storage_provider.dart';
import '../services/fleet_import.dart';
import '../services/providers/gps_provider_client.dart';
import '../services/providers/provider_client_factory.dart';
import '../theme/app_theme.dart';
import '../widgets/app_widgets.dart';
import '../widgets/vehicle_status_chip.dart';

/// Adds a vehicle in three clear steps: 1) pick a provider, 2) enter
/// that provider's credentials, 3) test the connection, then save.
/// The secret is stored only in secure storage. Save unlocks only
/// after a successful test — that rule is unchanged.
///
/// Easy Fleet Import: for providers whose client lists the whole
/// fleet from the account credentials alone (see
/// [supportsFleetImportFor]), step 1 offers an import mode — no
/// device ID, only the account secret. The test then lists the fleet
/// as a checklist (already-saved vehicles shown disabled), and
/// "Import selected" saves each chosen vehicle with the same secret,
/// category Other. MercyDataTrack (2G/4G) and PauldeaTrack have no
/// fleet endpoint, so they stay one-by-one and never show the option.
///
/// The wizard step, the test state and the form are local, ephemeral
/// screen state — plain setState. Only the save goes through a
/// provider (the storage provider).
///
/// When embedded as the Add tab ([onSaved]/[onBack] set), saving or
/// backing out returns to the Fleet tab instead of popping a route —
/// there is no route to pop inside the tab shell.
class AddVehicleScreen extends ConsumerStatefulWidget {
  const AddVehicleScreen({super.key, this.onSaved, this.onBack});

  /// Called after a successful save, instead of popping the route.
  final VoidCallback? onSaved;

  /// Called when the user backs out of step 1, instead of popping
  /// the route.
  final VoidCallback? onBack;

  @override
  ConsumerState<AddVehicleScreen> createState() => _AddVehicleScreenState();
}

enum _TestState { idle, testing, success, error }

class _AddVehicleScreenState extends ConsumerState<AddVehicleScreen> {
  final _formKey = GlobalKey<FormState>();
  final _deviceIdController = TextEditingController();
  final _secretController = TextEditingController();
  final _regNoController = TextEditingController();
  final _displayNameController = TextEditingController();

  int _step = 0;

  /// Selected provider, by key. Resolved to a [ProviderDescriptor]
  /// via [_descriptor] — built-ins and registry-added providers alike.
  String _providerKey = 'aargee';
  bool _secretVisible = false;
  bool _testedOk = false;
  bool _saving = false;
  _TestState _testState = _TestState.idle;
  String? _testMessage;
  int _testCount = 0;

  /// Vehicle type for this vehicle. Defaults to [VehicleCategory.other]
  /// — the user picks it in the credentials step.
  VehicleCategory _category = VehicleCategory.other;

  /// Fleet-import mode (see the class doc). Only offered when the
  /// selected provider supports it ([_supportsFleetImport]).
  bool _importMode = false;

  /// Fleet returned by the test in import mode. [_alreadyAddedIds]
  /// holds the ids already saved under this provider — shown
  /// unchecked and disabled; [_selectedVehicleIds] starts with every
  /// other vehicle selected.
  List<Vehicle> _fleetVehicles = const [];
  Set<String> _selectedVehicleIds = {};
  Set<String> _alreadyAddedIds = {};

  bool _importing = false;

  @override
  void dispose() {
    _deviceIdController.dispose();
    _secretController.dispose();
    _regNoController.dispose();
    _displayNameController.dispose();
    super.dispose();
  }

  ProviderDescriptor get _descriptor {
    final descriptors = ref.read(providerDescriptorsProvider);
    return descriptors.firstWhere(
      (d) => d.key == _providerKey,
      orElse: () => descriptors.first,
    );
  }

  ProviderCredentials get _credentials => ProviderCredentials(
    deviceId: _deviceIdController.text.trim(),
    secret: _secretController.text.trim(),
    regNo: _regNoController.text.trim().isEmpty
        ? null
        : _regNoController.text.trim(),
    displayName: _displayNameController.text.trim().isEmpty
        ? null
        : _displayNameController.text.trim(),
  );

  /// True when the selected provider can list its whole fleet from
  /// the account credentials alone — the import option is offered
  /// only then.
  bool get _supportsFleetImport =>
      supportsFleetImportFor(_providerKey, ref.read(registryProvider).registry);

  void _resetTest() {
    setState(() {
      _testedOk = false;
      _testState = _TestState.idle;
      _testMessage = null;
      _testCount = 0;
      _fleetVehicles = const [];
      _selectedVehicleIds = {};
      _alreadyAddedIds = {};
    });
  }

  void _selectProvider(String key) {
    setState(() {
      _providerKey = key;
      // A provider without a fleet endpoint cannot stay in import
      // mode — fall back to adding one vehicle.
      if (_importMode && !_supportsFleetImport) _importMode = false;
      _testedOk = false;
      _testState = _TestState.idle;
      _testMessage = null;
      _testCount = 0;
      _fleetVehicles = const [];
      _selectedVehicleIds = {};
      _alreadyAddedIds = {};
    });
  }

  /// Switches between adding one vehicle and importing the fleet.
  /// Entering import mode clears the device id — the fleet call needs
  /// an empty one, and a leftover id from single mode would narrow
  /// the test to that one vehicle.
  void _setImportMode(bool value) {
    if (value == _importMode) return;
    if (value) _deviceIdController.clear();
    _resetTest();
    setState(() => _importMode = value);
  }

  void _goToStep(int step) => setState(() => _step = step);

  void _continueFromDetails() {
    final form = _formKey.currentState;
    if (form != null && !form.validate()) return;
    _goToStep(2);
  }

  Future<void> _testConnection() async {
    final l10n = AppLocalizations.of(context);
    setState(() {
      _testState = _TestState.testing;
      _testedOk = false;
      _testMessage = null;
    });
    try {
      final client = clientForSavedVehicle(
        _providerKey,
        ref.read(registryProvider).registry,
      );
      // Import mode fetches the fleet: an empty device id is what
      // makes the fleet-capable clients return every vehicle.
      final credentials = _importMode
          ? ProviderCredentials(
              deviceId: '',
              secret: _secretController.text.trim(),
            )
          : _credentials;
      final vehicles = await client.fetchLiveVehicles(credentials);
      if (!mounted) return;
      if (vehicles.isEmpty) {
        setState(() {
          _testState = _TestState.error;
          _testMessage = _importMode
              ? l10n.noVehiclesToImport
              : l10n.noVehiclesError;
        });
        return;
      }
      if (_importMode) {
        // Mark the vehicles already saved under this provider
        // (unchecked, disabled) and select the rest by default.
        final saved = await ref
            .read(secureStorageServiceProvider)
            .loadVehicles();
        if (!mounted) return;
        final alreadyAdded = <String>{};
        final selected = <String>{};
        for (final vehicle in vehicles) {
          if (isVehicleAlreadySaved(vehicle, saved, _providerKey)) {
            alreadyAdded.add(vehicle.id);
          } else {
            selected.add(vehicle.id);
          }
        }
        setState(() {
          _testState = _TestState.success;
          _testCount = vehicles.length;
          _testedOk = true;
          _fleetVehicles = vehicles;
          _alreadyAddedIds = alreadyAdded;
          _selectedVehicleIds = selected;
        });
        return;
      }
      setState(() {
        _testState = _TestState.success;
        _testCount = vehicles.length;
        _testedOk = true;
      });
    } on ProviderException catch (e) {
      if (!mounted) return;
      setState(() {
        _testState = _TestState.error;
        _testMessage = e.message;
      });
    } on UnsupportedError catch (e) {
      if (!mounted) return;
      setState(() {
        _testState = _TestState.error;
        _testMessage = e.message ?? l10n.notSupportedYet;
      });
    } on TimeoutException {
      // The provider clients give up after 20s (30s for Aargee); on a
      // slow mobile connection that can fire even when the key is
      // right. This used to be uncaught, leaving the screen stuck on
      // the spinner forever with no error and no retry.
      if (!mounted) return;
      setState(() {
        _testState = _TestState.error;
        _testMessage = l10n.timeoutError;
      });
    } on IOException {
      // Covers SocketException and ClientException (no route to host,
      // DNS failure, connection refused, ...).
      if (!mounted) return;
      setState(() {
        _testState = _TestState.error;
        _testMessage = l10n.unreachableError(_descriptor.displayName);
      });
    } on FormatException {
      if (!mounted) return;
      setState(() {
        _testState = _TestState.error;
        _testMessage = l10n.unexpectedResponseError;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _testState = _TestState.error;
        _testMessage = l10n.connectionFailedDetail('$e');
      });
    }
  }

  Future<void> _save() async {
    if (!_testedOk) return;
    setState(() => _saving = true);
    try {
      final vehicle = SavedVehicle(
        id: DateTime.now().millisecondsSinceEpoch.toString(),
        providerKey: _providerKey,
        deviceId: _deviceIdController.text.trim(),
        regNo: _regNoController.text.trim().isEmpty
            ? null
            : _regNoController.text.trim(),
        displayName: _displayNameController.text.trim().isEmpty
            ? null
            : _displayNameController.text.trim(),
        category: _category,
      );
      await ref
          .read(secureStorageServiceProvider)
          .saveVehicle(vehicle, _secretController.text.trim());
      if (!mounted) return;
      final onSaved = widget.onSaved;
      if (onSaved != null) {
        // Embedded as a tab: reset the wizard for the next vehicle
        // and hand navigation back to the caller (Fleet tab).
        _resetWizard();
        onSaved();
      } else {
        Navigator.of(context).pop();
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  /// Saves every selected fleet vehicle with the same account
  /// secret, then shows the summary ("5 imported, 2 already added")
  /// and returns to the Fleet tab. The summary dialog is shown first
  /// so the user sees the result before navigating away.
  Future<void> _importSelected() async {
    if (!_testedOk || _selectedVehicleIds.isEmpty || _importing) return;
    setState(() => _importing = true);
    var imported = 0;
    try {
      final secret = _secretController.text.trim();
      final service = ref.read(secureStorageServiceProvider);
      final base = DateTime.now().millisecondsSinceEpoch;
      var index = 0;
      for (final vehicle in _fleetVehicles) {
        if (!_selectedVehicleIds.contains(vehicle.id)) continue;
        await service.saveVehicle(
          savedVehicleForImport(
            providerKey: _providerKey,
            vehicle: vehicle,
            uniqueId: 'import_${base}_$index',
          ),
          secret,
        );
        index++;
        imported++;
      }
    } finally {
      if (mounted) setState(() => _importing = false);
    }
    if (!mounted) return;
    final l10n = AppLocalizations.of(context);
    final done = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(l10n.importDoneTitle),
        content: Text(l10n.importSummary(imported, _alreadyAddedIds.length)),
        actions: [
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(l10n.done),
          ),
        ],
      ),
    );
    if (done != true || !mounted) return;
    final onSaved = widget.onSaved;
    if (onSaved != null) {
      // Embedded as a tab: reset the wizard for the next vehicle
      // and hand navigation back to the caller (Fleet tab).
      _resetWizard();
      onSaved();
    } else {
      Navigator.of(context).pop();
    }
  }

  /// Clears the wizard back to a fresh step 1.
  void _resetWizard() {
    _deviceIdController.clear();
    _secretController.clear();
    _regNoController.clear();
    _displayNameController.clear();
    _resetTest();
    setState(() {
      _step = 0;
      _category = VehicleCategory.other;
      _importMode = false;
    });
  }

  String _authDescription(AppLocalizations l10n, String authKind) {
    switch (authKind) {
      case 'apiKey':
        return l10n.authApiKey;
      case 'userIdAndKey':
        return l10n.authUserIdAndKey;
      case 'usernamePassword':
        return l10n.authUsernamePassword;
      default:
        return l10n.authDefault;
    }
  }

  void _handleBack() {
    if (_step > 0) {
      _goToStep(_step - 1);
      return;
    }
    final onBack = widget.onBack;
    if (onBack != null) {
      onBack();
    } else {
      Navigator.of(context).pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return PopScope(
      // Embedded as a tab there is no route to pop from step 1 —
      // the back button goes to Fleet instead (see [_handleBack]).
      canPop: _step == 0 && widget.onBack == null,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _step > 0) _goToStep(_step - 1);
      },
      child: Scaffold(
        appBar: AppBar(
          leading: IconButton(
            icon: const Icon(Icons.arrow_back),
            tooltip: _step == 0 ? l10n.back : l10n.previousStep,
            onPressed: _handleBack,
          ),
          title: Text(l10n.addVehicleTitle),
        ),
        body: Form(
          key: _formKey,
          child: Column(
            children: [
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                  children: [
                    StepIndicator(
                      currentStep: _step,
                      labels: [
                        l10n.stepProvider,
                        l10n.stepDetails,
                        l10n.testAndSave,
                      ],
                    ),
                    const SizedBox(height: 20),
                    if (_step == 0) _buildProviderStep(),
                    if (_step == 1) _buildDetailsStep(),
                    if (_step == 2) _buildTestStep(),
                  ],
                ),
              ),
              _buildBottomBar(),
            ],
          ),
        ),
      ),
    );
  }

  /// Sticky action bar: the wizard's primary actions stay thumb-reachable
  /// at the bottom instead of scrolling away with the form.
  Widget _buildBottomBar() {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context);
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
      decoration: BoxDecoration(
        color: theme.colorScheme.surface,
        border: Border(
          top: BorderSide(color: theme.colorScheme.outlineVariant),
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.06),
            blurRadius: 12,
            offset: const Offset(0, -4),
          ),
        ],
      ),
      child: SafeArea(
        top: false,
        child: switch (_step) {
          // Step 0: one full-width Continue with a trailing arrow.
          0 => SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              onPressed: () => _goToStep(1),
              icon: const Icon(Icons.arrow_forward),
              iconAlignment: IconAlignment.end,
              label: Text(l10n.continueLabel),
            ),
          ),
          // Step 1: the primary action is full-width like every
          // other step — the old 1:2 Back/Continue split squeezed
          // Continue next to Back and looked off. Back sits above
          // it as a full-width outlined button (the AppBar back
          // arrow does the same job).
          1 => Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                width: double.infinity,
                child: OutlinedButton(
                  onPressed: () => _goToStep(0),
                  child: Text(l10n.back),
                ),
              ),
              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: _continueFromDetails,
                  icon: const Icon(Icons.arrow_forward),
                  iconAlignment: IconAlignment.end,
                  label: Text(l10n.continueLabel),
                ),
              ),
            ],
          ),
          _ => Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: _testState == _TestState.testing
                      ? null
                      : _testConnection,
                  icon: const Icon(Icons.wifi_tethering_outlined),
                  label: Text(
                    _testState == _TestState.testing
                        ? l10n.testing
                        : _testState == _TestState.error
                        ? l10n.testAgain
                        : l10n.testConnection,
                  ),
                ),
              ),
              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: _importMode
                      ? (_testedOk &&
                                _selectedVehicleIds.isNotEmpty &&
                                !_importing
                            ? _importSelected
                            : null)
                      : (_testedOk && !_saving ? _save : null),
                  icon: Icon(
                    _importMode
                        ? Icons.file_download_outlined
                        : Icons.save_outlined,
                  ),
                  label: Text(
                    _importMode
                        ? (_importing
                              ? l10n.importing
                              : (_testedOk && _selectedVehicleIds.isNotEmpty
                                    ? l10n.importSelectedCount(
                                        _selectedVehicleIds.length,
                                      )
                                    : l10n.importSelected))
                        : (_saving ? l10n.saving : l10n.saveVehicle),
                  ),
                ),
              ),
              if (!_testedOk)
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Text(
                    _importMode ? l10n.importTestFirstNote : l10n.testFirstNote,
                    textAlign: TextAlign.center,
                  ),
                ),
            ],
          ),
        },
      ),
    );
  }

  Widget _buildProviderStep() {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context);
    final descriptors = ref.watch(providerDescriptorsProvider);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(l10n.step1Title, style: theme.textTheme.titleLarge),
        const SizedBox(height: 6),
        Text(
          l10n.step1Hint2,
          style: theme.textTheme.bodyMedium?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 16),
        ...descriptors.map((descriptor) {
          final selected = descriptor.key == _providerKey;
          final color = AppColors.providerColor(descriptor.key);
          return Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Card(
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(AppTheme.cardRadius),
                side: BorderSide(
                  color: selected ? color : Colors.transparent,
                  width: 2.5,
                ),
              ),
              child: InkWell(
                onTap: () => _selectProvider(descriptor.key),
                borderRadius: BorderRadius.circular(AppTheme.cardRadius),
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Row(
                    children: [
                      Container(
                        width: 52,
                        height: 52,
                        decoration: BoxDecoration(
                          color: color.withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: Icon(
                          Icons.satellite_alt_outlined,
                          color: color,
                          size: 28,
                        ),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            // Wrap, not Row: long names (APM KingsTrack,
                            // HashTrace Tracker) keep their full width and
                            // the badges flow to the next line instead of
                            // squeezing the name into a mid-word break or
                            // an ellipsis.
                            Wrap(
                              spacing: 6,
                              runSpacing: 4,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                Text(
                                  descriptor.displayName,
                                  style: theme.textTheme.titleMedium,
                                ),
                                // Registry-added providers carry a
                                // "Remote" badge so they stand apart
                                // from the built-ins.
                                if (descriptor.isRemote)
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                      vertical: 3,
                                    ),
                                    decoration: BoxDecoration(
                                      color:
                                          theme.colorScheme.secondaryContainer,
                                      borderRadius: BorderRadius.circular(999),
                                    ),
                                    child: Text(
                                      l10n.remoteBadge,
                                      style: TextStyle(
                                        color: theme
                                            .colorScheme
                                            .onSecondaryContainer,
                                        fontWeight: FontWeight.w800,
                                        fontSize: 11,
                                      ),
                                    ),
                                  ),
                                ProviderStatusPill(descriptor: descriptor),
                              ],
                            ),
                            const SizedBox(height: 4),
                            Text(
                              _authDescription(l10n, descriptor.authKind),
                              style: theme.textTheme.bodySmall,
                            ),
                            if (descriptor.supportsHistory)
                              Text(
                                l10n.livePlusHistory,
                                style: theme.textTheme.bodySmall,
                              )
                            else if (descriptor.supportsTripReport)
                              Text(
                                l10n.livePlusTripReport,
                                style: theme.textTheme.bodySmall,
                              )
                            else
                              Text(
                                l10n.liveOnly,
                                style: theme.textTheme.bodySmall,
                              ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      Icon(
                        selected
                            ? Icons.radio_button_checked
                            : Icons.radio_button_unchecked,
                        color: selected
                            ? color
                            : theme.colorScheme.onSurfaceVariant,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
        }),
        // Fleet import is offered only when the selected provider can
        // list its whole fleet from the account credentials alone.
        if (_supportsFleetImport) ...[
          const SizedBox(height: 8),
          Text(l10n.addModeLabel, style: theme.textTheme.titleMedium),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              ChoiceChip(
                label: Text(
                  l10n.addModeSingle,
                  style: TextStyle(color: theme.colorScheme.onSurface),
                ),
                selected: !_importMode,
                onSelected: (_) => _setImportMode(false),
              ),
              ChoiceChip(
                label: Text(
                  l10n.addModeImport,
                  style: TextStyle(color: theme.colorScheme.onSurface),
                ),
                selected: _importMode,
                onSelected: (_) => _setImportMode(true),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            l10n.addModeHint,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildDetailsStep() {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context);
    final descriptor = _descriptor;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          l10n.enterCredentialsTitle(descriptor.displayName),
          style: theme.textTheme.titleLarge,
        ),
        const SizedBox(height: 6),
        Text(
          _importMode ? l10n.importStep2Subtitle : l10n.step2Subtitle,
          style: theme.textTheme.bodyMedium?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 16),
        if (!descriptor.verified)
          Card(
            color: AppColors.idle.withValues(alpha: 0.12),
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(
                    Icons.construction_outlined,
                    color: AppColors.idle,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      l10n.notVerifiedWarning(descriptor.displayName),
                      style: theme.textTheme.bodyMedium,
                    ),
                  ),
                ],
              ),
            ),
          )
        else
          Text(descriptor.rateLimitNote, style: theme.textTheme.bodySmall),
        const SizedBox(height: 16),
        // Import mode needs no device id — the fleet call uses an
        // empty one. The secret is the only field.
        if (!_importMode) ...[
          TextFormField(
            controller: _deviceIdController,
            decoration: InputDecoration(
              labelText: descriptor.deviceIdLabel,
              hintText: descriptor.deviceIdHint,
              helperText: l10n.deviceIdHelper,
            ),
            validator: (value) =>
                value == null || value.trim().isEmpty ? l10n.required : null,
            onChanged: (_) {
              if (_testedOk) _resetTest();
            },
          ),
          const SizedBox(height: 16),
        ],
        TextFormField(
          controller: _secretController,
          obscureText: !_secretVisible,
          decoration: InputDecoration(
            labelText: descriptor.secretLabel,
            hintText: descriptor.secretHint,
            helperText: l10n.secretHelper,
            suffixIcon: IconButton(
              icon: Icon(
                _secretVisible
                    ? Icons.visibility_off_outlined
                    : Icons.visibility_outlined,
              ),
              tooltip: _secretVisible ? l10n.hide : l10n.show,
              onPressed: () => setState(() => _secretVisible = !_secretVisible),
            ),
          ),
          validator: (value) =>
              value == null || value.trim().isEmpty ? l10n.required : null,
          onChanged: (_) {
            if (_testedOk) _resetTest();
          },
        ),
        // Reg no, display name and vehicle type are per-vehicle —
        // import saves every vehicle as Other with the provider's
        // own name/plate, so they are not asked here.
        if (!_importMode) ...[
          const SizedBox(height: 16),
          TextFormField(
            controller: _regNoController,
            textCapitalization: TextCapitalization.characters,
            decoration: InputDecoration(
              labelText: l10n.regNoLabel,
              hintText: l10n.regNoHint,
            ),
          ),
          const SizedBox(height: 16),
          TextFormField(
            controller: _displayNameController,
            decoration: InputDecoration(
              labelText: l10n.displayNameOptionalLabel,
              hintText: l10n.displayNameOptionalHint,
            ),
          ),
          const SizedBox(height: 24),
          Text(l10n.vehicleType, style: theme.textTheme.titleMedium),
          const SizedBox(height: 4),
          Text(
            l10n.vehicleTypeHint,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: VehicleCategory.values.map((category) {
              final selected = category == _category;
              return ChoiceChip(
                label: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(category.icon, size: 18),
                    const SizedBox(width: 6),
                    Text(l10n.categoryLabel(category)),
                  ],
                ),
                selected: selected,
                onSelected: (_) => setState(() => _category = category),
              );
            }).toList(),
          ),
        ],
      ],
    );
  }

  Widget _buildTestStep() {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context);
    final descriptor = _descriptor;
    final deviceId = _deviceIdController.text.trim();
    final regNo = _regNoController.text.trim();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          _importMode ? l10n.importTestStepTitle : l10n.testStepTitle,
          style: theme.textTheme.titleLarge,
        ),
        const SizedBox(height: 6),
        Text(
          _importMode
              ? l10n.importTestStepHint
              : l10n.testStepHint(descriptor.displayName),
          style: theme.textTheme.bodyMedium?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 16),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              children: [
                Row(
                  children: [
                    ProviderBadge(providerKey: descriptor.key),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        descriptor.displayName,
                        style: theme.textTheme.titleMedium,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                // No device id in import mode — the fleet call has none.
                if (deviceId.isNotEmpty) ...[
                  Row(
                    children: [
                      const Icon(Icons.tag_outlined, size: 18),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          deviceId,
                          style: theme.textTheme.bodyMedium,
                        ),
                      ),
                    ],
                  ),
                ],
                if (regNo.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      const Icon(Icons.directions_car_outlined, size: 18),
                      const SizedBox(width: 8),
                      Text(regNo, style: theme.textTheme.bodyMedium),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),
        if (_testState == _TestState.idle)
          Card(
            color: theme.colorScheme.primary.withValues(alpha: 0.08),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    Icons.wifi_tethering_outlined,
                    color: theme.colorScheme.primary,
                    size: 26,
                  ),
                  const SizedBox(width: 12),
                  Expanded(child: Text(l10n.testIdleHint)),
                ],
              ),
            ),
          ),
        if (_testState == _TestState.testing)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                children: [
                  const SizedBox(
                    width: 24,
                    height: 24,
                    child: CircularProgressIndicator(strokeWidth: 3),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Text(
                      l10n.contactingProvider,
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        if (_testState == _TestState.success && _importMode)
          _buildFleetChecklist(),
        if (_testState == _TestState.success && !_importMode)
          Card(
            color: AppColors.live.withValues(alpha: 0.12),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    width: 44,
                    height: 44,
                    decoration: const BoxDecoration(
                      color: AppColors.live,
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(
                      Icons.check,
                      color: Colors.white,
                      size: 26,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          l10n.connectedTitle,
                          style: theme.textTheme.titleMedium?.copyWith(
                            color: AppColors.live,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          l10n.vehiclesFound(
                            _testCount,
                            descriptor.displayName,
                          ),
                          style: theme.textTheme.bodyMedium,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        if (_testState == _TestState.error)
          Card(
            color: AppColors.error.withValues(alpha: 0.1),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Icon(
                        Icons.error_outline,
                        color: AppColors.error,
                        size: 26,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              l10n.connectionFailed,
                              style: theme.textTheme.titleMedium?.copyWith(
                                color: AppColors.error,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              _testMessage ?? l10n.unknownError,
                              style: theme.textTheme.bodyMedium,
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Text(l10n.whatToCheck, style: theme.textTheme.titleSmall),
                  const SizedBox(height: 4),
                  Text(l10n.checkApiKey),
                  Text(l10n.checkDeviceId),
                  Text(l10n.checkRegistered),
                ],
              ),
            ),
          ),
        const SizedBox(height: 16),
        Text(l10n.credentialsPrivacy, textAlign: TextAlign.center),
      ],
    );
  }

  /// Fleet checklist shown after a successful test in import mode:
  /// one row per vehicle (reg no / name + live status), already-saved
  /// vehicles unchecked and disabled, everything else selected.
  Widget _buildFleetChecklist() {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context);
    final selectable = _fleetVehicles
        .where((v) => !_alreadyAddedIds.contains(v.id))
        .toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          l10n.importSelectHint,
          style: theme.textTheme.bodyMedium?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          l10n.vehiclesFound(_fleetVehicles.length, _descriptor.displayName),
          style: theme.textTheme.bodySmall,
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            TextButton(
              onPressed: selectable.isEmpty
                  ? null
                  : () => setState(
                      () => _selectedVehicleIds = selectable
                          .map((v) => v.id)
                          .toSet(),
                    ),
              child: Text(l10n.selectAll),
            ),
            TextButton(
              onPressed: _selectedVehicleIds.isEmpty
                  ? null
                  : () => setState(() => _selectedVehicleIds = {}),
              child: Text(l10n.selectNone),
            ),
          ],
        ),
        ..._fleetVehicles.map((vehicle) {
          final alreadyAdded = _alreadyAddedIds.contains(vehicle.id);
          final selected = _selectedVehicleIds.contains(vehicle.id);
          return Card(
            child: CheckboxListTile(
              value: selected,
              onChanged: alreadyAdded
                  ? null
                  : (value) => setState(() {
                      if (value == true) {
                        _selectedVehicleIds.add(vehicle.id);
                      } else {
                        _selectedVehicleIds.remove(vehicle.id);
                      }
                    }),
              title: Text(
                vehicle.displayName,
                style: theme.textTheme.titleMedium,
              ),
              subtitle: Text(
                alreadyAdded
                    ? l10n.alreadyAdded
                    : l10n.statusLabel(vehicle.status),
              ),
              secondary: VehicleStatusChip(status: vehicle.status),
              controlAffinity: ListTileControlAffinity.leading,
            ),
          );
        }),
        if (_alreadyAddedIds.length == _fleetVehicles.length)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              l10n.backupNothingNew(_fleetVehicles.length),
              style: theme.textTheme.bodyMedium,
            ),
          ),
      ],
    );
  }
}
