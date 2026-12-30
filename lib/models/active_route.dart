import '../services/pathfinding_service.dart';
import 'track_layout.dart';

/// A confirmed or previewed route (Fahrstraße) managed by the interlocking system.
class ActiveRoute {
  final String id;
  final String displayName;
  final SectorTileRef start;
  final SectorTileRef target;
  final SectorTileRef? via;
  final MultiSectorRouteResult route;

  /// Sections whose occupancy was [OccupancyState.unknown] when this route was
  /// computed (requires explicit manual confirmation without mutating state).
  final List<String> unknownOccupancySectionNames;

  /// Signals controlled by this route (id -> target aspect when route is active).
  final Map<String, SignalAspect> controlledSignals;

  final DateTime createdAt;

  ActiveRoute({
    required this.id,
    required this.displayName,
    required this.start,
    required this.target,
    this.via,
    required this.route,
    this.unknownOccupancySectionNames = const [],
    this.controlledSignals = const {},
    DateTime? createdAt,
  }) : createdAt = createdAt ?? DateTime.now();

  bool get hasUnknownOccupancyWarning => unknownOccupancySectionNames.isNotEmpty;

  /// Returns the set of tile segments that this route physically reserves on
  /// [ref], used for interlocking conflict detection.
  ///
  /// For a DKW (`doubleSlip`), parallel curved paths (segment 2 `W<->S` and
  /// segment 3 `E<->N`) do NOT conflict with each other, whereas straight
  /// crossing paths (0 and 1) block the entire diamond.
  Set<int>? reservedSegmentsAt(SectorTileRef ref) {
    return route.activeSegmentsByPage[ref.pageIndex]?[ref.tileKey];
  }

  bool usesTile(SectorTileRef ref) {
    return route.activeRouteByPage[ref.pageIndex]?.contains(ref.tileKey) == true;
  }

  bool locksSwitch(SectorTileRef ref) {
    return route.requiredSwitchStatesByPage[ref.pageIndex]
            ?.containsKey(ref.tileKey) ==
        true;
  }
}

/// Result of attempting to preview, confirm, or manually operate an element.
class InterlockingActionResult {
  final bool success;
  final String? errorMessage;
  final ActiveRoute? route;

  const InterlockingActionResult._({
    required this.success,
    this.errorMessage,
    this.route,
  });

  factory InterlockingActionResult.ok({ActiveRoute? route}) =>
      InterlockingActionResult._(success: true, route: route);

  factory InterlockingActionResult.rejected(String message) =>
      InterlockingActionResult._(success: false, errorMessage: message);
}
