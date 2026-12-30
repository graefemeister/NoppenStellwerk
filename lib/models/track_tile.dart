enum TileType {
  straight,
  halfStraight,
  switchLeft,
  switchRight,
  crossing,
  doubleSlip,
  threeWay,
  buffer,
  connection,
}

class TrackTile {
  TileType type;
  int rotation;
  int switchState;
  List<String> actuatorPorts;
  String label;
  int labelColor;

  TrackTile({
    required this.type,
    this.rotation = 0,
    this.switchState = 0,
    List<String>? actuatorPorts,
    this.label = '',
    this.labelColor = 0xFFFFFF00,
  }) : actuatorPorts = _normalizePorts(type, actuatorPorts);

  static List<String> _initPorts(TileType type) {
    if (type == TileType.switchLeft || type == TileType.switchRight) {
      return [''];
    }
    if (type == TileType.threeWay) return ['', ''];
    // DKW: 4 Weichenzungen über 2 gekoppelte Weichenpaare (2 Antriebe)
    if (type == TileType.doubleSlip) return ['', ''];
    return [];
  }

  static List<String> _normalizePorts(TileType type, List<String>? ports) {
    final defaults = _initPorts(type);
    if (ports == null) return defaults;
    if (defaults.isEmpty) return [];
    final normalized = List<String>.from(ports);
    while (normalized.length < defaults.length) {
      normalized.add('');
    }
    if (normalized.length > defaults.length) {
      return normalized.sublist(0, defaults.length);
    }
    return normalized;
  }

  /// Number of physical switch tongues (Weichen) represented by this tile.
  int get physicalSwitchCount {
    switch (type) {
      case TileType.switchLeft:
      case TileType.switchRight:
        return 1;
      case TileType.threeWay:
        return 2;
      case TileType.doubleSlip:
        return 4; // 4 Zungen über 2 gekoppelte Paare
      default:
        return 0;
    }
  }

  /// Number of discrete actuator drives (Antriebe) for this tile.
  int get actuatorCount => actuatorPorts.length;

  /// Translates a tile's [state] into per-actuator binary states (`0` = Gerade, `1` = Abzweig).
  ///
  /// For [TileType.doubleSlip] (2 gekoppelte Weichenpaare):
  /// - `0` -> `[0, 0]`: Beide Paare Gerade (Kreuzung W<->E & N<->S)
  /// - `1` -> `[1, 0]`: Paar 1 Abzweig (Bogen 1), Paar 2 Gerade
  /// - `2` -> `[0, 1]`: Paar 1 Gerade, Paar 2 Abzweig (Bogen 2)
  /// - `3` -> `[1, 1]`: Beide Paare Abzweig (Parallelbetrieb / Flankenschutz)
  static List<int> actuatorStatesFor(TileType type, int state) {
    switch (type) {
      case TileType.switchLeft:
      case TileType.switchRight:
        return [state == 0 ? 0 : 1];
      case TileType.threeWay:
        if (state == 1) return [1, 0];
        if (state == 2) return [0, 1];
        return [0, 0];
      case TileType.doubleSlip:
        return [state & 1, (state >> 1) & 1];
      default:
        return const [];
    }
  }

  List<int> get currentActuatorStates => actuatorStatesFor(type, switchState);

  TrackTile copy() => TrackTile(
        type: type,
        rotation: rotation,
        switchState: switchState,
        actuatorPorts: List.from(actuatorPorts),
        label: label,
        labelColor: labelColor,
      );

  TrackTile copyWith({
    TileType? type,
    int? rotation,
    int? switchState,
    List<String>? actuatorPorts,
    String? label,
    int? labelColor,
  }) {
    return TrackTile(
      type: type ?? this.type,
      rotation: rotation ?? this.rotation,
      switchState: switchState ?? this.switchState,
      actuatorPorts: actuatorPorts ?? List.from(this.actuatorPorts),
      label: label ?? this.label,
      labelColor: labelColor ?? this.labelColor,
    );
  }

  bool get isSwitch => actuatorPorts.isNotEmpty;

  Map<String, dynamic> toJson() {
    return {
      'type': type.name,
      'rotation': rotation,
      'switchState': switchState,
      'actuatorPorts': actuatorPorts,
      'label': label,
      'labelColor': labelColor,
    };
  }

  factory TrackTile.fromJson(Map<String, dynamic> json) {
    final type = TileType.values.byName(json['type'] as String);
    return TrackTile(
      type: type,
      rotation: (json['rotation'] as int?) ?? 0,
      switchState: (json['switchState'] as int?) ?? 0,
      actuatorPorts: List<String>.from((json['actuatorPorts'] as List?) ?? []),
      label: (json['label'] as String?) ?? '',
      labelColor: (json['labelColor'] as int?) ?? 0xFFFFFF00,
    );
  }
}
