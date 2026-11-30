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
  List<Vps> _targets = const [];
  final _results = <String, ShellCommandStatus>{};
  final _errors = <String, String>{};
  final _waiting = <String>{};

  bool get _started => _targets.isNotEmpty;
  bool get _running => _targets.length > _results.length + _errors.length;

  @override
  void dispose() {
    _command.dispose();
    super.dispose();
  }

  void _run(AppState state, List<Vps> targets) {
    if (_started) return;
    final command = _command.text;
    final random = Random.secure();
    final id = List.generate(
            16, (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'))
        .join();
    setState(() => _targets = targets);
    state.onUserAction();
    for (final target in targets) {
      unawaited(_runOn(state.api, target.id, id, command));
    }
  }

  bool _connectionError(Object e) =>
      e is TimeoutException ||
      e is http.ClientException ||
      (e is ApiException && e.status == 502);

  Future<void> _runOn(
      ApiClient api, String vpsId, String id, String command) async {
    final elapsed = Stopwatch()..start();
    var acknowledged = false;
    try {
      try {
        final status = await api.startShellCommand(vpsId, id, command);
        if (!mounted) return;
        if (!status.running) {
          setState(() => _results[vpsId] = status);
          return;
        }
        acknowledged = true;
      } catch (e) {
        if (!_connectionError(e)) rethrow;
      }

      // Poll only the original ID. A lost reply must never submit the command again.
      while (mounted && elapsed.elapsed < _resultTimeout) {
        await Future<void>.delayed(elapsed.elapsed < const Duration(minutes: 1)
            ? const Duration(seconds: 2)
            : const Duration(seconds: 5));
        if (!mounted) return;
        try {
          final status = await api.shellCommandStatus(vpsId, id);
          if (!mounted) return;
          acknowledged = true;
          setState(() {
            _waiting.remove(vpsId);
            if (!status.running) _results[vpsId] = status;
          });
          if (!status.running) return;
        } catch (e) {
          final missing = e is ApiException && e.status == 404 && e.body is Map;
          if (!_connectionError(e) && !missing) rethrow;
          if (!mounted) return;
          if (missing && acknowledged) break;
          setState(() => _waiting.add(vpsId));
          if (missing && elapsed.elapsed >= const Duration(seconds: 15)) break;
        }
      }
      if (mounted) {
        setState(
            () => _errors[vpsId] = L.read(context).t('shellCommandUnknown'));
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _errors[vpsId] = e is ApiException && e.status == 404 && e.body is! Map
            ? L.read(context).t('shellCommandUpdateAgent')
            : '$e';
      });
    }
  }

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
        utf8.encode(_command.text).length <= 4096;
    return PopScope(
      canPop: !_running,
      child: AlertDialog(
        title: Text(l.t('shellCommandTitle')),
        content: SizedBox(
          width: 580,
          height: min(460.0, MediaQuery.sizeOf(context).height * 0.57),
          child: _started
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(_command.text,
                        maxLines: 2, overflow: TextOverflow.ellipsis),
                    if (_running) ...[
                      const SizedBox(height: 10),
                      LinearProgressIndicator(
                          value: (_results.length + _errors.length) /
                              _targets.length),
                    ],
                    const SizedBox(height: 8),
                    Expanded(
                        child: ListView(
                            children: _targets.map(_resultTile).toList())),
                  ],
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(l.t('shellCommandHelp')),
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
                              controlAffinity: ListTileControlAffinity.leading,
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
          if (!_running)
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(l.t(_started ? 'close' : 'cancel')),
            ),
          if (!_started)
            SmallButton(
              targets.isEmpty
                  ? l.t('run')
                  : l.f('shellCommandRunOn', {'n': targets.length}),
              icon: Icons.play_arrow,
              onPressed:
                  !valid || targets.isEmpty ? null : () => _run(state, targets),
            ),
        ],
      ),
    );
  }

  Widget _resultTile(Vps target) {
    final l = context.l;
    final result = _results[target.id];
    final error = _errors[target.id];
    final code = result?.exitCode;
    final pending = result == null && error == null;
    final status = error ??
        (result == null
            ? l.t(_waiting.contains(target.id)
                ? 'shellCommandWaiting'
                : 'shellCommandRunning')
            : code == null
                ? result.error
                : '${l.t('exitCode')} $code');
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
