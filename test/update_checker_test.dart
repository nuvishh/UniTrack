import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:unitrack/services/update_checker.dart';

PackageInfo _fakePackageInfo(String version) => PackageInfo(
  appName: 'UniTrack',
  packageName: 'com.nuvish.unitrack',
  version: version,
  buildNumber: '20',
  buildSignature: '',
);

String _releaseJson({
  String tag = 'v1.7.0',
  List<Map<String, String>>? assets,
  String body = 'Bug fixes and improvements.',
}) => jsonEncode({
  'tag_name': tag,
  'name': 'UniTrack $tag',
  'html_url': 'https://github.com/nuvishh/UniTrack/releases/tag/$tag',
  'body': body,
  'assets':
      assets ??
      [
        {
          'name': 'UniTrack.$tag.apk',
          'browser_download_url':
              'https://github.com/nuvishh/UniTrack/releases/download/$tag/UniTrack.$tag.apk',
        },
      ],
});

UpdateChecker _checkerWith(
  MockClient client, {
  String installedVersion = '1.6.0',
}) => UpdateChecker(
  httpClient: client,
  packageInfo: () async => _fakePackageInfo(installedVersion),
);

void main() {
  group('isNewerVersion', () {
    test('newer minor and major versions', () {
      expect(UpdateChecker.isNewerVersion('1.7.0', '1.6.0'), isTrue);
      expect(UpdateChecker.isNewerVersion('2.0.0', '1.9.9'), isTrue);
      expect(UpdateChecker.isNewerVersion('1.6.1', '1.6.0'), isTrue);
    });

    test('equal versions are not newer', () {
      expect(UpdateChecker.isNewerVersion('1.6.0', '1.6.0'), isFalse);
      expect(UpdateChecker.isNewerVersion('1.7', '1.7.0'), isFalse);
      expect(UpdateChecker.isNewerVersion('1.7.0', '1.7'), isFalse);
    });

    test('older versions are not newer', () {
      expect(UpdateChecker.isNewerVersion('1.5.2', '1.6.0'), isFalse);
      expect(UpdateChecker.isNewerVersion('1.6.0', '1.7.0'), isFalse);
    });

    test('leading v prefix is ignored', () {
      expect(UpdateChecker.isNewerVersion('v1.7.0', '1.6.0'), isTrue);
      expect(UpdateChecker.isNewerVersion('1.7.0', 'v1.6.0'), isTrue);
      expect(UpdateChecker.isNewerVersion('v1.6.0', '1.6.0'), isFalse);
    });

    test('build number alone is not an update', () {
      expect(UpdateChecker.isNewerVersion('1.6.0+21', '1.6.0+20'), isFalse);
      expect(UpdateChecker.isNewerVersion('1.6.0', '1.6.0+20'), isFalse);
    });

    test('pre-release counts as older than the same release', () {
      expect(UpdateChecker.isNewerVersion('1.7.0-beta.1', '1.7.0'), isFalse);
      expect(UpdateChecker.isNewerVersion('1.7.0', '1.7.0-beta.1'), isTrue);
    });

    test('stripVersionPrefix', () {
      expect(UpdateChecker.stripVersionPrefix('v1.7.0'), '1.7.0');
      expect(UpdateChecker.stripVersionPrefix('V2.0.0'), '2.0.0');
      expect(UpdateChecker.stripVersionPrefix('1.7.0'), '1.7.0');
    });
  });

  group('parseRelease', () {
    test('newer release with the exact APK asset', () {
      final result = UpdateChecker.parseRelease(
        jsonDecode(_releaseJson()) as Map<String, dynamic>,
        '1.6.0',
      );
      expect(result, isA<UpdateAvailable>());
      final available = result as UpdateAvailable;
      expect(available.latestVersion, '1.7.0');
      expect(available.currentVersion, '1.6.0');
      expect(
        available.apkUrl,
        'https://github.com/nuvishh/UniTrack/releases/download/v1.7.0/UniTrack.v1.7.0.apk',
      );
      expect(
        available.releaseUrl,
        'https://github.com/nuvishh/UniTrack/releases/tag/v1.7.0',
      );
      expect(available.releaseNotes, 'Bug fixes and improvements.');
    });

    test('same version is up to date', () {
      final result = UpdateChecker.parseRelease(
        jsonDecode(_releaseJson(tag: 'v1.6.0')) as Map<String, dynamic>,
        '1.6.0',
      );
      expect(result, isA<UpdateUpToDate>());
    });

    test('picks any .apk asset when the exact name is absent', () {
      final result = UpdateChecker.parseRelease(
        jsonDecode(
              _releaseJson(
                assets: [
                  {
                    'name': 'app-release.apk',
                    'browser_download_url': 'https://example.com/app.apk',
                  },
                ],
              ),
            )
            as Map<String, dynamic>,
        '1.6.0',
      );
      expect((result as UpdateAvailable).apkUrl, 'https://example.com/app.apk');
    });

    test('prefers the exact UniTrack.<tag>.apk asset', () {
      final result = UpdateChecker.parseRelease(
        jsonDecode(
              _releaseJson(
                assets: [
                  {
                    'name': 'other.apk',
                    'browser_download_url': 'https://example.com/other.apk',
                  },
                  {
                    'name': 'UniTrack.v1.7.0.apk',
                    'browser_download_url': 'https://example.com/unitrack.apk',
                  },
                ],
              ),
            )
            as Map<String, dynamic>,
        '1.6.0',
      );
      expect(
        (result as UpdateAvailable).apkUrl,
        'https://example.com/unitrack.apk',
      );
    });

    test('no APK asset is an error', () {
      final result = UpdateChecker.parseRelease(
        jsonDecode(_releaseJson(assets: [])) as Map<String, dynamic>,
        '1.6.0',
      );
      expect(result, isA<UpdateCheckFailed>());
      expect(
        (result as UpdateCheckFailed).error,
        UpdateCheckError.noApkAsset,
      );
    });

    test('missing tag is an API error', () {
      final result = UpdateChecker.parseRelease(
        {'assets': []},
        '1.6.0',
      );
      expect(
        (result as UpdateCheckFailed).error,
        UpdateCheckError.api,
      );
    });
  });

  group('check() with a mock client', () {
    test('newer release → UpdateAvailable', () async {
      final checker = _checkerWith(
        MockClient((_) async => http.Response(_releaseJson(), 200)),
      );
      final result = await checker.check();
      expect(result, isA<UpdateAvailable>());
    });

    test('same release → UpdateUpToDate', () async {
      final checker = _checkerWith(
        MockClient(
          (_) async => http.Response(_releaseJson(tag: 'v1.6.0'), 200),
        ),
      );
      final result = await checker.check();
      expect(result, isA<UpdateUpToDate>());
    });

    test('HTTP 404 → api error', () async {
      final checker = _checkerWith(
        MockClient((_) async => http.Response('Not Found', 404)),
      );
      final result = await checker.check();
      expect(
        (result as UpdateCheckFailed).error,
        UpdateCheckError.api,
      );
    });

    test('HTTP 403 with exhausted rate limit → rateLimited', () async {
      final checker = _checkerWith(
        MockClient(
          (_) async => http.Response(
            'API rate limit exceeded',
            403,
            headers: {'x-ratelimit-remaining': '0'},
          ),
        ),
      );
      final result = await checker.check();
      expect(
        (result as UpdateCheckFailed).error,
        UpdateCheckError.rateLimited,
      );
    });

    test('HTTP 403 without rate-limit header → api error', () async {
      final checker = _checkerWith(
        MockClient((_) async => http.Response('Forbidden', 403)),
      );
      final result = await checker.check();
      expect(
        (result as UpdateCheckFailed).error,
        UpdateCheckError.api,
      );
    });

    test('network throw → network error', () async {
      final checker = _checkerWith(
        MockClient((_) async => throw http.ClientException('no route')),
      );
      final result = await checker.check();
      expect(
        (result as UpdateCheckFailed).error,
        UpdateCheckError.network,
      );
    });

    test('invalid JSON → api error', () async {
      final checker = _checkerWith(
        MockClient((_) async => http.Response('not json', 200)),
      );
      final result = await checker.check();
      expect(
        (result as UpdateCheckFailed).error,
        UpdateCheckError.api,
      );
    });

    test('request goes to the GitHub releases API', () async {
      Uri? seen;
      final checker = _checkerWith(
        MockClient((request) async {
          seen = request.url;
          return http.Response(_releaseJson(), 200);
        }),
      );
      await checker.check();
      expect(
        seen.toString(),
        'https://api.github.com/repos/nuvishh/UniTrack/releases/latest',
      );
    });
  });

  group('shouldAutoCheck throttle', () {
    final day = const Duration(days: 1).inMilliseconds;

    test('never checked → check', () {
      expect(UpdateChecker.shouldAutoCheck(null, 1000), isTrue);
    });

    test('checked just now → skip', () {
      expect(UpdateChecker.shouldAutoCheck(1000, 1000 + 60 * 1000), isFalse);
    });

    test('checked over a day ago → check', () {
      expect(UpdateChecker.shouldAutoCheck(1000, 1000 + day + 1), isTrue);
    });

    test('checked exactly a day ago → check', () {
      expect(UpdateChecker.shouldAutoCheck(1000, 1000 + day), isTrue);
    });
  });
}
