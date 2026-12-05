import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:unitrack/providers/update_provider.dart';
import 'package:unitrack/services/update_checker.dart';

String _releaseJson({String tag = 'v1.7.0'}) => jsonEncode({
  'tag_name': tag,
  'html_url': 'https://github.com/nuvishh/UniTrack/releases/tag/$tag',
  'body': 'Bug fixes and improvements.',
  'assets': [
    {
      'name': 'UniTrack.$tag.apk',
      'browser_download_url':
          'https://github.com/nuvishh/UniTrack/releases/download/$tag/UniTrack.$tag.apk',
    },
  ],
});

UpdateChecker _checkerWith(MockClient client) => UpdateChecker(
  httpClient: client,
  packageInfo: () async => PackageInfo(
    appName: 'UniTrack',
    packageName: 'com.nuvish.unitrack',
    version: '1.6.0',
    buildNumber: '20',
    buildSignature: '',
  ),
);

void main() {
  testWidgets('auto-check returns the update and records the time', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    var called = false;
    final container = ProviderContainer(
      overrides: [
        updateSupportedProvider.overrideWithValue(true),
        updateCheckerProvider.overrideWithValue(
          _checkerWith(
            MockClient((_) async {
              called = true;
              return http.Response(_releaseJson(), 200);
            }),
          ),
        ),
      ],
    );
    addTearDown(container.dispose);

    final result = await container.read(updateCheckProvider.future);
    expect(called, isTrue);
    expect(result, isNotNull);
    expect(result!.latestVersion, '1.7.0');

    final prefs = await SharedPreferences.getInstance();
    final lastCheck = prefs.getInt(UpdateChecker.lastCheckPrefsKey);
    expect(lastCheck, isNotNull);
    expect(
      DateTime.now().millisecondsSinceEpoch - lastCheck!,
      lessThan(const Duration(minutes: 1).inMilliseconds),
    );
  });

  testWidgets('recent check is skipped without hitting the network', (
    tester,
  ) async {
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    SharedPreferences.setMockInitialValues({
      UpdateChecker.lastCheckPrefsKey: nowMs,
    });
    var called = false;
    final container = ProviderContainer(
      overrides: [
        updateSupportedProvider.overrideWithValue(true),
        updateCheckerProvider.overrideWithValue(
          _checkerWith(
            MockClient((_) async {
              called = true;
              return http.Response(_releaseJson(), 200);
            }),
          ),
        ),
      ],
    );
    addTearDown(container.dispose);

    final result = await container.read(updateCheckProvider.future);
    expect(result, isNull);
    expect(called, isFalse);
  });

  testWidgets('up-to-date release stays silent', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final container = ProviderContainer(
      overrides: [
        updateSupportedProvider.overrideWithValue(true),
        updateCheckerProvider.overrideWithValue(
          _checkerWith(
            MockClient(
              (_) async =>
                  http.Response(_releaseJson(tag: 'v1.6.0'), 200),
            ),
          ),
        ),
      ],
    );
    addTearDown(container.dispose);

    final result = await container.read(updateCheckProvider.future);
    expect(result, isNull);
  });

  testWidgets('unsupported platform stays silent', (tester) async {
    SharedPreferences.setMockInitialValues({});
    var called = false;
    final container = ProviderContainer(
      overrides: [
        updateSupportedProvider.overrideWithValue(false),
        updateCheckerProvider.overrideWithValue(
          _checkerWith(
            MockClient((_) async {
              called = true;
              return http.Response(_releaseJson(), 200);
            }),
          ),
        ),
      ],
    );
    addTearDown(container.dispose);

    final result = await container.read(updateCheckProvider.future);
    expect(result, isNull);
    expect(called, isFalse);
  });
}
