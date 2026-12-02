import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:http/http.dart' as http;
import '../models/group_ride.dart';
import 'group_crypto_service.dart';

/// Encrypted HTTPS / WebSocket (port 443) Pub/Sub relay for Group Ride.
///
/// Uses `ntfy.sh` over standard HTTPS/WSS port 443 so it works reliably on
/// every Wi-Fi, shared Hotspot, and 4G/5G network (even when MQTT ports
/// 1883/8883/8084 are blocked by routers or firewalls).
///
/// Every payload is encrypted end-to-end with AES-256-CBC + HMAC-SHA256
/// via [GroupCryptoService] before leaving the device, and the topic name is
/// a one-way SHA-256 hash of the room code.
class GroupHttpsRelayService {
  static const String defaultRelayBase = 'https://ntfy.sh';
  static const String defaultWsBase = 'wss://ntfy.sh';

  WebSocket? _ws;
  StreamSubscription? _wsSub;
  Timer? _reconnectTimer;
  http.Client? _httpClient;

  String _roomCode = '';
  String _hashedTopic = '';
  bool _shouldStayConnected = false;
  bool _connected = false;
  String? _lastError;

  final _memberController = StreamController<GroupMember>.broadcast();
  final _memberLeftController = StreamController<String>.broadcast();
  final _alertController = StreamController<GroupAlert>.broadcast();
  final _voiceController = StreamController<GroupVoiceMessage>.broadcast();
  final _routeController = StreamController<GroupPlannedRoute>.broadcast();
  final _configController = StreamController<GroupRoomConfig>.broadcast();
  final _connectionController = StreamController<bool>.broadcast();

  Stream<GroupMember> get onMemberUpdated => _memberController.stream;
  Stream<String> get onMemberLeft => _memberLeftController.stream;
  Stream<GroupAlert> get onAlertReceived => _alertController.stream;
  Stream<GroupVoiceMessage> get onVoiceReceived => _voiceController.stream;
  Stream<GroupPlannedRoute> get onRouteUpdated => _routeController.stream;
  Stream<GroupRoomConfig> get onRoomConfigUpdated => _configController.stream;
  Stream<bool> get onConnectionChanged => _connectionController.stream;

  bool get isConnected => _connected;
  String get activeHost => 'ntfy.sh (HTTPS 443)';
  String? get lastError => _lastError;

  static String deriveRelayTopic(String roomCode) {
    return GroupCryptoService.deriveTopicNamespace(roomCode)
        .replaceAll('/', '_');
  }

  Future<bool> connect({required String roomCode}) async {
    await disconnect();

    _roomCode = GroupCryptoService.normalizeRoomCode(roomCode);
    _hashedTopic = deriveRelayTopic(_roomCode);
    _shouldStayConnected = true;
    _lastError = null;
    _httpClient = http.Client();

    return await _openWebSocket(since: '10m');
  }

  Future<bool> _openWebSocket({required String since}) async {
    if (!_shouldStayConnected || _hashedTopic.isEmpty) return false;
    try {
      final wsUrl = '$defaultWsBase/$_hashedTopic/ws?since=$since';
      final ws = await WebSocket.connect(wsUrl).timeout(const Duration(seconds: 10));
      if (!_shouldStayConnected) {
        await ws.close();
        return false;
      }

      _ws = ws;
      _connected = true;
      _lastError = null;
      if (!_connectionController.isClosed) {
        _connectionController.add(true);
      }

      _wsSub = ws.listen(
        _handleWsFrame,
        onError: (err) {
          _lastError = err.toString();
          _handleDisconnect();
        },
        onDone: _handleDisconnect,
        cancelOnError: true,
      );
      return true;
    } catch (e) {
      _lastError = e.toString();
      _connected = false;
      if (!_connectionController.isClosed) {
        _connectionController.add(false);
      }
      return false;
    }
  }

  void _handleDisconnect() {
    _connected = false;
    _ws = null;
    _wsSub?.cancel();
    _wsSub = null;
    if (!_connectionController.isClosed) {
      _connectionController.add(false);
    }
    if (_shouldStayConnected) {
      _reconnectTimer?.cancel();
      _reconnectTimer = Timer(const Duration(seconds: 3), () {
        if (_shouldStayConnected) {
          _openWebSocket(since: '2m');
        }
      });
    }
  }

  Future<void> _handleWsFrame(dynamic raw) async {
    if (raw is! String) return;
    try {
      final envelope = jsonDecode(raw);
      if (envelope is! Map<String, dynamic>) return;
      if (envelope['event'] != 'message') return;

      String? wireCipher = envelope['message']?.toString();
      // Payloads > 4 KB (e.g. encrypted PTT voice clips) are auto-attached by ntfy.sh
      final attachment = envelope['attachment'];
      if (attachment is Map<String, dynamic>) {
        final url = attachment['url']?.toString();
        if (url != null && url.isNotEmpty && _httpClient != null) {
          try {
            final resp = await _httpClient!.get(Uri.parse(url)).timeout(const Duration(seconds: 8));
            if (resp.statusCode == 200) {
              wireCipher = utf8.decode(resp.bodyBytes);
            }
          } catch (_) {
            return;
          }
        }
      }

      if (wireCipher == null || wireCipher.isEmpty) return;

      final decoded = GroupCryptoService.decryptJson(wireCipher, _roomCode);
      if (decoded == null) return;

      final kind = decoded['k']?.toString();
      final data = decoded['d'];
      if (data is! Map<String, dynamic>) return;

      switch (kind) {
        case 'm':
          final member = GroupMember.fromJson(data);
          if (member.memberId.isNotEmpty && !_memberController.isClosed) {
            _memberController.add(member);
          }
          break;
        case 'leave':
          final leftId = data['id']?.toString() ?? '';
          if (leftId.isNotEmpty && !_memberLeftController.isClosed) {
            _memberLeftController.add(leftId);
          }
          break;
        case 'alert':
          final alert = GroupAlert.fromJson(data);
          if (alert.id.isNotEmpty && !_alertController.isClosed) {
            _alertController.add(alert);
          }
          break;
        case 'ptt':
          final voice = GroupVoiceMessage.fromJson(data);
          if (voice.id.isNotEmpty && voice.audioBase64.isNotEmpty && !_voiceController.isClosed) {
            _voiceController.add(voice);
          }
          break;
        case 'route':
          final route = GroupPlannedRoute.fromJson(data);
          if (!_routeController.isClosed) {
            _routeController.add(route);
          }
          break;
        case 'cfg':
          final cfg = GroupRoomConfig.fromJson(data);
          if (!_configController.isClosed) {
            _configController.add(cfg);
          }
          break;
      }
    } catch (_) {}
  }

  Future<void> _publishEnvelope(String kind, Map<String, dynamic> data) async {
    if (_hashedTopic.isEmpty || _httpClient == null) return;
    try {
      final cipher = GroupCryptoService.encryptJson(
        {'k': kind, 'd': data},
        _roomCode,
      );
      await _httpClient!
          .post(
            Uri.parse('$defaultRelayBase/$_hashedTopic'),
            headers: {
              'Content-Type': 'text/plain; charset=utf-8',
              'X-Cache': 'no',
            },
            body: cipher,
          )
          .timeout(const Duration(seconds: 6));
    } catch (_) {}
  }

  void publishMember(GroupMember member) {
    _publishEnvelope('m', member.toJson());
  }

  void clearMemberPresence(String memberId) {
    _publishEnvelope('leave', {'id': memberId});
  }

  void publishRoomConfig(GroupRoomConfig config) {
    _publishEnvelope('cfg', config.toJson());
  }

  void publishAlert(GroupAlert alert) {
    _publishEnvelope('alert', alert.toJson());
  }

  void publishVoiceMessage(GroupVoiceMessage voice) {
    _publishEnvelope('ptt', voice.toJson());
  }

  void publishPlannedRoute(GroupPlannedRoute route) {
    _publishEnvelope('route', route.toJson());
  }

  Future<void> disconnect() async {
    _shouldStayConnected = false;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    await _wsSub?.cancel();
    _wsSub = null;
    try {
      await _ws?.close();
    } catch (_) {}
    _ws = null;
    _httpClient?.close();
    _httpClient = null;
    _connected = false;
    if (!_connectionController.isClosed) {
      _connectionController.add(false);
    }
  }

  void dispose() {
    disconnect();
    _memberController.close();
    _memberLeftController.close();
    _alertController.close();
    _voiceController.close();
    _routeController.close();
    _configController.close();
    _connectionController.close();
  }
}
