import 'package:flutter/material.dart';
import 'hardware/hardware_backend.dart';
import 'localization.dart';
import 'models/track_layout.dart';
import 'screens/editor_screen.dart';
import 'screens/stellwerk_screen.dart';
import 'services/interlocking_controller.dart';
import 'settings_manager.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final wake = await SettingsManager.loadWakelock();
  await SettingsManager.setWakelock(wake);
  runApp(const NoppenstellwerkApp());
}

class NoppenstellwerkApp extends StatefulWidget {
  const NoppenstellwerkApp({super.key});

  @override
  State<NoppenstellwerkApp> createState() => _NoppenstellwerkAppState();
}

class _NoppenstellwerkAppState extends State<NoppenstellwerkApp> {
  ThemeMode _themeMode = ThemeMode.system;
  double _scaleFactor = 1.0;

  @override
  void initState() {
    super.initState();
    _refreshSettings();
  }

  Future<void> _refreshSettings() async {
    final themeInt = await SettingsManager.loadTheme();
    final lang = await SettingsManager.loadLanguage();
    final scale = await SettingsManager.loadScale();

    L10n.lang = lang;

    if (!mounted) return;
    setState(() {
      _scaleFactor = scale;
      if (themeInt == 1) {
        _themeMode = ThemeMode.light;
      } else if (themeInt == 2) {
        _themeMode = ThemeMode.dark;
      } else {
        _themeMode = ThemeMode.system;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData.light(),
      darkTheme: ThemeData.dark().copyWith(
        scaffoldBackgroundColor: Colors.black,
        colorScheme: const ColorScheme.dark(primary: Colors.blueAccent),
      ),
      themeMode: _themeMode,
      home: Builder(
        builder: (context) {
          return Transform.scale(
            scale: _scaleFactor,
            alignment: Alignment.center,
            child: MainScreen(onSettingsChanged: _refreshSettings),
          );
        },
      ),
    );
  }
}

enum AppMode { stellwerk, editor }

class MainScreen extends StatefulWidget {
  final VoidCallback onSettingsChanged;
  const MainScreen({super.key, required this.onSettingsChanged});

  @override
  State<MainScreen> createState() => _MainScreenState();
}

class _MainScreenState extends State<MainScreen> {
  late final VirtualHardwareBackend _hardwareBackend;
  late final InterlockingController _controller;
  AppMode _currentMode = AppMode.stellwerk;

  @override
  void initState() {
    super.initState();
    _hardwareBackend = VirtualHardwareBackend();
    _controller = InterlockingController(
      layout: TrackLayout(),
      hardwareBackend: _hardwareBackend,
      sensorBackend: _hardwareBackend,
      onLayoutChanged: (updatedLayout) {
        SettingsManager.saveLayout(updatedLayout);
      },
    );
    _loadSavedLayout();
  }

  @override
  void dispose() {
    _controller.dispose();
    _hardwareBackend.dispose();
    super.dispose();
  }

  Future<void> _loadSavedLayout() async {
    final saved = await SettingsManager.loadLayout();
    if (!mounted) return;
    if (!saved.isEmpty) {
      _controller.updateLayout(saved, persist: false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_currentMode == AppMode.editor) {
      return EditorScreen(
        layout: _controller.layout,
        onSaveAndExit: (updatedLayout) {
          _controller.updateLayout(updatedLayout, persist: true);
          setState(() => _currentMode = AppMode.stellwerk);
        },
      );
    } else {
      return StellwerkScreen(
        controller: _controller,
        onOpenEditor: () => setState(() => _currentMode = AppMode.editor),
        onSettingsRefresh: widget.onSettingsChanged,
      );
    }
  }
}
