import '../models/track_tile.dart';
import 'track_geometry.dart';

/// Identifies a tile on a specific sector page.
class SectorTileRef {
  final int pageIndex;
  final String tileKey;

  const SectorTileRef(this.pageIndex, this.tileKey);

  String get id => '$pageIndex:$tileKey';

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is SectorTileRef &&
          pageIndex == other.pageIndex &&
          tileKey == other.tileKey;

  @override
  int get hashCode => Object.hash(pageIndex, tileKey);

  @override
  String toString() => id;
}

class RouteResult {
  final List<String> pathKeys;
  final Map<String, int> requiredSwitchStates;
  final Map<String, List<int>> requiredActuatorStates;
  final Map<String, Set<int>> activeSegments;

  RouteResult(
    this.pathKeys,
    this.requiredSwitchStates, {
    Map<String, List<int>>? requiredActuatorStates,
    Map<String, Set<int>>? activeSegments,
  })  : requiredActuatorStates = requiredActuatorStates ?? const {},
        activeSegments = activeSegments ?? const {};
}

/// Interlocking & occupancy constraints passed to [PathfindingService.findMultiSectorRoute].
class RouteConstraints {
  /// Tiles completely off-limits (e.g. occupied track sections).
  final Set<SectorTileRef> blockedTiles;

  /// Specific tile segments reserved by already active routes.
  /// Allows parallel non-intersecting segments on a DKW (segments 2 & 3) while
  /// blocking all colliding segments.
  final Map<SectorTileRef, Set<int>> blockedSegments;

  /// Switches locked in a fixed position by already active routes.
  /// A new route may only use a locked switch if it requires the exact same state.
  final Map<SectorTileRef, int> lockedSwitchStates;

  const RouteConstraints({
    this.blockedTiles = const {},
    this.blockedSegments = const {},
    this.lockedSwitchStates = const {},
  });

  bool isTileBlocked(SectorTileRef ref) => blockedTiles.contains(ref);

  bool isSegmentBlocked(SectorTileRef ref, int segmentIndex) {
    if (blockedTiles.contains(ref)) return true;
    final segs = blockedSegments[ref];
    return segs != null && segs.contains(segmentIndex);
  }

  bool isSwitchStateAllowed(SectorTileRef ref, int requiredState) {
    final locked = lockedSwitchStates[ref];
    return locked == null || locked == requiredState;
  }
}

class MultiSectorRouteResult {
  final List<SectorTileRef> path;
  final Map<int, Set<String>> activeRouteByPage;
  final Map<int, Map<String, int>> requiredSwitchStatesByPage;
  final Map<int, Map<String, List<int>>> requiredActuatorStatesByPage;
  final Map<int, Map<String, Set<int>>> activeSegmentsByPage;
  final Map<SectorTileRef, Set<int>> travelDirectionsByTile;
  final List<String> usedConnectionLabels;

  const MultiSectorRouteResult({
    required this.path,
    required this.activeRouteByPage,
    required this.requiredSwitchStatesByPage,
    required this.requiredActuatorStatesByPage,
    required this.activeSegmentsByPage,
    this.travelDirectionsByTile = const {},
    this.usedConnectionLabels = const [],
  });
}

class _SectorGridPoint {
  final int pageIndex;
  final GridPoint point;

  const _SectorGridPoint(this.pageIndex, this.point);

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is _SectorGridPoint &&
          pageIndex == other.pageIndex &&
          point == other.point;

  @override
  int get hashCode => Object.hash(pageIndex, point);
}

class _EndpointRef {
  final SectorTileRef tileRef;
  final TrackSegment segment;
  final bool isEndA;
  final GridPoint point;
  final int outDir;
  final int inDir;
  final bool isTerminal;

  const _EndpointRef({
    required this.tileRef,
    required this.segment,
    required this.isEndA,
    required this.point,
    required this.outDir,
    required this.inDir,
    required this.isTerminal,
  });
}

class _SearchNode {
  final SectorTileRef tileRef;
  final TrackSegment segment;
  final bool enteredViaEndA;
  final bool visitedVia;
  final int cost;
  final List<SectorTileRef> path;
  final Map<SectorTileRef, int> switches;
  final Map<SectorTileRef, Set<int>> activeSegments;
  final Map<SectorTileRef, Set<int>> travelDirections;
  final Set<String> visitedSegmentStates;
  final List<String> usedConnections;

  const _SearchNode({
    required this.tileRef,
    required this.segment,
    required this.enteredViaEndA,
    required this.visitedVia,
    required this.cost,
    required this.path,
    required this.switches,
    required this.activeSegments,
    required this.travelDirections,
    required this.visitedSegmentStates,
    required this.usedConnections,
  });

  GridPoint get exitPoint => enteredViaEndA ? segment.endB : segment.endA;
  int get exitOutDir => enteredViaEndA ? segment.outDirB : segment.outDirA;
  bool get exitIsTerminal => enteredViaEndA ? segment.isTerminalB : false;
}

class PathfindingService {
  /// Returns connection labels that are used more than twice across all sectors
  /// (making the portal pairing ambiguous).
  static List<String> findAmbiguousConnectionLabels(
    List<Map<String, TrackTile>> sectorGrids,
  ) {
    final counts = <String, int>{};
    final displayNames = <String, String>{};

    for (final grid in sectorGrids) {
      for (final tile in grid.values) {
        if (tile.type == TileType.connection) {
          final trimmed = tile.label.trim();
          if (trimmed.isEmpty) continue;
          final norm = trimmed.toLowerCase();
          counts[norm] = (counts[norm] ?? 0) + 1;
          displayNames.putIfAbsent(norm, () => trimmed);
        }
      }
    }

    return counts.entries
        .where((e) => e.value > 2)
        .map((e) => displayNames[e.key]!)
        .toList();
  }

  /// Returns the number of valid 1-to-1 linked connection pairs across sectors.
  static int countLinkedConnectionPairs(
    List<Map<String, TrackTile>> sectorGrids,
  ) {
    final groups = <String, int>{};
    for (final grid in sectorGrids) {
      for (final tile in grid.values) {
        if (tile.type == TileType.connection) {
          final norm = tile.label.trim().toLowerCase();
          if (norm.isEmpty) continue;
          groups[norm] = (groups[norm] ?? 0) + 1;
        }
      }
    }
    return groups.values.where((c) => c == 2).length;
  }

  /// Single-sector convenience wrapper around [findMultiSectorRoute].
  static RouteResult? findRoute(
    Map<String, TrackTile> grid,
    String startKey,
    String targetKey, {
    String? viaKey,
  }) {
    final multi = findMultiSectorRoute(
      [grid],
      SectorTileRef(0, startKey),
      SectorTileRef(0, targetKey),
      via: viaKey != null ? SectorTileRef(0, viaKey) : null,
    );
    if (multi == null) return null;

    return RouteResult(
      multi.path.map((r) => r.tileKey).toList(),
      multi.requiredSwitchStatesByPage[0] ?? const {},
      requiredActuatorStates: multi.requiredActuatorStatesByPage[0] ?? const {},
      activeSegments: multi.activeSegmentsByPage[0] ?? const {},
    );
  }

  /// Finds the shortest physically valid route across one or more sectors.
  ///
  /// Matching `TileType.connection` tiles with identical non-empty labels
  /// (case-insensitive, exactly 2 tiles per label) form seamless bidirectional
  /// portals across sector boundaries (or tunnels within a sector).
  static MultiSectorRouteResult? findMultiSectorRoute(
    List<Map<String, TrackTile>> sectorGrids,
    SectorTileRef start,
    SectorTileRef target, {
    SectorTileRef? via,
    RouteConstraints constraints = const RouteConstraints(),
  }) {
    TrackTile? tileAt(SectorTileRef ref) {
      if (ref.pageIndex < 0 || ref.pageIndex >= sectorGrids.length) {
        return null;
      }
      return sectorGrids[ref.pageIndex][ref.tileKey];
    }

    final startTile = tileAt(start);
    final targetTile = tileAt(target);
    if (startTile == null || targetTile == null) return null;
    if (via != null && tileAt(via) == null) return null;

    if (constraints.isTileBlocked(start) ||
        constraints.isTileBlocked(target) ||
        (via != null && constraints.isTileBlocked(via))) {
      return null;
    }

    if (start == target && (via == null || via == start)) {
      final segIdx = startTile.isSwitch ? startTile.switchState : 0;
      if (constraints.isSegmentBlocked(start, segIdx)) return null;
      if (startTile.isSwitch &&
          !constraints.isSwitchStateAllowed(start, startTile.switchState)) {
        return null;
      }
      final switches = <int, Map<String, int>>{};
      final actuators = <int, Map<String, List<int>>>{};
      if (startTile.isSwitch) {
        switches[start.pageIndex] = {start.tileKey: startTile.switchState};
        actuators[start.pageIndex] = {
          start.tileKey:
              TrackTile.actuatorStatesFor(startTile.type, startTile.switchState),
        };
      }
      return MultiSectorRouteResult(
        path: [start],
        activeRouteByPage: {
          start.pageIndex: {start.tileKey},
        },
        requiredSwitchStatesByPage: switches,
        requiredActuatorStatesByPage: actuators,
        activeSegmentsByPage: {
          start.pageIndex: {
            start.tileKey: {segIdx},
          },
        },
      );
    }

    // 1. Pre-index every tile's physical endpoints per sector and pair matching connections.
    final Map<_SectorGridPoint, List<_EndpointRef>> endpointIndex = {};
    final Map<SectorTileRef, List<TrackSegment>> tileSegments = {};
    final Map<_SectorGridPoint, SectorTileRef> straightCenters = {};
    final Map<String, List<SectorTileRef>> connectionsByLabel = {};
    final Map<String, String> connectionDisplayLabel = {};

    for (int pageIdx = 0; pageIdx < sectorGrids.length; pageIdx++) {
      final grid = sectorGrids[pageIdx];
      for (final entry in grid.entries) {
        final ref = SectorTileRef(pageIdx, entry.key);
        final pt = TrackGeometry.parseKey(entry.key);
        final tile = entry.value;
        final segments = TrackGeometry.getSegments(pt.x, pt.y, tile);
        tileSegments[ref] = segments;

        if (tile.type == TileType.straight) {
          straightCenters[_SectorGridPoint(pageIdx, pt)] = ref;
        }

        if (tile.type == TileType.connection) {
          final trimmed = tile.label.trim();
          if (trimmed.isNotEmpty) {
            final norm = trimmed.toLowerCase();
            connectionsByLabel.putIfAbsent(norm, () => []).add(ref);
            connectionDisplayLabel.putIfAbsent(norm, () => trimmed);
          }
        }

        for (final seg in segments) {
          final refA = _EndpointRef(
            tileRef: ref,
            segment: seg,
            isEndA: true,
            point: seg.endA,
            outDir: seg.outDirA,
            inDir: TrackGeometry.oppositeDir(seg.outDirA),
            isTerminal: false,
          );
          final refB = _EndpointRef(
            tileRef: ref,
            segment: seg,
            isEndA: false,
            point: seg.endB,
            outDir: seg.outDirB,
            inDir: TrackGeometry.oppositeDir(seg.outDirB),
            isTerminal: seg.isTerminalB,
          );

          endpointIndex
              .putIfAbsent(_SectorGridPoint(pageIdx, seg.endA), () => [])
              .add(refA);
          endpointIndex
              .putIfAbsent(_SectorGridPoint(pageIdx, seg.endB), () => [])
              .add(refB);
        }
      }
    }

    // Only link unambiguous 1-to-1 connection pairs (exactly 2 tiles with same label).
    final Map<SectorTileRef, SectorTileRef> portalPartners = {};
    final Map<SectorTileRef, String> portalLabels = {};
    for (final entry in connectionsByLabel.entries) {
      if (entry.value.length == 2) {
        final a = entry.value[0];
        final b = entry.value[1];
        final label = connectionDisplayLabel[entry.key]!;
        portalPartners[a] = b;
        portalPartners[b] = a;
        portalLabels[a] = label;
        portalLabels[b] = label;
      }
    }

    // 2. Seed Dijkstra from every usable segment & direction on start.
    final List<_SearchNode> openList = [];
    final Map<String, int> bestCosts = {};
    final bool initialVia = via == null || start == via;

    for (final seg in tileSegments[start]!) {
      if (constraints.isSegmentBlocked(start, seg.segmentIndex)) continue;
      if (startTile.isSwitch &&
          seg.requiredSwitchState != null &&
          !constraints.isSwitchStateAllowed(start, seg.requiredSwitchState!)) {
        continue;
      }

      final switches = <SectorTileRef, int>{};
      int startCost = 0;
      if (startTile.isSwitch && seg.requiredSwitchState != null) {
        switches[start] = seg.requiredSwitchState!;
        if (seg.requiredSwitchState != startTile.switchState) {
          startCost += 1;
        }
      }

      // Leaving via endB (allowed for normal tiles AND linked connection portals)
      final bool canExitViaB =
          !seg.isTerminalB || portalPartners.containsKey(start);
      if (canExitViaB) {
        final visitId =
            '${start.id}|${seg.segmentIndex}|1|${initialVia ? 1 : 0}';
        openList.add(
          _SearchNode(
            tileRef: start,
            segment: seg,
            enteredViaEndA: true,
            visitedVia: initialVia,
            cost: startCost,
            path: [start],
            switches: switches,
            activeSegments: {
              start: {seg.segmentIndex},
            },
            travelDirections: {
              start: {seg.outDirB},
            },
            visitedSegmentStates: {visitId},
            usedConnections: const [],
          ),
        );
        bestCosts[visitId] = startCost;
      }

      // Leaving via endA (always open, including buffers & connections)
      final visitIdRev =
          '${start.id}|${seg.segmentIndex}|0|${initialVia ? 1 : 0}';
      openList.add(
        _SearchNode(
          tileRef: start,
          segment: seg,
          enteredViaEndA: false,
          visitedVia: initialVia,
          cost: startCost,
          path: [start],
          switches: Map<SectorTileRef, int>.from(switches),
          activeSegments: {
            start: {seg.segmentIndex},
          },
          travelDirections: {
            start: {seg.outDirA},
          },
          visitedSegmentStates: {visitIdRev},
          usedConnections: const [],
        ),
      );
      bestCosts[visitIdRev] = startCost;
    }

    // 3. Dijkstra search
    while (openList.isNotEmpty) {
      openList.sort((a, b) => a.cost.compareTo(b.cost));
      final current = openList.removeAt(0);

      if (current.tileRef == target && current.visitedVia) {
        return _buildMultiSectorResult(sectorGrids, current);
      }

      // Check portal transition when reaching the connector end (endB) of a linked connection tile.
      if (current.exitIsTerminal) {
        final partner = portalPartners[current.tileRef];
        if (partner != null) {
          final partnerSeg = tileSegments[partner]!.first;
          if (constraints.isSegmentBlocked(partner, partnerSeg.segmentIndex)) {
            continue;
          }
          final bool nextVisitedVia =
              current.visitedVia || (via != null && partner == via);
          // Entering partner via its portal end (endB -> enteredViaEndA = false)
          // so the next step naturally exits partner's open track end (endA).
          final String stateKey =
              '${partner.id}|${partnerSeg.segmentIndex}|0|${nextVisitedVia ? 1 : 0}';

          if (!current.visitedSegmentStates.contains(stateKey)) {
            final int newCost = current.cost + 2;
            if (newCost < (bestCosts[stateKey] ?? 999999999)) {
              bestCosts[stateKey] = newCost;

              final nextActiveSegments = <SectorTileRef, Set<int>>{
                for (final e in current.activeSegments.entries)
                  e.key: Set<int>.from(e.value),
              };
              nextActiveSegments
                  .putIfAbsent(partner, () => <int>{})
                  .add(partnerSeg.segmentIndex);

              final nextTravelDirs = <SectorTileRef, Set<int>>{
                for (final e in current.travelDirections.entries)
                  e.key: Set<int>.from(e.value),
              };
              nextTravelDirs
                  .putIfAbsent(partner, () => <int>{})
                  .add(partnerSeg.outDirA);

              final nextVisited = Set<String>.from(current.visitedSegmentStates)
                ..add(stateKey);

              final label = portalLabels[current.tileRef]!;
              final nextConns = List<String>.from(current.usedConnections);
              if (!nextConns.contains(label)) {
                nextConns.add(label);
              }

              openList.add(
                _SearchNode(
                  tileRef: partner,
                  segment: partnerSeg,
                  enteredViaEndA: false,
                  visitedVia: nextVisitedVia,
                  cost: newCost,
                  path: List<SectorTileRef>.from(current.path)..add(partner),
                  switches: Map<SectorTileRef, int>.from(current.switches),
                  activeSegments: nextActiveSegments,
                  travelDirections: nextTravelDirs,
                  visitedSegmentStates: nextVisited,
                  usedConnections: nextConns,
                ),
              );
            }
          }
        }
        continue;
      }

      final int pageIdx = current.tileRef.pageIndex;
      final exitPt = current.exitPoint;
      final outDir = current.exitOutDir;
      final sectorExitPt = _SectorGridPoint(pageIdx, exitPt);

      // Collect candidate transitions from exact endpoint matches within the same sector.
      final List<(_EndpointRef ref, int extraCost)> candidates = [];

      final exactRefs = endpointIndex[sectorExitPt];
      if (exactRefs != null) {
        for (final ref in exactRefs) {
          if (ref.tileRef == current.tileRef) continue;
          if (ref.isTerminal) continue;

          final int angleDiff = TrackGeometry.dirDist(outDir, ref.inDir);
          if (angleDiff > 1) continue; // Only 0° straight or 45° gentle curve

          candidates.add((ref, angleDiff == 0 ? 0 : 3));
        }
      }

      // Fallback: collinear half-tile overlap for manually placed straight tracks.
      final overlapRef = straightCenters[sectorExitPt];
      if (overlapRef != null && overlapRef != current.tileRef) {
        final overlapTile = tileAt(overlapRef)!;
        if (overlapTile.rotation % 4 == outDir % 4) {
          final seg = tileSegments[overlapRef]!.first;
          final bool enterEndA = seg.outDirB == outDir;
          candidates.add((
            _EndpointRef(
              tileRef: overlapRef,
              segment: seg,
              isEndA: enterEndA,
              point: exitPt,
              outDir: TrackGeometry.oppositeDir(outDir),
              inDir: outDir,
              isTerminal: false,
            ),
            6,
          ));
        }
      }

      for (final (ref, extraCost) in candidates) {
        final nextTile = tileAt(ref.tileRef)!;
        final nextSeg = ref.segment;

        // Interlocking & occupancy constraints check
        if (constraints.isSegmentBlocked(ref.tileRef, nextSeg.segmentIndex)) {
          continue;
        }

        // Check switch-state consistency (both within this route AND against locked routes).
        final nextSwitches = Map<SectorTileRef, int>.from(current.switches);
        int switchPreferenceCost = 0;
        if (nextTile.isSwitch && nextSeg.requiredSwitchState != null) {
          final reqState = nextSeg.requiredSwitchState!;
          if (!constraints.isSwitchStateAllowed(ref.tileRef, reqState)) {
            continue;
          }
          if (nextSwitches.containsKey(ref.tileRef) &&
              nextSwitches[ref.tileRef] != reqState) {
            continue;
          }
          nextSwitches[ref.tileRef] = reqState;
          if (ref.tileRef == target && reqState != nextTile.switchState) {
            switchPreferenceCost = 1;
          }
        }

        final bool nextVisitedVia =
            current.visitedVia || (via != null && ref.tileRef == via);
        final String stateKey =
            '${ref.tileRef.id}|${nextSeg.segmentIndex}|${ref.isEndA ? 1 : 0}|${nextVisitedVia ? 1 : 0}';

        if (current.visitedSegmentStates.contains(stateKey)) {
          continue;
        }

        final int newCost =
            current.cost + 10 + extraCost + switchPreferenceCost;

        if (newCost < (bestCosts[stateKey] ?? 999999999)) {
          bestCosts[stateKey] = newCost;

          final nextActiveSegments = <SectorTileRef, Set<int>>{
            for (final e in current.activeSegments.entries)
              e.key: Set<int>.from(e.value),
          };
          nextActiveSegments
              .putIfAbsent(ref.tileRef, () => <int>{})
              .add(nextSeg.segmentIndex);

          final nextTravelDirs = <SectorTileRef, Set<int>>{
            for (final e in current.travelDirections.entries)
              e.key: Set<int>.from(e.value),
          };
          final int dirOnNext = ref.isEndA ? nextSeg.outDirB : nextSeg.outDirA;
          nextTravelDirs.putIfAbsent(ref.tileRef, () => <int>{}).add(dirOnNext);

          final nextVisited = Set<String>.from(current.visitedSegmentStates)
            ..add(stateKey);

          openList.add(
            _SearchNode(
              tileRef: ref.tileRef,
              segment: nextSeg,
              enteredViaEndA: ref.isEndA,
              visitedVia: nextVisitedVia,
              cost: newCost,
              path: List<SectorTileRef>.from(current.path)..add(ref.tileRef),
              switches: nextSwitches,
              activeSegments: nextActiveSegments,
              travelDirections: nextTravelDirs,
              visitedSegmentStates: nextVisited,
              usedConnections: List<String>.from(current.usedConnections),
            ),
          );
        }
      }
    }

    return null;
  }

  static MultiSectorRouteResult _buildMultiSectorResult(
    List<Map<String, TrackTile>> sectorGrids,
    _SearchNode goal,
  ) {
    final activeRouteByPage = <int, Set<String>>{};
    for (final ref in goal.path) {
      activeRouteByPage.putIfAbsent(ref.pageIndex, () => <String>{}).add(
            ref.tileKey,
          );
    }

    final switchStatesByPage = <int, Map<String, int>>{};
    final actuatorStatesByPage = <int, Map<String, List<int>>>{};
    for (final entry in goal.switches.entries) {
      final pageIdx = entry.key.pageIndex;
      final key = entry.key.tileKey;
      switchStatesByPage.putIfAbsent(pageIdx, () => {})[key] = entry.value;
      final tile = sectorGrids[pageIdx][key];
      if (tile != null && tile.isSwitch) {
        actuatorStatesByPage.putIfAbsent(pageIdx, () => {})[key] =
            TrackTile.actuatorStatesFor(tile.type, entry.value);
      }
    }

    final activeSegmentsByPage = <int, Map<String, Set<int>>>{};
    for (final entry in goal.activeSegments.entries) {
      activeSegmentsByPage
          .putIfAbsent(entry.key.pageIndex, () => {})[entry.key.tileKey] =
          entry.value;
    }

    return MultiSectorRouteResult(
      path: goal.path,
      activeRouteByPage: activeRouteByPage,
      requiredSwitchStatesByPage: switchStatesByPage,
      requiredActuatorStatesByPage: actuatorStatesByPage,
      activeSegmentsByPage: activeSegmentsByPage,
      travelDirectionsByTile: goal.travelDirections,
      usedConnectionLabels: goal.usedConnections,
    );
  }

  /// Human-readable label for a switch state (used in UI status panel).
  static String describeSwitchState(TileType type, int state) {
    switch (type) {
      case TileType.switchLeft:
        return state == 0 ? 'Gerade (0)' : 'Abzweig Links (1)';
      case TileType.switchRight:
        return state == 0 ? 'Gerade (0)' : 'Abzweig Rechts (1)';
      case TileType.threeWay:
        if (state == 0) return 'Gerade (0, 0)';
        if (state == 1) return 'Links (1, 0)';
        return 'Rechts (0, 1)';
      case TileType.doubleSlip:
        if (state == 0) return 'Gerade / Kreuzung (0, 0)';
        if (state == 1) return 'Bogen 1 (1, 0)';
        if (state == 2) return 'Bogen 2 (0, 1)';
        return 'Parallelbetrieb / Flankenschutz (1, 1)';
      default:
        return 'Status $state';
    }
  }

  /// Human-readable per-actuator lines for a switch tile.
  static List<String> describeActuatorCommands(TrackTile tile, int state) {
    final states = TrackTile.actuatorStatesFor(tile.type, state);
    String portSuffix(int idx) {
      if (idx < tile.actuatorPorts.length &&
          tile.actuatorPorts[idx].isNotEmpty) {
        return ' [${tile.actuatorPorts[idx]}]';
      }
      return '';
    }

    switch (tile.type) {
      case TileType.doubleSlip:
        return [
          'Paar 1 / Zungen 1+2${portSuffix(0)}: ${states[0] == 0 ? 'Gerade (0)' : 'Abzweig (1)'}',
          'Paar 2 / Zungen 3+4${portSuffix(1)}: ${states[1] == 0 ? 'Gerade (0)' : 'Abzweig (1)'}',
        ];
      case TileType.threeWay:
        return [
          'Antrieb 1 (Links)${portSuffix(0)}: ${states[0] == 0 ? 'Gerade (0)' : 'Abzweig (1)'}',
          'Antrieb 2 (Rechts)${portSuffix(1)}: ${states[1] == 0 ? 'Gerade (0)' : 'Abzweig (1)'}',
        ];
      case TileType.switchLeft:
        return [
          'Antrieb 1${portSuffix(0)}: ${states[0] == 0 ? 'Gerade (0)' : 'Abzweig Links (1)'}',
        ];
      case TileType.switchRight:
        return [
          'Antrieb 1${portSuffix(0)}: ${states[0] == 0 ? 'Gerade (0)' : 'Abzweig Rechts (1)'}',
        ];
      default:
        return [];
    }
  }
}
