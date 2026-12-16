import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';
import 'package:intl/intl.dart';
import 'package:uuid/uuid.dart';
import '../models/pinned_place.dart';
import '../models/stay_point.dart';
import '../models/track_point.dart';
import '../models/trip.dart';
import '../models/vehicle_type.dart';
import '../models/waypoint.dart';
import '../services/auto_trip_detector.dart';
import '../services/database_service.dart';
import '../services/exploration_calculator.dart';
import '../services/goong_service.dart';
import '../services/location_service.dart';
import 'map_settings_provider.dart';

/// Coordinates live journey recording and background auto-start monitoring.
///
/// GPS architecture: ONE foreground-service backed position subscription
/// ([_positionSubscription]) is shared by background monitoring and recording.
/// Each fix is routed by state (starting / recording / paused / monitoring).
/// The subscription is never torn down when switching between monitoring and
/// recording: stopping it stops geolocator's foreground service, and Android
/// 12+ refuses to start a foreground service again while the app is in the
/// background (screen off), which is exactly when auto-start/stop happen.
class TrackingProvider with ChangeNotifier {
  final DatabaseService _dbService = DatabaseService();
  final LocationService _locationService = LocationService();
  final GoongService _goongService = GoongService();

  bool _isStarting = false;
  bool _isRecording = false;
  bool _isPaused = false;
  bool _isStopping = false;
  bool _isAutoStopping = false;
  Trip? _currentTrip;
  final List<TrackPoint> _currentPoints = [];
  final List<Waypoint> _currentWaypoints = [];
  Position? _currentPosition;
  double _currentSpeedKmh = 0.0;
  double _currentDistanceMeters = 0.0;
  double _currentNewDistanceMeters = 0.0;
  int _elapsedSeconds = 0;
  double _maxSpeed = 0.0; // m/s
  VehicleType _currentVehicleType = VehicleType.motorbike;
  LiveExplorationTracker? _liveExplorer;

  Timer? _timer;

  // Single shared, service-backed GPS subscription (monitoring + recording).
  StreamSubscription<Position>? _positionSubscription;
  Future<bool>? _gpsStreamOpening;
  DateTime? _lastFixTime; // wall-clock time the last fix was received
  final List<Position> _fixesDuringStart = [];

  // Background auto-start monitoring state
  bool _backgroundMonitoringEnabled = false;
  bool _configuredByUi = false;
  final AutoTripDetector _autoTripDetector = AutoTripDetector();
  DateTime? _lastMonitorSampleTime;
  int _recordingDistanceFilter = 5;
  Map<String, List<TrackPoint>> _cachedPriorRoutes = {};
  String? lastAutoStartedMessage;
  VoidCallback? onTripCompletedCallback;

  // After a MANUAL stop the user may still be in the vehicle: do not instantly
  // auto-start a new trip. Suppression ends once the user stayed within ~60m
  // for 90s (parked) or after 20 minutes.
  bool _suppressAutoStart = false;
  Position? _suppressAnchor;
  DateTime? _suppressAnchorTime;
  DateTime? _suppressUntilMax;

  // Movement direction (GPS course over ground, degrees from north)
  double? _courseHeading;
  bool _hasLiveFix = false;

  // Home ("Nhà") & custom pinned places detection
  double? _homeLat;
  double? _homeLng;
  int _homeRadiusMeters = 50;
  List<PinnedPlace> _pinnedPlaces = [];
  bool _startAddressResolved = false;

  /// Label stored as trip start/end address when it begins/ends near home.
  static const String homeAddressLabel = 'Nhà';

  /// A cached/last-known position older than this (or less accurate than
  /// [_maxStartAccuracyMeters]) is not used as the first track point.
  static const Duration _maxStartFixAge = Duration(minutes: 2);
  static const double _maxStartAccuracyMeters = 50.0;

  // Auto-detect stay/stop point variables
  DateTime? _stayCandidateStartTime;
  DateTime? _lastSignificantMovementTime;
  Position? _stayCandidatePosition;
  bool _stayRecordedForCurrentStop = false;
  final List<StayPoint> _pendingStayPoints = [];

  // Auto-stop when stationary too long
  bool autoStopWhenStationary = true;
  int autoStopMinutes = 15;
  String? lastAutoStoppedMessage;
  bool _isVerifyingStop = false;
  DateTime? _nextStopVerifyAt;

  // Getters
  bool get isStarting => _isStarting;
  bool get isRecording => _isRecording;
  bool get isPaused => _isPaused;

  /// True while a stop is being finalized (end address lookup, DB write).
  bool get isStopping => _isStopping;
  bool get backgroundMonitoringEnabled => _backgroundMonitoringEnabled;
  bool get isBackgroundMonitoringActive =>
      _backgroundMonitoringEnabled &&
      _positionSubscription != null &&
      !_isRecording &&
      !_isStarting;
  double get autoTrackMinSpeedKmh => _autoTripDetector.minSpeedKmh;
  int get autoTrackMinRangeMeters => _autoTripDetector.minRangeMeters;
  Trip? get currentTrip => _currentTrip;
  List<TrackPoint> get currentPoints => List.unmodifiable(_currentPoints);
  List<Waypoint> get currentWaypoints => List.unmodifiable(_currentWaypoints);
  List<StayPoint> get pendingStayPoints => List.unmodifiable(_pendingStayPoints);
  Position? get currentPosition => _currentPosition;
  double get currentSpeedKmh => _currentSpeedKmh;
  double get currentDistanceMeters => _currentDistanceMeters;
  double get currentDistanceKm => _currentDistanceMeters / 1000.0;
  double get currentNewDistanceMeters => _currentNewDistanceMeters;
  double get currentNewDistanceKm => _currentNewDistanceMeters / 1000.0;
  int get elapsedSeconds => _elapsedSeconds;
  double get maxSpeedKmh => _maxSpeed * 3.6;
  double? get courseHeading => _courseHeading;
  bool get hasLiveFix => _hasLiveFix;
  VehicleType get currentVehicleType => _currentVehicleType;

  /// Updates the active vehicle type. If a journey is currently recording,
  /// records the vehicle switch so all subsequent points carry the new vehicle!
  Future<void> setCurrentVehicleType(VehicleType type) async {
    if (_currentVehicleType == type) return;
    _currentVehicleType = type;

    final trip = _currentTrip;
    if (_isRecording && trip != null) {
      trip.recordVehicleSwitch(type);
      if (_currentPosition != null) {
        final switchPt = TrackPoint(
          tripId: trip.id,
          latitude: _currentPosition!.latitude,
          longitude: _currentPosition!.longitude,
          altitude: _currentPosition!.altitude,
          speed: _currentPosition!.speed,
          accuracy: _currentPosition!.accuracy,
          timestamp: DateTime.now(),
          vehicleType: type,
        );
        _currentPoints.add(switchPt);
        trip.pointCount = _currentPoints.length;
        await _dbService.insertTrackPoint(switchPt);
      }
      await _dbService.updateTrip(trip);
    }
    notifyListeners();
  }

  /// Whether a coordinate lies within [radiusMeters] of the home pin.
  static bool isNearHome(
    double lat,
    double lng, {
    required double? homeLat,
    required double? homeLng,
    int radiusMeters = 50,
  }) {
    if (homeLat == null || homeLng == null) return false;
    final d = LocationService.calculateDistance(lat, lng, homeLat, homeLng);
    return d <= radiusMeters;
  }

  /// Update the home pin used for start/end detection.
  void setHomeConfig({double? lat, double? lng, int radiusMeters = 50}) {
    _homeLat = lat;
    _homeLng = lng;
    _homeRadiusMeters = radiusMeters;
  }

  /// Update the list of user-pinned places (work, school, cafe, etc.) used for start/end recognition.
  void setPinnedPlaces(List<PinnedPlace> places) {
    _pinnedPlaces = List.unmodifiable(places);
  }

  /// Returns `'Nhà'` if within Home radius, or the closest matching [PinnedPlace.name]
  /// if within its detection radius, or `null` otherwise.
  String? findMatchingPinnedPlaceLabel(double lat, double lng) {
    if (isNearHome(
      lat,
      lng,
      homeLat: _homeLat,
      homeLng: _homeLng,
      radiusMeters: _homeRadiusMeters,
    )) {
      return homeAddressLabel;
    }

    PinnedPlace? best;
    double bestDist = double.infinity;
    for (final place in _pinnedPlaces) {
      final d = LocationService.calculateDistance(lat, lng, place.latitude, place.longitude);
      if (d <= place.radiusMeters && d < bestDist) {
        best = place;
        bestDist = d;
      }
    }
    return best?.name;
  }

  double get avgSpeedKmh {
    if (_elapsedSeconds <= 0 || _currentDistanceMeters <= 0) return 0.0;
    final hours = _elapsedSeconds / 3600.0;
    return _currentDistanceMeters / 1000.0 / hours;
  }

  String get formattedDuration {
    final hours = _elapsedSeconds ~/ 3600;
    final minutes = (_elapsedSeconds % 3600) ~/ 60;
    final seconds = _elapsedSeconds % 60;
    if (hours > 0) {
      return '${hours.toString().padLeft(2, '0')}:${minutes.toString().padLeft(2, '0')}:${seconds.toString().padLeft(2, '0')}';
    }
    return '${minutes.toString().padLeft(2, '0')}:${seconds.toString().padLeft(2, '0')}';
  }

  TrackingProvider() {
    initInitialLocation();
    loadPendingStayPoints();
    _restoreBackgroundMonitoring();
  }

  /// Load pending unconfirmed stay points from SQLite safely
  Future<void> loadPendingStayPoints() async {
    try {
      final list = await _dbService.getPendingStayPoints();
      _pendingStayPoints.clear();
      _pendingStayPoints.addAll(list);
      notifyListeners();
    } catch (_) {}
  }

  /// Resume background monitoring as soon as the process starts (not only
  /// after the settings UI has loaded and MainScreen pushed its config).
  /// Never prompts: if permissions are missing, Settings walks the user
  /// through them.
  Future<void> _restoreBackgroundMonitoring() async {
    try {
      final prefs = await MapSettingsProvider.loadBackgroundTrackingPrefs();
      if (!prefs.enabled || _configuredByUi) return;

      autoStopWhenStationary = prefs.autoStop;
      autoStopMinutes = prefs.autoStopMinutes;
      _recordingDistanceFilter = prefs.distanceFilter;
      if (!_isRecording) _currentVehicleType = prefs.vehicleType;
      _autoTripDetector.updateThresholds(
        minSpeedKmh: prefs.minSpeedKmh,
        minRangeMeters: prefs.minRangeMeters,
      );
      setHomeConfig(lat: prefs.homeLat, lng: prefs.homeLng, radiusMeters: prefs.homeRadiusMeters);
      try {
        if (_pinnedPlaces.isEmpty) setPinnedPlaces(await _dbService.getAllPinnedPlaces());
      } catch (_) {}
      if (_configuredByUi) return;

      if (!await _locationService.hasPermissionWithoutPrompt()) return;
      if (_configuredByUi) return;
      _backgroundMonitoringEnabled = true;
      await _ensureGpsStream();
      notifyListeners();
    } catch (e) {
      debugPrint('Restore background monitoring failed: $e');
    }
  }

  /// On app launch: show last known spot instantly, then request permission,
  /// read the precise current location and keep a light live stream while idle.
  Future<void> initInitialLocation() async {
    try {
      final pos = await _locationService.getLastKnownPosition();
      if (pos != null && _currentPosition == null) {
        _currentPosition = pos;
        notifyListeners();
      }
    } catch (_) {}

    try {
      final granted = await _locationService.requestLocationPermissionOnly();
      if (!granted) return;

      // Permission may have just been granted: start the monitor if enabled.
      if (_backgroundMonitoringEnabled) {
        unawaited(_ensureGpsStream().then((_) => notifyListeners()));
      }

      final current = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          timeLimit: Duration(seconds: 12),
        ),
      );
      if (!_isRecording) {
        _currentPosition = current;
        _hasLiveFix = true;
        _updateCourse(current);
        notifyListeners();
      }
    } catch (_) {}
  }

  /// Fetches a single fresh GPS position on demand (e.g. when tapping Recenter while idle)
  /// without keeping a continuous GPS stream running, saving battery when not recording.
  Future<Position?> refreshCurrentLocationOnce() async {
    if (_isRecording) return _currentPosition;
    try {
      final ok = await _locationService.hasPermissionWithoutPrompt();
      if (!ok) return _currentPosition;
      final pos = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          timeLimit: Duration(seconds: 6),
        ),
      );
      _currentPosition = pos;
      _hasLiveFix = true;
      _updateCourse(pos);
      notifyListeners();
      return pos;
    } catch (_) {
      return _currentPosition;
    }
  }

  // ---------------------------------------------------------------------------
  // Shared GPS stream
  // ---------------------------------------------------------------------------

  bool get _needsGpsStream => _isRecording || _isStarting || _backgroundMonitoringEnabled;

  /// Opens the shared service-backed GPS subscription if it is not open yet.
  /// Concurrent callers share one in-flight attempt (no duplicate listeners).
  Future<bool> _ensureGpsStream({bool allowPrompt = false}) {
    if (_positionSubscription != null) return Future<bool>.value(true);
    final pending = _gpsStreamOpening;
    if (pending != null) return pending;
    final opening = _openGpsStream(allowPrompt);
    _gpsStreamOpening = opening;
    opening.whenComplete(() {
      if (identical(_gpsStreamOpening, opening)) _gpsStreamOpening = null;
    });
    return opening;
  }

  Future<bool> _openGpsStream(bool allowPrompt) async {
    try {
      var ok = await _locationService.hasPermissionWithoutPrompt();
      if (!ok && allowPrompt) {
        ok = await _locationService.handleLocationPermission();
      }
      if (!ok) return false;
      if (_positionSubscription != null) return true;
      if (!_needsGpsStream) return false;

      _positionSubscription = _locationService
          .getPositionStream(distanceFilter: _recordingDistanceFilter)
          .listen(_onGpsFix, onError: _onGpsError);
      return true;
    } catch (e) {
      debugPrint('Opening GPS stream failed: $e');
      return false;
    }
  }

  /// Cancels the shared GPS subscription only when neither recording nor
  /// background monitoring needs it anymore.
  void _releaseGpsStreamIfUnneeded() {
    if (_needsGpsStream) return;
    final sub = _positionSubscription;
    _positionSubscription = null;
    sub?.cancel();
  }

  void _onGpsError(Object error) {
    debugPrint('GPS stream error: $error');
    if (error is PermissionDeniedException) {
      // The native stream never started; drop it so a later configure /
      // permission grant opens a fresh one.
      final sub = _positionSubscription;
      _positionSubscription = null;
      sub?.cancel();
      _hasLiveFix = false;
      notifyListeners();
    }
  }

  /// Routes every fix of the shared stream by the current state.
  void _onGpsFix(Position pos) {
    _lastFixTime = DateTime.now();

    if (_isStarting) {
      // Trip row is being written: buffer and replay once recording starts.
      _fixesDuringStart.add(pos);
      _currentPosition = pos;
      _hasLiveFix = true;
      _updateCourse(pos);
      return;
    }

    if (_isRecording) {
      if (_isPaused) {
        _currentPosition = pos;
        _hasLiveFix = true;
        _updateCourse(pos);
        notifyListeners();
        return;
      }
      _onNewPosition(pos);
      return;
    }

    if (_backgroundMonitoringEnabled) {
      _onMonitorFix(pos);
    }
  }

  void _onMonitorFix(Position pos) {
    _currentPosition = pos;
    _hasLiveFix = true;
    _updateCourse(pos);

    if (_isStopping) {
      notifyListeners();
      return;
    }

    if (_suppressAutoStart && !_updateAutoStartSuppression(pos)) {
      notifyListeners();
      return;
    }

    // The shared stream runs at the recording rate (~2s); monitoring only
    // needs a sample every couple of seconds.
    final now = DateTime.now();
    final last = _lastMonitorSampleTime;
    if (last != null && now.difference(last).inMilliseconds < 1800) return;
    _lastMonitorSampleTime = now;

    final res = _autoTripDetector.evaluate(AutoTripSample.fromPosition(pos));
    if (res.triggered) {
      _autoStartFromSamples(res.departureSamples);
    } else {
      notifyListeners();
    }
  }

  /// Returns true once auto-start suppression (after a manual stop) is lifted.
  bool _updateAutoStartSuppression(Position pos) {
    final now = DateTime.now();
    final maxUntil = _suppressUntilMax;
    final anchor = _suppressAnchor;
    final anchorTime = _suppressAnchorTime;
    if (maxUntil != null && now.isAfter(maxUntil)) {
      _clearAutoStartSuppression();
      return true;
    }
    if (anchor == null ||
        anchorTime == null ||
        LocationService.calculateDistance(
              anchor.latitude,
              anchor.longitude,
              pos.latitude,
              pos.longitude,
            ) >
            60.0) {
      _suppressAnchor = pos;
      _suppressAnchorTime = now;
      return false;
    }
    if (now.difference(anchorTime).inSeconds >= 90) {
      _clearAutoStartSuppression();
      return true;
    }
    return false;
  }

  void _clearAutoStartSuppression() {
    _suppressAutoStart = false;
    _suppressAnchor = null;
    _suppressAnchorTime = null;
    _suppressUntilMax = null;
    _autoTripDetector.reset();
  }

  void _startAutoStartSuppression() {
    _suppressAutoStart = true;
    _suppressAnchor = _currentPosition;
    _suppressAnchorTime = DateTime.now();
    _suppressUntilMax = DateTime.now().add(const Duration(minutes: 20));
  }

  /// Syncs background auto-tracking, home/pinned places, vehicle, and auto-stop settings.
  Future<void> configureBackgroundMonitoring({
    required bool enabled,
    required double minSpeedKmh,
    required int minRangeMeters,
    required bool autoStop,
    required int autoStopMins,
    required int distanceFilter,
    VehicleType? vehicleType,
    double? homeLat,
    double? homeLng,
    int homeRadiusMeters = 50,
    List<PinnedPlace>? pinnedPlaces,
    Map<String, List<TrackPoint>>? priorRoutes,
  }) async {
    _configuredByUi = true;
    autoStopWhenStationary = autoStop;
    autoStopMinutes = autoStopMins;
    _recordingDistanceFilter = distanceFilter;
    if (vehicleType != null && !_isRecording) {
      _currentVehicleType = vehicleType;
    }
    _autoTripDetector.updateThresholds(
      minSpeedKmh: minSpeedKmh,
      minRangeMeters: minRangeMeters,
    );
    setHomeConfig(lat: homeLat, lng: homeLng, radiusMeters: homeRadiusMeters);
    if (pinnedPlaces != null) {
      setPinnedPlaces(pinnedPlaces);
    }
    if (priorRoutes != null) {
      _cachedPriorRoutes = priorRoutes;
    }

    final wasEnabled = _backgroundMonitoringEnabled;
    _backgroundMonitoringEnabled = enabled;

    if (enabled) {
      if (!wasEnabled) {
        _autoTripDetector.reset();
        _lastMonitorSampleTime = null;
      }
      // Never prompts here (several configure calls fire at launch); the
      // Settings screen asks for permissions when the user enables the switch.
      await _ensureGpsStream();
      notifyListeners();
    } else if (wasEnabled) {
      _autoTripDetector.reset();
      _releaseGpsStreamIfUnneeded();
      notifyListeners();
    }
  }

  /// Retries starting background monitoring, e.g. right after the user granted
  /// location permission from the Settings screen. Never prompts.
  /// Returns true when the shared GPS stream is running.
  Future<bool> ensureBackgroundMonitoringRunning() async {
    if (!_backgroundMonitoringEnabled) return false;
    final ok = await _ensureGpsStream();
    notifyListeners();
    return ok;
  }

  void _updateCourse(Position pos) {
    // GPS course is only meaningful while actually moving (> ~3.6 km/h)
    if (pos.speed > 1.0 && pos.heading >= 0) {
      _courseHeading = pos.heading;
    }
  }

  bool _isFreshFix(Position pos) {
    final age = DateTime.now().difference(pos.timestamp);
    final accuracyOk = pos.accuracy > 0 && pos.accuracy <= _maxStartAccuracyMeters;
    return age.abs() <= _maxStartFixAge && accuracyOk;
  }

  /// Resolve start address: matching pinned place ("Nhà", "Công ty", ...), otherwise reverse geocode.
  void _resolveStartAddressLatLng(double lat, double lng) {
    final trip = _currentTrip;
    if (_startAddressResolved || trip == null) return;
    _startAddressResolved = true;

    final pinnedLabel = findMatchingPinnedPlaceLabel(lat, lng);
    if (pinnedLabel != null) {
      trip.startAddress = pinnedLabel;
      trip.title =
          'Xuất phát từ $pinnedLabel • ${DateFormat('dd/MM/yyyy HH:mm').format(trip.startTime)}';
      _dbService.updateTrip(trip).catchError((_) => 0);
      notifyListeners();
      return;
    }

    _goongService.reverseGeocode(lat, lng).then((addr) {
      // Apply only to the trip that requested it (a newer trip may exist now).
      if (addr == null || addr.isEmpty) return;
      if (trip.startAddress != null && trip.startAddress!.isNotEmpty) return;
      trip.startAddress = addr;
      _dbService.updateTrip(trip).catchError((_) => 0);
      if (identical(_currentTrip, trip)) notifyListeners();
    }).catchError((Object e) {
      debugPrint('Start address lookup failed: $e');
    });
  }

  void _resolveStartAddress(Position pos) {
    _resolveStartAddressLatLng(pos.latitude, pos.longitude);
  }

  void _resetRecordingCounters() {
    _currentPoints.clear();
    _currentWaypoints.clear();
    _currentDistanceMeters = 0.0;
    _currentNewDistanceMeters = 0.0;
    _currentSpeedKmh = 0.0;
    _maxSpeed = 0.0;
    _elapsedSeconds = 0;
    _isPaused = false;
    _isAutoStopping = false;
    _stayCandidateStartTime = null;
    _lastSignificantMovementTime = DateTime.now();
    _stayCandidatePosition = null;
    _stayRecordedForCurrentStop = false;
    _startAddressResolved = false;
    _nextStopVerifyAt = null;
    _isVerifyingStop = false;
  }

  /// Seeds the live "new km" tracker with prior history on a background
  /// isolate, then swaps it in and replays the points recorded meanwhile.
  Future<void> _seedExplorerInBackground(
    String tripId,
    Map<String, List<TrackPoint>>? priorRoutes,
  ) async {
    final placeholder = _liveExplorer;
    try {
      var routes = priorRoutes ?? _cachedPriorRoutes;
      if (routes.isEmpty) {
        routes = await _dbService.getAllExploredRoutes();
      }
      if (routes.isEmpty) return;
      final seeded = await LiveExplorationTracker.seededInBackground(routes, excludeTripId: tripId);
      if (_currentTrip?.id != tripId || !identical(_liveExplorer, placeholder)) return;
      for (final pt in _currentPoints) {
        seeded.addPoint(pt.latitude, pt.longitude);
      }
      _liveExplorer = seeded;
      _currentNewDistanceMeters = seeded.newMeters.clamp(0.0, _currentDistanceMeters);
      _currentTrip?.newDistance = _currentNewDistanceMeters;
      notifyListeners();
    } catch (e) {
      debugPrint('Seeding exploration history failed: $e');
    }
  }

  void _replayFixesDuringStart() {
    if (_fixesDuringStart.isEmpty) return;
    final fixes = List<Position>.from(_fixesDuringStart);
    _fixesDuringStart.clear();
    for (final f in fixes) {
      if (_isRecording && !_isPaused) _onNewPosition(f);
    }
  }

  /// Cleans up after a failed start so the provider is not left half-recording
  /// and background monitoring resumes.
  void _abortFailedStart(Trip trip, Object error) {
    debugPrint('Error starting trip: $error');
    _timer?.cancel();
    _timer = null;
    if (identical(_currentTrip, trip)) {
      _currentTrip = null;
      _currentPoints.clear();
      _currentWaypoints.clear();
      _liveExplorer = null;
      _currentDistanceMeters = 0.0;
      _currentNewDistanceMeters = 0.0;
      _elapsedSeconds = 0;
    }
    _isRecording = false;
    _isStarting = false;
    _isPaused = false;
    _fixesDuringStart.clear();
    _autoTripDetector.reset();
    // Best effort: remove a partially written trip row.
    _dbService.deleteTrip(trip.id).then((_) {}, onError: (_) {});
    if (_backgroundMonitoringEnabled) {
      unawaited(_ensureGpsStream());
    } else {
      _releaseGpsStreamIfUnneeded();
    }
    notifyListeners();
  }

  /// Automatically starts a trip from buffered departure samples detected in background standby.
  Future<void> _autoStartFromSamples(List<AutoTripSample> samples) async {
    if (_isStarting || _isRecording || _isStopping || samples.isEmpty) return;
    _isStarting = true;
    _fixesDuringStart.clear();

    final first = samples.first;
    final tripId = const Uuid().v4();
    final formattedDate = DateFormat('dd/MM/yyyy HH:mm').format(first.timestamp);

    final trip = Trip(
      id: tripId,
      title: 'Khám phá $formattedDate',
      startTime: first.timestamp,
      totalDistance: 0.0,
      durationSeconds: 0,
      maxSpeed: 0.0,
      avgSpeed: 0.0,
      pointCount: 0,
      isCompleted: false,
      vehicleType: _currentVehicleType,
      vehicleTypesUsed: [_currentVehicleType],
    );

    try {
      _currentTrip = trip;
      _resetRecordingCounters();
      _currentSpeedKmh = samples.last.speedMps > 0 ? samples.last.speedMps * 3.6 : 0.0;
      _elapsedSeconds = DateTime.now().difference(first.timestamp).inSeconds.clamp(0, 3600);

      // Unseeded tracker right away; prior history is seeded off the UI thread.
      final tracker = LiveExplorationTracker();
      _liveExplorer = tracker;

      // Backfill all departure samples so starting pin ("Nhà"/"Công ty") & initial leg are preserved
      final List<TrackPoint> batchPts = [];
      for (final s in samples) {
        if (s.speedMps > _maxSpeed) {
          _maxSpeed = s.speedMps;
        }
        if (batchPts.isNotEmpty) {
          final prev = batchPts.last;
          final dist = LocationService.calculateDistance(
            prev.latitude,
            prev.longitude,
            s.latitude,
            s.longitude,
          );
          if (dist >= 1.0 && dist < 500.0) {
            _currentDistanceMeters += dist;
          }
        }
        final tp = TrackPoint(
          tripId: tripId,
          latitude: s.latitude,
          longitude: s.longitude,
          altitude: s.altitude,
          speed: s.speedMps,
          accuracy: s.accuracyMeters,
          timestamp: s.timestamp,
          vehicleType: _currentVehicleType,
        );
        batchPts.add(tp);
        _currentPoints.add(tp);
        final rawNew = tracker.addPoint(s.latitude, s.longitude);
        _currentNewDistanceMeters = rawNew.clamp(0.0, _currentDistanceMeters);
      }

      trip.pointCount = _currentPoints.length;
      trip.totalDistance = _currentDistanceMeters;
      trip.newDistance = _currentNewDistanceMeters;
      trip.maxSpeed = _maxSpeed;
      trip.avgSpeed = avgSpeedKmh / 3.6;

      await _dbService.insertTrip(trip);
      await _dbService.insertTrackPointsBatch(batchPts);
      if (!identical(_currentTrip, trip)) {
        throw StateError('Trip replaced while auto-starting');
      }

      lastAutoStoppedMessage = null;
      lastAutoStartedMessage =
          'Đã tự động ghi hành trình mới khi bạn di chuyển nhanh phạm vi lớn!';
      _isRecording = true;
      _isStarting = false;
      _lastSignificantMovementTime = DateTime.now();

      _startRecordingTimer();
      _resolveStartAddressLatLng(first.latitude, first.longitude);
      unawaited(_seedExplorerInBackground(tripId, null));
      // Same shared stream keeps running: no foreground-service restart here.
      unawaited(_ensureGpsStream());
      _replayFixesDuringStart();
      notifyListeners();
    } catch (e) {
      _abortFailedStart(trip, e);
    }
  }

  void _startRecordingTimer() {
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!_isRecording || _isPaused) return;
      _elapsedSeconds++;
      _currentTrip?.durationSeconds = _elapsedSeconds;

      final now = DateTime.now();
      // No fix for a few seconds (stopped: distance filter suppresses fixes)
      // -> do not keep showing the last driving speed.
      final lastFix = _lastFixTime;
      if (_currentSpeedKmh > 0 && (lastFix == null || now.difference(lastFix).inSeconds >= 5)) {
        _currentSpeedKmh = 0.0;
      }

      // Also check stationary timeout here so auto-stop triggers reliably
      // even when the device is completely still and GPS stops emitting updates.
      if (autoStopWhenStationary && !_isAutoStopping && !_isStopping) {
        final refTime = _stayCandidateStartTime ?? _lastSignificantMovementTime;
        if (refTime != null) {
          final idleMins = now.difference(refTime).inMinutes;
          if (idleMins >= autoStopMinutes) {
            if (_hasFreshStationaryFix(now)) {
              _autoStopForStationaryDuration(idleMins);
              return;
            }
            // No recent fix: could be parked (no fixes because of the
            // distance filter) OR a tunnel / OEM GPS throttling mid-drive.
            // Confirm with a fresh fix before ending the trip.
            _verifyStationaryBeforeAutoStop(idleMins);
          }
        }
      }
      notifyListeners();
    });
  }

  /// Reference point of the current stop: stay candidate or last recorded point.
  ({double lat, double lng})? _stopReferencePoint() {
    final cand = _stayCandidatePosition;
    if (cand != null) return (lat: cand.latitude, lng: cand.longitude);
    if (_currentPoints.isNotEmpty) {
      final last = _currentPoints.last;
      return (lat: last.latitude, lng: last.longitude);
    }
    return null;
  }

  bool _isStationaryNearStop(Position fix) {
    if (fix.speed >= 1.5) return false;
    final ref = _stopReferencePoint();
    if (ref == null) return true;
    final d = LocationService.calculateDistance(ref.lat, ref.lng, fix.latitude, fix.longitude);
    return d <= 80.0;
  }

  bool _hasFreshStationaryFix(DateTime now) {
    final lastFix = _lastFixTime;
    final pos = _currentPosition;
    if (lastFix == null || pos == null) return false;
    if (now.difference(lastFix).inSeconds > 60) return false;
    return _isStationaryNearStop(pos);
  }

  Future<void> _verifyStationaryBeforeAutoStop(int idleMins) async {
    if (_isVerifyingStop) return;
    final now = DateTime.now();
    final nextAt = _nextStopVerifyAt;
    if (nextAt != null && now.isBefore(nextAt)) return;
    _isVerifyingStop = true;
    final trip = _currentTrip;

    Position? fix;
    try {
      fix = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          timeLimit: Duration(seconds: 25),
        ),
      );
    } catch (_) {}
    _isVerifyingStop = false;

    if (!_isRecording || _isPaused || _isStopping || _isAutoStopping || !identical(_currentTrip, trip)) {
      return;
    }

    if (fix == null) {
      _nextStopVerifyAt = DateTime.now().add(const Duration(seconds: 60));
      // Total GPS loss for a very long time (e.g. parked underground): end
      // the trip eventually instead of recording forever.
      final lastFix = _lastFixTime ?? trip?.startTime ?? DateTime.now();
      final giveUpMins = autoStopMinutes * 3 < 60 ? 60 : autoStopMinutes * 3;
      if (DateTime.now().difference(lastFix).inMinutes >= giveUpMins) {
        _autoStopForStationaryDuration(idleMins);
      }
      return;
    }

    if (fix.timestamp.isAfter(DateTime.now().subtract(const Duration(seconds: 90))) &&
        _isStationaryNearStop(fix)) {
      _autoStopForStationaryDuration(idleMins);
      return;
    }

    // Still moving / somewhere else: feed the fix so movement resets the timer.
    _nextStopVerifyAt = DateTime.now().add(const Duration(seconds: 60));
    _onGpsFix(fix);
  }

  void dismissAutoStartMessage() {
    lastAutoStartedMessage = null;
    notifyListeners();
  }

  /// Start a new journey recording instantly with zero delay
  Future<bool> startTracking({
    int distanceFilter = 5,
    bool autoStop = true,
    int autoStopMins = 15,
    double? homeLat,
    double? homeLng,
    int homeRadiusMeters = 50,
    VehicleType? vehicleType,
    Map<String, List<TrackPoint>>? priorRoutes,
  }) async {
    if (_isStarting || _isRecording) return false;
    _isStarting = true;
    _fixesDuringStart.clear();
    notifyListeners();

    Trip? trip;
    try {
      autoStopWhenStationary = autoStop;
      autoStopMinutes = autoStopMins;
      _recordingDistanceFilter = distanceFilter;
      if (vehicleType != null) {
        _currentVehicleType = vehicleType;
      }
      setHomeConfig(lat: homeLat, lng: homeLng, radiusMeters: homeRadiusMeters);
      if (priorRoutes != null) {
        _cachedPriorRoutes = priorRoutes;
      }

      // Fast permission check (< 2ms) without re-prompting if already granted
      bool hasPermission = await _locationService.hasPermissionWithoutPrompt();
      if (!hasPermission) {
        hasPermission = await _locationService.handleLocationPermission();
        if (!hasPermission) {
          _isStarting = false;
          notifyListeners();
          return false;
        }
      } else {
        // Request notification permission silently in background on Android 13+
        _locationService.requestNotificationPermissionAsync();
      }

      // Open the shared service-backed stream now, while the user is in the
      // app (no-op when background monitoring already keeps it open).
      await _ensureGpsStream();

      // INSTANT position resolution, but only from a FRESH and accurate fix:
      // a stale cached location (e.g. from yesterday) must not become the
      // first track point. Otherwise wait for the first live fix.
      Position? initial = _currentPosition;
      if (initial == null || !_isFreshFix(initial)) {
        final cached = await _locationService.getLastKnownPosition();
        if (cached != null && (initial == null || cached.timestamp.isAfter(initial.timestamp))) {
          initial = cached;
        }
      }
      if (initial != null && !_isFreshFix(initial)) initial = null;
      if (initial != null) _currentPosition = initial;

      final now = DateTime.now();
      final tripId = const Uuid().v4();
      final formattedDate = DateFormat('dd/MM/yyyy HH:mm').format(now);

      trip = Trip(
        id: tripId,
        title: 'Khám phá $formattedDate',
        startTime: now,
        totalDistance: 0.0,
        durationSeconds: 0,
        maxSpeed: 0.0,
        avgSpeed: 0.0,
        pointCount: 0,
        isCompleted: false,
        vehicleType: _currentVehicleType,
        vehicleTypesUsed: [_currentVehicleType],
      );

      _currentTrip = trip;
      _resetRecordingCounters();
      _liveExplorer = LiveExplorationTracker();
      lastAutoStoppedMessage = null;
      lastAutoStartedMessage = null;

      // Save initial trip to SQLite first (~2ms) so foreign key constraints are met
      await _dbService.insertTrip(trip);
      if (!identical(_currentTrip, trip)) {
        throw StateError('Trip replaced while starting');
      }

      _isRecording = true;
      _isStarting = false;
      _lastSignificantMovementTime = DateTime.now();

      // Start elapsed timer (also monitors stationary auto-stop) only once the
      // trip really exists.
      _startRecordingTimer();

      if (initial != null) {
        _addPointFromPosition(initial);
        _resolveStartAddress(initial);
      }

      unawaited(_seedExplorerInBackground(tripId, priorRoutes));
      _replayFixesDuringStart();

      notifyListeners();
      return true;
    } catch (e) {
      if (trip != null) {
        _abortFailedStart(trip, e);
      } else {
        debugPrint('Error starting tracking: $e');
        _isStarting = false;
        _isRecording = false;
        _fixesDuringStart.clear();
        if (_backgroundMonitoringEnabled) {
          unawaited(_ensureGpsStream());
        } else {
          _releaseGpsStreamIfUnneeded();
        }
        notifyListeners();
      }
      return false;
    }
  }

  void _onNewPosition(Position position) {
    _currentPosition = position;
    _hasLiveFix = true;
    _updateCourse(position);
    _resolveStartAddress(position);
    _currentSpeedKmh = position.speed > 0 ? (position.speed * 3.6) : 0.0;

    if (position.speed > _maxSpeed) {
      _maxSpeed = position.speed;
      _currentTrip?.maxSpeed = _maxSpeed;
    }

    bool addPoint = true;
    if (_currentPoints.isNotEmpty) {
      final lastPoint = _currentPoints.last;
      final dist = LocationService.calculateDistance(
        lastPoint.latitude,
        lastPoint.longitude,
        position.latitude,
        position.longitude,
      );

      // The shared stream uses a 5m native filter; honour a coarser user
      // setting (10m / 20m) here.
      if (dist < _recordingDistanceFilter) {
        addPoint = false;
      } else if (dist >= 1.0 && dist < 500.0) {
        // Filter out GPS jump noise (>500m in 2 seconds is likely an anomaly)
        _currentDistanceMeters += dist;
        _currentTrip?.totalDistance = _currentDistanceMeters;
      }
    }

    if (addPoint) {
      _addPointFromPosition(position);
    }

    // --- Automatic Stay/Stop Point Detection ---
    _checkStationaryStop(position);

    notifyListeners();
  }

  void _checkStationaryStop(Position position) {
    if (_currentTrip == null || !_isRecording) return;

    // 1.5 m/s (~5.4 km/h): stationary or slow indoor meandering
    final isStationary = position.speed < 1.5;

    if (isStationary) {
      if (_stayCandidateStartTime == null) {
        _stayCandidateStartTime = DateTime.now();
        _stayCandidatePosition = position;
        _stayRecordedForCurrentStop = false;
      } else if (_stayCandidatePosition != null) {
        final dist = LocationService.calculateDistance(
          _stayCandidatePosition!.latitude,
          _stayCandidatePosition!.longitude,
          position.latitude,
          position.longitude,
        );

        if (dist <= 40.0) {
          // Has stayed around the same spot (<= 40m)
          final duration = DateTime.now().difference(_stayCandidateStartTime!);
          // Stop threshold: 2 minutes
          if (duration.inSeconds >= 120 && !_stayRecordedForCurrentStop) {
            _recordAutoStayPoint(_stayCandidatePosition!, _stayCandidateStartTime!);
            _stayRecordedForCurrentStop = true;
          }

          // Auto-stop tracking when stationary too long (e.g. 15 minutes):
          // this fix is fresh and stationary near the stop point.
          if (autoStopWhenStationary &&
              !_isAutoStopping &&
              !_isStopping &&
              duration.inMinutes >= autoStopMinutes) {
            _autoStopForStationaryDuration(duration.inMinutes);
            return;
          }
        } else {
          // Moved to another spot (> 40m away)
          _stayCandidateStartTime = DateTime.now();
          _lastSignificantMovementTime = DateTime.now();
          _stayCandidatePosition = position;
          _stayRecordedForCurrentStop = false;
        }
      }
    } else {
      // Speed >= 1.5 m/s (~5.4 km/h)
      if (_stayCandidatePosition != null) {
        final dist = LocationService.calculateDistance(
          _stayCandidatePosition!.latitude,
          _stayCandidatePosition!.longitude,
          position.latitude,
          position.longitude,
        );
        if (dist > 45.0) {
          _stayCandidateStartTime = null;
          _stayCandidatePosition = null;
          _stayRecordedForCurrentStop = false;
          _lastSignificantMovementTime = DateTime.now();
        }
      } else {
        _lastSignificantMovementTime = DateTime.now();
      }
    }
  }

  Future<void> _recordAutoStayPoint(Position pos, DateTime arrivalTime) async {
    final trip = _currentTrip;
    if (trip == null) return;

    final stayPointId = const Uuid().v4();
    final now = DateTime.now();

    // Reverse geocode address asynchronously
    String? address;
    try {
      address = await _goongService.reverseGeocode(pos.latitude, pos.longitude);
    } catch (_) {}

    final stayPoint = StayPoint(
      id: stayPointId,
      // Captured before the reverse-geocode await: the trip may be stopped meanwhile.
      tripId: trip.id,
      latitude: pos.latitude,
      longitude: pos.longitude,
      arrivalTime: arrivalTime,
      departureTime: now,
      address: address ?? 'Toạ độ: ${pos.latitude.toStringAsFixed(4)}, ${pos.longitude.toStringAsFixed(4)}',
      status: 'pending',
    );

    _pendingStayPoints.add(stayPoint);
    try {
      await _dbService.insertStayPoint(stayPoint);
    } catch (e) {
      debugPrint('Saving stay point failed: $e');
    }
    notifyListeners();
  }

  Future<void> _autoStopForStationaryDuration(int minutes) async {
    if (_isAutoStopping || _isStopping) return;
    _isAutoStopping = true;
    lastAutoStoppedMessage =
        'Đã tự động kết thúc và lưu hành trình do bạn đã dừng lại hơn $minutes phút.';
    try {
      await stopTracking();
    } finally {
      _isAutoStopping = false;
    }
    onTripCompletedCallback?.call();
  }

  void dismissAutoStopMessage() {
    lastAutoStoppedMessage = null;
    notifyListeners();
  }

  /// Confirm a pending stay point into a verified Waypoint
  Future<void> confirmStayPoint(
    StayPoint stayPoint,
    String confirmedName, {
    String? note,
    double? latitude,
    double? longitude,
  }) async {
    stayPoint.status = 'confirmed';
    stayPoint.confirmedName = confirmedName;
    stayPoint.note = note;
    await _dbService.updateStayPoint(stayPoint);

    // Create a verified Waypoint
    final waypoint = Waypoint(
      id: const Uuid().v4(),
      tripId: stayPoint.tripId,
      name: confirmedName,
      note: note ?? stayPoint.address,
      latitude: latitude ?? stayPoint.latitude,
      longitude: longitude ?? stayPoint.longitude,
      timestamp: stayPoint.arrivalTime,
    );

    _currentWaypoints.add(waypoint);
    await _dbService.insertWaypoint(waypoint);

    _pendingStayPoints.removeWhere((p) => p.id == stayPoint.id);
    notifyListeners();
  }

  /// Reject / ignore an auto detected stay point
  Future<void> rejectStayPoint(StayPoint stayPoint) async {
    stayPoint.status = 'rejected';
    await _dbService.updateStayPoint(stayPoint);
    _pendingStayPoints.removeWhere((p) => p.id == stayPoint.id);
    notifyListeners();
  }

  /// Adjust location and confirm stay point
  Future<void> adjustStayPoint(StayPoint stayPoint, double newLat, double newLng, String newName, {String? note}) async {
    final waypoint = Waypoint(
      id: const Uuid().v4(),
      tripId: stayPoint.tripId,
      name: newName,
      note: note ?? 'Địa điểm đã điều chỉnh',
      latitude: newLat,
      longitude: newLng,
      timestamp: stayPoint.arrivalTime,
    );

    _currentWaypoints.add(waypoint);
    await _dbService.insertWaypoint(waypoint);

    stayPoint.status = 'confirmed';
    stayPoint.confirmedName = newName;
    await _dbService.updateStayPoint(stayPoint);

    _pendingStayPoints.removeWhere((p) => p.id == stayPoint.id);
    notifyListeners();
  }

  Future<void> _addPointFromPosition(Position pos) async {
    final trip = _currentTrip;
    if (trip == null) return;

    final point = TrackPoint(
      tripId: trip.id,
      latitude: pos.latitude,
      longitude: pos.longitude,
      altitude: pos.altitude,
      speed: pos.speed,
      accuracy: pos.accuracy,
      // Local wall-clock time of the fix (geolocator's Position.timestamp is UTC).
      timestamp: DateTime.now(),
      vehicleType: _currentVehicleType,
    );

    _currentPoints.add(point);
    if (_liveExplorer != null) {
      final rawNew = _liveExplorer!.addPoint(pos.latitude, pos.longitude);
      _currentNewDistanceMeters = rawNew.clamp(0.0, _currentDistanceMeters);
    }

    trip.pointCount = _currentPoints.length;
    trip.totalDistance = _currentDistanceMeters;
    trip.newDistance = _currentNewDistanceMeters;
    trip.avgSpeed = avgSpeedKmh / 3.6;

    // Persist point to SQLite
    try {
      await _dbService.insertTrackPoint(point);
      await _dbService.updateTrip(trip);
    } catch (e) {
      debugPrint('Saving track point failed: $e');
    }
  }

  /// Pause current tracking session
  void pauseTracking() {
    _isPaused = true;
    _currentSpeedKmh = 0.0;
    notifyListeners();
  }

  /// Resume paused session
  void resumeTracking() {
    _isPaused = false;
    // A long pause must not count as "stationary": otherwise auto-stop fires
    // on the very next tick after resuming.
    _lastSignificantMovementTime = DateTime.now();
    _stayCandidateStartTime = null;
    _stayCandidatePosition = null;
    _stayRecordedForCurrentStop = false;
    _nextStopVerifyAt = null;
    notifyListeners();
  }

  /// Add a custom waypoint (Check-in/POI) at selected or current location
  Future<Waypoint?> addWaypoint(
    String name, {
    String? note,
    double? latitude,
    double? longitude,
  }) async {
    if (_currentTrip == null) return null;
    final lat = latitude ?? _currentPosition?.latitude;
    final lng = longitude ?? _currentPosition?.longitude;
    if (lat == null || lng == null) return null;

    final waypoint = Waypoint(
      id: const Uuid().v4(),
      tripId: _currentTrip!.id,
      name: name,
      note: note,
      latitude: lat,
      longitude: lng,
      timestamp: DateTime.now(),
    );

    _currentWaypoints.add(waypoint);
    await _dbService.insertWaypoint(waypoint);
    notifyListeners();
    return waypoint;
  }

  /// Stop tracking, finalize trip and save to SQLite
  Future<Trip?> stopTracking() async {
    final completedTrip = _currentTrip;
    if (completedTrip == null || _isStopping || _isStarting || !_isRecording) return null;
    _isStopping = true;

    _timer?.cancel();
    _timer = null;
    _isRecording = false;
    _isPaused = false;
    _fixesDuringStart.clear();

    final endPos = _currentPosition;
    completedTrip.endTime = DateTime.now();
    completedTrip.isCompleted = true;
    completedTrip.totalDistance = _currentDistanceMeters;
    completedTrip.newDistance = _currentNewDistanceMeters.clamp(0.0, _currentDistanceMeters);
    completedTrip.durationSeconds = _elapsedSeconds;
    completedTrip.maxSpeed = _maxSpeed;
    completedTrip.avgSpeed = avgSpeedKmh / 3.6;
    completedTrip.pointCount = _currentPoints.length;
    completedTrip.points = List.from(_currentPoints);
    completedTrip.waypoints = List.from(_currentWaypoints);
    _liveExplorer = null;
    _currentSpeedKmh = 0.0;

    // Back to monitoring on the SAME shared stream (no foreground-service
    // restart). After a manual stop the user may still be driving: hold off
    // auto-start until they have been parked for a moment.
    _autoTripDetector.reset();
    _lastMonitorSampleTime = null;
    if (!_isAutoStopping) {
      _startAutoStartSuppression();
    }
    _releaseGpsStreamIfUnneeded();

    // Update the UI immediately (Stop button must not stay tappable).
    notifyListeners();

    try {
      // Persist completion first so a process kill during geocoding keeps it.
      try {
        await _dbService.updateTrip(completedTrip);
      } catch (e) {
        debugPrint('Saving completed trip failed: $e');
      }

      // Resolve end address: matching pinned place ("Nhà", "Công ty", ...), otherwise reverse geocode
      if (endPos != null) {
        final pinnedLabel = findMatchingPinnedPlaceLabel(endPos.latitude, endPos.longitude);
        String? endAddr = pinnedLabel;
        if (endAddr == null) {
          try {
            endAddr = await _goongService.reverseGeocode(endPos.latitude, endPos.longitude);
          } catch (_) {}
        }
        if (endAddr != null && endAddr.isNotEmpty) {
          completedTrip.endAddress = endAddr;
          try {
            await _dbService.updateTrip(completedTrip);
          } catch (e) {
            debugPrint('Saving end address failed: $e');
          }
        }
      }
    } finally {
      // Only clear the trip we completed: a new one may have started meanwhile.
      if (identical(_currentTrip, completedTrip)) {
        _currentTrip = null;
      }
      _isStopping = false;
      notifyListeners();
    }
    return completedTrip;
  }

  @override
  void dispose() {
    _timer?.cancel();
    _positionSubscription?.cancel();
    _positionSubscription = null;
    super.dispose();
  }
}
