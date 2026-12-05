import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../l10n/strings.dart';
import '../native_dialogs.dart';
import '../state/app_state.dart';
import '../theme.dart';
import '../update/app_updater.dart';
import 'common.dart';
import 'plugin_blocks.dart';

/// Settings → Plugins: install, link, switch on and off, remove, read logs.
class PluginsSettings extends StatelessWidget {
  const PluginsSettings({super.key});

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final l = context.l;
    return SmoothListView(
      padding: const EdgeInsets.all(20),
      children: [
        Text(l.t('plgIntro'), style: TextStyle(fontSize: 12, color: BeacleColors.textDim, height: 1.5)),
        const SizedBox(height: 12),
        Wrap(spacing: 8, runSpacing: 8, children: [
          SmallButton(l.t('plgInstallZip'), icon: Icons.add, onPressed: () => _installZip(context)),
          SmallButton(l.t('plgLinkFolder'), icon: Icons.folder_open_outlined, onPressed: () => _linkFolder(context)),
        ]),
        const SizedBox(height: 16),
        if (state.plugins.isEmpty)
          Text(l.t('plgNone'), style: TextStyle(fontSize: 12, color: BeacleColors.textDim))
        else
          // settings.section: what each plugin adds to its own card here.
          PluginSlot(
            slot: 'settings.section',
            builder: (context, renders, reload) => Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final p in state.plugins)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: _PluginCard(
                        p: p,
                        sections: [
                          for (final r in renders)
                            if (r.plugin == p['id']) r
                        ],
                        reload: reload),
                  ),
              ],
            ),
          ),
      ],
    );
  }

  Future<void> _installZip(BuildContext context) async {
    final files = await NativeDialogs.openFiles();
    if (files.isEmpty || !context.mounted) return;
    final bytes = await File(files.first).readAsBytes();
    if (!context.mounted) return;
    await installPlugin(context, {'zip': base64Encode(bytes)});
  }

  Future<void> _linkFolder(BuildContext context) async {
    final c = TextEditingController();
    final path = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(ctx.l.t('plgLinkFolder')),
        content: SizedBox(
          width: 460,
          child: TextField(
            controller: c,
            autofocus: true,
            decoration: InputDecoration(hintText: ctx.l.t('plgFolderPath'), isDense: true),
            onSubmitted: (v) => Navigator.pop(ctx, v.trim()),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(ctx.l.t('cancel'))),
          TextButton(onPressed: () => Navigator.pop(ctx, c.text.trim()), child: Text(ctx.l.t('plgInstall'))),
        ],
      ),
    );
    c.dispose();
    if (path == null || path.isEmpty || !context.mounted) return;
    await installPlugin(context, {'path': path});
  }
}

/// Shows what the package may do, then installs it on a yes.
Future<void> installPlugin(BuildContext context, Map<String, dynamic> src) async {
  final state = context.read<AppState>();
  state.onUserAction();
  try {
    final info = await state.api.post('/api/plugins/inspect', body: src) as Map<String, dynamic>;
    if (!context.mounted) return;
    final m = info['manifest'] as Map<String, dynamic>;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(ctx.l.f('plgConfirmTitle', {'name': m['name'], 'v': m['version']})),
        content: SizedBox(
          width: 460,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (info['installed_version'] != null)
                Text(ctx.l.f('plgUpgrade', {'v': info['installed_version']}), style: const TextStyle(fontSize: 12)),
              if (info['new_permissions'] == true) ...[
                const SizedBox(height: 6),
                Text(ctx.l.t('plgNewPerms'), style: TextStyle(fontSize: 12, color: BeacleColors.warn)),
              ],
              const SizedBox(height: 12),
              Text(ctx.l.t('plgCanDo'), style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
              const SizedBox(height: 6),
              _Review(notes: (info['review'] as List?) ?? const []),
              const SizedBox(height: 8),
              Text(ctx.l.t('plgEnforced'), style: TextStyle(fontSize: 11, color: BeacleColors.textDim)),
              if (_risky(info['review'])) ...[
                const SizedBox(height: 10),
                Text(ctx.l.t('plgTrustWarn'), style: TextStyle(fontSize: 12, color: BeacleColors.err)),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () =>
                _showCode(ctx, '${m['name']}', (info['files'] as Map?)?.cast<String, dynamic>() ?? const {}),
            child: Text(ctx.l.t('plgViewCode')),
          ),
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(ctx.l.t('cancel'))),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child:
                Text(ctx.l.t('plgInstall'), style: _risky(info['review']) ? TextStyle(color: BeacleColors.err) : null),
          ),
        ],
      ),
    );
    if (ok != true || !context.mounted) return;
    final done = await state.api.post('/api/plugins', body: src) as Map?;
    await state.refreshPlugins();
    if (!context.mounted) return;
    showToast(context, context.l.f('plgInstalled', {'name': m['name']}));
    // A plugin with its own setup screen is set up right away.
    if (done?['setup'] == true) await openPluginSetup(context, '${m['id']}', '${m['name']}');
  } catch (e) {
    if (context.mounted) showToast(context, '$e', error: true);
  }
}

bool _risky(Object? review) => review is List && review.any((n) => n is Map && n['level'] == 'danger');

/// The plugin's code, read before installing it.
Future<void> _showCode(BuildContext context, String name, Map<String, dynamic> files) => showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('$name · ${ctx.l.t('plgViewCode')}'),
        content: SizedBox(
          width: 760,
          height: 520,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final e in files.entries)
                  if ('${e.value ?? ''}'.isNotEmpty) ...[
                    Text(e.key, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
                    const SizedBox(height: 4),
                    SelectableText('${e.value}',
                        style: const TextStyle(fontSize: 11.5, fontFamily: 'Consolas', height: 1.35)),
                    const SizedBox(height: 16),
                  ],
              ],
            ),
          ),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: Text(ctx.l.t('close')))],
      ),
    );

/// What a plugin can do, in sentences, worst first (GET /api/plugins and
/// /inspect "review": the limits Beacle enforces, not a guess from its code).
class _Review extends StatelessWidget {
  final List<dynamic> notes;
  const _Review({required this.notes});

  static const _order = {'danger': 0, 'warn': 1, 'info': 2, 'ok': 3};

  @override
  Widget build(BuildContext context) {
    final list = [
      for (final n in notes)
        if (n is Map) n.cast<String, dynamic>()
    ]..sort((a, b) => (_order[a['level']] ?? 9).compareTo(_order[b['level']] ?? 9));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final n in list)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Icon(
                switch (n['level']) {
                  'danger' => Icons.error_outline,
                  'warn' => Icons.warning_amber_outlined,
                  'ok' => Icons.check_circle_outline,
                  _ => Icons.info_outline,
                },
                size: 14,
                color: switch (n['level']) {
                  'danger' => BeacleColors.err,
                  'warn' => BeacleColors.warn,
                  'ok' => BeacleColors.ok,
                  _ => BeacleColors.textDim,
                },
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  context.l.f('plgNote_${n['kind']}', {
                    'items': [for (final i in (n['items'] as List? ?? const [])) '$i'].join(', ')
                  }),
                  style: TextStyle(fontSize: 12, color: n['level'] == 'danger' ? BeacleColors.err : null),
                ),
              ),
            ]),
          ),
      ],
    );
  }
}

class _PluginCard extends StatelessWidget {
  final Map<String, dynamic> p;
  final List<SlotRender> sections;
  final VoidCallback reload;
  const _PluginCard({required this.p, required this.sections, required this.reload});

  String get _id => '${p['id']}';

  @override
  Widget build(BuildContext context) {
    final state = context.read<AppState>();
    final l = context.l;
    final enabled = p['enabled'] == true;
    final servers = (p['servers'] as Map<String, dynamic>?) ?? const {};
    final disabledOn = [for (final s in (p['disabled_on'] as List? ?? const [])) '$s'];
    final error = '${p['error'] ?? ''}';
    return PanelCard(
      title: '${p['name']}  ${p['version']}',
      trailing: Row(mainAxisSize: MainAxisSize.min, children: [
        if (enabled && p['setup'] == true)
          IconButton(
            icon: const Icon(Icons.settings_suggest_outlined, size: 16),
            tooltip: l.t('plgConfigure'),
            onPressed: () => openPluginSetup(context, _id, '${p['name']}'),
          ),
        if ((p['config'] as List?)?.isNotEmpty ?? false)
          IconButton(
            icon: const Icon(Icons.tune, size: 16),
            tooltip: l.t('plgSettings'),
            onPressed: () => _editSettings(context),
          ),
        IconButton(
          icon: const Icon(Icons.article_outlined, size: 16),
          tooltip: l.t('plgLog'),
          onPressed: () => _showLog(context),
        ),
        IconButton(
          icon: Icon(Icons.delete_outline, size: 16, color: BeacleColors.err),
          tooltip: l.t('delete'),
          onPressed: () => _remove(context),
        ),
        Switch(value: enabled, onChanged: (on) => _patch(context, {'enabled': on})),
      ]),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if ('${p['linked'] ?? ''}'.isNotEmpty)
            Text(l.f('plgLinked', {'path': p['linked']}),
                style: TextStyle(fontSize: 11, color: BeacleColors.textDim, fontFamily: 'Consolas')),
          _Review(notes: (p['review'] as List?) ?? const []),
          if (error.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(error, style: TextStyle(fontSize: 12, color: BeacleColors.err)),
          ],
          for (final r in sections) ...[
            const SizedBox(height: 10),
            PluginBlocks(render: r, onAction: reload),
          ],
          if (enabled && servers.isNotEmpty) ...[
            const SizedBox(height: 10),
            Text(l.t('plgServerToggle'), style: TextStyle(fontSize: 11, color: BeacleColors.textDim)),
            const SizedBox(height: 6),
            Wrap(spacing: 6, runSpacing: 6, children: [
              for (final v in state.vpsList)
                if (servers[v.id] is Map) _serverChip(context, v.id, v.name, servers[v.id] as Map, disabledOn),
            ]),
          ],
        ],
      ),
    );
  }

  Widget _serverChip(BuildContext context, String id, String name, Map st, List<String> disabledOn) {
    final s = '${st['state']}';
    final color = switch (s) {
      'running' => BeacleColors.ok,
      'error' => BeacleColors.err,
      'off' => BeacleColors.textDim,
      _ => BeacleColors.warn,
    };
    return Tooltip(
      message: '${st['error'] ?? context.l.t('plgState_$s')}',
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => _patch(context, {
          'disabled_on': disabledOn.contains(id) ? (disabledOn.toList()..remove(id)) : [...disabledOn, id],
        }),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: color.withValues(alpha: 0.6)),
          ),
          child: Text('$name · ${context.l.t('plgState_$s')}', style: TextStyle(fontSize: 11, color: color)),
        ),
      ),
    );
  }

  Future<void> _patch(BuildContext context, Map<String, dynamic> body) async {
    final state = context.read<AppState>();
    state.onUserAction();
    try {
      await state.api.patch('/api/plugins/$_id', body: body);
      await state.refreshPlugins();
    } catch (e) {
      if (context.mounted) showToast(context, '$e', error: true);
    }
  }

  Future<void> _editSettings(BuildContext context) async {
    final fields = [for (final f in (p['config'] as List? ?? const [])) (f as Map).cast<String, dynamic>()];
    final values = (p['values'] as Map?)?.cast<String, dynamic>() ?? const {};
    final config = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (_) => _SettingsDialog(name: '${p['name']}', fields: fields, values: values),
    );
    if (config == null || !context.mounted) return;
    await _patch(context, {'config': config});
    if (context.mounted) showToast(context, context.l.t('plgSettingsSaved'));
  }

  Future<void> _remove(BuildContext context) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('${ctx.l.t('delete')} — ${p['name']}'),
        content: Text(ctx.l.f('plgRemoveConfirm', {'name': p['name']})),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(ctx.l.t('cancel'))),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: Text(ctx.l.t('delete'))),
        ],
      ),
    );
    if (ok != true || !context.mounted) return;
    final state = context.read<AppState>();
    try {
      await state.api.delete('/api/plugins/$_id');
      await state.refreshPlugins();
    } catch (e) {
      if (context.mounted) showToast(context, '$e', error: true);
    }
  }

  Future<void> _showLog(BuildContext context) async {
    final state = context.read<AppState>();
    List<String> lines;
    try {
      lines = [for (final e in (await state.api.get('/api/plugins/$_id/log') as List? ?? [])) '$e'];
    } catch (e) {
      if (context.mounted) showToast(context, '$e', error: true);
      return;
    }
    if (!context.mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('${p['name']} · ${ctx.l.t('plgLog')}'),
        content: SizedBox(
          width: 640,
          height: 380,
          child: lines.isEmpty
              ? Text(ctx.l.t('plgLogEmpty'), style: TextStyle(fontSize: 12, color: BeacleColors.textDim))
              : SelectableText(lines.join('\n'), style: const TextStyle(fontSize: 12, fontFamily: 'Consolas')),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: Text(ctx.l.t('close')))],
      ),
    );
  }
}

/// The form a manifest's "config" describes. Returns what to save; a secret
/// left empty is not sent, so the saved one stays.
class _SettingsDialog extends StatefulWidget {
  final String name;
  final List<Map<String, dynamic>> fields;
  final Map<String, dynamic> values;
  const _SettingsDialog({required this.name, required this.fields, required this.values});

  @override
  State<_SettingsDialog> createState() => _SettingsDialogState();
}

class _SettingsDialogState extends State<_SettingsDialog> {
  late final Map<String, TextEditingController> _text = {
    for (final f in widget.fields)
      if (!const ['bool', 'select'].contains(f['type']))
        '${f['key']}': TextEditingController(
            text: f['type'] == 'secret' ? '' : '${widget.values[f['key']] ?? f['default'] ?? ''}'),
  };
  late final Map<String, Object?> _picked = {
    for (final f in widget.fields)
      if (const ['bool', 'select'].contains(f['type'])) '${f['key']}': widget.values[f['key']] ?? f['default'],
  };

  @override
  void dispose() {
    for (final c in _text.values) {
      c.dispose();
    }
    super.dispose();
  }

  Map<String, dynamic> _result() {
    final out = <String, dynamic>{};
    for (final f in widget.fields) {
      final key = '${f['key']}';
      switch (f['type']) {
        case 'bool':
          out[key] = _picked[key] == true;
        case 'select':
          if (_picked[key] != null) out[key] = '${_picked[key]}';
        case 'number':
          final n = double.tryParse(_text[key]!.text.trim().replaceAll(',', '.'));
          if (n != null) out[key] = n;
        case 'secret':
          if (_text[key]!.text.isNotEmpty) out[key] = _text[key]!.text;
        default:
          out[key] = _text[key]!.text.trim();
      }
    }
    return out;
  }

  Widget _field(Map<String, dynamic> f) {
    final key = '${f['key']}';
    final label = '${f['label'] ?? key}';
    final help = '${f['help'] ?? ''}';
    switch (f['type']) {
      case 'bool':
        return SwitchListTile(
          contentPadding: EdgeInsets.zero,
          dense: true,
          title: Text(label, style: const TextStyle(fontSize: 13)),
          subtitle: help.isEmpty ? null : Text(help, style: TextStyle(fontSize: 11, color: BeacleColors.textDim)),
          value: _picked[key] == true,
          onChanged: (v) => setState(() => _picked[key] = v),
        );
      case 'select':
        final options = [for (final o in (f['options'] as List? ?? const [])) '$o'];
        return DropdownButtonFormField<String>(
          initialValue: options.contains('${_picked[key]}') ? '${_picked[key]}' : null,
          decoration: InputDecoration(labelText: label, helperText: help.isEmpty ? null : help, isDense: true),
          items: [
            for (final o in options) DropdownMenuItem(value: o, child: Text(o, style: const TextStyle(fontSize: 13)))
          ],
          onChanged: (v) => setState(() => _picked[key] = v),
        );
    }
    final secret = f['type'] == 'secret';
    return TextField(
      controller: _text[key],
      obscureText: secret,
      keyboardType: f['type'] == 'number' ? const TextInputType.numberWithOptions(decimal: true, signed: true) : null,
      style: const TextStyle(fontSize: 13),
      decoration: InputDecoration(
        labelText: label,
        helperText: help.isEmpty ? null : help,
        hintText: secret && widget.values[key] == true ? context.l.t('plgSecretSet') : null,
        isDense: true,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text('${widget.name} · ${context.l.t('plgSettings')}'),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final f in widget.fields) Padding(padding: const EdgeInsets.only(bottom: 12), child: _field(f)),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text(context.l.t('cancel'))),
        TextButton(onPressed: () => Navigator.pop(context, _result()), child: Text(context.l.t('save'))),
      ],
    );
  }
}

/// A plugin's own setup screen (its plugin.setup slot), drawn by its Lua.
/// Saving restarts the plugin, so the screen follows it closely meanwhile.
Future<void> openPluginSetup(BuildContext context, String id, String name) => showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('$name · ${ctx.l.t('plgConfigure')}'),
        content: SizedBox(
          width: 560,
          child: PluginSlot(
            slot: 'plugin.setup',
            tab: id,
            refresh: const Duration(seconds: 2),
            builder: (context, renders, reload) => SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [for (final r in renders) PluginBlocks(render: r, onAction: reload)],
              ),
            ),
          ),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: Text(ctx.l.t('close')))],
      ),
    );

/// Plugins bundled in the Marketplace catalog for this build of Beacle.
class MarketplaceScreen extends StatefulWidget {
  const MarketplaceScreen({super.key});

  @override
  State<MarketplaceScreen> createState() => _MarketplaceScreenState();
}

class _MarketplaceScreenState extends State<MarketplaceScreen> {
  Map<String, dynamic>? _catalog;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    if (_error != null) {
      setState(() {
        _catalog = null;
        _error = null;
      });
    }
    final ref = appCommit.isNotEmpty ? appCommit : appVersion;
    try {
      final result =
          await context.read<AppState>().api.get(
                '/api/plugins/catalog?ref=${Uri.encodeQueryComponent(ref)}'
                '&version=${Uri.encodeQueryComponent(appVersion)}',
              )
              as Map<String, dynamic>;
      if (!mounted) return;
      setState(() {
        _catalog = result;
        _error = null;
      });
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  Future<void> _pick(String id) async {
    final ref = appCommit.isNotEmpty ? appCommit : appVersion;
    await installPlugin(context, {'catalog': id, 'ref': '${_catalog?['ref'] ?? ref}'});
    if (mounted) await _load();
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final plugins = [
      for (final entry in (_catalog?['plugins'] as List? ?? const [])) (entry as Map).cast<String, dynamic>(),
    ];
    return SmoothListView(
      padding: const EdgeInsets.all(20),
      children: [
        Align(
          alignment: Alignment.topLeft,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1040),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  l.t('plgMarketplaceIntro'),
                  style: TextStyle(fontSize: 13, color: BeacleColors.textDim, height: 1.5),
                ),
                const SizedBox(height: 16),
                if (_error case final error?)
                  PanelCard(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _MarketplaceStatus(
                          icon: Icons.error_outline,
                          label: l.f('plgCatalogError', {'error': error}),
                          color: BeacleColors.err,
                        ),
                        const SizedBox(height: 12),
                        SmallButton(l.t('refresh'), icon: Icons.refresh, onPressed: _load),
                      ],
                    ),
                  )
                else if (_catalog == null)
                  const PanelCard(
                    child: Center(
                      child: Padding(
                        padding: EdgeInsets.all(16),
                        child: SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2)),
                      ),
                    ),
                  )
                else if (plugins.isEmpty)
                  PanelCard(
                    child: _MarketplaceStatus(
                      icon: Icons.extension_outlined,
                      label: l.t('plgCatalogEmpty'),
                      color: BeacleColors.textDim,
                    ),
                  )
                else
                  LayoutBuilder(
                    builder: (context, constraints) {
                      const gap = 12.0;
                      final columns = constraints.maxWidth >= 660 ? 2 : 1;
                      final width = (constraints.maxWidth - gap * (columns - 1)) / columns;
                      return Column(
                        children: [
                          for (var start = 0; start < plugins.length; start += columns) ...[
                            if (start > 0) const SizedBox(height: gap),
                            IntrinsicHeight(
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  for (
                                    var column = 0;
                                    column < columns && start + column < plugins.length;
                                    column++
                                  ) ...[
                                    if (column > 0) const SizedBox(width: gap),
                                    SizedBox(
                                      width: width,
                                      child: _MarketplacePluginCard(plugin: plugins[start + column], onPick: _pick),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ],
                        ],
                      );
                    },
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _MarketplacePluginCard extends StatelessWidget {
  final Map<String, dynamic> plugin;
  final ValueChanged<String> onPick;

  const _MarketplacePluginCard({required this.plugin, required this.onPick});

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final installed = plugin['installed_version'];
    final compatible = plugin['compatible'] != false;
    final tags = (plugin['tags'] as List? ?? const []).whereType<String>().toList();
    final description = '${plugin['description'] ?? ''}';
    final icon = switch (tags) {
      _ when tags.contains('monitoring') => Icons.monitor_heart_outlined,
      _ when tags.contains('hardware') => Icons.memory_outlined,
      _ => Icons.extension_outlined,
    };

    return PanelCard(
      expand: true,
      footer: Column(
        children: [
          const SizedBox(height: 14),
          Divider(height: 1, color: BeacleColors.border),
          const SizedBox(height: 10),
          Container(
            width: double.infinity,
            alignment: Alignment.centerLeft,
            constraints: const BoxConstraints(minHeight: 36),
            child: SizedBox(
              width: double.infinity,
              child: Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 8,
                runSpacing: 8,
                children: [
                  if (installed != null)
                    _MarketplaceStatus(
                      icon: Icons.check_circle_outline,
                      label: l.f('plgInstalledTag', {'v': installed}),
                      color: BeacleColors.ok,
                    )
                  else
                    Text('v${plugin['version']}', style: TextStyle(fontSize: 12, color: BeacleColors.textDim)),
                  if (!compatible)
                    _MarketplaceStatus(
                      icon: Icons.info_outline,
                      label: l.f('plgNeedsBeacle', {'v': plugin['min_beacle']}),
                      color: BeacleColors.warn,
                    )
                  else if (installed == null || plugin['update'] == true)
                    SmallButton(
                      installed == null ? l.t('plgInstall') : l.f('plgUpdateTo', {'v': plugin['version']}),
                      icon: installed == null ? Icons.download_outlined : Icons.upgrade,
                      onPressed: () => onPick('${plugin['id']}'),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: BeacleColors.surfaceHi,
                  borderRadius: BorderRadius.circular(BeacleRadius.control),
                  border: Border.all(color: BeacleColors.border),
                ),
                child: Icon(icon, size: 19, color: BeacleColors.accent),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text('${plugin['name']}', style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
              ),
            ],
          ),
          if (description.isNotEmpty) ...[
            const SizedBox(height: 12),
            Text(
              description,
              style: TextStyle(
                fontSize: 13,
                color: Color.lerp(BeacleColors.textDim, BeacleColors.text, 0.3),
                height: 1.5,
              ),
            ),
          ],
          if (tags.isNotEmpty) ...[
            const SizedBox(height: 10),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final tag in tags)
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      border: Border.all(color: BeacleColors.border),
                      borderRadius: BorderRadius.circular(BeacleRadius.control),
                    ),
                    child: Text(tag, style: TextStyle(fontSize: 11, color: BeacleColors.textDim)),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _MarketplaceStatus extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color color;

  const _MarketplaceStatus({required this.icon, required this.label, required this.color});

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Icon(icon, size: 16, color: color),
      const SizedBox(width: 6),
      Flexible(
        child: Text(label, style: TextStyle(fontSize: 12, color: color)),
      ),
    ],
  );
}
