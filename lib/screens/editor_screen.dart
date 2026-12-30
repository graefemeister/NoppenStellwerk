import 'dart:convert';
import 'dart:math' as math;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../models/track_layout.dart';
import '../models/track_tile.dart';
import '../services/pathfinding_service.dart';
import '../services/track_geometry.dart';
import '../widgets/track_painter.dart';

enum EditorTool { pan, build, pointer, delete, label, section, signal }

class EditorScreen extends StatefulWidget {
  final TrackLayout layout;
  final Function(TrackLayout) onSaveAndExit;

  const EditorScreen({
    super.key,
    required this.layout,
    required this.onSaveAndExit,
  });

  @override
  State<EditorScreen> createState() => _EditorScreenState();
}

class _EditorScreenState extends State<EditorScreen> {
  static const double _snapSize = 30.0;
  static const double _tileSize = 60.0;
  static const Size _canvasSize = Size(2100, 1200);
  static const int _maxGridX = 70;
  static const int _maxGridY = 40;

  static const List<int> _paletteColors = [
    0xFF448AFF,
    0xFF69F0AE,
    0xFFFFAB40,
    0xFFE040FB,
    0xFF40C4FF,
    0xFFFF5252,
    0xFFFFFF00,
  ];

  static const List<String> _dirNames = [
    'Ost (→)',
    'Südost (↘)',
    'Süd (↓)',
    'Südwest (↙)',
    'West (←)',
    'Nordwest (↖)',
    'Nord (↑)',
    'Nordost (↗)',
  ];

  late TrackLayout _editorLayout;
  int _currentPageIndex = 0;
  Set<String> _selection = {};
  String? _selectedSectionId;

  final List<TrackLayout> _history = [];
  final List<TrackLayout> _redoHistory = [];

  TileType _selectedType = TileType.straight;
  EditorTool _activeTool = EditorTool.build;
  final GlobalKey _canvasKey = GlobalKey();
  final TransformationController _transformationController =
      TransformationController();

  bool _isDraggingTiles = false;
  bool _hasSavedDragDeleteState = false;
  bool _hasSavedDragSectionState = false;
  bool _dragSectionAssignMode = true;
  Offset _dragStartLocal = Offset.zero;
  Offset _dragCurrentLocal = Offset.zero;
  Offset? _marqueeStart;
  Offset? _marqueeEnd;
  Offset? _buildStartGrid;
  Offset? _buildCurrentGrid;

  List<TrackSector> get _sectors => _editorLayout.sectors;
  Map<String, TrackTile> get _localGrid => _sectors[_currentPageIndex].grid;
  set _localGrid(Map<String, TrackTile> newGrid) =>
      _sectors[_currentPageIndex].grid = newGrid;
  String get _currentPageName => _sectors[_currentPageIndex].name;

  TrackSection? get _activeSection {
    if (_selectedSectionId == null) return null;
    for (final s in _editorLayout.sections) {
      if (s.id == _selectedSectionId) return s;
    }
    return null;
  }

  @override
  void initState() {
    super.initState();
    _editorLayout = widget.layout.copy();
    if (_editorLayout.sectors.isEmpty) {
      _editorLayout.sectors.add(
        TrackSector(id: 'sector_1', name: 'Sektor 1', grid: {}),
      );
    }
    if (_editorLayout.sections.isNotEmpty) {
      _selectedSectionId = _editorLayout.sections.first.id;
    }
    _transformationController.value = Matrix4.identity();
  }

  @override
  void dispose() {
    _transformationController.dispose();
    super.dispose();
  }

  void _saveState() {
    _history.add(_editorLayout.copy());
    _redoHistory.clear();
    if (_history.length > 50) {
      _history.removeAt(0);
    }
  }

  void _undo() {
    if (_history.isNotEmpty) {
      setState(() {
        _redoHistory.add(_editorLayout.copy());
        _editorLayout = _history.removeLast();
        if (_currentPageIndex >= _sectors.length) {
          _currentPageIndex = _sectors.length - 1;
        }
        _selection.clear();
        if (_activeSection == null && _editorLayout.sections.isNotEmpty) {
          _selectedSectionId = _editorLayout.sections.first.id;
        }
      });
    }
  }

  void _redo() {
    if (_redoHistory.isNotEmpty) {
      setState(() {
        _history.add(_editorLayout.copy());
        _editorLayout = _redoHistory.removeLast();
        if (_currentPageIndex >= _sectors.length) {
          _currentPageIndex = _sectors.length - 1;
        }
        _selection.clear();
        if (_activeSection == null && _editorLayout.sections.isNotEmpty) {
          _selectedSectionId = _editorLayout.sections.first.id;
        }
      });
    }
  }

  void _pruneOrphanedRefs() {
    bool exists(SectorTileRef ref) =>
        ref.pageIndex >= 0 &&
        ref.pageIndex < _sectors.length &&
        _sectors[ref.pageIndex].grid.containsKey(ref.tileKey);

    for (final sec in _editorLayout.sections) {
      sec.tiles.removeWhere((ref) => !exists(ref));
    }
    _editorLayout.signals.removeWhere((sig) => !exists(sig.tileRef));
  }

  void _zoomBy(double factor) {
    final currentScale = _transformationController.value.getMaxScaleOnAxis();
    final targetScale = (currentScale * factor).clamp(0.4, 2.5);
    final appliedFactor = targetScale / currentScale;
    final Matrix4 next = _transformationController.value.clone()
      ..scaleByDouble(appliedFactor, appliedFactor, 1.0, 1.0);
    setState(() {
      _transformationController.value = next;
    });
  }

  void _resetView() {
    setState(() {
      _transformationController.value = Matrix4.identity();
    });
  }

  void _duplicateSelection() {
    if (_selection.isEmpty) return;
    _saveState();
    setState(() {
      int minX = 99999;
      int maxX = -99999;
      for (final key in _selection) {
        final x = int.parse(key.split(',')[0]);
        if (x < minX) minX = x;
        if (x > maxX) maxX = x;
      }
      int offset = (maxX - minX) + 2;
      if (offset == 0) offset = 2;

      final Map<String, TrackTile> tempGrid = Map.from(_localGrid);
      final Set<String> newSelection = {};

      for (final key in _selection) {
        final parts = key.split(',');
        final int x = int.parse(parts[0]);
        final int y = int.parse(parts[1]);
        final int nx = (x + offset).clamp(0, _maxGridX);
        final String newKey = '$nx,$y';
        tempGrid[newKey] = _localGrid[key]!.copy();
        newSelection.add(newKey);
      }

      _localGrid = tempGrid;
      _selection = newSelection;
    });
  }

  void _rotateSelectionBlock() {
    if (_selection.isEmpty) return;
    _saveState();
    setState(() {
      double minX = double.infinity;
      double minY = double.infinity;
      double maxX = -double.infinity;
      double maxY = -double.infinity;
      for (final key in _selection) {
        final p = key.split(',');
        final double x = double.parse(p[0]);
        final double y = double.parse(p[1]);
        if (x < minX) minX = x;
        if (y < minY) minY = y;
        if (x > maxX) maxX = x;
        if (y > maxY) maxY = y;
      }
      final double cx = (minX + maxX) / 2.0;
      final double cy = (minY + maxY) / 2.0;

      final Map<String, TrackTile> nextGrid = Map.from(_localGrid);
      final Set<String> newSelection = {};
      for (final key in _selection) {
        nextGrid.remove(key);
      }

      for (final key in _selection) {
        final p = key.split(',');
        final double x = double.parse(p[0]);
        final double y = double.parse(p[1]);
        final TrackTile tile = _localGrid[key]!.copy();

        final double nx = -(y - cy) + cx;
        final double ny = (x - cx) + cy;

        tile.rotation = (tile.rotation + 2) % 8;
        final int rx = nx.round().clamp(0, _maxGridX);
        final int ry = ny.round().clamp(0, _maxGridY);
        final String newKey = '$rx,$ry';
        nextGrid[newKey] = tile;
        newSelection.add(newKey);
      }
      _localGrid = nextGrid;
      _selection = newSelection;
      _pruneOrphanedRefs();
    });
  }

  void _exportGrid() {
    Clipboard.setData(ClipboardData(text: jsonEncode(_editorLayout.toJson())));
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Gleisplan (inkl. Abschnitte & Signale) kopiert!'),
        backgroundColor: Colors.green,
      ),
    );
  }

  void _importGrid() {
    final TextEditingController importController = TextEditingController();
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Plan importieren'),
        content: TextField(controller: importController, maxLines: 5),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Abbrechen'),
          ),
          ElevatedButton(
            onPressed: () {
              try {
                final Map<String, dynamic> decoded =
                    jsonDecode(importController.text) as Map<String, dynamic>;
                if (decoded.containsKey('pages')) {
                  _saveState();
                  setState(() {
                    _editorLayout = TrackLayout.fromJson(decoded);
                    if (_editorLayout.sectors.isEmpty) {
                      _editorLayout.sectors.add(
                        TrackSector(id: 'sector_1', name: 'Sektor 1', grid: {}),
                      );
                    }
                    _currentPageIndex = 0;
                    _selection.clear();
                    _selectedSectionId = _editorLayout.sections.isNotEmpty
                        ? _editorLayout.sections.first.id
                        : null;
                  });
                  Navigator.pop(context);
                }
              } catch (_) {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(
                    content: Text('Ungültiges Sektoren-Format!'),
                    backgroundColor: Colors.red,
                  ),
                );
              }
            },
            child: const Text('Laden'),
          ),
        ],
      ),
    );
  }

  List<String> _getAvailableConnectionLabels(String currentKey) {
    final counts = <String, int>{};
    final display = <String, String>{};

    for (int i = 0; i < _sectors.length; i++) {
      _sectors[i].grid.forEach((k, t) {
        if (i == _currentPageIndex && k == currentKey) return;
        if (t.type == TileType.connection) {
          final trimmed = t.label.trim();
          if (trimmed.isEmpty) return;
          final norm = trimmed.toLowerCase();
          counts[norm] = (counts[norm] ?? 0) + 1;
          display.putIfAbsent(norm, () => trimmed);
        }
      });
    }

    final singleLabels = counts.entries
        .where((e) => e.value == 1)
        .map((e) => display[e.key]!)
        .toList()
      ..sort();
    return singleLabels;
  }

  void _showLabelDialog(String key, TrackTile tile) {
    final TextEditingController ctrl = TextEditingController(text: tile.label);
    int selectedColor = tile.labelColor;
    final bool isConnection = tile.type == TileType.connection;
    final List<String> suggestedLabels =
        isConnection ? _getAvailableConnectionLabels(key) : const [];

    const List<int> colors = [
      0xFFFFFF00,
      0xFFFFFFFF,
      0xFFFF5252,
      0xFF69F0AE,
      0xFF448AFF,
      0xFFFFAB40,
      0xFFFF4081,
    ];

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (context, setDialogState) {
          return AlertDialog(
            title: Text(
              isConnection ? 'Gleisanschluss benennen' : 'Gleisnummer / Name',
            ),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  controller: ctrl,
                  autofocus: true,
                  decoration: InputDecoration(
                    border: const OutlineInputBorder(),
                    hintText: isConnection
                        ? 'z.B. A1 (gleiches Label verbindet 2 Anschlüsse)'
                        : 'z.B. W1 oder Gl. 3',
                  ),
                ),
                if (suggestedLabels.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  const Text(
                    'Offene Anschlüsse aus anderen Sektoren:',
                    style: TextStyle(fontSize: 12, color: Colors.grey),
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: suggestedLabels
                        .map(
                          (lbl) => ActionChip(
                            label: Text(lbl),
                            onPressed: () {
                              ctrl.text = lbl;
                              setDialogState(() {});
                            },
                          ),
                        )
                        .toList(),
                  ),
                ],
                const SizedBox(height: 16),
                const Text(
                  'Farbe wählen:',
                  style: TextStyle(fontSize: 12, color: Colors.grey),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 12,
                  runSpacing: 12,
                  children: colors
                      .map(
                        (c) => GestureDetector(
                          onTap: () => setDialogState(() => selectedColor = c),
                          child: Container(
                            width: 32,
                            height: 32,
                            decoration: BoxDecoration(
                              color: Color(c),
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: selectedColor == c
                                    ? Colors.white
                                    : Colors.transparent,
                                width: 3,
                              ),
                            ),
                          ),
                        ),
                      )
                      .toList(),
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Abbrechen'),
              ),
              ElevatedButton(
                onPressed: () {
                  _saveState();
                  setState(() {
                    _localGrid[key]!.label = ctrl.text.trim();
                    _localGrid[key]!.labelColor = selectedColor;
                  });
                  Navigator.pop(ctx);
                },
                child: const Text('Speichern'),
              ),
            ],
          );
        },
      ),
    );
  }

  // --- GLEISBELEGTMELDER / ABSCHNITTE DIALOG ---
  void _showSectionDialog({TrackSection? existing}) {
    final nameCtrl = TextEditingController(
      text: existing?.name ?? 'Abschnitt ${_editorLayout.sections.length + 1}',
    );
    final sensorCtrl = TextEditingController(text: existing?.sensorId ?? '');
    int selectedColor = existing?.color ??
        _paletteColors[_editorLayout.sections.length % _paletteColors.length];

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: Text(
            existing == null
                ? 'Neuer Gleisbelegtmelder'
                : 'Abschnitt bearbeiten',
          ),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  controller: nameCtrl,
                  autofocus: true,
                  decoration: const InputDecoration(
                    labelText: 'Abschnittsname',
                    hintText: 'z.B. Gleis 1 oder Block Nord',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: sensorCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Sensor-ID (optional, leer = manuell)',
                    hintText: 'z.B. S1 oder HUB1:IN2',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 14),
                const Text(
                  'Markierungsfarbe im Editor:',
                  style: TextStyle(fontSize: 12, color: Colors.grey),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  children: _paletteColors
                      .map(
                        (c) => GestureDetector(
                          onTap: () => setDialogState(() => selectedColor = c),
                          child: Container(
                            width: 30,
                            height: 30,
                            decoration: BoxDecoration(
                              color: Color(c),
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: selectedColor == c
                                    ? Colors.white
                                    : Colors.transparent,
                                width: 3,
                              ),
                            ),
                          ),
                        ),
                      )
                      .toList(),
                ),
              ],
            ),
          ),
          actions: [
            if (existing != null)
              TextButton(
                onPressed: () {
                  _saveState();
                  setState(() {
                    _editorLayout.sections
                        .removeWhere((s) => s.id == existing.id);
                    for (final sig in _editorLayout.signals) {
                      if (sig.sectionId == existing.id) {
                        sig.sectionId = null;
                      }
                    }
                    _selectedSectionId = _editorLayout.sections.isNotEmpty
                        ? _editorLayout.sections.first.id
                        : null;
                  });
                  Navigator.pop(ctx);
                },
                child: const Text(
                  'Löschen',
                  style: TextStyle(color: Colors.redAccent),
                ),
              ),
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Abbrechen'),
            ),
            ElevatedButton(
              onPressed: () {
                final name = nameCtrl.text.trim();
                if (name.isEmpty) return;
                _saveState();
                setState(() {
                  if (existing != null) {
                    existing.name = name;
                    existing.sensorId = sensorCtrl.text.trim();
                    existing.color = selectedColor;
                  } else {
                    final newSec = TrackSection(
                      id: 'sec_${DateTime.now().microsecondsSinceEpoch}',
                      name: name,
                      sensorId: sensorCtrl.text.trim(),
                      color: selectedColor,
                    );
                    _editorLayout.sections.add(newSec);
                    _selectedSectionId = newSec.id;
                  }
                });
                Navigator.pop(ctx);
              },
              child: const Text('Speichern'),
            ),
          ],
        ),
      ),
    );
  }

  // --- SIGNALE DIALOG (AUFSATZ AUF BESTEHENDE GLEISKACHEL) ---
  List<int> _validDirectionsForTile(String key, TrackTile tile) {
    final pt = TrackGeometry.parseKey(key);
    final segs = TrackGeometry.getSegments(pt.x, pt.y, tile);
    final dirs = <int>{};
    for (final s in segs) {
      dirs.add(s.outDirB);
      dirs.add(s.outDirA);
    }
    return dirs.toList()..sort();
  }

  void _showTileSignalsDialog(String key, TrackTile tile) {
    final ref = SectorTileRef(_currentPageIndex, key);
    final validDirs = _validDirectionsForTile(key, tile);

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (context, setDialogState) {
          final tileSignals = _editorLayout.signalsAtTile(ref);
          final usedDirs = tileSignals.map((s) => s.travelDir).toSet();
          final availableDirs =
              validDirs.where((d) => !usedDirs.contains(d)).toList();

          return AlertDialog(
            title: Text('Signale auf Gleis [$key]'),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Signale sitzen richtungsgebunden auf dieser Kachel (bis zu 2 gegenläufige Signale möglich).',
                    style: TextStyle(fontSize: 12, color: Colors.grey),
                  ),
                  const SizedBox(height: 12),
                  if (tileSignals.isEmpty)
                    const Text('Noch kein Signal auf dieser Gleiskachel.')
                  else
                    ...tileSignals.map(
                      (sig) => Card(
                        margin: const EdgeInsets.only(bottom: 8),
                        child: ListTile(
                          dense: true,
                          leading: const Icon(
                            Icons.traffic,
                            color: Colors.greenAccent,
                          ),
                          title: Text(
                            sig.label.isNotEmpty ? sig.label : 'Signal',
                            style: const TextStyle(fontWeight: FontWeight.bold),
                          ),
                          subtitle: Text(
                            'Richtung: ${_dirNames[sig.travelDir % 8]}'
                            '${sig.supportsHp2 ? ' · Hp2' : ''}'
                            '${sig.actuatorPort.isNotEmpty ? ' · Port: ${sig.actuatorPort}' : ''}',
                          ),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              IconButton(
                                icon: const Icon(Icons.edit, size: 18),
                                onPressed: () async {
                                  await _showEditSingleSignalDialog(
                                    ref: ref,
                                    validDirs: validDirs,
                                    existing: sig,
                                  );
                                  setDialogState(() {});
                                },
                              ),
                              IconButton(
                                icon: const Icon(
                                  Icons.delete_outline,
                                  size: 18,
                                  color: Colors.redAccent,
                                ),
                                onPressed: () {
                                  _saveState();
                                  setState(() {
                                    _editorLayout.signals
                                        .removeWhere((s) => s.id == sig.id);
                                  });
                                  setDialogState(() {});
                                },
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  if (tileSignals.length < 2 && availableDirs.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    ElevatedButton.icon(
                      icon: const Icon(Icons.add, size: 18),
                      label: Text(
                        tileSignals.isEmpty
                            ? 'Signal hinzufügen'
                            : 'Gegenläufiges Signal hinzufügen',
                      ),
                      onPressed: () async {
                        await _showEditSingleSignalDialog(
                          ref: ref,
                          validDirs: availableDirs,
                        );
                        setDialogState(() {});
                      },
                    ),
                  ],
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Schließen'),
              ),
            ],
          );
        },
      ),
    );
  }

  Future<void> _showEditSingleSignalDialog({
    required SectorTileRef ref,
    required List<int> validDirs,
    TrackSignal? existing,
  }) async {
    final labelCtrl = TextEditingController(
      text: existing?.label ?? 'S${_editorLayout.signals.length + 1}',
    );
    final portCtrl = TextEditingController(text: existing?.actuatorPort ?? '');
    int selectedDir = existing?.travelDir ?? validDirs.first;
    if (!validDirs.contains(selectedDir)) {
      selectedDir = validDirs.first;
    }

    // Default to the first section containing this tile if available.
    String? selectedSectionId = existing?.sectionId;
    if (existing == null) {
      final tileSecs = _editorLayout.sectionsForTile(ref);
      if (tileSecs.isNotEmpty) selectedSectionId = tileSecs.first.id;
    }
    bool supportsHp2 = existing?.supportsHp2 ?? false;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: Text(
            existing == null ? 'Neues Signal' : 'Signal bearbeiten',
          ),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  controller: labelCtrl,
                  autofocus: true,
                  decoration: const InputDecoration(
                    labelText: 'Signalname',
                    hintText: 'z.B. A1, N2, Einfahrt',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<int>(
                  initialValue: selectedDir,
                  decoration: const InputDecoration(
                    labelText: 'Fahrtrichtung',
                    border: OutlineInputBorder(),
                  ),
                  items: validDirs
                      .map(
                        (d) => DropdownMenuItem(
                          value: d,
                          child: Text(_dirNames[d % 8]),
                        ),
                      )
                      .toList(),
                  onChanged: (val) {
                    if (val != null) setDialogState(() => selectedDir = val);
                  },
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String?>(
                  initialValue: _editorLayout.sections
                          .any((s) => s.id == selectedSectionId)
                      ? selectedSectionId
                      : null,
                  decoration: const InputDecoration(
                    labelText: 'Zugeordneter Abschnitt (Haltfall)',
                    border: OutlineInputBorder(),
                  ),
                  items: [
                    const DropdownMenuItem<String?>(
                      value: null,
                      child: Text('Kein Abschnitt zugeordnet'),
                    ),
                    ..._editorLayout.sections.map(
                      (s) => DropdownMenuItem<String?>(
                        value: s.id,
                        child: Text(s.name),
                      ),
                    ),
                  ],
                  onChanged: (val) =>
                      setDialogState(() => selectedSectionId = val),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: portCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Aktor-Port (optional)',
                    hintText: 'z.B. SIG1 oder HUB1:C',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 6),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  value: supportsHp2,
                  title: const Text(
                    'Hp2 bei abzweigender Weiche',
                    style: TextStyle(fontSize: 13),
                  ),
                  onChanged: (v) =>
                      setDialogState(() => supportsHp2 = v ?? false),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Abbrechen'),
            ),
            ElevatedButton(
              onPressed: () {
                _saveState();
                setState(() {
                  if (existing != null) {
                    final idx = _editorLayout.signals
                        .indexWhere((s) => s.id == existing.id);
                    if (idx != -1) {
                      _editorLayout.signals[idx] = TrackSignal(
                        id: existing.id,
                        tileRef: ref,
                        travelDir: selectedDir,
                        label: labelCtrl.text.trim(),
                        sectionId: selectedSectionId,
                        actuatorPort: portCtrl.text.trim(),
                        supportsHp2: supportsHp2,
                      );
                    }
                  } else {
                    _editorLayout.signals.add(
                      TrackSignal(
                        id: 'sig_${DateTime.now().microsecondsSinceEpoch}',
                        tileRef: ref,
                        travelDir: selectedDir,
                        label: labelCtrl.text.trim(),
                        sectionId: selectedSectionId,
                        actuatorPort: portCtrl.text.trim(),
                        supportsHp2: supportsHp2,
                      ),
                    );
                  }
                });
                Navigator.pop(ctx);
              },
              child: const Text('Speichern'),
            ),
          ],
        ),
      ),
    );
  }

  void _renameCurrentPage() {
    final TextEditingController ctrl =
        TextEditingController(text: _currentPageName);
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Sektor umbenennen'),
        content: TextField(controller: ctrl, autofocus: true),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Abbrechen'),
          ),
          ElevatedButton(
            onPressed: () {
              if (ctrl.text.isNotEmpty) {
                _saveState();
                setState(() => _sectors[_currentPageIndex].name = ctrl.text);
              }
              Navigator.pop(ctx);
            },
            child: const Text('Speichern'),
          ),
        ],
      ),
    );
  }

  void _deleteCurrentPage() {
    if (_sectors.length <= 1) return;
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Sektor löschen?'),
        content: Text('Soll "$_currentPageName" wirklich gelöscht werden?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Abbrechen'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: Colors.redAccent),
            onPressed: () {
              _saveState();
              setState(() {
                final removedIdx = _currentPageIndex;
                _sectors.removeAt(removedIdx);
                // Re-index section & signal pageIndex references above removedIdx
                for (final sec in _editorLayout.sections) {
                  sec.tiles = sec.tiles
                      .where((r) => r.pageIndex != removedIdx)
                      .map(
                        (r) => r.pageIndex > removedIdx
                            ? SectorTileRef(r.pageIndex - 1, r.tileKey)
                            : r,
                      )
                      .toSet();
                }
                final updatedSignals = <TrackSignal>[];
                for (final sig in _editorLayout.signals) {
                  if (sig.tileRef.pageIndex == removedIdx) continue;
                  final nextRef = sig.tileRef.pageIndex > removedIdx
                      ? SectorTileRef(
                          sig.tileRef.pageIndex - 1,
                          sig.tileRef.tileKey,
                        )
                      : sig.tileRef;
                  updatedSignals.add(
                    TrackSignal(
                      id: sig.id,
                      tileRef: nextRef,
                      travelDir: sig.travelDir,
                      label: sig.label,
                      sectionId: sig.sectionId,
                      actuatorPort: sig.actuatorPort,
                      supportsHp2: sig.supportsHp2,
                    ),
                  );
                }
                _editorLayout.signals
                  ..clear()
                  ..addAll(updatedSignals);

                if (_currentPageIndex >= _sectors.length) {
                  _currentPageIndex = _sectors.length - 1;
                }
                _selection.clear();
              });
              Navigator.pop(ctx);
            },
            child: const Text('Löschen'),
          ),
        ],
      ),
    );
  }

  Offset _clampGridPoint(Offset rawGrid) {
    return Offset(
      rawGrid.dx.round().clamp(0, _maxGridX).toDouble(),
      rawGrid.dy.round().clamp(0, _maxGridY).toDouble(),
    );
  }

  String _snapKeyFromLocal(Offset pos) {
    final gx = (pos.dx / _snapSize).round().clamp(0, _maxGridX);
    final gy = (pos.dy / _snapSize).round().clamp(0, _maxGridY);
    return '$gx,$gy';
  }

  void _placeOrRotateAtKey(String key) {
    _saveState();
    setState(() {
      if (_localGrid.containsKey(key)) {
        _localGrid[key]!.rotation = (_localGrid[key]!.rotation + 1) % 8;
      } else {
        _localGrid[key] = TrackTile(type: _selectedType);
      }
    });
  }

  Rect? _getSelectionBounds() {
    if (_selection.isEmpty) return null;
    double minX = double.infinity;
    double minY = double.infinity;
    double maxX = -double.infinity;
    double maxY = -double.infinity;
    for (final key in _selection) {
      final parts = key.split(',');
      final double px = double.parse(parts[0]) * _snapSize;
      final double py = double.parse(parts[1]) * _snapSize;
      if (px < minX) minX = px;
      if (py < minY) minY = py;
      if (px > maxX) maxX = px;
      if (py > maxY) maxY = py;
    }
    const double buffer = _tileSize / 2;
    return Rect.fromLTRB(
      minX - buffer,
      minY - buffer,
      maxX + buffer,
      maxY + buffer,
    );
  }

  void _onTapUp(TapUpDetails details) {
    final Offset pos = details.localPosition;

    if (_activeTool != EditorTool.pointer && _selection.isNotEmpty) {
      setState(() => _selection.clear());
    }

    if (_activeTool == EditorTool.section) {
      final activeSec = _activeSection;
      if (activeSec == null) {
        _showSectionDialog();
        return;
      }
      final hitKey = TrackGeometry.findTileAt(pos, _localGrid, _snapSize);
      if (hitKey != null) {
        final ref = SectorTileRef(_currentPageIndex, hitKey);
        _saveState();
        setState(() {
          if (activeSec.tiles.contains(ref)) {
            activeSec.tiles.remove(ref);
          } else {
            activeSec.tiles.add(ref);
          }
        });
      }
      return;
    }

    if (_activeTool == EditorTool.signal) {
      final hitKey = TrackGeometry.findTileAt(pos, _localGrid, _snapSize);
      if (hitKey != null) {
        _showTileSignalsDialog(hitKey, _localGrid[hitKey]!);
      }
      return;
    }

    if (_activeTool == EditorTool.label) {
      final hitKey = TrackGeometry.findTileAt(pos, _localGrid, _snapSize);
      if (hitKey != null) {
        _showLabelDialog(hitKey, _localGrid[hitKey]!);
      }
      return;
    }

    if (_activeTool == EditorTool.delete) {
      final hitKey = TrackGeometry.findTileAt(pos, _localGrid, _snapSize);
      if (hitKey != null) {
        _saveState();
        setState(() {
          _localGrid.remove(hitKey);
          _pruneOrphanedRefs();
        });
      }
      return;
    }

    if (_activeTool == EditorTool.build) {
      final String exactKey = _snapKeyFromLocal(pos);
      _placeOrRotateAtKey(exactKey);
      return;
    }

    if (_activeTool == EditorTool.pointer) {
      final hitKey = TrackGeometry.findTileAt(pos, _localGrid, _snapSize);
      setState(() {
        if (hitKey != null) {
          _selection = {hitKey};
        } else {
          _selection.clear();
        }
      });
    }
  }

  void _onPanStart(DragStartDetails details) {
    if (_activeTool == EditorTool.label ||
        _activeTool == EditorTool.signal ||
        _activeTool == EditorTool.pan) {
      return;
    }

    final Offset pos = details.localPosition;

    if (_activeTool == EditorTool.section) {
      _hasSavedDragSectionState = false;
      final activeSec = _activeSection;
      if (activeSec == null) return;
      final hitKey = TrackGeometry.findTileAt(pos, _localGrid, _snapSize);
      if (hitKey != null) {
        final ref = SectorTileRef(_currentPageIndex, hitKey);
        _dragSectionAssignMode = !activeSec.tiles.contains(ref);
        _saveState();
        _hasSavedDragSectionState = true;
        setState(() {
          if (_dragSectionAssignMode) {
            activeSec.tiles.add(ref);
          } else {
            activeSec.tiles.remove(ref);
          }
        });
      }
      return;
    }

    if (_activeTool == EditorTool.delete) {
      _hasSavedDragDeleteState = false;
      final hitKey = TrackGeometry.findTileAt(pos, _localGrid, _snapSize);
      if (hitKey != null) {
        _saveState();
        _hasSavedDragDeleteState = true;
        setState(() {
          _localGrid.remove(hitKey);
          _pruneOrphanedRefs();
        });
      }
      return;
    }

    if (_activeTool == EditorTool.build) {
      final snapped = _clampGridPoint(
        Offset(pos.dx / _snapSize, pos.dy / _snapSize),
      );
      setState(() {
        _buildStartGrid = snapped;
        _buildCurrentGrid = snapped;
      });
      return;
    }

    if (_activeTool == EditorTool.pointer) {
      final hitKey = TrackGeometry.findTileAt(pos, _localGrid, _snapSize);
      final Rect? selBounds = _getSelectionBounds();
      final bool inBounds = selBounds != null && selBounds.contains(pos);

      setState(() {
        if (inBounds || (hitKey != null && _selection.contains(hitKey))) {
          _isDraggingTiles = true;
          _dragStartLocal = pos;
          _dragCurrentLocal = pos;
        } else if (hitKey != null) {
          _selection = {hitKey};
          _isDraggingTiles = true;
          _dragStartLocal = pos;
          _dragCurrentLocal = pos;
        } else {
          _selection.clear();
          _isDraggingTiles = false;
          _marqueeStart = pos;
          _marqueeEnd = pos;
        }
      });
    }
  }

  void _onPanUpdate(DragUpdateDetails details) {
    if (_activeTool == EditorTool.label ||
        _activeTool == EditorTool.signal ||
        _activeTool == EditorTool.pan) {
      return;
    }

    final Offset pos = details.localPosition;

    if (_activeTool == EditorTool.section) {
      final activeSec = _activeSection;
      if (activeSec == null) return;
      final hitKey = TrackGeometry.findTileAt(pos, _localGrid, _snapSize);
      if (hitKey != null) {
        final ref = SectorTileRef(_currentPageIndex, hitKey);
        final alreadyIn = activeSec.tiles.contains(ref);
        if (_dragSectionAssignMode && !alreadyIn) {
          if (!_hasSavedDragSectionState) {
            _saveState();
            _hasSavedDragSectionState = true;
          }
          setState(() => activeSec.tiles.add(ref));
        } else if (!_dragSectionAssignMode && alreadyIn) {
          if (!_hasSavedDragSectionState) {
            _saveState();
            _hasSavedDragSectionState = true;
          }
          setState(() => activeSec.tiles.remove(ref));
        }
      }
      return;
    }

    if (_activeTool == EditorTool.delete) {
      final hitKey = TrackGeometry.findTileAt(pos, _localGrid, _snapSize);
      if (hitKey != null) {
        if (!_hasSavedDragDeleteState) {
          _saveState();
          _hasSavedDragDeleteState = true;
        }
        setState(() {
          _localGrid.remove(hitKey);
          _pruneOrphanedRefs();
        });
      }
      return;
    }

    setState(() {
      if (_activeTool == EditorTool.build) {
        _buildCurrentGrid = _clampGridPoint(
          Offset(pos.dx / _snapSize, pos.dy / _snapSize),
        );
      } else if (_activeTool == EditorTool.pointer) {
        if (_isDraggingTiles) {
          _dragCurrentLocal = pos;
        } else {
          _marqueeEnd = pos;
        }
      }
    });
  }

  void _onPanEnd(DragEndDetails details) {
    if (_activeTool == EditorTool.label ||
        _activeTool == EditorTool.signal ||
        _activeTool == EditorTool.pan) {
      return;
    }

    if (_activeTool == EditorTool.section) {
      _hasSavedDragSectionState = false;
      return;
    }

    if (_activeTool == EditorTool.delete) {
      _hasSavedDragDeleteState = false;
      return;
    }

    if (_activeTool == EditorTool.build && _buildStartGrid != null) {
      final newTiles = _getBuildPreview();
      final startGrid = _buildStartGrid!;
      if (newTiles.isNotEmpty) {
        _saveState();
        setState(() {
          for (final t in newTiles) {
            _localGrid[t.key] = t.value;
          }
          _buildStartGrid = null;
          _buildCurrentGrid = null;
        });
      } else {
        setState(() {
          _buildStartGrid = null;
          _buildCurrentGrid = null;
        });
        _placeOrRotateAtKey('${startGrid.dx.toInt()},${startGrid.dy.toInt()}');
      }
      return;
    }

    if (_activeTool == EditorTool.pointer) {
      setState(() {
        if (_isDraggingTiles) {
          final Offset diff = _dragCurrentLocal - _dragStartLocal;
          final int dxSteps = (diff.dx / _snapSize).round();
          final int dySteps = (diff.dy / _snapSize).round();

          if (dxSteps != 0 || dySteps != 0) {
            _saveState();
            final Map<String, TrackTile> tempGrid = Map.from(_localGrid);
            final Set<String> newSelection = {};
            final List<MapEntry<String, TrackTile>> movingTiles = [];
            final Map<String, String> movedKeyMap = {};
            for (final key in _selection) {
              if (tempGrid.containsKey(key)) {
                movingTiles.add(MapEntry(key, tempGrid.remove(key)!));
              }
            }
            for (final entry in movingTiles) {
              final parts = entry.key.split(',');
              final nx = (int.parse(parts[0]) + dxSteps).clamp(0, _maxGridX);
              final ny = (int.parse(parts[1]) + dySteps).clamp(0, _maxGridY);
              final String nKey = '$nx,$ny';
              tempGrid[nKey] = entry.value;
              newSelection.add(nKey);
              movedKeyMap[entry.key] = nKey;
            }
            _localGrid = tempGrid;
            _selection = newSelection;

            // Keep section & signal attachments in sync with moved tiles!
            for (final sec in _editorLayout.sections) {
              sec.tiles = sec.tiles.map((ref) {
                if (ref.pageIndex == _currentPageIndex &&
                    movedKeyMap.containsKey(ref.tileKey)) {
                  return SectorTileRef(
                    _currentPageIndex,
                    movedKeyMap[ref.tileKey]!,
                  );
                }
                return ref;
              }).toSet();
            }
            for (int i = 0; i < _editorLayout.signals.length; i++) {
              final sig = _editorLayout.signals[i];
              if (sig.tileRef.pageIndex == _currentPageIndex &&
                  movedKeyMap.containsKey(sig.tileRef.tileKey)) {
                _editorLayout.signals[i] = TrackSignal(
                  id: sig.id,
                  tileRef: SectorTileRef(
                    _currentPageIndex,
                    movedKeyMap[sig.tileRef.tileKey]!,
                  ),
                  travelDir: sig.travelDir,
                  label: sig.label,
                  sectionId: sig.sectionId,
                  actuatorPort: sig.actuatorPort,
                  supportsHp2: sig.supportsHp2,
                );
              }
            }
          }
          _isDraggingTiles = false;
          _dragStartLocal = Offset.zero;
          _dragCurrentLocal = Offset.zero;
        } else if (_marqueeStart != null && _marqueeEnd != null) {
          final Rect selectionRect =
              Rect.fromPoints(_marqueeStart!, _marqueeEnd!);
          _selection.clear();
          _localGrid.forEach((key, tile) {
            final parts = key.split(',');
            final pt = Offset(
              double.parse(parts[0]) * _snapSize,
              double.parse(parts[1]) * _snapSize,
            );
            if (selectionRect.contains(pt)) {
              _selection.add(key);
            }
          });
          _marqueeStart = null;
          _marqueeEnd = null;
        }
      });
    }
  }

  void _onPanCancel() {
    setState(() {
      _buildStartGrid = null;
      _buildCurrentGrid = null;
      _isDraggingTiles = false;
      _hasSavedDragDeleteState = false;
      _hasSavedDragSectionState = false;
      _dragStartLocal = Offset.zero;
      _dragCurrentLocal = Offset.zero;
      _marqueeStart = null;
      _marqueeEnd = null;
    });
  }

  List<MapEntry<String, TrackTile>> _getBuildPreview() {
    if (_buildStartGrid == null || _buildCurrentGrid == null) return [];
    final double dx = _buildCurrentGrid!.dx - _buildStartGrid!.dx;
    final double dy = _buildCurrentGrid!.dy - _buildStartGrid!.dy;
    if (dx == 0 && dy == 0) return [];

    final double angle = math.atan2(dy, dx);
    final int octant = ((angle / (math.pi / 4)).round() + 8) % 8;

    int stepX = 0;
    int stepY = 0;
    switch (octant) {
      case 0:
        stepX = 2;
        stepY = 0;
        break;
      case 1:
        stepX = 2;
        stepY = 2;
        break;
      case 2:
        stepX = 0;
        stepY = 2;
        break;
      case 3:
        stepX = -2;
        stepY = 2;
        break;
      case 4:
        stepX = -2;
        stepY = 0;
        break;
      case 5:
        stepX = -2;
        stepY = -2;
        break;
      case 6:
        stepX = 0;
        stepY = -2;
        break;
      case 7:
        stepX = 2;
        stepY = -2;
        break;
    }

    final int rotation = octant;
    final List<MapEntry<String, TrackTile>> tiles = [];

    if (_selectedType == TileType.halfStraight) {
      stepX ~/= 2;
      stepY ~/= 2;
      final int nTiles = (stepX != 0)
          ? (dx / stepX).abs().round()
          : (dy / stepY).abs().round();
      for (int i = 0; i < nTiles; i++) {
        final gx = _buildStartGrid!.dx.toInt() + (i + 1) * stepX;
        final gy = _buildStartGrid!.dy.toInt() + (i + 1) * stepY;
        if (gx >= 0 && gx <= _maxGridX && gy >= 0 && gy <= _maxGridY) {
          tiles.add(
            MapEntry(
              '$gx,$gy',
              TrackTile(type: _selectedType, rotation: rotation),
            ),
          );
        }
      }
    } else if (_selectedType == TileType.buffer ||
        _selectedType == TileType.connection) {
      final gx = _buildStartGrid!.dx.toInt() + (stepX ~/ 2);
      final gy = _buildStartGrid!.dy.toInt() + (stepY ~/ 2);
      if (gx >= 0 && gx <= _maxGridX && gy >= 0 && gy <= _maxGridY) {
        tiles.add(
          MapEntry(
            '$gx,$gy',
            TrackTile(type: _selectedType, rotation: rotation),
          ),
        );
      }
    } else {
      final int nTiles = (stepX != 0)
          ? (dx / stepX).abs().round()
          : (dy / stepY).abs().round();
      for (int i = 0; i < nTiles; i++) {
        final gx = _buildStartGrid!.dx.toInt() + i * stepX + (stepX ~/ 2);
        final gy = _buildStartGrid!.dy.toInt() + i * stepY + (stepY ~/ 2);
        if (gx >= 0 && gx <= _maxGridX && gy >= 0 && gy <= _maxGridY) {
          tiles.add(
            MapEntry(
              '$gx,$gy',
              TrackTile(type: _selectedType, rotation: rotation),
            ),
          );
        }
      }
    }
    return tiles;
  }

  String _getTileName(TileType type) {
    switch (type) {
      case TileType.straight:
        return 'Schiene';
      case TileType.halfStraight:
        return '1/2 Schiene';
      case TileType.switchLeft:
        return 'Weiche L';
      case TileType.switchRight:
        return 'Weiche R';
      case TileType.crossing:
        return 'Kreuzung';
      case TileType.doubleSlip:
        return 'DKW';
      case TileType.threeWay:
        return '3-Wege';
      case TileType.buffer:
        return 'Prellbock';
      case TileType.connection:
        return 'Anschluss';
    }
  }

  Map<String, Color> _buildEditorSectionColors() {
    final map = <String, Color>{};
    for (final sec in _editorLayout.sections) {
      final bool isSelected =
          _activeTool == EditorTool.section && sec.id == _selectedSectionId;
      final double alpha = isSelected ? 0.50 : 0.20;
      for (final ref in sec.tiles) {
        if (ref.pageIndex == _currentPageIndex) {
          if (isSelected || !map.containsKey(ref.tileKey)) {
            map[ref.tileKey] = Color(sec.color).withValues(alpha: alpha);
          }
        }
      }
    }
    return map;
  }

  Widget _buildPageControls(bool isDark) {
    return Container(
      color: isDark ? Colors.grey[900] : Colors.grey[200],
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Expanded(
            child: Row(
              children: [
                Icon(
                  Icons.layers,
                  size: 18,
                  color: isDark ? Colors.white70 : Colors.black87,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    'Sektor: $_currentPageName',
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      color: isDark ? Colors.white : Colors.black87,
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.edit, size: 16),
                  tooltip: 'Sektor umbenennen',
                  visualDensity: VisualDensity.compact,
                  onPressed: _renameCurrentPage,
                ),
                if (_sectors.length > 1)
                  IconButton(
                    icon: const Icon(
                      Icons.delete_outline,
                      size: 16,
                      color: Colors.redAccent,
                    ),
                    tooltip: 'Sektor löschen',
                    visualDensity: VisualDensity.compact,
                    onPressed: _deleteCurrentPage,
                  ),
              ],
            ),
          ),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              IconButton(
                icon: const Icon(Icons.arrow_left),
                visualDensity: VisualDensity.compact,
                onPressed: _currentPageIndex > 0
                    ? () => setState(() {
                          _selection.clear();
                          _currentPageIndex--;
                        })
                    : null,
              ),
              Text(
                '${_currentPageIndex + 1} / ${_sectors.length}',
                style: TextStyle(color: isDark ? Colors.white : Colors.black87),
              ),
              IconButton(
                icon: const Icon(Icons.arrow_right),
                visualDensity: VisualDensity.compact,
                onPressed: _currentPageIndex < _sectors.length - 1
                    ? () => setState(() {
                          _selection.clear();
                          _currentPageIndex++;
                        })
                    : null,
              ),
              const SizedBox(width: 8),
              ElevatedButton.icon(
                icon: const Icon(Icons.add, size: 16),
                label: const Text('Neu'),
                style: ElevatedButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                ),
                onPressed: () {
                  _saveState();
                  setState(() {
                    _sectors.add(
                      TrackSector(
                        id: 'sector_${DateTime.now().microsecondsSinceEpoch}',
                        name: 'Sektor ${_sectors.length + 1}',
                        grid: {},
                      ),
                    );
                    _currentPageIndex = _sectors.length - 1;
                    _selection.clear();
                  });
                },
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildToolButton({
    required IconData icon,
    required String tooltip,
    required bool isSelected,
    required Color activeColor,
    required Color inactiveColor,
    required VoidCallback onPressed,
  }) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onPressed,
        borderRadius: BorderRadius.circular(8),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            color: isSelected
                ? activeColor.withValues(alpha: 0.2)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: isSelected ? activeColor : Colors.transparent,
              width: 1.5,
            ),
          ),
          child: Icon(
            icon,
            size: 20,
            color: isSelected ? activeColor : inactiveColor,
          ),
        ),
      ),
    );
  }

  Widget _buildEditorToolbar(bool isDark) {
    final Color inactiveColor = isDark ? Colors.white70 : Colors.black87;
    return Container(
      width: double.infinity,
      color: isDark ? const Color(0xFF1E1E1E) : Colors.grey[100],
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            _buildToolButton(
              icon: Icons.edit,
              tooltip: 'Bauen (Tippen = Platzieren/Drehen, Ziehen = Linie)',
              isSelected: _activeTool == EditorTool.build,
              activeColor: Colors.blueAccent,
              inactiveColor: inactiveColor,
              onPressed: () => setState(() => _activeTool = EditorTool.build),
            ),
            const SizedBox(width: 4),
            _buildToolButton(
              icon: Icons.open_with,
              tooltip: 'Ansicht verschieben & zoomen',
              isSelected: _activeTool == EditorTool.pan,
              activeColor: Colors.blueAccent,
              inactiveColor: inactiveColor,
              onPressed: () => setState(() => _activeTool = EditorTool.pan),
            ),
            const SizedBox(width: 4),
            _buildToolButton(
              icon: Icons.pan_tool_alt,
              tooltip: 'Auswählen & Verschieben',
              isSelected: _activeTool == EditorTool.pointer,
              activeColor: Colors.blueAccent,
              inactiveColor: inactiveColor,
              onPressed: () => setState(() => _activeTool = EditorTool.pointer),
            ),
            const SizedBox(width: 4),
            _buildToolButton(
              icon: Icons.label,
              tooltip: 'Beschriften',
              isSelected: _activeTool == EditorTool.label,
              activeColor: Colors.amber,
              inactiveColor: inactiveColor,
              onPressed: () => setState(() => _activeTool = EditorTool.label),
            ),
            const SizedBox(width: 4),
            _buildToolButton(
              icon: Icons.sensors,
              tooltip: 'Gleisbelegtmelder / Abschnitte',
              isSelected: _activeTool == EditorTool.section,
              activeColor: Colors.cyanAccent,
              inactiveColor: inactiveColor,
              onPressed: () => setState(() {
                _activeTool = EditorTool.section;
                if (_selectedSectionId == null &&
                    _editorLayout.sections.isNotEmpty) {
                  _selectedSectionId = _editorLayout.sections.first.id;
                }
              }),
            ),
            const SizedBox(width: 4),
            _buildToolButton(
              icon: Icons.traffic,
              tooltip: 'Signale (Aufsatz auf Gleiskachel)',
              isSelected: _activeTool == EditorTool.signal,
              activeColor: Colors.greenAccent,
              inactiveColor: inactiveColor,
              onPressed: () => setState(() => _activeTool = EditorTool.signal),
            ),
            const SizedBox(width: 4),
            _buildToolButton(
              icon: Icons.delete,
              tooltip: 'Löschen (Auswahl löschen oder Tippen/Ziehen)',
              isSelected: _activeTool == EditorTool.delete,
              activeColor: Colors.redAccent,
              inactiveColor: inactiveColor,
              onPressed: () {
                if (_selection.isNotEmpty) {
                  _saveState();
                  setState(() {
                    for (final k in _selection) {
                      _localGrid.remove(k);
                    }
                    _selection.clear();
                    _pruneOrphanedRefs();
                  });
                } else {
                  setState(() => _activeTool = EditorTool.delete);
                }
              },
            ),
            const SizedBox(width: 12),
            Container(
              width: 1,
              height: 24,
              color: Colors.grey.withValues(alpha: 0.4),
            ),
            const SizedBox(width: 8),
            IconButton(
              icon: Icon(Icons.zoom_out, size: 20, color: inactiveColor),
              tooltip: 'Herauszoomen',
              visualDensity: VisualDensity.compact,
              onPressed: () => _zoomBy(0.8),
            ),
            IconButton(
              icon: Icon(
                Icons.center_focus_strong,
                size: 18,
                color: inactiveColor,
              ),
              tooltip: 'Ansicht zurücksetzen',
              visualDensity: VisualDensity.compact,
              onPressed: _resetView,
            ),
            IconButton(
              icon: Icon(Icons.zoom_in, size: 20, color: inactiveColor),
              tooltip: 'Hineinzoomen',
              visualDensity: VisualDensity.compact,
              onPressed: () => _zoomBy(1.25),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildContextPaletteBar(bool isDark) {
    if (_activeTool == EditorTool.section) {
      return Container(
        width: double.infinity,
        color: isDark ? Colors.grey[900] : Colors.grey[200],
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              ElevatedButton.icon(
                icon: const Icon(Icons.add, size: 16),
                label: const Text('Abschnitt'),
                style: ElevatedButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                ),
                onPressed: () => _showSectionDialog(),
              ),
              const SizedBox(width: 8),
              if (_editorLayout.sections.isEmpty)
                Text(
                  'Lege einen Abschnitt an und tippe dann Gleise an (auch sektorübergreifend).',
                  style: TextStyle(
                    fontSize: 12,
                    color: isDark ? Colors.white70 : Colors.black54,
                  ),
                )
              else
                ..._editorLayout.sections.map((sec) {
                  final bool isSel = sec.id == _selectedSectionId;
                  return Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: InputChip(
                      selected: isSel,
                      avatar: Container(
                        width: 12,
                        height: 12,
                        decoration: BoxDecoration(
                          color: Color(sec.color),
                          shape: BoxShape.circle,
                        ),
                      ),
                      label: Text('${sec.name} (${sec.tiles.length})'),
                      onSelected: (_) =>
                          setState(() => _selectedSectionId = sec.id),
                      deleteIcon: const Icon(Icons.edit, size: 15),
                      onDeleted: () => _showSectionDialog(existing: sec),
                    ),
                  );
                }),
            ],
          ),
        ),
      );
    }

    if (_activeTool == EditorTool.signal) {
      final pageSignalsCount = _editorLayout.signals
          .where((s) => s.tileRef.pageIndex == _currentPageIndex)
          .length;
      return Container(
        width: double.infinity,
        color: isDark ? Colors.grey[900] : Colors.grey[200],
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: Row(
          children: [
            const Icon(Icons.traffic, size: 18, color: Colors.greenAccent),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'Signal-Modus: Gleiskachel antippen zum Setzen/Bearbeiten (bis zu 2 gegenläufige Signale pro Kachel · $pageSignalsCount im Sektor).',
                style: TextStyle(
                  fontSize: 12,
                  color: isDark ? Colors.white70 : Colors.black87,
                ),
              ),
            ),
          ],
        ),
      );
    }

    return Container(
      width: double.infinity,
      color: isDark ? Colors.grey[900] : Colors.grey[200],
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: TileType.values
              .map(
                (type) => Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4.0),
                  child: ChoiceChip(
                    label: Text(_getTileName(type)),
                    selected:
                        _selectedType == type && _activeTool == EditorTool.build,
                    onSelected: (val) => setState(() {
                      _selectedType = type;
                      _activeTool = EditorTool.build;
                    }),
                  ),
                ),
              )
              .toList(),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final bool isDark = Theme.of(context).brightness == Brightness.dark;
    final bool isPanTool = _activeTool == EditorTool.pan;
    final pageSignals = _editorLayout.signals
        .where((s) => s.tileRef.pageIndex == _currentPageIndex)
        .toList();

    return Scaffold(
      appBar: AppBar(
        title: const Text('Gleisbau-Editor'),
        actions: [
          IconButton(
            icon: const Icon(Icons.undo),
            tooltip: 'Rückgängig',
            onPressed: _history.isNotEmpty ? _undo : null,
          ),
          IconButton(
            icon: const Icon(Icons.redo),
            tooltip: 'Wiederholen',
            onPressed: _redoHistory.isNotEmpty ? _redo : null,
          ),
          TextButton.icon(
            onPressed: () => widget.onSaveAndExit(_editorLayout.copy()),
            icon: const Icon(Icons.check_circle, color: Colors.greenAccent),
            label: const Text('Fertig'),
          ),
          PopupMenuButton<String>(
            onSelected: (value) {
              if (value == 'exit') widget.onSaveAndExit(_editorLayout.copy());
              if (value == 'export') _exportGrid();
              if (value == 'import') _importGrid();
            },
            itemBuilder: (BuildContext context) => const [
              PopupMenuItem(
                value: 'export',
                child: Row(
                  children: [
                    Icon(Icons.copy, color: Colors.blueAccent),
                    SizedBox(width: 8),
                    Text('Plan exportieren'),
                  ],
                ),
              ),
              PopupMenuItem(
                value: 'import',
                child: Row(
                  children: [
                    Icon(Icons.download, color: Colors.greenAccent),
                    SizedBox(width: 8),
                    Text('Plan importieren'),
                  ],
                ),
              ),
              PopupMenuDivider(),
              PopupMenuItem(
                value: 'exit',
                child: Row(
                  children: [
                    Icon(Icons.check_circle, color: Colors.greenAccent),
                    SizedBox(width: 8),
                    Text('Gleisbau beenden'),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
      body: Stack(
        children: [
          Column(
            children: [
              _buildPageControls(isDark),
              _buildEditorToolbar(isDark),
              _buildContextPaletteBar(isDark),
              Expanded(
                child: InteractiveViewer(
                  transformationController: _transformationController,
                  constrained: false,
                  boundaryMargin: const EdgeInsets.all(100),
                  minScale: 0.4,
                  maxScale: 2.5,
                  panEnabled: isPanTool,
                  scaleEnabled: isPanTool,
                  child: GestureDetector(
                    dragStartBehavior: DragStartBehavior.down,
                    onTapUp: isPanTool ? null : _onTapUp,
                    onPanStart: isPanTool ? null : _onPanStart,
                    onPanUpdate: isPanTool ? null : _onPanUpdate,
                    onPanEnd: isPanTool ? null : _onPanEnd,
                    onPanCancel: isPanTool ? null : _onPanCancel,
                    behavior: HitTestBehavior.opaque,
                    child: CustomPaint(
                      key: _canvasKey,
                      size: _canvasSize,
                      painter: TrackPainter(
                        grid: _localGrid,
                        selection: _selection,
                        editorSectionColors: _buildEditorSectionColors(),
                        signals: pageSignals,
                        snapSize: _snapSize,
                        tileSize: _tileSize,
                        dragOffset: _isDraggingTiles
                            ? (_dragCurrentLocal - _dragStartLocal)
                            : Offset.zero,
                        marqueeStart: _marqueeStart,
                        marqueeEnd: _marqueeEnd,
                        buildPreview: _getBuildPreview(),
                        isDarkMode: isDark,
                        isControlMode: false,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
          if (_selection.isNotEmpty)
            Positioned(
              bottom: 24,
              right: 24,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  FloatingActionButton(
                    heroTag: 'btn_rotate',
                    backgroundColor: Colors.blueAccent,
                    onPressed: _rotateSelectionBlock,
                    child: const Icon(Icons.rotate_right, color: Colors.white),
                  ),
                  const SizedBox(height: 16),
                  FloatingActionButton(
                    heroTag: 'btn_duplicate',
                    backgroundColor: Colors.green,
                    onPressed: _duplicateSelection,
                    child: const Icon(Icons.copy, color: Colors.white),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
