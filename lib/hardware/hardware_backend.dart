import 'dart:async';
import '../models/track_layout.dart';
import '../services/pathfinding_service.dart';

/// Connection state of a hardware backend (virtual, BLE hub, sensor bridge, ...).
enum HardwareConnectionState {
  disconnected,
  connecting,
  connected,
  error,
}

/// Command sent to a single physical switch actuator (e.g. servo / coil / TrixBrix hub port).
class ActuatorCommand {
  final SectorTileRef tileRef;
  final int actuatorIndex;
  final String port;
  final int state; // 0 = Gerade, 1 = Abzweig
  final String description;

  const ActuatorCommand({
    required this.tileRef,
    required this.actuatorIndex,
    required this.port,
    required this.state,
    required this.description,
  });

  @override
  String toString() =>
      'Actuator(${port.isEmpty ? tileRef.id : port} #$actuatorIndex -> $state: $description)';
}

/// Command sent to a physical signal output.
class SignalCommand {
  final String signalId;
  final String port;
  final SignalAspect aspect;
  final String description;

  const SignalCommand({
    required this.signalId,
    required this.port,
    required this.aspect,
    required this.description,
  });

  @override
  String toString() =>
      'Signal(${port.isEmpty ? signalId : port} -> ${aspect.name.toUpperCase()}: $description)';
}

/// Occupancy update reported by an external sensor (or virtual test simulator).
class OccupancySensorEvent {
  final String sensorId;
  final OccupancyState state;
  final DateTime timestamp;

  OccupancySensorEvent({
    required this.sensorId,
    required this.state,
    DateTime? timestamp,
  }) : timestamp = timestamp ?? DateTime.now();
}

/// Timestamped entry in the hardware diagnostic log.
class HardwareLogEntry {
  final DateTime timestamp;
  final String message;
  final bool isError;

  HardwareLogEntry({
    required this.message,
    this.isError = false,
    DateTime? timestamp,
  }) : timestamp = timestamp ?? DateTime.now();
}

/// Abstract output driver for switches and signals (TrixBrix BLE hubs, DCC, ESP32, mock...).
abstract class ActuatorBackend {
  String get backendName;
  HardwareConnectionState get connectionState;
  List<HardwareLogEntry> get logs;

  Future<void> connect();
  Future<void> disconnect();
  Future<void> sendActuatorCommands(List<ActuatorCommand> commands);
  Future<void> sendSignalCommands(List<SignalCommand> commands);
  void dispose();
}

/// Abstract input stream for track occupancy sensors (Reed/Hall/IR/current sensors, mock...).
abstract class OccupancySensorBackend {
  String get backendName;
  Stream<OccupancySensorEvent> get events;
  void dispose();
}

/// Pure-Dart virtual hardware backend for hardware-free operation, simulation,
/// and automated testing. Records every dispatched command and lets callers
/// inject virtual sensor events.
class VirtualHardwareBackend implements ActuatorBackend, OccupancySensorBackend {
  @override
  final String backendName = 'Virtuelles Stellwerk (Simulation)';

  HardwareConnectionState _connectionState = HardwareConnectionState.connected;
  final List<HardwareLogEntry> _logs = [];
  final List<ActuatorCommand> dispatchedActuators = [];
  final List<SignalCommand> dispatchedSignals = [];
  final StreamController<OccupancySensorEvent> _sensorController =
      StreamController<OccupancySensorEvent>.broadcast();

  @override
  HardwareConnectionState get connectionState => _connectionState;

  @override
  List<HardwareLogEntry> get logs => List.unmodifiable(_logs);

  @override
  Stream<OccupancySensorEvent> get events => _sensorController.stream;

  void _record(String message, {bool isError = false}) {
    _logs.insert(0, HardwareLogEntry(message: message, isError: isError));
    if (_logs.length > 100) {
      _logs.removeLast();
    }
  }

  @override
  Future<void> connect() async {
    _connectionState = HardwareConnectionState.connected;
    _record('Virtuelle Hardware verbunden.');
  }

  @override
  Future<void> disconnect() async {
    _connectionState = HardwareConnectionState.disconnected;
    _record('Virtuelle Hardware getrennt.');
  }

  @override
  Future<void> sendActuatorCommands(List<ActuatorCommand> commands) async {
    for (final cmd in commands) {
      dispatchedActuators.add(cmd);
      final portLabel = cmd.port.isNotEmpty ? ' [${cmd.port}]' : '';
      _record(
        'Weiche ${cmd.description}$portLabel -> ${cmd.state == 0 ? 'Gerade (0)' : 'Abzweig (1)'}',
      );
    }
  }

  @override
  Future<void> sendSignalCommands(List<SignalCommand> commands) async {
    for (final cmd in commands) {
      dispatchedSignals.add(cmd);
      final portLabel = cmd.port.isNotEmpty ? ' [${cmd.port}]' : '';
      _record(
        'Signal ${cmd.description}$portLabel -> ${cmd.aspect.name.toUpperCase()}',
      );
    }
  }

  /// Injects a simulated sensor reading (used for testing & UI simulation).
  void simulateSensorEvent(String sensorId, OccupancyState state) {
    final event = OccupancySensorEvent(sensorId: sensorId, state: state);
    _record('Sensor [$sensorId] -> ${state.name}');
    if (!_sensorController.isClosed) {
      _sensorController.add(event);
    }
  }

  void clearHistory() {
    _logs.clear();
    dispatchedActuators.clear();
    dispatchedSignals.clear();
  }

  @override
  void dispose() {
    _sensorController.close();
  }
}
