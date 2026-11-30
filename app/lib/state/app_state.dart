import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:web_socket_channel/io.dart';

import '../alert_sound.dart';
import '../api/api_client.dart';
import '../config.dart';
import '../l10n/language.dart';
import '../l10n/strings.dart';
import '../models/models.dart';
import '../theme.dart';
import '../tray.dart';
import '../update/app_updater.dart';
import '../user_config.dart';
import 'shell_command_history.dart';

/// Central reactive state: VPS registry, live snapshots, alerts, links.
class AppState extends ChangeNotifier {
  final ApiClient api = ApiClient(backendUrl);
  late final ShellCommandHistory shellCommandHistory = ShellCommandHistory();

  List<Vps> vpsList = [];
  final Map<String, VpsSnapshot> snapshots = {};
  List<Alert> alerts = [];
  List<ActionLog> actions = [];
  List<VpsLink> links = [];

  /// Rolling fleet averages for Overview sparklines (~24h at 1 sample / min).
  final List<FleetSample> fleetHistory = [];
  static const _historyMax = 24 * 60; // 1/min for 24h
  DateTime? _lastSampleAt;

  bool connected = false;
  String? lastError;

  /// UI power mode sent to backend: active, eco, or sleep.
  String uiPowerMode = 'active';

  /// A newer desktop-app release found on GitHub, or null when up to date.
  /// Set once on startup so the shell can show a banner; the Settings →
  /// Updates tab re-checks on demand and refreshes this.
  UpdateInfo? availableUpdate;

  IOWebSocketChannel? _ws;
  Timer? _reconnect;
  Timer? _staleCheck;
  Timer? _idleTimer;
  Timer? _sampleTimer;

  static const _idleTimeout = Duration(seconds: 120);

  DateTime alertsSeenAt = DateTime.now();
  int get unseenAlerts => alerts
      .where((a) => !a.resolved && !isMuted(a) && a.createdAt.isAfter(alertsSeenAt))
      .length;
  int get activeAlerts => alerts.where((a) => !a.resolved && !isMuted(a)).length;

  /// Muted "vpsId|type" pairs. Muting the condition rather than the alert row
  /// means the same problem firing again on the same host stays quiet, which is
  /// the point — an alert object is recreated every time it re-triggers.
  final Set<String> _muted = {};
  final UserSettings _settings = UserSettings.load();

  static String _muteKey(Alert a) => '${a.vpsId}|${a.type}';

  bool isMuted(Alert a) => _muted.contains(_muteKey(a));

  void toggleMute(Alert a) {
    final key = _muteKey(a);
    if (!_muted.remove(key)) _muted.add(key);
    _settings.raw['muted_alerts'] = _muted.toList();
    _settings.save();
    notifyListeners();
  }

  void _loadMutes() {
    final saved = _settings.raw['muted_alerts'];
    if (saved is List) {
      _muted.addAll(saved.whereType<String>());
    }
    animationsEnabled = _settings.raw['animations'] != false;
    startMinimised = _settings.raw['start_minimised'] == true;
    closeBehaviour = _settings.raw['close_behaviour'] as String? ?? 'tray';
    language = AppLanguageWire.fromWire(_settings.raw['language'] as String?);
    final cfg = UserConfigStore.load();
    sshMode = cfg.sshDisplayMode;
    filesMode = cfg.filesDisplayMode;
  }

  /// How the SSH and Files tools open; picked during setup, changeable in
  /// Settings. Stored in config.json next to the setup flag.
  SshDisplayMode sshMode = SshDisplayMode.fullscreen;
  SshDisplayMode filesMode = SshDisplayMode.fullscreen;

  void setDisplayModes({SshDisplayMode? ssh, SshDisplayMode? files}) {
    final cfg = UserConfigStore.load();
    if (ssh != null) sshMode = cfg.sshDisplayMode = ssh;
    if (files != null) filesMode = cfg.filesDisplayMode = files;
    UserConfigStore.save(cfg);
    notifyListeners();
  }

  /// Interface language. English by default; the onboarding wizard asks on
  /// first run. Every localized widget watches AppState, so switching
  /// re-renders the whole panel immediately.
  AppLanguage language = AppLanguage.en;

  void setLanguage(AppLanguage l) {
    if (language == l) return;
    language = l;
    _settings.raw['language'] = l.wire;
    _settings.save();
    notifyListeners();
  }

  /// Dark, light or following the OS. Stored in settings.json next to the
  /// language, and read before the first frame so the panel never flashes
  /// the wrong palette.
  late AppThemeMode themeMode = AppThemeModeWire.fromWire(_settings.raw['theme'] as String?);

  void setThemeMode(AppThemeMode m) {
    if (themeMode == m) return;
    themeMode = m;
    _settings.raw['theme'] = m.wire;
    _settings.save();
    applyThemeMode();
    notifyListeners();
  }

  /// Puts the palette for [themeMode] on screen. Called again when the OS
  /// switches between light and dark, which only matters for `system`.
  void applyThemeMode() {
    if (applyPalette(paletteFor(themeMode))) notifyListeners();
  }

  /// A tool window's settings changed in the main window: read the language
  /// and theme again.
  void reloadAppearance() {
    _settings.raw = UserSettings.load().raw;
    language = AppLanguageWire.fromWire(_settings.raw['language'] as String?);
    themeMode = AppThemeModeWire.fromWire(_settings.raw['theme'] as String?);
    applyThemeMode();
    notifyListeners();
  }

  /// Hover/selection transitions. No longer exposed as a setting — it stayed
  /// on for everyone anyway, and the flag is what widgets read.
  bool animationsEnabled = true;

  void setAnimationsEnabled(bool on) {
    if (animationsEnabled == on) return;
    animationsEnabled = on;
    _settings.raw['animations'] = on;
    _settings.save();
    notifyListeners();
  }

  /// Come up in the tray rather than on screen. Stored now, acted on once the
  /// tray exists — see the note in the Tray settings card.
  bool startMinimised = false;

  void setStartMinimised(bool on) {
    if (startMinimised == on) return;
    startMinimised = on;
    _settings.raw['start_minimised'] = on;
    _settings.save();
    notifyListeners();
  }

  /// What closing the window does: 'tray' keeps the backend and its alerts
  /// alive, 'quit' shuts the whole thing down.
  String closeBehaviour = 'tray';

  void setCloseBehaviour(String v) {
    if (closeBehaviour == v) return;
    closeBehaviour = v;
    _settings.raw['close_behaviour'] = v;
    _settings.save();
    Tray.setCloseToTray(v == 'tray');
    notifyListeners();
  }

  /// The runner starts with close-to-tray off and cannot read settings itself,
  /// so the stored choice has to be pushed to it once Dart is up.
  void applyTraySettings() => Tray.setCloseToTray(closeBehaviour == 'tray');

  bool get powerSaveMode => uiPowerMode != 'active';

  int get portsRefreshSeconds => switch (uiPowerMode) {
        'sleep' => 90,
        'eco' => 15,
        _ => 5,
      };

  int get staleThresholdSeconds => switch (uiPowerMode) {
        'sleep' => 100,
        'eco' => 25,
        _ => 8,
      };

  final StreamController<Alert> alertStream = StreamController.broadcast();

  /// False while this computer itself has no internet. The backend asks
  /// whenever an agent goes missing; until the line is back, servers are out
  /// of reach rather than down, and no offline alerts are raised.
  bool internetUp = true;
  DateTime? internetDownSince;

  /// Agents the registry no longer knows (state.json reset, restored
  /// backup) asking to be let back in. Only `ip` and `tailnet_name` are
  /// verified; the rest is what the agent says about itself.
  List<Map<String, dynamic>> rejoin = [];

  void _applyRejoin(Object? j) {
    rejoin = ((j as List?) ?? []).whereType<Map<String, dynamic>>().toList();
  }

  Future<void> answerRejoin(String ip, bool letIn) async {
    if (letIn) {
      await api.post('/api/vps/rejoin/${Uri.encodeComponent(ip)}');
    } else {
      await api.delete('/api/vps/rejoin/${Uri.encodeComponent(ip)}');
    }
    rejoin = rejoin.where((r) => r['ip'] != ip).toList();
    notifyListeners();
  }

  void _applyLocalNet(Object? j) {
    if (j is! Map<String, dynamic>) return;
    internetUp = j['online'] != false;
    internetDownSince = internetUp ? null : DateTime.tryParse('${j['since'] ?? ''}')?.toLocal();
  }

  /// Set in a tool window (lib/tool_window.dart): it only looks. Power modes
  /// and alert sounds belong to the main window — two windows switching the
  /// fleet between eco and active would fight, and every alert would chime
  /// twice.
  bool viewerOnly = false;

  /// Start for a tool window: data and the live stream, nothing else.
  Future<void> startViewer() async {
    viewerOnly = true;
    _loadMutes();
    await refreshAll();
    _connectWs();
    _staleCheck?.cancel();
    _staleCheck = Timer.periodic(const Duration(seconds: 10), (_) {
      _pruneSnapshots();
      notifyListeners();
    });
  }

  Future<void> start() async {
    _loadMutes();
    applyTraySettings();
    await refreshAll();
    _connectWs();
    _staleCheck?.cancel();
    _staleCheck = Timer.periodic(const Duration(seconds: 10), (_) {
      _pruneSnapshots();
      notifyListeners();
    });
    _sampleTimer?.cancel();
    _sampleTimer = Timer.periodic(const Duration(seconds: 60), (_) => _sampleFleet());
    _sampleFleet();
    _scheduleIdleTimer();
    _checkForUpdate();
  }

  /// Looks for a newer desktop-app release on GitHub. Detection only —
  /// nothing is downloaded until the user presses Update in Settings. The
  /// first check is delayed so it never races a cold start.
  Future<void> _checkForUpdate() async {
    try {
      final info = await AppUpdater.availableUpdate();
      _applyUpdateInfo(info);
    } catch (_) {
      // A failed check is not worth surfacing as an error: the banner simply
      // stays hidden and the Settings tab will report the failure on demand.
    }
  }

  /// Re-check on demand from the Settings tab. Returns the unfiltered info so
  /// the tab can tell the truth even about a suppressed version, while the
  /// banner still respects a deliberate rollback.
  Future<UpdateInfo?> recheckForUpdate() async {
    final info = await AppUpdater.availableUpdate();
    _applyUpdateInfo(info);
    return info;
  }

  void _applyUpdateInfo(UpdateInfo? info) {
    var banner = info;
    final suppressed = AppUpdater.suppressedVersion;
    if (banner != null && suppressed != null) {
      if (AppUpdater.isNewer(banner.version, suppressed)) {
        // GitHub moved past the version the user rolled back from — the
        // suppression has served its purpose.
        AppUpdater.clearSuppression();
      } else {
        banner = null;
      }
    }
    if (availableUpdate?.label != banner?.label) {
      availableUpdate = banner;
      notifyListeners();
    }
  }

  /// Set when the power mode changes: agents keep the old tick rate until the
  /// backend has told them about the new one, so for a moment their reports
  /// look late against the new threshold. Without this grace, switching back to
  /// active mode blanked every server for one tick.
  DateTime _powerModeChangedAt = DateTime.now();

  /// Fleet order, matching lessVPS in the backend's store: oldest first, id as
  /// the tiebreak.
  ///
  /// Insertion order, not name. The registry in the backend is a map and Go
  /// randomises map iteration, so the list used to arrive differently on every
  /// refresh; sorting by name fixed that but left a second way for a server to
  /// move, since renaming one reorders the list. Position now depends on
  /// nothing anybody can edit.
  ///
  /// This keeps a list rebuilt from a single update in step with one that came
  /// from a full refresh.
  void _sortVpsList() {
    vpsList.sort((a, b) {
      final byAge = a.createdAt.compareTo(b.createdAt);
      return byAge != 0 ? byAge : a.id.compareTo(b.id);
    });
  }

  bool isReportStale(Vps v) {
    if (!v.online) return true;
    final age = DateTime.now().difference(v.lastSeen.toLocal()).inSeconds;
    final sinceModeChange = DateTime.now().difference(_powerModeChangedAt).inSeconds;
    if (sinceModeChange < 15 && age <= 60) return false;
    return age > staleThresholdSeconds;
  }

  void bumpActivity() {
    if (uiPowerMode != 'active') {
      uiPowerMode = 'active';
      unawaited(_applyPowerMode());
      unawaited(refreshAll());
    }
    _scheduleIdleTimer();
    notifyListeners();
  }

  void enterEcoMode() {
    if (uiPowerMode == 'eco' || uiPowerMode == 'sleep') return;
    uiPowerMode = 'eco';
    unawaited(_applyPowerMode());
    notifyListeners();
  }

  void enterSleepMode() {
    if (uiPowerMode == 'sleep') return;
    uiPowerMode = 'sleep';
    unawaited(_applyPowerMode());
    notifyListeners();
  }

  void onUserAction() => bumpActivity();

  /// Window regained focus / machine woke up. Anything may have happened to the
  /// socket while we were away, so stop waiting out a backoff and re-check now.
  Future<void> onAppResumed() async {
    bumpActivity();
    _wsBackoff = _wsBackoffMin;
    await refreshAll();
    if (!connected) {
      _reconnect?.cancel();
      _connectWs();
    }
  }

  void _scheduleIdleTimer() {
    _idleTimer?.cancel();
    _idleTimer = Timer(_idleTimeout, enterEcoMode);
  }

  Future<void> _applyPowerMode() async {
    _powerModeChangedAt = DateTime.now();
    if (viewerOnly) return;
    try {
      await api.setPowerMode(uiPowerMode);
    } catch (_) {}
  }

  /// Installed plugins as GET /api/plugins lists them (see backend/plugins.go).
  List<Map<String, dynamic>> plugins = [];

  /// Sidebar tabs added by plugins.
  List<PluginTab> pluginTabs = [];

  /// Ids of panel parts plugins hid (beacle.hide).
  Set<String> pluginHidden = {};

  /// Bumped on every plugin change, so slots fetch their blocks again.
  int pluginsRevision = 0;

  /// Every plugin metric, keyed `plugin.metric`: label, unit, warn, crit.
  Map<String, Map<String, dynamic>> get pluginMetrics => {
        for (final p in plugins)
          if (p['enabled'] == true)
            for (final e in ((p['metrics'] as Map?) ?? const {}).entries)
              '${p['id']}.${e.key}': {'plugin': p['name'], ...(e.value as Map<String, dynamic>)},
      };

  /// A metric's declaration, by its key or a wildcard one ("x.disk_*" covers
  /// "x.disk_sda").
  Map<String, dynamic>? pluginMetricDef(String key) {
    final defs = pluginMetrics;
    if (defs[key] != null) return defs[key];
    String? best;
    for (final k in defs.keys) {
      if (k.endsWith('*') && key.startsWith(k.substring(0, k.length - 1)) && k.length > (best?.length ?? 0)) best = k;
    }
    return best == null ? null : defs[best];
  }

  Future<void> refreshPlugins() async {
    try {
      final r = await api.get('/api/plugins') as Map<String, dynamic>;
      plugins = [for (final p in (r['plugins'] as List? ?? [])) p as Map<String, dynamic>];
      pluginTabs = [for (final t in (r['tabs'] as List? ?? [])) PluginTab.fromJson(t as Map<String, dynamic>)];
      pluginHidden = {for (final h in (r['hide'] as List? ?? [])) '$h'};
      L.overrides = {
        for (final e in ((r['texts'] as Map?) ?? const {}).entries) '${e.key}': '${e.value}',
        for (final t in pluginTabs) t.key: t.title,
      };
    } catch (_) {
      // A backend from before plugins: nothing to show.
      return;
    }
    pluginsRevision++;
    notifyListeners();
  }

  Future<void> refreshAll() async {
    unawaited(refreshPlugins());
    try {
      final o = await api.overview();
      vpsList = ((o['vps'] as List?) ?? []).map((e) => Vps.fromJson(e)).toList();
      _sortVpsList();
      for (final s in (o['snapshots'] as List?) ?? []) {
        final snap = VpsSnapshot.fromJson(s as Map<String, dynamic>);
        snapshots[snap.vps.id] = snap;
      }
      alerts = ((o['alerts'] as List?) ?? []).map((e) => Alert.fromJson(e)).toList().reversed.toList();
      actions = ((o['actions'] as List?) ?? []).map((e) => ActionLog.fromJson(e)).toList().reversed.toList();
      links = ((o['links'] as List?) ?? []).map((e) => VpsLink.fromJson(e)).toList();
      _applyLocalNet(o['local_net']);
      _applyRejoin(o['rejoin']);
      lastError = null;
      _sampleFleet(force: true);
    } catch (e) {
      // Backend not reachable at all — the live socket is the source of truth
      // for `connected`, but a failed REST call already proves it is down.
      connected = false;
      lastError = '$e';
    }
    notifyListeners();
  }

  void _connectWs() {
    _reconnect?.cancel();
    _ws?.sink.close();
    final wsUrl = '${backendUrl.replaceFirst('http', 'ws')}/ws';
    try {
      final ws = IOWebSocketChannel.connect(wsUrl, pingInterval: const Duration(seconds: 10));
      _ws = ws;
      // Every handler checks it still owns the current socket: closing the old
      // one fires onDone *after* the replacement is live, and acting on that
      // would tear down the healthy connection we just made.
      ws.stream.listen(
        _onWsMessage,
        onDone: () => _onWsClosed(ws),
        onError: (_) => _onWsClosed(ws),
      );
      // Only claim to be connected once the socket is really open — reporting it
      // optimistically hid a backend that was still starting up.
      ws.ready.then((_) {
        if (_ws != ws) return;
        _wsBackoff = _wsBackoffMin;
        connected = true;
        lastError = null;
        notifyListeners();
      }).catchError((Object e) {
        if (_ws != ws) return;
        lastError = '$e';
        _scheduleReconnect();
      });
    } catch (e) {
      lastError = '$e';
      _scheduleReconnect();
    }
  }

  static const _wsBackoffMin = Duration(seconds: 1);
  static const _wsBackoffMax = Duration(seconds: 5);
  Duration _wsBackoff = _wsBackoffMin;

  void _onWsClosed(IOWebSocketChannel ws) {
    if (_ws != ws) return; // a superseded socket finishing its teardown
    _scheduleReconnect();
  }

  void _scheduleReconnect() {
    connected = false;
    notifyListeners();
    if (_reconnect?.isActive ?? false) return;
    final wait = _wsBackoff;
    _wsBackoff = wait * 2 > _wsBackoffMax ? _wsBackoffMax : wait * 2;
    _reconnect = Timer(wait, () {
      refreshAll();
      _connectWs();
    });
  }

  void _onWsMessage(dynamic raw) {
    Map<String, dynamic> msg;
    try {
      msg = jsonDecode(raw as String) as Map<String, dynamic>;
    } catch (_) {
      return;
    }
    final payload = msg['payload'];
    switch (msg['type']) {
      case 'vps_update':
        final snap = VpsSnapshot.fromJson(payload as Map<String, dynamic>);
        snapshots[snap.vps.id] = snap;
        final i = vpsList.indexWhere((v) => v.id == snap.vps.id);
        if (i >= 0) {
          vpsList[i] = snap.vps;
        } else {
          // A server appearing between full refreshes would otherwise sit at
          // the end until the next list arrived and then jump into place.
          vpsList.add(snap.vps);
          _sortVpsList();
        }
        break;
      case 'vps_list':
        vpsList = ((payload as List?) ?? []).map((e) => Vps.fromJson(e)).toList();
        _sortVpsList();
        _pruneSnapshots();
        break;
      case 'alert':
        final a = Alert.fromJson(payload as Map<String, dynamic>);
        // The same alert comes back when its condition clears, same id and
        // resolved: true. That is a removal, not an update — a problem that is
        // over should leave the list rather than sit in it greyed out, which is
        // how the panel ended up showing a server as troubled long after it
        // recovered. The backend has already dropped its copy.
        final existing = alerts.indexWhere((x) => x.id == a.id);
        if (a.resolved) {
          if (existing >= 0) alerts.removeAt(existing);
        } else if (existing >= 0) {
          alerts[existing] = a;
        } else {
          alerts.insert(0, a);
        }
        alertStream.add(a);
        // Muted conditions stay silent: muting is a promise to stop bringing
        // this one up, and a chime is bringing it up.
        if (!viewerOnly && !a.resolved && existing < 0 && !isMuted(a)) AlertSound.play(a.severity);
        break;
      case 'link_update':
        final l = VpsLink.fromJson(payload as Map<String, dynamic>);
        final i = links.indexWhere((x) => x.id == l.id);
        if (i >= 0) {
          links[i] = l;
        } else {
          links.add(l);
        }
        break;
      case 'local_net':
        _applyLocalNet(payload);
        break;
      case 'rejoin':
        _applyRejoin(payload);
        break;
      case 'plugins':
        unawaited(refreshPlugins());
        return;
      case 'action':
        actions.insert(0, ActionLog.fromJson(payload as Map<String, dynamic>));
        if (actions.length > 300) actions.removeLast();
        break;
    }
    notifyListeners();
  }

  /// Drops snapshots of servers that left the registry. A late or missing
  /// report is *not* a reason to throw the data away: every screen already
  /// gates on [isReportStale], and discarding it meant a two-second network
  /// blip emptied the whole panel until the next full push arrived.
  void _pruneSnapshots() {
    final known = vpsList.map((v) => v.id).toSet();
    snapshots.removeWhere((id, _) => !known.contains(id));
  }

  void _sampleFleet({bool force = false}) {
    final now = DateTime.now();
    if (!force && _lastSampleAt != null && now.difference(_lastSampleAt!) < const Duration(seconds: 45)) {
      return;
    }
    double cpu = 0, ram = 0, netIn = 0, netOut = 0;
    var n = 0;
    for (final v in vpsList) {
      if (!v.online || isReportStale(v)) continue;
      final m = snapshots[v.id]?.metrics;
      if (m == null) continue;
      cpu += m.cpuPercent;
      ram += m.memPercent;
      for (final net in m.network) {
        netIn += net.rxPerSec.toDouble();
        netOut += net.txPerSec.toDouble();
      }
      n++;
    }
    if (n == 0) return;
    _lastSampleAt = now;
    fleetHistory.add(FleetSample(
      at: now,
      cpu: cpu / n,
      ram: ram / n,
      netIn: netIn,
      netOut: netOut,
    ));
    while (fleetHistory.length > _historyMax) {
      fleetHistory.removeAt(0);
    }
  }

  void markAlertsSeen() {
    alertsSeenAt = DateTime.now();
    notifyListeners();
  }

  Future<void> resolveAlert(String id) async {
    await api.resolveAlert(id);
    alerts = await api.alerts();
    alerts = alerts.reversed.toList();
    notifyListeners();
  }

  Future<void> refreshLinks() async {
    links = await api.links();
    notifyListeners();
  }

  @override
  void dispose() {
    _ws?.sink.close();
    _reconnect?.cancel();
    _staleCheck?.cancel();
    _idleTimer?.cancel();
    _sampleTimer?.cancel();
    alertStream.close();
    super.dispose();
  }
}

/// A sidebar tab a plugin added with beacle.slot("nav.tab", ...).
class PluginTab {
  final String plugin, id, title, icon;
  const PluginTab(this.plugin, this.id, this.title, this.icon);
  PluginTab.fromJson(Map<String, dynamic> j)
      : plugin = '${j['plugin'] ?? ''}',
        id = '${j['id'] ?? ''}',
        title = '${j['title'] ?? j['id'] ?? ''}',
        icon = '${j['icon'] ?? ''}';

  /// Its localization key: the title is served through L.overrides, so the
  /// sidebar, top bar and search treat it like any built-in page.
  String get key => 'plugin:$plugin/$id';
}

/// One fleet-wide metric sample for Overview charts.
class FleetSample {
  final DateTime at;
  final double cpu, ram, netIn, netOut;
  const FleetSample({
    required this.at,
    required this.cpu,
    required this.ram,
    required this.netIn,
    required this.netOut,
  });
}
