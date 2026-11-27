import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../api/api_client.dart';
import '../l10n/strings.dart';
import '../models/models.dart';

class FileSearchDialog extends StatefulWidget {
  final ApiClient api;
  final String vpsId, path, initialQuery;
  final bool hidden;

  const FileSearchDialog({
    super.key,
    required this.api,
    required this.vpsId,
    required this.path,
    required this.initialQuery,
    required this.hidden,
  });

  @override
  State<FileSearchDialog> createState() => _FileSearchDialogState();
}

class _FileSearchDialogState extends State<FileSearchDialog> {
  late final _query = TextEditingController(text: widget.initialQuery);
  FsSearchResult? _result;
  String? _error;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    if (widget.initialQuery.trim().isNotEmpty) _search();
  }

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  Future<void> _search() async {
    final query = _query.text;
    if (_busy || query.trim().isEmpty) return;
    setState(() {
      _busy = true;
      _error = null;
      _result = null;
    });
    try {
      final result = await widget.api.fsSearch(widget.vpsId, widget.path, query, hidden: widget.hidden);
      if (mounted) setState(() => _result = result);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e is ApiException && e.status == 404 && e.body is! Map
            ? L.read(context).t('fsSearchUpdateAgent')
            : '$e';
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final title = context.l.t('fsSearchContents');
    final result = _result;
    return AlertDialog(
      title: Text(title),
      content: SizedBox(
        width: 620,
        height: math.min(420.0, MediaQuery.sizeOf(context).height * 0.55),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(widget.path, maxLines: 1, overflow: TextOverflow.ellipsis),
            const SizedBox(height: 8),
            TextField(
              controller: _query,
              autofocus: true,
              readOnly: _busy,
              maxLength: 200,
              decoration: InputDecoration(
                labelText: title,
                counterText: '',
                suffixIcon: IconButton(
                  icon: const Icon(Icons.search),
                  tooltip: title,
                  onPressed: _busy ? null : _search,
                ),
              ),
              onSubmitted: (_) => _search(),
            ),
            if (_busy) const LinearProgressIndicator(),
            if (_error != null)
              Expanded(child: Center(child: Text(_error!, textAlign: TextAlign.center))),
            if (result != null) ...[
              if (result.partial)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Text(context.l.t('fsSearchPartial')),
                ),
              Expanded(
                child: result.matches.isEmpty
                    ? Center(child: Text(context.l.t('fsSearchNoMatches')))
                    : ListView.builder(
                        itemCount: result.matches.length,
                        itemBuilder: (context, index) {
                          final match = result.matches[index];
                          final path = '${match.path}:${match.line}';
                          return ListTile(
                            title: Tooltip(
                              message: path,
                              child: Text(path, maxLines: 1, overflow: TextOverflow.ellipsis),
                            ),
                            subtitle: Text(match.preview, maxLines: 2, overflow: TextOverflow.ellipsis),
                            onTap: () => Navigator.pop(context, match),
                          );
                        },
                      ),
              ),
            ],
          ],
        ),
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: Text(context.l.t('close')))],
    );
  }
}
