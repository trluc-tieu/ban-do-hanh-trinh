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

  final _memberController = StreamController<GroupMember>.broadcast();
  final _memberLeftController = StreamController<String>.broadcast();
  final _alertController = StreamController<GroupAlert>.broadcast();
  final _configController = StreamController<GroupRoomConfig>.broadcast();
  final _connectionController = StreamController<bool>.broadcast();

  Stream<GroupMember> get onMemberUpdated => _memberController.stream;
  Stream<String> get onMemberLeft => _memberLeftController.stream;
  Stream<GroupAlert> get onAlertReceived => _alertController.stream;
  Stream<GroupRoomConfig> get onRoomConfigUpdated => _configController.stream;
  Stream<bool> get onConnectionChanged => _connectionController.stream;

  bool get isConnected =>
      _client?.connectionStatus?.state == MqttConnectionState.connected;
  String get activeHost => _activeHost;

  /// Connects to the configured MQTT broker (with automatic public fallback if using default).
  Future<bool> connect({
    required String roomCode,
    required String memberId,
    required MqttBrokerConfig brokerConfig,
  }) async {
    await disconnect();

    _roomCode = GroupCryptoService.normalizeRoomCode(roomCode);
    _namespace = GroupCryptoService.deriveTopicNamespace(_roomCode);

    final primaryHost = brokerConfig.effectiveHost;
    final primaryPort = brokerConfig.effectivePort;

    final ok = await _tryConnectHost(
      host: primaryHost,
      port: primaryPort,
      useTls: brokerConfig.useTls,
      username: brokerConfig.username.trim(),
      password: brokerConfig.password,
      memberId: memberId,
    );
    if (ok) return true;

    // If using default public broker, transparently try secondary public broker
    if (!brokerConfig.isCustomBroker &&
        primaryHost == MqttBrokerConfig.defaultPublicHost) {
      return await _tryConnectHost(
        host: MqttBrokerConfig.fallbackPublicHost,
        port: MqttBrokerConfig.defaultTlsPort,
        useTls: true,
        username: '',
        password: '',
        memberId: memberId,
      );
    }
    return false;
  }

  Future<bool> _tryConnectHost({
    required String host,
    required int port,
    required bool useTls,
    required String username,
    required String password,
    required String memberId,
  }) async {
    try {
      final clientId =
          'bdht_${memberId.replaceAll(RegExp(r'[^a-zA-Z0-9]'), '').padRight(8, 'x').substring(0, 8)}_${DateTime.now().millisecondsSinceEpoch % 100000}';
      final client = MqttServerClient.withPort(host, clientId, port);
      client.logging(on: false);
      client.keepAlivePeriod = 25;
      client.connectTimeoutPeriod = 8000;
      client.autoReconnect = true;
      client.resubscribeOnAutoReconnect = true;
      client.setProtocolV311();

      if (useTls) {
        client.secure = true;
        client.securityContext = SecurityContext.defaultContext;
      }

      client.onConnected = () {
        if (!_connectionController.isClosed) {
          _connectionController.add(true);
        }
      };
      client.onDisconnected = () {
        if (!_connectionController.isClosed) {
          _connectionController.add(false);
        }
      };
      client.onAutoReconnected = () {
        if (!_connectionController.isClosed) {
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

      await client.connect().timeout(const Duration(seconds: 9));

      if (client.connectionStatus?.state != MqttConnectionState.connected) {
        try {
          client.disconnect();
        } catch (_) {}
        return false;
      }

      _client = client;
      _activeHost = host;

      // Subscribe to all encrypted sub-topics of this hashed room namespace
      client.subscribe('$_namespace/#', MqttQos.atLeastOnce);

      _updatesSub = client.updates?.listen(_handleIncomingMessages);
      if (!_connectionController.isClosed) {
        _connectionController.add(true);
      }
      return true;
    } catch (_) {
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

      if (subPath == 'cfg') {
        final cfg = GroupRoomConfig.fromJson(decoded);
        if (!_configController.isClosed) {
          _configController.add(cfg);
        }
      } else if (subPath.startsWith('m/')) {
        final member = GroupMember.fromJson(decoded);
        if (member.memberId.isNotEmpty && !_memberController.isClosed) {
          _memberController.add(member);
        }
      } else if (subPath == 'alert') {
        final alert = GroupAlert.fromJson(decoded);
        if (alert.id.isNotEmpty && !_alertController.isClosed) {
          _alertController.add(alert);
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

  /// Clears this member's retained presence on the broker RAM when leaving.
  void clearMemberPresence(String memberId) {
    if (!isConnected || _namespace.isEmpty) return;
    try {
      final builder = MqttClientPayloadBuilder();
      _client!.publishMessage(
        '$_namespace/m/$memberId',
        MqttQos.atLeastOnce,
        builder.payload!,
        retain: true,
      );
    } catch (_) {}
  }

  /// Publishes encrypted room config (controlled by Host).
  void publishRoomConfig(GroupRoomConfig config) {
    if (!isConnected || _namespace.isEmpty) return;
    try {
      final cipher = GroupCryptoService.encryptJson(config.toJson(), _roomCode);
      final builder = MqttClientPayloadBuilder()..addString(cipher);
      _client!.publishMessage(
        '$_namespace/cfg',
        MqttQos.atLeastOnce,
        builder.payload!,
        retain: true,
      );
    } catch (_) {}
  }

  /// Clears room config retained message from broker RAM after disbanding.
  void clearRoomConfig() {
    if (!isConnected || _namespace.isEmpty) return;
    try {
      final builder = MqttClientPayloadBuilder();
      _client!.publishMessage(
        '$_namespace/cfg',
        MqttQos.atLeastOnce,
        builder.payload!,
        retain: true,
      );
    } catch (_) {}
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

  Future<void> disconnect() async {
    await _updatesSub?.cancel();
    _updatesSub = null;
    try {
      _client?.disconnect();
    } catch (_) {}
    _client = null;
    if (!_connectionController.isClosed) {
      _connectionController.add(false);
    }
  }

  void dispose() {
    disconnect();
    _memberController.close();
    _memberLeftController.close();
    _alertController.close();
    _configController.close();
    _connectionController.close();
  }
}
