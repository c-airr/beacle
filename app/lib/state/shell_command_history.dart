import 'dart:convert';
import 'dart:io';

import '../paths.dart';

enum ShellCommandOutcome { pending, exited, failed, unknown, updateAgent }

class ShellCommandTarget {
  ShellCommandTarget(this.id, this.name,
      {this.outcome = ShellCommandOutcome.pending, this.exitCode});

  factory ShellCommandTarget.fromJson(Map<String, dynamic> json) =>
      ShellCommandTarget(
        json['id'] as String,
        json['name'] as String,
        outcome: ShellCommandOutcome.values.byName(json['outcome'] as String),
        exitCode: json['exit_code'] as int?,
      );

  final String id, name;
  ShellCommandOutcome outcome;
  int? exitCode;

  Map<String, Object?> toJson() => {
        'id': id,
        'name': name,
        'outcome': outcome.name,
        'exit_code': exitCode,
      };
}

class ShellCommandRun {
  ShellCommandRun(this.id, this.startedAt, this.targets);

  factory ShellCommandRun.fromJson(Map<String, dynamic> json) =>
      ShellCommandRun(
        json['id'] as String,
        DateTime.parse(json['started_at'] as String),
        (json['targets'] as List)
            .map((e) => ShellCommandTarget.fromJson(e as Map<String, dynamic>))
            .toList(),
      );

  final String id;
  final DateTime startedAt;
  final List<ShellCommandTarget> targets;

  Iterable<ShellCommandTarget> get pending =>
      targets.where((t) => t.outcome == ShellCommandOutcome.pending);

  Map<String, Object?> toJson() => {
        'id': id,
        'started_at': startedAt.toUtc().toIso8601String(),
        'targets': targets.map((target) => target.toJson()).toList(),
      };
}

/// Keeps only results and target identities. Command text and output may
/// contain secrets and stay in the active dialog.
class ShellCommandHistory {
  ShellCommandHistory({File? file})
      : _file = file ??
            File('${BeaclePaths.dataDir}${Platform.pathSeparator}'
                'shell-command-history.json');

  static const limit = 50;
  final File _file;

  List<ShellCommandRun> load() {
    if (!_file.existsSync()) return [];
    final json = jsonDecode(_file.readAsStringSync()) as List;
    return json
        .map((e) => ShellCommandRun.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  void save(List<ShellCommandRun> runs) {
    final dir = _file.parent..createSync(recursive: true);
    final temp = dir.createTempSync('.shell-command-history-');
    try {
      (File('${temp.path}${Platform.pathSeparator}pending.json')
            ..writeAsStringSync(jsonEncode(runs.take(limit).toList()),
                flush: true))
          .renameSync(_file.path);
    } finally {
      try {
        temp.deleteSync(recursive: true);
      } on FileSystemException {
        // A cleanup failure does not change whether the history was saved.
      }
    }
  }
}
