import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:provider/provider.dart';

import '../api/api_client.dart';
import '../l10n/strings.dart';
import '../models/models.dart';
import '../state/app_state.dart';
import '../state/shell_command_history.dart';
import 'common.dart';

class ShellCommandDialog extends StatefulWidget {
  const ShellCommandDialog({super.key});

  @override
  State<ShellCommandDialog> createState() => _ShellCommandDialogState();
}

class _ShellCommandDialogState extends State<ShellCommandDialog> {
  // Allow time for the agent's hour-long limit and the final status request.
  static const _resultTimeout = Duration(minutes: 61);

  final _command = TextEditingController();
  final _selected = <String>{};
  late final ShellCommandHistory _store;
  List<ShellCommandRun> _history = [];
  ShellCommandRun? _active;
  bool _browsingHistory = false;
  bool _historyReadFailed = false;
  bool _historyWriteFailed = false;
  bool _confirming = false;
  bool _closing = false;
  final _results = <String, ShellCommandStatus>{};
  final _errors = <String, String>{};
  final _waiting = <String>{};

  bool get _running => _active?.pending.isNotEmpty ?? false;
  bool get _listening => mounted && !_closing;

  @override
  void initState() {
    super.initState();
    _store = context.read<AppState>().shellCommandHistory;
    try {
      _history = _store.load();
    } catch (_) {
      _historyReadFailed = true;
    }
  }

  @override
  void dispose() {
    _command.dispose();
    super.dispose();
  }

  Future<void> _confirmAndRun(AppState state, List<Vps> targets) async {
    if (_active != null || _confirming || _historyReadFailed) return;
    final command = _command.text;
    if (targets.length > 1) {
      _confirming = true;
      final l = L.read(context);
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(l.t('shellCommandConfirm')),
          scrollable: true,
          content: SizedBox(
            width: 550,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SelectableText(command,
                    style: const TextStyle(fontFamily: 'monospace')),
                const SizedBox(height: 16),
                for (final target in targets) Text('• ${target.name}'),
              ],
            ),
          ),
          actions: [
            TextButton(
              autofocus: true,
              onPressed: () => Navigator.pop(context, false),
              child: Text(l.t('cancel')),
            ),
            SmallButton(
              l.f('shellCommandRunOn', {'n': targets.length}),
              icon: Icons.play_arrow,
              onPressed: () => Navigator.pop(context, true),
            ),
          ],
        ),
      );
      _confirming = false;
      if (!_listening || confirmed != true) return;
    }
    final random = Random.secure();
    final id = List.generate(
            16, (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'))
        .join();
    final run = ShellCommandRun(
      id,
      DateTime.now().toUtc(),
      [
        for (final target in targets) ShellCommandTarget(target.id, target.name)
      ],
    );
    final updated = [run, ..._history.take(ShellCommandHistory.limit - 1)];
    // Persist the original ID and selection before submitting any commands.
    // If the panel closes mid-submit, reopening only checks status.
    try {
      _store.save(updated);
    } catch (_) {
      setState(() => _historyWriteFailed = true);
      return;
    }
    setState(() {
      _history = updated;
      _historyWriteFailed = false;
      _active = run;
    });
    state.onUserAction();
    for (final target in run.targets) {
      unawaited(_runOn(state.api, run, target, command: command));
    }
  }

  void _openRun(ApiClient api, ShellCommandRun run) {
    setState(() {
      _active = run;
      _waiting.addAll(run.pending.map((target) => target.id));
    });
    for (final target in run.pending.toList()) {
      unawaited(_runOn(api, run, target));
    }
  }

  void _backToList() {
    setState(() {
      _browsingHistory = true;
      _active = null;
      _results.clear();
      _errors.clear();
      _waiting.clear();
    });
  }

  void _finish(ShellCommandTarget target, ShellCommandOutcome outcome,
      {ShellCommandStatus? result, String? error}) {
    if (!_listening) return;
    setState(() {
      target
        ..outcome = outcome
        ..exitCode = result?.exitCode;
      _waiting.remove(target.id);
      if (result != null) _results[target.id] = result;
      if (error != null) _errors[target.id] = error;
      try {
        _store.save(_history);
        _historyWriteFailed = false;
      } catch (_) {
        _historyWriteFailed = true;
      }
    });
  }

  bool _connectionError(Object e) =>
      e is TimeoutException ||
      e is http.ClientException ||
      (e is ApiException && e.status == 502);

  Future<void> _runOn(
      ApiClient api, ShellCommandRun run, ShellCommandTarget target,
      {String? command}) async {
    final elapsed = Stopwatch()..start();
    final age = DateTime.now().difference(run.startedAt);
    final remaining = _resultTimeout - (age.isNegative ? Duration.zero : age);
    final vpsId = target.id;
    final id = run.id;
    var acknowledged = false;
    var checkNow = command == null;
    var starting = command != null;
    try {
      if (command != null) {
        try {
          final status = await api.startShellCommand(vpsId, id, command);
          if (!_listening) return;
          if (!status.running) {
            _recordResult(target, status);
            return;
          }
          acknowledged = true;
        } catch (e) {
          if (!_connectionError(e)) rethrow;
        }
        starting = false;
      }

      // Poll only the original ID. A lost reply must never submit the command again.
      while (_listening && (checkNow || elapsed.elapsed < remaining)) {
        if (!checkNow) {
          await Future<void>.delayed(
              elapsed.elapsed < const Duration(minutes: 1)
                  ? const Duration(seconds: 2)
                  : const Duration(seconds: 5));
        }
        checkNow = false;
        if (!_listening) return;
        try {
          final status = await api.shellCommandStatus(vpsId, id);
          if (!_listening) return;
          acknowledged = true;
          if (!status.running) {
            _recordResult(target, status);
            return;
          }
          if (_waiting.contains(vpsId)) setState(() => _waiting.remove(vpsId));
        } catch (e) {
          final missing = e is ApiException && e.status == 404 && e.body is Map;
          if (!_connectionError(e) && !missing) rethrow;
          if (!_listening) return;
          if (missing && acknowledged) break;
          setState(() => _waiting.add(vpsId));
          if (missing && age + elapsed.elapsed >= const Duration(seconds: 15)) {
            break;
          }
        }
      }
      _finish(target, ShellCommandOutcome.unknown);
    } catch (e) {
      if (!starting) {
        _finish(target, ShellCommandOutcome.unknown);
      } else if (e is ApiException && e.status == 404 && e.body is! Map) {
        _finish(target, ShellCommandOutcome.updateAgent);
      } else {
        _finish(target, ShellCommandOutcome.failed, error: '$e');
      }
    }
  }

  void _recordResult(ShellCommandTarget target, ShellCommandStatus result) =>
      _finish(
        target,
        result.exitCode == null
            ? ShellCommandOutcome.failed
            : ShellCommandOutcome.exited,
        result: result,
      );

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final l = context.l;
    final available = state.vpsList
        .where((v) => v.online && !state.isReportStale(v))
        .map((v) => v.id)
        .toSet();
    final targets = state.vpsList
        .where((v) => available.contains(v.id) && _selected.contains(v.id))
        .toList();
    final allSelected =
        available.isNotEmpty && available.every(_selected.contains);
    final valid = _command.text.trim().isNotEmpty &&
        utf8.encode(_command.text).length <= 4096 &&
        !_command.text.contains(RegExp(r'[\r\n\x00]'));
    final active = _active;
    return PopScope(
      canPop: !_running,
      child: AlertDialog(
        title: Text(l
            .t(_browsingHistory ? 'shellCommandHistory' : 'shellCommandTitle')),
        content: SizedBox(
          width: 580,
          height: min(460.0, MediaQuery.sizeOf(context).height * 0.57),
          child: active != null
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(_runDate(active)),
                    if (!_browsingHistory)
                      Text(_command.text,
                          maxLines: 2, overflow: TextOverflow.ellipsis),
                    if (_historyWriteFailed)
                      Text(l.t('shellCommandHistoryError')),
                    if (_running) ...[
                      const SizedBox(height: 10),
                      LinearProgressIndicator(
                          value: 1 -
                              active.pending.length / active.targets.length),
                    ],
                    const SizedBox(height: 8),
                    Expanded(
                        child: ListView(
                            children:
                                active.targets.map(_resultTile).toList())),
                  ],
                )
              : _browsingHistory
                  ? _historyList(state.api)
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(l.t('shellCommandHelp')),
                        if (_historyReadFailed || _historyWriteFailed)
                          Text(l.t('shellCommandHistoryError')),
                        const SizedBox(height: 12),
                        TextField(
                          controller: _command,
                          autofocus: true,
                          onChanged: (_) => setState(() {}),
                          maxLength: 4096,
                          autocorrect: false,
                          enableSuggestions: false,
                          decoration: const InputDecoration(
                              hintText: 'sudo tailscale update --yes',
                              counterText: ''),
                        ),
                        CheckboxListTile(
                          contentPadding: EdgeInsets.zero,
                          controlAffinity: ListTileControlAffinity.leading,
                          title: Text(l.t('shellCommandSelectAll')),
                          value: allSelected,
                          onChanged: available.isEmpty
                              ? null
                              : (checked) => setState(() {
                                    if (checked == true) {
                                      _selected.addAll(available);
                                    } else {
                                      _selected.clear();
                                    }
                                  }),
                        ),
                        Expanded(
                          child: ListView(
                            children: [
                              for (final vps in state.vpsList)
                                CheckboxListTile(
                                  dense: true,
                                  contentPadding: EdgeInsets.zero,
                                  controlAffinity:
                                      ListTileControlAffinity.leading,
                                  title: Text(vps.name),
                                  subtitle: available.contains(vps.id)
                                      ? null
                                      : Text(l.t('offline')),
                                  value: available.contains(vps.id) &&
                                      _selected.contains(vps.id),
                                  onChanged: !available.contains(vps.id)
                                      ? null
                                      : (checked) => setState(() {
                                            if (checked == true) {
                                              _selected.add(vps.id);
                                            } else {
                                              _selected.remove(vps.id);
                                            }
                                          }),
                                ),
                            ],
                          ),
                        ),
                      ],
                    ),
        ),
        actions: [
          TextButton(
            onPressed: () {
              _closing = true;
              Navigator.pop(context);
            },
            child: Text(
                l.t(active != null || _browsingHistory ? 'close' : 'cancel')),
          ),
          if (_browsingHistory && !_running)
            TextButton(
              onPressed: active != null
                  ? _backToList
                  : () => setState(() => _browsingHistory = false),
              child: Text(l.t('back')),
            ),
          if (!_browsingHistory && !_running)
            TextButton.icon(
              onPressed: _historyReadFailed ? null : _backToList,
              icon: const Icon(Icons.history),
              label: Text(l.t('shellCommandHistory')),
            ),
          if (active == null && !_browsingHistory)
            SmallButton(
              targets.isEmpty
                  ? l.t('run')
                  : l.f('shellCommandRunOn', {'n': targets.length}),
              icon: Icons.play_arrow,
              onPressed: !valid || targets.isEmpty || _historyReadFailed
                  ? null
                  : () => _confirmAndRun(state, targets),
            ),
        ],
      ),
    );
  }

  String _runDate(ShellCommandRun run) {
    final local = run.startedAt.toLocal();
    final formatting = MaterialLocalizations.of(context);
    return '${formatting.formatShortDate(local)} '
        '${formatting.formatTimeOfDay(TimeOfDay.fromDateTime(local))}';
  }

  Widget _historyList(ApiClient api) {
    if (_history.isEmpty) {
      return Center(child: Text(context.l.t('shellCommandHistoryEmpty')));
    }
    return ListView(
      children: [
        for (final run in _history)
          ListTile(
            leading: Icon(run.pending.isEmpty ? Icons.history : Icons.schedule),
            title: Text(_runDate(run)),
            subtitle: Text(
              run.targets.map((target) => target.name).join(', '),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => _openRun(api, run),
          ),
      ],
    );
  }

  Widget _resultTile(ShellCommandTarget target) {
    final l = context.l;
    final result = _results[target.id];
    final error = _errors[target.id];
    final code = target.exitCode;
    final pending = target.outcome == ShellCommandOutcome.pending;
    final status = switch (target.outcome) {
      ShellCommandOutcome.pending => l.t(_waiting.contains(target.id)
          ? 'shellCommandWaiting'
          : 'shellCommandRunning'),
      ShellCommandOutcome.exited => '${l.t('exitCode')} $code',
      ShellCommandOutcome.failed => error ??
          (result?.error.isNotEmpty == true
              ? result!.error
              : l.t('shellCommandFailed')),
      ShellCommandOutcome.unknown => l.t('shellCommandUnknown'),
      ShellCommandOutcome.updateAgent => l.t('shellCommandUpdateAgent'),
    };
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: Icon(pending
                  ? Icons.schedule
                  : (code == 0
                      ? Icons.check_circle_outline
                      : Icons.error_outline)),
              title: Text(target.name),
              subtitle: Text(status),
            ),
            if (result != null && result.output.isNotEmpty)
              SelectableText(result.output,
                  style:
                      const TextStyle(fontFamily: 'monospace', fontSize: 12)),
            if (result?.truncated == true) Text(l.t('shellCommandTruncated')),
          ],
        ),
      ),
    );
  }
}
