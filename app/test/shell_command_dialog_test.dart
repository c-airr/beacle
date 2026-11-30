import 'dart:io';

import 'package:beacle/api/api_client.dart';
import 'package:beacle/models/models.dart';
import 'package:beacle/screens/overview_screen.dart';
import 'package:beacle/state/app_state.dart';
import 'package:beacle/state/shell_command_history.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

class _CommandApi extends ApiClient {
  _CommandApi() : super('');

  final starts = <String, String>{};
  final checks = <String, int>{};
  final requestIds = <String, String>{};
  final missing = <String>{};

  @override
  Future<ShellCommandStatus> startShellCommand(
      String vpsId, String id, String command) async {
    expect(starts, isNot(contains(vpsId)));
    starts[vpsId] = command;
    return ShellCommandStatus.fromJson({'running': true});
  }

  @override
  Future<ShellCommandStatus> shellCommandStatus(String vpsId, String id) async {
    requestIds[vpsId] = id;
    if (missing.contains(vpsId)) {
      throw ApiException('unknown run', 404, {'error': 'unknown run'});
    }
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
  _TestState(this._history);

  final ShellCommandHistory _history;
  @override
  ShellCommandHistory get shellCommandHistory => _history;
  final commands = _CommandApi();

  @override
  ApiClient get api => commands;

  @override
  void onUserAction() {}
}

ShellCommandHistory _historyStore() {
  final dir = Directory.systemTemp.createTempSync('beacle-shell-history-');
  addTearDown(() => dir.deleteSync(recursive: true));
  return ShellCommandHistory(file: File('${dir.path}/history.json'));
}

void main() {
  testWidgets(
      'Overview runs once per available selection and resumes polling after disconnect',
      (tester) async {
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final now = DateTime.now().toUtc().toIso8601String();
    final store = _historyStore();
    final state = _TestState(store)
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
    Finder inConfirmation(String text) =>
        find.descendant(of: dialog.last, matching: find.text(text));
    await tester.enterText(inside(find.byType(TextField)), 'printf hello');
    expect(state.commands.starts, isEmpty);
    await tester.tap(inside(find.text('Select all online servers')));
    await tester.pump();
    await tester.tap(inside(find.text('Run on 2')));
    await tester.pumpAndSettle();
    expect(state.commands.starts, isEmpty);
    expect(find.text('Confirm command'), findsOneWidget);
    expect(inConfirmation('printf hello'), findsOneWidget);
    expect(inConfirmation('• web'), findsOneWidget);
    expect(inConfirmation('• db'), findsOneWidget);
    expect(inConfirmation('• backup'), findsNothing);
    await tester.tap(inConfirmation('Cancel'));
    await tester.pumpAndSettle();
    expect(state.commands.starts, isEmpty);
    expect(store.load(), isEmpty);
    await tester.tap(inside(find.text('Run on 2')));
    await tester.pumpAndSettle();
    await tester.tap(inConfirmation('Run on 2'));
    await tester.pumpAndSettle();
    expect(state.commands.starts, {'a': 'printf hello', 'b': 'printf hello'});
    await tester.pump(const Duration(seconds: 2));
    expect(
        inside(find.text('Waiting for the agent to respond…')), findsOneWidget);
    expect(inside(find.text('Exit code 0')), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
    expect(inside(find.text('Exit code 7')), findsOneWidget);
    expect(inside(find.text('output from b')), findsOneWidget);
    expect(state.commands.checks, {'a': 1, 'b': 2});
    final history = store.load().single;
    expect(history.targets.map((target) => target.exitCode), [0, 7]);
    expect(history.targets.map((target) => target.name), ['web', 'db']);
    expect(history.startedAt, isNotNull);
    expect(history.toJson().toString(), isNot(contains('printf hello')));
    expect(history.toJson().toString(), isNot(contains('output from b')));
  });

  testWidgets('history uses the saved ID and never submits again',
      (tester) async {
    final store = _historyStore();
    store.save([
      ShellCommandRun('saved-id',
          DateTime.now().toUtc().subtract(const Duration(minutes: 2)), [
        ShellCommandTarget('a', 'reconnected'),
        ShellCommandTarget('b', 'restarted'),
      ]),
    ]);
    final state = _TestState(store);
    state.commands.missing.add('b');
    addTearDown(state.dispose);
    await tester.pumpWidget(ChangeNotifierProvider<AppState>.value(
      value: state,
      child: const MaterialApp(home: Scaffold(body: OverviewScreen())),
    ));
    await tester.tap(find.text('Run command'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Command history'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('reconnected, restarted'));
    await tester.pumpAndSettle();
    expect(state.commands.starts, isEmpty);
    expect(state.commands.requestIds, {'a': 'saved-id', 'b': 'saved-id'});
    expect(find.text('Exit code 0'), findsOneWidget);
    expect(find.textContaining('Could not confirm the result'), findsOneWidget);
    expect(
      store.load().single.targets.map((target) => target.outcome),
      [ShellCommandOutcome.exited, ShellCommandOutcome.unknown],
    );
  });

  testWidgets('a running command can be closed and reopened from history',
      (tester) async {
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final store = _historyStore();
    final state = _TestState(store)
      ..vpsList = [
        Vps.fromJson({
          'id': 'a',
          'name': 'web',
          'status': 'online',
          'last_seen': DateTime.now().toUtc().toIso8601String(),
        }),
      ];
    addTearDown(state.dispose);
    await tester.pumpWidget(ChangeNotifierProvider<AppState>.value(
      value: state,
      child: const MaterialApp(home: Scaffold(body: OverviewScreen())),
    ));
    await tester.tap(find.text('Run command'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'printf hello');
    await tester.tap(find.text('Select all online servers'));
    await tester.pump();
    await tester.tap(find.text('Run on 1'));
    await tester.pumpAndSettle();
    final run = store.load().single;
    expect(run.pending, hasLength(1));
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);

    await tester.tap(find.text('Run command'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Command history'));
    await tester.pumpAndSettle();
    await tester.tap(find.descendant(
        of: find.byType(AlertDialog), matching: find.text('web')));
    await tester.pumpAndSettle();
    expect(find.text('Exit code 0'), findsOneWidget);
    expect(state.commands.requestIds, {'a': run.id});
    await tester.pump(const Duration(seconds: 2));
    expect(state.commands.checks, {'a': 1});
  });
}
