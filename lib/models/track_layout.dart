import '../services/pathfinding_service.dart';
import 'track_tile.dart';

/// Occupancy state of a monitored track section (Gleisbelegtmeldung).
enum OccupancyState {
  free,
  occupied,
  unknown,
}

/// Signal aspect (Signalbild). Starts with Hp0/Hp1, already prepared for Hp2.
enum SignalAspect {
  hp0, // Halt (Rot)
  hp1, // Fahrt (Grün)
  hp2, // Langsamfahrt (Grün-Gelb, vorbereitet)
}

/// A single sector (canvas page) within a [TrackLayout].
class TrackSector {
  final String id;
  String name;
  Map<String, TrackTile> grid;

  TrackSector({
    required this.id,
    required this.name,
    Map<String, TrackTile>? grid,
  }) : grid = grid ?? {};

  TrackSector copy() => TrackSector(
        id: id,
        name: name,
        grid: grid.map((k, v) => MapEntry(k, v.copy())),
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'grid': grid.map((k, v) => MapEntry(k, v.toJson())),
      };

  factory TrackSector.fromJson(Map<String, dynamic> json, {int fallbackIndex = 0}) {
    final rawGrid = json['grid'] as Map? ?? const {};
    return TrackSector(
      id: (json['id'] as String?) ?? 'sector_${fallbackIndex + 1}',
      name: (json['name'] as String?) ?? 'Sektor ${fallbackIndex + 1}',
      grid: Map<String, dynamic>.from(rawGrid).map(
        (k, v) => MapEntry(
          k,
          TrackTile.fromJson(Map<String, dynamic>.from(v as Map)),
        ),
      ),
    );
  }
}

/// Freely definable monitored track section (Gleisbelegtmeldeabschnitt).
/// Can span multiple tiles and even cross sector boundaries.
class TrackSection {
  final String id;
  String name;
  Set<SectorTileRef> tiles;
  String sensorId;
  int color;

  TrackSection({
    required this.id,
    required this.name,
    Set<SectorTileRef>? tiles,
    this.sensorId = '',
    this.color = 0xFF448AFF,
  }) : tiles = tiles ?? {};

  TrackSection copy() => TrackSection(
        id: id,
        name: name,
        tiles: Set<SectorTileRef>.from(tiles),
        sensorId: sensorId,
        color: color,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'tiles': tiles
            .map((t) => {'pageIndex': t.pageIndex, 'tileKey': t.tileKey})
            .toList(),
        'sensorId': sensorId,
        'color': color,
      };

  factory TrackSection.fromJson(Map<String, dynamic> json) {
    final rawTiles = (json['tiles'] as List?) ?? const [];
    return TrackSection(
      id: json['id'] as String,
      name: (json['name'] as String?) ?? 'Abschnitt',
      tiles: rawTiles
          .map(
            (e) => SectorTileRef(
              (e as Map)['pageIndex'] as int,
              e['tileKey'] as String,
            ),
          )
          .toSet(),
      sensorId: (json['sensorId'] as String?) ?? '',
      color: (json['color'] as int?) ?? 0xFF448AFF,
    );
  }
}

/// Directional signal attached onto an existing track tile (without changing
/// track graph topology). Two opposing signals may coexist on the same tile.
class TrackSignal {
  final String id;
  final SectorTileRef tileRef;

  /// Travel direction (0..7) for which this signal applies.
  final int travelDir;
  String label;
  String? sectionId;
  String actuatorPort;
  bool supportsHp2;

  TrackSignal({
    required this.id,
    required this.tileRef,
    required this.travelDir,
    this.label = '',
    this.sectionId,
    this.actuatorPort = '',
    this.supportsHp2 = false,
  });

  TrackSignal copy() => TrackSignal(
        id: id,
        tileRef: tileRef,
        travelDir: travelDir,
        label: label,
        sectionId: sectionId,
        actuatorPort: actuatorPort,
        supportsHp2: supportsHp2,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'pageIndex': tileRef.pageIndex,
        'tileKey': tileRef.tileKey,
        'travelDir': travelDir,
        'label': label,
        'sectionId': sectionId,
        'actuatorPort': actuatorPort,
        'supportsHp2': supportsHp2,
      };

  factory TrackSignal.fromJson(Map<String, dynamic> json) {
    return TrackSignal(
      id: json['id'] as String,
      tileRef: SectorTileRef(
        json['pageIndex'] as int,
        json['tileKey'] as String,
      ),
      travelDir: ((json['travelDir'] as int?) ?? 0) % 8,
      label: (json['label'] as String?) ?? '',
      sectionId: json['sectionId'] as String?,
      actuatorPort: (json['actuatorPort'] as String?) ?? '',
      supportsHp2: (json['supportsHp2'] as bool?) ?? false,
    );
  }
}

/// Top-level versioned layout model containing sectors, monitored sections,
/// and directional signals. Backward-compatible with legacy v1 `pages` JSON.
class TrackLayout {
  static const int currentVersion = 2;

  final int version;
  final List<TrackSector> sectors;
  final List<TrackSection> sections;
  final List<TrackSignal> signals;

  TrackLayout({
    this.version = currentVersion,
    List<TrackSector>? sectors,
    List<TrackSection>? sections,
    List<TrackSignal>? signals,
  })  : sectors = sectors ?? [],
        sections = sections ?? [],
        signals = signals ?? [];

  bool get isEmpty => sectors.isEmpty;

  bool get hasAnyTiles => sectors.any((s) => s.grid.isNotEmpty);

  List<Map<String, TrackTile>> get sectorGrids =>
      sectors.map((s) => s.grid).toList();

  TrackTile? tileAt(SectorTileRef ref) {
    if (ref.pageIndex < 0 || ref.pageIndex >= sectors.length) return null;
    return sectors[ref.pageIndex].grid[ref.tileKey];
  }

  /// Returns all sections that contain [ref].
  List<TrackSection> sectionsForTile(SectorTileRef ref) {
    return sections.where((s) => s.tiles.contains(ref)).toList();
  }

  /// Returns all signals attached to [ref] (can be 0, 1, or 2 opposing signals).
  List<TrackSignal> signalsAtTile(SectorTileRef ref) {
    return signals.where((s) => s.tileRef == ref).toList();
  }

  TrackLayout copy() => TrackLayout(
        version: version,
        sectors: sectors.map((s) => s.copy()).toList(),
        sections: sections.map((s) => s.copy()).toList(),
        signals: signals.map((s) => s.copy()).toList(),
      );

  /// Converts sectors to the legacy `List<Map<String, dynamic>>` shape used by
  /// older editor helpers while preserving full data cleanly.
  List<Map<String, dynamic>> toLegacyPages() => sectors
      .map(
        (s) => <String, dynamic>{
          'id': s.id,
          'name': s.name,
          'grid': s.grid.map((k, v) => MapEntry(k, v.copy())),
        },
      )
      .toList();

  /// Creates a new [TrackLayout] keeping existing sections & signals while
  /// updating sectors from [legacyPages], pruning references to deleted tiles/sectors.
  TrackLayout withUpdatedPages(List<Map<String, dynamic>> legacyPages) {
    final nextSectors = <TrackSector>[];
    for (int i = 0; i < legacyPages.length; i++) {
      final p = legacyPages[i];
      nextSectors.add(
        TrackSector(
          id: (p['id'] as String?) ?? 'sector_${i + 1}',
          name: (p['name'] as String?) ?? 'Sektor ${i + 1}',
          grid: (p['grid'] as Map<String, TrackTile>)
              .map((k, v) => MapEntry(k, v.copy())),
        ),
      );
    }

    bool exists(SectorTileRef ref) =>
        ref.pageIndex >= 0 &&
        ref.pageIndex < nextSectors.length &&
        nextSectors[ref.pageIndex].grid.containsKey(ref.tileKey);

    final nextSections = sections
        .map(
          (sec) => TrackSection(
            id: sec.id,
            name: sec.name,
            tiles: sec.tiles.where(exists).toSet(),
            sensorId: sec.sensorId,
            color: sec.color,
          ),
        )
        .toList();

    final nextSignals =
        signals.where((sig) => exists(sig.tileRef)).map((s) => s.copy()).toList();

    return TrackLayout(
      version: currentVersion,
      sectors: nextSectors,
      sections: nextSections,
      signals: nextSignals,
    );
  }

  Map<String, dynamic> toJson() => {
        'version': currentVersion,
        // Keep 'pages' key for full compatibility with existing export/import JSON.
        'pages': sectors.map((s) => s.toJson()).toList(),
        'sections': sections.map((s) => s.toJson()).toList(),
        'signals': signals.map((s) => s.toJson()).toList(),
      };

  factory TrackLayout.fromJson(Map<String, dynamic> json) {
    final rawPages = (json['pages'] as List?) ?? const [];
    final sectors = <TrackSector>[];
    for (int i = 0; i < rawPages.length; i++) {
      sectors.add(
        TrackSector.fromJson(
          Map<String, dynamic>.from(rawPages[i] as Map),
          fallbackIndex: i,
        ),
      );
    }

    final rawSections = (json['sections'] as List?) ?? const [];
    final sections = rawSections
        .map((e) => TrackSection.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();

    final rawSignals = (json['signals'] as List?) ?? const [];
    final signals = rawSignals
        .map((e) => TrackSignal.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();

    return TrackLayout(
      version: (json['version'] as int?) ?? 1,
      sectors: sectors,
      sections: sections,
      signals: signals,
    );
  }
}
