import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'demo_data.dart';
import 'io_stub.dart';
import 'paths.dart';
import 'screens/shell.dart';
import 'state/app_state.dart';
import 'theme.dart';
import 'widgets/themed_app.dart';

// Demo na strone: ta sama apka, ale bez backendu i onboardingu, od razu
// Overview na wymyslonej flocie z demo_data.dart.
void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  File(BeaclePaths.settingsFile).writeAsStringSync(jsonEncode({
    'wg_migrate_banner_dismissed': true,
    'ssh_snippets': [
      {'id': 's1', 'name': 'Disk usage', 'command': 'df -h /'},
      {'id': 's2', 'name': 'Last deploy log', 'command': 'journalctl -u shop --since today -n 50'},
      {'id': 's3', 'name': 'Restart shop', 'command': 'cd /srv/shop && docker compose up -d'},
    ],
  }));
  applyPalette(paletteFor(AppThemeModeWire.fromWire('dark')));

  final state = DemoState()..connected = true;
  await state.refreshAll();
  final now = DateTime.now(), start = now.subtract(const Duration(hours: 24));
  state.fleetHistory
    ..clear()
    ..addAll([
      for (var i = 0; i < 24 * 60; i += 2)
        FleetSample(
            at: start.add(Duration(minutes: i)),
            cpu: demoWave(i, 24, 8, 1),
            ram: demoWave(i, 46, 3, 2),
            netIn: demoWave(i, 30, 14, 3) * 160000,
            netOut: demoWave(i, 40, 18, 4) * 190000),
    ]);
  // Liczby drgaja jak przy prawdziwym agencie.
  Timer.periodic(const Duration(seconds: 3), (_) => state.refreshAll());

  runApp(ChangeNotifierProvider<AppState>.value(
    value: state,
    child: const BeacleMaterialApp(home: AppShell()),
  ));
}
