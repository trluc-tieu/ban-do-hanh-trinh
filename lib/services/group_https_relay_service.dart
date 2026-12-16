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
  /// Upper bound of chunks per voice clip / route (matches [_splitStringChunks]).
  static const int _maxChunks = 100;

  WebSocket? _ws;
  StreamSubscription? _wsSub;
  Timer? _reconnectTimer;
  http.Client? _httpClient;

  String _roomCode = '';
  String _hashedTopic = '';
  bool _shouldStayConnected = false;
  bool _connected = false;
  String? _lastError;
  int _reconnectAttempt = 0;

  /// Connection generation: bumped on every connect()/disconnect(). Async work
  /// (socket open, reconnect timers, socket callbacks) started under an older
  /// generation is discarded so a stale reconnect can never orphan a socket.
  int _gen = 0;

  /// Estimated `localClock - ntfyServerClock`, measured from live `open` /
  /// `keepalive` events. Used to map ntfy's server `time` of each message onto
  /// the local clock (freshness independent of the sender's phone clock).
  Duration? _serverClockOffset;
  /// Latest ntfy server time (seconds) seen, used for `since=` on reconnect.
  int? _lastServerTimeSec;

  /// HTTP 429 back-off (ntfy.sh anonymous per-IP rate limit).
  DateTime? _rateLimitedUntil;
  int _rateLimitLevel = 0;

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

  /// True while ntfy.sh is throttling this device (HTTP 429): callers should
  /// skip non-essential traffic such as periodic position updates.
  bool get isRateLimited {
    final until = _rateLimitedUntil;
    return until != null && DateTime.now().isBefore(until);
  }

  static String deriveRelayTopic(String roomCode) {
    return GroupCryptoService.deriveTopicNamespace(roomCode)
        .replaceAll('/', '_');
  }

  Future<bool> connect({required String roomCode}) async {
    await disconnect();

    final gen = ++_gen;
    _roomCode = GroupCryptoService.normalizeRoomCode(roomCode);
    _hashedTopic = deriveRelayTopic(_roomCode);
    _shouldStayConnected = true;
    _lastError = null;
    _serverClockOffset = null;
    _lastServerTimeSec = null;
    _rateLimitedUntil = null;
    _rateLimitLevel = 0;
    _httpClient = http.Client();

    return await _openWebSocket(gen: gen, since: '10m');
  }

  Future<bool> _openWebSocket({
    required int gen,
    required String since,
    bool isReconnect = false,
  }) async {
    if (gen != _gen || !_shouldStayConnected || _hashedTopic.isEmpty) return false;
    try {
      final wsUrl = '$defaultWsBase/$_hashedTopic/ws?since=$since';
      final ws = await WebSocket.connect(wsUrl).timeout(const Duration(seconds: 10));
      // Drop sockets for a session we already left/restarted while connecting.
      if (gen != _gen || !_shouldStayConnected) {
        try {
          await ws.close();
        } catch (_) {}
        return false;
      }
      // Detect half-open sockets (tunnel, Wi-Fi -> 4G switch) instead of waiting
      // many minutes for onDone.
      ws.pingInterval = const Duration(seconds: 20);

      // Close any previous socket of this generation (should not happen, but never orphan one).
      final oldWs = _ws;
      await _wsSub?.cancel();
      _wsSub = null;
      if (oldWs != null) {
        try {
          await oldWs.close();
        } catch (_) {}
      }
      if (gen != _gen || !_shouldStayConnected) {
        try {
          await ws.close();
        } catch (_) {}
        return false;
      }

      _ws = ws;
      _connected = true;
      _lastError = null;
      _reconnectAttempt = 0;
      if (!_connectionController.isClosed) {
        _connectionController.add(true);
      }

      _wsSub = ws.listen(
        (raw) => _handleWsFrame(raw, gen),
        onError: (err) {
          _lastError = err.toString();
          _handleDisconnect(gen, ws);
        },
        onDone: () => _handleDisconnect(gen, ws),
        cancelOnError: true,
      );
      return true;
    } catch (e) {
      if (gen != _gen) return false;
      _lastError = e.toString();
      _connected = false;
      if (!_connectionController.isClosed) {
        _connectionController.add(false);
      }
      // A failed *re*connect previously gave up for good (one single retry).
      if (isReconnect) {
        _scheduleReconnect(gen);
      }
      return false;
    }
  }

  /// Exponential backoff with jitter: 3s, 6s, 12s ... capped at 60s.
  void _scheduleReconnect(int gen) {
    if (gen != _gen || !_shouldStayConnected) return;
    _reconnectTimer?.cancel();
    final attempt = _reconnectAttempt.clamp(0, 5);
    _reconnectAttempt++;
    final baseMs = (3000 * (1 << attempt)).clamp(3000, 60000);
    final jitterMs = DateTime.now().microsecond % 1000;
    _reconnectTimer = Timer(Duration(milliseconds: baseMs + jitterMs), () {
      if (gen != _gen || !_shouldStayConnected) return;
      // Resume from the last server time we saw (no gap after short outages),
      // bounded to the 10-minute history ntfy keeps anyway.
      String since = '2m';
      final last = _lastServerTimeSec;
      if (last != null) {
        final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
        final offsetSec = (_serverClockOffset?.inSeconds) ?? 0;
        final serverNowSec = nowSec - offsetSec;
        final floor = serverNowSec - 600;
        since = (last < floor ? floor : last).toString();
      }
      _openWebSocket(gen: gen, since: since, isReconnect: true);
    });
  }

  void _handleDisconnect(int gen, WebSocket ws) {
    // Ignore callbacks from sockets that are no longer the active one.
    if (gen != _gen || !identical(ws, _ws)) return;
    _connected = false;
    _ws = null;
    _wsSub?.cancel();
    _wsSub = null;
    if (!_connectionController.isClosed) {
      _connectionController.add(false);
    }
    _scheduleReconnect(gen);
  }

  void _handleWsFrame(dynamic raw, int gen) {
    if (gen != _gen || raw is! String) return;
    try {
      final envelope = jsonDecode(raw);
      if (envelope is! Map<String, dynamic>) return;
      final event = envelope['event'];
      final serverTimeSec = (envelope['time'] as num?)?.toInt();
      final now = DateTime.now();

      if (event == 'open' || event == 'keepalive') {
        // Live control events: authoritative estimate of the server clock offset.
        if (serverTimeSec != null) {
          _serverClockOffset = now.difference(
            DateTime.fromMillisecondsSinceEpoch(serverTimeSec * 1000),
          );
          _noteServerTime(serverTimeSec);
        }
        return;
      }
      if (event != 'message') return;

      // Only inline messages are accepted. ntfy attachments (bodies > 4 KB) are
      // never produced by this app (everything is chunked under 4 KB) and
      // downloading arbitrary URLs before the HMAC check is unsafe.
      final wireCipher = envelope['message']?.toString();
      if (wireCipher == null || wireCipher.isEmpty) return;
      if (wireCipher.length > maxInlineCipherChars + 512) return;

      final decoded = GroupCryptoService.decryptJson(wireCipher, _roomCode);
      if (decoded == null) return;

      DateTime receivedAt = now;
      if (serverTimeSec != null) {
        _noteServerTime(serverTimeSec);
        final serverTime = DateTime.fromMillisecondsSinceEpoch(serverTimeSec * 1000);
        final candidate = now.difference(serverTime);
        final offset = _serverClockOffset;
        // The smallest observed delay is the best offset estimate (live messages);
        // replayed history shows a larger delay and must not move it.
        if (offset == null || candidate < offset) {
          _serverClockOffset = candidate;
        }
        final mapped = serverTime.add(_serverClockOffset!);
        receivedAt = mapped.isAfter(now) ? now : mapped;
      }

      handleDecryptedEnvelope(decoded, receivedAt: receivedAt);
    } catch (_) {}
  }

  void _noteServerTime(int serverTimeSec) {
    final last = _lastServerTimeSec;
    if (last == null || serverTimeSec > last) {
      _lastServerTimeSec = serverTimeSec;
    }
  }

  /// Processes a decrypted E2EE envelope (including multi-chunk `ptt_c` voice clips).
  ///
  /// [receivedAt] is the local-clock time the message reached the relay (null in tests
  /// or when unknown); it is attached to emitted objects for freshness checks.
  void handleDecryptedEnvelope(Map<String, dynamic> decoded, {DateTime? receivedAt}) {
    final kind = decoded['k']?.toString();
    final data = decoded['d'];
    if (data is! Map<String, dynamic>) return;

    switch (kind) {
      case 'm':
        final member = GroupMember.fromJson(data);
        if (member.memberId.isNotEmpty && !_memberController.isClosed) {
          _memberController.add(member.withReceivedAt(receivedAt));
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
          _alertController.add(alert.withReceivedAt(receivedAt));
        }
        break;
      case 'ptt':
        final voice = GroupVoiceMessage.fromJson(data);
        if (voice.id.isNotEmpty && voice.audioBase64.isNotEmpty && !_voiceController.isClosed) {
          _voiceController.add(voice.withReceivedAt(receivedAt));
        }
        break;
      case 'ptt_c':
        _handleVoiceChunk(data, receivedAt);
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
          _configController.add(cfg.withReceivedAt(receivedAt));
        }
        break;
    }
  }

  void _handleVoiceChunk(Map<String, dynamic> data, DateTime? receivedAt) {
    final id = data['id']?.toString() ?? '';
    final index = (data['i'] as num?)?.toInt() ?? -1;
    final total = (data['n'] as num?)?.toInt() ?? 0;
    final chunk = data['c']?.toString() ?? '';
    if (id.isEmpty ||
        index < 0 ||
        total <= 0 ||
        total > _maxChunks ||
        index >= total ||
        chunk.isEmpty) {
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
        receivedAt: receivedAt,
      ),
    );
    // Every chunk of one clip must agree on the chunk count.
    if (total != buf.totalChunks) return;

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
        receivedAt: buf.receivedAt,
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
    if (id.isEmpty ||
        index < 0 ||
        total <= 0 ||
        total > _maxChunks ||
        index >= total ||
        chunk.isEmpty) {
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
    // Every chunk of one route must agree on the chunk count.
    if (total != buf.totalChunks) return;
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
    final total = (text.length / chunkSize).ceil().clamp(1, _maxChunks);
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

  /// Returns the HTTP status (0 on network error / no session).
  Future<int> _postCipher(String cipher) async {
    final client = _httpClient;
    if (_hashedTopic.isEmpty || client == null) return 0;
    try {
      final resp = await client
          .post(
            Uri.parse('$defaultRelayBase/$_hashedTopic'),
            headers: {
              'Content-Type': 'text/plain; charset=utf-8',
              'X-Cache': 'no',
            },
            body: cipher,
          )
          .timeout(const Duration(seconds: 8));
      if (resp.statusCode == 429) {
        _onRateLimited();
      } else if (resp.statusCode < 400) {
        _rateLimitLevel = 0;
        _rateLimitedUntil = null;
      }
      if (resp.statusCode >= 400) {
        _lastError = 'Relay HTTP ${resp.statusCode}';
      }
      return resp.statusCode;
    } catch (e) {
      _lastError = e.toString();
      return 0;
    }
  }

  /// 429 Too Many Requests: back off 5s, 10s, 20s, 40s (cap 60s).
  void _onRateLimited() {
    _rateLimitLevel = (_rateLimitLevel + 1).clamp(1, 5);
    final seconds = (5 * (1 << (_rateLimitLevel - 1))).clamp(5, 60);
    _rateLimitedUntil = DateTime.now().add(Duration(seconds: seconds));
  }

  /// POSTs one encrypted frame, retrying up to [retries] times with a short
  /// back-off (longer after HTTP 429). Returns true on success.
  Future<bool> _postWithRetry(String cipher, {int retries = 2}) async {
    final gen = _gen;
    for (int attempt = 0; attempt <= retries; attempt++) {
      if (gen != _gen || _httpClient == null) return false;
      final status = await _postCipher(cipher);
      if (status >= 200 && status < 400) return true;
      // Client errors other than 429 (e.g. 413 too large) will not succeed on retry.
      if (status >= 400 && status < 500 && status != 429) return false;
      if (attempt == retries) break;
      final delay = status == 429
          ? Duration(seconds: 3 + attempt * 3)
          : Duration(milliseconds: 400 + attempt * 800);
      await Future<void>.delayed(delay);
    }
    return false;
  }

  Future<bool> _publishEnvelope(
    String kind,
    Map<String, dynamic> data, {
    int retries = 2,
  }) async {
    if (_hashedTopic.isEmpty || _httpClient == null) return false;
    final cipher = GroupCryptoService.encryptJson(
      {'k': kind, 'd': data},
      _roomCode,
    );
    return _postWithRetry(cipher, retries: retries);
  }

  /// Position updates are lossy by design (the next one supersedes it): no retry,
  /// and skipped entirely while ntfy.sh is rate limiting us.
  Future<bool> publishMember(GroupMember member) async {
    if (isRateLimited) return false;
    return _publishEnvelope('m', member.toJson(), retries: 0);
  }

  /// Announces that [memberId] left. Await it before [disconnect] (which aborts in-flight POSTs).
  Future<bool> clearMemberPresence(String memberId) {
    return _publishEnvelope('leave', {'id': memberId}, retries: 1);
  }

  /// Publishes room config (Host). Await it before [disconnect] when disbanding.
  Future<bool> publishRoomConfig(GroupRoomConfig config) {
    return _publishEnvelope('cfg', config.toJson());
  }

  Future<bool> publishAlert(GroupAlert alert) {
    return _publishEnvelope('alert', alert.toJson());
  }

  Future<bool> _publishEnvelopes(List<Map<String, dynamic>> envelopes) async {
    if (_hashedTopic.isEmpty || _httpClient == null) return false;
    for (int i = 0; i < envelopes.length; i++) {
      final cipher = GroupCryptoService.encryptJson(envelopes[i], _roomCode);
      final ok = await _postWithRetry(cipher);
      // A missing chunk makes the whole clip/route unusable: stop after retries failed.
      if (!ok) return false;
      if (i + 1 < envelopes.length) {
        await Future<void>.delayed(const Duration(milliseconds: 35));
      }
    }
    return true;
  }

  Future<void> publishVoiceMessage(GroupVoiceMessage voice) async {
    await _publishEnvelopes(buildVoiceEnvelopes(voice, _roomCode));
  }

  Future<void> publishPlannedRoute(GroupPlannedRoute route) async {
    await _publishEnvelopes(buildRouteEnvelopes(route, _roomCode));
  }

  Future<void> disconnect() async {
    _gen++;
    _shouldStayConnected = false;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _reconnectAttempt = 0;
    _voiceChunkBuffers.clear();
    _routeChunkBuffers.clear();
    final sub = _wsSub;
    final ws = _ws;
    final client = _httpClient;
    _wsSub = null;
    _ws = null;
    _httpClient = null;
    await sub?.cancel();
    try {
      await ws?.close();
    } catch (_) {}
    client?.close();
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
  final DateTime? receivedAt;
  final Map<int, String> chunks = {};

  _VoiceChunkBuffer({
    required this.id,
    required this.senderId,
    required this.senderName,
    required this.durationMs,
    required this.timestampMs,
    required this.totalChunks,
    required this.createdAt,
    this.receivedAt,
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
