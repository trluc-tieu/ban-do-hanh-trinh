import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';
import 'package:permission_handler/permission_handler.dart';

/// Snapshot of every permission/setting background auto-tracking depends on.
class BackgroundTrackingPermissionState {
  /// GPS / Location services switched on in the system.
  final bool locationServiceEnabled;

  /// Location permission "while using the app" (or better).
  final bool locationGranted;

  /// Location permission permanently denied (must be fixed in system settings).
  final bool locationPermanentlyDenied;

  /// Location permission "Allow all the time" (ACCESS_BACKGROUND_LOCATION).
  final bool backgroundLocationGranted;

  /// Notification permission (Android 13+) so the foreground-service
  /// notification is visible.
  final bool notificationGranted;

  /// App excluded from Doze / battery optimization ("Không hạn chế").
  final bool batteryOptimizationIgnored;

  const BackgroundTrackingPermissionState({
    required this.locationServiceEnabled,
    required this.locationGranted,
    required this.locationPermanentlyDenied,
    required this.backgroundLocationGranted,
    required this.notificationGranted,
    required this.batteryOptimizationIgnored,
  });

  /// Minimum to run the monitor at all.
  bool get canMonitor => locationServiceEnabled && locationGranted;

  /// Everything granted for reliable monitoring with the screen off.
  bool get allGranted =>
      canMonitor && backgroundLocationGranted && notificationGranted && batteryOptimizationIgnored;
}

class LocationService {
  static final LocationService _instance = LocationService._internal();
  factory LocationService() => _instance;
  LocationService._internal();

  // ---------------------------------------------------------------------------
  // Serialized permission prompts
  // ---------------------------------------------------------------------------
  //
  // Android (and geolocator/permission_handler) only allow ONE permission
  // request at a time: a second concurrent request throws
  // PermissionRequestInProgressException / "a request for permissions is
  // already running". App start fires several callers at once (initial
  // location, background monitor, group ride...), so every prompt goes
  // through this queue.
  Future<void> _promptChain = Future<void>.value();

  Future<T> _runSerialized<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    _promptChain = _promptChain.then((_) async {
      try {
        completer.complete(await action());
      } catch (e, st) {
        completer.completeError(e, st);
      }
    });
    return completer.future;
  }

  Future<LocationPermission> _requestLocationPermissionSerialized() {
    return _runSerialized<LocationPermission>(() async {
      // Re-check inside the queue: a previous queued request may already have
      // granted it, so the user is not prompted twice.
      var p = await Geolocator.checkPermission();
      if (p != LocationPermission.denied) return p;
      try {
        p = await Geolocator.requestPermission();
      } on PermissionRequestInProgressException {
        // Requested by another plugin outside our queue: wait and re-check.
        await Future<void>.delayed(const Duration(milliseconds: 800));
        p = await Geolocator.checkPermission();
      }
      return p;
    });
  }

  Future<PermissionStatus> _requestPermissionSerialized(Permission permission) {
    return _runSerialized<PermissionStatus>(() async {
      try {
        final status = await permission.status;
        if (status.isGranted) return status;
        return await permission.request();
      } catch (e) {
        debugPrint('Permission request $permission failed: $e');
        try {
          return await permission.status;
        } catch (_) {
          return PermissionStatus.denied;
        }
      }
    });
  }

  /// Check and request location permissions and notification permission
  Future<bool> handleLocationPermission() async {
    try {
      // Explicitly request notification permission so Foreground Service shows notification in Android 13+
      try {
        if (await Permission.notification.isDenied) {
          await _requestPermissionSerialized(Permission.notification);
        }
      } catch (_) {}

      final serviceEnabled = await Geolocator.isLocationServiceEnabled();
      if (!serviceEnabled) {
        return false;
      }

      var permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await _requestLocationPermissionSerialized();
      }
      return permission == LocationPermission.whileInUse ||
          permission == LocationPermission.always;
    } catch (e) {
      debugPrint('handleLocationPermission failed: $e');
      return false;
    }
  }

  /// Get cached last known position safely without prompting permissions
  Future<Position?> getLastKnownPosition() async {
    try {
      final isEnabled = await Geolocator.isLocationServiceEnabled();
      if (!isEnabled) return null;
      final permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.whileInUse || permission == LocationPermission.always) {
        return await Geolocator.getLastKnownPosition();
      }
    } catch (_) {}
    return null;
  }

  /// Get current one-shot device position
  Future<Position?> getCurrentPosition() async {
    final hasPermission = await handleLocationPermission();
    if (!hasPermission) return null;

    try {
      return await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          timeLimit: Duration(seconds: 10),
        ),
      );
    } catch (_) {
      try {
        return await Geolocator.getLastKnownPosition();
      } catch (_) {
        return null;
      }
    }
  }

  // ---------------------------------------------------------------------------
  // Shared position hub
  // ---------------------------------------------------------------------------
  //
  // geolocator_android caches ONE broadcast position stream: every later
  // getPositionStream() call returns that same stream (settings of the first
  // caller win), and when the last listener cancels, the native side stops the
  // foreground service (stopForeground). Opening a new foreground-service
  // stream later calls startForeground() again — which Android 12+ forbids
  // while the app is in the background (ForegroundServiceStartNotAllowed /
  // SecurityException on 14+), so background auto-start/stop silently died.
  //
  // This hub owns the single native subscription and fans positions out to
  // every consumer, so callers never tear down the service-backed stream when
  // switching between monitoring and recording. A consumer that needs the
  // foreground service upgrades a plain stream (e.g. one opened by group ride).

  /// Native distance filter of the service-backed stream. Consumers needing a
  /// coarser spacing (10m / 20m setting) filter in Dart.
  static const int serviceDistanceFilterMeters = 5;

  StreamSubscription<Position>? _hubSub;
  bool _hubUsesService = false;
  final Set<_HubClient> _hubClients = {};

  /// Whether a foreground-service backed stream is currently open.
  bool get isServiceStreamActive => _hubSub != null && _hubUsesService;

  Stream<Position> _hubStream({required bool foregroundService, required int distanceFilter}) {
    late final _HubClient client;
    final controller = StreamController<Position>(
      onListen: () => _registerClient(client),
      onCancel: () => _unregisterClient(client),
    );
    client = _HubClient(
      controller: controller,
      needsService: foregroundService,
      distanceFilter: distanceFilter,
    );
    return controller.stream;
  }

  LocationSettings _settingsFor({required bool service, required int distanceFilter}) {
    if (service) {
      return AndroidSettings(
        accuracy: LocationAccuracy.high,
        distanceFilter: distanceFilter,
        forceLocationManager: false,
        intervalDuration: const Duration(seconds: 2),
        foregroundNotificationConfig: const ForegroundNotificationConfig(
          notificationTitle: 'Bản Đồ Hành Trình đang hoạt động',
          notificationText: 'Đang ghi hành trình / canh gác tự động ghi khi bạn di chuyển',
          notificationChannelName: 'Ghi hành trình chạy ngầm',
          enableWakeLock: true,
          setOngoing: true,
        ),
      );
    }
    return AndroidSettings(
      accuracy: LocationAccuracy.high,
      distanceFilter: distanceFilter,
      intervalDuration: const Duration(seconds: 3),
    );
  }

  void _openHub({required bool service}) {
    int filter = serviceDistanceFilterMeters;
    if (!service) {
      filter = 50;
      for (final c in _hubClients) {
        filter = math.min(filter, math.max(1, c.distanceFilter));
      }
    }
    _hubUsesService = service;
    final Stream<Position> source;
    try {
      source = Geolocator.getPositionStream(
        locationSettings: _settingsFor(service: service, distanceFilter: filter),
      );
    } catch (e, st) {
      _hubUsesService = false;
      for (final c in _hubClients.toList()) {
        if (!c.controller.isClosed) c.controller.addError(e, st);
      }
      return;
    }
    _hubSub = source.listen(
      (pos) {
        for (final c in _hubClients.toList()) {
          if (!c.controller.isClosed) c.controller.add(pos);
        }
      },
      onError: (Object e, StackTrace st) {
        if (e is PermissionDeniedException) {
          // Native side never started: drop the dead stream so the next
          // consumer (after the permission is granted) opens a fresh one.
          final old = _hubSub;
          _hubSub = null;
          _hubUsesService = false;
          old?.cancel();
        }
        for (final c in _hubClients.toList()) {
          if (!c.controller.isClosed) c.controller.addError(e, st);
        }
      },
    );
  }

  void _registerClient(_HubClient client) {
    _hubClients.add(client);
    if (_hubSub == null) {
      _openHub(service: _hubClients.any((c) => c.needsService));
    } else if (client.needsService && !_hubUsesService) {
      // Upgrade plain -> service-backed. Only plain listeners exist, so no
      // foreground service is being torn down here.
      final old = _hubSub;
      _hubSub = null;
      old?.cancel();
      _openHub(service: true);
    }
  }

  void _unregisterClient(_HubClient client) {
    _hubClients.remove(client);
    if (_hubClients.isEmpty) {
      final old = _hubSub;
      _hubSub = null;
      _hubUsesService = false;
      old?.cancel();
    } else if (_hubUsesService && !_hubClients.any((c) => c.needsService)) {
      // Downgrade service -> plain (stopping a foreground service is always
      // allowed) so the tracking notification disappears when only a plain
      // consumer (group ride) is left.
      final old = _hubSub;
      _hubSub = null;
      old?.cancel();
      _openHub(service: false);
    }
  }

  /// Service-backed (foreground notification) position stream used for both
  /// recording and background monitoring. Keep ONE subscription alive across
  /// mode switches; [distanceFilter] is applied in Dart by the caller (the
  /// native filter is [serviceDistanceFilterMeters]).
  Stream<Position> getPositionStream({int distanceFilter = 5}) {
    return _hubStream(foregroundService: true, distanceFilter: distanceFilter);
  }

  /// Lightweight foreground-only stream used while NOT recording,
  /// so the map can keep showing live position without a persistent notification.
  Stream<Position> getIdlePositionStream({int distanceFilter = 8}) {
    return _hubStream(foregroundService: false, distanceFilter: distanceFilter);
  }

  /// Background standby stream via Android Foreground Service. Same shared
  /// service-backed stream as [getPositionStream].
  Stream<Position> getBackgroundMonitorStream() {
    return _hubStream(foregroundService: true, distanceFilter: serviceDistanceFilterMeters);
  }

  // ---------------------------------------------------------------------------
  // Background-tracking permissions
  // ---------------------------------------------------------------------------

  /// Ensure location, notification, and (if available) background location
  /// permissions are granted when enabling background auto-tracking.
  Future<bool> requestBackgroundMonitorPermission() async {
    final baseGranted = await handleLocationPermission();
    if (!baseGranted) return false;
    await requestBackgroundLocationPermission();
    return true;
  }

  /// Reads every permission background tracking depends on (never prompts).
  Future<BackgroundTrackingPermissionState> getBackgroundTrackingPermissionState() async {
    bool serviceOn = false;
    bool loc = false;
    bool locForever = false;
    bool always = false;
    bool notif = true;
    bool battery = false;
    try {
      serviceOn = await Geolocator.isLocationServiceEnabled();
    } catch (_) {}
    try {
      final p = await Geolocator.checkPermission();
      loc = p == LocationPermission.whileInUse || p == LocationPermission.always;
      locForever = p == LocationPermission.deniedForever;
      always = p == LocationPermission.always;
    } catch (_) {}
    try {
      if (!always) always = await Permission.locationAlways.isGranted;
    } catch (_) {}
    try {
      notif = await Permission.notification.isGranted;
    } catch (_) {}
    try {
      battery = await Permission.ignoreBatteryOptimizations.isGranted;
    } catch (_) {}
    return BackgroundTrackingPermissionState(
      locationServiceEnabled: serviceOn,
      locationGranted: loc,
      locationPermanentlyDenied: locForever,
      backgroundLocationGranted: always,
      notificationGranted: notif,
      batteryOptimizationIgnored: battery,
    );
  }

  /// Asks for notification permission (Android 13+). Returns true if granted.
  Future<bool> requestNotificationPermission() async {
    final s = await _requestPermissionSerialized(Permission.notification);
    if (s.isPermanentlyDenied) {
      await openAppSettings();
    }
    return s.isGranted;
  }

  /// Asks for "Allow all the time" location. On Android 11+ the system opens
  /// the app's location-permission page where the user must pick
  /// "Cho phép mọi lúc". Requires the while-in-use permission first.
  Future<bool> requestBackgroundLocationPermission() async {
    if (!await hasPermissionWithoutPrompt()) return false;
    final s = await _requestPermissionSerialized(Permission.locationAlways);
    if (s.isGranted) return true;
    if (s.isPermanentlyDenied) {
      await openAppSettings();
    }
    try {
      return await Permission.locationAlways.isGranted;
    } catch (_) {
      return false;
    }
  }

  /// Asks the system to exempt the app from battery optimization (Doze).
  Future<bool> requestIgnoreBatteryOptimizations() async {
    final s = await _requestPermissionSerialized(Permission.ignoreBatteryOptimizations);
    return s.isGranted;
  }

  /// Opens the system location (GPS) settings page.
  Future<bool> openLocationSettings() async {
    try {
      return await Geolocator.openLocationSettings();
    } catch (_) {
      return false;
    }
  }

  /// Opens this app's system settings page (permissions, battery, autostart).
  Future<bool> openAppSystemSettings() async {
    try {
      return await openAppSettings();
    } catch (_) {
      return false;
    }
  }

  /// Whether location permission is already granted (does not prompt).
  Future<bool> hasPermissionWithoutPrompt() async {
    try {
      if (!await Geolocator.isLocationServiceEnabled()) return false;
      final p = await Geolocator.checkPermission();
      return p == LocationPermission.whileInUse || p == LocationPermission.always;
    } catch (_) {
      return false;
    }
  }

  /// Request notification permission silently in the background (Android 13+)
  void requestNotificationPermissionAsync() {
    try {
      Permission.notification.status.then((status) {
        if (status.isDenied) {
          _requestPermissionSerialized(Permission.notification);
        }
      }).catchError((_) {});
    } catch (_) {}
  }

  /// Request only location permission at app launch (no notification prompt).
  Future<bool> requestLocationPermissionOnly() async {
    try {
      if (!await Geolocator.isLocationServiceEnabled()) return false;
      var p = await Geolocator.checkPermission();
      if (p == LocationPermission.denied) {
        p = await _requestLocationPermissionSerialized();
      }
      return p == LocationPermission.whileInUse || p == LocationPermission.always;
    } catch (_) {
      return false;
    }
  }

  /// Calculate distance between two points in meters
  static double calculateDistance(
    double startLatitude,
    double startLongitude,
    double endLatitude,
    double endLongitude,
  ) {
    return Geolocator.distanceBetween(
      startLatitude,
      startLongitude,
      endLatitude,
      endLongitude,
    );
  }
}

class _HubClient {
  final StreamController<Position> controller;
  final bool needsService;
  final int distanceFilter;

  _HubClient({
    required this.controller,
    required this.needsService,
    required this.distanceFilter,
  });
}
