import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:unitrack/services/update_checker.dart';
import 'package:unitrack/theme/app_theme.dart';
import 'package:unitrack/widgets/update_card.dart';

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

UpdateChecker _checkerFor(
  int status,
  String body, {
  String installedVersion = '1.6.0',
}) => UpdateChecker(
  httpClient: MockClient((_) async => http.Response(body, status)),
  packageInfo: () async => PackageInfo(
    appName: 'UniTrack',
    packageName: 'com.nuvish.unitrack',
    version: installedVersion,
    buildNumber: '20',
    buildSignature: '',
  ),
);

Future<void> _pumpCard(
  WidgetTester tester, {
  UpdateChecker? checker,
  bool supportedOverride = true,
}) async {
  SharedPreferences.setMockInitialValues({});
  await tester.pumpWidget(
    MaterialApp(
      theme: AppTheme.light,
      home: Scaffold(
        body: UpdateCard(
          checker: checker,
          supportedOverride: supportedOverride,
        ),
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 100));
}

void main() {
  testWidgets('update available → dialog with version and actions', (
    tester,
  ) async {
    await _pumpCard(
      tester,
      checker: _checkerFor(200, _releaseJson()),
    );
    expect(find.text('Check for updates'), findsOneWidget);

    await tester.tap(find.text('Check now'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('Update available'), findsOneWidget);
    expect(
      find.text('UniTrack 1.7.0 is available — you have 1.6.0.'),
      findsOneWidget,
    );
    expect(find.text("What's new"), findsOneWidget);
    expect(find.text('Download & install'), findsOneWidget);
    expect(find.text('Later'), findsOneWidget);

    // "Later" dismisses without starting a download.
    await tester.tap(find.text('Later'));
    await tester.pumpAndSettle();
    expect(find.text('Update available'), findsNothing);
  });

  testWidgets('up to date → inline status message', (tester) async {
    await _pumpCard(
      tester,
      checker: _checkerFor(200, _releaseJson(tag: 'v1.6.0')),
    );
    await tester.tap(find.text('Check now'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('You are up to date'), findsOneWidget);
    expect(find.text('Update available'), findsNothing);
  });

  testWidgets('API failure → inline error message', (tester) async {
    await _pumpCard(tester, checker: _checkerFor(404, 'Not Found'));
    await tester.tap(find.text('Check now'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('Could not check for updates'), findsOneWidget);
  });

  testWidgets('rate limit → rate-limit message', (tester) async {
    final checker = UpdateChecker(
      httpClient: MockClient(
        (_) async => http.Response(
          'API rate limit exceeded',
          403,
          headers: {'x-ratelimit-remaining': '0'},
        ),
      ),
      packageInfo: () async => PackageInfo(
        appName: 'UniTrack',
        packageName: 'com.nuvish.unitrack',
        version: '1.6.0',
        buildNumber: '20',
        buildSignature: '',
      ),
    );
    await _pumpCard(tester, checker: checker);
    await tester.tap(find.text('Check now'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(
      find.text(
        'GitHub is limiting update checks right now — try again later.',
      ),
      findsOneWidget,
    );
  });

  testWidgets('unsupported platform → renders nothing', (tester) async {
    await _pumpCard(tester, supportedOverride: false);
    expect(find.text('Check for updates'), findsNothing);
  });
}
