import 'dart:math' as math;
import 'dart:ui';
import '../models/track_layout.dart';
import '../models/track_tile.dart';

/// Exact integer point on the editor/stellwerk snap grid.
/// Pixel position is `(x * snapSize, y * snapSize)`.
class GridPoint {
  final int x;
  final int y;

  const GridPoint(this.x, this.y);

  GridPoint operator +(GridPoint other) => GridPoint(x + other.x, y + other.y);

  Offset toOffset(double snapSize) => Offset(x * snapSize, y * snapSize);

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is GridPoint && x == other.x && y == other.y;

  @override
  int get hashCode => Object.hash(x, y);

  @override
  String toString() => '$x,$y';
}

/// A single physical rail segment inside a [TrackTile].
///
/// [endA] and [endB] are exact integer snap-grid coordinates matching
/// `TrackPainter._drawGeometry`.
/// [outDirA] is the outward travel direction (0..7) when leaving the tile
/// through [endA]; [outDirB] is the outward travel direction when leaving
/// through [endB].
class TrackSegment {
  final int segmentIndex;
  final GridPoint endA;
  final int outDirA;
  final GridPoint endB;
  final int outDirB;
  final int? requiredSwitchState;
  final bool isTerminalB;

  const TrackSegment({
    required this.segmentIndex,
    required this.endA,
    required this.outDirA,
    required this.endB,
    required this.outDirB,
    this.requiredSwitchState,
    this.isTerminalB = false,
  });
}

class TrackGeometry {
  static const List<GridPoint> _dirVectors = [
    GridPoint(1, 0), // 0: E
    GridPoint(1, 1), // 1: SE
    GridPoint(0, 1), // 2: S
    GridPoint(-1, 1), // 3: SW
    GridPoint(-1, 0), // 4: W
    GridPoint(-1, -1), // 5: NW
    GridPoint(0, -1), // 6: N
    GridPoint(1, -1), // 7: NE
  ];

  static GridPoint dirVector(int dir) => _dirVectors[(dir % 8 + 8) % 8];

  static int oppositeDir(int dir) => (dir + 4) % 8;

  static int dirDist(int a, int b) {
    final int d = ((a - b) % 8 + 8) % 8;
    return d > 4 ? 8 - d : d;
  }

  static GridPoint parseKey(String key) {
    final parts = key.split(',');
    return GridPoint(int.parse(parts[0]), int.parse(parts[1]));
  }

  /// Returns all physical rail segments of [tile] placed at snap coordinate ([x], [y]).
  /// Matches the exact pixel coordinates drawn by `TrackPainter._drawGeometry`.
  static List<TrackSegment> getSegments(int x, int y, TrackTile tile) {
    final center = GridPoint(x, y);
    final int r = ((tile.rotation % 8) + 8) % 8;

    GridPoint at(int relDir) => center + dirVector(r + relDir);
    int dir(int relDir) => (r + relDir) % 8;

    switch (tile.type) {
      case TileType.straight:
        return [
          TrackSegment(
            segmentIndex: 0,
            endA: at(4),
            outDirA: dir(4),
            endB: at(0),
            outDirB: dir(0),
          ),
        ];

      case TileType.halfStraight:
        return [
          TrackSegment(
            segmentIndex: 0,
            endA: at(4),
            outDirA: dir(4),
            endB: center,
            outDirB: dir(0),
          ),
        ];

      case TileType.crossing:
        return [
          TrackSegment(
            segmentIndex: 0,
            endA: at(4),
            outDirA: dir(4),
            endB: at(0),
            outDirB: dir(0),
          ),
          TrackSegment(
            segmentIndex: 1,
            endA: at(6),
            outDirA: dir(6),
            endB: at(2),
            outDirB: dir(2),
          ),
        ];

      case TileType.switchLeft:
        return [
          TrackSegment(
            segmentIndex: 0,
            endA: at(4),
            outDirA: dir(4),
            endB: at(0),
            outDirB: dir(0),
            requiredSwitchState: 0,
          ),
          TrackSegment(
            segmentIndex: 1,
            endA: at(4),
            outDirA: dir(4),
            endB: at(6),
            outDirB: dir(7),
            requiredSwitchState: 1,
          ),
        ];

      case TileType.switchRight:
        return [
          TrackSegment(
            segmentIndex: 0,
            endA: at(4),
            outDirA: dir(4),
            endB: at(0),
            outDirB: dir(0),
            requiredSwitchState: 0,
          ),
          TrackSegment(
            segmentIndex: 1,
            endA: at(4),
            outDirA: dir(4),
            endB: at(2),
            outDirB: dir(1),
            requiredSwitchState: 1,
          ),
        ];

      case TileType.threeWay:
        return [
          TrackSegment(
            segmentIndex: 0,
            endA: at(4),
            outDirA: dir(4),
            endB: at(0),
            outDirB: dir(0),
            requiredSwitchState: 0,
          ),
          TrackSegment(
            segmentIndex: 1,
            endA: at(4),
            outDirA: dir(4),
            endB: at(6),
            outDirB: dir(7),
            requiredSwitchState: 1,
          ),
          TrackSegment(
            segmentIndex: 2,
            endA: at(4),
            outDirA: dir(4),
            endB: at(2),
            outDirB: dir(1),
            requiredSwitchState: 2,
          ),
        ];

      case TileType.doubleSlip:
        // 2 gekoppelte Weichenpaare (je 2 Zungen pro Antrieb = 4 Weichen):
        // state 0 = (0, 0): Beide Paare Gerade -> W<->E und N<->S (alle 4 Zungen Gerade)
        // state 3 = (1, 1): Beide Paare Abzweig -> W<->S und E<->N (Parallelbetrieb & Flankenschutz)
        return [
          TrackSegment(
            segmentIndex: 0,
            endA: at(4),
            outDirA: dir(4),
            endB: at(0),
            outDirB: dir(0),
            requiredSwitchState: 0,
          ),
          TrackSegment(
            segmentIndex: 1,
            endA: at(6),
            outDirA: dir(6),
            endB: at(2),
            outDirB: dir(2),
            requiredSwitchState: 0,
          ),
          TrackSegment(
            segmentIndex: 2,
            endA: at(4),
            outDirA: dir(4),
            endB: at(2),
            outDirB: dir(2),
            requiredSwitchState: 3,
          ),
          TrackSegment(
            segmentIndex: 3,
            endA: at(0),
            outDirA: dir(0),
            endB: at(6),
            outDirB: dir(6),
            requiredSwitchState: 3,
          ),
        ];

      case TileType.buffer:
      case TileType.connection:
        return [
          TrackSegment(
            segmentIndex: 0,
            endA: at(4),
            outDirA: dir(4),
            endB: center,
            outDirB: dir(0),
            isTerminalB: true,
          ),
        ];
    }
  }

  /// Finds the tile closest to [localPos] (in canvas pixels) within [maxDistance].
  /// Measures exact distance to the drawn rail segments so tapping anywhere on
  /// a tile reliably selects it instead of missing between tile centers.
  static String? findTileAt(
    Offset localPos,
    Map<String, TrackTile> grid,
    double snapSize, {
    double? maxDistance,
  }) {
    if (grid.isEmpty) return null;
    final double threshold = maxDistance ?? (snapSize * 0.7);

    String? bestKey;
    double bestSegDist = double.infinity;
    double bestCenterDist = double.infinity;

    for (final entry in grid.entries) {
      final centerGrid = parseKey(entry.key);
      final centerPx = centerGrid.toOffset(snapSize);
      final double centerDist = (localPos - centerPx).distance;

      // Quick bounding rejection (max tile radius is ~1.5 * sqrt(2) * snapSize)
      if (centerDist > snapSize * 2.5 + threshold) continue;

      final segments = getSegments(centerGrid.x, centerGrid.y, entry.value);
      double minTileDist = double.infinity;
      for (final seg in segments) {
        final d = _pointToSegmentDistance(
          localPos,
          seg.endA.toOffset(snapSize),
          seg.endB.toOffset(snapSize),
        );
        if (d < minTileDist) minTileDist = d;
      }

      if (minTileDist <= threshold) {
        // Prefer smaller distance to the drawn line; break near-ties (e.g. shared
        // junction endpoints) by closer tile center.
        final bool strictlyCloser = minTileDist < bestSegDist - 1.5;
        final bool tieCloserCenter =
            (minTileDist - bestSegDist).abs() <= 1.5 &&
                centerDist < bestCenterDist;
        if (strictlyCloser || tieCloserCenter) {
          bestKey = entry.key;
          bestSegDist = minTileDist;
          bestCenterDist = centerDist;
        }
      }
    }

    return bestKey;
  }

  /// Exact canvas pixel position of a signal's head shield (shared by
  /// `TrackPainter` and tap hit-testing so rendering and clicks always match).
  static Offset signalHeadCenter(
    TrackSignal sig,
    double snapSize, {
    Offset dragOffset = Offset.zero,
  }) {
    final pt = parseKey(sig.tileRef.tileKey);
    final double baseX = pt.x * snapSize + dragOffset.dx;
    final double baseY = pt.y * snapSize + dragOffset.dy;
    final double angle = sig.travelDir * math.pi / 4;
    final double fwdX = math.cos(angle);
    final double fwdY = math.sin(angle);
    final double rightX = -fwdY;
    final double rightY = fwdX;
    return Offset(
      baseX + rightX * 15 - fwdX * 3,
      baseY + rightY * 15 - fwdY * 3,
    );
  }

  /// Finds the signal whose drawn signal head is closest to [localPos] within [maxDistance].
  static TrackSignal? findSignalAt(
    Offset localPos,
    List<TrackSignal> pageSignals,
    double snapSize, {
    double maxDistance = 16.0,
  }) {
    TrackSignal? best;
    double bestDist = maxDistance;
    for (final sig in pageSignals) {
      final center = signalHeadCenter(sig, snapSize);
      final d = (localPos - center).distance;
      if (d <= bestDist) {
        bestDist = d;
        best = sig;
      }
    }
    return best;
  }

  static double _pointToSegmentDistance(Offset p, Offset a, Offset b) {
    final double vx = b.dx - a.dx;
    final double vy = b.dy - a.dy;
    final double wx = p.dx - a.dx;
    final double wy = p.dy - a.dy;

    final double lenSq = vx * vx + vy * vy;
    if (lenSq == 0.0) return (p - a).distance;

    final double t = (wx * vx + wy * vy) / lenSq;
    final double clampedT = math.max(0.0, math.min(1.0, t));
    final double projX = a.dx + clampedT * vx;
    final double projY = a.dy + clampedT * vy;
    final double dx = p.dx - projX;
    final double dy = p.dy - projY;
    return math.sqrt(dx * dx + dy * dy);
  }
}
