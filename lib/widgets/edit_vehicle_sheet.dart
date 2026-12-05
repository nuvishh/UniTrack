import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../l10n/app_localizations.dart';
import '../models/saved_vehicle.dart';
import '../models/vehicle.dart';
import '../models/vehicle_category.dart';
import '../providers/saved_vehicles_provider.dart';
import '../providers/storage_provider.dart';
import '../providers/tracker_provider.dart';
import '../utils/parsing.dart';

/// Finds the saved account a live [vehicle] belongs to: same provider,
/// and the saved device id equals the vehicle id or IMEI, or the saved
/// reg no equals the vehicle name/plate (normalised) — the tracker's
/// own matching rule (see TrackerService.fetchHistoryFor), without its
/// first-account fallback.
SavedVehicle? findSavedVehicleForLive(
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

/// Opens the edit sheet for [vehicle] and, on save, persists the
/// change — the id (and therefore the stored secret) is untouched —
/// then refreshes the fleet so the new values show immediately.
/// Returns the updated vehicle, or null when the user cancelled.
Future<SavedVehicle?> editVehicle(
  BuildContext context,
  WidgetRef ref,
  SavedVehicle vehicle,
) async {
  final updated = await showModalBottomSheet<SavedVehicle>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (context) => EditVehicleSheet(vehicle: vehicle),
  );
  if (updated == null || !context.mounted) return null;
  await ref.read(secureStorageServiceProvider).updateVehicle(updated);
  ref.invalidate(savedVehiclesProvider);
  // Re-stamp first so the new category shows at once even when the
  // account is not due for a poll yet, then refresh as usual.
  await ref.read(trackerProvider.notifier).restampCategories();
  await ref.read(trackerProvider.notifier).refreshAll();
  if (!context.mounted) return updated;
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(content: Text(AppLocalizations.of(context).vehicleUpdated)),
  );
  return updated;
}

/// Bottom sheet to edit a saved vehicle: reg no, display name and
/// category. Provider and device id are shown but never editable —
/// they are what the tracker polls on. Returns the updated
/// [SavedVehicle] (same id) on save, or null on cancel.
class EditVehicleSheet extends StatefulWidget {
  const EditVehicleSheet({super.key, required this.vehicle});

  final SavedVehicle vehicle;

  @override
  State<EditVehicleSheet> createState() => _EditVehicleSheetState();
}

class _EditVehicleSheetState extends State<EditVehicleSheet> {
  late final TextEditingController _regNoController;
  late final TextEditingController _displayNameController;
  late VehicleCategory _category;

  @override
  void initState() {
    super.initState();
    _regNoController = TextEditingController(
      text: widget.vehicle.regNo ?? '',
    );
    _displayNameController = TextEditingController(
      text: widget.vehicle.displayName ?? '',
    );
    _category = widget.vehicle.category;
  }

  @override
  void dispose() {
    _regNoController.dispose();
    _displayNameController.dispose();
    super.dispose();
  }

  void _save() {
    final regNo = _regNoController.text.trim();
    final displayName = _displayNameController.text.trim();
    Navigator.of(context).pop(
      SavedVehicle(
        id: widget.vehicle.id,
        providerKey: widget.vehicle.providerKey,
        deviceId: widget.vehicle.deviceId,
        regNo: regNo.isEmpty ? null : regNo,
        displayName: displayName.isEmpty ? null : displayName,
        category: _category,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Padding(
      padding: EdgeInsets.only(
        bottom: MediaQuery.of(context).viewInsets.bottom,
      ),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              l10n.editVehicle,
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 4),
            Text(
              widget.vehicle.deviceId,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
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
            Text(
              l10n.vehicleType,
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 4),
            Text(
              l10n.vehicleTypeHint,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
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
            const SizedBox(height: 24),
            SizedBox(
              width: double.infinity,
              child: FilledButton(
                onPressed: _save,
                child: Text(l10n.saveChanges),
              ),
            ),
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              child: TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: Text(l10n.cancel),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
