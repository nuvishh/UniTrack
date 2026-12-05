import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';

/// In-app update check against the public GitHub releases feed.
///
/// UniTrack is distributed as a sideloaded APK from GitHub releases,
/// not through the Play Store, so the Play `in_app_update` package
/// cannot work here. Instead the app asks the GitHub API for the
/// latest release, compares its tag with the installed version, and —
/// on Android only — downloads the release APK and fires the system
/// install prompt (see [ota_update] via `update_dialog.dart`).
///
/// The checker itself does no platform gating, so it stays unit
/// testable on the host: the UI gates on [isSupported].
class UpdateChecker {
  UpdateChecker({
    http.Client? httpClient,
    Future<PackageInfo> Function()? packageInfo,
  }) : _httpClient = httpClient ?? http.Client(),
       _packageInfo = packageInfo ?? PackageInfo.fromPlatform;

  static const releasesApiUrl =
      'https://api.github.com/repos/nuvishh/UniTrack/releases/latest';

  static const releasesPageUrl =
      'https://github.com/nuvishh/UniTrack/releases';

  /// The release APK follows the `<App>.<tag>.apk` naming rule.
  static const _apkAssetPrefix = 'UniTrack.';

  /// GitHub APKs can only be installed on Android. On iOS (and the
  /// other platforms) the update UI is hidden entirely.
  static bool get isSupported => Platform.isAndroid;

  /// The auto-check (see `update_provider.dart`) runs at most once
  /// per day. The last-check timestamp lives in shared_preferences
  /// under this key — no new storage dependency.
  static const lastCheckPrefsKey = 'update_last_check_ms';

  static const autoCheckInterval = Duration(days: 1);

  /// Pure throttle rule, so it is unit-testable without prefs:
  /// check when there is no previous check, or the last one is at
  /// least [autoCheckInterval] old.
  static bool shouldAutoCheck(int? lastCheckMs, int nowMs) {
    if (lastCheckMs == null) return true;
    return nowMs - lastCheckMs >= autoCheckInterval.inMilliseconds;
  }

  final http.Client _httpClient;
  final Future<PackageInfo> Function() _packageInfo;

  /// Installed version string, e.g. "1.6.0" — used for the Settings
  /// subtitle and the About card.
  Future<String> installedVersion() async => (await _packageInfo()).version;

  /// Fetches the latest GitHub release and compares it with the
  /// installed version. Never throws — every failure is reported as
  /// an [UpdateCheckFailed] result.
  Future<UpdateCheckResult> check() async {
    final currentVersion = (await _packageInfo()).version;
    http.Response response;
    try {
      response = await _httpClient
          .get(
            Uri.parse(releasesApiUrl),
            headers: {
              'Accept': 'application/vnd.github+json',
              'User-Agent': 'UniTrack',
            },
          )
          .timeout(const Duration(seconds: 20));
    } on TimeoutException {
      return const UpdateCheckFailed(UpdateCheckError.network);
    } on IOException {
      return const UpdateCheckFailed(UpdateCheckError.network);
    } on http.ClientException {
      return const UpdateCheckFailed(UpdateCheckError.network);
    }
    if (response.statusCode == 403 &&
        response.headers['x-ratelimit-remaining'] == '0') {
      return const UpdateCheckFailed(UpdateCheckError.rateLimited);
    }
    if (response.statusCode != 200) {
      return const UpdateCheckFailed(UpdateCheckError.api);
    }
    Map<String, dynamic> decoded;
    try {
      decoded = jsonDecode(response.body) as Map<String, dynamic>;
    } on FormatException {
      return const UpdateCheckFailed(UpdateCheckError.api);
    }
    return parseRelease(decoded, currentVersion);
  }

  /// Parses a decoded `/releases/latest` response against
  /// [currentVersion]. Public for tests.
  static UpdateCheckResult parseRelease(
    Map<String, dynamic> decoded,
    String currentVersion,
  ) {
    final tag = decoded['tag_name']?.toString() ?? '';
    final latestVersion = stripVersionPrefix(tag);
    if (latestVersion.isEmpty) {
      return const UpdateCheckFailed(UpdateCheckError.api);
    }
    final assets = decoded['assets'];
    final apkUrl = _pickApkAsset(assets);
    if (apkUrl == null) {
      return const UpdateCheckFailed(UpdateCheckError.noApkAsset);
    }
    if (!isNewerVersion(latestVersion, currentVersion)) {
      return UpdateUpToDate(currentVersion);
    }
    return UpdateAvailable(
      latestVersion: latestVersion,
      currentVersion: currentVersion,
      apkUrl: apkUrl,
      releaseUrl: decoded['html_url']?.toString() ?? releasesPageUrl,
      releaseNotes: decoded['body']?.toString() ?? '',
    );
  }

  /// Picks the APK download URL from a release `assets` list: the
  /// app's own asset (`UniTrack.<tag>.apk` per the naming rule)
  /// first, otherwise any `.apk` asset. Returns null when there is
  /// no APK asset at all.
  static String? _pickApkAsset(Object? assets) {
    if (assets is! List) return null;
    String? fallback;
    for (final asset in assets) {
      if (asset is! Map<String, dynamic>) continue;
      final name = asset['name']?.toString() ?? '';
      if (!name.toLowerCase().endsWith('.apk')) continue;
      final url = asset['browser_download_url']?.toString();
      if (url == null || url.isEmpty) continue;
      if (name.startsWith(_apkAssetPrefix)) return url;
      fallback ??= url;
    }
    return fallback;
  }

  /// Strips a leading "v" (e.g. "v1.7.0" → "1.7.0"). Public for tests.
  static String stripVersionPrefix(String version) {
    final trimmed = version.trim();
    if (trimmed.startsWith('v') || trimmed.startsWith('V')) {
      return trimmed.substring(1);
    }
    return trimmed;
  }

  /// True when [latest] is a newer semantic version than [current].
  /// Compares the numeric dotted core only: the build number
  /// ("+20") is ignored, and a pre-release ("-beta.1") counts as
  /// older than the same core without one. Missing segments count
  /// as zero, so "1.7" equals "1.7.0".
  static bool isNewerVersion(String latest, String current) {
    return _compareVersions(latest, current) > 0;
  }

  /// -1 / 0 / 1 ordering for semantic version cores.
  static int _compareVersions(String a, String b) {
    final aCore = _coreParts(a);
    final bCore = _coreParts(b);
    final length = aCore.length > bCore.length ? aCore.length : bCore.length;
    for (var i = 0; i < length; i++) {
      final aPart = i < aCore.length ? aCore[i] : 0;
      final bPart = i < bCore.length ? bCore[i] : 0;
      if (aPart != bPart) return aPart.compareTo(bPart);
    }
    // Cores equal: a pre-release is older than the plain release.
    final aPre = _isPreRelease(a);
    final bPre = _isPreRelease(b);
    if (aPre == bPre) return 0;
    return aPre ? -1 : 1;
  }

  /// Numeric segments of the version core, after stripping the
  /// "v" prefix, build metadata ("+…") and pre-release ("-…").
  static List<int> _coreParts(String version) {
    var core = stripVersionPrefix(version);
    final plus = core.indexOf('+');
    if (plus >= 0) core = core.substring(0, plus);
    final dash = core.indexOf('-');
    if (dash >= 0) core = core.substring(0, dash);
    return core
        .split('.')
        .map((part) => int.tryParse(part.trim()) ?? 0)
        .toList();
  }

  static bool _isPreRelease(String version) {
    var core = stripVersionPrefix(version);
    final plus = core.indexOf('+');
    if (plus >= 0) core = core.substring(0, plus);
    return core.contains('-');
  }
}

/// The outcome of one update check.
sealed class UpdateCheckResult {
  const UpdateCheckResult();
}

/// Installed version is the latest — nothing to do.
class UpdateUpToDate extends UpdateCheckResult {
  const UpdateUpToDate(this.currentVersion);

  final String currentVersion;
}

/// A newer GitHub release exists, with its APK download URL.
class UpdateAvailable extends UpdateCheckResult {
  const UpdateAvailable({
    required this.latestVersion,
    required this.currentVersion,
    required this.apkUrl,
    required this.releaseUrl,
    required this.releaseNotes,
  });

  /// Latest version without the "v" prefix, e.g. "1.7.0".
  final String latestVersion;

  /// Installed version, e.g. "1.6.0".
  final String currentVersion;

  /// Direct download URL of the release APK asset.
  final String apkUrl;

  /// GitHub release page (for "View release").
  final String releaseUrl;

  /// Release notes body from GitHub (may be empty).
  final String releaseNotes;
}

/// The check could not be completed.
class UpdateCheckFailed extends UpdateCheckResult {
  const UpdateCheckFailed(this.error);

  final UpdateCheckError error;
}

/// Why an update check failed.
enum UpdateCheckError {
  /// No network / request timed out.
  network,

  /// GitHub answered with an unexpected status or body.
  api,

  /// The latest release has no APK asset.
  noApkAsset,

  /// Unauthenticated GitHub API rate limit hit (60/hr).
  rateLimited,
}
