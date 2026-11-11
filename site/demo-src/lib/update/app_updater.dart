import 'dart:convert';
import 'package:beacle/io_stub.dart';

import 'package:http/http.dart' as http;

import '../user_config.dart';

const appVersion = '2.2.6';

/// The commit this build was made from, stamped in by the release workflow
/// (--dart-define=BEACLE_COMMIT). Fixes are republished under the same
/// version number, so the number alone cannot tell this build from a newer
/// one. Empty in local builds, which never look for a rebuild.
const appCommit = String.fromEnvironment('BEACLE_COMMIT');

String _short(String sha) => sha.length > 7 ? sha.substring(0, 7) : sha;

/// appVersion, with the commit when there is one: "2.0.0 (1f1952d)".
String get appLabel => appCommit.isEmpty ? appVersion : '$appVersion (${_short(appCommit)})';
// Same repo as config.dart's agent release — kept here too so the updater
// does not need a cross-file import just to read a constant.
const githubRepo = 'c-airr/beacle';

class UpdateInfo {
  final String version;
  final String assetUrl;
  final String notes;

  /// The commit the release was built from (its target_commitish).
  final String commit;

  /// Same version as this app, built from a newer commit.
  final bool rebuild;
  UpdateInfo(this.version, this.assetUrl, this.notes, {this.commit = '', this.rebuild = false});

  /// "2.0.1", or "2.0.0 (4c235d8)" for a rebuild of the version you have.
  String get label => rebuild ? '$version (${_short(commit)})' : version;
}

/// Desktop app self-update via GitHub Releases.
/// Strategy: download the release archive next to the executable, extract to
/// `versions/<ver>`, write a swap script that runs on next start. The current
/// version is kept in `versions/previous` for rollback. User settings are
/// stored in APPDATA and are never touched by updates.
///
/// Windows only, and honestly so. The swap is a .bat driving robocopy through
/// cmd, and a macOS app is a signed bundle that cannot be replaced by copying
/// files over it anyway. [selfUpdateSupported] gates the buttons rather than
/// letting them fail at the point of no return, with the current install
/// already half-replaced.
class AppUpdater {
  /// Whether this platform can replace its own installation.
  static bool get selfUpdateSupported => Platform.isWindows;

  static String get _installDir => File(Platform.resolvedExecutable).parent.path;
  static Directory get _versionsDir => Directory('$_installDir\\versions');

  /// A build that is still being tried out: a GitHub pre-release, or
  /// "test", "beta", "rc" or "alpha" in its tag or title. The release
  /// workflow marks such tags as pre-release; the title check covers one
  /// published or renamed by hand. Never offered as an update.
  static bool isTestRelease(Map<String, dynamic> r) {
    if (r['prerelease'] == true) return true;
    final text = '${r['tag_name'] ?? ''} ${r['name'] ?? ''}'.toLowerCase();
    return RegExp(r'(^|[^a-z])(test|beta|rc|alpha)').hasMatch(text);
  }

  /// Every release, newest first, drafts and test builds dropped. One call
  /// answers both "is there something newer" and "what is below me", so the
  /// Check and Rollback buttons can never disagree about what is on GitHub.
  static Future<List<UpdateInfo>> releases() async {
    final resp = await http
        .get(Uri.parse('https://api.github.com/repos/$githubRepo/releases'),
            headers: {'Accept': 'application/vnd.github+json'})
        .timeout(const Duration(seconds: 15));
    if (resp.statusCode != 200) return [];
    // Anything not Windows or macOS is treated as Linux, which is what the
    // desktop builds cover.
    final plat = Platform.isWindows
        ? 'windows'
        : Platform.isMacOS
            ? 'macos'
            : 'linux';
    final out = <UpdateInfo>[];
    for (final r in (jsonDecode(resp.body) as List).cast<Map<String, dynamic>>()) {
      if (r['draft'] == true || isTestRelease(r)) continue;
      final tag = (r['tag_name'] as String? ?? '').replaceFirst('v', '');
      if (tag.isEmpty) continue;
      for (final a in ((r['assets'] as List?) ?? []).cast<Map<String, dynamic>>()) {
        if ((a['name'] as String? ?? '').toLowerCase().contains(plat)) {
          out.add(UpdateInfo(tag, a['browser_download_url'] as String, r['body'] as String? ?? '',
              commit: r['target_commitish'] as String? ?? ''));
          break;
        }
      }
    }
    return out;
  }

  /// Detection only, nothing is fetched. null keeps the Update button grey.
  static Future<UpdateInfo?> availableUpdate() async => pickUpdate(await releases(), appVersion, appCommit);

  /// A newer version, or else the same version rebuilt from another commit:
  /// a fix republished as 2.0.0 is still a fix you do not have. A build
  /// that does not know its commit only ever looks for newer versions.
  static UpdateInfo? pickUpdate(List<UpdateInfo> releases, String version, String commit) {
    for (final r in releases) {
      if (isNewer(r.version, version)) return r;
    }
    for (final r in releases) {
      if (compareVersions(r.version, version) == 0 &&
          commit.isNotEmpty &&
          r.commit.length >= 7 &&
          !r.commit.startsWith(commit) &&
          !commit.startsWith(r.commit)) {
        return UpdateInfo(r.version, r.assetUrl, r.notes, commit: r.commit, rebuild: true);
      }
    }
    return null;
  }

  // --- rollback notification suppression -------------------------------
  //
  // After a deliberate rollback/downgrade the latest GitHub release is still
  // "newer" than what is running, so the update banner would nag forever.
  // The version the user walked away from is persisted in settings.json
  // (%AppData%\Beacle) and the banner stays hidden until GitHub publishes
  // something newer still.
  static const _suppressKey = 'suppress_app_update_version';

  static String? get suppressedVersion => UserSettings.load().raw[_suppressKey] as String?;

  static void suppressNotificationsFor(String version) {
    final s = UserSettings.load();
    s.raw[_suppressKey] = version;
    s.save();
  }

  static void clearSuppression() {
    final s = UserSettings.load();
    if (s.raw.remove(_suppressKey) != null) s.save();
  }

  /// Batch lines that stop every Beacle process before files are swapped.
  /// Closing the window leaves the backend running (it outlives the window
  /// on purpose) and SSH/Files windows are processes of their own; any of
  /// them holds its .exe open, robocopy cannot replace it, and by default it
  /// retries every 30 seconds a million times — the update just hung. No /T:
  /// this script's own cmd can be a child of a beacle.exe still exiting.
  static const _stopAll = '''
taskkill /F /IM beacle.exe >nul 2>&1
taskkill /F /IM beacle-backend.exe >nul 2>&1
timeout /t 1 /nobreak >nul''';

  /// Downloads the update and stages it; applied on next launch.
  static Future<String> downloadAndStage(UpdateInfo info) async {
    _versionsDir.createSync(recursive: true);
    final archive = File('${_versionsDir.path}\\beacle-${info.version}.zip');
    final resp = await http.get(Uri.parse(info.assetUrl));
    if (resp.statusCode != 200) {
      throw Exception('download failed: HTTP ${resp.statusCode}');
    }
    await archive.writeAsBytes(resp.bodyBytes);

    final stageDir = Directory('${_versionsDir.path}\\${info.version}');
    if (stageDir.existsSync()) stageDir.deleteSync(recursive: true);
    stageDir.createSync(recursive: true);
    final res = await Process.run('tar', ['-xf', archive.path, '-C', stageDir.path]);
    if (res.exitCode != 0) throw Exception('extract failed: ${res.stderr}');

    // swap script: backs up current install to versions/previous, copies the
    // staged version in. Settings live in APPDATA so they survive untouched.
    final script = File('$_installDir\\apply-update.bat');
    script.writeAsStringSync('''
@echo off
timeout /t 2 /nobreak >nul
$_stopAll
robocopy "$_installDir" "${_versionsDir.path}\\previous" /MIR /XD versions /XF apply-update.bat /R:5 /W:1 >nul
robocopy "${stageDir.path}" "$_installDir" /E /XD versions /R:5 /W:1 >nul
start "" "$_installDir\\beacle.exe"
''');
    return 'Update ${info.version} staged. Restart Beacle and run apply-update.bat, or click "Apply and restart".';
  }

  static Future<void> applyAndRestart() async {
    final script = File('$_installDir\\apply-update.bat');
    if (!script.existsSync()) throw Exception('no staged update');
    await Process.start('cmd', ['/c', script.path], mode: ProcessStartMode.detached);
    exit(0);
  }

  /// True if an in-place update ever ran, leaving a previous build behind to
  /// go back to. This is the gate for the Rollback button — it only appears
  /// when there is actually something on disk to roll back to.
  static bool get hasPrevious => Directory('${_versionsDir.path}\\previous').existsSync();

  static Future<void> rollbackAndRestart() async {
    final prev = Directory('${_versionsDir.path}\\previous');
    if (!prev.existsSync()) throw Exception('no previous version to roll back to');
    // Rolling back to an older build must not resurrect the "new version"
    // banner for the release we are deliberately leaving.
    suppressNotificationsFor(appVersion);
    final script = File('$_installDir\\rollback.bat');
    script.writeAsStringSync('''
@echo off
timeout /t 2 /nobreak >nul
$_stopAll
robocopy "${prev.path}" "$_installDir" /E /XD versions /R:5 /W:1 >nul
start "" "$_installDir\\beacle.exe"
''');
    await Process.start('cmd', ['/c', script.path], mode: ProcessStartMode.detached);
    exit(0);
  }

  /// Tolerates "v1.2.3", "1.2" and build suffixes; anything unparsable counts
  /// as 0 so a malformed tag can never look newer than a real one.
  static bool isNewer(String a, String b) => compareVersions(a, b) > 0;

  /// Semver compare: negative = a older, 0 = equal, positive = a newer.
  ///
  /// Pre-release suffixes are ranked below the release they lead up to, as
  /// semver requires: 1.0.0-rc.1 < 1.0.0. This used to split on `-` as if it
  /// were a dot and parse "rc1" as 0, which made 1.0.0-rc.1 and 1.0.0 compare
  /// equal — so nobody running a release candidate would ever be offered the
  /// final build. Build metadata after `+` is ignored, also per semver.
  static int compareVersions(String a, String b) {
    (List<int>, String) split(String v) {
      var s = v.trim();
      if (s.startsWith('v') || s.startsWith('V')) s = s.substring(1);
      s = s.split('+').first; // build metadata never affects precedence
      final dash = s.indexOf('-');
      final core = dash < 0 ? s : s.substring(0, dash);
      final pre = dash < 0 ? '' : s.substring(dash + 1);
      return (core.split('.').map((p) => int.tryParse(p) ?? 0).toList(), pre);
    }

    final (x, xPre) = split(a);
    final (y, yPre) = split(b);

    for (var i = 0; i < (x.length > y.length ? x.length : y.length); i++) {
      final xi = i < x.length ? x[i] : 0;
      final yi = i < y.length ? y[i] : 0;
      if (xi != yi) return xi - yi;
    }

    // Same numbers: a version carrying a pre-release tag is the older one.
    if (xPre.isEmpty && yPre.isEmpty) return 0;
    if (xPre.isEmpty) return 1;
    if (yPre.isEmpty) return -1;
    return _comparePre(xPre, yPre);
  }

  /// Compares dot-separated pre-release identifiers. Numeric ones compare as
  /// numbers so rc.10 lands above rc.9 rather than between rc.1 and rc.2.
  static int _comparePre(String a, String b) {
    final x = a.split('.'), y = b.split('.');
    for (var i = 0; i < (x.length > y.length ? x.length : y.length); i++) {
      if (i >= x.length) return -1; // fewer identifiers = lower precedence
      if (i >= y.length) return 1;
      final xi = int.tryParse(x[i]), yi = int.tryParse(y[i]);
      if (xi != null && yi != null) {
        if (xi != yi) return xi - yi;
      } else {
        final c = x[i].compareTo(y[i]); // numeric ranks below alphanumeric
        if (c != 0) return xi != null ? -1 : (yi != null ? 1 : c);
      }
    }
    return 0;
  }
}
