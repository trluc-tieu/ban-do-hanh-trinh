import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:uuid/uuid.dart';
import '../models/group_ride.dart';
import 'location_service.dart';

/// Builds real-road convoy routes using OSRM over HTTPS 443 (with offline straight-line fallback)
/// and downsamples geometry so E2EE payloads remain fast and lightweight.
class GroupRouteService {
  GroupRouteService._();

  static const int maxSharedPoints = 120;

  static Future<GroupPlannedRoute> buildRoute({
    required List<GroupPlannedStop> stops,
    required String createdBy,
    String? customTitle,
  }) async {
    assert(stops.length >= 2, 'Cần ít nhất 2 điểm để tạo lộ trình');

    final defaultTitle = '${stops.first.name} → ${stops.last.name}';
    final title = (customTitle != null && customTitle.trim().isNotEmpty)
        ? customTitle.trim()
        : defaultTitle;

    // Try OSRM public driving router over HTTPS 443
    try {
      final coordStr = stops.map((s) => '${s.longitude},${s.latitude}').join(';');
      final uri = Uri.parse(
        'https://router.project-osrm.org/route/v1/driving/$coordStr?overview=simplified&geometries=geojson',
      );
      final resp = await http
          .get(uri, headers: {'User-Agent': 'BanDoHanhTrinhApp/1.3 (Android)'})
          .timeout(const Duration(seconds: 8));

      if (resp.statusCode == 200) {
        final data = jsonDecode(utf8.decode(resp.bodyBytes));
        final routes = data is Map ? data['routes'] : null;
        if (routes is List && routes.isNotEmpty) {
          final route = routes.first as Map<String, dynamic>;
          final coords = route['geometry']?['coordinates'] as List?;
          final dist = (route['distance'] as num?)?.toDouble() ?? 0.0;
          final dur = (route['duration'] as num?)?.toInt() ?? 0;

          if (coords != null && coords.length >= 2) {
            final rawPts = <List<double>>[];
            for (final c in coords) {
              if (c is List && c.length >= 2) {
                rawPts.add([
                  (c[1] as num).toDouble(),
                  (c[0] as num).toDouble(),
                ]);
              }
            }
            return GroupPlannedRoute(
              id: const Uuid().v4(),
              title: title,
              stops: stops,
              polylinePoints: downsamplePoints(rawPts, maxPoints: maxSharedPoints),
              distanceMeters: dist,
              durationSeconds: dur,
              createdBy: createdBy,
              updatedAt: DateTime.now(),
            );
          }
        }
      }
    } catch (_) {}

    // Offline / fallback: direct segments between stops with estimated motorbike speed (~40 km/h)
    double fallbackDist = 0.0;
    for (int i = 1; i < stops.length; i++) {
      fallbackDist += LocationService.calculateDistance(
        stops[i - 1].latitude,
        stops[i - 1].longitude,
        stops[i].latitude,
        stops[i].longitude,
      );
    }
    final estSeconds = (fallbackDist / 11.1).round(); // ~40 km/h average

    return GroupPlannedRoute(
      id: const Uuid().v4(),
      title: title,
      stops: stops,
      polylinePoints: stops.map((s) => [s.latitude, s.longitude]).toList(),
      distanceMeters: fallbackDist,
      durationSeconds: estSeconds,
      createdBy: createdBy,
      updatedAt: DateTime.now(),
    );
  }

  /// Uniformly downsamples a list of `[lat, lng]` points while preserving start and end.
  static List<List<double>> downsamplePoints(
    List<List<double>> points, {
    int maxPoints = maxSharedPoints,
  }) {
    if (points.length <= maxPoints || maxPoints < 2) return points;
    final result = <List<double>>[points.first];
    final step = (points.length - 1) / (maxPoints - 1);
    for (int i = 1; i < maxPoints - 1; i++) {
      final idx = (i * step).round().clamp(1, points.length - 2);
      result.add(points[idx]);
    }
    result.add(points.last);
    return result;
  }
}
