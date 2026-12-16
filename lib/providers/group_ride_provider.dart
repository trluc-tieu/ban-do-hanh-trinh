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

  // Last values actually published (adaptive throttling: only meaningful changes are sent).
  double? _lastPublishedLat;
  double? _lastPublishedLng;
  double? _lastPublishedHeading;
  double _lastPublishedSpeedKmh = 0.0;

  /// Publish cadence (ntfy.sh anonymous per-IP rate limits: ~1 request / 5s sustained).
  static const int _minPublishIntervalMs = 5000;
  static const int _heartbeatIntervalSec = 30;
  static const double _minPublishMoveMeters = 15.0;
  static const double _minPublishHeadingDelta = 30.0;
  static const double _minPublishSpeedDeltaKmh = 15.0;

  /// Members silent for longer than this are considered departed and removed.
  static const Duration _memberPruneAfter = Duration(minutes: 10);
  /// A "signal lost" warning only buzzes once, and only if the loss is recent.
  static const Duration _lostSignalBuzzWindow = Duration(minutes: 5);

  /// Host identity of the room: self when hosting, else learned from the first
  /// config (or host-flagged member) seen. Configs from any other id are ignored.
  String? _knownHostId;
  DateTime? _lastAppliedConfigAt;
  DateTime? _lastConfigRepublishAt;
  DateTime? _lastRouteRepublishAt;
  bool _isLeaving = false;

  final Map<String, GroupMember> _members = {};
  final List<GroupAlert> _recentAlerts = [];
  final List<GroupVoiceMessage> _recentVoices = [];
  GroupPlannedRoute? _plannedRoute;
  GroupAlert? _activeAlertBanner;
  List<SeparationWarning> _separationWarnings = [];
  final Map<String, DateTime> _lastSeparationBuzzAt = {};
  final Set<String> _lostSignalNotified = {};

  bool _isRecordingPtt = false;
  bool _isPlayingPtt = false;
  // Sequential voice playback: auto-played clips are queued instead of cutting each other off.
  final List<GroupVoiceMessage> _voiceQueue = [];
  bool _isDrainingVoiceQueue = false;
  int _playToken = 0;
  Future<void>? _currentPlayback;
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
  /// True while leaving / disbanding is in progress (UI should disable the leave button).
  bool get isLeaving => _isLeaving;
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
      // Only the transport in use may change the connection state (disconnecting the
      // idle transport emits `false` and used to flip the UI to "offline").
      _mqtt.onConnectionChanged.listen((c) {
        if (_useCustomMqtt) _onConnEvent(c);
      }),
      _httpsRelay.onConnectionChanged.listen((c) {
        if (!_useCustomMqtt) _onConnEvent(c);
      }),
    ]);
  }

  void _onMemberEvent(GroupMember member) {
    if (!_isInGroup || _isLeaving) return;
    // Our own position is managed locally; ignore echoes / replays of it.
    if (member.memberId == _myMemberId) return;
    final existing = _members[member.memberId];
    // Out-of-order (older) update from the same sender clock: keep the newer one.
    if (existing != null && member.lastUpdated.isBefore(existing.lastUpdated)) return;
    // Replayed history of a rider that has long gone silent: do not resurrect it.
    if (DateTime.now().difference(member.freshnessTime) > _memberPruneAfter) return;

    final isNewMember = existing == null;
    _members[member.memberId] = member;
    if (member.isHost) {
      _knownHostId ??= member.memberId;
      if (member.memberId == _knownHostId) {
        _hostName = member.displayName;
      }
    }
    if (isNewMember && _isHost) {
      _republishForNewMember();
    }
    _evaluateSeparations(triggerFeedback: false);
    notifyListeners();
  }

  /// Host re-publishes the room config (separation threshold, host name) and the shared
  /// route when a new teammate appears, so late joiners beyond the relay's 10-minute
  /// history still receive them. Rate limited: anything published within the window is
  /// replayed to joiners by the relay anyway.
  void _republishForNewMember() {
    final now = DateTime.now();
    if (_lastConfigRepublishAt == null ||
        now.difference(_lastConfigRepublishAt!).inSeconds >= 30) {
      _lastConfigRepublishAt = now;
      _publishRoomConfig(_buildHostConfig());
    }
    final route = _plannedRoute;
    if (route != null &&
        (_lastRouteRepublishAt == null ||
            now.difference(_lastRouteRepublishAt!).inSeconds >= 30)) {
      _lastRouteRepublishAt = now;
      if (_useCustomMqtt) {
        _mqtt.publishPlannedRoute(route);
      } else {
        _httpsRelay.publishPlannedRoute(route);
      }
    }
  }

  GroupRoomConfig _buildHostConfig({bool disbanded = false}) {
    return GroupRoomConfig(
      roomCode: _roomCode,
      hostId: _myMemberId,
      hostName: _myDisplayName,
      separationAlertMeters: _separationAlertMeters,
      disbanded: disbanded,
      updatedAt: DateTime.now(),
    );
  }

  Future<bool> _publishRoomConfig(GroupRoomConfig cfg) {
    return _useCustomMqtt ? _mqtt.publishRoomConfig(cfg) : _httpsRelay.publishRoomConfig(cfg);
  }

  void _onMemberLeftEvent(String memberId) {
    if (memberId == _myMemberId) return;
    if (_members.remove(memberId) != null) {
      _lastSeparationBuzzAt.remove(memberId);
      _lostSignalNotified.remove(memberId);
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
    // Age is measured from when the relay received it (not the sender's clock, which
    // may be skewed): only replayed history older than 5 minutes is dropped.
    if (DateTime.now().difference(alert.freshnessTime).inMinutes >= 5) return;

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
    // Ignore stale voice clips older than 2 minutes (room history replay). Age is based
    // on relay receive time, so a sender with a skewed clock is not silently dropped.
    if (DateTime.now().difference(voice.freshnessTime).inSeconds > 120) return;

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
        _enqueueAutoPlay(voice);
      }
    }
    notifyListeners();
  }

  void _onConfigEvent(GroupRoomConfig cfg) {
    if (!_isInGroup || _isLeaving) return;
    // Only the room's host may change config or disband it.
    if (cfg.hostId.isEmpty) return;
    _knownHostId ??= cfg.hostId;
    if (cfg.hostId != _knownHostId) return;
    // The host is the source of truth for its own config (ignore echoes).
    if (_isHost) return;
    // Ignore configs older than the last applied one (replayed / out-of-order).
    final lastApplied = _lastAppliedConfigAt;
    if (lastApplied != null && cfg.updatedAt.isBefore(lastApplied)) return;
    _lastAppliedConfigAt = cfg.updatedAt;

    if (cfg.disbanded) {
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
    if (!_isInGroup || _isLeaving) return;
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
    // Every room code ever created is exactly 6 characters (GroupCryptoService.generateRoomCode).
    if (normalized.length != GroupCryptoService.roomCodeLength) {
      _lastError = 'Mã phòng đoàn phải gồm đúng ${GroupCryptoService.roomCodeLength} ký tự.';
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
    if (_isLeaving || _isConnecting) return false;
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
    _lostSignalNotified.clear();
    _voiceQueue.clear();
    _knownHostId = asHost ? _myMemberId : null;
    _lastAppliedConfigAt = null;
    _lastConfigRepublishAt = null;
    _lastRouteRepublishAt = null;
    _lastPublishTime = null;
    _lastPublishedLat = null;
    _lastPublishedLng = null;
    _lastPublishedHeading = null;
    _lastPublishedSpeedKmh = 0.0;
    _refreshBatteryLevel();

    if (initialLat != null && initialLng != null) {
      _lastMyLat = initialLat;
      _lastMyLng = initialLng;
    }

    if (asHost) {
      _lastConfigRepublishAt = DateTime.now();
      _publishRoomConfig(_buildHostConfig());
    }

    _publishCurrentState(force: true);
    _startWatchdog();
    _startOverlayAndGps();
    notifyListeners();
    return true;
  }

  /// Asks location/notification permission FIRST, then starts the keep-alive
  /// foreground service and the standalone GPS stream.
  ///
  /// Previously both ran concurrently: the service called startForeground(type=location)
  /// while the permission dialog was still open, which on Android 14+ throws
  /// SecurityException and kills the app right after entering a room code.
  Future<void> _startOverlayAndGps() async {
    bool hasPerm = false;
    try {
      hasPerm = await _locationService.handleLocationPermission();
    } catch (_) {}
    if (!_isInGroup || _isLeaving) return;
    await _startOverlayService();
    if (hasPerm && _isInGroup && !_isLeaving) {
      await _startStandaloneGpsIfNeeded();
    }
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

    _lastMyLat = lat;
    _lastMyLng = lng;
    _lastMySpeedKmh = speedKmh;
    if (heading != null) _lastMyHeading = heading;

    if (!_isInGroup || _isLeaving) return;

    // First GPS fix since joining: publish right away so teammates see us on the map.
    if (_lastPublishedLat == null || _lastPublishedLng == null) {
      _publishCurrentState(force: true);
      return;
    }

    final now = DateTime.now();
    final elapsedMs = _lastPublishTime == null
        ? 999999
        : now.difference(_lastPublishTime!).inMilliseconds;
    // Adaptive throttle (4G data + ntfy.sh per-IP rate limits): at most one update
    // every 5s, and only when something meaningful changed. A stationary rider is
    // covered by the 30s heartbeat in the watchdog.
    if (elapsedMs < _minPublishIntervalMs) return;

    final pubLat = _lastPublishedLat;
    final pubLng = _lastPublishedLng;
    final movedMeters = (pubLat != null && pubLng != null)
        ? LocationService.calculateDistance(pubLat, pubLng, lat, lng)
        : 999.0;
    double headingDelta = 0.0;
    final pubHeading = _lastPublishedHeading;
    if (heading != null && pubHeading != null) {
      headingDelta = (heading - pubHeading).abs() % 360.0;
      if (headingDelta > 180.0) headingDelta = 360.0 - headingDelta;
    }
    final speedDelta = (speedKmh - _lastPublishedSpeedKmh).abs();

    final meaningful = movedMeters >= _minPublishMoveMeters ||
        (headingDelta >= _minPublishHeadingDelta && movedMeters >= 5.0) ||
        speedDelta >= _minPublishSpeedDeltaKmh;
    if (meaningful) {
      _publishCurrentState(force: false);
    }
  }

  void _publishCurrentState({required bool force}) {
    if (!_isInGroup || _isLeaving) return;
    final now = DateTime.now();
    if (!force &&
        _lastPublishTime != null &&
        now.difference(_lastPublishTime!).inMilliseconds < _minPublishIntervalMs - 500) {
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
    _lastPublishedLat = _lastMyLat;
    _lastPublishedLng = _lastMyLng;
    _lastPublishedHeading = _lastMyHeading;
    _lastPublishedSpeedKmh = _lastMySpeedKmh;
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
  ///
  /// A manual (re)play interrupts the clip currently playing and drops clips still
  /// waiting in the auto-play queue (the user explicitly chose what to hear).
  Future<void> playVoiceMessage(GroupVoiceMessage voice) async {
    _voiceQueue.clear();
    await _playVoiceNow(voice);
  }

  Future<void> _playVoiceNow(GroupVoiceMessage voice) async {
    // Each playback owns a token: when a newer clip interrupts this one, the native side
    // completes this call early and we must not reset the "playing" state of the newer clip.
    final token = ++_playToken;
    final done = Completer<void>();
    _currentPlayback = done.future;
    try {
      final bytes = base64Decode(voice.audioBase64);
      if (bytes.isEmpty) return;
      _isPlayingPtt = true;
      _activeSpeakerName = voice.senderName;
      notifyListeners();

      await _audioChannel.invokeMethod<bool>('playAudioBytes', {'bytes': bytes});
    } catch (_) {
    } finally {
      if (token == _playToken) {
        _isPlayingPtt = false;
        _activeSpeakerName = null;
        _currentPlayback = null;
        notifyListeners();
      }
      done.complete();
    }
  }

  /// Auto-play: queue clips received back to back and play them one after another.
  void _enqueueAutoPlay(GroupVoiceMessage voice) {
    _voiceQueue.add(voice);
    while (_voiceQueue.length > 10) {
      _voiceQueue.removeAt(0);
    }
    _drainVoiceQueue();
  }

  Future<void> _drainVoiceQueue() async {
    if (_isDrainingVoiceQueue) return;
    _isDrainingVoiceQueue = true;
    try {
      while (_voiceQueue.isNotEmpty && _isInGroup) {
        // Let a clip that is already playing (e.g. a manual replay) finish first.
        final playing = _currentPlayback;
        if (playing != null) {
          try {
            await playing;
          } catch (_) {}
          continue;
        }
        final next = _voiceQueue.removeAt(0);
        await _playVoiceNow(next);
      }
    } finally {
      _isDrainingVoiceQueue = false;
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
      _lastConfigRepublishAt = DateTime.now();
      _publishRoomConfig(_buildHostConfig());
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
    // Re-entry guard: double taps, or a disband config arriving while we are already
    // leaving, must not run the teardown twice.
    if (_isLeaving) return;
    _isLeaving = true;
    notifyListeners();
    try {
      // Stop producing position updates first so no heartbeat can re-announce us
      // after the "leave" message.
      _watchdogTimer?.cancel();
      _watchdogTimer = null;
      final gpsSub = _standaloneGpsSub;
      _standaloneGpsSub = null;
      await gpsSub?.cancel();

      if (_isInGroup) {
        final pending = <Future<bool>>[];
        if (_isHost && !silent) {
          final cfg = _buildHostConfig(disbanded: true);
          if (_useCustomMqtt) {
            pending.add(_mqtt.publishRoomConfig(cfg).then((ok) async {
              await _mqtt.clearRoomConfig();
              return ok;
            }));
          } else {
            pending.add(_httpsRelay.publishRoomConfig(cfg));
          }
        }
        pending.add(_useCustomMqtt
            ? _mqtt.clearMemberPresence(_myMemberId)
            : _httpsRelay.clearMemberPresence(_myMemberId));
        // disconnect() closes the HTTP client / socket and aborts in-flight requests:
        // wait (bounded) until the leave/disband messages were actually delivered.
        try {
          await Future.wait(pending).timeout(const Duration(seconds: 3));
        } catch (_) {}
      }

      await _mqtt.disconnect();
      await _httpsRelay.disconnect();

      // A GPS start that was awaiting a fix during the wait above may have subscribed.
      final lateGpsSub = _standaloneGpsSub;
      _standaloneGpsSub = null;
      await lateGpsSub?.cancel();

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
      _lostSignalNotified.clear();
      _voiceQueue.clear();
      _knownHostId = null;
      _lastAppliedConfigAt = null;
      await _stopOverlayService();
    } finally {
      _isLeaving = false;
      notifyListeners();
    }
  }

  Future<void> _startStandaloneGpsIfNeeded() async {
    await _standaloneGpsSub?.cancel();
    _standaloneGpsSub = null;
    try {
      final hasPerm = await _locationService.handleLocationPermission();
      if (!hasPerm || !_isInGroup || _isLeaving) return;

      // Immediately fetch a quick fix so teammates see us right away
      final quick = await _locationService.getCurrentPosition();
      // User may have left the group while we were waiting for a GPS fix:
      // do not start a stream nobody will ever cancel (battery drain).
      if (!_isInGroup || _isLeaving) return;
      if (quick != null) {
        updateMyLocation(
          lat: quick.latitude,
          lng: quick.longitude,
          speedKmh: (quick.speed < 0 ? 0.0 : quick.speed) * 3.6,
          heading: quick.heading >= 0 ? quick.heading : null,
        );
      }

      await _standaloneGpsSub?.cancel();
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
      if (!_isInGroup || _isLeaving) return;
      _refreshBatteryLevel();
      // Heartbeat every ~30s even when stationary so teammates know our signal is alive
      // (kept well below the 2-minute "signal lost" threshold, also of older app versions).
      if (_lastPublishTime == null ||
          DateTime.now().difference(_lastPublishTime!).inSeconds >= _heartbeatIntervalSec) {
        _publishCurrentState(force: true);
      }
      _pruneDepartedMembers();
      _evaluateSeparations(triggerFeedback: true);
      notifyListeners();
    });
  }

  /// Removes riders that have been silent for more than [_memberPruneAfter]
  /// (left without a "leave" message, app killed, phone dead...).
  void _pruneDepartedMembers() {
    final now = DateTime.now();
    final removed = <String>[];
    _members.removeWhere((id, m) {
      if (id == _myMemberId) return false;
      final stale = now.difference(m.freshnessTime) > _memberPruneAfter;
      if (stale) removed.add(id);
      return stale;
    });
    for (final id in removed) {
      _lastSeparationBuzzAt.remove(id);
      _lostSignalNotified.remove(id);
    }
  }

  void _evaluateSeparations({required bool triggerFeedback}) {
    if (!_isInGroup) {
      _separationWarnings = [];
      return;
    }

    final now = DateTime.now();

    // Reference anchor is the Host (if online with a fresh GPS fix), else self
    GroupMember? anchor;
    for (final m in _members.values) {
      final isRoomHost =
          _knownHostId != null ? m.memberId == _knownHostId : m.isHost;
      if (isRoomHost && m.hasValidLocation && m.isSignalFresh(now)) {
        anchor = m;
        break;
      }
    }
    final double? refLat = anchor?.latitude ?? _lastMyLat;
    final double? refLng = anchor?.longitude ?? _lastMyLng;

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

      if (!lost) {
        _lostSignalNotified.remove(m.memberId);
      }

      if (lost || tooFar) {
        warnings.add(SeparationWarning(
          member: m,
          distanceMeters: dist,
          isSignalLost: lost,
        ));
        if (triggerFeedback) {
          if (lost) {
            // Signal lost: one alert is enough (no buzzing every 45s for a rider who
            // simply went offline), and none for losses that are already old
            // (e.g. stale riders seen in the history replay when joining).
            if (_lostSignalNotified.add(m.memberId) &&
                now.difference(m.freshnessTime) < _lostSignalBuzzWindow) {
              _lastSeparationBuzzAt[m.memberId] = now;
              shouldBuzz = true;
            }
          } else {
            // Drifting too far with a live signal: remind every 45s.
            final lastBuzz = _lastSeparationBuzzAt[m.memberId];
            if (lastBuzz == null || now.difference(lastBuzz).inSeconds >= 45) {
              _lastSeparationBuzzAt[m.memberId] = now;
              shouldBuzz = true;
            }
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
