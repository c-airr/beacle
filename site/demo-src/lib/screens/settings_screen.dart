import 'package:beacle/io_stub.dart';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../api/api_client.dart';
import '../backend/autostart.dart';
import '../backend/config_maintenance.dart';
import '../config.dart';
import '../l10n/language.dart';
import '../l10n/strings.dart';
import '../models/models.dart';
import '../paths.dart';
import '../state/app_state.dart';
import '../theme.dart';
import '../tool_window.dart';
import '../tray.dart';
import '../update/agent_updater.dart';
import '../update/app_updater.dart';
import '../user_config.dart';
import '../widgets/common.dart';
import '../widgets/plugins_settings.dart';
import '../widgets/wg_switch.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> with SingleTickerProviderStateMixin {
  String? updateStatus;
  UpdateInfo? staged;
  UpdateInfo? available;
  bool checking = false;
  bool downloading = false;

  // Agent updates: filled by "Check for updates" against GitHub, never
  // assumed — the Update buttons only exist once a newer release is seen.
  AgentReleaseInfo? agentLatest;
  bool agentChecking = false;
  String? agentUpdateStatus;
  final Set<String> agentUpdating = {};
  bool agentPickerBusy = false;
  bool agentUpdatingAll = false;

  late final TabController _tabs = TabController(length: 6, vsync: this);
  bool? autostartOn;

  // Notifications tab
  WebhooksConfig? webhooks;
  List<WebhookTarget> whEdit = [];
  bool whLoading = false;
  bool whSaving = false;
  bool whTesting = false;
  String? whStatus;

  // Status tab
  List<TailscaleDevice> tsDevices = [];
  bool tsLoading = false;
  String? tsError;
  WgStatus? wgStatus;
  bool wgLoading = false;
  String? wgError;
  List<String> netChecks = [];
  bool netChecking = false;
  String? maintenanceStatus;

  @override
  void initState() {
    super.initState();
    Autostart.isEnabled().then((v) {
      if (mounted) setState(() => autostartOn = v);
    });
    // The Status tab used to show "Not checked yet" until the user pressed
    // Refresh. Loading once on init means the Tailscale section is already
    // populated by the time the user opens Settings.
    _loadTailscale();
    _loadWireGuard();
    _tabs.addListener(_onTabChanged);
    // Seed the Updates tab with whatever the startup check already found, so
    // the Update button is not greyed out for a second check on first open.
    final state = context.read<AppState>();
    available = state.availableUpdate;
  }

  void _onTabChanged() {
    // Re-fetch when the user comes back to the Status tab, so a stale device
    // list does not sit there for the whole session.
    if (_tabs.index == 2 && !tsLoading) {
      _loadTailscale();
    }
    if (_tabs.index == 2 && !wgLoading) {
      _loadWireGuard();
    }
    if (_tabs.index == 3 && webhooks == null && !whLoading) {
      _loadWebhooks();
    }
  }

  @override
  void dispose() {
    _tabs.removeListener(_onTabChanged);
    _tabs.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
          child: TabBar(
            controller: _tabs,
            isScrollable: true,
            tabAlignment: TabAlignment.start,
            dividerColor: BeacleColors.border,
            indicatorColor: BeacleColors.text,
            labelColor: BeacleColors.text,
            unselectedLabelColor: BeacleColors.textDim,
            tabs: [
              Tab(text: context.l.t('setGeneral')),
              Tab(text: context.l.t('setUpdates')),
              Tab(text: context.l.t('setStatus')),
              Tab(text: context.l.t('setNotify')),
              Tab(text: context.l.t('setWireGuard')),
              Tab(text: context.l.t('setPlugins')),
            ],
          ),
        ),
        Expanded(
          child: TabBarView(
            controller: _tabs,
            children: [
              _generalTab(state),
              _updatesTab(state),
              _statusTab(state),
              _notifyTab(state),
              _wireGuardTab(state),
              const PluginsSettings(),
            ],
          ),
        ),
      ],
    );
  }

  Widget _generalTab(AppState state) {
    return SmoothListView(
      padding: const EdgeInsets.all(20),
      children: [
        PanelCard(
          title: context.l.t('stAppearance'),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _choice(
                label: context.l.t('stTheme'),
                detail: context.l.t('stThemeDetail'),
                value: state.themeMode.wire,
                options: {
                  AppThemeMode.dark.wire: context.l.t('stDark'),
                  AppThemeMode.light.wire: context.l.t('stLight'),
                  AppThemeMode.system.wire: context.l.t('stSystem'),
                },
                onChanged: (v) {
                  state.setThemeMode(AppThemeModeWire.fromWire(v));
                  ToolWindows.appearanceChanged();
                },
              ),
              const Divider(height: 24),
              _choice(
                label: context.l.t('setLanguage'),
                detail: context.l.t('setLanguageDetail'),
                value: state.language.wire,
                options: {for (final l in AppLanguage.values) l.wire: l.label},
                onChanged: (v) {
                  state.setLanguage(AppLanguageWire.fromWire(v));
                  ToolWindows.appearanceChanged();
                },
              ),
              const Divider(height: 24),
              _choice(
                label: context.l.t('setSshMode'),
                detail: context.l.t('setModeDetail'),
                value: state.sshMode.wire,
                options: _modeOptions(context),
                onChanged: (v) => state.setDisplayModes(ssh: SshDisplayModeWire.fromWire(v)),
              ),
              const Divider(height: 24),
              _choice(
                label: context.l.t('setFilesMode'),
                detail: context.l.t('setModeDetail'),
                value: state.filesMode.wire,
                options: _modeOptions(context),
                onChanged: (v) => state.setDisplayModes(files: SshDisplayModeWire.fromWire(v)),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        PanelCard(
          title: context.l.t('stStartup'),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (!Autostart.supported)
                Text(
                  context.l.t('stAutostartWinOnly'),
                  style: TextStyle(fontSize: 12, color: BeacleColors.textDim),
                )
              else ...[
                _toggle(
                  label: context.l.t('stAutostart'),
                  detail: context.l.t('stAutostartDetail'),
                  value: autostartOn ?? false,
                  enabled: autostartOn != null,
                  onChanged: (v) async {
                    final ok = await Autostart.setEnabled(v, minimised: state.startMinimised);
                    final now = await Autostart.isEnabled();
                    if (!mounted) return;
                    setState(() => autostartOn = now);
                    if (!ok && now != v) {
                      showToast(context, L.read(context).t('stAutostartFail'), error: true);
                    }
                  },
                ),
                // Only meaningful once something starts on its own, so it stays
                // out of the way until then.
                if (autostartOn == true) ...[
                  const Divider(height: 24),
                  Padding(
                    padding: const EdgeInsets.only(left: 18),
                    child: _toggle(
                      label: context.l.t('stStartMin'),
                      detail: context.l.t('stStartMinDetail'),
                      value: state.startMinimised,
                      enabled: Tray.supported,
                      // The flag lives in the autostart command, so the entry is
                      // rewritten rather than a setting merely stored.
                      onChanged: (v) async {
                        state.setStartMinimised(v);
                        await Autostart.setEnabled(true, minimised: v);
                      },
                    ),
                  ),
                ],
              ],
            ],
          ),
        ),
        const SizedBox(height: 16),
        PanelCard(
          title: context.l.t('stTray'),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _choice(
                label: context.l.t('stCloseLabel'),
                detail: context.l.t('stCloseDetail'),
                value: state.closeBehaviour,
                options: {'tray': context.l.t('stCloseTray'), 'quit': context.l.t('stCloseQuit')},
                onChanged: state.setCloseBehaviour,
                enabled: Tray.supported,
              ),
              if (!Tray.supported) ...[
                const SizedBox(height: 12),
                Text(
                  context.l.t('stTrayWinOnly'),
                  style: TextStyle(fontSize: 11, color: BeacleColors.textDim, height: 1.45),
                ),
              ] else ...[
                const SizedBox(height: 12),
                Text(
                  context.l.t('stTrayHint'),
                  style: TextStyle(fontSize: 11, color: BeacleColors.textDim, height: 1.45),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }

  /// A setting with a fixed set of answers. Disabled options still show what
  /// the choice is, which is the honest version of "coming soon".
  Map<String, String> _modeOptions(BuildContext context) => {
        SshDisplayMode.separateWindow.wire: context.l.t('obSshSeparate'),
        SshDisplayMode.splitView.wire: context.l.t('obSshSplit'),
        SshDisplayMode.fullscreen.wire: context.l.t('obSshFullscreen'),
      };

  Widget _choice({
    required String label,
    required String detail,
    required String value,
    required Map<String, String> options,
    required ValueChanged<String> onChanged,
    bool enabled = true,
  }) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500)),
              const SizedBox(height: 3),
              Text(detail, style: TextStyle(fontSize: 11, color: BeacleColors.textDim, height: 1.4)),
            ],
          ),
        ),
        const SizedBox(width: 16),
        DropdownButtonHideUnderline(
          child: DropdownButton<String>(
            value: options.containsKey(value) ? value : options.keys.first,
            dropdownColor: BeacleColors.surfaceHi,
            style: TextStyle(fontSize: 13, color: BeacleColors.text),
            items: [
              for (final e in options.entries)
                DropdownMenuItem(value: e.key, child: Text(e.value)),
            ],
            onChanged: enabled && options.length > 1 ? (v) => onChanged(v ?? value) : null,
          ),
        ),
      ],
    );
  }

  Widget _toggle({
    required String label,
    required String detail,
    required bool value,
    required ValueChanged<bool> onChanged,
    bool enabled = true,
  }) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500)),
              const SizedBox(height: 3),
              Text(detail, style: TextStyle(fontSize: 11, color: BeacleColors.textDim, height: 1.4)),
            ],
          ),
        ),
        const SizedBox(width: 16),
        Switch(value: value, onChanged: enabled ? onChanged : null),
      ],
    );
  }

  Widget _updatesTab(AppState state) {
    final hasPrev = AppUpdater.hasPrevious;
    return SmoothListView(
      padding: const EdgeInsets.all(20),
      children: [
        PanelCard(
          title: context.l.t('stDesktopUpdates'),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(context.l.f('stCurrentVersion', {'v': appVersion}), style: const TextStyle(fontSize: 13)),
            const SizedBox(height: 4),
            Text(
              AppUpdater.selfUpdateSupported
                  ? context.l.t('stUpdatesFrom')
                  : context.l.t('stUpdatesManual'),
              style: TextStyle(fontSize: 12, color: BeacleColors.textDim),
            ),
            const SizedBox(height: 14),
            // The forward flow is Check → Update → Apply. Check only looks at
            // GitHub; Update downloads and stages; Apply swaps the install
            // and restarts. Rollback is the side exit, only present when an
            // in-place update left a previous build behind.
            Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                SmallButton(context.l.t('stCheckUpdates'), icon: Icons.search, onPressed: checking || downloading ? null : () async {
                  setState(() {
                    checking = true;
                    updateStatus = null;
                  });
                  try {
                    final info = await state.recheckForUpdate();
                    setState(() {
                      available = info;
                      updateStatus = info == null
                          ? L.read(context).t('stLatest')
                          : L.read(context).f('stVersionAvailable', {'v': info.label});
                    });
                  } catch (e) {
                    setState(() => updateStatus = L.read(context).f('stCheckFailed', {'e': e}));
                  } finally {
                    setState(() => checking = false);
                  }
                }),
                if (available != null)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                          decoration: BoxDecoration(
                            color: BeacleColors.surfaceHi,
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(color: BeacleColors.border),
                          ),
                          child: Text('v${available!.rebuild ? appLabel : appVersion}', style: TextStyle(fontSize: 11, color: BeacleColors.textDim)),
                        ),
                        Padding(
                          padding: EdgeInsets.symmetric(horizontal: 6),
                          child: Icon(Icons.arrow_forward, size: 16, color: BeacleColors.ok),
                        ),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                          decoration: BoxDecoration(
                            color: BeacleColors.ok.withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(color: BeacleColors.ok.withValues(alpha: 0.4)),
                          ),
                          child: Text('v${available!.label}', style: TextStyle(fontSize: 11, color: BeacleColors.ok, fontWeight: FontWeight.w500)),
                        ),
                      ],
                    ),
                  ),
                // Offered only where the in-place swap actually works. A
                // button that stages an update this platform cannot apply
                // fails at the worst possible moment.
                if (available != null && AppUpdater.selfUpdateSupported)
                  SmallButton(context.l.t('stUpdate'), icon: Icons.system_update, color: BeacleColors.ok, onPressed: downloading ? null : () async {
                    setState(() {
                      downloading = true;
                      updateStatus = null;
                    });
                    try {
                      await AppUpdater.downloadAndStage(available!);
                      if (!mounted) return;
                      setState(() {
                        staged = available;
                        updateStatus = L.read(context).f('stStaged', {'v': staged!.label});
                      });
                    } catch (e) {
                      setState(() => updateStatus = '$e');
                    } finally {
                      setState(() => downloading = false);
                    }
                  }),
                if (staged != null)
                  SmallButton(context.l.t('stApply'), icon: Icons.restart_alt, color: BeacleColors.ok, onPressed: () async {
                    try {
                      await AppUpdater.applyAndRestart();
                    } catch (e) {
                      setState(() => updateStatus = '$e');
                    }
                  }),
                if (hasPrev)
                  SmallButton(context.l.t('stRollback'), icon: Icons.history, color: BeacleColors.warn, onPressed: () async {
                    try {
                      await AppUpdater.rollbackAndRestart();
                    } catch (e) {
                      setState(() => updateStatus = '$e');
                    }
                  }),
                SmallButton(context.l.t('stChooseVersion'), icon: Icons.list_alt, onPressed: downloading ? null : _pickDesktopVersion),
              ],
            ),
            if (checking || downloading)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: LinearProgressIndicator(minHeight: 3, color: checking ? null : BeacleColors.ok),
              ),
            if (updateStatus != null)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Text(updateStatus!, style: TextStyle(fontSize: 12, color: BeacleColors.textDim)),
              ),
          ]),
        ),
        const SizedBox(height: 16),
        PanelCard(
          title: context.l.t('stAgentUpdates'),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(
              context.l.t('stAgentUpdatesBody'),
              style: TextStyle(fontSize: 12, color: BeacleColors.textDim),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                SmallButton(context.l.t('stCheckUpdates'), icon: Icons.search,
                    onPressed: agentChecking ? null : () => _checkAgentUpdates(state)),
                if (agentLatest != null) _latestAgentChip(agentLatest!),
                // Only once a check has proved there is something to install,
                // and only while there is more than one server to save the
                // trouble on — with one, its own button is right there.
                if (_agentsNeedingUpdate(state).length > 1)
                  SmallButton(
                    agentUpdatingAll
                        ? context.l.t('stUpdatingAll')
                        : context.l.f('stUpdateAllN', {'n': _agentsNeedingUpdate(state).length}),
                    icon: Icons.system_update_alt,
                    color: BeacleColors.ok,
                    onPressed: agentUpdatingAll || agentChecking
                        ? null
                        : () => _updateAllAgents(state),
                  ),
                if (agentChecking)
                  const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
              ],
            ),
            if (agentUpdateStatus != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(agentUpdateStatus!, style: TextStyle(fontSize: 12, color: BeacleColors.textDim)),
              ),
            const SizedBox(height: 12),
            if (state.vpsList.isEmpty)
              Text(context.l.t('stNoVps'), style: TextStyle(fontSize: 12, color: BeacleColors.textDim))
            else
              for (final v in state.vpsList)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      StatusDot(v.status, size: 8),
                      SizedBox(width: 140, child: Text(v.name, style: const TextStyle(fontSize: 13))),
                      Text('v${v.agentVersion.isEmpty ? '?' : v.agentVersion}',
                          style: TextStyle(fontSize: 12, color: BeacleColors.textDim)),
                      if (_agentUpdateAvailable(v))
                        SmallButton(
                          agentUpdating.contains(v.id) ? context.l.t('stUpdating') : context.l.t('stUpdate'),
                          icon: Icons.system_update_alt,
                          color: BeacleColors.ok,
                          onPressed: !v.online || agentUpdating.contains(v.id)
                              ? null
                              : () => _updateAgent(state, v, null),
                        ),
                      SmallButton(context.l.t('stChooseVersion'), icon: Icons.list_alt,
                          onPressed: !v.online || agentPickerBusy ? null : () => _pickAgentVersion(state, v)),
                    ],
                  ),
                ),
          ]),
        ),
      ],
    );
  }

  /// Chip next to "Check for updates" showing what GitHub currently offers.
  Widget _latestAgentChip(AgentReleaseInfo info) {
    final label = info.version != null
        ? context.l.f('stLatestChip', {'v': info.version})
        : context.l.f('stLatestBuildChip', {'d': info.publishedAt?.toLocal().toString().substring(0, 16) ?? info.tag});
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: BeacleColors.surfaceHi,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: BeacleColors.border),
      ),
      child: Text(label, style: TextStyle(fontSize: 11, color: BeacleColors.textDim)),
    );
  }

  /// Servers with an update waiting. Drives both the Update all button's
  /// presence and the list it acts on, so the two cannot disagree about what
  /// "all" means.
  List<Vps> _agentsNeedingUpdate(AppState state) =>
      state.vpsList.where(_agentUpdateAvailable).toList();

  /// The Update button exists only after a successful check proved something
  /// newer is out there, and stays hidden for the release the user
  /// deliberately downgraded away from.
  bool _agentUpdateAvailable(Vps v) {
    if (!v.online || agentLatest == null) return false;

    // Digests first, because they answer the question being asked: are the
    // bytes on GitHub different from the bytes this agent is running. Version
    // numbers cannot — a rebuild republished under the same tag keeps its
    // number, which is how a fleet sat two months stale while the panel
    // reported it current.
    // Measured against the asset built for this machine — an arm64 server
    // compared with the amd64 binary differs by definition, and asked to
    // update again every time it had just updated.
    final remote = agentLatest!.digestFor(v.arch);
    if (remote != null && v.agentDigest.isNotEmpty) {
      return remote != v.agentDigest;
    }

    // No digest on one side or the other: an agent too old to report one, or a
    // release predating GitHub's digests. Fall back to comparing versions.
    final latest = agentLatest!.version;
    if (latest == null) {
      // Nothing orderable either — the user decides; the build date in the
      // chip says how fresh the release is.
      return true;
    }
    if (v.agentVersion.isEmpty) return true;
    return AgentUpdater.isActionable(latest, v.agentVersion);
  }

  Future<void> _checkAgentUpdates(AppState state) async {
    setState(() {
      agentChecking = true;
      agentUpdateStatus = null;
    });
    try {
      final info = await AgentUpdater.latestAgentRelease();
      if (!mounted) return;
      if (info == null) {
        setState(() => agentUpdateStatus = L.read(context).t('stAgentReadFail'));
        return;
      }
      // A release newer than the one the user walked away from makes the
      // suppression obsolete.
      final suppressed = AgentUpdater.suppressedVersion;
      if (info.version != null &&
          suppressed != null &&
          AppUpdater.isNewer(info.version!, suppressed)) {
        AgentUpdater.clearSuppression();
      }
      final l = L.read(context);
      setState(() {
        agentLatest = info;
        final outdated = state.vpsList.where(_agentUpdateAvailable).length;
        if (info.version == null) {
          agentUpdateStatus =
              l.f('stNoVersionAsset', {'d': info.publishedAt?.toLocal().toString().substring(0, 16) ?? '?'});
        } else if (outdated == 0) {
          agentUpdateStatus = l.f('stAgentsCurrent', {'v': info.version});
        } else {
          agentUpdateStatus = l.f('stAgentAvailable', {'v': info.version, 'n': outdated});
        }
        // Worth saying out loud which question was answered: a digest match is
        // certainty about the bytes, a version match is a claim about a label.
        if (info.digests.isEmpty) {
          agentUpdateStatus = '${agentUpdateStatus!} ${l.t('stNoDigest')}';
        }
      });
    } catch (e) {
      if (mounted) setState(() => agentUpdateStatus = L.read(context).f('stAgentCheckFailed', {'e': e}));
    } finally {
      if (mounted) setState(() => agentChecking = false);
    }
  }

  /// Updates every agent the check found something newer for.
  ///
  /// One at a time, deliberately. Each agent restarts as it finishes, so
  /// firing the whole fleet at once means losing sight of every server
  /// simultaneously — and if the new build is bad, losing all of them rather
  /// than the first one. Sequential also keeps the running commentary useful:
  /// the toast names the server it is on.
  Future<void> _updateAllAgents(AppState state) async {
    final targets = _agentsNeedingUpdate(state);
    if (targets.isEmpty) {
      showToast(context, L.read(context).t('stAllCurrentToast'));
      return;
    }

    final go = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: BeacleColors.surface,
        title: Text(ctx.l.t('stUpdateAllTitle'), style: const TextStyle(fontSize: 15)),
        content: SizedBox(
          width: 380,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                ctx.l.f('stUpdateAllBody', {'n': targets.length}),
                style: TextStyle(fontSize: 12, color: BeacleColors.textDim, height: 1.45),
              ),
              const SizedBox(height: 10),
              for (final v in targets)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: Text('· ${v.name}  (v${v.agentVersion})',
                      style: const TextStyle(fontSize: 12)),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(ctx.l.t('cancel'))),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(ctx.l.t('stUpdateAll')),
          ),
        ],
      ),
    );
    if (go != true || !mounted) return;

    setState(() => agentUpdatingAll = true);
    var done = 0, failed = 0;
    try {
      for (final v in targets) {
        if (!mounted) return;
        setState(() => agentUpdating.add(v.id));
        try {
          await state.api.agentUpdate(v.id);
          done++;
        } catch (_) {
          // Carry on: one unreachable server should not stop the rest of the
          // fleet from being updated. The count reports it at the end.
          failed++;
        } finally {
          if (mounted) setState(() => agentUpdating.remove(v.id));
        }
      }
    } finally {
      if (mounted) setState(() => agentUpdatingAll = false);
    }
    if (!mounted) return;
    showToast(
      context,
      failed == 0
          ? L.read(context).f('stUpdatedN', {'n': done})
          : L.read(context).f('stUpdatedFailed', {'n': done, 'f': failed}),
      error: failed > 0,
    );
  }

  Future<void> _updateAgent(AppState state, Vps v, String? tag) async {
    setState(() => agentUpdating.add(v.id));
    try {
      final r = await state.api.agentUpdate(v.id, tag: tag);
      if (mounted) showToast(context, '${v.name}: $r');
    } catch (e) {
      if (mounted) showToast(context, '$e', error: true);
    } finally {
      if (mounted) setState(() => agentUpdating.remove(v.id));
    }
  }

  /// Version picker for one VPS: every GitHub release that ships agent
  /// binaries. Downgrades ask twice so a misclick cannot roll an agent back.
  Future<void> _pickAgentVersion(AppState state, Vps v) async {
    setState(() => agentPickerBusy = true);
    List<AgentReleaseInfo> releases;
    try {
      releases = await AgentUpdater.agentReleases();
    } catch (e) {
      if (mounted) showToast(context, L.read(context).f('stReleasesFail', {'e': e}), error: true);
      setState(() => agentPickerBusy = false);
      return;
    }
    if (!mounted) return;
    setState(() => agentPickerBusy = false);
    if (releases.isEmpty) {
      showToast(context, L.read(context).t('stNoAgentReleases'), error: true);
      return;
    }
    final chosen = await showDialog<AgentReleaseInfo>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: BeacleColors.surface,
        title: Text(ctx.l.f('stAgentVersionFor', {'name': v.name}), style: const TextStyle(fontSize: 15)),
        content: SizedBox(
          width: 420,
          height: 320,
          child: SmoothListView(
            children: [
              for (final r in releases)
                ListTile(
                  dense: true,
                  title: Text(r.version != null ? 'v${r.version}' : r.tag,
                      style: const TextStyle(fontSize: 13)),
                  subtitle: Text(
                    '${r.tag}${r.prerelease ? ' · ${ctx.l.t('stTestBuild')}' : ''}'
                    '${r.publishedAt != null ? ' · ${r.publishedAt!.toLocal().toString().substring(0, 16)}' : ''}',
                    style: TextStyle(fontSize: 11, color: r.prerelease ? BeacleColors.warn : BeacleColors.textDim),
                  ),
                  trailing: r.version != null && r.version == v.agentVersion
                      ? Text(ctx.l.t('stReinstallTag'), style: TextStyle(fontSize: 11, color: BeacleColors.ok))
                      : null,
                  onTap: () => Navigator.of(ctx).pop(r),
                ),
            ],
          ),
        ),
        actions: [TextButton(onPressed: () => Navigator.of(ctx).pop(), child: Text(ctx.l.t('cancel')))],
      ),
    );
    if (chosen == null || !mounted) return;
    final downgrade = chosen.version != null &&
        v.agentVersion.isNotEmpty &&
        AppUpdater.compareVersions(chosen.version!, v.agentVersion) < 0;
    final label = chosen.version != null ? 'v${chosen.version}' : chosen.tag;
    final reinstall = chosen.version != null && chosen.version == v.agentVersion;
    final ok = await _confirmInstall(
      title: L.read(context).f(reinstall ? 'stReinstallOn' : 'stInstallOn', {'label': label, 'name': v.name}),
      message: L.read(context).f('stAgentInstallBody', {'label': label}) +
          (chosen.prerelease ? '\n\n${L.read(context).t('stTestWarn')}' : ''),
      downgrade: downgrade,
      downgradeMessage:
          L.read(context).f('stAgentDowngrade', {'name': v.name, 'cur': v.agentVersion, 'label': label}),
    );
    if (ok != true || !mounted) return;
    if (downgrade && agentLatest?.version != null) {
      AgentUpdater.suppressNotificationsFor(agentLatest!.version!);
    }
    await _updateAgent(state, v, chosen.tag);
  }

  /// Version picker for the desktop app: stable GitHub releases only (drafts
  /// and pre-releases are filtered out inside AppUpdater.releases).
  Future<void> _pickDesktopVersion() async {
    List<UpdateInfo> releases;
    try {
      releases = await AppUpdater.releases();
    } catch (e) {
      if (mounted) showToast(context, L.read(context).f('stReleasesFail', {'e': e}), error: true);
      return;
    }
    if (!mounted) return;
    if (releases.isEmpty) {
      showToast(context, L.read(context).t('stNoReleases'), error: true);
      return;
    }
    final chosen = await showDialog<UpdateInfo>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: BeacleColors.surface,
        title: Text(ctx.l.t('stPickVersion'), style: const TextStyle(fontSize: 15)),
        content: SizedBox(
          width: 420,
          height: 320,
          child: SmoothListView(
            children: [
              for (final r in releases)
                ListTile(
                  dense: true,
                  title: Text('v${r.version}', style: const TextStyle(fontSize: 13)),
                  subtitle: r.notes.trim().isEmpty
                      ? null
                      : Text(r.notes.trim().split('\n').first,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 11, color: BeacleColors.textDim)),
                  // A release can be rebuilt under the same tag, so the
                  // running version is a reinstall, not a dead end.
                  trailing: r.version == appVersion
                      ? Text(ctx.l.t('stReinstallTag'), style: TextStyle(fontSize: 11, color: BeacleColors.ok))
                      : null,
                  onTap: () => Navigator.of(ctx).pop(r),
                ),
            ],
          ),
        ),
        actions: [TextButton(onPressed: () => Navigator.of(ctx).pop(), child: Text(ctx.l.t('cancel')))],
      ),
    );
    if (chosen == null || !mounted) return;
    final reinstall = chosen.version == appVersion;
    final downgrade = AppUpdater.compareVersions(chosen.version, appVersion) < 0;
    final ok = await _confirmInstall(
      title: L.read(context).f(reinstall ? 'stReinstallV' : 'stInstallV', {'v': chosen.version}),
      message: reinstall
          ? L.read(context).f('stReinstallBody', {'v': chosen.version})
          : L.read(context).t('stInstallBody'),
      downgrade: downgrade,
      downgradeMessage: L.read(context).f('stAppDowngrade', {'cur': appVersion, 'v': chosen.version}),
    );
    if (ok != true || !mounted) return;
    if (downgrade) {
      // After the restart the running build is older than GitHub's latest —
      // remember what we walked away from so the banner does not nag.
      AppUpdater.suppressNotificationsFor(available?.version ?? appVersion);
    }
    setState(() {
      downloading = true;
      updateStatus = null;
    });
    try {
      await AppUpdater.downloadAndStage(chosen);
      if (!mounted) return;
      setState(() {
        staged = chosen;
        updateStatus = L.read(context).f('stStaged', {'v': staged!.version});
      });
    } catch (e) {
      setState(() => updateStatus = '$e');
    } finally {
      setState(() => downloading = false);
    }
  }

  /// One confirmation for updates, two for downgrades — going back a version
  /// must be impossible to trigger by accident.
  Future<bool?> _confirmInstall({
    required String title,
    required String message,
    required bool downgrade,
    String? downgradeMessage,
  }) async {
    final first = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: BeacleColors.surface,
        title: Text(title, style: const TextStyle(fontSize: 15)),
        content: Text(message, style: TextStyle(fontSize: 13, color: BeacleColors.textDim)),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: Text(ctx.l.t('cancel'))),
          TextButton(onPressed: () => Navigator.of(ctx).pop(true), child: Text(ctx.l.t('continueBtn'))),
        ],
      ),
    );
    if (first != true || !mounted || !downgrade) return first;
    return showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: BeacleColors.surface,
        title: Text(ctx.l.t('stConfirmDowngrade'), style: TextStyle(fontSize: 15, color: BeacleColors.warn)),
        content: Text(
          '${downgradeMessage ?? ctx.l.t('stOlderVersion')}\n\n${ctx.l.t('stSure')}',
          style: TextStyle(fontSize: 13, color: BeacleColors.textDim),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: Text(ctx.l.t('cancel'))),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(ctx.l.t('stYesDowngrade'), style: TextStyle(color: BeacleColors.warn)),
          ),
        ],
      ),
    );
  }

  /// One label/value line. Values are selectable because half of what this tab
  /// shows exists to be pasted somewhere else.
  Widget _field(String label, String value, {Color? tone, bool mono = false}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 170,
            child: Text(label, style: TextStyle(fontSize: 12, color: BeacleColors.textDim)),
          ),
          Expanded(
            child: SelectableText(
              value,
              style: TextStyle(
                fontSize: 12,
                color: tone ?? BeacleColors.text,
                fontFamily: mono ? 'Consolas' : null,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _runMaintenance(String label, Future<String> Function() action) async {
    setState(() => maintenanceStatus = null);
    try {
      final msg = await action();
      if (mounted) setState(() => maintenanceStatus = msg);
    } catch (e) {
      if (mounted) setState(() => maintenanceStatus = L.read(context).f('stOpFailed', {'op': label, 'e': e}));
    }
  }

  Future<void> _loadWireGuard() async {
    setState(() {
      wgLoading = true;
      wgError = null;
    });
    try {
      final st = await context.read<AppState>().api.wireGuardStatus();
      if (mounted) {
        setState(() {
          wgStatus = st;
          wgLoading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          wgError = '$e';
          wgStatus = null;
          wgLoading = false;
        });
      }
    }
  }

  Future<void> _loadTailscale() async {
    setState(() {
      tsLoading = true;
      tsError = null;
    });
    try {
      final devs = await context.read<AppState>().api.tailscaleDevices();
      if (mounted) {
        setState(() {
          tsDevices = devs;
          tsLoading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          tsError = '$e';
          tsDevices = [];
          tsLoading = false;
        });
      }
    }
  }

  /// Walks the path a VPS actually depends on, in order, and reports each hop.
  /// One line saying "something is wrong" would send you looking in the wrong
  /// place half the time.
  Future<void> _validateNetwork(AppState state) async {
    setState(() {
      netChecking = true;
      netChecks = [];
    });
    final out = <String>[];
    final l = L.read(context);

    out.add(state.connected
        ? '✓ ${l.f('stNetBackendOk', {'url': localBackendUrl})}'
        : '✗ ${l.f('stNetBackendDown', {'e': state.lastError ?? l.t('stUnknownError')})}');

    try {
      final devs = await state.api.tailscaleDevices();
      final self = devs.where((d) => d.self).firstOrNull;
      out.add('✓ ${l.f('stNetTsOk', {'n': devs.length})}');
      if (self == null) {
        out.add('✗ ${l.t('stNetSelfMissing')}');
      } else {
        out.add(self.ips.isEmpty
            ? '✗ ${l.t('stNetSelfNoIp')}'
            : '✓ ${l.f('stNetSelf', {'name': self.name, 'ip': self.ips.first})}');
      }
      final offline = devs.where((d) => !d.self && !d.online).length;
      if (offline > 0) out.add('· ${l.f('stNetOffline', {'n': offline})}');
    } catch (e) {
      out.add('✗ ${l.f('stNetTsFail', {'e': e})}');
    }

    if (state.vpsList.isEmpty) {
      out.add('· ${l.t('stNetNoVps')}');
    } else {
      final online = state.vpsList.where((v) => v.online).length;
      final agentDown = state.vpsList.where((v) => v.status == 'agent_down').length;
      out.add('${online == state.vpsList.length ? '✓' : '·'} '
          '${l.f('stNetAgents', {'on': online, 'all': state.vpsList.length})}');
      if (agentDown > 0) {
        out.add('✗ ${l.f('stNetAgentDown', {'n': agentDown})}');
      }
    }

    if (mounted) {
      setState(() {
        netChecks = out;
        netChecking = false;
      });
    }
  }

  Future<void> _loadWebhooks() async {
    setState(() {
      whLoading = true;
      whStatus = null;
    });
    try {
      final w = await context.read<AppState>().api.getWebhooks();
      if (!mounted) return;
      setState(() {
        webhooks = w;
        whEdit = w.targets
            .map((t) => WebhookTarget(id: t.id, kind: t.kind, url: t.url, chatId: t.chatId))
            .toList();
        whLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        whLoading = false;
        whStatus = '$e';
      });
    }
  }

  Future<void> _saveWebhooks() async {
    setState(() {
      whSaving = true;
      whStatus = null;
    });
    try {
      context.read<AppState>().onUserAction();
      await context.read<AppState>().api.setWebhooks(whEdit);
      await _loadWebhooks();
      if (!mounted) return;
      setState(() {
        whSaving = false;
        whStatus = context.l.t('whSaved');
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        whSaving = false;
        whStatus = '$e';
      });
    }
  }

  Future<void> _setSenders(String primaryId, String secondaryId) async {
    setState(() => whStatus = null);
    try {
      context.read<AppState>().onUserAction();
      await context.read<AppState>().api.setWebhookSenders(primaryId, secondaryId);
      // The backend re-elects and pushes the fleet in the background; the
      // election itself is immediate, so the reload already shows the result.
      await _loadWebhooks();
    } catch (e) {
      if (!mounted) return;
      setState(() => whStatus = '$e');
    }
  }

  Future<void> _setPanelQuiet(int minutes) async {
    setState(() => whStatus = null);
    try {
      context.read<AppState>().onUserAction();
      await context.read<AppState>().api.setPanelQuiet(minutes);
      await _loadWebhooks();
    } catch (e) {
      if (!mounted) return;
      setState(() => whStatus = '$e');
    }
  }

  /// Off by default: the panel is a desktop app, and a closed lid or the
  /// home line dropping is no news. Someone running it on an always-on
  /// machine wants to hear when it stops.
  Widget _panelQuietChoice() {
    final l = context.l;
    final current = webhooks!.panelQuietMin;
    final options = <String, String>{
      '0': l.t('whPanelQuietNever'),
      '15': l.f('whPanelQuietMin', {'n': 15}),
      '60': l.f('whPanelQuietHours', {'n': 1}),
      '360': l.f('whPanelQuietHours', {'n': 6}),
    };
    options.putIfAbsent('$current', () => l.f('whPanelQuietMin', {'n': current}));
    return _choice(
      label: l.t('whPanelQuiet'),
      detail: l.t('whPanelQuietHint'),
      value: '$current',
      options: options,
      onChanged: (v) {
        final n = int.tryParse(v) ?? 0;
        if (n != current) _setPanelQuiet(n);
      },
    );
  }

  /// One sender seat: automatic or a chosen server, with who actually holds
  /// the seat right now underneath (a chosen server that is offline is
  /// stood in for by the automatic pick).
  Widget _senderChoice(
    AppState state, {
    required String label,
    required String pinned,
    required String other,
    required Vps? current,
    required ValueChanged<String> onChanged,
  }) {
    final l = context.l;
    final options = <String, String>{'': l.t('whAuto')};
    for (final v in state.vpsList) {
      if (v.status == 'pending' || v.id == other) continue;
      options[v.id] = v.name;
    }
    // Keep a pin to a server the list no longer shows selectable.
    if (pinned.isNotEmpty && !options.containsKey(pinned)) {
      options[pinned] = pinned;
    }
    final now = current?.name;
    final String detail;
    if (now == null) {
      detail = l.t('whNowNone');
    } else if (pinned.isNotEmpty && current!.id != pinned) {
      detail = l.f('whPinOffline', {'pin': options[pinned] ?? pinned, 'name': now});
    } else {
      detail = l.f('whNow', {'name': now});
    }
    return _choice(
      label: label,
      detail: detail,
      value: pinned,
      options: options,
      onChanged: (v) {
        if (v != pinned) onChanged(v);
      },
    );
  }

  Future<void> _testWebhooks() async {
    setState(() {
      whTesting = true;
      whStatus = null;
    });
    try {
      final via = await context.read<AppState>().api.testWebhooks();
      if (!mounted) return;
      setState(() {
        whTesting = false;
        whStatus = context.l.f('whTestSent', {'via': via});
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        whTesting = false;
        whStatus = '$e';
      });
    }
  }

  Widget _notifyTab(AppState state) {
    return SmoothListView(
      padding: const EdgeInsets.all(20),
      children: [
        PanelCard(
          title: context.l.t('whSenders'),
          trailing: SmallButton(context.l.t('refresh'),
              icon: Icons.refresh, onPressed: whLoading ? null : _loadWebhooks),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(context.l.t('whExplainer'),
                  style: TextStyle(fontSize: 12, color: BeacleColors.textDim)),
              const SizedBox(height: 10),
              if (whLoading && webhooks == null)
                const SizedBox(
                    width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
              else if (webhooks != null) ...[
                if (webhooks!.primary == null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: Text(context.l.t('whNoWatchers'),
                        style: TextStyle(fontSize: 12, color: BeacleColors.warn)),
                  ),
                _senderChoice(state,
                    label: context.l.t('whPrimary'),
                    pinned: webhooks!.pinnedPrimary,
                    other: webhooks!.pinnedSecondary,
                    current: webhooks!.primary,
                    onChanged: (id) => _setSenders(id, webhooks!.pinnedSecondary)),
                const SizedBox(height: 12),
                _senderChoice(state,
                    label: context.l.t('whSecondary'),
                    pinned: webhooks!.pinnedSecondary,
                    other: webhooks!.pinnedPrimary,
                    current: webhooks!.secondary,
                    onChanged: (id) => _setSenders(webhooks!.pinnedPrimary, id)),
                const SizedBox(height: 12),
                _panelQuietChoice(),
              ],
            ],
          ),
        ),
        const SizedBox(height: 16),
        PanelCard(
          title: context.l.t('whTargets'),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (whEdit.isEmpty)
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Text(context.l.t('whEmpty'),
                      style:
                          TextStyle(fontSize: 12, color: BeacleColors.textDim)),
                ),
              for (var i = 0; i < whEdit.length; i++) _webhookEditor(i),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  SmallButton('+ Discord',
                      icon: Icons.add,
                      onPressed: () => setState(() =>
                          whEdit.add(WebhookTarget(kind: 'discord')))),
                  SmallButton('+ ntfy',
                      icon: Icons.add,
                      onPressed: () =>
                          setState(() => whEdit.add(WebhookTarget(kind: 'ntfy')))),
                  SmallButton('+ Telegram',
                      icon: Icons.add,
                      onPressed: () => setState(
                          () => whEdit.add(WebhookTarget(kind: 'telegram')))),
                ],
              ),
              const SizedBox(height: 14),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  SmallButton(context.l.t('save'),
                      icon: Icons.check,
                      onPressed: whSaving ? null : _saveWebhooks),
                  SmallButton(context.l.t('whTest'),
                      icon: Icons.send_outlined,
                      onPressed:
                          (whTesting || whEdit.isEmpty) ? null : _testWebhooks),
                ],
              ),
              if (whStatus != null)
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Text(whStatus!,
                      style:
                          TextStyle(fontSize: 12, color: BeacleColors.textDim)),
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _webhookEditor(int i) {
    final t = whEdit[i];
    final isTelegram = t.kind == 'telegram';
    return Container(
      key: ValueKey('${t.id}-$i'),
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: BeacleColors.bg,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: BeacleColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            DropdownButtonHideUnderline(
              child: DropdownButton<String>(
                value: t.kind,
                dropdownColor: BeacleColors.surfaceHi,
                style: TextStyle(fontSize: 13, color: BeacleColors.text),
                items: const [
                  DropdownMenuItem(value: 'discord', child: Text('Discord')),
                  DropdownMenuItem(value: 'ntfy', child: Text('ntfy')),
                  DropdownMenuItem(value: 'telegram', child: Text('Telegram')),
                ],
                onChanged: (v) => setState(() => t.kind = v ?? 'discord'),
              ),
            ),
            const Spacer(),
            IconButton(
              icon: const Icon(Icons.delete_outline, size: 17),
              tooltip: context.l.t('delete'),
              color: BeacleColors.err,
              visualDensity: VisualDensity.compact,
              onPressed: () => setState(() => whEdit.removeAt(i)),
            ),
          ]),
          const SizedBox(height: 6),
          Text(
              isTelegram
                  ? context.l.t('whTelegramToken')
                  : t.kind == 'ntfy'
                      ? context.l.t('whNtfyUrl')
                      : context.l.t('whDiscordUrl'),
              style: TextStyle(fontSize: 11, color: BeacleColors.textDim)),
          const SizedBox(height: 4),
          TextFormField(
            key: ValueKey('${t.id}-$i-url'),
            initialValue: t.url,
            onChanged: (v) => t.url = v.trim(),
            obscureText: isTelegram,
            decoration: InputDecoration(
              hintText: isTelegram
                  ? '123456:ABC-DEF…'
                  : t.kind == 'ntfy'
                      ? 'https://ntfy.sh/beacle-alerts'
                      : 'https://discord.com/api/webhooks/…',
              isDense: true,
              contentPadding:
                  const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
            ),
            style: const TextStyle(fontSize: 12, fontFamily: 'Consolas'),
          ),
          if (isTelegram) ...[
            const SizedBox(height: 8),
            Text(context.l.t('whChatId'),
                style: TextStyle(fontSize: 11, color: BeacleColors.textDim)),
            const SizedBox(height: 4),
            TextFormField(
              key: ValueKey('${t.id}-$i-chat'),
              initialValue: t.chatId,
              onChanged: (v) => t.chatId = v.trim(),
              decoration: const InputDecoration(
                hintText: '123456789',
                isDense: true,
                contentPadding:
                    EdgeInsets.symmetric(horizontal: 10, vertical: 9),
              ),
              style: const TextStyle(fontSize: 12, fontFamily: 'Consolas'),
            ),
          ],
        ],
      ),
    );
  }

  /// Moving servers off Tailscale, and back. The banner that offers the
  /// switch can be closed for good; this tab is where it lives after that.
  Widget _wireGuardTab(AppState state) {
    final onWg = state.vpsList.where((v) => v.isWireGuard).toList();
    return SmoothListView(
      padding: const EdgeInsets.all(20),
      children: [
        PanelCard(title: context.l.t('wgToTitle'), child: const WireGuardSwitchPanel()),
        const SizedBox(height: 16),
        PanelCard(
          title: context.l.t('wgOnTitle'),
          child: onWg.isEmpty
              ? Text(context.l.t('wgOnNone'), style: TextStyle(fontSize: 12, color: BeacleColors.textDim))
              : Column(
                  children: [
                    for (final v in onWg)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        child: Row(children: [
                          StatusDot(v.status),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(v.name, style: const TextStyle(fontSize: 13), overflow: TextOverflow.ellipsis),
                          ),
                          Text(v.wgEndpoint,
                              style: TextStyle(fontSize: 11, color: BeacleColors.textDim, fontFamily: 'Consolas')),
                          const SizedBox(width: 12),
                          SmallButton(context.l.t('wgSwitchBack'),
                              icon: Icons.undo, onPressed: () => _switchBack(state, v)),
                        ]),
                      ),
                  ],
                ),
        ),
      ],
    );
  }

  Future<void> _switchBack(AppState state, Vps v) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('${ctx.l.t('wgSwitchBack')} — ${v.name}'),
        content: Text(ctx.l.t('wgSwitchBackConfirm')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(ctx.l.t('cancel'))),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: Text(ctx.l.t('wgSwitchBack'))),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    try {
      await state.api.switchBackTailscale(v.id);
      await state.refreshAll();
    } catch (e) {
      if (mounted) showToast(context, '$e', error: true);
    }
  }

  Widget _statusTab(AppState state) {
    final self = tsDevices.where((d) => d.self).firstOrNull;
    final peers = tsDevices.where((d) => !d.self).toList();
    final selfIp = self?.ips.firstOrNull ?? '';

    return SmoothListView(
      padding: const EdgeInsets.all(20),
      children: [
        PanelCard(
          title: 'BACKEND',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _field(
                context.l.t('stBackendStatus'),
                state.connected
                    ? context.l.t('stRunning')
                    : '${context.l.t('stStopped')} — ${state.lastError ?? context.l.t('stNoConnection')}',
                tone: state.connected ? BeacleColors.ok : BeacleColors.err,
              ),
              _field(context.l.t('stBackendPort'), localBackendUrl.split(':').last),
              _field(context.l.t('stDataDir'), BeaclePaths.configDir, mono: true),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  SmallButton(context.l.t('stOpenDataDir'), icon: Icons.folder_open, onPressed: () {
                    final l = L.read(context);
                    _runMaintenance(l.t('stOpeningFolder'), () async {
                      await ConfigMaintenance.openDataDirectory();
                      return l.f('stOpened', {'p': BeaclePaths.configDir});
                    });
                  }),
                  SmallButton(context.l.t('stBackup'), icon: Icons.save_alt, onPressed: () {
                    final l = L.read(context);
                    _runMaintenance(l.t('stBackupOp'), () async {
                      final path = await ConfigMaintenance.backup();
                      return l.f('stBackedUp', {'p': path});
                    });
                  }),
                  SmallButton(context.l.t('stRestore'), icon: Icons.restore, onPressed: () => _restoreDialog(state)),
                  SmallButton(context.l.t('stClearCache'), icon: Icons.cleaning_services, onPressed: () {
                    final l = L.read(context);
                    _runMaintenance(l.t('stClearingCache'), () async {
                      final freed = await ConfigMaintenance.clearCache();
                      return freed == 0
                          ? l.t('stCacheEmpty')
                          : l.f('stCacheCleared', {'size': fmtBytes(freed)});
                    });
                  }),
                ],
              ),
              if (maintenanceStatus != null)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text(maintenanceStatus!,
                      style: TextStyle(fontSize: 11, color: BeacleColors.textDim)),
                ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        PanelCard(
          title: context.l.t('wgStatusTitle').toUpperCase(),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _field(
                context.l.t('stTunnel'),
                wgLoading
                    ? context.l.t('stChecking')
                    : wgError != null
                        ? '${context.l.t('stUnavailable')} — $wgError'
                        : wgStatus == null
                            ? '—'
                            : wgStatus!.running
                                ? context.l.t('stRunning')
                                : context.l.t('wgStatusOff'),
                tone: wgError != null
                    ? BeacleColors.err
                    : wgStatus?.running == true
                        ? BeacleColors.ok
                        : BeacleColors.textDim,
              ),
              if (wgStatus != null && wgStatus!.publicKey.isNotEmpty)
                _field(context.l.t('stPanelKey'), wgStatus!.publicKey, mono: true),
              if (wgStatus != null && wgStatus!.error.isNotEmpty)
                _field(context.l.t('stError'), wgStatus!.error, tone: BeacleColors.err),
              if (wgStatus != null && wgStatus!.peers.isNotEmpty) ...[
                const SizedBox(height: 6),
                for (final p in wgStatus!.peers)
                  Padding(
                    padding: const EdgeInsets.only(left: 170, bottom: 3),
                    child: Text(
                      '${p.name} · ${p.endpoint} · ${p.lastHandshake > 0 ? context.l.t('stHandshakeOk') : context.l.t('stNoHandshake')}',
                      style: TextStyle(fontSize: 11, color: BeacleColors.textDim),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
              ],
              const SizedBox(height: 12),
              if (wgLoading)
                const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
              else
                SmallButton(context.l.t('refresh'), icon: Icons.refresh, onPressed: _loadWireGuard),
            ],
          ),
        ),
        const SizedBox(height: 16),
        PanelCard(
          title: 'TAILSCALE',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _field(
                context.l.t('stTsStatus'),
                tsLoading
                    ? context.l.t('stChecking')
                    : tsError != null
                        ? '${context.l.t('stUnavailable')} — $tsError'
                        : tsDevices.isEmpty
                            ? context.l.t('stNotChecked')
                            : context.l.t('connected'),
                tone: tsError != null
                    ? BeacleColors.err
                    : tsDevices.isEmpty
                        ? BeacleColors.textDim
                        : BeacleColors.ok,
              ),
              _field(context.l.t('stCurrentDevice'),
                  self == null ? '—' : '${self.name}${selfIp.isEmpty ? '' : '  ·  $selfIp'}'),
              _field(context.l.t('stConnectedDevices'),
                  tsDevices.isEmpty
                      ? '—'
                      : context.l.f('stOnlineOf', {'on': peers.where((d) => d.online).length, 'all': peers.length})),
              if (peers.isNotEmpty) ...[
                const SizedBox(height: 6),
                for (final d in peers.take(12))
                  Padding(
                    padding: const EdgeInsets.only(left: 170, bottom: 3),
                    child: Row(children: [
                      StatusDot(d.online ? 'online' : 'offline', size: 7),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text('${d.name}${d.ips.isEmpty ? '' : '  ${d.ips.first}'}',
                            style: TextStyle(fontSize: 11, color: BeacleColors.textDim),
                            overflow: TextOverflow.ellipsis),
                      ),
                    ]),
                  ),
                if (peers.length > 12)
                  Padding(
                    padding: const EdgeInsets.only(left: 170, top: 2),
                    child: Text(context.l.f('stMore', {'n': peers.length - 12}),
                        style: TextStyle(fontSize: 11, color: BeacleColors.textDim)),
                  ),
              ],
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  if (tsLoading)
                    const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                  else
                    SmallButton(context.l.t('stRefreshDevices'), icon: Icons.refresh, onPressed: _loadTailscale),
                  SmallButton(context.l.t('stValidateNet'), icon: Icons.checklist,
                      onPressed: netChecking ? null : () => _validateNetwork(state)),
                  SmallButton(
                    context.l.t('stCopyTsIp'),
                    icon: Icons.copy,
                    onPressed: selfIp.isEmpty
                        ? null
                        : () async {
                            await Clipboard.setData(ClipboardData(text: selfIp));
                            if (!mounted) return;
                            showToast(context, '${L.read(context).t('copied')} $selfIp');
                          },
                  ),
                ],
              ),
              if (netChecking)
                const Padding(
                  padding: EdgeInsets.only(top: 12),
                  child: LinearProgressIndicator(minHeight: 3),
                ),
              if (netChecks.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      for (final line in netChecks)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 3),
                          child: Text(
                            line,
                            style: TextStyle(
                              fontSize: 11,
                              height: 1.4,
                              color: line.startsWith('✗')
                                  ? BeacleColors.err
                                  : line.startsWith('✓')
                                      ? BeacleColors.ok
                                      : BeacleColors.textDim,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }

  Future<void> _restoreDialog(AppState state) async {
    final backups = ConfigMaintenance.backups();
    if (backups.isEmpty) {
      setState(() => maintenanceStatus = L.read(context).t('stNoBackups'));
      return;
    }
    final picked = await showDialog<Directory>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text(ctx.l.t('stRestoreWhich')),
        children: [
          for (final b in backups.take(20))
            SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, b),
              child: Text(b.path.split(Platform.pathSeparator).last,
                  style: const TextStyle(fontSize: 12, fontFamily: 'Consolas')),
            ),
        ],
      ),
    );
    if (picked == null) return;
    if (!mounted) return;
    final l = L.read(context);
    await _runMaintenance(l.t('stRestoreOp'), () async {
      final n = await ConfigMaintenance.restore(picked);
      return l.f('stRestored', {'n': n});
    });
  }
}
