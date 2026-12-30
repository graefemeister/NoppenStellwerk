import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noppenstellwerk/hardware/hardware_backend.dart';
import 'package:noppenstellwerk/main.dart';
import 'package:noppenstellwerk/models/track_layout.dart';
import 'package:noppenstellwerk/models/track_tile.dart';
import 'package:noppenstellwerk/screens/editor_screen.dart';
import 'package:noppenstellwerk/screens/stellwerk_screen.dart';
import 'package:noppenstellwerk/services/interlocking_controller.dart';
import 'package:noppenstellwerk/services/pathfinding_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('App starts cleanly and opens EditorScreen from empty state',
      (WidgetTester tester) async {
    await tester.pumpWidget(const NoppenstellwerkApp());
    await tester.pumpAndSettle();

    expect(find.text('Noch kein Gleisplan vorhanden'), findsOneWidget);

    await tester.tap(find.text('Gleisplan bearbeiten'));
    await tester.pumpAndSettle();

    expect(find.byType(EditorScreen), findsOneWidget);
    expect(find.text('Gleisbau-Editor'), findsOneWidget);
  });

  testWidgets(
      'Editor canvas is visible on screen and allows tapping & dragging to draw',
      (WidgetTester tester) async {
    TrackLayout? savedLayout;

    await tester.pumpWidget(
      MaterialApp(
        home: EditorScreen(
          layout: TrackLayout(),
          onSaveAndExit: (layout) => savedLayout = layout,
        ),
      ),
    );
    await tester.pumpAndSettle();

    final iv = tester.widget<InteractiveViewer>(find.byType(InteractiveViewer));
    final translation = iv.transformationController!.value.getTranslation();
    expect(translation.x, 0.0);
    expect(translation.y, 0.0);

    final ivRect = tester.getRect(find.byType(InteractiveViewer));
    await tester.tapAt(Offset(ivRect.left + 120, ivRect.top + 120));
    await tester.pumpAndSettle();

    await tester.dragFrom(
      Offset(ivRect.left + 180, ivRect.top + 180),
      const Offset(120, 0),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Fertig'));
    await tester.pumpAndSettle();

    expect(savedLayout, isNotNull);
    final grid = savedLayout!.sectors.first.grid;
    expect(grid.length, greaterThanOrEqualTo(3));
  });

  testWidgets(
      'Editor allows creating a Gleisbelegtmelder section and placing 2 opposing signals on one tile',
      (WidgetTester tester) async {
    TrackLayout? savedLayout;
    final initialLayout = TrackLayout(
      sectors: [
        TrackSector(
          id: 's1',
          name: 'Sektor 1',
          grid: {
            '4,4': TrackTile(type: TileType.straight, rotation: 0),
          },
        ),
      ],
    );

    await tester.pumpWidget(
      MaterialApp(
        home: EditorScreen(
          layout: initialLayout,
          onSaveAndExit: (layout) => savedLayout = layout,
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 1. Switch to Gleisbelegtmelder / Abschnitte tool and create a section
    await tester.tap(find.byIcon(Icons.sensors));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Abschnitt'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Speichern'));
    await tester.pumpAndSettle();

    // Tap track tile (4,4) -> pixel (120, 120) to assign it to the new section
    final ivRect = tester.getRect(find.byType(InteractiveViewer));
    await tester.tapAt(Offset(ivRect.left + 120, ivRect.top + 120));
    await tester.pumpAndSettle();

    // 2. Switch to Signale tool and add 2 opposing signals on tile (4,4)
    await tester.tap(find.byIcon(Icons.traffic));
    await tester.pumpAndSettle();
    await tester.tapAt(Offset(ivRect.left + 120, ivRect.top + 120));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Signal hinzufügen'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Speichern'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Gegenläufiges Signal hinzufügen'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Speichern'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Schließen'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Fertig'));
    await tester.pumpAndSettle();

    expect(savedLayout, isNotNull);
    expect(savedLayout!.sections.length, 1);
    expect(
      savedLayout!.sections.first.tiles,
      contains(const SectorTileRef(0, '4,4')),
    );
    expect(savedLayout!.signalsAtTile(const SectorTileRef(0, '4,4')).length, 2);
  });

  testWidgets(
      'StellwerkScreen routes a Fahrstraße with confirmation and locks the switch',
      (WidgetTester tester) async {
    final backend = VirtualHardwareBackend();
    final ctrl = InterlockingController(
      layout: TrackLayout(
        sectors: [
          TrackSector(
            id: 's1',
            name: 'Testbahnhof',
            grid: {
              '2,4': TrackTile(type: TileType.straight, rotation: 0),
              '4,4': TrackTile(
                type: TileType.switchLeft,
                rotation: 0,
                label: 'W1',
              ),
              '6,4': TrackTile(type: TileType.straight, rotation: 0),
              '5,2': TrackTile(type: TileType.straight, rotation: 7),
            },
          ),
        ],
      ),
      hardwareBackend: backend,
    );
    addTearDown(() {
      ctrl.dispose();
      backend.dispose();
    });

    await tester.pumpWidget(
      MaterialApp(
        home: StellwerkScreen(
          controller: ctrl,
          onOpenEditor: () {},
          onSettingsRefresh: () {},
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Fahrstraße stellen'));
    await tester.pumpAndSettle();
    expect(find.text('Start wählen... (Abbrechen)'), findsOneWidget);

    final ivRect = tester.getRect(find.byType(InteractiveViewer));
    await tester.tapAt(Offset(ivRect.left + 60, ivRect.top + 120));
    await tester.pumpAndSettle();
    await tester.tapAt(Offset(ivRect.left + 150, ivRect.top + 60));
    await tester.pumpAndSettle();

    // Confirmation prompt appears before switching
    expect(find.text('Fahrstraße stellen?'), findsOneWidget);
    expect(ctrl.layout.tileAt(const SectorTileRef(0, '4,4'))!.switchState, 0);

    // Cancel keeps switch unchanged
    await tester.tap(find.text('Abbrechen'));
    await tester.pumpAndSettle();
    expect(ctrl.layout.tileAt(const SectorTileRef(0, '4,4'))!.switchState, 0);

    // Select again and confirm
    await tester.tap(find.text('Fahrstraße stellen'));
    await tester.pumpAndSettle();
    await tester.tapAt(Offset(ivRect.left + 60, ivRect.top + 120));
    await tester.pumpAndSettle();
    await tester.tapAt(Offset(ivRect.left + 150, ivRect.top + 60));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Stellen'));
    await tester.pumpAndSettle();

    expect(find.text('Fahrstraße auflösen'), findsOneWidget);
    expect(ctrl.layout.tileAt(const SectorTileRef(0, '4,4'))!.switchState, 1);

    // Tapping locked switch W1 must NOT flip it!
    await tester.tapAt(Offset(ivRect.left + 120, ivRect.top + 120));
    await tester.pumpAndSettle();
    expect(ctrl.layout.tileAt(const SectorTileRef(0, '4,4'))!.switchState, 1);
    expect(find.textContaining('Weiche ist verriegelt'), findsOneWidget);
  });

  testWidgets(
      'StellwerkScreen supports DKW parallel operation (2 concurrent routes) and reports 4 switches / 2 drives',
      (WidgetTester tester) async {
    final backend = VirtualHardwareBackend();
    final ctrl = InterlockingController(
      layout: TrackLayout(
        sectors: [
          TrackSector(
            id: 's1',
            name: 'DKW-Test',
            grid: {
              '2,4': TrackTile(type: TileType.straight, rotation: 0), // West
              '4,4': TrackTile(
                type: TileType.doubleSlip,
                rotation: 0,
                label: 'DKW1',
                actuatorPorts: ['P1', 'P2'],
              ),
              '6,4': TrackTile(type: TileType.straight, rotation: 0), // East
              '4,2': TrackTile(type: TileType.straight, rotation: 2), // North
              '4,6': TrackTile(type: TileType.straight, rotation: 2), // South
            },
          ),
        ],
      ),
      hardwareBackend: backend,
    );
    addTearDown(() {
      ctrl.dispose();
      backend.dispose();
    });

    await tester.pumpWidget(
      MaterialApp(
        home: StellwerkScreen(
          controller: ctrl,
          onOpenEditor: () {},
          onSettingsRefresh: () {},
        ),
      ),
    );
    await tester.pumpAndSettle();

    final ivRect = tester.getRect(find.byType(InteractiveViewer));
    final dkwTap = Offset(ivRect.left + 120, ivRect.top + 120);

    // Manual tapping cycles 0 -> 1 -> 2 -> 3 (Parallelbetrieb) -> 0
    for (final expected in [1, 2, 3, 0]) {
      await tester.tapAt(dkwTap);
      await tester.pumpAndSettle();
      expect(
        ctrl.layout.tileAt(const SectorTileRef(0, '4,4'))!.switchState,
        expected,
      );
    }

    // Route 1: West (2,4) -> South (4,6)
    await tester.tap(find.text('Fahrstraße stellen'));
    await tester.pumpAndSettle();
    await tester.tapAt(Offset(ivRect.left + 60, ivRect.top + 120));
    await tester.pumpAndSettle();
    await tester.tapAt(Offset(ivRect.left + 120, ivRect.top + 180));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Stellen'));
    await tester.pumpAndSettle();

    expect(ctrl.layout.tileAt(const SectorTileRef(0, '4,4'))!.switchState, 3);
    expect(find.textContaining('4 Weichen / 2 Antriebe'), findsOneWidget);
    expect(
      find.textContaining('Paar 1 / Zungen 1+2 [P1]: Abzweig (1)'),
      findsOneWidget,
    );

    // Route 2 (parallel on same DKW!): East (6,4) -> North (4,2)
    await tester.tap(find.text('Fahrstraße stellen'));
    await tester.pumpAndSettle();
    await tester.tapAt(Offset(ivRect.left + 180, ivRect.top + 120));
    await tester.pumpAndSettle();
    await tester.tapAt(Offset(ivRect.left + 120, ivRect.top + 60));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Stellen'));
    await tester.pumpAndSettle();

    expect(ctrl.activeRoutes.length, 2);
    expect(find.text('Alle auflösen (2)'), findsOneWidget);
  });

  testWidgets(
      'StellwerkScreen routes across sectors without cancelling on sector switch',
      (WidgetTester tester) async {
    final backend = VirtualHardwareBackend();
    final ctrl = InterlockingController(
      layout: TrackLayout(
        sectors: [
          TrackSector(
            id: 's1',
            name: 'Sektor 1',
            grid: {
              '2,4': TrackTile(type: TileType.straight, rotation: 0),
              '4,4': TrackTile(
                type: TileType.switchLeft,
                rotation: 0,
                label: 'W1',
              ),
              '6,4': TrackTile(type: TileType.straight, rotation: 0),
              '8,4': TrackTile(
                type: TileType.connection,
                rotation: 0,
                label: 'A1',
              ),
            },
          ),
          TrackSector(
            id: 's2',
            name: 'Sektor 2',
            grid: {
              '2,4': TrackTile(
                type: TileType.connection,
                rotation: 4,
                label: 'A1',
              ),
              '4,4': TrackTile(
                type: TileType.switchRight,
                rotation: 0,
                label: 'W2',
              ),
              '6,4': TrackTile(type: TileType.straight, rotation: 0),
              '5,6': TrackTile(type: TileType.straight, rotation: 1),
            },
          ),
        ],
      ),
      hardwareBackend: backend,
    );
    addTearDown(() {
      ctrl.dispose();
      backend.dispose();
    });

    await tester.pumpWidget(
      MaterialApp(
        home: StellwerkScreen(
          controller: ctrl,
          onOpenEditor: () {},
          onSettingsRefresh: () {},
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Fahrstraße stellen'));
    await tester.pumpAndSettle();

    final ivRect = tester.getRect(find.byType(InteractiveViewer));
    await tester.tapAt(Offset(ivRect.left + 60, ivRect.top + 120));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Sektor 2'));
    await tester.pumpAndSettle();
    expect(find.text('Ziel wählen... (Abbrechen)'), findsOneWidget);

    await tester.tapAt(Offset(ivRect.left + 150, ivRect.top + 180));
    await tester.pumpAndSettle();

    expect(find.text('Fahrstraße stellen?'), findsOneWidget);
    expect(find.textContaining('Übergänge: A1'), findsOneWidget);
    expect(ctrl.layout.tileAt(const SectorTileRef(1, '4,4'))!.switchState, 0);

    await tester.tap(find.text('Stellen'));
    await tester.pumpAndSettle();

    expect(find.text('Fahrstraße auflösen'), findsOneWidget);
    expect(ctrl.layout.tileAt(const SectorTileRef(0, '4,4'))!.switchState, 0);
    expect(ctrl.layout.tileAt(const SectorTileRef(1, '4,4'))!.switchState, 1);
  });

  testWidgets(
      'StellwerkScreen Belegung & Signale tabs support manual occupancy toggle, unknown warning, and Hp0/Hp1',
      (WidgetTester tester) async {
    final backend = VirtualHardwareBackend();
    final ctrl = InterlockingController(
      layout: TrackLayout(
        sectors: [
          TrackSector(
            id: 's1',
            name: 'Strecke',
            grid: {
              '2,4': TrackTile(type: TileType.straight, rotation: 0),
              '4,4': TrackTile(type: TileType.straight, rotation: 0),
              '6,4': TrackTile(type: TileType.straight, rotation: 0),
            },
          ),
        ],
        sections: [
          TrackSection(
            id: 'sec1',
            name: 'Block 1',
            tiles: {const SectorTileRef(0, '4,4')},
          ),
        ],
        signals: [
          TrackSignal(
            id: 'sig1',
            tileRef: const SectorTileRef(0, '2,4'),
            travelDir: 0,
            label: 'S1',
            sectionId: 'sec1',
          ),
        ],
      ),
      hardwareBackend: backend,
    );
    addTearDown(() {
      ctrl.dispose();
      backend.dispose();
    });

    await tester.pumpWidget(
      MaterialApp(
        home: StellwerkScreen(
          controller: ctrl,
          onOpenEditor: () {},
          onSettingsRefresh: () {},
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Switch to Belegung tab and set Block 1 to Unbekannt
    await tester.tap(find.text('Belegung (1)'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Unbek.'));
    await tester.pumpAndSettle();
    expect(find.text('UNBEKANNT'), findsOneWidget);

    // Start route across unknown Block 1 -> must show explicit warning!
    await tester.tap(find.text('Fahrstraße stellen'));
    await tester.pumpAndSettle();
    final ivRect = tester.getRect(find.byType(InteractiveViewer));
    await tester.tapAt(Offset(ivRect.left + 60, ivRect.top + 120));
    await tester.pumpAndSettle();
    await tester.tapAt(Offset(ivRect.left + 180, ivRect.top + 120));
    await tester.pumpAndSettle();

    expect(find.text('Trotz unbekannter Belegung stellen?'), findsOneWidget);
    await tester.tap(find.text('Trotzdem stellen'));
    await tester.pumpAndSettle();

    // Occupancy MUST stay UNBEKANNT (never faked as free!)
    expect(ctrl.sectionState('sec1'), OccupancyState.unknown);

    // Switch to Signale tab -> S1 must now show Hp1 (badge + active button)!
    await tester.tap(find.text('Signale (1)'));
    await tester.pumpAndSettle();
    expect(ctrl.signalAspect('sig1'), SignalAspect.hp1);

    // Manually drop signal to Hp0 via Signale tab button
    await tester.tap(find.text('Hp0').last);
    await tester.pumpAndSettle();
    expect(ctrl.signalAspect('sig1'), SignalAspect.hp0);

    // Manually tap signal head directly on track plan -> toggles Hp0 -> Hp1
    // Signal sig1 is at tile (2,4) = (60,120), travelDir 0 (East) -> head at (57, 135)
    await tester.tapAt(Offset(ivRect.left + 57, ivRect.top + 135));
    await tester.pumpAndSettle();
    expect(ctrl.signalAspect('sig1'), SignalAspect.hp1);

    // Mark Block 1 as Belegt -> Haltfall to Hp0, and manual Hp1 must be blocked!
    await tester.tap(find.text('Belegung (1)'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Belegt'));
    await tester.pumpAndSettle();
    expect(ctrl.signalAspect('sig1'), SignalAspect.hp0);

    await tester.tap(find.text('Signale (1)'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Hp1').last);
    await tester.pumpAndSettle();
    expect(ctrl.signalAspect('sig1'), SignalAspect.hp0);
    expect(find.textContaining('Signal gesperrt'), findsOneWidget);

    // Assign hardware port to signal S1 & sensor ID to Block 1 via panel config icons
    await tester.tap(find.byIcon(Icons.settings_input_component));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'HUB2:SIG1');
    await tester.tap(find.text('Speichern'));
    await tester.pumpAndSettle();
    expect(ctrl.layout.signals.first.actuatorPort, 'HUB2:SIG1');

    await tester.tap(find.text('Belegung (1)'));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.settings_input_component));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'HUB3:S1');
    await tester.tap(find.text('Speichern'));
    await tester.pumpAndSettle();
    expect(ctrl.layout.sections.first.sensorId, 'HUB3:S1');
  });
}
