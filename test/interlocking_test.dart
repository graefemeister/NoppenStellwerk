import 'package:flutter_test/flutter_test.dart';
import 'package:noppenstellwerk/hardware/hardware_backend.dart';
import 'package:noppenstellwerk/models/track_layout.dart';
import 'package:noppenstellwerk/models/track_tile.dart';
import 'package:noppenstellwerk/services/interlocking_controller.dart';
import 'package:noppenstellwerk/services/pathfinding_service.dart';

void main() {
  group('TrackLayout Serialization & Migration', () {
    test('migrates legacy v1 pages JSON and roundtrips v2 with sections & opposing signals', () {
      final legacyV1 = {
        'pages': [
          {
            'name': 'Bahnhof',
            'grid': {
              '0,0': TrackTile(type: TileType.straight, rotation: 0).toJson(),
              '2,0': TrackTile(type: TileType.switchLeft, rotation: 0).toJson(),
            },
          },
        ],
      };

      final migrated = TrackLayout.fromJson(legacyV1);
      expect(migrated.sectors.length, 1);
      expect(migrated.sectors.first.name, 'Bahnhof');
      expect(migrated.sectors.first.grid.length, 2);
      expect(migrated.sections, isEmpty);
      expect(migrated.signals, isEmpty);

      // Add cross-sector section & 2 opposing signals on the same tile
      final full = TrackLayout(
        sectors: migrated.sectors,
        sections: [
          TrackSection(
            id: 'sec_1',
            name: 'Gleis 1',
            tiles: {const SectorTileRef(0, '0,0'), const SectorTileRef(0, '2,0')},
            sensorId: 'S1',
          ),
        ],
        signals: [
          TrackSignal(
            id: 'sig_east',
            tileRef: const SectorTileRef(0, '0,0'),
            travelDir: 0,
            label: 'A1',
            sectionId: 'sec_1',
          ),
          TrackSignal(
            id: 'sig_west',
            tileRef: const SectorTileRef(0, '0,0'),
            travelDir: 4,
            label: 'B1',
            sectionId: 'sec_1',
          ),
        ],
      );

      final roundtrip = TrackLayout.fromJson(full.toJson());
      expect(roundtrip.version, TrackLayout.currentVersion);
      expect(roundtrip.sections.length, 1);
      expect(roundtrip.sections.first.tiles.length, 2);
      expect(roundtrip.signalsAtTile(const SectorTileRef(0, '0,0')).length, 2);
    });
  });

  group('InterlockingController - Route Locking & DKW Parallel Operation', () {
    test('allows two simultaneous parallel routes on DKW curves and blocks crossing conflict', () async {
      final layout = TrackLayout(
        sectors: [
          TrackSector(
            id: 's1',
            name: 'DKW-Kreuz',
            grid: {
              '2,2': TrackTile(
                type: TileType.doubleSlip,
                rotation: 0,
                label: 'DKW1',
                actuatorPorts: ['P1', 'P2'],
              ),
              '0,2': TrackTile(type: TileType.straight, rotation: 0), // West
              '4,2': TrackTile(type: TileType.straight, rotation: 0), // East
              '2,0': TrackTile(type: TileType.straight, rotation: 2), // North
              '2,4': TrackTile(type: TileType.straight, rotation: 2), // South
            },
          ),
        ],
      );

      final backend = VirtualHardwareBackend();
      final ctrl = InterlockingController(
        layout: layout,
        hardwareBackend: backend,
        sensorBackend: backend,
      );

      // Route 1: West -> South (DKW curve segment 2, state 3)
      final p1 = ctrl.previewRoute(
        const SectorTileRef(0, '0,2'),
        const SectorTileRef(0, '2,4'),
      );
      expect(p1.success, isTrue);
      final c1 = await ctrl.confirmPendingRoute();
      expect(c1.success, isTrue);
      expect(ctrl.activeRoutes.length, 1);
      expect(ctrl.isSwitchLocked(const SectorTileRef(0, '2,2')), isTrue);

      // Manual switch toggle MUST be blocked while locked
      final manualAttempt =
          await ctrl.toggleSwitchManual(const SectorTileRef(0, '2,2'));
      expect(manualAttempt.success, isFalse);

      // Route 2 (PARALLEL!): East -> North (DKW curve segment 3, state 3) MUST succeed!
      final p2 = ctrl.previewRoute(
        const SectorTileRef(0, '4,2'),
        const SectorTileRef(0, '2,0'),
      );
      expect(p2.success, isTrue);
      final c2 = await ctrl.confirmPendingRoute();
      expect(c2.success, isTrue);
      expect(ctrl.activeRoutes.length, 2);

      // Releasing Route 1 keeps DKW locked because Route 2 is still active
      await ctrl.releaseRoute(c1.route!.id);
      expect(ctrl.activeRoutes.length, 1);
      expect(ctrl.isSwitchLocked(const SectorTileRef(0, '2,2')), isTrue);

      // Releasing Route 2 unlocks the DKW
      await ctrl.releaseRoute(c2.route!.id);
      expect(ctrl.activeRoutes, isEmpty);
      expect(ctrl.isSwitchLocked(const SectorTileRef(0, '2,2')), isFalse);

      // Straight crossing conflict test: West -> East blocks North -> South
      ctrl.previewRoute(
        const SectorTileRef(0, '0,2'),
        const SectorTileRef(0, '4,2'),
      );
      await ctrl.confirmPendingRoute();
      final crossingConflict = ctrl.previewRoute(
        const SectorTileRef(0, '2,0'),
        const SectorTileRef(0, '2,4'),
      );
      expect(crossingConflict.success, isFalse);

      ctrl.dispose();
      backend.dispose();
    });

    test('automatically routes around occupied or locked track onto free siding', () async {
      final layout = TrackLayout(
        sectors: [
          TrackSector(
            id: 's1',
            name: 'Bahnhof',
            grid: {
              // Main track (y = 4)
              '0,4': TrackTile(type: TileType.straight, rotation: 0),
              '2,4': TrackTile(type: TileType.switchLeft, rotation: 0, label: 'W1'),
              '4,4': TrackTile(type: TileType.straight, rotation: 0),
              '6,4': TrackTile(type: TileType.straight, rotation: 0),
              '8,4': TrackTile(type: TileType.switchRight, rotation: 4, label: 'W2'),
              '10,4': TrackTile(type: TileType.straight, rotation: 0),
              // Free siding (y = 1)
              '3,2': TrackTile(type: TileType.straight, rotation: 7),
              '5,1': TrackTile(type: TileType.straight, rotation: 0),
              '7,2': TrackTile(type: TileType.straight, rotation: 1),
            },
          ),
        ],
        sections: [
          TrackSection(
            id: 'gl1',
            name: 'Gleis 1',
            tiles: {
              const SectorTileRef(0, '4,4'),
              const SectorTileRef(0, '6,4'),
            },
          ),
        ],
      );

      final backend = VirtualHardwareBackend();
      final ctrl = InterlockingController(
        layout: layout,
        hardwareBackend: backend,
      );

      // Occupy Gleis 1 -> routing (0,4) -> (10,4) automatically chooses siding (5,1)!
      await ctrl.setSectionOccupancy('gl1', OccupancyState.occupied);
      final preview = ctrl.previewRoute(
        const SectorTileRef(0, '0,4'),
        const SectorTileRef(0, '10,4'),
      );
      expect(preview.success, isTrue);
      expect(
        preview.route!.route.activeRouteByPage[0],
        contains('5,1'),
      );
      expect(
        preview.route!.route.requiredSwitchStatesByPage[0],
        {'2,4': 1, '8,4': 1},
      );

      ctrl.dispose();
      backend.dispose();
    });
  });

  group('InterlockingController - Occupancy (unknown/occupied) & Opposing Signals', () {
    test('unknown occupancy requires explicit confirmation and NEVER mutates occupancy state', () async {
      final layout = TrackLayout(
        sectors: [
          TrackSector(
            id: 's1',
            name: 'Sektor 1',
            grid: {
              '0,0': TrackTile(type: TileType.straight, rotation: 0),
              '2,0': TrackTile(type: TileType.straight, rotation: 0),
              '4,0': TrackTile(type: TileType.straight, rotation: 0),
            },
          ),
        ],
        sections: [
          TrackSection(
            id: 'sec_unk',
            name: 'Block Mitte',
            tiles: {const SectorTileRef(0, '2,0')},
            sensorId: 'SENS_1', // sensorId present -> starts as OccupancyState.unknown
          ),
        ],
      );

      final backend = VirtualHardwareBackend();
      final ctrl = InterlockingController(
        layout: layout,
        hardwareBackend: backend,
        sensorBackend: backend,
      );

      expect(ctrl.sectionState('sec_unk'), OccupancyState.unknown);

      final preview = ctrl.previewRoute(
        const SectorTileRef(0, '0,0'),
        const SectorTileRef(0, '4,0'),
      );
      expect(preview.success, isTrue);
      expect(preview.route!.hasUnknownOccupancyWarning, isTrue);
      expect(preview.route!.unknownOccupancySectionNames, ['Block Mitte']);

      // Confirming WITHOUT explicit unknown override must be rejected
      final denied = await ctrl.confirmPendingRoute(confirmUnknownOccupancy: false);
      expect(denied.success, isFalse);
      expect(ctrl.activeRoutes, isEmpty);

      // Confirming WITH explicit unknown override succeeds, and occupancy STAYS unknown!
      final allowed = await ctrl.confirmPendingRoute(confirmUnknownOccupancy: true);
      expect(allowed.success, isTrue);
      expect(ctrl.activeRoutes.length, 1);
      expect(ctrl.sectionState('sec_unk'), OccupancyState.unknown);

      // Sensor event reporting `occupied` blocks new routes over this section
      await ctrl.releaseAllRoutes();
      backend.simulateSensorEvent('SENS_1', OccupancyState.occupied);
      await Future<void>.delayed(Duration.zero);
      expect(ctrl.sectionState('sec_unk'), OccupancyState.occupied);

      final blocked = ctrl.previewRoute(
        const SectorTileRef(0, '0,0'),
        const SectorTileRef(0, '4,0'),
      );
      expect(blocked.success, isFalse);

      ctrl.dispose();
      backend.dispose();
    });

    test('opposing signals on same tile activate only in matching direction and drop to Hp0 on occupancy/release', () async {
      final layout = TrackLayout(
        sectors: [
          TrackSector(
            id: 's1',
            name: 'Strecke',
            grid: {
              '0,4': TrackTile(type: TileType.straight, rotation: 0),
              '2,4': TrackTile(type: TileType.straight, rotation: 0),
              '4,4': TrackTile(type: TileType.switchLeft, rotation: 0),
              '6,4': TrackTile(type: TileType.straight, rotation: 0),
              '5,2': TrackTile(type: TileType.straight, rotation: 7),
            },
          ),
        ],
        sections: [
          TrackSection(
            id: 'sec_ahead',
            name: 'Einfahrt',
            tiles: {const SectorTileRef(0, '4,4')},
          ),
        ],
        signals: [
          TrackSignal(
            id: 'sig_east',
            tileRef: const SectorTileRef(0, '2,4'),
            travelDir: 0, // Eastbound
            label: 'S-Ost',
            sectionId: 'sec_ahead',
            actuatorPort: 'SIG1',
            supportsHp2: true,
          ),
          TrackSignal(
            id: 'sig_west',
            tileRef: const SectorTileRef(0, '2,4'),
            travelDir: 4, // Westbound (opposing on the EXACT SAME tile!)
            label: 'S-West',
            actuatorPort: 'SIG2',
          ),
        ],
      );

      final backend = VirtualHardwareBackend();
      final ctrl = InterlockingController(
        layout: layout,
        hardwareBackend: backend,
      );

      // Eastbound route straight -> sig_east = Hp1, sig_west stays Hp0
      ctrl.previewRoute(
        const SectorTileRef(0, '0,4'),
        const SectorTileRef(0, '6,4'),
      );
      await ctrl.confirmPendingRoute();
      expect(ctrl.signalAspect('sig_east'), SignalAspect.hp1);
      expect(ctrl.signalAspect('sig_west'), SignalAspect.hp0);
      expect(backend.dispatchedSignals.last.aspect, SignalAspect.hp1);

      // Automatic Haltfall when protected section becomes occupied
      await ctrl.setSectionOccupancy('sec_ahead', OccupancyState.occupied);
      expect(ctrl.signalAspect('sig_east'), SignalAspect.hp0);
      expect(backend.dispatchedSignals.last.aspect, SignalAspect.hp0);

      // Free section, release route, and test diverging branch -> Hp2!
      await ctrl.releaseAllRoutes();
      await ctrl.setSectionOccupancy('sec_ahead', OccupancyState.free);
      ctrl.previewRoute(
        const SectorTileRef(0, '0,4'),
        const SectorTileRef(0, '5,2'),
      );
      await ctrl.confirmPendingRoute();
      expect(ctrl.signalAspect('sig_east'), SignalAspect.hp2);
      expect(ctrl.signalAspect('sig_west'), SignalAspect.hp0);

      // Release drops signal back to Hp0
      await ctrl.releaseAllRoutes();
      expect(ctrl.signalAspect('sig_east'), SignalAspect.hp0);

      // Westbound route activates ONLY sig_west -> Hp1, sig_east stays Hp0
      ctrl.previewRoute(
        const SectorTileRef(0, '6,4'),
        const SectorTileRef(0, '0,4'),
      );
      await ctrl.confirmPendingRoute();
      expect(ctrl.signalAspect('sig_west'), SignalAspect.hp1);
      expect(ctrl.signalAspect('sig_east'), SignalAspect.hp0);

      ctrl.dispose();
      backend.dispose();
    });
  });
}
