import 'dart:convert';

import 'package:http/http.dart' as http;

import '../config.dart';
import '../models/models.dart';

class TailscaleDevice {
  final String name, dns, os;
  final List<String> ips;
  final bool online, self;
  TailscaleDevice({
    required this.name,
    required this.dns,
    required this.ips,
    required this.os,
    required this.online,
    required this.self,
  });
  factory TailscaleDevice.fromJson(Map<String, dynamic> j) => TailscaleDevice(
        name: j['name'] as String? ?? '',
        dns: j['dns'] as String? ?? '',
        ips: ((j['ips'] as List?) ?? []).map((e) => e as String).toList(),
        os: j['os'] as String? ?? '',
        online: j['online'] == true,
        self: j['self'] == true,
      );
}

class ApiException implements Exception {
  final String message;
  final int status;

  /// Decoded error body, for callers that need more than the message
  /// (an upload resuming from `received`).
  final Object? body;
  ApiException(this.message, this.status, [this.body]);
  @override
  String toString() => message;
}

/// REST client for the Beacle backend. All agent operations go through the
/// backend proxy (`/api/vps/{id}/agent/...`), never directly to the agent.
class ApiClient {
  String baseUrl;
  final http.Client _http = http.Client();

  ApiClient(this.baseUrl);

  Uri _u(String path) => Uri.parse('$baseUrl$path');

  Future<dynamic> _req(String method, String path, {Object? body, Duration? timeout}) async {
    final req = http.Request(method, _u(path));
    req.headers['Content-Type'] = 'application/json';
    if (body != null) req.body = jsonEncode(body);
    final streamed = await _http.send(req).timeout(timeout ?? const Duration(seconds: 20));
    final resp = await http.Response.fromStream(streamed);
    dynamic decoded;
    try {
      decoded = jsonDecode(resp.body);
    } catch (_) {
      decoded = resp.body;
    }
    if (resp.statusCode >= 400) {
      final msg = decoded is Map ? (decoded['error'] ?? resp.body) : resp.body;
      throw ApiException('$msg', resp.statusCode, decoded);
    }
    return decoded;
  }

  Future<dynamic> get(String path) => _req('GET', path);
  Future<dynamic> post(String path, {Object? body}) => _req('POST', path, body: body);
  Future<dynamic> put(String path, {Object? body}) => _req('PUT', path, body: body);
  Future<dynamic> delete(String path) => _req('DELETE', path);
  Future<dynamic> patch(String path, {Object? body}) => _req('PATCH', path, body: body);

  Future<bool> health() async {
    try {
      final r = await get('/api/health');
      return r is Map && r['ok'] == true;
    } catch (_) {
      return false;
    }
  }

  Future<List<TailscaleDevice>> tailscaleDevices() async =>
      ((await get('/api/tailscale/devices')) as List? ?? [])
          .map((e) => TailscaleDevice.fromJson(e as Map<String, dynamic>))
          .toList();

  Future<Vps> createVps({
    required String name,
    String tailscaleName = '',
    String tailscaleIp = '',
    String transport = '',
    String publicIp = '',
    int wgPort = 0,
  }) async =>
      Vps.fromJson(await post('/api/vps', body: {
        'name': name,
        if (tailscaleName.isNotEmpty) 'tailscale_name': tailscaleName,
        if (tailscaleIp.isNotEmpty) 'tailscale_ip': tailscaleIp,
        if (transport.isNotEmpty) 'transport': transport,
        if (publicIp.isNotEmpty) 'public_ip': publicIp,
        if (wgPort > 0) 'wg_port': wgPort,
      }));

  Future<ConnectivityProbe> probeConnectivity(String host) async =>
      ConnectivityProbe.fromJson(await post('/api/connectivity/probe', body: {'host': host}));

  Future<String> wireGuardInstallCommand(String vpsId) async {
    final r = (await get('/api/vps/$vpsId/wireguard/install')) as Map;
    return (r['install_command'] as String? ?? '').trim();
  }

  Future<WgStatus> wireGuardStatus() async =>
      WgStatus.fromJson(await get('/api/wireguard/status') as Map<String, dynamic>);

  Future<Map<String, dynamic>> migrateWireGuard(String vpsId, {String publicIp = '', int wgPort = 0}) async =>
      (await post('/api/vps/$vpsId/wireguard/migrate', body: {
        if (publicIp.isNotEmpty) 'public_ip': publicIp,
        if (wgPort > 0) 'wg_port': wgPort,
      })) as Map<String, dynamic>;

  Future<Vps> switchBackTailscale(String vpsId) async =>
      Vps.fromJson(await post('/api/vps/$vpsId/wireguard/switch-tailscale') as Map<String, dynamic>);

  /// How the agent itself reaches the panel: `transport`, and `pending`
  /// while a switch to WireGuard is still on trial.
  Future<Map<String, dynamic>> transportStatus(String vpsId) async =>
      (await get('/api/vps/$vpsId/agent/transport/status')) as Map<String, dynamic>;

  Future<String> installCommand() async {
    final r = (await get('/api/install-command')) as Map;
    final backend = (r['backend_url'] as String? ?? '').trim();
    if (backend.isEmpty) {
      throw ApiException(tailscaleNotOnPc, 503);
    }
    // Always build from config.dart — never trust stale backend.exe install_command text.
    return vpsInstallCommand(backend);
  }

  Future<List<Vps>> listVps() async =>
      ((await get('/api/vps')) as List? ?? []).map((e) => Vps.fromJson(e)).toList();

  Future<void> deleteVps(String id) => delete('/api/vps/$id');

  Future<Vps> updateVps(String id, Map<String, dynamic> fields) async =>
      Vps.fromJson(await _req('PATCH', '/api/vps/$id', body: fields));

  Future<VpsSnapshot> snapshot(String id) async =>
      VpsSnapshot.fromJson(await get('/api/vps/$id'));

  Future<Map<String, dynamic>> overview() async =>
      (await get('/api/overview')) as Map<String, dynamic>;

  Future<List<Alert>> alerts() async =>
      ((await get('/api/alerts')) as List? ?? []).map((e) => Alert.fromJson(e)).toList();

  Future<void> resolveAlert(String id) => post('/api/alerts/$id/resolve');

  Future<WebhooksConfig> getWebhooks() async =>
      WebhooksConfig.fromJson(await get('/api/webhooks'));

  Future<void> setWebhooks(List<WebhookTarget> targets) =>
      put('/api/webhooks', body: {'targets': targets.map((t) => t.toJson()).toList()});

  /// Pins the primary/backup sender to a server; '' puts a seat back on
  /// automatic.
  Future<void> setWebhookSenders(String primaryId, String secondaryId) =>
      put('/api/webhooks/senders',
          body: {'primary_id': primaryId, 'secondary_id': secondaryId});

  /// How long the panel may be unreachable before the watchers tell the
  /// webhooks; 0 never.
  Future<void> setPanelQuiet(int minutes) => put('/api/webhooks/panel-quiet', body: {'minutes': minutes});

  Future<String> testWebhooks() async =>
      ((await post('/api/webhooks/test')) as Map)['via'] as String? ?? '';

  Future<List<VpsLink>> links() async =>
      ((await get('/api/links')) as List? ?? []).map((e) => VpsLink.fromJson(e)).toList();

  Future<VpsLink> createLink(String from, String to) async =>
      VpsLink.fromJson(await post('/api/links', body: {'from_vps_id': from, 'to_vps_id': to}));

  Future<void> deleteLink(String id) => delete('/api/links/$id');

  String _a(String vpsId, String rest) => '/api/vps/$vpsId/agent/$rest';

  Future<ShellCommandStatus> startShellCommand(String vpsId, String id, String command) async =>
      ShellCommandStatus.fromJson(await _req('POST', _a(vpsId, 'system/command/$id'),
          body: {'command': command}, timeout: const Duration(seconds: 12)) as Map<String, dynamic>);

  Future<ShellCommandStatus> shellCommandStatus(String vpsId, String id) async =>
      ShellCommandStatus.fromJson(await _req('GET', _a(vpsId, 'system/command/$id'),
          timeout: const Duration(seconds: 12)) as Map<String, dynamic>);

  Future<List<ProcessInfo>> processes(String vpsId) async =>
      ((await get(_a(vpsId, 'system/processes'))) as List? ?? [])
          .map((e) => ProcessInfo.fromJson(e))
          .toList();

  Future<List<PortInfo>> ports(String vpsId) async =>
      ((await get(_a(vpsId, 'system/ports'))) as List? ?? [])
          .map((e) => PortInfo.fromJson(e))
          .toList();

  Future<PortInfo> portDetail(String vpsId, int port) async =>
      PortInfo.fromJson(await get(_a(vpsId, 'system/ports/$port')));

  Future<void> dockerAction(String vpsId, String containerId, String action) =>
      post(_a(vpsId, 'docker/containers/$containerId/$action'));

  Future<String> dockerLogs(String vpsId, String containerId, {int tail = 200}) async =>
      ((await get(_a(vpsId, 'docker/containers/$containerId/logs?tail=$tail'))) as Map)['logs']
          as String? ??
      '';

  Future<ContainerStats> dockerStats(String vpsId, String containerId) async =>
      ContainerStats.fromJson(await get(_a(vpsId, 'docker/containers/$containerId/stats')));

  /// Runs a one-shot shell command inside a container (no TTY).
  /// The agent caps execution at 30s; the client budget covers that plus proxy overhead.
  Future<DockerExecResult> dockerExec(String vpsId, String containerId, String command) async =>
      DockerExecResult.fromJson(await _req('POST', _a(vpsId, 'docker/containers/$containerId/exec'),
          body: {'command': command},
          timeout: const Duration(seconds: 45)) as Map<String, dynamic>);

  /// Compose lifecycle: restart | up (pull + up -d) | down | pull.
  /// Image pulls can take minutes, hence the long timeout.
  Future<String> composeAction(String vpsId, String project, String action) async =>
      ((await _req('POST', _a(vpsId, 'docker/compose/$project/$action'),
              timeout: const Duration(minutes: 6))) as Map)['output'] as String? ?? '';

  Future<PrunePreview> prunePreview(String vpsId) async =>
      PrunePreview.fromJson(await get(_a(vpsId, 'docker/prune/preview')));

  Future<PruneResult> dockerPrune(String vpsId,
          {bool images = false, bool volumes = false, bool builder = false}) async =>
      PruneResult.fromJson(
          await _req('POST', _a(vpsId, 'docker/prune'),
              body: {'images': images, 'volumes': volumes, 'builder': builder},
              timeout: const Duration(minutes: 3)) as Map<String, dynamic>);

  /// Signals a process: 'term' (SIGTERM) or 'kill' (SIGKILL).
  Future<void> killProcess(String vpsId, int pid, String signal) =>
      post(_a(vpsId, 'system/processes/$pid/kill'), body: {'signal': signal});

  Future<List<SystemLogFile>> systemLogFiles(String vpsId) async =>
      ((await get(_a(vpsId, 'system/logs'))) as List? ?? [])
          .map((e) => SystemLogFile.fromJson(e as Map<String, dynamic>))
          .toList();

  Future<String> systemLogs(String vpsId, String id, {int tail = 400, String grep = ''}) async =>
      ((await get(_a(vpsId,
                  'system/logs/${Uri.encodeComponent(id)}?tail=$tail&grep=${Uri.encodeQueryComponent(grep)}')))
              as Map)['logs'] as String? ??
      '';

  Future<OSUpdates> osUpdates(String vpsId) async =>
      OSUpdates.fromJson(await get(_a(vpsId, 'system/updates')));

  Future<void> osUpdateApply(String vpsId) => post(_a(vpsId, 'system/updates/apply'));

  Future<OSUpdateJob> osUpdateStatus(String vpsId) async =>
      OSUpdateJob.fromJson(await get(_a(vpsId, 'system/updates/status')));

  Future<CronState> cronState(String vpsId) async =>
      CronState.fromJson(await get(_a(vpsId, 'system/cron')));

  Future<CronEntry> cronCreate(String vpsId, CronEntrySpec spec) async =>
      CronEntry.fromJson(await post(_a(vpsId, 'system/cron'), body: spec.toJson()));

  Future<void> cronUpdate(String vpsId, String id, CronEntrySpec spec) =>
      put(_a(vpsId, 'system/cron/${Uri.encodeComponent(id)}'), body: spec.toJson());

  Future<void> cronDelete(String vpsId, String id) =>
      delete(_a(vpsId, 'system/cron/${Uri.encodeComponent(id)}'));

  Future<FirewallStatus> firewallStatus(String vpsId) async =>
      FirewallStatus.fromJson(await get(_a(vpsId, 'firewall/status')));

  Future<FirewallDryRun> firewallDryRun(
      String vpsId, String action, FirewallRuleSpec? spec, String id) async {
    final body = <String, dynamic>{'action': action};
    if (spec != null) body['spec'] = spec.toJson();
    if (id.isNotEmpty) body['id'] = id;
    return FirewallDryRun.fromJson(await post(_a(vpsId, 'firewall/dry-run'), body: body));
  }

  Future<FirewallMutation> firewallAllow(String vpsId, FirewallRuleSpec spec) async =>
      FirewallMutation.fromJson(await post(_a(vpsId, 'firewall/allow'), body: spec.toJson()));

  Future<FirewallMutation> firewallDeny(String vpsId, FirewallRuleSpec spec) async =>
      FirewallMutation.fromJson(await post(_a(vpsId, 'firewall/deny'), body: spec.toJson()));

  Future<FirewallMutation> firewallDelete(String vpsId, String id, {bool force = false}) async =>
      FirewallMutation.fromJson(
          await post(_a(vpsId, 'firewall/delete'), body: {'id': id, 'force': force}));

  Future<RebootResult> reboot(String vpsId, {bool restore = false}) async =>
      RebootResult.fromJson(await post(_a(vpsId, 'system/reboot'), body: {'restore': restore}));

  Future<void> poweroff(String vpsId) => post(_a(vpsId, 'system/poweroff'));

  Future<RestoreResult> restoreStatus(String vpsId) async =>
      RestoreResult.fromJson(await get(_a(vpsId, 'system/restore')));

  Future<void> systemdAction(String vpsId, String unit, String action) =>
      post(_a(vpsId, 'services/systemd/$unit/$action'));

  Future<String> systemdLogs(String vpsId, String unit, {int lines = 200}) async =>
      ((await get(_a(vpsId, 'services/systemd/$unit/logs?lines=$lines'))) as Map)['logs']
          as String? ??
      '';

  /// Renders and verifies a unit without writing anything, so the form can
  /// show the file and systemd's opinion of it before it exists.
  Future<SystemdUnitPreview> systemdPreview(String vpsId, SystemdUnitSpec spec) async =>
      SystemdUnitPreview.fromJson(
          await post(_a(vpsId, 'services/systemd/preview'), body: spec.toJson())
              as Map<String, dynamic>);

  Future<SystemdUnitPreview> systemdCreate(String vpsId, SystemdUnitSpec spec) async =>
      SystemdUnitPreview.fromJson(
          await post(_a(vpsId, 'services/systemd'), body: spec.toJson())
              as Map<String, dynamic>);

  /// Stops, disables and removes a unit. Only units under /etc/systemd/system
  /// — the agent refuses anything shipped by the distribution.
  Future<void> systemdDelete(String vpsId, String unit) =>
      delete(_a(vpsId, 'services/systemd/$unit'));

  Future<List<ScreenSession>> screenSessions(String vpsId) async =>
      ((await get(_a(vpsId, 'services/screen'))) as List? ?? [])
          .map((e) => ScreenSession.fromJson(e as Map<String, dynamic>))
          .toList();

  Future<void> screenStart(String vpsId, {required String name, required String dir, required String command}) =>
      post(_a(vpsId, 'services/screen'), body: {'name': name, 'dir': dir, 'command': command});

  Future<void> screenStop(String vpsId, String name) =>
      post(_a(vpsId, 'services/screen/$name/stop'));

  /// Removes the session itself, unlike [screenStop] which only interrupts
  /// what is running inside it.
  Future<void> screenKill(String vpsId, String name) =>
      delete(_a(vpsId, 'services/screen/$name'));

  Future<String> screenLogs(String vpsId, String name) async =>
      ((await get(_a(vpsId, 'services/screen/$name/logs'))) as Map)['logs'] as String? ?? '';

  /// Recorded metric history for one server. [hours] looks back from now;
  /// [from]/[to] pin an explicit window for scrolling to a particular night.
  Future<MetricHistory> vpsHistory(
    String vpsId, {
    int hours = 24,
    DateTime? from,
    DateTime? to,
  }) async {
    final q = <String>[];
    if (from != null) {
      q.add('from=${Uri.encodeQueryComponent(from.toUtc().toIso8601String())}');
      if (to != null) {
        q.add('to=${Uri.encodeQueryComponent(to.toUtc().toIso8601String())}');
      }
    } else {
      q.add('hours=$hours');
    }
    return MetricHistory.fromJson(
        await get('/api/vps/$vpsId/history?${q.join('&')}') as Map<String, dynamic>);
  }

  Future<List<NohupJob>> nohupJobs(String vpsId) async =>
      ((await get(_a(vpsId, 'services/nohup'))) as List? ?? [])
          .map((e) => NohupJob.fromJson(e as Map<String, dynamic>))
          .toList();

  Future<NohupJob> nohupStart(String vpsId,
          {required String name, required String dir, required String command}) async =>
      NohupJob.fromJson(await post(_a(vpsId, 'services/nohup'),
          body: {'name': name, 'dir': dir, 'command': command}) as Map<String, dynamic>);

  Future<void> nohupStop(String vpsId, String name) =>
      delete(_a(vpsId, 'services/nohup/$name'));

  Future<String> nohupLogs(String vpsId, String name) async =>
      ((await get(_a(vpsId, 'services/nohup/$name/logs'))) as Map)['logs'] as String? ?? '';

  Future<FsListing> listDir(String vpsId, String path) async =>
      FsListing.fromJson(await get(_a(vpsId, 'fs/list?path=${Uri.encodeQueryComponent(path)}')));

  // --- file explorer. Chunks are up to 1 MiB, so they get a longer budget
  // than the default; the backend allows a minute per call.
  static const _fsTimeout = Duration(seconds: 70);

  Future<TempLogin> createTempLogin(String vpsId, {required int minutes, required bool sudo}) async =>
      TempLogin.fromJson(await post(_a(vpsId, 'ssh/temp-logins'), body: {'minutes': minutes, 'sudo': sudo})
          as Map<String, dynamic>);

  Future<TerminalUsers> terminalUsers(String vpsId) async =>
      TerminalUsers.fromJson(await get(_a(vpsId, 'terminal/users')) as Map<String, dynamic>);

  Future<List<SshHost>> sshHosts() async => ((await get('/api/ssh/hosts')) as List? ?? [])
      .map((e) => SshHost.fromJson(e as Map<String, dynamic>))
      .toList();

  /// Saves a new host ([id] null) or edits one. On an edit an empty secret
  /// keeps the saved one.
  Future<SshHost> saveSshHost(String? id, Map<String, Object?> body) async => SshHost.fromJson(
      (id == null ? await post('/api/ssh/hosts', body: body) : await put('/api/ssh/hosts/$id', body: body))
          as Map<String, dynamic>);

  Future<void> deleteSshHost(String id) async => delete('/api/ssh/hosts/$id');

  Future<List<TempLogin>> tempLogins(String vpsId) async =>
      ((await get(_a(vpsId, 'ssh/temp-logins'))) as List? ?? [])
          .map((e) => TempLogin.fromJson(e as Map<String, dynamic>))
          .toList();

  Future<void> deleteTempLogin(String vpsId, String user) async =>
      delete(_a(vpsId, 'ssh/temp-logins/${Uri.encodeComponent(user)}'));

  Future<FsListing> fsDir(String vpsId, String path, {bool hidden = false}) async =>
      FsListing.fromJson(await get(
          _a(vpsId, 'fs/dir?path=${Uri.encodeQueryComponent(path)}${hidden ? '&hidden=1' : ''}')));

  Future<FsSearchResult> fsSearch(String vpsId, String path, String query, {bool hidden = false}) async {
    final params = Uri(queryParameters: {'path': path, 'q': query, if (hidden) 'hidden': '1'}).query;
    return FsSearchResult.fromJson(await get(_a(vpsId, 'fs/search?$params')));
  }

  Future<FsChunk> fsRead(String vpsId, String path, {int offset = 0, int limit = 1 << 20}) async =>
      FsChunk.fromJson(await _req('GET',
          _a(vpsId, 'fs/read?path=${Uri.encodeQueryComponent(path)}&offset=$offset&limit=$limit'),
          timeout: _fsTimeout) as Map<String, dynamic>);

  /// Saves a text file. An empty [version] creates it and fails if it exists.
  Future<FsEntry> fsWrite(String vpsId, String path, String content, {String version = ''}) async =>
      FsEntry.fromJson(await _req('PUT', _a(vpsId, 'fs/write'),
          body: {'path': path, 'content': content, 'version': version},
          timeout: _fsTimeout) as Map<String, dynamic>);

  /// Sends one upload chunk; returns the bytes received so far and, after the
  /// final chunk, the new entry.
  Future<(int, FsEntry?)> fsUpload(String vpsId, String path, int offset, String base64Data,
      {bool finalChunk = false, bool overwrite = false}) async {
    final r = await _req('POST', _a(vpsId, 'fs/upload'),
        body: {
          'path': path,
          'offset': offset,
          'data': base64Data,
          'final': finalChunk,
          'overwrite': overwrite,
        },
        timeout: _fsTimeout) as Map<String, dynamic>;
    final e = r['entry'];
    return ((r['received'] as num?)?.toInt() ?? 0, e == null ? null : FsEntry.fromJson(e as Map<String, dynamic>));
  }

  Future<FsEntry> fsMkdir(String vpsId, String path) async =>
      FsEntry.fromJson(await post(_a(vpsId, 'fs/mkdir'), body: {'path': path}));

  Future<FsEntry> fsRename(String vpsId, String from, String to, {bool overwrite = false}) async =>
      FsEntry.fromJson(
          await post(_a(vpsId, 'fs/rename'), body: {'from': from, 'to': to, 'overwrite': overwrite}));

  Future<void> fsDelete(String vpsId, String path, {bool recursive = false}) => _req(
      'POST', _a(vpsId, 'fs/delete'),
      body: {'path': path, 'recursive': recursive}, timeout: const Duration(minutes: 3));

  Future<ProxyState> proxyState(String vpsId) async =>
      ProxyState.fromJson(await get(_a(vpsId, 'proxy')));

  Future<ProxySite> proxyAddSite(String vpsId, Map<String, dynamic> req) async =>
      ProxySite.fromJson(await post(_a(vpsId, 'proxy/sites'), body: req));

  Future<ProxySite> proxyUpdateSite(String vpsId, String siteId, Map<String, dynamic> req) async =>
      ProxySite.fromJson(await put(_a(vpsId, 'proxy/sites/$siteId'), body: req));

  /// Writes a site block verbatim. The id goes in the body: sites read out of
  /// the Caddyfile are identified as `caddyfile:<domain>`, which does not
  /// belong in a URL path.
  Future<ProxySite> proxyUpdateSiteRaw(String vpsId, String siteId, String raw) async =>
      ProxySite.fromJson(await put(_a(vpsId, 'proxy/raw'), body: {'id': siteId, 'raw': raw}));

  Future<void> proxyDeleteSite(String vpsId, String siteId) =>
      delete(_a(vpsId, 'proxy/sites/$siteId'));

  Future<void> proxyReload(String vpsId) => post(_a(vpsId, 'proxy/reload'));

  Future<Map<String, dynamic>> proxyValidate(String vpsId) async =>
      (await post(_a(vpsId, 'proxy/validate'))) as Map<String, dynamic>;

  /// [tag] pins a specific GitHub release (Settings version picker);
  /// null = the panel's default rolling release.
  Future<String> agentUpdate(String vpsId, {String? tag}) async =>
      ((await post(_a(vpsId, 'update'), body: tag == null ? const {} : {'tag': tag})) as Map)['result']
          as String? ??
      '';

  Future<String> agentRollback(String vpsId) async =>
      ((await post(_a(vpsId, 'rollback'))) as Map)['result'] as String? ?? '';

  Future<void> setPowerMode(String mode) =>
      post('/api/ui/power-mode', body: {'mode': mode});
}
