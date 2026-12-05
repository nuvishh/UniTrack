import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:unitrack/models/saved_vehicle.dart';
import 'package:unitrack/models/vehicle_category.dart';
import 'package:unitrack/theme/app_theme.dart';
import 'package:unitrack/widgets/edit_vehicle_sheet.dart';

// All values below are FAKE examples — never real reg numbers, IMEIs,
// vehicle ids or keys.

const _vehicle = SavedVehicle(
  id: 'v1',
  providerKey: 'avlview',
  deviceId: '10001',
  regNo: 'KL13AJ5707',
  displayName: 'KL13AJ5707',
  category: VehicleCategory.other,
);

/// Pumps a harness with a button that opens the edit sheet, taps it,
/// and captures whatever the sheet pops with into [onDone].
Future<void> _openSheet(
  WidgetTester tester,
  void Function(SavedVehicle?) onDone,
) async {
  tester.view.physicalSize = const Size(430, 1400);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: AppTheme.light,
      home: Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: FilledButton(
              onPressed: () async {
                onDone(
                  await showModalBottomSheet<SavedVehicle>(
                    context: context,
                    isScrollControlled: true,
                    useSafeArea: true,
                    builder: (context) =>
                        const EditVehicleSheet(vehicle: _vehicle),
                  ),
                );
              },
              child: const Text('Open sheet'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('Open sheet'));
  await tester.pumpAndSettle();
}

ChoiceChip _chipFor(WidgetTester tester, String label) {
  final ancestor = find.ancestor(
    of: find.text(label),
    matching: find.byType(ChoiceChip),
  );
  return tester.widget<ChoiceChip>(ancestor);
}

void main() {
  testWidgets('sheet prefills reg no, name and current category', (
    tester,
  ) async {
    await _openSheet(tester, (_) {});

    expect(find.text('Edit vehicle'), findsOneWidget);
    // Both fields start with the saved values.
    final fields = find.byType(TextFormField);
    expect(tester.widget<TextFormField>(fields.at(0)).controller?.text,
        'KL13AJ5707');
    expect(tester.widget<TextFormField>(fields.at(1)).controller?.text,
        'KL13AJ5707');
    // 'Other' is the selected chip; 'Bus' is not.
    expect(_chipFor(tester, 'Other').selected, isTrue);
    expect(_chipFor(tester, 'Bus').selected, isFalse);
  });

  testWidgets('changing the category and saving returns the updated vehicle',
      (tester) async {
    SavedVehicle? result;
    await _openSheet(tester, (v) => result = v);

    await tester.tap(find.text('Bus'));
    await tester.pump();
    expect(_chipFor(tester, 'Bus').selected, isTrue);

    await tester.ensureVisible(find.text('Save changes'));
    await tester.tap(find.text('Save changes'));
    await tester.pumpAndSettle();

    expect(result, isNotNull);
    // Same vehicle, new category — the id (and therefore the stored
    // secret) never changes.
    expect(result!.id, 'v1');
    expect(result!.providerKey, 'avlview');
    expect(result!.deviceId, '10001');
    expect(result!.category, VehicleCategory.bus);
  });

  testWidgets('editing the display name is kept on save', (tester) async {
    SavedVehicle? result;
    await _openSheet(tester, (v) => result = v);

    await tester.enterText(
      find.byType(TextFormField).at(1),
      'School Bus 7',
    );
    await tester.ensureVisible(find.text('Save changes'));
    await tester.tap(find.text('Save changes'));
    await tester.pumpAndSettle();

    expect(result?.displayName, 'School Bus 7');
    expect(result?.regNo, 'KL13AJ5707');
  });

  testWidgets('cancel returns null', (tester) async {
    var called = false;
    SavedVehicle? result = _vehicle;
    await _openSheet(tester, (v) {
      called = true;
      result = v;
    });

    await tester.ensureVisible(find.text('Cancel'));
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();

    expect(called, isTrue);
    expect(result, isNull);
  });
}
