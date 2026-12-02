import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:geolocator/geolocator.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:uuid/uuid.dart';
import '../models/group_ride.dart';
import '../models/vehicle_type.dart';
import '../services/group_crypto_service.dart';
import '../services/group_mqtt_service.dart';
import '../services/location_service.dart';

/// Separation warning entry for a member who drifted too far or lost GPS signal.
class SeparationWarning {
  final GroupMember member;
  final double? distanceMeters;
  final bool isSignalLost;

  const SeparationWarning({
    required this.member,
    this.distanceMeters,
    required this.isSignalLost,
  });
}

/// Manages the Group Ride (Đi Theo Đoàn) session:
/// - Host creates a 6-character room code; members join via 4G with E2EE AES-256.
/// - Publishes & receives real-time member locations, speed, and vehicle icons.
/// - Runs anti-separation watchdog & handles 1-tap SOS/Fuel/Rest/Wait alerts.
class GroupRideProvider with ChangeNotifier {
  final GroupMqttService _mqtt = GroupMqttService();
  final LocationService _locationService = LocationService();

  String _myMemberId = const Uuid().v4();
  String _myDisplayName = 'Phượt thủ';
  String _myPhoneNumber = '';
  VehicleType _myVehicleType = VehicleType.motorbike;
  int _myColorValue = kVehicleColors.first.toARGB32();

  bool _isInGroup = false;
  bool _isHost = false;
  bool _isConnecting = false;
  bool _isConnected = false;
  String _roomCode = '';
  double _separationAlertMeters = 1500.0;
  String? _lastError;
  String? _hostName;

  double? _lastMyLat;
  double? _lastMyLng;
  double _lastMySpeedKmh = 0.0;
  double? _lastMyHeading;
  DateTime? _lastPublishTime;

  final Map<String, GroupMember> _members = {};
  final List<GroupAlert> _recentAlerts = [];
  GroupAlert? _activeAlertBanner;
  List<SeparationWarning> _separationWarnings = [];
  final Map<String, DateTime> _lastSeparationBuzzAt = {};

  StreamSubscription<GroupMember>? _memberSub;
  StreamSubscription<String>? _memberLeftSub;
  StreamSubscription<GroupAlert>? _alertSub;
  StreamSubscription<GroupRoomConfig>? _cfgSub;
  StreamSubscription<bool>? _connSub;
  StreamSubscription<Position>? _standaloneGpsSub;
  Timer? _watchdogTimer;

  // Getters
  String get myMemberId => _myMemberId;
  String get myDisplayName => _myDisplayName;
  String get myPhoneNumber => _myPhoneNumber;
  bool get isInGroup => _isInGroup;
  bool get isHost => _isHost;
  bool get isConnecting => _isConnecting;
  bool get isConnected => _isConnected;
  String get roomCode => _roomCode;
  double get separationAlertMeters => _separationAlertMeters;
  String? get lastError => _lastError;
  String? get hostName => _hostName;
  String get activeBrokerHost => _mqtt.activeHost;

  List<GroupMember> get allMembers {
    final list = _members.values.toList();
    list.sort((a, b) {
      if (a.isHost != b.isHost) return a.isHost ? -1 : 1;
      if (a.memberId == _myMemberId) return -1;
      if (b.memberId == _myMemberId) return 1;
      return a.displayName.compareTo(b.displayName);
    });
    return list;
  }

  /// Other members (excluding self) that have a valid GPS fix to render on the map.
  List<GroupMember> get otherMembersOnMap {
    return _members.values
        .where((m) => m.memberId != _myMemberId && m.hasValidLocation)
        .toList();
  }

  int get memberCount => _members.isEmpty ? (_isInGroup ? 1 : 0) : _members.length;
  List<GroupAlert> get recentAlerts => List.unmodifiable(_recentAlerts);
  GroupAlert? get activeAlertBanner => _activeAlertBanner;
  List<SeparationWarning> get separationWarnings => List.unmodifiable(_separationWarnings);

  GroupRideProvider() {
    _loadProfile();
    _bindMqttStreams();
  }

  Future<void> _loadProfile() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final savedId = prefs.getString('group_member_id');
      if (savedId != null && savedId.isNotEmpty) {
        _myMemberId = savedId;
      } else {
        await prefs.setString('group_member_id', _myMemberId);
      }
      _myDisplayName = prefs.getString('group_display_name') ?? _myDisplayName;
      _myPhoneNumber = prefs.getString('group_phone_number') ?? '';
      _separationAlertMeters = prefs.getDouble('group_separation_meters') ?? 1500.0;
      notifyListeners();
    } catch (_) {}
  }

  Future<void> _saveProfile(String displayName, String phone) async {
    _myDisplayName = displayName.trim().isEmpty ? 'Phượt thủ' : displayName.trim();
    _myPhoneNumber = phone.trim();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('group_display_name', _myDisplayName);
      await prefs.setString('group_phone_number', _myPhoneNumber);
    } catch (_) {}
  }

  void _bindMqttStreams() {
    _memberSub = _mqtt.onMemberUpdated.listen((member) {
      if (!_isInGroup) return;
      _members[member.memberId] = member;
      if (member.isHost) {
        _hostName = member.displayName;
      }
      _evaluateSeparations(triggerFeedback: false);
      notifyListeners();
    });

    _memberLeftSub = _mqtt.onMemberLeft.listen((memberId) {
      if (_members.remove(memberId) != null) {
        _evaluateSeparations(triggerFeedback: false);
        notifyListeners();
      }
    });

    _alertSub = _mqtt.onAlertReceived.listen((alert) {
      if (!_isInGroup) return;
      // Ignore duplicate alerts or stale alerts older than 5 minutes
      if (_recentAlerts.any((a) => a.id == alert.id)) return;
      if (DateTime.now().difference(alert.timestamp).inMinutes > 5) return;

      _recentAlerts.insert(0, alert);
      if (_recentAlerts.length > 30) {
        _recentAlerts.removeLast();
      }

      if (alert.senderId != _myMemberId) {
        _activeAlertBanner = alert;
        _triggerUrgentFeedback(urgent: alert.type.isUrgent);
      }
      notifyListeners();
    });

    _cfgSub = _mqtt.onRoomConfigUpdated.listen((cfg) {
      if (!_isInGroup) return;
      if (cfg.disbanded && !_isHost) {
        _lastError = 'Trưởng đoàn ${cfg.hostName} đã giải tán đoàn.';
        leaveOrDisbandGroup(silent: true);
        return;
      }
      _separationAlertMeters = cfg.separationAlertMeters;
      _hostName = cfg.hostName;
      _evaluateSeparations(triggerFeedback: false);
      notifyListeners();
    });

    _connSub = _mqtt.onConnectionChanged.listen((connected) {
      _isConnected = connected;
      if (connected && _isInGroup) {
        // Re-announce our latest position right after reconnect
        _publishCurrentState(force: true);
      }
      notifyListeners();
    });
  }

  /// Creates a new convoy room as Host.
  Future<bool> createGroup({
    required String displayName,
    String phoneNumber = '',
    required VehicleType vehicleType,
    required Color vehicleColor,
    required MqttBrokerConfig brokerConfig,
    double separationAlertMeters = 1500.0,
    double? initialLat,
    double? initialLng,
  }) async {
    final code = GroupCryptoService.generateRoomCode();
    return _startSession(
      roomCode: code,
      asHost: true,
      displayName: displayName,
      phoneNumber: phoneNumber,
      vehicleType: vehicleType,
      vehicleColor: vehicleColor,
      brokerConfig: brokerConfig,
      separationAlertMeters: separationAlertMeters,
      initialLat: initialLat,
      initialLng: initialLng,
    );
  }

  /// Joins an existing convoy room using its 6-character code.
  Future<bool> joinGroup({
    required String roomCode,
    required String displayName,
    String phoneNumber = '',
    required VehicleType vehicleType,
    required Color vehicleColor,
    required MqttBrokerConfig brokerConfig,
    double? initialLat,
    double? initialLng,
  }) async {
    final normalized = GroupCryptoService.normalizeRoomCode(roomCode);
    if (normalized.length < 4) {
      _lastError = 'Mã phòng đoàn cần ít nhất 4 ký tự.';
      notifyListeners();
      return false;
    }
    return _startSession(
      roomCode: normalized,
      asHost: false,
      displayName: displayName,
      phoneNumber: phoneNumber,
      vehicleType: vehicleType,
      vehicleColor: vehicleColor,
      brokerConfig: brokerConfig,
      separationAlertMeters: _separationAlertMeters,
      initialLat: initialLat,
      initialLng: initialLng,
    );
  }

  Future<bool> _startSession({
    required String roomCode,
    required bool asHost,
    required String displayName,
    required String phoneNumber,
    required VehicleType vehicleType,
    required Color vehicleColor,
    required MqttBrokerConfig brokerConfig,
    required double separationAlertMeters,
    double? initialLat,
    double? initialLng,
  }) async {
    await _saveProfile(displayName, phoneNumber);
    _myVehicleType = vehicleType;
    _myColorValue = vehicleColor.toARGB32();
    _separationAlertMeters = separationAlertMeters;

    _isConnecting = true;
    _lastError = null;
    notifyListeners();

    final ok = await _mqtt.connect(
      roomCode: roomCode,
      memberId: _myMemberId,
      brokerConfig: brokerConfig,
    );

    if (!ok) {
      _isConnecting = false;
      _isConnected = false;
      final detail = _mqtt.lastError;
      _lastError =
          'Không thể kết nối máy chủ MQTT. Kiểm tra lại kết nối Wi-Fi / 4G hoặc cấu hình Broker trong Cài đặt.'
          '${detail != null && detail.isNotEmpty ? "\n($detail)" : ""}';
      notifyListeners();
      return false;
    }

    _isInGroup = true;
    _isHost = asHost;
    _isConnecting = false;
    _isConnected = true;
    _roomCode = roomCode;
    _hostName = asHost ? _myDisplayName : null;
    _members.clear();
    _recentAlerts.clear();
    _activeAlertBanner = null;
    _separationWarnings = [];
    _lastSeparationBuzzAt.clear();

    if (initialLat != null && initialLng != null) {
      _lastMyLat = initialLat;
      _lastMyLng = initialLng;
    }

    if (asHost) {
      _mqtt.publishRoomConfig(GroupRoomConfig(
        roomCode: roomCode,
        hostId: _myMemberId,
        hostName: _myDisplayName,
        separationAlertMeters: separationAlertMeters,
        updatedAt: DateTime.now(),
      ));
    }

    _publishCurrentState(force: true);
    _startStandaloneGpsIfNeeded();
    _startWatchdog();
    notifyListeners();
    return true;
  }

  /// Feeds updated GPS telemetry from TrackingProvider (when recording) or standalone GPS.
  void updateMyLocation({
    required double lat,
    required double lng,
    double speedKmh = 0.0,
    double? heading,
    VehicleType? vehicleType,
    Color? vehicleColor,
  }) {
    if (vehicleType != null) _myVehicleType = vehicleType;
    if (vehicleColor != null) _myColorValue = vehicleColor.toARGB32();

    final prevLat = _lastMyLat;
    final prevLng = _lastMyLng;
    _lastMyLat = lat;
    _lastMyLng = lng;
    _lastMySpeedKmh = speedKmh;
    if (heading != null) _lastMyHeading = heading;

    if (!_isInGroup) return;

    final now = DateTime.now();
    final elapsedMs = _lastPublishTime == null
        ? 999999
        : now.difference(_lastPublishTime!).inMilliseconds;
    final movedMeters = (prevLat != null && prevLng != null)
        ? LocationService.calculateDistance(prevLat, prevLng, lat, lng)
        : 999.0;

    // Throttle to save 4G data: publish every >= 2.5s or >= 25m displacement
    if (elapsedMs >= 2500 || movedMeters >= 25.0) {
      _publishCurrentState(force: false);
    }
  }

  void _publishCurrentState({required bool force}) {
    if (!_isInGroup) return;
    final now = DateTime.now();
    if (!force && _lastPublishTime != null && now.difference(_lastPublishTime!).inMilliseconds < 2000) {
      return;
    }

    final me = GroupMember(
      memberId: _myMemberId,
      displayName: _myDisplayName,
      phoneNumber: _myPhoneNumber.isEmpty ? null : _myPhoneNumber,
      isHost: _isHost,
      vehicleType: _myVehicleType,
      colorValue: _myColorValue,
      latitude: _lastMyLat ?? 0.0,
      longitude: _lastMyLng ?? 0.0,
      speedKmh: _lastMySpeedKmh,
      heading: _lastMyHeading,
      lastUpdated: now,
    );

    _members[_myMemberId] = me;
    _lastPublishTime = now;
    _mqtt.publishMember(me);
    _evaluateSeparations(triggerFeedback: false);
    notifyListeners();
  }

  /// Sends a 1-tap quick alert (SOS, Fuel, Rest, Wait) to the entire convoy.
  void sendAlert(GroupAlertType type, {String? note}) {
    if (!_isInGroup) return;
    final alert = GroupAlert(
      id: const Uuid().v4(),
      senderId: _myMemberId,
      senderName: _myDisplayName,
      senderPhone: _myPhoneNumber.isEmpty ? null : _myPhoneNumber,
      type: type,
      note: note,
      latitude: _lastMyLat ?? 0.0,
      longitude: _lastMyLng ?? 0.0,
      timestamp: DateTime.now(),
    );
    _recentAlerts.insert(0, alert);
    if (_recentAlerts.length > 30) _recentAlerts.removeLast();
    _mqtt.publishAlert(alert);
    HapticFeedback.mediumImpact();
    notifyListeners();
  }

  void dismissAlertBanner() {
    _activeAlertBanner = null;
    notifyListeners();
  }

  /// Host updates the maximum allowed separation distance for the convoy.
  Future<void> updateSeparationThreshold(double meters) async {
    _separationAlertMeters = meters.clamp(300.0, 20000.0);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setDouble('group_separation_meters', _separationAlertMeters);
    } catch (_) {}

    if (_isInGroup && _isHost) {
      _mqtt.publishRoomConfig(GroupRoomConfig(
        roomCode: _roomCode,
        hostId: _myMemberId,
        hostName: _myDisplayName,
        separationAlertMeters: _separationAlertMeters,
        updatedAt: DateTime.now(),
      ));
    }
    _evaluateSeparations(triggerFeedback: false);
    notifyListeners();
  }

  /// Distance in meters from self (or from Host) to a given member.
  double? distanceToMemberMeters(GroupMember member) {
    if (!member.hasValidLocation) return null;
    if (_lastMyLat == null || _lastMyLng == null) return null;
    return LocationService.calculateDistance(
      _lastMyLat!,
      _lastMyLng!,
      member.latitude,
      member.longitude,
    );
  }

  /// Opens the phone dialer to call a convoy member in 1 tap.
  Future<void> callMember(String phoneNumber) async {
    final cleaned = phoneNumber.replaceAll(RegExp(r'[^0-9+]'), '');
    if (cleaned.isEmpty) return;
    final uri = Uri(scheme: 'tel', path: cleaned);
    try {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {}
  }

  /// Leaves the group (or disbands it for everyone if Host) and clears broker RAM.
  Future<void> leaveOrDisbandGroup({bool silent = false}) async {
    if (_isInGroup) {
      if (_isHost && !silent) {
        _mqtt.publishRoomConfig(GroupRoomConfig(
          roomCode: _roomCode,
          hostId: _myMemberId,
          hostName: _myDisplayName,
          separationAlertMeters: _separationAlertMeters,
          disbanded: true,
          updatedAt: DateTime.now(),
        ));
        // Brief pause so members receive the disband signal before clearing retained cfg
        await Future.delayed(const Duration(milliseconds: 250));
        _mqtt.clearRoomConfig();
      }
      _mqtt.clearMemberPresence(_myMemberId);
      await Future.delayed(const Duration(milliseconds: 120));
    }

    await _standaloneGpsSub?.cancel();
    _standaloneGpsSub = null;
    _watchdogTimer?.cancel();
    _watchdogTimer = null;
    await _mqtt.disconnect();

    _isInGroup = false;
    _isHost = false;
    _isConnecting = false;
    _isConnected = false;
    _roomCode = '';
    _members.clear();
    _activeAlertBanner = null;
    _separationWarnings = [];
    _lastSeparationBuzzAt.clear();
    notifyListeners();
  }

  Future<void> _startStandaloneGpsIfNeeded() async {
    await _standaloneGpsSub?.cancel();
    try {
      final hasPerm = await _locationService.handleLocationPermission();
      if (!hasPerm) return;

      // Immediately fetch a quick fix so teammates see us right away
      final quick = await _locationService.getCurrentPosition();
      if (quick != null && _isInGroup) {
        updateMyLocation(
          lat: quick.latitude,
          lng: quick.longitude,
          speedKmh: (quick.speed < 0 ? 0.0 : quick.speed) * 3.6,
          heading: quick.heading >= 0 ? quick.heading : null,
        );
      }

      _standaloneGpsSub = _locationService.getIdlePositionStream(distanceFilter: 8).listen(
        (pos) {
          if (!_isInGroup) return;
          updateMyLocation(
            lat: pos.latitude,
            lng: pos.longitude,
            speedKmh: (pos.speed < 0 ? 0.0 : pos.speed) * 3.6,
            heading: pos.heading >= 0 ? pos.heading : null,
          );
        },
        onError: (_) {},
      );
    } catch (_) {}
  }

  void _startWatchdog() {
    _watchdogTimer?.cancel();
    _watchdogTimer = Timer.periodic(const Duration(seconds: 10), (_) {
      if (!_isInGroup) return;
      // Heartbeat publish every 25s even when stationary so teammates know our signal is alive
      if (_lastPublishTime == null ||
          DateTime.now().difference(_lastPublishTime!).inSeconds >= 25) {
        _publishCurrentState(force: true);
      }
      _evaluateSeparations(triggerFeedback: true);
      notifyListeners();
    });
  }

  void _evaluateSeparations({required bool triggerFeedback}) {
    if (!_isInGroup) {
      _separationWarnings = [];
      return;
    }

    // Reference anchor is the Host (if online with GPS), else self
    GroupMember? anchor;
    for (final m in _members.values) {
      if (m.isHost && m.hasValidLocation) {
        anchor = m;
        break;
      }
    }
    final double? refLat = anchor?.latitude ?? _lastMyLat;
    final double? refLng = anchor?.longitude ?? _lastMyLng;
    final now = DateTime.now();

    final warnings = <SeparationWarning>[];
    bool shouldBuzz = false;

    for (final m in _members.values) {
      if (m.memberId == _myMemberId) continue;

      final lost = !m.isSignalFresh(now);
      double? dist;
      if (refLat != null && refLng != null && m.hasValidLocation) {
        dist = LocationService.calculateDistance(refLat, refLng, m.latitude, m.longitude);
      }
      final tooFar = dist != null && dist > _separationAlertMeters;

      if (lost || tooFar) {
        warnings.add(SeparationWarning(
          member: m,
          distanceMeters: dist,
          isSignalLost: lost,
        ));
        if (triggerFeedback) {
          final lastBuzz = _lastSeparationBuzzAt[m.memberId];
          if (lastBuzz == null || now.difference(lastBuzz).inSeconds >= 45) {
            _lastSeparationBuzzAt[m.memberId] = now;
            shouldBuzz = true;
          }
        }
      }
    }

    _separationWarnings = warnings;
    if (shouldBuzz) {
      _triggerUrgentFeedback(urgent: true);
    }
  }

  void _triggerUrgentFeedback({required bool urgent}) {
    try {
      if (urgent) {
        HapticFeedback.heavyImpact();
        SystemSound.play(SystemSoundType.alert);
      } else {
        HapticFeedback.mediumImpact();
      }
    } catch (_) {}
  }

  @override
  void dispose() {
    _standaloneGpsSub?.cancel();
    _watchdogTimer?.cancel();
    _memberSub?.cancel();
    _memberLeftSub?.cancel();
    _alertSub?.cancel();
    _cfgSub?.cancel();
    _connSub?.cancel();
    _mqtt.dispose();
    super.dispose();
  }
}
