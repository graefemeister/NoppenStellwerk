import 'dart:async';
import 'package:flutter/foundation.dart';
import '../hardware/hardware_backend.dart';
import '../models/active_route.dart';
import '../models/track_layout.dart';
import '../models/track_tile.dart';
import 'pathfinding_service.dart';

/// UI-independent interlocking controller (Stellwerkslogik).
///
/// Manages:
/// - Multiple simultaneous, conflict-free routes across sectors
/// - Route reservation & switch locking (including parallel DKW curves)
/// - Track occupancy states (`free`, `occupied`, `unknown` with manual override)
/// - Directional signals (`Hp0` / `Hp1`, prepared for `Hp2`) with automatic Haltfall
/// - Hardware command dispatch through [ActuatorBackend] & [OccupancySensorBackend]
class InterlockingController extends ChangeNotifier {
  TrackLayout _layout;
  final ActuatorBackend hardwareBackend;
  final OccupancySensorBackend? sensorBackend;
  final void Function(TrackLayout layout)? onLayoutChanged;

  StreamSubscription<OccupancySensorEvent>? _sensorSubscription;
  int _routeCounter = 0;

  final List<ActiveRoute> _activeRoutes = [];
  ActiveRoute? _pendingRoute;
  final Map<String, OccupancyState> _sectionStates = {};
  final Map<String, SignalAspect> _signalAspects = {};

  InterlockingController({
    required TrackLayout layout,
    required this.hardwareBackend,
    this.sensorBackend,
    this.onLayoutChanged,
  }) : _layout = layout.copy() {
    _syncRuntimeMapsWithLayout();
    if (sensorBackend != null) {
      _sensorSubscription = sensorBackend!.events.listen(_handleSensorEvent);
    }
  }

  TrackLayout get layout => _layout;
  List<ActiveRoute> get activeRoutes => List.unmodifiable(_activeRoutes);
  ActiveRoute? get pendingRoute => _pendingRoute;
  bool get hasActiveRoutes => _activeRoutes.isNotEmpty;
  bool get hasPendingRoute => _pendingRoute != null;
  bool get hasAnyRouteOrPreview => _activeRoutes.isNotEmpty || _pendingRoute != null;

  OccupancyState sectionState(String sectionId) =>
      _sectionStates[sectionId] ?? OccupancyState.free;

  SignalAspect signalAspect(String signalId) =>
      _signalAspects[signalId] ?? SignalAspect.hp0;

  void _syncRuntimeMapsWithLayout() {
    final validSectionIds = _layout.sections.map((s) => s.id).toSet();
    _sectionStates.removeWhere((id, _) => !validSectionIds.contains(id));
    for (final sec in _layout.sections) {
      _sectionStates.putIfAbsent(
        sec.id,
        () => sec.sensorId.trim().isEmpty
            ? OccupancyState.free
            : OccupancyState.unknown,
      );
    }

    final validSignalIds = _layout.signals.map((s) => s.id).toSet();
    _signalAspects.removeWhere((id, _) => !validSignalIds.contains(id));
    for (final sig in _layout.signals) {
      _signalAspects.putIfAbsent(sig.id, () => SignalAspect.hp0);
    }
  }

  /// Replaces the layout (e.g. after returning from Editor or Import).
  /// Clears active/pending routes safely since topology may have changed.
  void updateLayout(TrackLayout nextLayout, {bool persist = true}) {
    _layout = nextLayout.copy();
    _activeRoutes.clear();
    _pendingRoute = null;
    _syncRuntimeMapsWithLayout();
    for (final sig in _layout.signals) {
      _signalAspects[sig.id] = SignalAspect.hp0;
    }
    if (persist) {
      onLayoutChanged?.call(_layout.copy());
    }
    notifyListeners();
  }

  /// Checks whether [ref] is currently locked by any active route.
  bool isSwitchLocked(SectorTileRef ref) {
    return _activeRoutes.any((r) => r.locksSwitch(ref));
  }

  /// Returns the names of active routes locking [ref].
  List<String> lockingRouteNames(SectorTileRef ref) {
    return _activeRoutes
        .where((r) => r.locksSwitch(ref))
        .map((r) => r.displayName)
        .toList();
  }

  /// Builds current interlocking & occupancy constraints from all active routes
  /// and all [OccupancyState.occupied] sections.
  RouteConstraints buildCurrentConstraints() {
    final blockedTiles = <SectorTileRef>{};
    final blockedSegments = <SectorTileRef, Set<int>>{};
    final lockedSwitches = <SectorTileRef, int>{};

    // 1. Occupied track sections strictly block routes.
    for (final sec in _layout.sections) {
      if (sectionState(sec.id) == OccupancyState.occupied) {
        blockedTiles.addAll(sec.tiles);
      }
    }

    // 2. Active routes reserve their segments & lock their switches.
    for (final active in _activeRoutes) {
      active.route.activeSegmentsByPage.forEach((pageIdx, segMap) {
        segMap.forEach((tileKey, usedSegs) {
          final ref = SectorTileRef(pageIdx, tileKey);
          final tile = _layout.tileAt(ref);
          final reserved = blockedSegments.putIfAbsent(ref, () => <int>{});

          if (tile != null && tile.type == TileType.doubleSlip) {
            // DKW parallel operation:
            // - Straight crossing segments (0: W<->E, 1: N<->S) physically
            //   intersect each other and conflict with curved paths -> block all.
            // - Curved segments (2: W<->S, 3: E<->N) are parallel to each other:
            //   reserving 2 blocks {0, 1, 2} leaving 3 free for a parallel route!
            if (usedSegs.contains(0) || usedSegs.contains(1)) {
              reserved.addAll(const {0, 1, 2, 3});
            } else {
              reserved.addAll(const {0, 1});
              reserved.addAll(usedSegs);
            }
          } else {
            // All other tiles (including plain crossings where 0 & 1 intersect)
            // are reserved as a whole.
            reserved.addAll(const {0, 1, 2, 3});
          }
        });
      });

      active.route.requiredSwitchStatesByPage.forEach((pageIdx, swMap) {
        swMap.forEach((tileKey, reqState) {
          lockedSwitches[SectorTileRef(pageIdx, tileKey)] = reqState;
        });
      });
    }

    return RouteConstraints(
      blockedTiles: blockedTiles,
      blockedSegments: blockedSegments,
      lockedSwitchStates: lockedSwitches,
    );
  }

  /// Calculates a route preview (does NOT switch hardware or lock yet).
  InterlockingActionResult previewRoute(
    SectorTileRef start,
    SectorTileRef target, {
    SectorTileRef? via,
  }) {
    // Immediate clear error if start/target/via itself is in an occupied section.
    for (final endpoint in [start, target, ?via]) {
      for (final sec in _layout.sectionsForTile(endpoint)) {
        if (sectionState(sec.id) == OccupancyState.occupied) {
          return InterlockingActionResult.rejected(
            'Abschnitt "${sec.name}" ist belegt!',
          );
        }
      }
    }

    final constraints = buildCurrentConstraints();
    final grids = _layout.sectorGrids;
    final result = PathfindingService.findMultiSectorRoute(
      grids,
      start,
      target,
      via: via,
      constraints: constraints,
    );

    if (result == null) {
      // Distinguish interlocking/occupancy block vs topology/connection error.
      final unconstrained = PathfindingService.findMultiSectorRoute(
        grids,
        start,
        target,
        via: via,
      );
      if (unconstrained != null) {
        return InterlockingActionResult.rejected(
          'Fahrweg durch aktive Fahrstraße verriegelt oder Abschnitt belegt!',
        );
      }

      if (start.pageIndex != target.pageIndex ||
          (via != null && via.pageIndex != start.pageIndex)) {
        final ambiguous =
            PathfindingService.findAmbiguousConnectionLabels(grids);
        if (ambiguous.isNotEmpty) {
          return InterlockingActionResult.rejected(
            'Anschluss-Label mehrdeutig (${ambiguous.join(", ")}) – jedes Label darf nur 2× vorkommen!',
          );
        }
        if (PathfindingService.countLinkedConnectionPairs(grids) == 0) {
          return InterlockingActionResult.rejected(
            'Kein Übergang zwischen Sektoren! Beschrifte zwei Anschlüsse mit demselben Label (z. B. A1).',
          );
        }
      }
      return InterlockingActionResult.rejected(
        'Kein physikalischer Weg gefunden!',
      );
    }

    // Collect sections with `unknown` occupancy along the route (warning only,
    // NEVER alters occupancy state!).
    final unknownNames = <String>[];
    final seenSectionIds = <String>{};
    for (final ref in result.path) {
      for (final sec in _layout.sectionsForTile(ref)) {
        if (seenSectionIds.add(sec.id) &&
            sectionState(sec.id) == OccupancyState.unknown) {
          unknownNames.add(sec.name);
        }
      }
    }

    // Determine directional signals controlled by this route.
    final bool hasDivergingBranch = _routeHasDivergingSwitch(result);
    final controlledSignals = <String, SignalAspect>{};
    for (final sig in _layout.signals) {
      final dirsOnTile = result.travelDirectionsByTile[sig.tileRef];
      if (dirsOnTile != null && dirsOnTile.contains(sig.travelDir)) {
        // Avoid setting a signal that sits strictly on the final target tile
        // pointing OUT of the route; signals at start or intermediate tiles apply.
        if (sig.tileRef != target || result.path.length == 1) {
          controlledSignals[sig.id] = (sig.supportsHp2 && hasDivergingBranch)
              ? SignalAspect.hp2
              : SignalAspect.hp1;
        }
      }
    }

    _routeCounter++;
    final preview = ActiveRoute(
      id: 'route_$_routeCounter',
      displayName: _buildRouteName(start, target),
      start: start,
      target: target,
      via: via,
      route: result,
      unknownOccupancySectionNames: unknownNames,
      controlledSignals: controlledSignals,
    );

    _pendingRoute = preview;
    notifyListeners();
    return InterlockingActionResult.ok(route: preview);
  }

  void cancelPendingRoute() {
    if (_pendingRoute != null) {
      _pendingRoute = null;
      notifyListeners();
    }
  }

  /// Confirms the pending route preview, locks its elements, switches all
  /// affected turnouts & signals via [hardwareBackend], and persists the layout.
  Future<InterlockingActionResult> confirmPendingRoute({
    bool confirmUnknownOccupancy = false,
  }) async {
    final pending = _pendingRoute;
    if (pending == null) {
      return InterlockingActionResult.rejected('Keine Fahrstraßen-Vorschau aktiv.');
    }

    if (pending.hasUnknownOccupancyWarning && !confirmUnknownOccupancy) {
      return InterlockingActionResult.rejected(
        'Ausdrückliche Bestätigung für Abschnitte mit unbekannter Belegung erforderlich (${pending.unknownOccupancySectionNames.join(", ")}).',
      );
    }

    // Re-validate against current constraints in case occupancy/locks changed
    // while the confirmation prompt was open.
    final constraints = buildCurrentConstraints();
    for (final ref in pending.route.path) {
      if (constraints.isTileBlocked(ref)) {
        _pendingRoute = null;
        notifyListeners();
        return InterlockingActionResult.rejected(
          'Fahrstraße konnte nicht gestellt werden: Gleisabschnitt wurde inzwischen belegt!',
        );
      }
      final segs = pending.reservedSegmentsAt(ref) ?? const <int>{};
      for (final seg in segs) {
        if (constraints.isSegmentBlocked(ref, seg)) {
          _pendingRoute = null;
          notifyListeners();
          return InterlockingActionResult.rejected(
            'Fahrstraße konnte nicht gestellt werden: Gleisabschnitt inzwischen verriegelt!',
          );
        }
      }
    }

    // 1. Update switch states across all sectors & build hardware commands.
    final actuatorCommands = <ActuatorCommand>[];
    pending.route.requiredSwitchStatesByPage.forEach((pageIdx, switchMap) {
      if (pageIdx < 0 || pageIdx >= _layout.sectors.length) return;
      final grid = _layout.sectors[pageIdx].grid;
      switchMap.forEach((tileKey, newState) {
        final tile = grid[tileKey];
        if (tile == null) return;
        tile.switchState = newState;

        final states = TrackTile.actuatorStatesFor(tile.type, newState);
        for (int i = 0; i < states.length; i++) {
          final port =
              i < tile.actuatorPorts.length ? tile.actuatorPorts[i] : '';
          actuatorCommands.add(
            ActuatorCommand(
              tileRef: SectorTileRef(pageIdx, tileKey),
              actuatorIndex: i,
              port: port,
              state: states[i],
              description: tile.label.isNotEmpty
                  ? '${tile.label} (A${i + 1})'
                  : '${tile.type.name} [$tileKey] (A${i + 1})',
            ),
          );
        }
      });
    });

    // 2. Set linked signals to Hp1 (or Hp2).
    final signalCommands = <SignalCommand>[];
    pending.controlledSignals.forEach((sigId, aspect) {
      _signalAspects[sigId] = aspect;
      final sig = _findSignalById(sigId);
      if (sig != null) {
        signalCommands.add(
          SignalCommand(
            signalId: sig.id,
            port: sig.actuatorPort,
            aspect: aspect,
            description: sig.label.isNotEmpty ? sig.label : sig.id,
          ),
        );
      }
    });

    _activeRoutes.add(pending);
    _pendingRoute = null;

    await hardwareBackend.sendActuatorCommands(actuatorCommands);
    await hardwareBackend.sendSignalCommands(signalCommands);

    onLayoutChanged?.call(_layout.copy());
    notifyListeners();
    return InterlockingActionResult.ok(route: pending);
  }

  /// Releases a single active route, unlocking its switches/tiles and dropping
  /// its controlled signals back to Hp0.
  Future<void> releaseRoute(String routeId) async {
    final idx = _activeRoutes.indexWhere((r) => r.id == routeId);
    if (idx == -1) return;
    final removed = _activeRoutes.removeAt(idx);

    final signalCommands = <SignalCommand>[];
    for (final sigId in removed.controlledSignals.keys) {
      final stillControlled =
          _activeRoutes.any((r) => r.controlledSignals.containsKey(sigId));
      if (!stillControlled && _signalAspects[sigId] != SignalAspect.hp0) {
        _signalAspects[sigId] = SignalAspect.hp0;
        final sig = _findSignalById(sigId);
        if (sig != null) {
          signalCommands.add(
            SignalCommand(
              signalId: sig.id,
              port: sig.actuatorPort,
              aspect: SignalAspect.hp0,
              description: sig.label.isNotEmpty ? sig.label : sig.id,
            ),
          );
        }
      }
    }

    if (signalCommands.isNotEmpty) {
      await hardwareBackend.sendSignalCommands(signalCommands);
    }
    notifyListeners();
  }

  /// Releases all active routes and drops all signals back to Hp0.
  Future<void> releaseAllRoutes() async {
    final ids = _activeRoutes.map((r) => r.id).toList();
    for (final id in ids) {
      await releaseRoute(id);
    }
  }

  /// Manually cycles a switch state if it is NOT locked by any active route.
  Future<InterlockingActionResult> toggleSwitchManual(SectorTileRef ref) async {
    final tile = _layout.tileAt(ref);
    if (tile == null || !tile.isSwitch) {
      return InterlockingActionResult.rejected('Keine Weiche an dieser Position.');
    }

    if (isSwitchLocked(ref)) {
      final names = lockingRouteNames(ref).join(', ');
      return InterlockingActionResult.rejected(
        'Weiche ist verriegelt durch: $names',
      );
    }

    final int maxStates = tile.type == TileType.threeWay
        ? 3
        : (tile.type == TileType.doubleSlip ? 4 : 2);
    final int nextState = (tile.switchState + 1) % maxStates;
    tile.switchState = nextState;

    final states = TrackTile.actuatorStatesFor(tile.type, nextState);
    final commands = <ActuatorCommand>[];
    for (int i = 0; i < states.length; i++) {
      final port = i < tile.actuatorPorts.length ? tile.actuatorPorts[i] : '';
      commands.add(
        ActuatorCommand(
          tileRef: ref,
          actuatorIndex: i,
          port: port,
          state: states[i],
          description: tile.label.isNotEmpty
              ? '${tile.label} (A${i + 1})'
              : '${tile.type.name} [${ref.tileKey}] (A${i + 1})',
        ),
      );
    }

    await hardwareBackend.sendActuatorCommands(commands);
    onLayoutChanged?.call(_layout.copy());
    notifyListeners();
    return InterlockingActionResult.ok();
  }

  /// Manually sets a signal to [aspect].
  /// Dropping to [SignalAspect.hp0] is always allowed (safety).
  /// Setting [SignalAspect.hp1]/[SignalAspect.hp2] is blocked if the linked
  /// monitored section is currently [OccupancyState.occupied].
  Future<InterlockingActionResult> setSignalAspectManual(
    String signalId,
    SignalAspect aspect,
  ) async {
    final sig = _findSignalById(signalId);
    if (sig == null) {
      return InterlockingActionResult.rejected('Signal nicht gefunden.');
    }

    if (aspect == SignalAspect.hp2 && !sig.supportsHp2) {
      return InterlockingActionResult.rejected(
        'Signal "${sig.label.isNotEmpty ? sig.label : sig.id}" unterstützt kein Hp2.',
      );
    }

    if (aspect != SignalAspect.hp0 && sig.sectionId != null) {
      if (sectionState(sig.sectionId!) == OccupancyState.occupied) {
        final secName = _layout.sections
            .where((s) => s.id == sig.sectionId)
            .map((s) => s.name)
            .firstOrNull;
        return InterlockingActionResult.rejected(
          'Signal gesperrt: Abschnitt "${secName ?? sig.sectionId}" ist belegt!',
        );
      }
    }

    _signalAspects[signalId] = aspect;
    await hardwareBackend.sendSignalCommands([
      SignalCommand(
        signalId: sig.id,
        port: sig.actuatorPort,
        aspect: aspect,
        description: sig.label.isNotEmpty ? sig.label : sig.id,
      ),
    ]);
    notifyListeners();
    return InterlockingActionResult.ok();
  }

  /// Manually cycles a signal: `Hp0 -> Hp1 -> (Hp2 ->) Hp0`.
  Future<InterlockingActionResult> toggleSignalManual(String signalId) async {
    final sig = _findSignalById(signalId);
    if (sig == null) {
      return InterlockingActionResult.rejected('Signal nicht gefunden.');
    }
    final current = signalAspect(signalId);
    SignalAspect next;
    if (current == SignalAspect.hp0) {
      next = SignalAspect.hp1;
    } else if (current == SignalAspect.hp1 && sig.supportsHp2) {
      next = SignalAspect.hp2;
    } else {
      next = SignalAspect.hp0;
    }
    return setSignalAspectManual(signalId, next);
  }

  /// Updates actuator ports on a switch tile (Config mode).
  void updateTileActuatorPorts(SectorTileRef ref, List<String> ports) {
    final tile = _layout.tileAt(ref);
    if (tile == null) return;
    tile.actuatorPorts = List<String>.from(ports);
    onLayoutChanged?.call(_layout.copy());
    notifyListeners();
  }

  /// Updates the hardware actuator port of a signal (Config mode).
  void updateSignalHardwarePort(String signalId, String port) {
    final sig = _findSignalById(signalId);
    if (sig == null) return;
    sig.actuatorPort = port.trim();
    onLayoutChanged?.call(_layout.copy());
    notifyListeners();
  }

  /// Updates the hardware sensor ID of a monitored track section (Config mode).
  void updateSectionSensorId(String sectionId, String sensorId) {
    for (final sec in _layout.sections) {
      if (sec.id == sectionId) {
        sec.sensorId = sensorId.trim();
        onLayoutChanged?.call(_layout.copy());
        notifyListeners();
        return;
      }
    }
  }

  /// Sets the occupancy state of a monitored section (manual or via sensor).
  /// Triggers automatic Haltfall (Hp0) on linked signals when [state] becomes `occupied`.
  Future<void> setSectionOccupancy(
    String sectionId,
    OccupancyState state,
  ) async {
    final secIdx = _layout.sections.indexWhere((s) => s.id == sectionId);
    if (secIdx == -1) return;
    final sec = _layout.sections[secIdx];

    _sectionStates[sectionId] = state;

    if (state == OccupancyState.occupied) {
      // Cancel pending preview if it crosses this newly occupied section.
      if (_pendingRoute != null &&
          _pendingRoute!.route.path.any((ref) => sec.tiles.contains(ref))) {
        _pendingRoute = null;
      }

      // Automatic Haltfall for signals protecting this section.
      final signalCommands = <SignalCommand>[];
      for (final sig in _layout.signals) {
        final bool linked =
            sig.sectionId == sectionId || sec.tiles.contains(sig.tileRef);
        if (linked && _signalAspects[sig.id] != SignalAspect.hp0) {
          _signalAspects[sig.id] = SignalAspect.hp0;
          signalCommands.add(
            SignalCommand(
              signalId: sig.id,
              port: sig.actuatorPort,
              aspect: SignalAspect.hp0,
              description: sig.label.isNotEmpty ? sig.label : sig.id,
            ),
          );
        }
      }
      if (signalCommands.isNotEmpty) {
        await hardwareBackend.sendSignalCommands(signalCommands);
      }
    }

    notifyListeners();
  }

  void _handleSensorEvent(OccupancySensorEvent event) {
    for (final sec in _layout.sections) {
      if (sec.sensorId.trim().isNotEmpty &&
          sec.sensorId.trim().toLowerCase() ==
              event.sensorId.trim().toLowerCase()) {
        setSectionOccupancy(sec.id, event.state);
      }
    }
  }

  // --- Aggregated view helpers for TrackPainter ---

  Set<String> activeRouteTilesOnPage(int pageIndex) {
    final tiles = <String>{};
    for (final r in _activeRoutes) {
      tiles.addAll(r.route.activeRouteByPage[pageIndex] ?? const {});
    }
    if (_pendingRoute != null) {
      tiles.addAll(_pendingRoute!.route.activeRouteByPage[pageIndex] ?? const {});
    }
    return tiles;
  }

  Map<String, int> effectiveSwitchStatesOnPage(int pageIndex) {
    final states = <String, int>{};
    for (final r in _activeRoutes) {
      states.addAll(r.route.requiredSwitchStatesByPage[pageIndex] ?? const {});
    }
    if (_pendingRoute != null) {
      states.addAll(
        _pendingRoute!.route.requiredSwitchStatesByPage[pageIndex] ?? const {},
      );
    }
    return states;
  }

  Map<String, Set<int>> activeSegmentsOnPage(int pageIndex) {
    final segs = <String, Set<int>>{};
    void merge(Map<String, Set<int>>? source) {
      if (source == null) return;
      source.forEach((key, value) {
        segs.putIfAbsent(key, () => <int>{}).addAll(value);
      });
    }

    for (final r in _activeRoutes) {
      merge(r.route.activeSegmentsByPage[pageIndex]);
    }
    if (_pendingRoute != null) {
      merge(_pendingRoute!.route.activeSegmentsByPage[pageIndex]);
    }
    return segs;
  }

  Set<String> lockedSwitchKeysOnPage(int pageIndex) {
    final locked = <String>{};
    for (final r in _activeRoutes) {
      final swMap = r.route.requiredSwitchStatesByPage[pageIndex];
      if (swMap != null) locked.addAll(swMap.keys);
    }
    return locked;
  }

  /// Effective occupancy per tile on [pageIndex] (priority: occupied > unknown > free).
  Map<String, OccupancyState> tileOccupancyOnPage(int pageIndex) {
    final result = <String, OccupancyState>{};
    for (final sec in _layout.sections) {
      final state = sectionState(sec.id);
      for (final ref in sec.tiles) {
        if (ref.pageIndex != pageIndex) continue;
        final existing = result[ref.tileKey];
        if (existing == null ||
            state == OccupancyState.occupied ||
            (state == OccupancyState.unknown &&
                existing == OccupancyState.free)) {
          result[ref.tileKey] = state;
        }
      }
    }
    return result;
  }

  List<TrackSignal> signalsOnPage(int pageIndex) {
    return _layout.signals
        .where((s) => s.tileRef.pageIndex == pageIndex)
        .toList();
  }

  Map<String, SignalAspect> get allSignalAspects =>
      Map.unmodifiable(_signalAspects);

  bool _routeHasDivergingSwitch(MultiSectorRouteResult result) {
    for (final entry in result.requiredSwitchStatesByPage.entries) {
      final pageIdx = entry.key;
      if (pageIdx < 0 || pageIdx >= _layout.sectors.length) continue;
      final grid = _layout.sectors[pageIdx].grid;
      for (final sw in entry.value.entries) {
        final tile = grid[sw.key];
        if (tile == null) continue;
        if (tile.type == TileType.doubleSlip) {
          if (sw.value != 0) return true;
        } else if (sw.value != 0) {
          return true;
        }
      }
    }
    return false;
  }

  TrackSignal? _findSignalById(String id) {
    for (final s in _layout.signals) {
      if (s.id == id) return s;
    }
    return null;
  }

  String _buildRouteName(SectorTileRef start, SectorTileRef target) {
    String labelFor(SectorTileRef ref) {
      final tile = _layout.tileAt(ref);
      if (tile != null && tile.label.isNotEmpty) return tile.label;
      final sectorName = (ref.pageIndex >= 0 && ref.pageIndex < _layout.sectors.length)
          ? _layout.sectors[ref.pageIndex].name
          : 'S${ref.pageIndex + 1}';
      return '$sectorName [${ref.tileKey}]';
    }

    return '${labelFor(start)} → ${labelFor(target)}';
  }

  @override
  void dispose() {
    _sensorSubscription?.cancel();
    super.dispose();
  }
}
