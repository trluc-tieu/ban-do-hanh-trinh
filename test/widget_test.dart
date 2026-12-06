import 'dart:math';
import 'package:exif/exif.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ban_do_hanh_trinh/models/group_ride.dart';
import 'package:ban_do_hanh_trinh/models/monthly_stats.dart';
import 'package:ban_do_hanh_trinh/models/pinned_place.dart';
import 'package:ban_do_hanh_trinh/models/province_stats.dart';
import 'package:ban_do_hanh_trinh/models/stay_point.dart';
import 'package:ban_do_hanh_trinh/models/track_point.dart';
import 'package:ban_do_hanh_trinh/models/trip.dart';
import 'package:ban_do_hanh_trinh/models/vehicle_type.dart';
import 'package:ban_do_hanh_trinh/models/waypoint.dart';
import 'package:ban_do_hanh_trinh/providers/tracking_provider.dart';
import 'package:ban_do_hanh_trinh/services/auto_trip_detector.dart';
import 'package:ban_do_hanh_trinh/services/companion_quotes.dart';
import 'package:ban_do_hanh_trinh/services/compass_service.dart';
import 'package:ban_do_hanh_trinh/services/exploration_calculator.dart';
import 'package:ban_do_hanh_trinh/services/goong_service.dart';
import 'package:ban_do_hanh_trinh/services/group_crypto_service.dart';
import 'package:ban_do_hanh_trinh/services/group_https_relay_service.dart';
import 'package:ban_do_hanh_trinh/services/group_route_service.dart';
import 'package:ban_do_hanh_trinh/services/location_service.dart';
import 'package:ban_do_hanh_trinh/services/nearby_places_service.dart';
import 'package:ban_do_hanh_trinh/services/offline_map_service.dart';
import 'package:ban_do_hanh_trinh/services/openmap_service.dart';
import 'package:ban_do_hanh_trinh/services/photo_discovery_service.dart';
import 'package:ban_do_hanh_trinh/services/place_search_service.dart';
import 'package:ban_do_hanh_trinh/services/recap_card_service.dart';

void main() {
  group('Trip & TrackPoint Models Test', () {
    test('TrackPoint converts speed to km/h correctly', () {
      final point = TrackPoint(
        tripId: 'trip-1',
        latitude: 21.0285,
        longitude: 105.8542,
        speed: 10.0, // 10 m/s = 36 km/h
        timestamp: DateTime(2026, 11, 10, 8, 0),
      );

      expect(point.speedKmh, closeTo(36.0, 0.01));
    });

    test('Trip formatted duration displays hh:mm:ss properly', () {
      final trip = Trip(
        id: 'trip-test',
        title: 'Chuyến đi thử nghiệm',
        startTime: DateTime(2026, 11, 10, 8, 0),
        totalDistance: 12500.0, // 12.5 km
        durationSeconds: 3725, // 1h 2m 5s
        avgSpeed: 5.0, // 18 km/h
      );

      expect(trip.distanceKm, 12.5);
      expect(trip.formattedDuration, '01:02:05');
      expect(trip.avgSpeedKmh, closeTo(18.0, 0.01));
    });

    test('Trip serialization and deserialization works seamlessly', () {
      final now = DateTime(2026, 11, 10, 9, 30);
      final trip = Trip(
        id: 'uuid-123',
        title: 'Hành trình Hồ Tây',
        startTime: now,
        totalDistance: 15400.0,
        durationSeconds: 2400,
        maxSpeed: 12.0,
        avgSpeed: 6.4,
        pointCount: 150,
        startAddress: 'Hà Nội',
        endAddress: 'Hà Nội',
        isCompleted: true,
      );

      final map = trip.toMap();
      final fromMapTrip = Trip.fromMap(map);

      expect(fromMapTrip.id, trip.id);
      expect(fromMapTrip.title, trip.title);
      expect(fromMapTrip.distanceKm, trip.distanceKm);
      expect(fromMapTrip.isCompleted, true);
    });

    test('MonthlyStats calculates monthly totals and days accurately', () {
      final t1 = Trip(
        id: '1',
        title: 'Trip 1',
        startTime: DateTime(2026, 11, 2, 9, 0),
        totalDistance: 10000.0, // 10 km
        durationSeconds: 1800, // 30 min
        avgSpeed: 5.555, // ~20 km/h
      );

      final t2 = Trip(
        id: '2',
        title: 'Trip 2',
        startTime: DateTime(2026, 11, 5, 14, 0),
        totalDistance: 15000.0, // 15 km
        durationSeconds: 2700, // 45 min
        avgSpeed: 5.555,
      );

      final stats = MonthlyStats.calculate(2026, 11, [t1, t2], 3);

      expect(stats.tripCount, 2);
      expect(stats.totalDistanceKm, 25.0);
      expect(stats.totalDurationSeconds, 4500);
      expect(stats.waypointCount, 3);
      expect(stats.distanceByDay[2], 10.0);
      expect(stats.distanceByDay[5], 15.0);
      expect(stats.distanceByDay[1], 0.0);
    });

    test('Waypoint model works as expected', () {
      final wp = Waypoint(
        id: 'wp-1',
        tripId: 'trip-1',
        name: 'Chùa Trấn Quốc',
        note: 'Điểm dừng chân',
        latitude: 21.048,
        longitude: 105.836,
        timestamp: DateTime(2026, 11, 10, 10, 0),
      );

      final map = wp.toMap();
      final fromMapWp = Waypoint.fromMap(map);

      expect(fromMapWp.id, 'wp-1');
      expect(fromMapWp.name, 'Chùa Trấn Quốc');
      expect(fromMapWp.note, 'Điểm dừng chân');
    });

    test('StayPoint model calculates duration and serializes correctly', () {
      final arrival = DateTime(2026, 11, 10, 14, 0);
      final departure = DateTime(2026, 11, 10, 14, 25); // 25 minutes
      final stay = StayPoint(
        id: 'stay-1',
        tripId: 'trip-1',
        latitude: 21.0285,
        longitude: 105.8542,
        arrivalTime: arrival,
        departureTime: departure,
        address: 'Hồ Hoàn Kiếm, Hà Nội',
        status: 'pending',
      );

      expect(stay.durationMinutes, 25);
      expect(stay.status, 'pending');

      final map = stay.toMap();
      final fromMapStay = StayPoint.fromMap(map);
      expect(fromMapStay.id, 'stay-1');
      expect(fromMapStay.durationMinutes, 25);
      expect(fromMapStay.address, 'Hồ Hoàn Kiếm, Hà Nội');
    });

    test('VietnamProvinces matches 34 post-2025 provinces and former merged aliases correctly', () {
      expect(VietnamProvinces.totalProvinces, 34);
      expect(VietnamProvinces.allProvinces.length, 34);

      final hanoi = VietnamProvinces.matchProvince(21.0285, 105.8542, 'Hà Nội, Việt Nam');
      expect(hanoi, 'Hà Nội');

      final danang = VietnamProvinces.matchProvince(16.06, 108.24, 'Đà Nẵng');
      expect(danang, 'Đà Nẵng');
      // Hội An (Quảng Nam cũ -> Đà Nẵng)
      expect(VietnamProvinces.matchProvince(15.880, 108.330, null), 'Đà Nẵng');

      final saigon = VietnamProvinces.matchProvince(10.77, 106.69, 'Quận 1, TP. Hồ Chí Minh');
      expect(saigon, 'TP. Hồ Chí Minh');

      // Merged provinces resolution (Nghị quyết 202/2025/QH15)
      // Bình Dương cũ & Bà Rịa - Vũng Tàu cũ -> TP. Hồ Chí Minh
      expect(VietnamProvinces.matchProvince(10.980, 106.652, null), 'TP. Hồ Chí Minh');
      expect(VietnamProvinces.matchProvince(10.346, 107.084, null), 'TP. Hồ Chí Minh');
      // Đồng Nai & Bình Phước cũ -> Đồng Nai
      expect(VietnamProvinces.matchProvince(10.957, 106.843, null), 'Đồng Nai');
      expect(VietnamProvinces.matchProvince(11.535, 106.883, null), 'Đồng Nai');
      // Lâm Đồng, Đắk Nông cũ & Bình Thuận cũ -> Lâm Đồng
      expect(VietnamProvinces.matchProvince(11.940, 108.458, null), 'Lâm Đồng');
      expect(VietnamProvinces.matchProvince(10.928, 108.100, null), 'Lâm Đồng');
      // Tây Ninh & Long An cũ -> Tây Ninh
      expect(VietnamProvinces.matchProvince(11.310, 106.100, null), 'Tây Ninh');
      expect(VietnamProvinces.matchProvince(10.535, 106.413, null), 'Tây Ninh');
      // Hà Giang cũ -> Tuyên Quang; Kiên Giang cũ -> An Giang
      expect(VietnamProvinces.matchProvince(22.820, 104.980, null), 'Tuyên Quang');
      expect(VietnamProvinces.matchProvince(10.220, 103.960, null), 'An Giang');

      // Text fallback & search by former province names
      expect(VietnamProvinces.matchProvinceFromText('Tân An, Long An'), 'Tây Ninh');
      expect(VietnamProvinces.matchProvinceFromText('TP. Huế, Thừa Thiên Huế'), 'TP. Huế');
      expect(VietnamProvinces.matchesSearch('Tây Ninh', 'long an'), true);
      expect(VietnamProvinces.matchesSearch('TP. Hồ Chí Minh', 'binh duong'), true);
    });

    test('ProvinceStats calculates tier names properly', () {
      final elite = ProvinceStats(provinceName: 'Hà Nội', distanceKm: 120.5, tripCount: 5, waypointCount: 12);
      expect(elite.tierName, 'Khám Phá Toàn Diện');

      final deep = ProvinceStats(provinceName: 'Đà Nẵng', distanceKm: 55.0, tripCount: 3, waypointCount: 5);
      expect(deep.tierName, 'Khám Phá Sâu');

      final visited = ProvinceStats(provinceName: 'Quảng Ninh', distanceKm: 25.0, tripCount: 1, waypointCount: 2);
      expect(visited.tierName, 'Đã Ghé Thăm');

      final starter = ProvinceStats(provinceName: 'Ninh Bình', distanceKm: 5.0, tripCount: 1, waypointCount: 1);
      expect(starter.tierName, 'Mới Đặt Chân');
    });
    test('Waypoint with photoPath serializes and identifies photos correctly', () {
      final photoWp = Waypoint(
        id: 'photo-1',
        tripId: 'photo-discovery',
        name: 'Check-in Cầu Rồng',
        note: 'Đà Nẵng, Việt Nam',
        latitude: 16.061,
        longitude: 108.227,
        timestamp: DateTime(2026, 11, 10, 16, 45),
        photoPath: '/storage/emulated/0/DCIM/Camera/IMG_20261110.jpg',
      );

      expect(photoWp.hasPhoto, true);
      expect(photoWp.photoPath, '/storage/emulated/0/DCIM/Camera/IMG_20261110.jpg');

      final map = photoWp.toMap();
      final deserialized = Waypoint.fromMap(map);
      expect(deserialized.hasPhoto, true);
      expect(deserialized.name, 'Check-in Cầu Rồng');
      expect(deserialized.photoPath, '/storage/emulated/0/DCIM/Camera/IMG_20261110.jpg');

      final textWp = Waypoint(
        id: 'text-1',
        tripId: 'trip-1',
        name: 'Quán nước',
        latitude: 16.0,
        longitude: 108.0,
        timestamp: DateTime.now(),
      );
      expect(textWp.hasPhoto, false);
      expect(textWp.photoPath, isNull);
    });

    test('PhotoDiscoveryService correctly parses EXIF IfdRatios to decimal degrees', () {
      // Hanoi coordinates: 21° 1' 42.5" N
      final latRatios = IfdRatios([
        Ratio(21, 1),
        Ratio(1, 1),
        Ratio(425, 10),
      ]);

      final lat = PhotoDiscoveryService.ratioListToDecimal(latRatios, 'N');
      expect(lat, isNotNull);
      expect(lat!, closeTo(21.028472, 0.0001));

      // Longitude: 105° 51' 15.84" E
      final lngRatios = IfdRatios([
        Ratio(105, 1),
        Ratio(51, 1),
        Ratio(1584, 100),
      ]);

      final lng = PhotoDiscoveryService.ratioListToDecimal(lngRatios, 'E');
      expect(lng, isNotNull);
      expect(lng!, closeTo(105.8544, 0.0001));

      // Test South / West coordinates
      final southLat = PhotoDiscoveryService.ratioListToDecimal(latRatios, 'S');
      expect(southLat!, closeTo(-21.028472, 0.0001));

      // Test parsing from printable string
      final fromPrintable = PhotoDiscoveryService.ratioListToDecimal(null, 'N', '[21, 1, 42.5]');
      expect(fromPrintable, isNotNull);
      expect(fromPrintable!, closeTo(21.028472, 0.0001));

      // Test EXIF date parsing
      final date = PhotoDiscoveryService.parseExifDate('2026:11:10 16:45:30');
      expect(date, DateTime(2026, 11, 10, 16, 45, 30));
    });

    test('OpenMapService supports openmap.vn and ndamaps.vn vector styles and apikey injection', () {
      final service = OpenMapService();
      service.setApiKey('my_openmap_key');
      service.setDomain('openmap.vn');
      service.setCustomTileUrl(null);

      expect(service.apiKey, 'my_openmap_key');
      expect(service.domain, 'openmap.vn');
      expect(service.getVectorStyleUrl(), 'https://maptiles.openmap.vn/styles/day-v1/style.json?apikey=my_openmap_key');
      expect(service.getVectorStyleUrl(styleId: 'night-v1'),
          'https://maptiles.openmap.vn/styles/night-v1/style.json?apikey=my_openmap_key');

      service.setDomain('ndamaps.vn');
      expect(service.domain, 'ndamaps.vn');
      expect(service.getVectorStyleUrl(styleId: 'satellite-v1'),
          'https://maptiles.ndamaps.vn/styles/satellite-v1/style.json?apikey=my_openmap_key');

      // Ensure {z}/{x}/{y} placeholders stay unescaped while apikey is appended
      expect(
        OpenMapService.ensureApiKeyInUrl('https://maptiles.ndamaps.vn/data/base/{z}/{x}/{y}.pbf?version=4', 'abc123'),
        'https://maptiles.ndamaps.vn/data/base/{z}/{x}/{y}.pbf?version=4&apikey=abc123',
      );
      expect(
        OpenMapService.ensureApiKeyInUrl('https://maptiles.openmap.vn/data/base/{z}/{x}/{y}.pbf?apikey=existing', 'abc123'),
        'https://maptiles.openmap.vn/data/base/{z}/{x}/{y}.pbf?apikey=existing',
      );
    });

    test('GoongService identifies vector vs raster styles accurately', () {
      final service = GoongService();
      expect(GoongService.isVectorStyle(MapStyleType.openmapVn), true);
      expect(GoongService.isVectorStyle(MapStyleType.openmapVnNight), true);
      expect(GoongService.isVectorStyle(MapStyleType.openmapVnSatellite), true);
      expect(GoongService.isVectorStyle(MapStyleType.googleStreets), false);
      expect(GoongService.isVectorStyle(MapStyleType.openStreetMap), false);

      expect(GoongService.vectorStyleId(MapStyleType.openmapVn), 'day-v1');
      expect(GoongService.vectorStyleId(MapStyleType.openmapVnNight), 'night-v1');
      expect(GoongService.vectorStyleId(MapStyleType.openmapVnSatellite), 'satellite-v1');

      expect(service.getTileUrl(MapStyleType.googleStreets), contains('mt1.google.com/vt/lyrs=m&hl=vi&gl=VN'));
      expect(service.getTileUrl(MapStyleType.googleHybrid), contains('mt1.google.com/vt/lyrs=y&hl=vi&gl=VN'));
      expect(service.getTileUrl(MapStyleType.googleSatellite), contains('mt1.google.com/vt/lyrs=s&hl=vi&gl=VN'));
      expect(service.getTileUrl(MapStyleType.googleTerrain), contains('mt1.google.com/vt/lyrs=p&hl=vi&gl=VN'));
      expect(service.getTileUrl(MapStyleType.openStreetMap), 'https://tile.openstreetmap.org/{z}/{x}/{y}.png');
      expect(service.getTileUrl(MapStyleType.osmHot), 'https://tile.openstreetmap.fr/hot/{z}/{x}/{y}.png');
      expect(service.getTileUrl(MapStyleType.esriSatellite), contains('server.arcgisonline.com'));
      expect(service.getTileUrl(MapStyleType.openmapVn), contains('style.json'));
    });

    test('OfflineMapService converts LatLng to slippy map tiles and partitions source IDs accurately', () {
      // Hanoi coordinates (21.0285, 105.854) at zoom 12
      final tile = OfflineMapService.latLngToTile(21.0285, 105.8544, 12);
      expect(tile.z, 12);
      expect(tile.x, greaterThan(0));
      expect(tile.y, greaterThan(0));

      // Verify source partitioning
      expect(OfflineMapService.getSourceId('https://mt1.google.com/vt/lyrs=m&hl=vi'), 'google_streets');
      expect(OfflineMapService.getSourceId('https://mt1.google.com/vt/lyrs=y&hl=vi'), 'google_hybrid');
      expect(OfflineMapService.getSourceId('https://tile.openstreetmap.org/{z}/{x}/{y}.png'), 'osm');

      // Test radius tile calculation
      final tiles = OfflineMapService().calculateTilesForRadius(
        centerLat: 21.0285,
        centerLng: 105.8544,
        radiusKm: 3.0,
        minZoom: 12,
        maxZoom: 13,
      );
      expect(tiles.isNotEmpty, true);
      expect(tiles.every((t) => t.z >= 12 && t.z <= 13), true);

      // Verify TileCoord equality
      const c1 = TileCoord(12, 100, 200);
      const c2 = TileCoord(12, 100, 200);
      expect(c1, c2);
      expect(c1.hashCode, c2.hashCode);
    });

    test('NearbyPlacesService parses OpenMap GeoJSON, Overpass POIs, and ranks closest-first', () {
      const originLat = 21.0285;
      const originLng = 105.8542;

      final distSame = NearbyPlacesService.distanceBetweenMeters(
        originLat,
        originLng,
        originLat,
        originLng,
      );
      expect(distSame, closeTo(0.0, 0.01));

      final openMapSample = {
        'features': [
          {
            'geometry': {
              'coordinates': [105.8545, 21.0289],
            },
            'properties': {
              'id': 'om-1',
              'name': 'Highlands Coffee',
              'short_address': '5 Đinh Tiên Hoàng, Hoàn Kiếm',
              'category': ['cafe'],
              'distance': 54.0,
            },
          },
          {
            'geometry': {
              'coordinates': [105.8560, 21.0295],
            },
            'properties': {
              'id': 'om-2',
              'name': 'Nhà hát Lớn Hà Nội',
              'label': '1 Tràng Tiền',
              'category': ['attraction'],
            },
          },
        ],
      };

      final omPlaces = NearbyPlacesService.parseOpenMapGeoJson(
        openMapSample,
        originLat,
        originLng,
      );
      expect(omPlaces.length, 2);
      expect(omPlaces[0].name, 'Highlands Coffee');
      expect(omPlaces[0].category, 'Quán cà phê');
      expect(omPlaces[0].formattedDistance, '54m');
      expect(omPlaces[1].distanceMeters, greaterThan(100));

      final overpassSample = {
        'elements': [
          {
            'type': 'node',
            'id': 101,
            'lat': 21.0288,
            'lon': 105.8544,
            'tags': {
              'name': 'Highlands Coffee',
              'amenity': 'cafe',
            },
          },
          {
            'type': 'way',
            'id': 202,
            'center': {'lat': 21.0286, 'lon': 105.8543},
            'tags': {
              'name': 'Đền Ngọc Sơn',
              'tourism': 'attraction',
              'addr:street': 'Đinh Tiên Hoàng',
            },
          },
        ],
      };

      final osmPlaces = NearbyPlacesService.parseOverpassJson(
        overpassSample,
        originLat,
        originLng,
      );
      expect(osmPlaces.length, 2);
      expect(osmPlaces[1].name, 'Đền Ngọc Sơn');
      expect(osmPlaces[1].address, 'Đinh Tiên Hoàng');

      final merged = NearbyPlacesService.mergeAndRankPlaces([
        ...omPlaces,
        ...osmPlaces,
      ]);

      // Deduplicated 'Highlands Coffee' while keeping Đền Ngọc Sơn & Nhà hát Lớn
      expect(merged.length, 3);
      // Closest place first (Đền Ngọc Sơn is ~15m vs Highlands ~54m vs Nhà hát Lớn >200m)
      expect(merged.first.name, 'Đền Ngọc Sơn');
      expect(merged[1].name, 'Highlands Coffee');
      expect(merged[1].address, '5 Đinh Tiên Hoàng, Hoàn Kiếm');
      expect(merged.last.name, 'Nhà hát Lớn Hà Nội');
    });

    test('VehicleType, CompassService smoothing, Home detection, and CompanionQuotes work accurately', () {
      // VehicleType mapping & orientation flags
      expect(VehicleTypeInfo.fromIndex(null), VehicleType.motorbike);
      expect(VehicleTypeInfo.fromIndex(99), VehicleType.motorbike);
      expect(VehicleTypeInfo.fromIndex(VehicleType.car.index), VehicleType.car);
      expect(VehicleType.motorbike.isSideView, true);
      expect(VehicleType.car.isSideView, false);
      expect(VehicleType.arrow.rotatesWithHeading, true);

      // Compass wrap-around smoothing across 360 -> 0 degrees
      final smoothed = CompassService.smoothHeading(355.0, 5.0, factor: 0.5);
      expect(smoothed, closeTo(0.0, 0.01));

      // Home radius check (~111m for 0.001 deg lat)
      expect(
        TrackingProvider.isNearHome(
          21.0295,
          105.8542,
          homeLat: 21.0285,
          homeLng: 105.8542,
          radiusMeters: 200,
        ),
        true,
      );
      expect(
        TrackingProvider.isNearHome(
          21.0320,
          105.8542,
          homeLat: 21.0285,
          homeLng: 105.8542,
          radiusMeters: 200,
        ),
        false,
      );

      // Companion quotes
      expect(
        CompanionQuotes.launchGreeting,
        'Chúng ta bắt đầu khám phá những cung đường mới chứ?',
      );
      final trips = [
        Trip(
          id: 't1',
          title: 'Trip 1',
          startTime: DateTime(2026, 11, 12, 8, 0),
          startAddress: TrackingProvider.homeAddressLabel,
          endAddress: 'Hà Nội',
        ),
        Trip(
          id: 't2',
          title: 'Trip 2',
          startTime: DateTime(2026, 11, 12, 18, 0),
          startAddress: 'Cầu Giấy',
          endAddress: TrackingProvider.homeAddressLabel,
        ),
      ];
      expect(CompanionQuotes.countHomeTrips(trips), 2);
      expect(
        CompanionQuotes.pickHistoryQuote(trips: trips, random: Random(0)),
        anyOf(contains('Nhà'), contains('chuyến')),
      );
      expect(
        CompanionQuotes.pickPhotoQuote(totalPhotos: 5, provinceCount: 2, random: Random(0)),
        isNotEmpty,
      );
    });

    test('ExplorationCalculator deduplicates overlapping roads accurately across trips and round trips', () {
      // Build a line of points spaced ~100m apart (< 500m jump threshold)
      List<TrackPoint> buildLine(
        String tripId,
        double startLat,
        double startLng,
        double endLat,
        double endLng,
        int steps,
      ) {
        final list = <TrackPoint>[];
        for (int i = 0; i <= steps; i++) {
          final t = i / steps;
          list.add(TrackPoint(
            tripId: tripId,
            latitude: startLat + (endLat - startLat) * t,
            longitude: startLng + (endLng - startLng) * t,
            timestamp: DateTime(2026, 11, 13, 8, 0).add(Duration(seconds: i * 10)),
          ));
        }
        return list;
      }

      double totalPolylineMeters(List<TrackPoint> pts) {
        double sum = 0;
        for (int i = 1; i < pts.length; i++) {
          sum += LocationService.calculateDistance(
            pts[i - 1].latitude,
            pts[i - 1].longitude,
            pts[i].latitude,
            pts[i].longitude,
          );
        }
        return sum;
      }

      // Trip 1: 20 km straight North from (21.0000, 105.8000) to (21.1800, 105.8000)
      final pts1 = buildLine('trip1', 21.0000, 105.8000, 21.1800, 105.8000, 200);
      final dist1 = totalPolylineMeters(pts1);
      expect(dist1 / 1000.0, closeTo(20.0, 0.2));

      // Trip 2: 10 km overlapping Trip 1 (with 8m lateral GPS offset, e.g. opposite lane)
      // from (21.0000, 105.80008) -> (21.0900, 105.80008), then 10 km East -> (21.0900, 105.8963)
      final pts2LegOverlap = buildLine('trip2', 21.0000, 105.80008, 21.0900, 105.80008, 100);
      final pts2LegNew = buildLine('trip2', 21.0900, 105.80008, 21.0900, 105.8963, 100).skip(1).toList();
      final pts2 = [...pts2LegOverlap, ...pts2LegNew];
      final dist2 = totalPolylineMeters(pts2);
      expect(dist2 / 1000.0, closeTo(20.0, 0.2));

      final trip1 = Trip(
        id: 'trip1',
        title: 'Chuyến 1',
        startTime: DateTime(2026, 11, 13, 8, 0),
        totalDistance: dist1,
      );
      final trip2 = Trip(
        id: 'trip2',
        title: 'Chuyến 2',
        startTime: DateTime(2026, 11, 13, 10, 0),
        totalDistance: dist2,
      );

      final summary = ExplorationCalculator.computeSummary(
        [trip2, trip1], // intentionally unsorted to test chronological sorting
        {'trip1': pts1, 'trip2': pts2},
      );

      // Trip 1 = 20km new; Trip 2 = 10km new (10km overlap); Total unique = 30km; Total traveled = 40km!
      expect(summary.newMetersByTripId['trip1']! / 1000.0, closeTo(20.0, 0.2));
      expect(summary.newMetersByTripId['trip2']! / 1000.0, closeTo(10.0, 0.2));
      expect(summary.totalUniqueExploredMeters / 1000.0, closeTo(30.0, 0.3));
      expect(summary.totalTraveledMeters / 1000.0, closeTo(40.0, 0.3));

      // Verify TripSegmentBreakdown classifies repeated vs new polylines cleanly
      final priorIndex = ExplorationIndex()..addTripPoints(pts1);
      final breakdown = priorIndex.classifyTripSegments(pts2);
      expect(breakdown.repeatedMeters / 1000.0, closeTo(10.0, 0.2));
      expect(breakdown.newMeters / 1000.0, closeTo(10.0, 0.2));
      expect(breakdown.repeatedPolylines, isNotEmpty);
      expect(breakdown.newPolylines, isNotEmpty);

      // Verify LiveExplorationTracker incremental updates match batch result
      final live = LiveExplorationTracker()..seedFromRoutes({'trip1': pts1});
      for (final p in pts2) {
        live.addPoint(p.latitude, p.longitude);
      }
      expect(live.newMeters / 1000.0, closeTo(10.0, 0.2));

      // Verify single-trip round-trip (10km out + 10km back = 20km traveled, ~10km unique explored)
      final ptsOut = buildLine('round', 21.0000, 105.9000, 21.0900, 105.9000, 100);
      final ptsBack = buildLine('round', 21.0900, 105.9000, 21.0000, 105.9000, 100).skip(1).toList();
      final roundPts = [...ptsOut, ...ptsBack];
      final roundIndex = ExplorationIndex();
      final roundNewKm = roundIndex.evaluateAndAddTrip(roundPts) / 1000.0;
      expect(roundNewKm, closeTo(10.0, 0.25));
    });

    test('AutoTripDetector, PinnedPlace, and tighter 50m Home radius work reliably', () {
      // 1. Tighter default 50m Home detection: 33m -> true, 85m -> false
      expect(
        TrackingProvider.isNearHome(
          21.0288, // ~33m north of 21.0285
          105.8542,
          homeLat: 21.0285,
          homeLng: 105.8542,
        ),
        true,
      );
      expect(
        TrackingProvider.isNearHome(
          21.0293, // ~89m north of 21.0285
          105.8542,
          homeLat: 21.0285,
          homeLng: 105.8542,
        ),
        false,
      );

      // 2. PinnedPlace serialization & categories
      final cafe = PinnedPlace(
        id: 'pin-1',
        name: 'Quán Café Quen',
        category: PinnedPlaceCategory.cafe,
        latitude: 21.031,
        longitude: 105.852,
        radiusMeters: 50,
        note: 'Hay ngồi làm việc',
        createdAt: DateTime(2026, 11, 24, 9, 0),
      );
      final restored = PinnedPlace.fromMap(cafe.toMap());
      expect(restored.name, 'Quán Café Quen');
      expect(restored.category, PinnedPlaceCategory.cafe);
      expect(restored.radiusMeters, 50);
      expect(restored.note, 'Hay ngồi làm việc');
      expect(PinnedPlaceCategory.values.length, 7);

      // 3. AutoTripDetector rejects indoor noisy GPS drift & slow walking
      final detector = AutoTripDetector(minSpeedKmh: 12.0, minRangeMeters: 150);
      final t0 = DateTime(2026, 11, 24, 8, 0, 0);

      // Noisy indoor drift (accuracy = 80m > 45m) -> ignored
      expect(
        detector.evaluate(AutoTripSample(
          latitude: 21.0000,
          longitude: 105.8000,
          speedMps: 6.0,
          accuracyMeters: 80.0,
          timestamp: t0,
        )).triggered,
        false,
      );

      // Anchor at home
      expect(
        detector.evaluate(AutoTripSample(
          latitude: 21.0000,
          longitude: 105.8000,
          speedMps: 0.2,
          accuracyMeters: 10.0,
          timestamp: t0,
        )).triggered,
        false,
      );

      // Slow walking (~4.3 km/h = 1.2 m/s) over 200m -> must NOT trigger
      for (int i = 1; i <= 15; i++) {
        final res = detector.evaluate(AutoTripSample(
          latitude: 21.0000 + i * 0.00014, // ~15.5m per step
          longitude: 105.8000,
          speedMps: 1.2, // 4.3 km/h
          accuracyMeters: 10.0,
          timestamp: t0.add(Duration(seconds: i * 12)),
        ));
        expect(res.triggered, false);
      }

      // Single teleport jump (300m in 2s = 540 km/h) -> must NOT trigger
      detector.reset();
      detector.evaluate(AutoTripSample(
        latitude: 21.0000,
        longitude: 105.8000,
        speedMps: 0.0,
        accuracyMeters: 8.0,
        timestamp: t0,
      ));
      expect(
        detector.evaluate(AutoTripSample(
          latitude: 21.0027,
          longitude: 105.8000,
          speedMps: 15.0,
          accuracyMeters: 10.0,
          timestamp: t0.add(const Duration(seconds: 2)),
        )).triggered,
        false,
      );

      // Genuine high-speed motorbike departure (~28 km/h = 7.8 m/s) moving > 150m across 20s -> triggers!
      detector.reset();
      detector.evaluate(AutoTripSample(
        latitude: 21.0000,
        longitude: 105.8000,
        speedMps: 0.0,
        accuracyMeters: 8.0,
        timestamp: t0,
      ));
      AutoTripTriggerResult triggeredResult = AutoTripTriggerResult.none;
      for (int i = 1; i <= 5; i++) {
        final res = detector.evaluate(AutoTripSample(
          latitude: 21.0000 + i * 0.00035, // ~39m per 5s = ~28 km/h
          longitude: 105.8000,
          speedMps: 7.8,
          accuracyMeters: 8.0,
          timestamp: t0.add(Duration(seconds: i * 5)),
        ));
        if (res.triggered) {
          triggeredResult = res;
          break;
        }
      }
      expect(triggeredResult.triggered, true);
      expect(triggeredResult.netDisplacementMeters, greaterThanOrEqualTo(150.0));
      expect(triggeredResult.departureSamples.first.latitude, closeTo(21.0000, 1e-6));
    });

    test('PlaceSearchService parses remote search results, coordinates, and infers Vietnamese categories', () {
      // 1. Direct coordinate query
      final coord = PlaceSearchService.tryParseCoordinates('21.02850, 105.85440');
      expect(coord, isNotNull);
      expect(coord!.latitude, closeTo(21.0285, 1e-5));
      expect(coord.longitude, closeTo(105.8544, 1e-5));

      // 2. Category inference from Vietnamese names
      expect(PlaceSearchService.inferCategory('Đại học Bách Khoa Hà Nội'), PinnedPlaceCategory.school);
      expect(PlaceSearchService.inferCategory('Highlands Coffee Hồ Gươm'), PinnedPlaceCategory.cafe);
      expect(PlaceSearchService.inferCategory('Công ty TNHH Phần mềm FPT'), PinnedPlaceCategory.work);
      expect(PlaceSearchService.inferCategory('Nhà hàng Phở Thìn'), PinnedPlaceCategory.restaurant);
      expect(PlaceSearchService.inferCategory('Chùa Linh Ứng Đà Nẵng'), PinnedPlaceCategory.scenic);
      expect(PlaceSearchService.inferCategory('Bãi gửi xe Bờ Hồ'), PinnedPlaceCategory.parking);

      // 3. Nominatim JSON parsing
      final nomList = PlaceSearchService.parseNominatimJson([
        {
          'place_id': 12345,
          'lat': '10.7725',
          'lon': '106.6980',
          'name': 'Chợ Bến Thành',
          'display_name': 'Chợ Bến Thành, Phường Bến Thành, Quận 1, TP. Hồ Chí Minh, Việt Nam',
          'category': 'tourism',
          'type': 'attraction',
        }
      ], refLat: 21.0285, refLng: 105.8542);
      expect(nomList.length, 1);
      expect(nomList.first.name, 'Chợ Bến Thành');
      expect(nomList.first.suggestedCategory, PinnedPlaceCategory.scenic);
      expect(nomList.first.formattedDistance, isNotNull);
    });

    test('Trip & TrackPoint persist vehicle history and mid-trip vehicle switches (motorbike default)', () {
      final t0 = DateTime(2026, 11, 24, 8, 0);
      final defaultTrip = Trip(
        id: 'trip-veh-1',
        title: 'Chuyến sáng',
        startTime: t0,
      );
      expect(defaultTrip.vehicleType, VehicleType.motorbike);
      expect(defaultTrip.vehicleSummaryLabel, 'Xe máy');

      // Switch mid-trip from motorbike -> car -> walking
      defaultTrip.recordVehicleSwitch(VehicleType.motorbike); // no-op duplicate
      defaultTrip.recordVehicleSwitch(VehicleType.car);
      defaultTrip.recordVehicleSwitch(VehicleType.walking);
      expect(defaultTrip.vehicleTypesUsed, [
        VehicleType.motorbike,
        VehicleType.car,
        VehicleType.walking,
      ]);
      expect(defaultTrip.vehicleSummaryLabel, 'Xe máy → Ô tô → Đi bộ');

      final restoredTrip = Trip.fromMap(defaultTrip.toMap());
      expect(restoredTrip.vehicleType, VehicleType.motorbike);
      expect(restoredTrip.vehicleTypesUsed, [
        VehicleType.motorbike,
        VehicleType.car,
        VehicleType.walking,
      ]);

      final ptBefore = TrackPoint(
        tripId: 'trip-veh-1',
        latitude: 21.0285,
        longitude: 105.8542,
        timestamp: t0,
      );
      final ptAfter = TrackPoint(
        tripId: 'trip-veh-1',
        latitude: 21.0300,
        longitude: 105.8560,
        timestamp: t0.add(const Duration(minutes: 5)),
        vehicleType: VehicleType.car,
      );
      expect(TrackPoint.fromMap(ptBefore.toMap()).vehicleType, VehicleType.motorbike);
      expect(TrackPoint.fromMap(ptAfter.toMap()).vehicleType, VehicleType.car);
    });

    test('PhotoDiscoveryService groups photos by same place name or nearby coordinates into folders', () {
      final baseTime = DateTime(2026, 11, 24, 10, 0);

      final photos = [
        // Same place name ("Hồ Gươm") even ~600m apart -> same folder
        Waypoint(
          id: 'p1',
          tripId: 'photo_discovery',
          name: 'Hồ Gươm',
          latitude: 21.0285,
          longitude: 105.8525,
          photoPath: '/tmp/hg1.jpg',
          timestamp: baseTime,
        ),
        Waypoint(
          id: 'p2',
          tripId: 'photo_discovery',
          name: 'hồ gươm',
          latitude: 21.0240,
          longitude: 105.8530,
          photoPath: '/tmp/hg2.jpg',
          timestamp: baseTime.add(const Duration(minutes: 10)),
        ),
        // Generic name ("Ảnh chụp • ...") within 60m of Hồ Gươm -> merged into Hồ Gươm folder
        Waypoint(
          id: 'p3',
          tripId: 'photo_discovery',
          name: 'Ảnh chụp • 24/11/2026 10:15',
          latitude: 21.0287,
          longitude: 105.8526,
          photoPath: '/tmp/hg3.jpg',
          timestamp: baseTime.add(const Duration(minutes: 15)),
        ),
        // Far-away generic photo in Đà Nẵng -> must NOT merge with generic p3
        Waypoint(
          id: 'p4',
          tripId: 'photo_discovery',
          name: 'Ảnh chụp • 24/11/2026 15:00',
          latitude: 16.0544,
          longitude: 108.2022,
          photoPath: '/tmp/dn1.jpg',
          timestamp: baseTime.add(const Duration(hours: 5)),
        ),
        // Nearby second photo in Đà Nẵng (~40m from p4) -> merged with p4
        Waypoint(
          id: 'p5',
          tripId: 'photo_discovery',
          name: 'Cầu Rồng',
          latitude: 16.0546,
          longitude: 108.2024,
          photoPath: '/tmp/dn2.jpg',
          timestamp: baseTime.add(const Duration(hours: 5, minutes: 5)),
        ),
      ];

      final folders = PhotoDiscoveryService.groupPhotosIntoFolders(photos);
      expect(folders.length, 2);

      // Sorted newest-first: Đà Nẵng folder ("Cầu Rồng", 2 photos) then Hà Nội folder ("Hồ Gươm", 3 photos)
      expect(folders[0].title, 'Cầu Rồng');
      expect(folders[0].count, 2);
      expect(folders[1].title.toLowerCase(), 'hồ gươm');
      expect(folders[1].count, 3);
    });

    test('ExplorationCalculator accurately attributes multi-province route to all crossed provinces', () {
      // Simulate trip from Long An cũ (nay là Tây Ninh) -> TP.HCM (gồm Bình Dương cũ) -> Đồng Nai -> Lâm Đồng
      // with realistic dense points (each step ~100m, well within GPS recording tolerance)
      final t0 = DateTime(2026, 11, 24, 6, 0);

      final keyNodes = [
        const [10.535, 106.413], // Tây Ninh (Tân An - Long An cũ)
        const [10.776, 106.700], // TP.HCM (Quận 1)
        const [10.980, 106.652], // TP.HCM (Thủ Dầu Một - Bình Dương cũ)
        const [10.957, 106.843], // Đồng Nai (Biên Hoà)
        const [11.190, 107.340], // Đồng Nai (Định Quán)
        const [11.548, 107.807], // Lâm Đồng (Bảo Lộc)
        const [11.940, 108.458], // Lâm Đồng (Đà Lạt)
      ];

      final pts = <TrackPoint>[];
      var curTime = t0;
      for (int k = 1; k < keyNodes.length; k++) {
        final a = keyNodes[k - 1];
        final b = keyNodes[k];
        final dist = LocationService.calculateDistance(a[0], a[1], b[0], b[1]);
        final steps = (dist / 100.0).ceil().clamp(10, 500);
        for (int s = (k == 1 ? 0 : 1); s <= steps; s++) {
          final t = s / steps;
          curTime = curTime.add(const Duration(seconds: 5));
          pts.add(TrackPoint(
            tripId: 'cross-1',
            latitude: a[0] + (b[0] - a[0]) * t,
            longitude: a[1] + (b[1] - a[1]) * t,
            timestamp: curTime,
          ));
        }
      }

      double totalDist = 0.0;
      for (int i = 1; i < pts.length; i++) {
        totalDist += LocationService.calculateDistance(
          pts[i - 1].latitude, pts[i - 1].longitude,
          pts[i].latitude, pts[i].longitude,
        );
      }
      final trip = Trip(
        id: 'cross-1',
        title: 'Tân An - Sài Gòn - Đà Lạt',
        startTime: t0,
        endTime: curTime,
        totalDistance: totalDist,
        startAddress: 'Tân An, Tây Ninh',
        endAddress: 'Đà Lạt, Lâm Đồng',
        points: pts,
      );

      final summary = ExplorationCalculator.computeSummary([trip], {'cross-1': pts});
      final traveledProv = summary.traveledMetersByTripProvince['cross-1'];
      final newProv = summary.newMetersByTripProvince['cross-1'];

      expect(traveledProv, isNotNull);
      expect(newProv, isNotNull);

      // Must identify ALL 4 post-merger provinces along the highway (and merge Bình Dương into TP.HCM)
      expect(traveledProv!.containsKey('Bình Dương'), false);
      expect(traveledProv.containsKey('Tây Ninh'), true);
      expect(traveledProv.containsKey('TP. Hồ Chí Minh'), true);
      expect(traveledProv.containsKey('Đồng Nai'), true);
      expect(traveledProv.containsKey('Lâm Đồng'), true);

      // Each crossed province gets actual non-zero meters
      expect(traveledProv['Tây Ninh']!, greaterThan(1000.0));
      expect(traveledProv['TP. Hồ Chí Minh']!, greaterThan(1000.0));
      expect(traveledProv['Đồng Nai']!, greaterThan(1000.0));
      expect(traveledProv['Lâm Đồng']!, greaterThan(1000.0));

      expect(newProv!['Tây Ninh']!, greaterThan(1000.0));
      expect(newProv['TP. Hồ Chí Minh']!, greaterThan(1000.0));
      expect(newProv['Đồng Nai']!, greaterThan(1000.0));
      expect(newProv['Lâm Đồng']!, greaterThan(1000.0));
    });
  });

  group('Story & Recap Card Generator Tests', () {
    testWidgets('RecapCardService renders valid PNG bytes for trip recap card', (tester) async {
      final trip = Trip(
        id: 'story-trip-1',
        title: 'Chinh phục Đèo Hải Vân',
        startTime: DateTime(2026, 11, 15, 7, 30),
        endTime: DateTime(2026, 11, 15, 9, 45),
        totalDistance: 45200.0,
        newDistance: 38400.0,
        durationSeconds: 8100,
        avgSpeed: 5.58,
        maxSpeed: 16.2,
        vehicleType: VehicleType.motorbike,
        startAddress: 'Đà Nẵng',
        endAddress: 'TP. Huế',
      );

      final pts = [
        TrackPoint(tripId: 'story-trip-1', latitude: 16.0748, longitude: 108.2240, timestamp: DateTime(2026, 11, 15, 7, 30)),
        TrackPoint(tripId: 'story-trip-1', latitude: 16.1280, longitude: 108.1360, timestamp: DateTime(2026, 11, 15, 8, 30)),
        TrackPoint(tripId: 'story-trip-1', latitude: 16.2500, longitude: 108.0100, timestamp: DateTime(2026, 11, 15, 9, 45)),
      ];

      final pngBytes = await tester.runAsync(() async {
        return await RecapCardService.generateRecapCardPng(
          trip: trip,
          points: pts,
          selectedPhotos: [],
        );
      });

      expect(pngBytes, isNotNull);
      expect(pngBytes!.isNotEmpty, true);
      // Valid PNG header starts with 0x89, 0x50 ('P'), 0x4E ('N'), 0x47 ('G')
      expect(pngBytes.length, greaterThan(1000));
      expect(pngBytes[0], 0x89);
      expect(pngBytes[1], 0x50);
      expect(pngBytes[2], 0x4E);
      expect(pngBytes[3], 0x47);
    });
  });

  group('Group Ride (Đi Theo Đoàn) & E2EE Tests', () {
    test('GroupCryptoService encrypts/decrypts with AES-256 + HMAC and hides room code in topic', () {
      final code = GroupCryptoService.generateRoomCode();
      expect(code.length, 6);
      expect(RegExp(r'^[A-Z2-9]{6}$').hasMatch(code), true);

      final ns = GroupCryptoService.deriveTopicNamespace(code);
      expect(ns.startsWith('bdht/v1/'), true);
      expect(ns.contains(code), false); // Room code never leaked in topic

      final payload = {
        'id': 'rider-1',
        'n': 'Minh',
        'lat': 10.776889,
        'lng': 106.700806,
        'spd': 48.5,
      };
      final wire = GroupCryptoService.encryptJson(payload, code);
      expect(wire.startsWith('v1.'), true);
      expect(wire.contains('10.776'), false); // Coordinates are opaque ciphertext
      expect(wire.contains('Minh'), false);

      // Correct room code decrypts identically
      final decrypted = GroupCryptoService.decryptJson(wire, code);
      expect(decrypted, isNotNull);
      expect(decrypted!['n'], 'Minh');
      expect(decrypted['lat'], closeTo(10.776889, 1e-6));

      // Wrong room code fails authentication cleanly
      expect(GroupCryptoService.decryptJson(wire, 'WRONG1'), isNull);

      // Tampered ciphertext fails HMAC verification
      final tampered = '${wire.substring(0, wire.length - 4)}AAAA';
      expect(GroupCryptoService.decryptJson(tampered, code), isNull);
    });

    test('GroupMember and GroupAlert serialize and evaluate signal freshness accurately', () {
      final now = DateTime(2026, 12, 2, 18, 0);
      final member = GroupMember(
        memberId: 'm1',
        displayName: 'Trưởng đoàn',
        phoneNumber: '0901234567',
        isHost: true,
        vehicleType: VehicleType.motorbike,
        latitude: 11.9404,
        longitude: 108.4583,
        speedKmh: 52.3,
        lastUpdated: now,
      );

      final restored = GroupMember.fromJson(member.toJson());
      expect(restored.memberId, 'm1');
      expect(restored.isHost, true);
      expect(restored.phoneNumber, '0901234567');
      expect(restored.speedKmh, closeTo(52.3, 0.1));
      expect(restored.isSignalFresh(now.add(const Duration(seconds: 60))), true);
      expect(restored.isSignalFresh(now.add(const Duration(minutes: 3))), false);

      final alert = GroupAlert(
        id: 'a1',
        senderId: 'm1',
        senderName: 'Trưởng đoàn',
        senderPhone: '0901234567',
        type: GroupAlertType.sos,
        latitude: 11.9404,
        longitude: 108.4583,
        timestamp: now,
      );
      final restoredAlert = GroupAlert.fromJson(alert.toJson());
      expect(restoredAlert.type, GroupAlertType.sos);
      expect(restoredAlert.type.isUrgent, true);
      expect(restoredAlert.senderName, 'Trưởng đoàn');

      final voice = GroupVoiceMessage(
        id: 'v1',
        senderId: 'm1',
        senderName: 'Trưởng đoàn',
        audioBase64: 'AAAA',
        durationMs: 3200,
        timestamp: now,
      );
      final restoredVoice = GroupVoiceMessage.fromJson(voice.toJson());
      expect(restoredVoice.id, 'v1');
      expect(restoredVoice.durationMs, 3200);
      expect(restoredVoice.audioBase64, 'AAAA');
    });

    test('GroupPlannedRoute serializes E2EE payload and downsamples long polylines', () {
      final rawPts = List.generate(300, (i) => [10.7 + i * 0.001, 106.6 + i * 0.001]);
      final sampled = GroupRouteService.downsamplePoints(rawPts, maxPoints: 120);
      expect(sampled.length, 120);
      expect(sampled.first, rawPts.first);
      expect(sampled.last, rawPts.last);

      final route = GroupPlannedRoute(
        id: 'r1',
        title: 'Sài Gòn → Đà Lạt',
        stops: const [
          GroupPlannedStop(name: 'Sài Gòn', latitude: 10.776, longitude: 106.700),
          GroupPlannedStop(name: 'Đà Lạt', latitude: 11.940, longitude: 108.458),
        ],
        polylinePoints: sampled,
        distanceMeters: 305000,
        durationSeconds: 21600,
        createdBy: 'Trưởng đoàn',
        updatedAt: DateTime(2026, 12, 3, 7, 0),
      );

      final cipher = GroupCryptoService.encryptJson(route.toJson(), 'K7M4P9');
      final decoded = GroupCryptoService.decryptJson(cipher, 'K7M4P9');
      expect(decoded, isNotNull);
      final restored = GroupPlannedRoute.fromJson(decoded!);
      expect(restored.title, 'Sài Gòn → Đà Lạt');
      expect(restored.stops.length, 2);
      expect(restored.polylinePoints.length, 120);
      expect(restored.distanceKm, closeTo(305.0, 0.1));
      expect(restored.formattedDuration, '6 giờ');
    });

    test('GroupHttpsRelayService chunks large PTT voice under 4KB and reassembles cleanly', () async {
      final largeBase64 = List.filled(8500, 'A').join();
      final voice = GroupVoiceMessage(
        id: 'voice-chunk-1',
        senderId: 'm1',
        senderName: 'Trưởng đoàn',
        audioBase64: largeBase64,
        durationMs: 4200,
        timestamp: DateTime(2026, 12, 4, 22, 0),
      );

      final envelopes = GroupHttpsRelayService.buildVoiceEnvelopes(voice, 'K7M4P9');
      expect(envelopes.length, greaterThan(1));
      for (final env in envelopes) {
        final cipher = GroupCryptoService.encryptJson(env, 'K7M4P9');
        expect(cipher.length, lessThanOrEqualTo(GroupHttpsRelayService.maxInlineCipherChars));
      }

      final relay = GroupHttpsRelayService();
      final received = <GroupVoiceMessage>[];
      final sub = relay.onVoiceReceived.listen(received.add);

      // Deliver chunks out of order to verify reassembly robustness.
      for (final env in envelopes.reversed) {
        relay.handleDecryptedEnvelope(env);
      }
      await Future<void>.delayed(const Duration(milliseconds: 10));

      expect(received.length, 1);
      expect(received.first.id, 'voice-chunk-1');
      expect(received.first.audioBase64, largeBase64);
      expect(received.first.durationMs, 4200);

      await sub.cancel();
      relay.dispose();
    });

    test('GroupHttpsRelayService chunks large planned routes under 4KB and reassembles cleanly', () async {
      final largePts = List.generate(180, (i) => [10.776123 + i * 0.005123, 106.700987 + i * 0.005321]);
      final route = GroupPlannedRoute(
        id: 'route-chunk-1',
        title: 'Sài Gòn → Nha Trang',
        stops: const [
          GroupPlannedStop(name: 'Sài Gòn', latitude: 10.776123, longitude: 106.700987),
          GroupPlannedStop(name: 'Phan Thiết', latitude: 10.928456, longitude: 108.102345),
          GroupPlannedStop(name: 'Nha Trang', latitude: 12.238789, longitude: 109.196654),
        ],
        polylinePoints: largePts,
        distanceMeters: 430000,
        durationSeconds: 32000,
        createdBy: 'Trưởng đoàn',
        updatedAt: DateTime(2026, 12, 6, 8, 0),
      );

      final envelopes = GroupHttpsRelayService.buildRouteEnvelopes(route, 'K7M4P9');
      expect(envelopes.length, greaterThan(1));
      for (final env in envelopes) {
        final cipher = GroupCryptoService.encryptJson(env, 'K7M4P9');
        expect(cipher.length, lessThanOrEqualTo(GroupHttpsRelayService.maxInlineCipherChars));
      }

      final relay = GroupHttpsRelayService();
      final received = <GroupPlannedRoute>[];
      final sub = relay.onRouteUpdated.listen(received.add);

      for (final env in envelopes.reversed) {
        relay.handleDecryptedEnvelope(env);
      }
      await Future<void>.delayed(const Duration(milliseconds: 10));

      expect(received.length, 1);
      expect(received.first.id, 'route-chunk-1');
      expect(received.first.title, 'Sài Gòn → Nha Trang');
      expect(received.first.polylinePoints.length, 180);
      expect(received.first.stops.length, 3);

      await sub.cancel();
      relay.dispose();
    });
  });
}
