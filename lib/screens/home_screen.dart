import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../l10n/app_localizations.dart';
import '../providers/navigation_provider.dart';
import '../providers/update_provider.dart';
import '../widgets/update_dialog.dart';
import 'add_vehicle_screen.dart';
import 'fleet_list_screen.dart';
import 'map_screen.dart';
import 'settings_screen.dart';

/// Home shell: bottom navigation between Fleet, Map, Add and
/// Settings (Material 3, as in the UI prototype).
///
/// The tab index lives in [homeNavProvider] (not local state) so
/// other screens can switch tabs — a fleet card's "Map" action opens
/// the Map tab centred on that vehicle. The Add tab embeds the
/// wizard (saving there returns to Fleet instead of popping a
/// route); it is the only entry point to the wizard — the Fleet
/// tab's "+ Add vehicle" button was removed in v1.3.1.
class HomeScreen extends ConsumerWidget {
  const HomeScreen({super.key});

  List<Widget> _tabs(WidgetRef ref) {
    void goToFleet() => ref.read(homeNavProvider.notifier).goToTab(0);
    return [
      const FleetListScreen(),
      const MapScreen(),
      AddVehicleScreen(onSaved: goToFleet, onBack: goToFleet),
      const SettingsScreen(),
    ];
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tab = ref.watch(homeNavProvider.select((s) => s.tab));
    final tabs = _tabs(ref);
    final l10n = AppLocalizations.of(context);
    // Automatic update check (Android only, at most once a day —
    // see update_provider.dart): when a newer GitHub release is
    // found, offer it once. Up-to-date and failed checks stay silent.
    ref.listen(updateCheckProvider, (previous, next) {
      final update = switch (next) {
        AsyncData(:final value) => value,
        _ => null,
      };
      if (update == null) return;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (context.mounted) {
          unawaited(showUpdateAvailableDialog(context, update));
        }
      });
    });
    return Scaffold(
      body: IndexedStack(index: tab, children: tabs),
      bottomNavigationBar: NavigationBar(
        height: 80,
        selectedIndex: tab,
        onDestinationSelected: (index) =>
            ref.read(homeNavProvider.notifier).goToTab(index),
        destinations: [
          NavigationDestination(
            icon: const Icon(Icons.directions_bus_outlined),
            selectedIcon: const Icon(Icons.directions_bus),
            label: l10n.navFleet,
          ),
          NavigationDestination(
            icon: const Icon(Icons.map_outlined),
            selectedIcon: const Icon(Icons.map),
            label: l10n.navMap,
          ),
          NavigationDestination(
            icon: const Icon(Icons.add_circle_outline),
            selectedIcon: const Icon(Icons.add_circle),
            label: l10n.navAdd,
          ),
          NavigationDestination(
            icon: const Icon(Icons.settings_outlined),
            selectedIcon: const Icon(Icons.settings),
            label: l10n.navSettings,
          ),
        ],
      ),
    );
  }
}
