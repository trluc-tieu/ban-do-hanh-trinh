import 'dart:async';
import 'dart:io';
import 'package:mqtt_client/mqtt_client.dart';
import 'package:mqtt_client/mqtt_server_client.dart';
import '../models/group_ride.dart';
import 'group_crypto_service.dart';

/// Encrypted MQTT transport for Group Ride over 4G/Wi-Fi (TLS 8883).
///
/// All payloads are encrypted end-to-end via [GroupCryptoService] before leaving
/// the device, and topic namespaces are SHA-256 hashed from the room code.
class GroupMqttService {
  MqttServerClient? _client;
  StreamSubscription<List<MqttReceivedMessage<MqttMessage>>>? _updatesSub;

  String _roomCode = '';
  String _namespace = '';
  String _activeHost = MqttBrokerConfig.defaultPublicHost;
  String? _lastError;

  /// Connection generation: bumped on every connect()/disconnect() so a slow
  /// connect attempt that finishes after the user left never installs (orphans) a client.
  int _gen = 0;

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

  bool get isConnected =>
      _client?.connectionStatus?.state == MqttConnectionState.connected;
  String get activeHost => _activeHost;
  String? get lastError => _lastError;

  /// Connects to the configured MQTT broker.
  /// When using the default public broker, automatically tries multiple transports
  /// (TLS 8883 -> WebSocket Secure 8084 -> HiveMQ TLS 8883 -> TCP 1883) so
  /// restrictive Wi-Fi routers/hotspots that block port 8883 still connect seamlessly.
  /// All payloads remain end-to-end encrypted with AES-256 + HMAC-SHA256 regardless of transport.
  Future<bool> connect({
    required String roomCode,
    required String memberId,
    required MqttBrokerConfig brokerConfig,
  }) async {
    await disconnect();
    final gen = ++_gen;
    _lastError = null;

    _roomCode = GroupCryptoService.normalizeRoomCode(roomCode);
    _namespace = GroupCryptoService.deriveTopicNamespace(_roomCode);

    final primaryHost = brokerConfig.effectiveHost;
    final primaryPort = brokerConfig.effectivePort;

    final ok = await _tryConnectHost(
      host: primaryHost,
      port: primaryPort,
      useTls: brokerConfig.useTls,
      useWebSocket: false,
      username: brokerConfig.username.trim(),
      password: brokerConfig.password,
      memberId: memberId,
      gen: gen,
    );
    if (ok) return true;
    if (gen != _gen) return false;

    // If using default public broker, try alternative ports/transports (WSS & IPv4 fallback broker)
    if (!brokerConfig.isCustomBroker &&
        primaryHost == MqttBrokerConfig.defaultPublicHost) {
      final fallbacks = <({String host, String displayHost, int port, bool tls, bool ws, bool ipv4})>[
        (
          host: 'wss://broker.emqx.io/mqtt',
          displayHost: 'broker.emqx.io (WSS)',
          port: 8084,
          tls: true,
          ws: true,
          ipv4: false,
        ),
        (
          host: MqttBrokerConfig.defaultPublicHost,
          displayHost: '${MqttBrokerConfig.defaultPublicHost}:1883',
          port: 1883,
          tls: false,
          ws: false,
          ipv4: true,
        ),
        (
          host: MqttBrokerConfig.fallbackPublicHost,
          displayHost: MqttBrokerConfig.fallbackPublicHost,
          port: MqttBrokerConfig.defaultTlsPort,
          tls: true,
          ws: false,
          ipv4: false,
        ),
        (
          host: MqttBrokerConfig.fallbackPublicHost,
          displayHost: '${MqttBrokerConfig.fallbackPublicHost}:1883',
          port: 1883,
          tls: false,
          ws: false,
          ipv4: true,
        ),
      ];

      for (final fb in fallbacks) {
        final fbOk = await _tryConnectHost(
          host: fb.host,
          displayHost: fb.displayHost,
          port: fb.port,
          useTls: fb.tls,
          useWebSocket: fb.ws,
          preferIpv4: fb.ipv4,
          username: '',
          password: '',
          memberId: memberId,
          gen: gen,
        );
        if (fbOk) return true;
        if (gen != _gen) return false;
      }
    }
    return false;
  }

  Future<bool> _tryConnectHost({
    required String host,
    String? displayHost,
    required int port,
    required bool useTls,
    required bool useWebSocket,
    bool preferIpv4 = false,
    required String username,
    required String password,
    required String memberId,
    required int gen,
  }) async {
    if (gen != _gen) return false;
    try {
      String connectTarget = host;
      if (preferIpv4 && !useWebSocket) {
        try {
          final addrs = await InternetAddress.lookup(host, type: InternetAddressType.IPv4)
              .timeout(const Duration(seconds: 3));
          if (addrs.isNotEmpty) {
            connectTarget = addrs.first.address;
          }
        } catch (_) {}
      }

      final clientId =
          'bdht_${memberId.replaceAll(RegExp(r'[^a-zA-Z0-9]'), '').padRight(8, 'x').substring(0, 8)}_${DateTime.now().millisecondsSinceEpoch % 100000}';
      final client = MqttServerClient.withPort(connectTarget, clientId, port);
      client.logging(on: false);
      client.keepAlivePeriod = 25;
      client.connectTimeoutPeriod = 7000;
      client.autoReconnect = true;
      client.resubscribeOnAutoReconnect = true;
      client.setProtocolV311();

      if (useWebSocket) {
        client.useWebSocket = true;
      } else if (useTls) {
        client.secure = true;
        client.securityContext = SecurityContext.defaultContext;
      }

      // Callbacks of clients from an older generation (left / restarted session) are ignored.
      client.onConnected = () {
        if (gen == _gen && !_connectionController.isClosed) {
          _connectionController.add(true);
        }
      };
      client.onDisconnected = () {
        if (gen == _gen && !_connectionController.isClosed) {
          _connectionController.add(false);
        }
      };
      client.onAutoReconnected = () {
        if (gen == _gen && !_connectionController.isClosed) {
          _connectionController.add(true);
        }
      };

      final connMessage = MqttConnectMessage()
          .withClientIdentifier(clientId)
          .startClean()
          .withWillQos(MqttQos.atLeastOnce);

      if (username.isNotEmpty) {
        connMessage.authenticateAs(username, password);
      }
      client.connectionMessage = connMessage;

      try {
        await client.connect().timeout(const Duration(seconds: 8));
      } catch (_) {
        // Make sure a timed-out attempt does not keep connecting/auto-reconnecting in background.
        try {
          client.autoReconnect = false;
          client.disconnect();
        } catch (_) {}
        rethrow;
      }

      // The user left / restarted the session while we were connecting: drop this client.
      if (gen != _gen) {
        try {
          client.autoReconnect = false;
          client.disconnect();
        } catch (_) {}
        return false;
      }

      if (client.connectionStatus?.state != MqttConnectionState.connected) {
        _lastError = 'state=${client.connectionStatus?.state}, rc=${client.connectionStatus?.returnCode}';
        try {
          client.disconnect();
        } catch (_) {}
        return false;
      }

      _client = client;
      _activeHost = displayHost ?? host;
      _lastError = null;

      // Subscribe to all encrypted sub-topics of this hashed room namespace
      client.subscribe('$_namespace/#', MqttQos.atLeastOnce);

      _updatesSub = client.updates?.listen(_handleIncomingMessages);
      if (!_connectionController.isClosed) {
        _connectionController.add(true);
      }
      return true;
    } catch (e) {
      _lastError = e.toString();
      return false;
    }
  }

  void _handleIncomingMessages(List<MqttReceivedMessage<MqttMessage>> events) {
    for (final event in events) {
      final topic = event.topic;
      if (!topic.startsWith('$_namespace/')) continue;

      final pubMsg = event.payload;
      if (pubMsg is! MqttPublishMessage) continue;

      final rawStr = MqttPublishPayload.bytesToStringAsString(pubMsg.payload.message);
      final subPath = topic.substring(_namespace.length + 1);

      // Empty retained payload means the member left or cleared their presence
      if (rawStr.trim().isEmpty) {
        if (subPath.startsWith('m/')) {
          final leftId = subPath.substring(2);
          if (leftId.isNotEmpty && !_memberLeftController.isClosed) {
            _memberLeftController.add(leftId);
          }
        }
        continue;
      }

      // Decrypt with room code (AES-256 + HMAC-SHA256)
      final decoded = GroupCryptoService.decryptJson(rawStr, _roomCode);
      if (decoded == null) continue;

      // Live (non-retained) deliveries are timestamped with the local receive time so
      // freshness does not depend on the sender's phone clock. Retained messages replayed
      // on subscribe may be arbitrarily old: keep the sender timestamp for those.
      final bool isRetainedReplay = pubMsg.header?.retain == true;
      final DateTime? receivedAt = isRetainedReplay ? null : DateTime.now();

      if (subPath == 'cfg') {
        final cfg = GroupRoomConfig.fromJson(decoded);
        if (!_configController.isClosed) {
          _configController.add(cfg.withReceivedAt(receivedAt));
        }
      } else if (subPath.startsWith('m/')) {
        final member = GroupMember.fromJson(decoded);
        if (member.memberId.isNotEmpty && !_memberController.isClosed) {
          _memberController.add(member.withReceivedAt(receivedAt));
        }
      } else if (subPath == 'alert') {
        final alert = GroupAlert.fromJson(decoded);
        if (alert.id.isNotEmpty && !_alertController.isClosed) {
          _alertController.add(alert.withReceivedAt(receivedAt));
        }
      } else if (subPath == 'ptt') {
        final voice = GroupVoiceMessage.fromJson(decoded);
        if (voice.id.isNotEmpty && voice.audioBase64.isNotEmpty && !_voiceController.isClosed) {
          _voiceController.add(voice.withReceivedAt(receivedAt));
        }
      } else if (subPath == 'route') {
        final route = GroupPlannedRoute.fromJson(decoded);
        if (!_routeController.isClosed) {
          _routeController.add(route);
        }
      }
    }
  }

  /// Publishes encrypted live member telemetry (retained = true so late joiners see current position).
  void publishMember(GroupMember member) {
    if (!isConnected || _namespace.isEmpty) return;
    try {
      final cipher = GroupCryptoService.encryptJson(member.toJson(), _roomCode);
      final builder = MqttClientPayloadBuilder()..addString(cipher);
      _client!.publishMessage(
        '$_namespace/m/${member.memberId}',
        MqttQos.atMostOnce,
        builder.payload!,
        retain: true,
      );
    } catch (_) {}
  }

  /// Publishes a QoS 1 message and completes when the broker acknowledged it (PUBACK)
  /// or after [timeout]. Lets leave/disband messages be awaited before [disconnect].
  Future<bool> _publishAndWaitAck(
    String topic,
    MqttClientPayloadBuilder builder, {
    required bool retain,
    Duration timeout = const Duration(seconds: 3),
  }) async {
    final client = _client;
    if (client == null || !isConnected || _namespace.isEmpty) return false;
    final completer = Completer<bool>();
    StreamSubscription<MqttPublishMessage>? sub;
    int msgId = -1;
    try {
      final published = client.published;
      if (published != null) {
        sub = published.listen((msg) {
          if (msgId >= 0 &&
              msg.variableHeader?.messageIdentifier == msgId &&
              !completer.isCompleted) {
            completer.complete(true);
          }
        });
      }
      msgId = client.publishMessage(
        topic,
        MqttQos.atLeastOnce,
        builder.payload!,
        retain: retain,
      );
      if (sub == null) {
        // No ack stream available: give the socket a moment to flush.
        await Future<void>.delayed(const Duration(milliseconds: 300));
        return true;
      }
      return await completer.future.timeout(timeout, onTimeout: () => false);
    } catch (_) {
      return false;
    } finally {
      await sub?.cancel();
    }
  }

  /// Clears this member's retained presence on the broker RAM when leaving.
  Future<bool> clearMemberPresence(String memberId) {
    return _publishAndWaitAck(
      '$_namespace/m/$memberId',
      MqttClientPayloadBuilder(),
      retain: true,
    );
  }

  /// Publishes encrypted room config (controlled by Host).
  Future<bool> publishRoomConfig(GroupRoomConfig config) {
    if (!isConnected || _namespace.isEmpty) return Future.value(false);
    final cipher = GroupCryptoService.encryptJson(config.toJson(), _roomCode);
    final builder = MqttClientPayloadBuilder()..addString(cipher);
    return _publishAndWaitAck('$_namespace/cfg', builder, retain: true);
  }

  /// Clears room config retained message from broker RAM after disbanding.
  Future<bool> clearRoomConfig() {
    return _publishAndWaitAck(
      '$_namespace/cfg',
      MqttClientPayloadBuilder(),
      retain: true,
    );
  }

  /// Broadcasts an encrypted one-tap alert (SOS, Fuel, Rest, Wait).
  void publishAlert(GroupAlert alert) {
    if (!isConnected || _namespace.isEmpty) return;
    try {
      final cipher = GroupCryptoService.encryptJson(alert.toJson(), _roomCode);
      final builder = MqttClientPayloadBuilder()..addString(cipher);
      _client!.publishMessage(
        '$_namespace/alert',
        MqttQos.atLeastOnce,
        builder.payload!,
        retain: false,
      );
    } catch (_) {}
  }

  /// Broadcasts an encrypted Push-to-Talk voice message.
  void publishVoiceMessage(GroupVoiceMessage voice) {
    if (!isConnected || _namespace.isEmpty) return;
    try {
      final cipher = GroupCryptoService.encryptJson(voice.toJson(), _roomCode);
      final builder = MqttClientPayloadBuilder()..addString(cipher);
      _client!.publishMessage(
        '$_namespace/ptt',
        MqttQos.atMostOnce,
        builder.payload!,
        retain: false,
      );
    } catch (_) {}
  }

  /// Publishes encrypted shared convoy route (retained so late joiners receive it).
  void publishPlannedRoute(GroupPlannedRoute route) {
    if (!isConnected || _namespace.isEmpty) return;
    try {
      final cipher = GroupCryptoService.encryptJson(route.toJson(), _roomCode);
      final builder = MqttClientPayloadBuilder()..addString(cipher);
      _client!.publishMessage(
        '$_namespace/route',
        MqttQos.atLeastOnce,
        builder.payload!,
        retain: true,
      );
    } catch (_) {}
  }

  Future<void> disconnect() async {
    _gen++;
    final sub = _updatesSub;
    final client = _client;
    _updatesSub = null;
    _client = null;
    await sub?.cancel();
    try {
      client?.autoReconnect = false;
      client?.disconnect();
    } catch (_) {}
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
