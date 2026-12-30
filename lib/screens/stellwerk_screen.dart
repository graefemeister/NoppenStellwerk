import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../localization.dart';
import '../models/active_route.dart';
import '../models/track_layout.dart';
import '../models/track_tile.dart';
import '../services/interlocking_controller.dart';
import '../services/pathfinding_service.dart';
import '../services/track_geometry.dart';
import '../widgets/track_painter.dart';
import 'settings_screen.dart';

class StellwerkScreen extends StatefulWidget {
  final InterlockingController controller;
  final VoidCallback onOpenEditor;
  final VoidCallback onSettingsRefresh;

  const StellwerkScreen({
    super.key,
    required this.controller,
    required this.onOpenEditor,
    required this.onSettingsRefresh,
  });

  @override
  State<StellwerkScreen> createState() => _StellwerkScreenState();
}

enum _PanelTab { routes, occupancy, signals }

class _StellwerkScreenState extends State<StellwerkScreen> {
  static const double _snapSize = 30.0;
  static const double _tileSize = 60.0;
  static const Size _canvasSize = Size(2100, 1200);
  static const List<String> _dirShort = [
    'O →',
    'SO ↘',
    'S ↓',
    'SW ↙',
    'W ←',
    'NW ↖',
    'N ↑',
    'NO ↗',
  ];

  final TransformationController _transformationController =
      TransformationController();
  bool _configMode = false;
  _PanelTab _panelTab = _PanelTab.routes;

  // --- SEKTOR STATE ---
  int _activePageIndex = 0;

  // --- FAHRSTRASSEN-AUSWAHL STATE ---
  bool _isRoutingMode = false;
  SectorTileRef? _routeStart;
  SectorTileRef? _routeVia;
  bool _expectingVia = false;

  InterlockingController get _ctrl => widget.controller;
  TrackLayout get _layout => _ctrl.layout;

  @override
  void initState() {
    super.initState();
    _transformationController.value = Matrix4.identity();
    _ctrl.addListener(_onControllerChanged);
  }

  @override
  void didUpdateWidget(covariant StellwerkScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onControllerChanged);
      widget.controller.addListener(_onControllerChanged);
    }
    _clampActivePage();
  }

  @override
  void dispose() {
    _ctrl.removeListener(_onControllerChanged);
    _transformationController.dispose();
    super.dispose();
  }

  void _onControllerChanged() {
    if (!mounted) return;
    _clampActivePage();
    setState(() {});
  }

  void _clampActivePage() {
    if (_layout.sectors.isEmpty) {
      _activePageIndex = 0;
      _clearSelectionOnly();
    } else if (_activePageIndex >= _layout.sectors.length) {
      _activePageIndex = _layout.sectors.length - 1;
    }
  }

  void _clearSelectionOnly() {
    _isRoutingMode = false;
    _routeStart = null;
    _routeVia = null;
    _expectingVia = false;
  }

  Map<String, TrackTile> get _currentGrid {
    if (_layout.sectors.isEmpty) return const {};
    return _layout.sectors[_activePageIndex].grid;
  }

  String _sectorName(int pageIndex) {
    if (pageIndex < 0 || pageIndex >= _layout.sectors.length) {
      return 'Sektor ${pageIndex + 1}';
    }
    return _layout.sectors[pageIndex].name;
  }

  void _showMessage(String text, {Color color = Colors.redAccent}) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(text), backgroundColor: color),
    );
  }

  Future<void> _handleTap(TapUpDetails details) async {
    final grid = _currentGrid;
    if (grid.isEmpty) return;

    final hitSignal = TrackGeometry.findSignalAt(
      details.localPosition,
      _ctrl.signalsOnPage(_activePageIndex),
      _snapSize,
    );

    if (_configMode) {
      if (hitSignal != null) {
        _showConfigDialog(
          hitSignal.tileRef,
          grid[hitSignal.tileRef.tileKey]!,
        );
        return;
      }
      final String? clickedKey =
          TrackGeometry.findTileAt(details.localPosition, grid, _snapSize);
      if (clickedKey != null) {
        _showConfigDialog(
          SectorTileRef(_activePageIndex, clickedKey),
          grid[clickedKey]!,
        );
      }
      return;
    }

    // In normal operating mode, allow tapping a signal head directly on the track plan.
    if (!_isRoutingMode && !_ctrl.hasPendingRoute && hitSignal != null) {
      final res = await _ctrl.toggleSignalManual(hitSignal.id);
      if (!mounted) return;
      if (!res.success && res.errorMessage != null) {
        _showMessage(res.errorMessage!, color: Colors.orange[800]!);
      }
      return;
    }

    final String? clickedKey =
        TrackGeometry.findTileAt(details.localPosition, grid, _snapSize);
    if (clickedKey == null) return;

    final clickedRef = SectorTileRef(_activePageIndex, clickedKey);

    if (_ctrl.hasPendingRoute) {
      return;
    }

    if (_isRoutingMode) {
      if (_routeStart == null) {
        setState(() => _routeStart = clickedRef);
      } else if (_expectingVia && _routeVia == null) {
        if (clickedRef == _routeStart) return;
        setState(() {
          _routeVia = clickedRef;
          _expectingVia = false;
        });
      } else {
        if (clickedRef == _routeStart || clickedRef == _routeVia) return;
        _previewRoute(clickedRef);
      }
      return;
    }

    final tile = grid[clickedKey]!;
    if (tile.isSwitch) {
      final res = await _ctrl.toggleSwitchManual(clickedRef);
      if (!mounted) return;
      if (!res.success && res.errorMessage != null) {
        _showMessage(res.errorMessage!, color: Colors.orange[800]!);
      }
    }
  }

  void _previewRoute(SectorTileRef target) {
    final res = _ctrl.previewRoute(_routeStart!, target, via: _routeVia);
    if (res.success) {
      setState(() => _clearSelectionOnly());
    } else {
      _showMessage(res.errorMessage ?? 'Kein physikalischer Weg gefunden!');
      setState(() {
        _routeStart = null;
        _routeVia = null;
        _expectingVia = false;
      });
    }
  }

  Future<void> _confirmPendingRoute({bool confirmUnknown = false}) async {
    final res = await _ctrl.confirmPendingRoute(
      confirmUnknownOccupancy: confirmUnknown,
    );
    if (!mounted) return;
    if (!res.success && res.errorMessage != null) {
      _showMessage(res.errorMessage!);
    }
  }

  void _exportGrid() {
    Clipboard.setData(ClipboardData(text: jsonEncode(_layout.toJson())));
    _showMessage('plan_copied'.tr, color: Colors.green);
  }

  void _importGrid() {
    final TextEditingController importController = TextEditingController();
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('import_trackplan_title'.tr),
        content: TextField(
          controller: importController,
          maxLines: 5,
          decoration: InputDecoration(
            hintText: 'paste_json_hint'.tr,
            border: const OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text('cancel'.tr),
          ),
          ElevatedButton(
            onPressed: () {
              try {
                final Map<String, dynamic> decoded =
                    jsonDecode(importController.text) as Map<String, dynamic>;
                if (decoded.containsKey('pages')) {
                  final imported = TrackLayout.fromJson(decoded);
                  setState(() {
                    _activePageIndex = 0;
                    _clearSelectionOnly();
                  });
                  _ctrl.updateLayout(imported, persist: true);
                  Navigator.pop(context);
                  _showMessage('plan_loaded_success'.tr, color: Colors.green);
                }
              } catch (_) {
                _showMessage('plan_load_error'.tr);
              }
            },
            child: Text('load'.tr),
          ),
        ],
      ),
    );
  }

  String _actuatorFieldLabel(TileType type, int index) {
    if (type == TileType.doubleSlip) {
      return index == 0
          ? "${'actuator'.tr} 1 – Weichenpaar 1 (Zungen 1+2)"
          : "${'actuator'.tr} 2 – Weichenpaar 2 (Zungen 3+4)";
    }
    if (type == TileType.threeWay) {
      return index == 0
          ? "${'actuator'.tr} 1 – Links-Zunge (Port/Pin)"
          : "${'actuator'.tr} 2 – Rechts-Zunge (Port/Pin)";
    }
    return "${'actuator'.tr} ${index + 1} (Port/Pin)";
  }

  void _showConfigDialog(SectorTileRef ref, TrackTile tile) {
    final switchControllers =
        tile.actuatorPorts.map((p) => TextEditingController(text: p)).toList();
    final tileSignals = _layout.signalsAtTile(ref);
    final signalControllers = {
      for (final s in tileSignals)
        s.id: TextEditingController(text: s.actuatorPort),
    };
    final tileSections = _layout.sectionsForTile(ref);
    final sectionControllers = {
      for (final sec in tileSections)
        sec.id: TextEditingController(text: sec.sensorId),
    };

    final bool hasAnything = switchControllers.isNotEmpty ||
        tileSignals.isNotEmpty ||
        tileSections.isNotEmpty;

    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: Text("${'hardware_assignment'.tr} [${ref.tileKey}]"),
        content: !hasAnything
            ? const Text(
                'Auf dieser Kachel liegen keine Weiche, kein Signal und kein Belegtmelder.',
              )
            : SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (switchControllers.isNotEmpty) ...[
                      Text(
                        'Weiche (${tile.label.isNotEmpty ? tile.label : tile.type.name})',
                        style: const TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: 13,
                        ),
                      ),
                      const SizedBox(height: 6),
                      ...List.generate(
                        switchControllers.length,
                        (index) => Padding(
                          padding: const EdgeInsets.only(bottom: 8.0),
                          child: TextField(
                            controller: switchControllers[index],
                            decoration: InputDecoration(
                              labelText: _actuatorFieldLabel(tile.type, index),
                              border: const OutlineInputBorder(),
                            ),
                          ),
                        ),
                      ),
                    ],
                    if (tileSignals.isNotEmpty) ...[
                      if (switchControllers.isNotEmpty) const Divider(),
                      const Text(
                        'Signale auf dieser Kachel',
                        style: TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: 13,
                        ),
                      ),
                      const SizedBox(height: 6),
                      ...tileSignals.map(
                        (sig) => Padding(
                          padding: const EdgeInsets.only(bottom: 8.0),
                          child: TextField(
                            controller: signalControllers[sig.id],
                            decoration: InputDecoration(
                              labelText:
                                  'Signal ${sig.label.isNotEmpty ? sig.label : sig.id} (${_dirShort[sig.travelDir % 8]}) – Port/Adresse',
                              hintText: 'z.B. HUB2:C oder SIG1',
                              border: const OutlineInputBorder(),
                            ),
                          ),
                        ),
                      ),
                    ],
                    if (tileSections.isNotEmpty) ...[
                      if (switchControllers.isNotEmpty ||
                          tileSignals.isNotEmpty)
                        const Divider(),
                      const Text(
                        'Gleisbelegtmelder (Abschnitte)',
                        style: TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: 13,
                        ),
                      ),
                      const SizedBox(height: 6),
                      ...tileSections.map(
                        (sec) => Padding(
                          padding: const EdgeInsets.only(bottom: 8.0),
                          child: TextField(
                            controller: sectionControllers[sec.id],
                            decoration: InputDecoration(
                              labelText: '${sec.name} – Sensor-ID',
                              hintText: 'z.B. HUB3:S1 oder ESP1:IN2',
                              border: const OutlineInputBorder(),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text('cancel'.tr),
          ),
          if (hasAnything)
            ElevatedButton(
              onPressed: () {
                if (switchControllers.isNotEmpty) {
                  _ctrl.updateTileActuatorPorts(
                    ref,
                    switchControllers.map((c) => c.text.trim()).toList(),
                  );
                }
                for (final sig in tileSignals) {
                  _ctrl.updateSignalHardwarePort(
                    sig.id,
                    signalControllers[sig.id]!.text,
                  );
                }
                for (final sec in tileSections) {
                  _ctrl.updateSectionSensorId(
                    sec.id,
                    sectionControllers[sec.id]!.text,
                  );
                }
                Navigator.pop(context);
              },
              child: Text('save'.tr),
            ),
        ],
      ),
    );
  }

  void _showSignalPortDialog(TrackSignal sig) {
    final ctrl = TextEditingController(text: sig.actuatorPort);
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(
          'Signal-Hardware (${sig.label.isNotEmpty ? sig.label : sig.id})',
        ),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(
            labelText: 'Aktor-Port / Hub-Adresse',
            hintText: 'z.B. HUB2:C oder SIG1',
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text('cancel'.tr),
          ),
          ElevatedButton(
            onPressed: () {
              _ctrl.updateSignalHardwarePort(sig.id, ctrl.text);
              Navigator.pop(ctx);
            },
            child: Text('save'.tr),
          ),
        ],
      ),
    );
  }

  void _showSectionSensorDialog(TrackSection sec) {
    final ctrl = TextEditingController(text: sec.sensorId);
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Sensor-Zuordnung (${sec.name})'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(
            labelText: 'Sensor-ID / Port (leer = manuell)',
            hintText: 'z.B. HUB3:S1 oder ESP1:IN2',
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text('cancel'.tr),
          ),
          ElevatedButton(
            onPressed: () {
              _ctrl.updateSectionSensorId(sec.id, ctrl.text);
              Navigator.pop(ctx);
            },
            child: Text('save'.tr),
          ),
        ],
      ),
    );
  }

  void _showHardwareLogDialog() {
    final logs = _ctrl.hardwareBackend.logs;
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Hardware-Protokoll (${_ctrl.hardwareBackend.backendName})'),
        content: SizedBox(
          width: 360,
          height: 280,
          child: logs.isEmpty
              ? const Center(child: Text('Noch keine Schaltbefehle gesendet.'))
              : ListView.separated(
                  itemCount: logs.length,
                  separatorBuilder: (_, _) => const Divider(height: 8),
                  itemBuilder: (_, idx) {
                    final entry = logs[idx];
                    final t = entry.timestamp;
                    final hh = t.hour.toString().padLeft(2, '0');
                    final mm = t.minute.toString().padLeft(2, '0');
                    final ss = t.second.toString().padLeft(2, '0');
                    return Text(
                      '[$hh:$mm:$ss] ${entry.message}',
                      style: TextStyle(
                        fontFamily: 'monospace',
                        fontSize: 11.5,
                        color: entry.isError ? Colors.redAccent : null,
                      ),
                    );
                  },
                ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Schließen'),
          ),
        ],
      ),
    );
  }

  Widget? _buildRouteFab(bool isDark) {
    if (!_layout.hasAnyTiles || _configMode) return null;

    final pending = _ctrl.pendingRoute;
    if (pending != null) {
      final bool hasUnknownWarn = pending.hasUnknownOccupancyWarning;
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: Material(
          elevation: 8,
          borderRadius: BorderRadius.circular(16),
          color: isDark ? const Color(0xFF222222) : Colors.white,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(16),
              border: Border.all(
                color: hasUnknownWarn ? Colors.deepOrangeAccent : Colors.amber,
                width: 2,
              ),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (hasUnknownWarn)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(
                          Icons.warning_amber_rounded,
                          color: Colors.deepOrangeAccent,
                          size: 18,
                        ),
                        const SizedBox(width: 6),
                        Flexible(
                          child: Text(
                            'Unbekannte Belegung: ${pending.unknownOccupancySectionNames.join(", ")}',
                            style: const TextStyle(
                              color: Colors.deepOrangeAccent,
                              fontSize: 12,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                Wrap(
                  alignment: WrapAlignment.center,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 10,
                  runSpacing: 8,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.route,
                          color: hasUnknownWarn
                              ? Colors.deepOrangeAccent
                              : Colors.amber,
                        ),
                        const SizedBox(width: 8),
                        Text(
                          hasUnknownWarn
                              ? 'Trotz unbekannter Belegung stellen?'
                              : 'Fahrstraße stellen?',
                          style: TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 15,
                            color: isDark ? Colors.white : Colors.black87,
                          ),
                        ),
                      ],
                    ),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        TextButton(
                          onPressed: _ctrl.cancelPendingRoute,
                          child: const Text('Abbrechen'),
                        ),
                        const SizedBox(width: 4),
                        ElevatedButton.icon(
                          onPressed: () => _confirmPendingRoute(
                            confirmUnknown: hasUnknownWarn,
                          ),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: hasUnknownWarn
                                ? Colors.deepOrange
                                : Colors.green,
                            foregroundColor: Colors.white,
                          ),
                          icon: const Icon(Icons.check, size: 18),
                          label: Text(
                            hasUnknownWarn ? 'Trotzdem stellen' : 'Stellen',
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      );
    }

    if (_isRoutingMode) {
      if (_routeStart == null) {
        return FloatingActionButton.extended(
          onPressed: () => setState(() => _clearSelectionOnly()),
          backgroundColor: Colors.orangeAccent,
          icon: const Icon(Icons.close, color: Colors.black),
          label: const Text(
            'Start wählen... (Abbrechen)',
            style: TextStyle(color: Colors.black),
          ),
        );
      }

      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (_routeVia == null) ...[
            FloatingActionButton.extended(
              heroTag: 'btn_via',
              onPressed: () => setState(() => _expectingVia = !_expectingVia),
              label: Text(
                _expectingVia ? 'Tippe Zwischenziel...' : '+ Zwischenziel',
              ),
              icon: Icon(_expectingVia ? Icons.touch_app : Icons.add_location),
              backgroundColor: _expectingVia ? Colors.lightBlue : Colors.blueGrey,
            ),
            const SizedBox(width: 12),
          ],
          FloatingActionButton.extended(
            heroTag: 'btn_target',
            onPressed: () => setState(() => _clearSelectionOnly()),
            backgroundColor: Colors.green,
            icon: const Icon(Icons.close, color: Colors.white),
            label: Text(
              _routeVia != null
                  ? 'Ziel wählen... (Via aktiv)'
                  : 'Ziel wählen... (Abbrechen)',
              style: const TextStyle(color: Colors.white),
            ),
          ),
        ],
      );
    }

    // Even when active routes exist, allow setting additional non-conflicting routes
    // AND offer quick release of all active routes.
    return Wrap(
      alignment: WrapAlignment.center,
      spacing: 10,
      runSpacing: 8,
      children: [
        FloatingActionButton.extended(
          heroTag: 'btn_new_route',
          onPressed: () => setState(() {
            _isRoutingMode = true;
            _routeStart = null;
            _routeVia = null;
            _expectingVia = false;
          }),
          backgroundColor: Colors.yellowAccent,
          icon: const Icon(Icons.route, color: Colors.black),
          label: const Text(
            'Fahrstraße stellen',
            style: TextStyle(color: Colors.black),
          ),
        ),
        if (_ctrl.hasActiveRoutes)
          FloatingActionButton.extended(
            heroTag: 'btn_release_all',
            onPressed: _ctrl.releaseAllRoutes,
            backgroundColor: Colors.redAccent,
            icon: const Icon(Icons.clear, color: Colors.white),
            label: Text(
              _ctrl.activeRoutes.length == 1
                  ? 'Fahrstraße auflösen'
                  : 'Alle auflösen (${_ctrl.activeRoutes.length})',
              style: const TextStyle(color: Colors.white),
            ),
          ),
      ],
    );
  }

  String _formatTileTitle(String key, TrackTile? tile) {
    if (tile == null) return '[$key]';
    if (tile.label.isNotEmpty) return '${tile.label} [$key]';
    switch (tile.type) {
      case TileType.switchLeft:
        return 'Weiche L [$key]';
      case TileType.switchRight:
        return 'Weiche R [$key]';
      case TileType.threeWay:
        return '3-Wege [$key]';
      case TileType.doubleSlip:
        return 'DKW [$key]';
      default:
        return '[${tile.type.name}] [$key]';
    }
  }

  Widget _buildRouteCard(
    ActiveRoute routeObj,
    bool isDark, {
    required bool isPreview,
  }) {
    int totalPhysicalSwitches = 0;
    int totalActuators = 0;
    routeObj.route.requiredSwitchStatesByPage.forEach((pageIdx, switchMap) {
      if (pageIdx >= 0 && pageIdx < _layout.sectors.length) {
        final grid = _layout.sectors[pageIdx].grid;
        for (final key in switchMap.keys) {
          final tile = grid[key];
          if (tile != null) {
            totalPhysicalSwitches += tile.physicalSwitchCount;
            totalActuators += tile.actuatorCount;
          }
        }
      }
    });

    final Color borderColor = isPreview ? Colors.amber : Colors.blueAccent;
    final sortedPages = routeObj.route.requiredSwitchStatesByPage.keys.toList()
      ..sort();
    final bool multiSector = routeObj.route.activeRouteByPage.length > 1;

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: isDark
            ? Colors.black.withValues(alpha: 0.85)
            : Colors.white.withValues(alpha: 0.92),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: borderColor, width: 1.5),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  isPreview
                      ? 'VORSCHAU: ${routeObj.displayName}'
                      : routeObj.displayName,
                  style: TextStyle(
                    color: isDark ? Colors.white : Colors.black87,
                    fontWeight: FontWeight.bold,
                    fontSize: 12,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (!isPreview)
                InkWell(
                  onTap: () => _ctrl.releaseRoute(routeObj.id),
                  borderRadius: BorderRadius.circular(12),
                  child: const Padding(
                    padding: EdgeInsets.all(2),
                    child: Icon(
                      Icons.close,
                      size: 16,
                      color: Colors.redAccent,
                    ),
                  ),
                ),
            ],
          ),
          Text(
            '$totalPhysicalSwitches Weichen / $totalActuators Antriebe',
            style: TextStyle(
              color: isDark ? Colors.white70 : Colors.black54,
              fontSize: 11,
            ),
          ),
          if (routeObj.route.usedConnectionLabels.isNotEmpty)
            Text(
              'Übergänge: ${routeObj.route.usedConnectionLabels.join(", ")}',
              style: const TextStyle(
                color: Colors.amber,
                fontSize: 11,
                fontWeight: FontWeight.w600,
              ),
            ),
          Divider(color: borderColor, height: 10),
          if (totalActuators == 0)
            const Text(
              'Keine Weichen auf dieser Fahrstraße.',
              style: TextStyle(color: Colors.orangeAccent, fontSize: 11),
            )
          else
            ...sortedPages.expand((pageIdx) {
              if (pageIdx < 0 || pageIdx >= _layout.sectors.length) {
                return const <Widget>[];
              }
              final grid = _layout.sectors[pageIdx].grid;
              final switchMap =
                  routeObj.route.requiredSwitchStatesByPage[pageIdx]!;
              if (switchMap.isEmpty) return const <Widget>[];
              return <Widget>[
                if (multiSector)
                  Padding(
                    padding: const EdgeInsets.only(top: 2, bottom: 2),
                    child: Text(
                      _sectorName(pageIdx),
                      style: const TextStyle(
                        color: Colors.blueAccent,
                        fontSize: 11,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ...switchMap.entries.map((e) {
                  final tile = grid[e.key];
                  final title = _formatTileTitle(e.key, tile);
                  final lines = tile != null
                      ? PathfindingService.describeActuatorCommands(
                          tile,
                          e.value,
                        )
                      : ['Status ${e.value}'];
                  final summary = tile != null
                      ? PathfindingService.describeSwitchState(
                          tile.type,
                          e.value,
                        )
                      : 'Status ${e.value}';
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 4.0),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '$title – $summary',
                          style: TextStyle(
                            color: isDark ? Colors.white : Colors.black87,
                            fontSize: 11,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        ...lines.map(
                          (line) => Text(
                            '  -> $line',
                            style: TextStyle(
                              color: isDark
                                  ? Colors.greenAccent
                                  : Colors.green[800],
                              fontSize: 10.5,
                              fontFamily: 'monospace',
                            ),
                          ),
                        ),
                      ],
                    ),
                  );
                }),
              ];
            }),
        ],
      ),
    );
  }

  Widget _buildOccupancyTab(bool isDark) {
    final sections = _layout.sections;
    if (sections.isEmpty) {
      return Padding(
        padding: const EdgeInsets.all(12),
        child: Text(
          'Noch keine Gleisbelegtmelder angelegt.\nIm Editor über das Sensor-Symbol (Abschnitte) erstellen.',
          style: TextStyle(
            fontSize: 12,
            color: isDark ? Colors.white70 : Colors.black54,
          ),
        ),
      );
    }

    return ListView.builder(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      itemCount: sections.length,
      itemBuilder: (context, index) {
        final sec = sections[index];
        final state = _ctrl.sectionState(sec.id);

        Color badgeColor;
        String stateText;
        switch (state) {
          case OccupancyState.free:
            badgeColor = Colors.greenAccent;
            stateText = 'FREI';
            break;
          case OccupancyState.occupied:
            badgeColor = Colors.redAccent;
            stateText = 'BELEGT';
            break;
          case OccupancyState.unknown:
            badgeColor = Colors.deepOrangeAccent;
            stateText = 'UNBEKANNT';
            break;
        }

        return Container(
          margin: const EdgeInsets.only(bottom: 8),
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            color: isDark
                ? Colors.black.withValues(alpha: 0.75)
                : Colors.white.withValues(alpha: 0.9),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: badgeColor.withValues(alpha: 0.8)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 10,
                    height: 10,
                    decoration: BoxDecoration(
                      color: Color(sec.color),
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      sec.name,
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 12,
                        color: isDark ? Colors.white : Colors.black87,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: badgeColor.withValues(alpha: 0.2),
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: Text(
                      stateText,
                      style: TextStyle(
                        color: badgeColor,
                        fontSize: 10,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                  InkWell(
                    onTap: () => _showSectionSensorDialog(sec),
                    borderRadius: BorderRadius.circular(6),
                    child: const Padding(
                      padding: EdgeInsets.all(2),
                      child: Icon(
                        Icons.settings_input_component,
                        size: 16,
                        color: Colors.grey,
                      ),
                    ),
                  ),
                ],
              ),
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(
                  sec.sensorId.isNotEmpty
                      ? 'Sensor: ${sec.sensorId}'
                      : 'Sensor: manuell (nicht verknüpft)',
                  style: const TextStyle(fontSize: 10, color: Colors.grey),
                ),
              ),
              const SizedBox(height: 6),
              Row(
                children: [
                  _occupancyMiniBtn(
                    label: 'Frei',
                    active: state == OccupancyState.free,
                    color: Colors.green,
                    onTap: () =>
                        _ctrl.setSectionOccupancy(sec.id, OccupancyState.free),
                  ),
                  const SizedBox(width: 4),
                  _occupancyMiniBtn(
                    label: 'Belegt',
                    active: state == OccupancyState.occupied,
                    color: Colors.redAccent,
                    onTap: () => _ctrl.setSectionOccupancy(
                      sec.id,
                      OccupancyState.occupied,
                    ),
                  ),
                  const SizedBox(width: 4),
                  _occupancyMiniBtn(
                    label: 'Unbek.',
                    active: state == OccupancyState.unknown,
                    color: Colors.deepOrange,
                    onTap: () => _ctrl.setSectionOccupancy(
                      sec.id,
                      OccupancyState.unknown,
                    ),
                  ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _occupancyMiniBtn({
    required String label,
    required bool active,
    required Color color,
    required VoidCallback onTap,
  }) {
    return Expanded(
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(6),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 4),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: active ? color : color.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(6),
            border: Border.all(color: color.withValues(alpha: 0.6)),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 10.5,
              fontWeight: FontWeight.bold,
              color: active ? Colors.white : color,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSignalsTab(bool isDark) {
    final signals = _layout.signals;
    if (signals.isEmpty) {
      return Padding(
        padding: const EdgeInsets.all(12),
        child: Text(
          'Noch keine Signale platziert.\nIm Editor über das Ampel-Symbol (Signale) auf Gleise setzen.',
          style: TextStyle(
            fontSize: 12,
            color: isDark ? Colors.white70 : Colors.black54,
          ),
        ),
      );
    }

    return ListView.builder(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      itemCount: signals.length,
      itemBuilder: (context, index) {
        final sig = signals[index];
        final aspect = _ctrl.signalAspect(sig.id);
        final Color aspectColor = aspect == SignalAspect.hp0
            ? Colors.redAccent
            : (aspect == SignalAspect.hp1 ? Colors.greenAccent : Colors.amber);
        final String aspectText = aspect == SignalAspect.hp0
            ? 'Hp0'
            : (aspect == SignalAspect.hp1 ? 'Hp1' : 'Hp2');

        return Container(
          margin: const EdgeInsets.only(bottom: 8),
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            color: isDark
                ? Colors.black.withValues(alpha: 0.75)
                : Colors.white.withValues(alpha: 0.9),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: aspectColor.withValues(alpha: 0.7)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 34,
                    height: 22,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: aspectColor.withValues(alpha: 0.2),
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(color: aspectColor),
                    ),
                    child: Text(
                      aspectText,
                      style: TextStyle(
                        color: aspectColor,
                        fontSize: 11,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          sig.label.isNotEmpty ? sig.label : 'Signal',
                          style: TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 12,
                            color: isDark ? Colors.white : Colors.black87,
                          ),
                        ),
                        Text(
                          '${_sectorName(sig.tileRef.pageIndex)} · ${_dirShort[sig.travelDir % 8]}'
                          '${sig.actuatorPort.isNotEmpty ? ' · Port: ${sig.actuatorPort}' : ' · kein Port'}',
                          style:
                              const TextStyle(fontSize: 10, color: Colors.grey),
                        ),
                      ],
                    ),
                  ),
                  InkWell(
                    onTap: () => _showSignalPortDialog(sig),
                    borderRadius: BorderRadius.circular(6),
                    child: const Padding(
                      padding: EdgeInsets.all(2),
                      child: Icon(
                        Icons.settings_input_component,
                        size: 16,
                        color: Colors.grey,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Row(
                children: [
                  _occupancyMiniBtn(
                    label: 'Hp0',
                    active: aspect == SignalAspect.hp0,
                    color: Colors.redAccent,
                    onTap: () => _setSignalManual(sig.id, SignalAspect.hp0),
                  ),
                  const SizedBox(width: 4),
                  _occupancyMiniBtn(
                    label: 'Hp1',
                    active: aspect == SignalAspect.hp1,
                    color: Colors.green,
                    onTap: () => _setSignalManual(sig.id, SignalAspect.hp1),
                  ),
                  if (sig.supportsHp2) ...[
                    const SizedBox(width: 4),
                    _occupancyMiniBtn(
                      label: 'Hp2',
                      active: aspect == SignalAspect.hp2,
                      color: Colors.amber[800]!,
                      onTap: () => _setSignalManual(sig.id, SignalAspect.hp2),
                    ),
                  ],
                ],
              ),
            ],
          ),
        );
      },
    );
  }

  Future<void> _setSignalManual(String signalId, SignalAspect aspect) async {
    final res = await _ctrl.setSignalAspectManual(signalId, aspect);
    if (!mounted) return;
    if (!res.success && res.errorMessage != null) {
      _showMessage(res.errorMessage!, color: Colors.orange[800]!);
    }
  }

  Widget _buildPanelTabButton({
    required _PanelTab tab,
    required String label,
    required bool isDark,
  }) {
    final bool selected = _panelTab == tab;
    return Expanded(
      child: InkWell(
        onTap: () => setState(() => _panelTab = tab),
        borderRadius: BorderRadius.circular(6),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 5),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: selected
                ? Colors.blueAccent.withValues(alpha: 0.22)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(6),
            border: Border.all(
              color: selected ? Colors.blueAccent : Colors.transparent,
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 11,
              fontWeight: selected ? FontWeight.bold : FontWeight.normal,
              color: selected
                  ? Colors.blueAccent
                  : (isDark ? Colors.white70 : Colors.black54),
            ),
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ),
    );
  }

  Widget _buildDebugPanel(bool isDark) {
    if (!_ctrl.hasAnyRouteOrPreview) {
      String hint =
          'Tippe auf eine Weiche zum Stellen oder starte eine Fahrstraße.';
      if (_configMode) {
        hint = 'Konfig-Modus: Tippe auf eine Weiche für die Hardware-Zuordnung.';
      } else if (_isRoutingMode) {
        if (_routeStart == null) {
          hint = '1. Startgleis im Plan antippen.';
        } else {
          final startSector = _sectorName(_routeStart!.pageIndex);
          if (_expectingVia) {
            hint =
                'Start: $startSector [${_routeStart!.tileKey}]\nZwischenziel antippen (auch in anderem Sektor).';
          } else if (_routeVia != null) {
            final viaSector = _sectorName(_routeVia!.pageIndex);
            hint =
                'Start: $startSector · Via: $viaSector\nZielgleis antippen (auch in anderem Sektor).';
          } else {
            hint =
                'Start: $startSector [${_routeStart!.tileKey}]\n2. Zielgleis antippen (Sektor-Wechsel möglich).';
          }
        }
      }
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        child: Text(
          hint,
          style: TextStyle(
            fontSize: 12,
            color: isDark ? Colors.white70 : Colors.black54,
          ),
        ),
      );
    }

    return ListView(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      children: [
        if (_ctrl.pendingRoute != null)
          _buildRouteCard(_ctrl.pendingRoute!, isDark, isPreview: true),
        ..._ctrl.activeRoutes.map(
          (r) => _buildRouteCard(r, isDark, isPreview: false),
        ),
      ],
    );
  }

  Widget _buildSectorBar(bool isDark) {
    if (_layout.sectors.length <= 1) return const SizedBox.shrink();
    return Container(
      width: double.infinity,
      color: isDark ? Colors.grey[900] : Colors.grey[200],
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: List.generate(_layout.sectors.length, (idx) {
            final bool isSelected = idx == _activePageIndex;
            final bool hasRouteHere =
                _ctrl.activeRouteTilesOnPage(idx).isNotEmpty;
            final bool hasStartHere =
                _isRoutingMode && _routeStart?.pageIndex == idx;
            final bool hasViaHere =
                _isRoutingMode && _routeVia?.pageIndex == idx;

            Color? dotColor;
            if (hasStartHere) {
              dotColor = Colors.greenAccent;
            } else if (hasViaHere) {
              dotColor = Colors.orangeAccent;
            } else if (hasRouteHere) {
              dotColor = Colors.amber;
            }

            return Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4.0),
              child: ChoiceChip(
                selected: isSelected,
                avatar: dotColor != null
                    ? Container(
                        width: 10,
                        height: 10,
                        decoration: BoxDecoration(
                          color: dotColor,
                          shape: BoxShape.circle,
                        ),
                      )
                    : null,
                label: Text(_sectorName(idx)),
                onSelected: (_) => setState(() => _activePageIndex = idx),
              ),
            );
          }),
        ),
      ),
    );
  }

  Widget _buildEmptyState(bool isDark) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24.0),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.train_outlined,
              size: 64,
              color: isDark ? Colors.white38 : Colors.black38,
            ),
            const SizedBox(height: 16),
            const Text(
              'Noch kein Gleisplan vorhanden',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 8),
            Text(
              'Öffne den Gleisbau-Editor, um Schienen, Weichen und Prellböcke zu zeichnen.',
              textAlign: TextAlign.center,
              style: TextStyle(
                color: isDark ? Colors.white70 : Colors.black54,
              ),
            ),
            const SizedBox(height: 20),
            ElevatedButton.icon(
              onPressed: widget.onOpenEditor,
              icon: const Icon(Icons.edit),
              label: Text('edit_trackplan'.tr),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final bool isDark = Theme.of(context).brightness == Brightness.dark;

    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('stellpult'.tr),
            if (_layout.sectors.isNotEmpty)
              Text(
                'Sektor: ${_sectorName(_activePageIndex)}',
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.normal,
                ),
              ),
          ],
        ),
        actions: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('bedienen'.tr, style: const TextStyle(fontSize: 11)),
              Switch(
                value: _configMode,
                activeThumbColor: Colors.orange,
                onChanged: (val) => setState(() {
                  _configMode = val;
                  _clearSelectionOnly();
                  _ctrl.cancelPendingRoute();
                }),
              ),
              Text('konfig'.tr, style: const TextStyle(fontSize: 11)),
            ],
          ),
          IconButton(
            icon: const Icon(Icons.edit),
            tooltip: 'edit_trackplan'.tr,
            onPressed: widget.onOpenEditor,
          ),
          PopupMenuButton<String>(
            icon: const Icon(Icons.more_vert),
            onSelected: (value) {
              if (value == 'edit') widget.onOpenEditor();
              if (value == 'hw_log') _showHardwareLogDialog();
              if (value == 'export') _exportGrid();
              if (value == 'import') _importGrid();
              if (value == 'settings') {
                Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => const SettingsScreen()),
                ).then((_) => widget.onSettingsRefresh());
              }
            },
            itemBuilder: (BuildContext context) => [
              PopupMenuItem(
                value: 'edit',
                child: Row(
                  children: [
                    const Icon(Icons.edit),
                    const SizedBox(width: 8),
                    Text('edit_trackplan'.tr),
                  ],
                ),
              ),
              const PopupMenuItem(
                value: 'hw_log',
                child: Row(
                  children: [
                    Icon(Icons.terminal),
                    SizedBox(width: 8),
                    Text('Hardware-Protokoll'),
                  ],
                ),
              ),
              PopupMenuItem(
                value: 'settings',
                child: Row(
                  children: [
                    const Icon(Icons.settings),
                    const SizedBox(width: 8),
                    Text('settings'.tr),
                  ],
                ),
              ),
              const PopupMenuDivider(),
              const PopupMenuItem(
                value: 'export',
                child: Row(
                  children: [
                    Icon(Icons.copy),
                    SizedBox(width: 8),
                    Text('Export'),
                  ],
                ),
              ),
              const PopupMenuItem(
                value: 'import',
                child: Row(
                  children: [
                    Icon(Icons.download),
                    SizedBox(width: 8),
                    Text('Import'),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
      floatingActionButton: _buildRouteFab(isDark),
      floatingActionButtonLocation: FloatingActionButtonLocation.centerFloat,
      body: !_layout.hasAnyTiles
          ? _buildEmptyState(isDark)
          : LayoutBuilder(
              builder: (context, constraints) {
                final bool isPortrait =
                    constraints.maxWidth < constraints.maxHeight;

                final Widget infoPanel = Container(
                  width: isPortrait ? double.infinity : 270,
                  height: isPortrait ? 180 : double.infinity,
                  decoration: BoxDecoration(
                    color: isDark ? Colors.black26 : Colors.grey[100],
                    border: Border(
                      right: isPortrait
                          ? BorderSide.none
                          : BorderSide(
                              color: Colors.blueAccent.withValues(alpha: 0.3),
                            ),
                      bottom: isPortrait
                          ? BorderSide(
                              color: Colors.blueAccent.withValues(alpha: 0.3),
                            )
                          : BorderSide.none,
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(8, 6, 8, 4),
                        child: Row(
                          children: [
                            _buildPanelTabButton(
                              tab: _PanelTab.routes,
                              label: _ctrl.hasActiveRoutes
                                  ? 'Routen (${_ctrl.activeRoutes.length})'
                                  : 'Routen',
                              isDark: isDark,
                            ),
                            const SizedBox(width: 4),
                            _buildPanelTabButton(
                              tab: _PanelTab.occupancy,
                              label: _layout.sections.isNotEmpty
                                  ? 'Belegung (${_layout.sections.length})'
                                  : 'Belegung',
                              isDark: isDark,
                            ),
                            const SizedBox(width: 4),
                            _buildPanelTabButton(
                              tab: _PanelTab.signals,
                              label: _layout.signals.isNotEmpty
                                  ? 'Signale (${_layout.signals.length})'
                                  : 'Signale',
                              isDark: isDark,
                            ),
                          ],
                        ),
                      ),
                      Expanded(
                        child: _panelTab == _PanelTab.routes
                            ? _buildDebugPanel(isDark)
                            : (_panelTab == _PanelTab.occupancy
                                ? _buildOccupancyTab(isDark)
                                : _buildSignalsTab(isDark)),
                      ),
                    ],
                  ),
                );

                final Widget trackPlan = Expanded(
                  child: Column(
                    children: [
                      _buildSectorBar(isDark),
                      Expanded(
                        child: InteractiveViewer(
                          transformationController: _transformationController,
                          boundaryMargin: const EdgeInsets.all(100),
                          minScale: 0.3,
                          maxScale: 4.0,
                          constrained: false,
                          panEnabled: true,
                          scaleEnabled: true,
                          child: GestureDetector(
                            onTapUp: _handleTap,
                            behavior: HitTestBehavior.opaque,
                            child: CustomPaint(
                              size: _canvasSize,
                              painter: TrackPainter(
                                grid: _currentGrid,
                                selection: const {},
                                activeRoute:
                                    _ctrl.activeRouteTilesOnPage(_activePageIndex),
                                activeSwitchStates: _ctrl
                                    .effectiveSwitchStatesOnPage(
                                      _activePageIndex,
                                    ),
                                activeRouteSegments: _ctrl
                                    .activeSegmentsOnPage(_activePageIndex),
                                lockedSwitches: _ctrl
                                    .lockedSwitchKeysOnPage(_activePageIndex),
                                tileOccupancy: _ctrl
                                    .tileOccupancyOnPage(_activePageIndex),
                                signals: _ctrl.signalsOnPage(_activePageIndex),
                                signalAspects: _ctrl.allSignalAspects,
                                routeStart:
                                    _routeStart?.pageIndex == _activePageIndex
                                        ? _routeStart!.tileKey
                                        : null,
                                routeVia:
                                    _routeVia?.pageIndex == _activePageIndex
                                        ? _routeVia!.tileKey
                                        : null,
                                snapSize: _snapSize,
                                tileSize: _tileSize,
                                dragOffset: Offset.zero,
                                buildPreview: const [],
                                isControlMode: true,
                                isDarkMode: isDark,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                );

                if (isPortrait) {
                  return Column(
                    children: [
                      infoPanel,
                      trackPlan,
                    ],
                  );
                } else {
                  return Row(
                    children: [
                      infoPanel,
                      trackPlan,
                    ],
                  );
                }
              },
            ),
    );
  }
}
