import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';
import 'package:exif/exif.dart';
import 'package:file_picker/file_picker.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:uuid/uuid.dart';
import '../models/province_stats.dart';
import '../models/waypoint.dart';
import 'database_service.dart';
import 'goong_service.dart';
import 'nearby_places_service.dart';

class PhotoFolderCluster {
  final String id;
  final String title;
  final String province;
  final double centerLat;
  final double centerLng;
  final List<Waypoint> photos;
  final DateTime latestTimestamp;

  const PhotoFolderCluster({
    required this.id,
    required this.title,
    required this.province,
    required this.centerLat,
    required this.centerLng,
    required this.photos,
    required this.latestTimestamp,
  });

  Waypoint get coverPhoto => photos.first;
  int get count => photos.length;
}

class PhotoDiscoveryResult {
  final int totalSelected;
  final int geotaggedFound;
  final List<Waypoint> newWaypoints;
  final String? diagnosticNote;

  PhotoDiscoveryResult({
    required this.totalSelected,
    required this.geotaggedFound,
    required this.newWaypoints,
    this.diagnosticNote,
  });
}

class PhotoDiscoveryService {
  static final PhotoDiscoveryService _instance = PhotoDiscoveryService._internal();
  factory PhotoDiscoveryService() => _instance;
  PhotoDiscoveryService._internal();

  final DatabaseService _dbService = DatabaseService();
  final GoongService _goongService = GoongService();
  final ImagePicker _picker = ImagePicker();

  /// Parse GPS coordinates from raw bytes
  Future<Map<String, dynamic>?> extractExifLocationFromBytes(
    Uint8List bytes, {
    String? filePath,
    DateTime? fallbackTimestamp,
  }) async {
    try {
      final data = await readExifFromBytes(bytes);
      if (data.isEmpty) return null;

      IfdTag? latTag;
      IfdTag? latRefTag;
      IfdTag? lngTag;
      IfdTag? lngRefTag;
      IfdTag? dateTag;

      for (final entry in data.entries) {
        final keyLower = entry.key.toLowerCase();
        if (keyLower.contains('latitude') && !keyLower.contains('ref')) {
          latTag ??= entry.value;
        } else if (keyLower.contains('latituderef') || (keyLower.contains('latitude') && keyLower.contains('ref'))) {
          latRefTag ??= entry.value;
        } else if (keyLower.contains('longitude') && !keyLower.contains('ref')) {
          lngTag ??= entry.value;
        } else if (keyLower.contains('longituderef') || (keyLower.contains('longitude') && keyLower.contains('ref'))) {
          lngRefTag ??= entry.value;
        } else if (keyLower.contains('datetimeoriginal') || keyLower.contains('datetime')) {
          dateTag ??= entry.value;
        }
      }

      if (latTag == null || lngTag == null) return null;

      final lat = ratioListToDecimal(
        latTag.values,
        latRefTag?.printable ?? latRefTag?.values.toString(),
        latTag.printable,
      );
      final lng = ratioListToDecimal(
        lngTag.values,
        lngRefTag?.printable ?? lngRefTag?.values.toString(),
        lngTag.printable,
      );

      final timestamp = parseExifDate(dateTag?.printable) ?? fallbackTimestamp ?? DateTime.now();

      if (lat != null && lng != null && lat != 0.0 && lng != 0.0) {
        return {
          'latitude': lat,
          'longitude': lng,
          'timestamp': timestamp,
        };
      }
    } catch (_) {}
    return null;
  }

  /// Bytes read from the start of a photo for EXIF parsing. JPEG EXIF (APP1)
  /// is limited to 64KB and sits right after SOI, so this avoids loading
  /// multi-MB photos into memory just to read GPS tags.
  static const int _exifHeadBytes = 128 * 1024;

  /// Parse GPS coordinates from an image file using EXIF.
  /// Only the first [_exifHeadBytes] are read; HEIC/HEIF files fall back to a
  /// full read if their metadata box is not within that range.
  Future<Map<String, dynamic>?> extractExifLocation(
    File file, {
    DateTime? fallbackTimestamp,
  }) async {
    try {
      final fallback = fallbackTimestamp ?? await file.lastModified();
      final head = await _readFileHead(file, _exifHeadBytes);
      final geo = await extractExifLocationFromBytes(
        head,
        filePath: file.path,
        fallbackTimestamp: fallback,
      );
      if (geo != null) return geo;

      final lower = file.path.toLowerCase();
      final isHeif = lower.endsWith('.heic') || lower.endsWith('.heif');
      if (isHeif && head.length >= _exifHeadBytes) {
        final bytes = await file.readAsBytes();
        return await extractExifLocationFromBytes(
          bytes,
          filePath: file.path,
          fallbackTimestamp: fallback,
        );
      }
    } catch (_) {}
    return null;
  }

  static Future<Uint8List> _readFileHead(File file, int maxBytes) async {
    final raf = await file.open();
    try {
      return await raf.read(maxBytes);
    } finally {
      await raf.close();
    }
  }

  /// Deletes a photo file previously copied by [_persistImportedPhoto]
  /// (only files inside `<documents>/photos/` are ever touched).
  Future<void> deleteStoredPhotoIfOwned(String? path) async {
    if (path == null || path.isEmpty) return;
    try {
      final docs = await getApplicationDocumentsDirectory();
      final ownedDir = '${docs.path}/photos/';
      if (!path.startsWith(ownedDir)) return;
      final file = File(path);
      if (await file.exists()) await file.delete();
    } catch (_) {}
  }

  /// Copies an imported photo into app-owned storage
  /// (`<documents>/photos/<uuid>.<ext>`) so the saved waypoint keeps working
  /// after the OS trims the picker cache, and same-name files never collide.
  /// Falls back to [sourcePath] if the copy fails.
  Future<String?> _persistImportedPhoto({
    Uint8List? bytes,
    String? sourcePath,
    String? originalName,
  }) async {
    try {
      final docs = await getApplicationDocumentsDirectory();
      final dir = Directory('${docs.path}/photos');
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }
      final nameForExt = originalName ?? sourcePath ?? '';
      final dot = nameForExt.lastIndexOf('.');
      var ext = dot >= 0 ? nameForExt.substring(dot + 1).toLowerCase() : '';
      if (ext.isEmpty || ext.length > 5 || ext.contains('/') || ext.contains(r'\')) {
        ext = 'jpg';
      }
      final dest = File('${dir.path}/${const Uuid().v4()}.$ext');
      if (bytes != null && bytes.isNotEmpty) {
        await dest.writeAsBytes(bytes, flush: true);
      } else if (sourcePath != null && await File(sourcePath).exists()) {
        await File(sourcePath).copy(dest.path);
      } else {
        return sourcePath;
      }
      return dest.path;
    } catch (_) {
      return sourcePath;
    }
  }

  /// Pick raw original photo files without Android Photo Picker EXIF redaction
  /// (Uses ACTION_GET_CONTENT which guarantees Android does NOT strip GPS EXIF)
  Future<PhotoDiscoveryResult> pickOriginalPhotoFiles() async {
    final List<PlatformFile> files = await FilePicker.pickFiles(
      type: FileType.image,
    );

    if (files.isEmpty) {
      return PhotoDiscoveryResult(totalSelected: 0, geotaggedFound: 0, newWaypoints: []);
    }

    final List<Waypoint> newWaypoints = [];

    for (final pFile in files) {
      Uint8List? bytes;
      try {
        bytes = await pFile.readAsBytes();
      } catch (_) {
        if (pFile.path != null) {
          try {
            bytes = await File(pFile.path!).readAsBytes();
          } catch (_) {}
        }
      }

      if (bytes == null || bytes.isEmpty) continue;

      final geo = await extractExifLocationFromBytes(
        bytes,
        filePath: pFile.path,
        fallbackTimestamp: DateTime.now(),
      );

      if (geo != null) {
        final double lat = geo['latitude'];
        final double lng = geo['longitude'];
        final DateTime time = geo['timestamp'];

        String? address;
        try {
          address = await _goongService.reverseGeocode(lat, lng);
        } catch (_) {}

        final placeName = address != null && address.isNotEmpty
            ? address.split(',').first.trim()
            : 'Ảnh gốc • ${DateFormat('dd/MM/yyyy HH:mm').format(time)}';

        // file_picker copies into the cache dir -> persist into app storage.
        final localPath = await _persistImportedPhoto(
          bytes: bytes,
          sourcePath: pFile.path,
          originalName: pFile.name,
        );

        final wp = Waypoint(
          id: const Uuid().v4(),
          tripId: 'photo-discovery',
          name: placeName,
          note: address ?? 'Toạ độ: ${lat.toStringAsFixed(4)}, ${lng.toStringAsFixed(4)}',
          latitude: lat,
          longitude: lng,
          timestamp: time,
          photoPath: localPath,
        );

        await _dbService.insertWaypoint(wp);
        newWaypoints.add(wp);
      }
    }

    return PhotoDiscoveryResult(
      totalSelected: files.length,
      geotaggedFound: newWaypoints.length,
      newWaypoints: newWaypoints,
    );
  }

  /// Pick photos from Google Photos or Device Gallery via system photo picker
  Future<PhotoDiscoveryResult> pickAndImportPhotos() async {
    final List<XFile> images = await _picker.pickMultiImage();
    if (images.isEmpty) {
      return PhotoDiscoveryResult(totalSelected: 0, geotaggedFound: 0, newWaypoints: []);
    }

    final List<Waypoint> newWaypoints = [];

    for (final xfile in images) {
      final file = File(xfile.path);
      final geo = await extractExifLocation(file);

      if (geo != null) {
        final double lat = geo['latitude'];
        final double lng = geo['longitude'];
        final DateTime time = geo['timestamp'];

        String? address;
        try {
          address = await _goongService.reverseGeocode(lat, lng);
        } catch (_) {}

        final placeName = address != null && address.isNotEmpty
            ? address.split(',').first.trim()
            : 'Ảnh chụp • ${DateFormat('dd/MM/yyyy HH:mm').format(time)}';

        // image_picker returns a cache copy -> persist into app storage.
        final storedPath = await _persistImportedPhoto(
          sourcePath: file.path,
          originalName: xfile.name,
        );

        final wp = Waypoint(
          id: const Uuid().v4(),
          tripId: 'photo-discovery',
          name: placeName,
          note: address ?? 'Toạ độ: ${lat.toStringAsFixed(4)}, ${lng.toStringAsFixed(4)}',
          latitude: lat,
          longitude: lng,
          timestamp: time,
          photoPath: storedPath,
        );

        await _dbService.insertWaypoint(wp);
        newWaypoints.add(wp);
      }
    }

    return PhotoDiscoveryResult(
      totalSelected: images.length,
      geotaggedFound: newWaypoints.length,
      newWaypoints: newWaypoints,
    );
  }

  /// Scan local device camera folder for geotagged photos
  Future<PhotoDiscoveryResult> scanDeviceCameraPhotos() async {
    try {
      if (Platform.isAndroid) {
        if (await Permission.photos.isDenied) {
          await Permission.photos.request();
        }
        if (await Permission.storage.isDenied) {
          await Permission.storage.request();
        }
        if (await Permission.accessMediaLocation.isDenied) {
          await Permission.accessMediaLocation.request();
        }
      }
    } catch (_) {}

    // Get already imported photo paths (skipped before the cap is applied)
    final existingWps = await _dbService.getPhotoWaypoints();
    final existingPaths = existingWps.map((w) => w.photoPath).whereType<String>().toSet();

    // Walk DCIM / Pictures off the UI isolate: skips hidden dirs such as
    // `.thumbnails`, sorts newest-first and only then caps the result.
    List<(String, int)> candidates = const [];
    try {
      candidates = await _listCameraPhotoCandidatesInBackground(existingPaths);
    } catch (_) {}

    final List<Waypoint> newWaypoints = [];

    for (final (path, modifiedMs) in candidates) {
      final file = File(path);
      final geo = await extractExifLocation(
        file,
        fallbackTimestamp: DateTime.fromMillisecondsSinceEpoch(modifiedMs),
      );
      if (geo != null) {
        final double lat = geo['latitude'];
        final double lng = geo['longitude'];
        final DateTime time = geo['timestamp'];

        String? address;
        try {
          address = await _goongService.reverseGeocode(lat, lng);
        } catch (_) {}

        final placeName = address != null && address.isNotEmpty
            ? address.split(',').first.trim()
            : 'Ảnh máy • ${DateFormat('dd/MM/yyyy HH:mm').format(time)}';

        final wp = Waypoint(
          id: const Uuid().v4(),
          tripId: 'photo-discovery',
          name: placeName,
          note: address ?? 'Toạ độ: ${lat.toStringAsFixed(4)}, ${lng.toStringAsFixed(4)}',
          latitude: lat,
          longitude: lng,
          timestamp: time,
          photoPath: file.path,
        );

        await _dbService.insertWaypoint(wp);
        newWaypoints.add(wp);
      }
    }

    return PhotoDiscoveryResult(
      totalSelected: candidates.length,
      geotaggedFound: newWaypoints.length,
      newWaypoints: newWaypoints,
    );
  }

  static const int _maxScanCandidates = 250;

  /// Static so the isolate closure captures nothing but sendable values.
  static Future<List<(String, int)>> _listCameraPhotoCandidatesInBackground(
    Set<String> existingPaths,
  ) {
    return Isolate.run(
      () => _listCameraPhotoCandidates(
        const ['/storage/emulated/0/DCIM', '/storage/emulated/0/Pictures'],
        existingPaths,
        _maxScanCandidates,
      ),
    );
  }

  /// Runs in a background isolate: recursively lists [roots] (no symlinks,
  /// skipping hidden `.xxx` folders), keeps JPEG/HEIC files not in [exclude],
  /// sorts by modified time (newest first) and returns at most [limit]
  /// `(path, modifiedMillis)` records.
  static List<(String, int)> _listCameraPhotoCandidates(
    List<String> roots,
    Set<String> exclude,
    int limit,
  ) {
    const maxDepth = 8;
    const maxFilesSeen = 20000;
    final seen = <String>{};
    final found = <(String, int)>[];
    var filesSeen = 0;

    void walk(Directory dir, int depth) {
      if (depth > maxDepth || filesSeen >= maxFilesSeen) return;
      List<FileSystemEntity> entries;
      try {
        entries = dir.listSync(recursive: false, followLinks: false);
      } catch (_) {
        return;
      }
      for (final entity in entries) {
        final path = entity.path;
        final slash = path.lastIndexOf('/');
        final name = slash >= 0 ? path.substring(slash + 1) : path;
        if (name.startsWith('.')) continue; // .thumbnails, .trashed-*, .pending-*
        if (entity is Directory) {
          walk(entity, depth + 1);
        } else if (entity is File) {
          filesSeen++;
          if (filesSeen >= maxFilesSeen) return;
          final lower = name.toLowerCase();
          if (!(lower.endsWith('.jpg') || lower.endsWith('.jpeg') || lower.endsWith('.heic'))) {
            continue;
          }
          if (exclude.contains(path) || !seen.add(path)) continue;
          try {
            found.add((path, entity.statSync().modified.millisecondsSinceEpoch));
          } catch (_) {}
        }
      }
    }

    for (final root in roots) {
      final dir = Directory(root);
      try {
        if (dir.existsSync()) walk(dir, 0);
      } catch (_) {}
    }

    found.sort((a, b) => b.$2.compareTo(a.$2));
    return found.length > limit ? found.sublist(0, limit) : found;
  }

  /// Helper to convert EXIF GPS ratio list to decimal degrees
  static double? ratioListToDecimal(dynamic values, String? ref, [String? printable]) {
    if (values == null && printable == null) return null;
    try {
      List<dynamic>? list;
      if (values is IfdValues) {
        list = values.toList();
      } else if (values is List) {
        list = values;
      }

      if (list != null && list.isNotEmpty) {
        double deg = list.isNotEmpty ? ratioToDouble(list[0]) : 0.0;
        double min = list.length > 1 ? ratioToDouble(list[1]) : 0.0;
        double sec = list.length > 2 ? ratioToDouble(list[2]) : 0.0;

        double result = deg + (min / 60.0) + (sec / 3600.0);
        if (ref != null && (ref.toUpperCase().contains('S') || ref.toUpperCase().contains('W'))) {
          result = -result;
        }
        if (result != 0.0) return result;
      }

      // Fallback: parse from printable string like "[21, 1, 42.5]"
      if (printable != null && printable.isNotEmpty) {
        final parsed = parsePrintableCoordinates(printable, ref);
        if (parsed != null && parsed != 0.0) return parsed;
      }
    } catch (_) {}
    return null;
  }

  static double ratioToDouble(dynamic val) {
    if (val == null) return 0.0;
    if (val is num) return val.toDouble();
    if (val is Ratio) return val.toDouble();
    try {
      return (val as dynamic).toDouble();
    } catch (_) {}

    final str = val.toString().trim();
    if (str.contains('/')) {
      final parts = str.split('/');
      if (parts.length == 2) {
        final n = double.tryParse(parts[0].trim());
        final d = double.tryParse(parts[1].trim());
        if (n != null && d != null && d != 0) {
          return n / d;
        }
      }
    }
    return double.tryParse(str) ?? 0.0;
  }

  static double? parsePrintableCoordinates(String str, String? ref) {
    try {
      final clean = str.replaceAll('[', '').replaceAll(']', '').trim();
      final items = clean.split(',');
      if (items.isNotEmpty) {
        double deg = ratioToDouble(items[0].trim());
        double min = items.length > 1 ? ratioToDouble(items[1].trim()) : 0.0;
        double sec = items.length > 2 ? ratioToDouble(items[2].trim()) : 0.0;
        double result = deg + (min / 60.0) + (sec / 3600.0);
        if (ref != null && (ref.toUpperCase().contains('S') || ref.toUpperCase().contains('W'))) {
          result = -result;
        }
        return result;
      }
    } catch (_) {}
    return null;
  }

  /// Parse EXIF DateTime string (e.g. "2026:08:15 14:32:05")
  static DateTime? parseExifDate(String? dateStr) {
    if (dateStr == null || dateStr.isEmpty) return null;
    try {
      final parts = dateStr.trim().split(' ');
      if (parts.length == 2) {
        final dateFormatted = parts[0].replaceAll(':', '-');
        return DateTime.parse('$dateFormatted ${parts[1]}');
      }
    } catch (_) {}
    return null;
  }

  /// Checks whether a photo waypoint name is a generic auto-generated label
  /// rather than a real place name.
  static bool isGenericPhotoName(String rawName) {
    final lower = rawName.trim().toLowerCase();
    if (lower.isEmpty) return true;
    const genericPrefixes = [
      'ảnh chụp',
      'anh chup',
      'ảnh khám phá',
      'toạ độ',
      'tọa độ',
      'img_',
      'pxl_',
      'dsc_',
      'dcim',
      'screenshot',
      'photo ',
      'image ',
    ];
    for (final prefix in genericPrefixes) {
      if (lower.startsWith(prefix)) return true;
    }
    return false;
  }

  static String normalizePlaceName(String rawName) {
    return rawName
        .trim()
        .toLowerCase()
        .replaceAll(RegExp(r'\s+'), ' ');
  }

  /// Groups photo waypoints into folders when they share the same place name
  /// OR have nearby coordinates (same place within [proximityRadiusMeters]).
  static List<PhotoFolderCluster> groupPhotosIntoFolders(
    List<Waypoint> photos, {
    double proximityRadiusMeters = 250.0,
  }) {
    if (photos.isEmpty) return const [];

    final sorted = List<Waypoint>.from(photos)
      ..sort((a, b) => b.timestamp.compareTo(a.timestamp));

    final builders = <_PhotoFolderBuilder>[];

    for (final wp in sorted) {
      final hasPlaceName = !isGenericPhotoName(wp.name);
      final normName = hasPlaceName ? normalizePlaceName(wp.name) : null;

      final matchedIndices = <int>[];
      for (int i = 0; i < builders.length; i++) {
        final b = builders[i];
        final sameName = normName != null && b.normalizedNames.contains(normName);
        final nearby = NearbyPlacesService.distanceBetweenMeters(
              wp.latitude,
              wp.longitude,
              b.centerLat,
              b.centerLng,
            ) <=
            proximityRadiusMeters;

        if (sameName || nearby) {
          matchedIndices.add(i);
        }
      }

      if (matchedIndices.isEmpty) {
        final builder = _PhotoFolderBuilder();
        builder.addWaypoint(wp, normName);
        builders.add(builder);
      } else {
        final primary = builders[matchedIndices.first];
        primary.addWaypoint(wp, normName);
        // Merge any secondary clusters bridged by this photo
        for (int j = matchedIndices.length - 1; j >= 1; j--) {
          final other = builders.removeAt(matchedIndices[j]);
          primary.mergeFrom(other);
        }
      }
    }

    final clusters = builders.map((b) => b.build()).toList()
      ..sort((a, b) => b.latestTimestamp.compareTo(a.latestTimestamp));
    return clusters;
  }
}

class _PhotoFolderBuilder {
  final List<Waypoint> items = [];
  final Set<String> normalizedNames = {};
  final Map<String, int> displayNameCounts = {};
  double sumLat = 0.0;
  double sumLng = 0.0;

  double get centerLat => items.isEmpty ? 0.0 : sumLat / items.length;
  double get centerLng => items.isEmpty ? 0.0 : sumLng / items.length;

  void addWaypoint(Waypoint wp, String? normName) {
    items.add(wp);
    sumLat += wp.latitude;
    sumLng += wp.longitude;
    if (normName != null && normName.isNotEmpty) {
      normalizedNames.add(normName);
      final cleanDisplay = wp.name.trim();
      displayNameCounts[cleanDisplay] =
          (displayNameCounts[cleanDisplay] ?? 0) + 1;
    }
  }

  void mergeFrom(_PhotoFolderBuilder other) {
    items.addAll(other.items);
    sumLat += other.sumLat;
    sumLng += other.sumLng;
    normalizedNames.addAll(other.normalizedNames);
    other.displayNameCounts.forEach((key, count) {
      displayNameCounts[key] = (displayNameCounts[key] ?? 0) + count;
    });
  }

  PhotoFolderCluster build() {
    items.sort((a, b) => b.timestamp.compareTo(a.timestamp));
    final cLat = centerLat;
    final cLng = centerLng;
    final first = items.first;
    final province = VietnamProvinces.matchProvince(
      cLat,
      cLng,
      '${first.name} ${first.note ?? ''}',
    );

    String folderTitle;
    if (displayNameCounts.isNotEmpty) {
      final sortedNames = displayNameCounts.entries.toList()
        ..sort((a, b) => b.value.compareTo(a.value));
      folderTitle = sortedNames.first.key;
    } else {
      folderTitle =
          'Điểm chụp tại $province (${cLat.toStringAsFixed(3)}, ${cLng.toStringAsFixed(3)})';
    }

    return PhotoFolderCluster(
      id: first.id,
      title: folderTitle,
      province: province,
      centerLat: cLat,
      centerLng: cLng,
      photos: List.unmodifiable(items),
      latestTimestamp: first.timestamp,
    );
  }
}
