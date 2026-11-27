import 'package:beacle/api/api_client.dart';
import 'package:beacle/models/models.dart';
import 'package:beacle/screens/overview_screen.dart';
import 'package:beacle/state/app_state.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

class _CommandApi extends ApiClient {
  _CommandApi() : super('');

  final starts = <String, String>{};
  final checks = <String, int>{};

  @override
  Future<ShellCommandStatus> startShellCommand(
      String vpsId, String id, String command) async {
    expect(starts, isNot(contains(vpsId)));
    starts[vpsId] = command;
    return ShellCommandStatus.fromJson({'running': true});
  }

  @override
  Future<ShellCommandStatus> shellCommandStatus(String vpsId, String id) async {
    final calls = checks.update(vpsId, (count) => count + 1, ifAbsent: () => 1);
    if (vpsId == 'b' && calls == 1) throw ApiException('agent offline', 502);
    return ShellCommandStatus.fromJson({
      'running': false,
      'output': 'output from $vpsId',
      'exit_code': vpsId == 'a' ? 0 : 7,
    });
  }
}

class _TestState extends AppState {
  final commands = _CommandApi();

  @override
  ApiClient get api => commands;

  @override
  void onUserAction() {}
}

void main() {
  testWidgets(
      'Overview runs once per available selection and resumes polling after disconnect',
      (tester) async {
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final now = DateTime.now().toUtc().toIso8601String();
    final state = _TestState()
      ..vpsList = [
        Vps.fromJson(
            {'id': 'a', 'name': 'web', 'status': 'online', 'last_seen': now}),
        Vps.fromJson(
            {'id': 'b', 'name': 'db', 'status': 'online', 'last_seen': now}),
        Vps.fromJson({
          'id': 'c',
          'name': 'backup',
          'status': 'offline',
          'last_seen': now
        }),
      ];
    addTearDown(state.dispose);
    await tester.pumpWidget(ChangeNotifierProvider<AppState>.value(
      value: state,
      child: const MaterialApp(home: Scaffold(body: OverviewScreen())),
    ));
    await tester.tap(find.text('Run command'));
    await tester.pumpAndSettle();
    final dialog = find.byType(AlertDialog);
    Finder inside(Finder child) => find.descendant(of: dialog, matching: child);
    await tester.enterText(inside(find.byType(TextField)), 'printf hello');
    expect(state.commands.starts, isEmpty);
    await tester.tap(inside(find.text('Select all online servers')));
    await tester.pump();
    await tester.tap(inside(find.text('Run on 2')));
    await tester.pump();
    expect(state.commands.starts, {'a': 'printf hello', 'b': 'printf hello'});
    await tester.pump(const Duration(seconds: 2));
    expect(
        inside(find.text('Waiting for the agent to respond…')), findsOneWidget);
    expect(inside(find.text('Exit code 0')), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
    expect(inside(find.text('Exit code 7')), findsOneWidget);
    expect(inside(find.text('output from b')), findsOneWidget);
    expect(state.commands.checks, {'a': 1, 'b': 2});
  });
}
