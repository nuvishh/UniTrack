import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:unitrack/models/provider_credentials.dart';
import 'package:unitrack/models/provider_registry.dart';
import 'package:unitrack/models/trip_report.dart';
import 'package:unitrack/services/providers/gps_provider_client.dart';
import 'package:unitrack/services/providers/remote_provider_client.dart';

// All values below are FAKE examples shaped like the APM KingsTrack
// trip/report response — never real ids, plates or locations.
void main() {
  group('ProviderTripReport.fromApmJson', () {
    test('parses summary and timeline, cleans placeholder addresses', () {
      final report = ProviderTripReport.fromApmJson({
        'overallsummary': [
          {
            'plateNo': 'KL00XX0000',
            'summaryOdometer': 42,
            'noofTrips': 3,
            'runningTime': '0:01:30:00',
            'stopTime': '0:20:00:00',
            'idleTime': '0:00:10:30',
            'beginLocation': 'Depot, Example Town',
            'endLocation': 'School, Example Town',
          },
        ],
        'summaryReport': [
          {
            'date': '2026-12-22',
            'timeline': [
              {
                'time': '2026-12-22 07:19:29',
                'trip': 1,
                'status': 'Idle',
                'header': 'Start',
                'description': 'Idle for',
                'descriptiontime': '0:00:01:03',
                'address': 'Depot, Example Town',
                'kms': null,
              },
              {
                'time': '2026-12-22 07:20:32',
                'trip': 1,
                'status': 'Running',
                'header': null,
                'description': 'Running for',
                'descriptiontime': '0:00:25:00',
                'address': '---',
                'kms': 12.5,
              },
            ],
          },
        ],
      });
      expect(report.isEmpty, isFalse);
      expect(report.summary!.distanceKm, 42);
      expect(report.summary!.trips, 3);
      expect(report.summary!.running, const Duration(minutes: 90));
      expect(report.summary!.idle, const Duration(minutes: 10, seconds: 30));
      expect(report.timeline, hasLength(2));
      expect(report.timeline.first.header, 'Start');
      expect(report.timeline.last.address, isNull);
      expect(report.timeline.last.distanceKm, 12.5);
    });

    test('empty/garbage responses are empty, not crashes', () {
      expect(ProviderTripReport.fromApmJson(null).isEmpty, isTrue);
      expect(ProviderTripReport.fromApmJson([]).isEmpty, isTrue);
      expect(
        ProviderTripReport.fromApmJson({'overallsummary': []}).isEmpty,
        isTrue,
      );
    });

    test('parseApmDuration handles d:hh:mm:ss and rejects junk', () {
      expect(
        parseApmDuration('01:23:59:59'),
        const Duration(days: 1, hours: 23, minutes: 59, seconds: 59),
      );
      expect(parseApmDuration('0:00:00:50'), const Duration(seconds: 50));
      expect(parseApmDuration(''), isNull);
      expect(parseApmDuration(null), isNull);
      expect(parseApmDuration('soon'), isNull);
    });
  });

  group('RemoteProviderClient trip report (APM shape)', () {
    late RegistryEntry entry;

    setUp(() {
      entry = parseProviderRegistry('''
{
  "version": 4,
  "providers": [
    {"key": "apmkingstrack", "displayName": "APM KingsTrack",
     "baseUrl": "https://dealer.apmkingstrack.com/dealer/api",
     "auth": {"style": "query", "param": "company_id", "secretFormat": "key"},
     "authKind": "apiKey",
     "deviceIdLabel": "Vehicle Registration", "secretLabel": "Company / User ID",
     "supportsHistory": false, "verified": true,
     "genericCompatible": true, "timeoutSeconds": 20,
     "fleet": {"method": "GET", "path": "/live/json",
               "query": {"company_id": "{secret}", "user_id": "{secret}"}},
     "history": {"method": "GET", "path": "/trip/report",
               "query": {"user_id": "{secret}", "plate_no": "{plateNo}",
                         "fromDate": "{fromDate}", "toDate": "{toDate}"}},
     "historyKind": "apmTripReport",
     "fields": {"id": "plate_no", "displayName": "plate_no",
                "latitude": "latitude", "longitude": "longitude"}}
  ]
}
''').entryFor('apmkingstrack')!;
    });

    test('supportsTripReport, exact plate + yyyy-MM-dd dates sent', () async {
      Uri? seenUri;
      final client = MockClient((request) async {
        seenUri = request.url;
        return http.Response(
          jsonEncode({
            'overallsummary': [
              {
                'plateNo': 'KL-00-XX-0000',
                'summaryOdometer': 10,
                'noofTrips': 1,
              },
            ],
            'summaryReport': [],
          }),
          200,
        );
      });
      final remote = RemoteProviderClient(entry);
      expect(remote.supportsTripReport, isTrue);
      expect(remote.supportsHistory, isFalse);
      final report = await remote.fetchTripReport(
        const ProviderCredentials(deviceId: 'KL-00-XX-0000', secret: 'fake-id'),
        from: DateTime(2026, 12, 22),
        to: DateTime(2026, 12, 22, 15),
        httpClient: client,
      );
      expect(seenUri!.path, '/dealer/api/trip/report');
      expect(seenUri!.path, isNot(contains('//')));
      expect(seenUri!.queryParameters['plate_no'], 'KL-00-XX-0000');
      expect(seenUri!.queryParameters['fromDate'], '2026-12-22');
      expect(seenUri!.queryParameters['toDate'], '2026-12-22');
      expect(report.summary!.trips, 1);
    });

    test('fleet path has no double slash', () async {
      Uri? seenUri;
      final client = MockClient((request) async {
        seenUri = request.url;
        return http.Response('[]', 200);
      });
      await RemoteProviderClient(entry).fetchLiveVehicles(
        const ProviderCredentials(deviceId: '', secret: 'fake-id'),
        httpClient: client,
      );
      expect(seenUri!.path, '/dealer/api/live/json');
    });

    test('provider error object becomes a ProviderException', () async {
      final client = MockClient(
        (request) async => http.Response(
          jsonEncode({
            'error': 'Vehicle not found for this user_id and plate_no',
          }),
          200,
        ),
      );
      expect(
        () => RemoteProviderClient(entry).fetchTripReport(
          const ProviderCredentials(deviceId: 'KL00XX0000', secret: 'fake-id'),
          from: DateTime(2026, 12, 22),
          to: DateTime(2026, 12, 22),
          httpClient: client,
        ),
        throwsA(isA<ProviderException>()),
      );
    });
  });
}
