import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../models/track_layout.dart';
import '../models/track_tile.dart';
import '../services/track_geometry.dart';

class TrackPainter extends CustomPainter {
  final Map<String, TrackTile> grid;
  final Set<String> selection;
  final Set<String> activeRoute;
  final Map<String, int> activeSwitchStates;
  final Map<String, Set<int>> activeRouteSegments;
  final Set<String> lockedSwitches;
  final Map<String, OccupancyState> tileOccupancy;
  final Map<String, Color> editorSectionColors;
  final List<TrackSignal> signals;
  final Map<String, SignalAspect> signalAspects;
  final String? routeStart;
  final String? routeVia;
  final double snapSize;
  final double tileSize;
  final Offset dragOffset;
  final Offset? marqueeStart;
  final Offset? marqueeEnd;
  final List<MapEntry<String, TrackTile>> buildPreview;
  final bool isDarkMode;
  final bool isControlMode;

  TrackPainter({
    required this.grid,
    required this.selection,
    this.activeRoute = const {},
    this.activeSwitchStates = const {},
    this.activeRouteSegments = const {},
    this.lockedSwitches = const {},
    this.tileOccupancy = const {},
    this.editorSectionColors = const {},
    this.signals = const [],
    this.signalAspects = const {},
    this.routeStart,
    this.routeVia,
    required this.snapSize,
    required this.tileSize,
    required this.dragOffset,
    this.marqueeStart,
    this.marqueeEnd,
    required this.buildPreview,
    this.isDarkMode = true,
    this.isControlMode = false,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final Color bgColor =
        isDarkMode ? const Color(0xFF161616) : const Color(0xFFF5F5F5);
    final Color trackColor = isDarkMode ? Colors.white : Colors.black87;
    final Color labelBgColor =
        isDarkMode ? Colors.black54 : Colors.white.withValues(alpha: 0.85);

    // 1. Background
    final Rect bgRect = Rect.fromLTWH(0, 0, size.width, size.height);
    canvas.drawRect(bgRect, Paint()..color = bgColor);

    // 2. Dot grid
    final pLight = Paint()..color = trackColor.withValues(alpha: 0.05);
    final pBold = Paint()..color = trackColor.withValues(alpha: 0.14);

    for (double i = 0; i <= size.width; i += snapSize) {
      for (double j = 0; j <= size.height; j += snapSize) {
        final bool isFullGrid = (i % tileSize == 0) && (j % tileSize == 0);
        canvas.drawCircle(
          Offset(i, j),
          isFullGrid ? 2 : 1,
          isFullGrid ? pBold : pLight,
        );
      }
    }

    final bool hasActiveRoute = activeRoute.isNotEmpty;

    final paintBase = Paint()
      ..color = trackColor
      ..strokeWidth = 4
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke;

    final paintDimmed = Paint()
      ..color = trackColor.withValues(alpha: isDarkMode ? 0.15 : 0.28)
      ..strokeWidth = 4
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke;

    // Active route highlight (SpDrS60 yellow glow)
    final paintRoute = Paint()
      ..color = Colors.yellowAccent
      ..strokeWidth = 6
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke
      ..maskFilter = const MaskFilter.blur(BlurStyle.solid, 4.0);

    // Occupied track highlight (SpDrS60 red glow - overrides route yellow)
    final paintOccupied = Paint()
      ..color = Colors.redAccent
      ..strokeWidth = 6
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke
      ..maskFilter = const MaskFilter.blur(BlurStyle.solid, 4.0);

    // Unknown occupancy highlight (distinct orange/amber)
    final paintUnknown = Paint()
      ..color = Colors.deepOrangeAccent
      ..strokeWidth = 5
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke;

    final paintBackground = Paint()
      ..color = trackColor.withValues(alpha: isDarkMode ? 0.12 : 0.25)
      ..strokeWidth = 4
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke;

    final double snapDx = (dragOffset.dx / snapSize).round() * snapSize;
    final double snapDy = (dragOffset.dy / snapSize).round() * snapSize;
    final Offset snappedDrag = Offset(snapDx, snapDy);

    // Editor-mode monitored section underlay (colored halo behind tracks)
    if (!isControlMode && editorSectionColors.isNotEmpty) {
      grid.forEach((key, tile) {
        final secColor = editorSectionColors[key];
        if (secColor == null) return;
        final haloPaint = Paint()
          ..color = secColor
          ..strokeWidth = 14
          ..strokeCap = StrokeCap.round
          ..style = PaintingStyle.stroke;
        final offset = selection.contains(key) ? snappedDrag : Offset.zero;
        _drawTileAt(canvas, key, tile, haloPaint, haloPaint, offset, null);
      });
    }

    // Unselected tiles
    grid.forEach((key, tile) {
      if (!selection.contains(key)) {
        final occ = isControlMode
            ? (tileOccupancy[key] ?? OccupancyState.free)
            : OccupancyState.free;

        Paint activePaint = paintBase;
        Set<int>? activeSegs;

        if (isControlMode && occ == OccupancyState.occupied) {
          activePaint = paintOccupied;
        } else if (hasActiveRoute && activeRoute.contains(key)) {
          activePaint = paintRoute;
          activeSegs = activeRouteSegments[key];
        } else if (isControlMode && occ == OccupancyState.unknown) {
          activePaint = paintUnknown;
        } else if (hasActiveRoute) {
          activePaint = paintBackground;
        }

        _drawTileAt(
          canvas,
          key,
          tile,
          activePaint,
          paintDimmed,
          Offset.zero,
          activeSegs,
        );

        // If a route runs over an `unknown` section, keep a visible orange
        // warning marker so unknown occupancy is never disguised as confirmed free.
        if (isControlMode &&
            occ == OccupancyState.unknown &&
            hasActiveRoute &&
            activeRoute.contains(key)) {
          final coords = key.split(',');
          final center = Offset(
            double.parse(coords[0]) * snapSize,
            double.parse(coords[1]) * snapSize,
          );
          canvas.drawCircle(
            center,
            5,
            Paint()..color = Colors.deepOrangeAccent,
          );
        }
      }
    });

    // Selected tiles (while dragging or selected)
    final paintSelected = Paint()
      ..color = Colors.blueAccent
      ..strokeWidth = 4
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke;
    for (final key in selection) {
      if (grid.containsKey(key)) {
        _drawTileAt(
          canvas,
          key,
          grid[key]!,
          paintSelected,
          paintDimmed,
          snappedDrag,
          null,
        );
      }
    }

    // Build preview (green)
    final paintPreview = Paint()
      ..color = Colors.greenAccent.withValues(alpha: 0.65)
      ..strokeWidth = 4
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke;
    for (final entry in buildPreview) {
      _drawTileAt(
        canvas,
        entry.key,
        entry.value,
        paintPreview,
        paintDimmed,
        Offset.zero,
        null,
      );
    }

    // Locked switch markers (amber ring indicating route interlocking)
    if (isControlMode && lockedSwitches.isNotEmpty) {
      final lockRingPaint = Paint()
        ..color = Colors.amber
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.0;
      final lockFillPaint = Paint()
        ..color = Colors.amber.withValues(alpha: 0.25)
        ..style = PaintingStyle.fill;
      for (final key in lockedSwitches) {
        if (!grid.containsKey(key)) continue;
        final coords = key.split(',');
        final center = Offset(
          double.parse(coords[0]) * snapSize,
          double.parse(coords[1]) * snapSize,
        );
        canvas.drawCircle(center, 7, lockFillPaint);
        canvas.drawCircle(center, 7, lockRingPaint);
      }
    }

    // Directional signals (drawn to the right of travel direction; opposing
    // signals on the same tile sit on opposite sides with zero overlap).
    if (signals.isNotEmpty) {
      _drawSignals(canvas, snappedDrag, labelBgColor);
    }

    // Labels
    grid.forEach((key, tile) {
      if (tile.label.isNotEmpty) {
        final coords = key.split(',');
        final double x = double.parse(coords[0]) * snapSize;
        final double y = double.parse(coords[1]) * snapSize;
        final Offset labelDrag =
            selection.contains(key) ? snappedDrag : Offset.zero;

        final double opacity =
            (hasActiveRoute && !activeRoute.contains(key)) ? 0.3 : 1.0;

        final textSpan = TextSpan(
          text: tile.label,
          style: TextStyle(
            color: Color(tile.labelColor).withValues(alpha: opacity),
            fontSize: 12,
            fontWeight: FontWeight.bold,
            backgroundColor: labelBgColor.withValues(alpha: opacity * 0.7),
          ),
        );
        final tp = TextPainter(text: textSpan, textDirection: TextDirection.ltr);
        tp.layout();
        tp.paint(canvas, Offset(x + labelDrag.dx + 5, y + labelDrag.dy - 18));
      }
    });

    // Route start & via markers
    if (!hasActiveRoute) {
      if (routeStart != null) {
        final coords = routeStart!.split(',');
        canvas.drawCircle(
          Offset(
            double.parse(coords[0]) * snapSize,
            double.parse(coords[1]) * snapSize,
          ),
          18,
          Paint()
            ..color = Colors.greenAccent.withValues(alpha: 0.8)
            ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6),
        );
      }

      if (routeVia != null) {
        final coords = routeVia!.split(',');
        canvas.drawCircle(
          Offset(
            double.parse(coords[0]) * snapSize,
            double.parse(coords[1]) * snapSize,
          ),
          18,
          Paint()
            ..color = Colors.orangeAccent.withValues(alpha: 0.9)
            ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6),
        );
      }
    }

    // Marquee selection rectangle
    if (marqueeStart != null && marqueeEnd != null) {
      final rect = Rect.fromPoints(marqueeStart!, marqueeEnd!);

      final fillPaint = Paint()
        ..color = Colors.blueAccent.withValues(alpha: 0.2)
        ..style = PaintingStyle.fill;

      final borderPaint = Paint()
        ..color = Colors.blueAccent
        ..strokeWidth = 2.0
        ..style = PaintingStyle.stroke;

      canvas.drawRect(rect, fillPaint);
      canvas.drawRect(rect, borderPaint);
    }
  }

  void _drawTileAt(
    Canvas canvas,
    String key,
    TrackTile tile,
    Paint active,
    Paint inactive,
    Offset offset,
    Set<int>? activeSegs,
  ) {
    final coords = key.split(',');
    final double x = double.parse(coords[0]) * snapSize;
    final double y = double.parse(coords[1]) * snapSize;

    final int effectiveState = activeSwitchStates.containsKey(key)
        ? activeSwitchStates[key]!
        : tile.switchState;

    canvas.save();
    canvas.translate(x + offset.dx, y + offset.dy);
    canvas.rotate(tile.rotation * math.pi / 4);
    _drawGeometry(
      canvas,
      tile.type,
      effectiveState,
      active,
      inactive,
      tile.rotation % 2 != 0,
      activeSegs,
    );
    canvas.restore();
  }

  void _drawGeometry(
    Canvas canvas,
    TileType type,
    int state,
    Paint active,
    Paint inactive,
    bool isDiag,
    Set<int>? activeSegs,
  ) {
    final double h = tileSize / 2;
    final double currentH = isDiag ? h * math.sqrt(2) : h;
    Paint p(int requiredState) =>
        (!isControlMode || state == requiredState) ? active : inactive;
    Paint pAlways = active;

    switch (type) {
      case TileType.straight:
        canvas.drawLine(Offset(-currentH, 0), Offset(currentH, 0), pAlways);
        break;
      case TileType.halfStraight:
        canvas.drawLine(Offset(-currentH, 0), Offset.zero, pAlways);
        break;
      case TileType.crossing:
        final Paint p0 = (activeSegs == null || activeSegs.contains(0))
            ? pAlways
            : inactive;
        final Paint p1 = (activeSegs == null || activeSegs.contains(1))
            ? pAlways
            : inactive;
        canvas.drawLine(Offset(-currentH, 0), Offset(currentH, 0), p0);
        canvas.drawLine(Offset(0, -currentH), Offset(0, currentH), p1);
        break;
      case TileType.switchLeft:
        canvas.drawLine(Offset(-currentH, 0), Offset(currentH, 0), p(0));
        canvas.drawLine(Offset(-currentH, 0), Offset(0, -currentH), p(1));
        break;
      case TileType.switchRight:
        canvas.drawLine(Offset(-currentH, 0), Offset(currentH, 0), p(0));
        canvas.drawLine(Offset(-currentH, 0), Offset(0, currentH), p(1));
        break;
      case TileType.threeWay:
        canvas.drawLine(Offset(-currentH, 0), Offset(currentH, 0), p(0));
        canvas.drawLine(Offset(-currentH, 0), Offset(0, -currentH), p(1));
        canvas.drawLine(Offset(-currentH, 0), Offset(0, currentH), p(2));
        break;
      case TileType.doubleSlip:
        Paint pSlip(int segIdx, bool activeInState) {
          if (!isControlMode) return active;
          if (activeSegs != null) {
            return activeSegs.contains(segIdx) ? active : inactive;
          }
          return activeInState ? active : inactive;
        }
        // state 0 = (0,0) Kreuzung / Gerade (W<->E & N<->S)
        // state 1 = (1,0) Bogen 1 (W<->S)
        // state 2 = (0,1) Bogen 2 (E<->N)
        // state 3 = (1,1) Parallelbetrieb / Doppelbogen (W<->S & E<->N)
        canvas.drawLine(
          Offset(-currentH, 0),
          Offset(currentH, 0),
          pSlip(0, state == 0),
        );
        canvas.drawLine(
          Offset(0, -currentH),
          Offset(0, currentH),
          pSlip(1, state == 0),
        );
        canvas.drawLine(
          Offset(-currentH, 0),
          Offset(0, currentH),
          pSlip(2, state == 1 || state == 3),
        );
        canvas.drawLine(
          Offset(currentH, 0),
          Offset(0, -currentH),
          pSlip(3, state == 2 || state == 3),
        );
        break;
      case TileType.buffer:
        canvas.drawLine(Offset(-currentH, 0), Offset.zero, pAlways);
        canvas.drawLine(
          Offset(0, -tileSize / 6),
          Offset(0, tileSize / 6),
          pAlways,
        );
        break;
      case TileType.connection:
        canvas.drawLine(Offset(-currentH, 0), Offset.zero, pAlways);
        canvas.drawLine(
          Offset(0, -tileSize / 6),
          Offset(0, tileSize / 6),
          pAlways,
        );
        canvas.drawLine(
          Offset(tileSize / 8, -tileSize / 6),
          Offset(tileSize / 8, tileSize / 6),
          pAlways,
        );
        break;
    }
  }

  void _drawSignals(
    Canvas canvas,
    Offset snappedDrag,
    Color labelBgColor,
  ) {
    for (final sig in signals) {
      final key = sig.tileRef.tileKey;
      if (!grid.containsKey(key)) continue;

      final Offset drag = selection.contains(key) ? snappedDrag : Offset.zero;
      final double angle = sig.travelDir * math.pi / 4;
      final double fwdX = math.cos(angle);
      final double fwdY = math.sin(angle);
      // Right-hand side of travel direction in Y-down canvas coordinates:
      final double rightX = -fwdY;
      final double rightY = fwdX;

      final Offset headCenter =
          TrackGeometry.signalHeadCenter(sig, snapSize, dragOffset: drag);
      final Offset trackAttach = Offset(
        headCenter.dx - rightX * 10,
        headCenter.dy - rightY * 10,
      );

      // Mast stem connecting signal head toward the track
      canvas.drawLine(
        trackAttach,
        headCenter,
        Paint()
          ..color = isDarkMode ? Colors.white60 : Colors.black54
          ..strokeWidth = 2,
      );

      // Small direction arrow tip pointing in travel direction
      final Offset arrowTip = Offset(
        headCenter.dx + fwdX * 10,
        headCenter.dy + fwdY * 10,
      );
      canvas.drawLine(
        headCenter,
        arrowTip,
        Paint()
          ..color = isDarkMode ? Colors.white70 : Colors.black87
          ..strokeWidth = 2
          ..strokeCap = StrokeCap.round,
      );

      // Signal housing shield
      canvas.drawCircle(
        headCenter,
        7.5,
        Paint()..color = const Color(0xFF1A1A1A),
      );
      canvas.drawCircle(
        headCenter,
        7.5,
        Paint()
          ..color = isDarkMode ? Colors.white70 : Colors.black87
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5,
      );

      // Signal aspect lamp
      final aspect = signalAspects[sig.id] ?? SignalAspect.hp0;
      if (!isControlMode) {
        // Editor indicator: small red + green dots so signals are easy to spot
        canvas.drawCircle(
          Offset(headCenter.dx - 2, headCenter.dy),
          2.3,
          Paint()..color = Colors.redAccent,
        );
        canvas.drawCircle(
          Offset(headCenter.dx + 2, headCenter.dy),
          2.3,
          Paint()..color = Colors.greenAccent,
        );
      } else if (aspect == SignalAspect.hp0) {
        canvas.drawCircle(
          headCenter,
          4.5,
          Paint()
            ..color = Colors.redAccent
            ..maskFilter = const MaskFilter.blur(BlurStyle.solid, 3),
        );
      } else if (aspect == SignalAspect.hp1) {
        canvas.drawCircle(
          headCenter,
          4.5,
          Paint()
            ..color = Colors.greenAccent
            ..maskFilter = const MaskFilter.blur(BlurStyle.solid, 3),
        );
      } else {
        // Hp2: Green + Yellow
        canvas.drawCircle(
          Offset(headCenter.dx - 2.2, headCenter.dy),
          3.0,
          Paint()..color = Colors.greenAccent,
        );
        canvas.drawCircle(
          Offset(headCenter.dx + 2.2, headCenter.dy),
          3.0,
          Paint()..color = Colors.amber,
        );
      }

      if (sig.label.isNotEmpty) {
        final tp = TextPainter(
          text: TextSpan(
            text: sig.label,
            style: TextStyle(
              color: isDarkMode ? Colors.white : Colors.black87,
              fontSize: 10,
              fontWeight: FontWeight.bold,
              backgroundColor: labelBgColor.withValues(alpha: 0.8),
            ),
          ),
          textDirection: TextDirection.ltr,
        )..layout();
        tp.paint(
          canvas,
          Offset(
            headCenter.dx + rightX * 10 - tp.width / 2,
            headCenter.dy + rightY * 10 - tp.height / 2,
          ),
        );
      }
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => true;
}
