/// A provider trip report: a summary plus a status timeline.
///
/// Some providers (APM KingsTrack's `trip/report`) return trips,
/// running/idle/stop time and a timeline of status changes, but no
/// coordinates — so there is no route to draw. This model carries
/// exactly what such an API returns; nothing is invented.
class ProviderTripReport {
  const ProviderTripReport({this.summary, this.timeline = const []});

  final TripReportSummary? summary;
  final List<TripTimelineEntry> timeline;

  bool get isEmpty => summary == null && timeline.isEmpty;

  /// Parses the APM KingsTrack `trip/report` response:
  /// `overallsummary[]` + `summaryReport[].timeline[]`.
  factory ProviderTripReport.fromApmJson(dynamic decoded) {
    if (decoded is! Map<String, dynamic>) {
      return const ProviderTripReport();
    }
    TripReportSummary? summary;
    final overall = decoded['overallsummary'];
    if (overall is List && overall.isNotEmpty) {
      final first = overall.first;
      if (first is Map<String, dynamic>) {
        summary = TripReportSummary(
          plateNo: first['plateNo']?.toString() ?? '',
          distanceKm: (first['summaryOdometer'] as num?)?.toDouble(),
          trips: (first['noofTrips'] as num?)?.toInt(),
          running: parseApmDuration(first['runningTime']),
          stopped: parseApmDuration(first['stopTime']),
          idle: parseApmDuration(first['idleTime']),
          beginLocation: _cleanLocation(first['beginLocation']),
          endLocation: _cleanLocation(first['endLocation']),
        );
      }
    }
    final timeline = <TripTimelineEntry>[];
    final report = decoded['summaryReport'];
    if (report is List) {
      for (final day in report) {
        if (day is! Map<String, dynamic>) continue;
        final entries = day['timeline'];
        if (entries is! List) continue;
        for (final entry in entries) {
          if (entry is! Map<String, dynamic>) continue;
          timeline.add(
            TripTimelineEntry(
              time: DateTime.tryParse(
                (entry['time'] ?? entry['date'] ?? '').toString(),
              ),
              trip: (entry['trip'] as num?)?.toInt(),
              status: entry['status']?.toString() ?? '',
              header: entry['header']?.toString(),
              description: entry['description']?.toString() ?? '',
              duration: parseApmDuration(entry['descriptiontime']),
              address: _cleanLocation(entry['address']),
              distanceKm: (entry['kms'] as num?)?.toDouble(),
            ),
          );
        }
      }
    }
    timeline.sort((a, b) {
      if (a.time == null || b.time == null) return 0;
      return a.time!.compareTo(b.time!);
    });
    return ProviderTripReport(summary: summary, timeline: timeline);
  }

  static String? _cleanLocation(dynamic value) {
    final text = value?.toString().trim() ?? '';
    if (text.isEmpty || text == '---' || text.toLowerCase() == 'null') {
      return null;
    }
    return text;
  }
}

class TripReportSummary {
  const TripReportSummary({
    required this.plateNo,
    this.distanceKm,
    this.trips,
    this.running,
    this.stopped,
    this.idle,
    this.beginLocation,
    this.endLocation,
  });

  final String plateNo;
  final double? distanceKm;
  final int? trips;
  final Duration? running;
  final Duration? stopped;
  final Duration? idle;
  final String? beginLocation;
  final String? endLocation;
}

class TripTimelineEntry {
  const TripTimelineEntry({
    this.time,
    this.trip,
    required this.status,
    this.header,
    required this.description,
    this.duration,
    this.address,
    this.distanceKm,
  });

  final DateTime? time;
  final int? trip;

  /// 'Idle' | 'Running' | 'Stop' (provider wording).
  final String status;

  /// 'Start' | 'Stop' at trip boundaries, else null.
  final String? header;
  final String description;
  final Duration? duration;
  final String? address;
  final double? distanceKm;
}

/// APM durations arrive as `days:hours:minutes:seconds`
/// (e.g. `01:23:59:59`, `0:00:00:50`). Returns null when unparsable.
Duration? parseApmDuration(dynamic value) {
  final text = value?.toString().trim() ?? '';
  if (text.isEmpty) return null;
  final parts = text.split(':').map(int.tryParse).toList();
  if (parts.any((p) => p == null)) return null;
  final nums = parts.cast<int>();
  if (nums.length == 4) {
    return Duration(
      days: nums[0],
      hours: nums[1],
      minutes: nums[2],
      seconds: nums[3],
    );
  }
  if (nums.length == 3) {
    return Duration(hours: nums[0], minutes: nums[1], seconds: nums[2]);
  }
  return null;
}
