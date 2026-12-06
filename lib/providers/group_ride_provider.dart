import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:geolocator/geolocator.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:uuid/uuid.dart';
import '../models/group_ride.dart';
import '../models/vehicle_type.dart';
import '../services/group_crypto_service.dart';
import '../services/group_https_relay_service.dart';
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
  static const MethodChannel _audioChannel = MethodChannel('trluc.top/group_audio');
  static const MethodChannel _overlayChannel = MethodChannel('trluc.top/group_overlay');

  final GroupMqttService _mqtt = GroupMqttService();
  final GroupHttpsRelayService _httpsRelay = GroupHttpsRelayService();
  final LocationService _locationService = LocationService();

  bool _useCustomMqtt = false;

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
  int? _lastBatteryPercent;
  DateTime? _lastPublishTime;

  final Map<String, GroupMember> _members = {};
  final List<GroupAlert> _recentAlerts = [];
  final List<GroupVoiceMessage> _recentVoices = [];
  GroupPlannedRoute? _plannedRoute;
  GroupAlert? _activeAlertBanner;
  List<SeparationWarning> _separationWarnings = [];
  final Map<String, DateTime> _lastSeparationBuzzAt = {};

  bool _isRecordingPtt = false;
  bool _isPlayingPtt = false;
  bool _autoPlayVoice = true;
  bool _bubbleEnabled = true;
  bool _hasOverlayPermission = false;
  String? _activeSpeakerName;

  final List<StreamSubscription<dynamic>> _transportSubs = [];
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
  String get activeBrokerHost => _useCustomMqtt ? _mqtt.activeHost : _httpsRelay.activeHost;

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
  List<GroupVoiceMessage> get recentVoices => List.unmodifiable(_recentVoices);
  GroupPlannedRoute? get plannedRoute => _plannedRoute;
  GroupAlert? get activeAlertBanner => _activeAlertBanner;
  List<SeparationWarning> get separationWarnings => List.unmodifiable(_separationWarnings);
  bool get isRecordingPtt => _isRecordingPtt;
  bool get isPlayingPtt => _isPlayingPtt;
  bool get autoPlayVoice => _autoPlayVoice;
  bool get bubbleEnabled => _bubbleEnabled;
  bool get hasOverlayPermission => _hasOverlayPermission;
  String? get activeSpeakerName => _activeSpeakerName;

  GroupRideProvider() {
    _loadProfile();
    _bindMqttStreams();
    _audioChannel.setMethodCallHandler(_handleAudioChannelCall);
    _overlayChannel.setMethodCallHandler(_handleOverlayChannelCall);
  }

  Future<dynamic> _handleOverlayChannelCall(MethodCall call) async {
    if (call.method == 'onOverlayAction') {
      final args = call.arguments;
      if (args is Map) {
        final action = args['action']?.toString();
        final arg = args['arg']?.toString();
        if (action == 'sendAlert' && arg != null) {
          final type = GroupAlertType.values.firstWhere(
            (e) => e.name == arg,
            orElse: () => GroupAlertType.wait,
          );
          sendAlert(type);
        } else if (action == 'togglePtt') {
          await togglePushToTalk();
        } else if (action == 'hideBubble') {
          await setBubbleEnabled(false);
        }
      }
    } else if (call.method == 'onOverlayPermissionChanged') {
      final granted = call.arguments == true;
      if (_hasOverlayPermission != granted) {
        _hasOverlayPermission = granted;
        if (_isInGroup) {
          _syncOverlayState();
        }
        notifyListeners();
      }
    }
    return null;
  }

  Future<dynamic> _handleAudioChannelCall(MethodCall call) async {
    if (call.method == 'onPttAutoStopped') {
      if (!_isRecordingPtt) return null;
      _isRecordingPtt = false;
      _syncOverlayState();
      final args = call.arguments;
      if (args is Map) {
        final rawBytes = args['bytes'];
        final durationMs = (args['durationMs'] as num?)?.toInt() ?? 0;
        if (rawBytes is Uint8List && rawBytes.isNotEmpty) {
          _broadcastVoiceBytes(rawBytes, durationMs);
          return null;
        }
      }
      notifyListeners();
    }
    return null;
  }

  void _broadcastVoiceBytes(Uint8List rawBytes, int durationMs) {
    final voice = GroupVoiceMessage(
      id: const Uuid().v4(),
      senderId: _myMemberId,
      senderName: _myDisplayName,
      audioBase64: base64Encode(rawBytes),
      durationMs: durationMs,
      timestamp: DateTime.now(),
    );

    _recentVoices.insert(0, voice);
    if (_recentVoices.length > 20) _recentVoices.removeLast();

    if (_useCustomMqtt) {
      _mqtt.publishVoiceMessage(voice);
    } else {
      _httpsRelay.publishVoiceMessage(voice);
    }
    HapticFeedback.lightImpact();
    notifyListeners();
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
      _bubbleEnabled = prefs.getBool('group_bubble_enabled') ?? true;
      await checkOverlayPermission();
      notifyListeners();
    } catch (_) {}
  }

  Future<bool> checkOverlayPermission() async {
    try {
      _hasOverlayPermission =
          await _overlayChannel.invokeMethod<bool>('hasOverlayPermission') ?? false;
    } catch (_) {
      _hasOverlayPermission = false;
    }
    return _hasOverlayPermission;
  }

  Future<void> requestOverlayPermission() async {
    try {
      await _overlayChannel.invokeMethod('requestOverlayPermission');
    } catch (_) {}
  }

  Future<void> setBubbleEnabled(bool enabled) async {
    _bubbleEnabled = enabled;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('group_bubble_enabled', enabled);
    } catch (_) {}
    if (_isInGroup) {
      if (enabled) {
        await checkOverlayPermission();
      }
      _syncOverlayState();
    }
    notifyListeners();
  }

  Map<String, dynamic> _buildOverlayPayload() {
    final alertsPayload = _recentAlerts.take(15).map((a) {
      final hh = a.timestamp.hour.toString().padLeft(2, '0');
      final mm = a.timestamp.minute.toString().padLeft(2, '0');
      return <String, String>{
        'emoji': a.type.emoji,
        'sender': a.senderName,
        'title': a.type.label,
        'msg': a.note ?? '',
        'time': '$hh:$mm',
        'urgent': a.type.isUrgent ? '1' : '0',
      };
    }).toList();
    return {
      'roomCode': _roomCode,
      'showBubble': _bubbleEnabled,
      'pttRecording': _isRecordingPtt,
      'alerts': alertsPayload,
    };
  }

  Future<void> _startOverlayService() async {
    await checkOverlayPermission();
    try {
      await _overlayChannel.invokeMethod('startOverlayService', _buildOverlayPayload());
    } catch (_) {}
  }

  void _syncOverlayState() {
    if (!_isInGroup) return;
    _overlayChannel.invokeMethod('updateOverlayState', _buildOverlayPayload()).catchError((_) {});
  }

  Future<void> _stopOverlayService() async {
    try {
      await _overlayChannel.invokeMethod('stopOverlayService');
    } catch (_) {}
  }

  void _showOverlayHeadsUp(String title, String body, {bool urgent = false}) {
    if (!_isInGroup || !_bubbleEnabled) return;
    _overlayChannel.invokeMethod('showHeadsUp', {
      'title': title,
      'body': body,
      'urgent': urgent,
    }).catchError((_) {});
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
    for (final sub in _transportSubs) {
      sub.cancel();
    }
    _transportSubs.clear();

    _transportSubs.addAll([
      _mqtt.onMemberUpdated.listen(_onMemberEvent),
      _httpsRelay.onMemberUpdated.listen(_onMemberEvent),
      _mqtt.onMemberLeft.listen(_onMemberLeftEvent),
      _httpsRelay.onMemberLeft.listen(_onMemberLeftEvent),
      _mqtt.onAlertReceived.listen(_onAlertEvent),
      _httpsRelay.onAlertReceived.listen(_onAlertEvent),
      _mqtt.onVoiceReceived.listen(_onVoiceEvent),
      _httpsRelay.onVoiceReceived.listen(_onVoiceEvent),
      _mqtt.onRouteUpdated.listen(_onRouteEvent),
      _httpsRelay.onRouteUpdated.listen(_onRouteEvent),
      _mqtt.onRoomConfigUpdated.listen(_onConfigEvent),
      _httpsRelay.onRoomConfigUpdated.listen(_onConfigEvent),
      _mqtt.onConnectionChanged.listen(_onConnEvent),
      _httpsRelay.onConnectionChanged.listen(_onConnEvent),
    ]);
  }

  void _onMemberEvent(GroupMember member) {
    if (!_isInGroup) return;
    final isNewMember =
        member.memberId != _myMemberId && !_members.containsKey(member.memberId);
    _members[member.memberId] = member;
    if (member.isHost) {
      _hostName = member.displayName;
    }
    // Automatically sync the active convoy route when a new teammate joins.
    if (isNewMember && _isHost && _plannedRoute != null) {
      if (_useCustomMqtt) {
        _mqtt.publishPlannedRoute(_plannedRoute!);
      } else {
        _httpsRelay.publishPlannedRoute(_plannedRoute!);
      }
    }
    _evaluateSeparations(triggerFeedback: false);
    notifyListeners();
  }

  void _onMemberLeftEvent(String memberId) {
    if (_members.remove(memberId) != null) {
      _evaluateSeparations(triggerFeedback: false);
      notifyListeners();
    }
  }

  static String buildAlertSpeechText(GroupAlert alert) {
    final name = alert.senderName.trim().isEmpty ? 'Thành viên' : alert.senderName.trim();
    final extra = (alert.note != null && alert.note!.trim().isNotEmpty)
        ? ' ${alert.note!.trim()}.'
        : '';
    switch (alert.type) {
      case GroupAlertType.sos:
        return 'Cảnh báo khẩn cấp! Thành viên $name vừa phát cảnh báo S Ô S.$extra';
      case GroupAlertType.fuel:
        return 'Thành viên $name vừa gửi yêu cầu đổ xăng.$extra';
      case GroupAlertType.rest:
        return 'Thành viên $name vừa gửi yêu cầu dừng nghỉ.$extra';
      case GroupAlertType.wait:
        return 'Thành viên $name đang báo đợi đoàn.$extra';
    }
  }

  void _onAlertEvent(GroupAlert alert) {
    if (!_isInGroup) return;
    if (_recentAlerts.any((a) => a.id == alert.id)) return;
    if (DateTime.now().difference(alert.timestamp).inMinutes > 5) return;

    _recentAlerts.insert(0, alert);
    if (_recentAlerts.length > 30) {
      _recentAlerts.removeLast();
    }

    if (alert.senderId != _myMemberId) {
      _activeAlertBanner = alert;
      _triggerUrgentFeedback(urgent: alert.type.isUrgent);
      _audioChannel
          .invokeMethod('playAlertTone', {
            'urgent': alert.type.isUrgent,
            'speechText': buildAlertSpeechText(alert),
          })
          .catchError((_) {});
      _showOverlayHeadsUp(
        '${alert.type.emoji} ${alert.senderName}',
        alert.note?.isNotEmpty == true ? '${alert.type.label}: ${alert.note}' : alert.type.label,
        urgent: alert.type.isUrgent,
      );
    }
    _syncOverlayState();
    notifyListeners();
  }

  void _onVoiceEvent(GroupVoiceMessage voice) {
    if (!_isInGroup) return;
    if (_recentVoices.any((v) => v.id == voice.id)) return;
    // Ignore stale voice clips older than 2 minutes (e.g. from room history replay)
    if (DateTime.now().difference(voice.timestamp).inSeconds > 120) return;

    _recentVoices.insert(0, voice);
    if (_recentVoices.length > 20) {
      _recentVoices.removeLast();
    }

    if (voice.senderId != _myMemberId) {
      _showOverlayHeadsUp(
        '🎙️ ${voice.senderName}',
        'Vừa gửi tin nhắn bộ đàm (${(voice.durationMs / 1000).toStringAsFixed(1)}s)',
      );
      if (_autoPlayVoice) {
        playVoiceMessage(voice);
        return;
      }
    }
    notifyListeners();
  }

  void _onConfigEvent(GroupRoomConfig cfg) {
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
  }

  void _onRouteEvent(GroupPlannedRoute route) {
    if (!_isInGroup) return;
    if (route.cleared) {
      _plannedRoute = null;
    } else {
      _plannedRoute = route;
    }
    notifyListeners();
  }

  void _onConnEvent(bool connected) {
    _isConnected = connected;
    if (connected && _isInGroup) {
      _publishCurrentState(force: true);
    }
    notifyListeners();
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
    _useCustomMqtt = brokerConfig.isCustomBroker;
    notifyListeners();

    final bool ok;
    if (_useCustomMqtt) {
      ok = await _mqtt.connect(
        roomCode: roomCode,
        memberId: _myMemberId,
        brokerConfig: brokerConfig,
      );
    } else {
      ok = await _httpsRelay.connect(roomCode: roomCode);
    }

    if (!ok) {
      _isConnecting = false;
      _isConnected = false;
      final detail = _useCustomMqtt ? _mqtt.lastError : _httpsRelay.lastError;
      _lastError =
          'Không thể kết nối máy chủ Đi Đoàn. Kiểm tra lại kết nối Wi-Fi / 4G hoặc cấu hình Broker trong Cài đặt.'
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
    _recentVoices.clear();
    _plannedRoute = null;
    _activeAlertBanner = null;
    _separationWarnings = [];
    _lastSeparationBuzzAt.clear();
    _refreshBatteryLevel();

    if (initialLat != null && initialLng != null) {
      _lastMyLat = initialLat;
      _lastMyLng = initialLng;
    }

    if (asHost) {
      final cfg = GroupRoomConfig(
        roomCode: roomCode,
        hostId: _myMemberId,
        hostName: _myDisplayName,
        separationAlertMeters: separationAlertMeters,
        updatedAt: DateTime.now(),
      );
      if (_useCustomMqtt) {
        _mqtt.publishRoomConfig(cfg);
      } else {
        _httpsRelay.publishRoomConfig(cfg);
      }
    }

    _publishCurrentState(force: true);
    _startStandaloneGpsIfNeeded();
    _startWatchdog();
    _startOverlayService();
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
      batteryPercent: _lastBatteryPercent,
      lastUpdated: now,
    );

    _members[_myMemberId] = me;
    _lastPublishTime = now;
    if (_useCustomMqtt) {
      _mqtt.publishMember(me);
    } else {
      _httpsRelay.publishMember(me);
    }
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
    if (_useCustomMqtt) {
      _mqtt.publishAlert(alert);
    } else {
      _httpsRelay.publishAlert(alert);
    }
    HapticFeedback.mediumImpact();
    _syncOverlayState();
    notifyListeners();
  }

  void dismissAlertBanner() {
    _activeAlertBanner = null;
    notifyListeners();
  }

  void setAutoPlayVoice(bool enabled) {
    _autoPlayVoice = enabled;
    notifyListeners();
  }

  /// Host publishes a shared planned route to all convoy members.
  void setPlannedRoute(GroupPlannedRoute route) {
    if (!_isInGroup || !_isHost) return;
    _plannedRoute = route;
    if (_useCustomMqtt) {
      _mqtt.publishPlannedRoute(route);
    } else {
      _httpsRelay.publishPlannedRoute(route);
    }
    notifyListeners();
  }

  /// Host clears the shared planned route.
  void clearPlannedRoute() {
    if (!_isInGroup || !_isHost) return;
    final emptyRoute = GroupPlannedRoute(
      id: _plannedRoute?.id ?? 'cleared',
      title: '',
      stops: const [],
      polylinePoints: const [],
      distanceMeters: 0,
      durationSeconds: 0,
      createdBy: _myDisplayName,
      cleared: true,
      updatedAt: DateTime.now(),
    );
    _plannedRoute = null;
    if (_useCustomMqtt) {
      _mqtt.publishPlannedRoute(emptyRoute);
    } else {
      _httpsRelay.publishPlannedRoute(emptyRoute);
    }
    notifyListeners();
  }

  Future<void> _refreshBatteryLevel() async {
    try {
      final level = await _audioChannel.invokeMethod<int>('getBatteryLevel');
      if (level != null && level >= 0 && level <= 100) {
        _lastBatteryPercent = level;
      }
    } catch (_) {}
  }

  /// Starts Push-to-Talk voice recording (requests microphone permission if needed).
  Future<bool> startPushToTalk() async {
    if (!_isInGroup || _isRecordingPtt) return false;
    try {
      var status = await Permission.microphone.status;
      if (!status.isGranted) {
        status = await Permission.microphone.request();
        if (!status.isGranted) {
          _lastError = 'Vui lòng cấp quyền Micro để dùng bộ đàm.';
          notifyListeners();
          return false;
        }
      }
      final started = await _audioChannel.invokeMethod<bool>('startRecording') ?? false;
      if (started) {
        _isRecordingPtt = true;
        HapticFeedback.mediumImpact();
        _syncOverlayState();
        notifyListeners();
      }
      return started;
    } catch (_) {
      return false;
    }
  }

  /// Toggles Push-to-Talk: 1 tap starts recording (auto-stops after ~1.6s silence),
  /// tapping again stops & sends immediately.
  Future<void> togglePushToTalk() async {
    if (_isRecordingPtt) {
      await stopAndSendPushToTalk();
    } else {
      await startPushToTalk();
    }
  }

  /// Stops Push-to-Talk recording and broadcasts the encrypted AAC clip to the convoy.
  Future<bool> stopAndSendPushToTalk() async {
    if (!_isRecordingPtt) return false;
    _isRecordingPtt = false;
    _syncOverlayState();
    notifyListeners();

    try {
      final res = await _audioChannel.invokeMapMethod<String, dynamic>('stopRecording');
      if (res == null) return false;
      final rawBytes = res['bytes'];
      final durationMs = (res['durationMs'] as num?)?.toInt() ?? 0;
      if (rawBytes is! Uint8List || rawBytes.isEmpty) return false;

      _broadcastVoiceBytes(rawBytes, durationMs);
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Plays (or replays) a Push-to-Talk voice clip natively through speaker/Bluetooth headset.
  Future<void> playVoiceMessage(GroupVoiceMessage voice) async {
    try {
      final bytes = base64Decode(voice.audioBase64);
      if (bytes.isEmpty) return;
      _isPlayingPtt = true;
      _activeSpeakerName = voice.senderName;
      notifyListeners();

      await _audioChannel.invokeMethod<bool>('playAudioBytes', {'bytes': bytes});
    } catch (_) {
    } finally {
      _isPlayingPtt = false;
      _activeSpeakerName = null;
      notifyListeners();
    }
  }

  /// Host updates the maximum allowed separation distance for the convoy.
  Future<void> updateSeparationThreshold(double meters) async {
    _separationAlertMeters = meters.clamp(300.0, 20000.0);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setDouble('group_separation_meters', _separationAlertMeters);
    } catch (_) {}

    if (_isInGroup && _isHost) {
      final cfg = GroupRoomConfig(
        roomCode: _roomCode,
        hostId: _myMemberId,
        hostName: _myDisplayName,
        separationAlertMeters: _separationAlertMeters,
        updatedAt: DateTime.now(),
      );
      if (_useCustomMqtt) {
        _mqtt.publishRoomConfig(cfg);
      } else {
        _httpsRelay.publishRoomConfig(cfg);
      }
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
        final cfg = GroupRoomConfig(
          roomCode: _roomCode,
          hostId: _myMemberId,
          hostName: _myDisplayName,
          separationAlertMeters: _separationAlertMeters,
          disbanded: true,
          updatedAt: DateTime.now(),
        );
        if (_useCustomMqtt) {
          _mqtt.publishRoomConfig(cfg);
          await Future.delayed(const Duration(milliseconds: 250));
          _mqtt.clearRoomConfig();
        } else {
          _httpsRelay.publishRoomConfig(cfg);
          await Future.delayed(const Duration(milliseconds: 200));
        }
      }
      if (_useCustomMqtt) {
        _mqtt.clearMemberPresence(_myMemberId);
      } else {
        _httpsRelay.clearMemberPresence(_myMemberId);
      }
      await Future.delayed(const Duration(milliseconds: 120));
    }

    await _standaloneGpsSub?.cancel();
    _standaloneGpsSub = null;
    _watchdogTimer?.cancel();
    _watchdogTimer = null;
    await _mqtt.disconnect();
    await _httpsRelay.disconnect();

    _isInGroup = false;
    _isHost = false;
    _isConnecting = false;
    _isConnected = false;
    _roomCode = '';
    _members.clear();
    _plannedRoute = null;
    _activeAlertBanner = null;
    _separationWarnings = [];
    _lastSeparationBuzzAt.clear();
    await _stopOverlayService();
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
      _refreshBatteryLevel();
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
    for (final sub in _transportSubs) {
      sub.cancel();
    }
    _transportSubs.clear();
    _mqtt.dispose();
    _httpsRelay.dispose();
    super.dispose();
  }
}
