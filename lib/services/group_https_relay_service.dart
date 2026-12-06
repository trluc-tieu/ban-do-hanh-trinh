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
  /// ntfy.sh converts any POST body > 4096 bytes into a file attachment,
  /// and anonymous file downloads on ntfy.sh return 404. Keep all inline
  /// encrypted frames strictly <= 3900 bytes.
  static const int maxInlineCipherChars = 3900;
  static const int _voiceChunkRawChars = 2400;

  WebSocket? _ws;
  StreamSubscription? _wsSub;
  Timer? _reconnectTimer;
  http.Client? _httpClient;

  String _roomCode = '';
  String _hashedTopic = '';
  bool _shouldStayConnected = false;
  bool _connected = false;
  String? _lastError;
  final Map<String, _VoiceChunkBuffer> _voiceChunkBuffers = {};
  final Map<String, _RouteChunkBuffer> _routeChunkBuffers = {};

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

      handleDecryptedEnvelope(decoded);
    } catch (_) {}
  }

  /// Processes a decrypted E2EE envelope (including multi-chunk `ptt_c` voice clips).
  void handleDecryptedEnvelope(Map<String, dynamic> decoded) {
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
      case 'ptt_c':
        _handleVoiceChunk(data);
        break;
      case 'route':
        final route = GroupPlannedRoute.fromJson(data);
        if (!_routeController.isClosed) {
          _routeController.add(route);
        }
        break;
      case 'route_c':
        _handleRouteChunk(data);
        break;
      case 'cfg':
        final cfg = GroupRoomConfig.fromJson(data);
        if (!_configController.isClosed) {
          _configController.add(cfg);
        }
        break;
    }
  }

  void _handleVoiceChunk(Map<String, dynamic> data) {
    final id = data['id']?.toString() ?? '';
    final index = (data['i'] as num?)?.toInt() ?? -1;
    final total = (data['n'] as num?)?.toInt() ?? 0;
    final chunk = data['c']?.toString() ?? '';
    if (id.isEmpty || index < 0 || total <= 0 || index >= total || chunk.isEmpty) {
      return;
    }

    // Evict stale incomplete voice buffers older than 45s.
    final now = DateTime.now();
    _voiceChunkBuffers.removeWhere(
      (_, buf) => now.difference(buf.createdAt).inSeconds > 45,
    );

    final buf = _voiceChunkBuffers.putIfAbsent(
      id,
      () => _VoiceChunkBuffer(
        id: id,
        senderId: data['s']?.toString() ?? '',
        senderName: data['sn']?.toString() ?? 'Thành viên',
        durationMs: (data['dur'] as num?)?.toInt() ?? 0,
        timestampMs: (data['t'] as num?)?.toInt() ?? now.millisecondsSinceEpoch,
        totalChunks: total,
        createdAt: now,
      ),
    );

    buf.chunks[index] = chunk;
    if (buf.chunks.length == buf.totalChunks) {
      _voiceChunkBuffers.remove(id);
      final joined = StringBuffer();
      for (int i = 0; i < buf.totalChunks; i++) {
        final part = buf.chunks[i];
        if (part == null) return;
        joined.write(part);
      }
      final voice = GroupVoiceMessage(
        id: buf.id,
        senderId: buf.senderId,
        senderName: buf.senderName,
        audioBase64: joined.toString(),
        durationMs: buf.durationMs,
        timestamp: DateTime.fromMillisecondsSinceEpoch(buf.timestampMs),
      );
      if (voice.audioBase64.isNotEmpty && !_voiceController.isClosed) {
        _voiceController.add(voice);
      }
    }
  }

  void _handleRouteChunk(Map<String, dynamic> data) {
    final id = data['id']?.toString() ?? '';
    final index = (data['i'] as num?)?.toInt() ?? -1;
    final total = (data['n'] as num?)?.toInt() ?? 0;
    final chunk = data['c']?.toString() ?? '';
    if (id.isEmpty || index < 0 || total <= 0 || index >= total || chunk.isEmpty) {
      return;
    }

    final now = DateTime.now();
    _routeChunkBuffers.removeWhere(
      (_, buf) => now.difference(buf.createdAt).inSeconds > 45,
    );

    final buf = _routeChunkBuffers.putIfAbsent(
      id,
      () => _RouteChunkBuffer(totalChunks: total, createdAt: now),
    );
    buf.chunks[index] = chunk;

    if (buf.chunks.length == buf.totalChunks) {
      _routeChunkBuffers.remove(id);
      final joined = StringBuffer();
      for (int i = 0; i < buf.totalChunks; i++) {
        final part = buf.chunks[i];
        if (part == null) return;
        joined.write(part);
      }
      try {
        final jsonStr = utf8.decode(base64Decode(joined.toString()));
        final map = jsonDecode(jsonStr);
        if (map is Map<String, dynamic>) {
          final route = GroupPlannedRoute.fromJson(map);
          if (!_routeController.isClosed) {
            _routeController.add(route);
          }
        }
      } catch (_) {}
    }
  }

  static List<String> _splitStringChunks(String text, int chunkSize) {
    final total = (text.length / chunkSize).ceil().clamp(1, 100);
    final chunks = <String>[];
    for (int i = 0; i < total; i++) {
      final start = i * chunkSize;
      final end = (start + chunkSize).clamp(0, text.length);
      chunks.add(text.substring(start, end));
    }
    return chunks;
  }

  /// Splits a voice message into inline-safe encrypted envelopes so every
  /// frame stays under ntfy.sh's 4096-byte attachment threshold.
  static List<Map<String, dynamic>> buildVoiceEnvelopes(
    GroupVoiceMessage voice,
    String roomCode,
  ) {
    final singleEnvelope = {'k': 'ptt', 'd': voice.toJson()};
    final singleCipher = GroupCryptoService.encryptJson(singleEnvelope, roomCode);
    if (singleCipher.length <= maxInlineCipherChars) {
      return [singleEnvelope];
    }

    final parts = _splitStringChunks(voice.audioBase64, _voiceChunkRawChars);
    return List.generate(parts.length, (i) {
      return {
        'k': 'ptt_c',
        'd': {
          'id': voice.id,
          'i': i,
          'n': parts.length,
          's': voice.senderId,
          'sn': voice.senderName,
          'dur': voice.durationMs,
          't': voice.timestamp.millisecondsSinceEpoch,
          'c': parts[i],
        },
      };
    });
  }

  /// Splits a planned route into inline-safe encrypted envelopes when its
  /// polyline + stops exceed ntfy.sh's 4096-byte inline limit.
  static List<Map<String, dynamic>> buildRouteEnvelopes(
    GroupPlannedRoute route,
    String roomCode,
  ) {
    final singleEnvelope = {'k': 'route', 'd': route.toJson()};
    final singleCipher = GroupCryptoService.encryptJson(singleEnvelope, roomCode);
    if (singleCipher.length <= maxInlineCipherChars) {
      return [singleEnvelope];
    }

    final encoded = base64Encode(utf8.encode(jsonEncode(route.toJson())));
    final parts = _splitStringChunks(encoded, _voiceChunkRawChars);
    final id = route.id.isNotEmpty ? route.id : 'route_${route.updatedAt.millisecondsSinceEpoch}';
    return List.generate(parts.length, (i) {
      return {
        'k': 'route_c',
        'd': {
          'id': id,
          'i': i,
          'n': parts.length,
          'c': parts[i],
        },
      };
    });
  }

  Future<bool> _postCipher(String cipher) async {
    if (_hashedTopic.isEmpty || _httpClient == null) return false;
    try {
      final resp = await _httpClient!
          .post(
            Uri.parse('$defaultRelayBase/$_hashedTopic'),
            headers: {
              'Content-Type': 'text/plain; charset=utf-8',
              'X-Cache': 'no',
            },
            body: cipher,
          )
          .timeout(const Duration(seconds: 8));
      if (resp.statusCode >= 400) {
        _lastError = 'Relay HTTP ${resp.statusCode}';
        return false;
      }
      return true;
    } catch (e) {
      _lastError = e.toString();
      return false;
    }
  }

  Future<void> _publishEnvelope(String kind, Map<String, dynamic> data) async {
    if (_hashedTopic.isEmpty || _httpClient == null) return;
    final cipher = GroupCryptoService.encryptJson(
      {'k': kind, 'd': data},
      _roomCode,
    );
    await _postCipher(cipher);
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

  Future<void> _publishEnvelopes(List<Map<String, dynamic>> envelopes) async {
    if (_hashedTopic.isEmpty || _httpClient == null) return;
    for (int i = 0; i < envelopes.length; i++) {
      final cipher = GroupCryptoService.encryptJson(envelopes[i], _roomCode);
      final ok = await _postCipher(cipher);
      if (!ok) break;
      if (i + 1 < envelopes.length) {
        await Future<void>.delayed(const Duration(milliseconds: 35));
      }
    }
  }

  Future<void> publishVoiceMessage(GroupVoiceMessage voice) async {
    await _publishEnvelopes(buildVoiceEnvelopes(voice, _roomCode));
  }

  Future<void> publishPlannedRoute(GroupPlannedRoute route) async {
    await _publishEnvelopes(buildRouteEnvelopes(route, _roomCode));
  }

  Future<void> disconnect() async {
    _shouldStayConnected = false;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _voiceChunkBuffers.clear();
    _routeChunkBuffers.clear();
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

class _VoiceChunkBuffer {
  final String id;
  final String senderId;
  final String senderName;
  final int durationMs;
  final int timestampMs;
  final int totalChunks;
  final DateTime createdAt;
  final Map<int, String> chunks = {};

  _VoiceChunkBuffer({
    required this.id,
    required this.senderId,
    required this.senderName,
    required this.durationMs,
    required this.timestampMs,
    required this.totalChunks,
    required this.createdAt,
  });
}

class _RouteChunkBuffer {
  final int totalChunks;
  final DateTime createdAt;
  final Map<int, String> chunks = {};

  _RouteChunkBuffer({
    required this.totalChunks,
    required this.createdAt,
  });
}
