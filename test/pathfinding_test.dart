import 'package:flutter_test/flutter_test.dart';
import 'package:noppenstellwerk/models/track_tile.dart';
import 'package:noppenstellwerk/services/pathfinding_service.dart';
import 'package:noppenstellwerk/services/track_geometry.dart';

void main() {
  group('PathfindingService - Basic & Parallel Tracks', () {
    test('routes along connected straight tracks', () {
      final grid = <String, TrackTile>{
        '0,0': TrackTile(type: TileType.straight, rotation: 0),
        '2,0': TrackTile(type: TileType.straight, rotation: 0),
        '4,0': TrackTile(type: TileType.straight, rotation: 0),
      };

      final res = PathfindingService.findRoute(grid, '0,0', '4,0');
      expect(res, isNotNull);
      expect(res!.pathKeys, ['0,0', '2,0', '4,0']);
      expect(res.requiredSwitchStates, isEmpty);
    });

    test('NEVER jumps sideways to an unconnected parallel track', () {
      final grid = <String, TrackTile>{
        // Track 1 (y = 0)
        '0,0': TrackTile(type: TileType.straight, rotation: 0),
        '2,0': TrackTile(type: TileType.straight, rotation: 0),
        '4,0': TrackTile(type: TileType.straight, rotation: 0),
        // Parallel Track 2 (y = 2)
        '0,2': TrackTile(type: TileType.straight, rotation: 0),
        '2,2': TrackTile(type: TileType.straight, rotation: 0),
        '4,2': TrackTile(type: TileType.straight, rotation: 0),
        // Even closer parallel Track 3 (y = 1)
        '0,1': TrackTile(type: TileType.straight, rotation: 0),
        '2,1': TrackTile(type: TileType.straight, rotation: 0),
      };

      expect(PathfindingService.findRoute(grid, '0,0', '4,2'), isNull);
      expect(PathfindingService.findRoute(grid, '0,0', '2,1'), isNull);
      expect(PathfindingService.findRoute(grid, '0,0', '2,2'), isNull);
    });

    test('routes through 45-degree schematic curves (horizontal -> diag -> vertical)', () {
      final grid = <String, TrackTile>{
        '0,0': TrackTile(type: TileType.straight, rotation: 0), // (-1,0)..(1,0)
        '2,1': TrackTile(type: TileType.straight, rotation: 1), // (1,0)..(3,2)
        '3,3': TrackTile(type: TileType.straight, rotation: 2), // (3,2)..(3,4)
      };

      final res = PathfindingService.findRoute(grid, '0,0', '3,3');
      expect(res, isNotNull);
      expect(res!.pathKeys, ['0,0', '2,1', '3,3']);
    });

    test('rejects impossible 90-degree sharp corners between straights', () {
      final grid = <String, TrackTile>{
        '0,0': TrackTile(type: TileType.straight, rotation: 0), // (-1,0)..(1,0)
        '1,1': TrackTile(type: TileType.straight, rotation: 2), // (1,0)..(1,2)
      };

      expect(PathfindingService.findRoute(grid, '0,0', '1,1'), isNull);
    });

    test('connects halfStraight tiles seamlessly to straight tiles', () {
      final grid = <String, TrackTile>{
        '0,0': TrackTile(type: TileType.straight, rotation: 0), // (-1,0)..(1,0)
        '2,0': TrackTile(type: TileType.halfStraight, rotation: 0), // (1,0)..(2,0)
        '3,0': TrackTile(type: TileType.halfStraight, rotation: 0), // (2,0)..(3,0)
        '4,0': TrackTile(type: TileType.straight, rotation: 0), // (3,0)..(5,0)
      };

      final res = PathfindingService.findRoute(grid, '0,0', '4,0');
      expect(res, isNotNull);
      expect(res!.pathKeys, ['0,0', '2,0', '3,0', '4,0']);
    });
  });

  group('PathfindingService - Switches & Crossovers', () {
    test('parallel-track crossover sets BOTH switches to branch (state 1)', () {
      // Classic crossover between y=0 and y=-2 using switchLeft(r=0) and switchLeft(r=4)
      final grid = <String, TrackTile>{
        '-2,0': TrackTile(type: TileType.straight, rotation: 0),
        '0,0': TrackTile(type: TileType.switchLeft, rotation: 0),
        '2,0': TrackTile(type: TileType.straight, rotation: 0),
        '-2,-2': TrackTile(type: TileType.straight, rotation: 0),
        '0,-2': TrackTile(type: TileType.switchLeft, rotation: 4),
        '2,-2': TrackTile(type: TileType.straight, rotation: 0),
      };

      // Crossover route: (-2,0) -> (0,0)[branch] -> (0,-2)[branch] -> (2,-2)
      final cross = PathfindingService.findRoute(grid, '-2,0', '2,-2');
      expect(cross, isNotNull);
      expect(cross!.pathKeys, ['-2,0', '0,0', '0,-2', '2,-2']);
      expect(cross.requiredSwitchStates, {'0,0': 1, '0,-2': 1});

      // Reverse crossover route: (2,-2) -> (0,-2)[branch] -> (0,0)[branch] -> (-2,0)
      final crossRev = PathfindingService.findRoute(grid, '2,-2', '-2,0');
      expect(crossRev, isNotNull);
      expect(crossRev!.pathKeys, ['2,-2', '0,-2', '0,0', '-2,0']);
      expect(crossRev.requiredSwitchStates, {'0,-2': 1, '0,0': 1});

      // Straight route on bottom track: (-2,0) -> (0,0)[straight] -> (2,0)
      final straight = PathfindingService.findRoute(grid, '-2,0', '2,0');
      expect(straight, isNotNull);
      expect(straight!.requiredSwitchStates, {'0,0': 0});

      // Impossible reverse-facing movement: (2,0) cannot turn onto (0,-2)
      expect(PathfindingService.findRoute(grid, '2,0', '2,-2'), isNull);
    });

    test('switchLeft works across all 8 rotations (0..7)', () {
      for (int r = 0; r < 8; r++) {
        final sw = TrackTile(type: TileType.switchLeft, rotation: r);
        final segs = TrackGeometry.getSegments(10, 10, sw);
        final stemPt = segs[0].endA;
        final straightPt = segs[0].endB;
        final branchPt = segs[1].endB;

        // Place matching stem, straight, and branch tracks using exact geometry
        final stemCenter = stemPt + TrackGeometry.dirVector((r + 4) % 8);
        final straightCenter = straightPt + TrackGeometry.dirVector(r);
        final branchDir = (r + 7) % 8;
        final branchCenter = branchPt + TrackGeometry.dirVector(branchDir);

        final grid = <String, TrackTile>{
          '10,10': sw,
          '$stemCenter': TrackTile(type: TileType.straight, rotation: r),
          '$straightCenter': TrackTile(type: TileType.straight, rotation: r),
          '$branchCenter': TrackTile(type: TileType.straight, rotation: branchDir),
        };

        final straightRes =
            PathfindingService.findRoute(grid, '$stemCenter', '$straightCenter');
        expect(straightRes, isNotNull, reason: 'straight failed at r=$r');
        expect(straightRes!.requiredSwitchStates['10,10'], 0,
            reason: 'wrong straight state at r=$r');

        final branchRes =
            PathfindingService.findRoute(grid, '$stemCenter', '$branchCenter');
        expect(branchRes, isNotNull, reason: 'branch failed at r=$r');
        expect(branchRes!.requiredSwitchStates['10,10'], 1,
            reason: 'wrong branch state at r=$r');
      }
    });

    test('passing siding (Ausweichgleis) routes direct and via siding', () {
      final grid = <String, TrackTile>{
        // Main track (y = 4)
        '0,4': TrackTile(type: TileType.straight, rotation: 0),
        '2,4': TrackTile(type: TileType.switchLeft, rotation: 0),
        '4,4': TrackTile(type: TileType.straight, rotation: 0),
        '6,4': TrackTile(type: TileType.straight, rotation: 0),
        '8,4': TrackTile(type: TileType.switchRight, rotation: 4),
        '10,4': TrackTile(type: TileType.straight, rotation: 0),
        // Siding (y = 1)
        '3,2': TrackTile(type: TileType.straight, rotation: 7), // (2,3)..(4,1)
        '5,1': TrackTile(type: TileType.straight, rotation: 0), // (4,1)..(6,1)
        '7,2': TrackTile(type: TileType.straight, rotation: 1), // (6,1)..(8,3)
      };

      // Direct route prefers main straight line
      final direct = PathfindingService.findRoute(grid, '0,4', '10,4');
      expect(direct, isNotNull);
      expect(direct!.pathKeys, ['0,4', '2,4', '4,4', '6,4', '8,4', '10,4']);
      expect(direct.requiredSwitchStates, {'2,4': 0, '8,4': 0});

      // Route via siding (5,1) sets both switches to branch (1)
      final viaSiding =
          PathfindingService.findRoute(grid, '0,4', '10,4', viaKey: '5,1');
      expect(viaSiding, isNotNull);
      expect(viaSiding!.pathKeys,
          ['0,4', '2,4', '3,2', '5,1', '7,2', '8,4', '10,4']);
      expect(viaSiding.requiredSwitchStates, {'2,4': 1, '8,4': 1});

      // Reverse route via siding (10,4 -> 0,4 via 5,1)
      final viaSidingRev =
          PathfindingService.findRoute(grid, '10,4', '0,4', viaKey: '5,1');
      expect(viaSidingRev, isNotNull);
      expect(viaSidingRev!.requiredSwitchStates, {'8,4': 1, '2,4': 1});

      // Impossible: cannot go from main track (4,4) directly into siding (5,1)
      expect(PathfindingService.findRoute(grid, '4,4', '5,1'), isNull);
    });

    test('threeWay switch handles all 3 branches and rejects branch-to-branch', () {
      final grid = <String, TrackTile>{
        '0,4': TrackTile(type: TileType.straight, rotation: 0),
        '2,4': TrackTile(type: TileType.threeWay, rotation: 0),
        '4,4': TrackTile(type: TileType.straight, rotation: 0), // straight (0)
        '3,2': TrackTile(type: TileType.straight, rotation: 7), // left (1)
        '3,6': TrackTile(type: TileType.straight, rotation: 1), // right (2)
      };

      expect(
        PathfindingService.findRoute(grid, '0,4', '4,4')!.requiredSwitchStates,
        {'2,4': 0},
      );
      expect(
        PathfindingService.findRoute(grid, '0,4', '3,2')!.requiredSwitchStates,
        {'2,4': 1},
      );
      expect(
        PathfindingService.findRoute(grid, '0,4', '3,6')!.requiredSwitchStates,
        {'2,4': 2},
      );
      expect(PathfindingService.findRoute(grid, '3,2', '3,6'), isNull);
    });

    test('doubleSlip (DKW) models 4 switches via 2 coupled pairs with Flankenschutz & Parallelbetrieb', () {
      final dkw = TrackTile(type: TileType.doubleSlip, rotation: 0);
      expect(dkw.physicalSwitchCount, 4);
      expect(dkw.actuatorCount, 2);
      expect(TrackTile.actuatorStatesFor(TileType.doubleSlip, 0), [0, 0]);
      expect(TrackTile.actuatorStatesFor(TileType.doubleSlip, 1), [1, 0]);
      expect(TrackTile.actuatorStatesFor(TileType.doubleSlip, 2), [0, 1]);
      expect(TrackTile.actuatorStatesFor(TileType.doubleSlip, 3), [1, 1]);

      // Backward compatibility: legacy 4-port JSON normalizes cleanly to 2 coupled pairs
      final migrated = TrackTile.fromJson({
        'type': 'doubleSlip',
        'rotation': 0,
        'switchState': 0,
        'actuatorPorts': ['A1', 'A2', 'A3', 'A4'],
      });
      expect(migrated.actuatorPorts, ['A1', 'A2']);

      final grid = <String, TrackTile>{
        '2,2': dkw,
        '0,2': TrackTile(type: TileType.straight, rotation: 0), // West
        '4,2': TrackTile(type: TileType.straight, rotation: 0), // East
        '2,0': TrackTile(type: TileType.straight, rotation: 2), // North
        '2,4': TrackTile(type: TileType.straight, rotation: 2), // South
      };

      // Both straight routes set both pairs to Gerade (0, 0) = state 0,
      // while highlighting only the traversed segment.
      final we = PathfindingService.findRoute(grid, '0,2', '4,2')!;
      expect(we.requiredSwitchStates, {'2,2': 0});
      expect(we.requiredActuatorStates, {'2,2': [0, 0]});
      expect(we.activeSegments['2,2'], {0});

      final ns = PathfindingService.findRoute(grid, '2,0', '2,4')!;
      expect(ns.requiredSwitchStates, {'2,2': 0});
      expect(ns.requiredActuatorStates, {'2,2': [0, 0]});
      expect(ns.activeSegments['2,2'], {1});

      // Both curved routes set both pairs to Abzweig (1, 1) = state 3 (Flankenschutz + Parallelbetrieb),
      // while highlighting only the traversed curve segment.
      final ws = PathfindingService.findRoute(grid, '0,2', '2,4')!;
      expect(ws.requiredSwitchStates, {'2,2': 3});
      expect(ws.requiredActuatorStates, {'2,2': [1, 1]});
      expect(ws.activeSegments['2,2'], {2});

      final en = PathfindingService.findRoute(grid, '4,2', '2,0')!;
      expect(en.requiredSwitchStates, {'2,2': 3});
      expect(en.requiredActuatorStates, {'2,2': [1, 1]});
      expect(en.activeSegments['2,2'], {3});

      // West -> North and East -> South are NOT connected on this DKW
      expect(PathfindingService.findRoute(grid, '0,2', '2,0'), isNull);
      expect(PathfindingService.findRoute(grid, '4,2', '2,4'), isNull);
    });

    test('crossing allows straight-through on both axes and forbids 90-degree turns', () {
      final grid = <String, TrackTile>{
        '2,2': TrackTile(type: TileType.crossing, rotation: 0),
        '0,2': TrackTile(type: TileType.straight, rotation: 0),
        '4,2': TrackTile(type: TileType.straight, rotation: 0),
        '2,0': TrackTile(type: TileType.straight, rotation: 2),
        '2,4': TrackTile(type: TileType.straight, rotation: 2),
      };

      final horiz = PathfindingService.findRoute(grid, '0,2', '4,2');
      expect(horiz, isNotNull);
      expect(horiz!.activeSegments['2,2'], {0});

      final vert = PathfindingService.findRoute(grid, '2,0', '2,4');
      expect(vert, isNotNull);
      expect(vert!.activeSegments['2,2'], {1});

      expect(PathfindingService.findRoute(grid, '0,2', '2,4'), isNull);
      expect(PathfindingService.findRoute(grid, '0,2', '2,0'), isNull);
    });

    test('buffer and connection work as route start/target but block pass-through', () {
      final grid = <String, TrackTile>{
        '0,0': TrackTile(type: TileType.buffer, rotation: 4), // open East (1,0), dead-end (0,0)
        '2,0': TrackTile(type: TileType.straight, rotation: 0), // (1,0)..(3,0)
        '4,0': TrackTile(type: TileType.buffer, rotation: 0), // open West (3,0), dead-end (4,0)
        '5,0': TrackTile(type: TileType.straight, rotation: 0), // behind buffer! (4,0)..(6,0)
      };

      final bufToBuf = PathfindingService.findRoute(grid, '0,0', '4,0');
      expect(bufToBuf, isNotNull);
      expect(bufToBuf!.pathKeys, ['0,0', '2,0', '4,0']);

      // Cannot drive THROUGH buffer at (4,0) into track (5,0) behind the buffer stop!
      expect(PathfindingService.findRoute(grid, '0,0', '5,0'), isNull);
    });

    test('starting or ending directly on a switch sets its required state', () {
      final grid = <String, TrackTile>{
        '0,4': TrackTile(type: TileType.straight, rotation: 0),
        '2,4': TrackTile(type: TileType.switchLeft, rotation: 0),
        '3,2': TrackTile(type: TileType.straight, rotation: 7),
      };

      // Start on switch, exit via branch
      final fromSwitch = PathfindingService.findRoute(grid, '2,4', '3,2');
      expect(fromSwitch, isNotNull);
      expect(fromSwitch!.requiredSwitchStates, {'2,4': 1});

      // End on switch, arrive via branch
      final toSwitch = PathfindingService.findRoute(grid, '3,2', '2,4');
      expect(toSwitch, isNotNull);
      expect(toSwitch!.requiredSwitchStates, {'2,4': 1});
    });
  });

  group('TrackGeometry - Hit Testing', () {
    test('hits tiles anywhere along their drawn rail, not just at exact centers', () {
      const double snapSize = 30.0;
      final grid = <String, TrackTile>{
        '2,2': TrackTile(type: TileType.straight, rotation: 0), // x: 30..90, y: 60
        '4,2': TrackTile(type: TileType.straight, rotation: 0), // x: 90..150, y: 60
      };

      // Tap at x = 80, y = 60 (previously rounded to grid x=3 and MISSED!)
      expect(
        TrackGeometry.findTileAt(const Offset(80, 60), grid, snapSize),
        '2,2',
      );
      // Tap at x = 100, y = 60 (previously rounded to grid x=3 and MISSED!)
      expect(
        TrackGeometry.findTileAt(const Offset(100, 60), grid, snapSize),
        '4,2',
      );
      // Tap far away returns null
      expect(
        TrackGeometry.findTileAt(const Offset(80, 200), grid, snapSize),
        isNull,
      );
    });
  });

  group('PathfindingService - Multi-Sector Connections', () {
    test('routes across 2 sectors via matching connection labels (case-insensitive) and sets switches in both', () {
      // Sector 0: straight (0,4) -> switchLeft (2,4) -> straight (3,2) -> connection "A1" at (4,1) r=7?
      // Simpler exact layout:
      // Sector 0: (0,4) straight r=0 -> (2,4) switchLeft r=0 -> (4,4) straight r=0 -> (6,4) connection r=0 ("A1")
      //   Note: connection r=0 at (6,4) has open endA=(5,4), portal endB=(6,4)
      // Sector 1: (0,4) connection r=4 ("a1") -> (2,4) switchRight r=0 -> (3,6) straight r=1
      //   Note: connection r=4 at (0,4) has open endA=(1,4), portal endB=(0,4)
      //         switchRight r=0 at (2,4) has stem=(1,4), straight=(3,4), branch=(2,5) out=1
      //         straight r=1 at (3,6) has endA=(2,5), endB=(4,7)
      final sector0 = <String, TrackTile>{
        '0,4': TrackTile(type: TileType.straight, rotation: 0),
        '2,4': TrackTile(type: TileType.switchLeft, rotation: 0, label: 'W1'),
        '4,4': TrackTile(type: TileType.straight, rotation: 0),
        '6,4': TrackTile(type: TileType.connection, rotation: 0, label: 'A1'),
      };
      final sector1 = <String, TrackTile>{
        '0,4': TrackTile(type: TileType.connection, rotation: 4, label: 'a1'),
        '2,4': TrackTile(type: TileType.switchRight, rotation: 0, label: 'W2'),
        '4,4': TrackTile(type: TileType.straight, rotation: 0),
        '3,6': TrackTile(type: TileType.straight, rotation: 1),
      };

      final res = PathfindingService.findMultiSectorRoute(
        [sector0, sector1],
        const SectorTileRef(0, '0,4'),
        const SectorTileRef(1, '3,6'),
      );

      expect(res, isNotNull);
      expect(res!.usedConnectionLabels, ['A1']);
      expect(res.activeRouteByPage[0], {'0,4', '2,4', '4,4', '6,4'});
      expect(res.activeRouteByPage[1], {'0,4', '2,4', '3,6'});
      expect(res.requiredSwitchStatesByPage[0], {'2,4': 0});
      expect(res.requiredSwitchStatesByPage[1], {'2,4': 1});

      // Reverse direction: Sector 1 -> Sector 0
      final rev = PathfindingService.findMultiSectorRoute(
        [sector0, sector1],
        const SectorTileRef(1, '3,6'),
        const SectorTileRef(0, '0,4'),
      );
      expect(rev, isNotNull);
      expect(rev!.requiredSwitchStatesByPage[1], {'2,4': 1});
      expect(rev.requiredSwitchStatesByPage[0], {'2,4': 0});
    });

    test('connects sectors even when orientations differ (horizontal -> vertical)', () {
      // Sector 0 goes East into connection r=0 at (2,0) [endA=(1,0), endB=(2,0)]
      // Sector 1 emerges South from connection r=6 at (4,0) [endA=(4,1), endB=(4,0)]
      final sector0 = <String, TrackTile>{
        '0,0': TrackTile(type: TileType.straight, rotation: 0),
        '2,0': TrackTile(type: TileType.connection, rotation: 0, label: 'N1'),
      };
      final sector1 = <String, TrackTile>{
        '4,0': TrackTile(type: TileType.connection, rotation: 6, label: 'N1'),
        '4,2': TrackTile(type: TileType.straight, rotation: 2), // (4,1)..(4,3)
      };

      final res = PathfindingService.findMultiSectorRoute(
        [sector0, sector1],
        const SectorTileRef(0, '0,0'),
        const SectorTileRef(1, '4,2'),
      );
      expect(res, isNotNull);
      expect(res!.usedConnectionLabels, ['N1']);
    });

    test('routes across 3 sectors in sequence (Sektor 1 -> A1 -> Sektor 2 -> B1 -> Sektor 3)', () {
      final s0 = <String, TrackTile>{
        '0,0': TrackTile(type: TileType.straight, rotation: 0),
        '2,0': TrackTile(type: TileType.connection, rotation: 0, label: 'A1'),
      };
      final s1 = <String, TrackTile>{
        '0,0': TrackTile(type: TileType.connection, rotation: 4, label: 'A1'),
        '2,0': TrackTile(type: TileType.straight, rotation: 0),
        '4,0': TrackTile(type: TileType.connection, rotation: 0, label: 'B1'),
      };
      final s2 = <String, TrackTile>{
        '0,0': TrackTile(type: TileType.connection, rotation: 4, label: 'B1'),
        '2,0': TrackTile(type: TileType.straight, rotation: 0),
      };

      final res = PathfindingService.findMultiSectorRoute(
        [s0, s1, s2],
        const SectorTileRef(0, '0,0'),
        const SectorTileRef(2, '2,0'),
      );
      expect(res, isNotNull);
      expect(res!.usedConnectionLabels, ['A1', 'B1']);
      expect(res.activeRouteByPage.keys.toSet(), {0, 1, 2});
    });

    test('rejects ambiguous connection labels used more than twice', () {
      final s0 = <String, TrackTile>{
        '0,0': TrackTile(type: TileType.straight, rotation: 0),
        '2,0': TrackTile(type: TileType.connection, rotation: 0, label: 'A1'),
      };
      final s1 = <String, TrackTile>{
        '0,0': TrackTile(type: TileType.connection, rotation: 4, label: 'A1'),
        '2,0': TrackTile(type: TileType.straight, rotation: 0),
      };
      final s2 = <String, TrackTile>{
        '0,0': TrackTile(type: TileType.connection, rotation: 4, label: 'A1'),
        '2,0': TrackTile(type: TileType.straight, rotation: 0),
      };

      expect(
        PathfindingService.findAmbiguousConnectionLabels([s0, s1, s2]),
        ['A1'],
      );
      expect(
        PathfindingService.findMultiSectorRoute(
          [s0, s1, s2],
          const SectorTileRef(0, '0,0'),
          const SectorTileRef(1, '2,0'),
        ),
        isNull,
      );
    });
  });
}
