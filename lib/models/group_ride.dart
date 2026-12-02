import 'package:flutter/material.dart';
import 'vehicle_type.dart';

/// Quick 1-tap group ride alerts broadcasted to every member in the convoy.
enum GroupAlertType {
  sos,
  fuel,
  rest,
  wait,
}

extension GroupAlertTypeInfo on GroupAlertType {
  String get label {
    switch (this) {
      case GroupAlertType.sos:
        return 'SOS / Xe sự cố';
      case GroupAlertType.fuel:
        return 'Cần đổ xăng';
      case GroupAlertType.rest:
        return 'Dừng nghỉ';
      case GroupAlertType.wait:
        return 'Đợi mình với';
    }
  }

  String get shortLabel {
    switch (this) {
      case GroupAlertType.sos:
        return 'SOS';
      case GroupAlertType.fuel:
        return 'Đổ xăng';
      case GroupAlertType.rest:
        return 'Nghỉ chân';
      case GroupAlertType.wait:
        return 'Đợi đoàn';
    }
  }

  IconData get icon {
    switch (this) {
      case GroupAlertType.sos:
        return Icons.sos_rounded;
      case GroupAlertType.fuel:
        return Icons.local_gas_station_rounded;
      case GroupAlertType.rest:
        return Icons.coffee_rounded;
      case GroupAlertType.wait:
        return Icons.pan_tool_rounded;
    }
  }

  Color get color {
    switch (this) {
      case GroupAlertType.sos:
        return const Color(0xFFEF4444); // Red
      case GroupAlertType.fuel:
        return const Color(0xFFF59E0B); // Amber
      case GroupAlertType.rest:
        return const Color(0xFF10B981); // Emerald
      case GroupAlertType.wait:
        return const Color(0xFF3B82F6); // Blue
    }
  }

  bool get isUrgent => this == GroupAlertType.sos || this == GroupAlertType.wait;

  static GroupAlertType fromName(String? name) {
    for (final v in GroupAlertType.values) {
      if (v.name == name) return v;
    }
    return GroupAlertType.wait;
  }
}

/// Live telemetry state of one rider in the convoy.
class GroupMember {
  final String memberId;
  final String displayName;
  final String? phoneNumber;
  final bool isHost;
  final VehicleType vehicleType;
  final int colorValue;
  final double latitude;
  final double longitude;
  final double speedKmh;
  final double? heading;
  final int? batteryPercent;
  final DateTime lastUpdated;

  const GroupMember({
    required this.memberId,
    required this.displayName,
    this.phoneNumber,
    this.isHost = false,
    this.vehicleType = VehicleType.motorbike,
    this.colorValue = 0xFF06B6D4,
    required this.latitude,
    required this.longitude,
    this.speedKmh = 0.0,
    this.heading,
    this.batteryPercent,
    required this.lastUpdated,
  });

  Color get color => Color(colorValue);

  bool get hasValidLocation => latitude != 0.0 || longitude != 0.0;

  /// True when the member reported a GPS heartbeat within the last 2 minutes.
  bool isSignalFresh([DateTime? now]) {
    final ref = now ?? DateTime.now();
    return ref.difference(lastUpdated).inSeconds <= 120;
  }

  int secondsSinceUpdate([DateTime? now]) {
    final ref = now ?? DateTime.now();
    return ref.difference(lastUpdated).inSeconds.clamp(0, 86400);
  }

  Map<String, dynamic> toJson() => {
        'id': memberId,
        'n': displayName,
        if (phoneNumber != null && phoneNumber!.trim().isNotEmpty) 'p': phoneNumber!.trim(),
        'h': isHost,
        'v': vehicleType.index,
        'c': colorValue,
        'lat': double.parse(latitude.toStringAsFixed(6)),
        'lng': double.parse(longitude.toStringAsFixed(6)),
        'spd': double.parse(speedKmh.toStringAsFixed(1)),
        if (heading != null) 'hdg': double.parse(heading!.toStringAsFixed(1)),
        if (batteryPercent != null) 'bat': batteryPercent,
        'ts': lastUpdated.millisecondsSinceEpoch,
      };

  factory GroupMember.fromJson(Map<String, dynamic> json) {
    return GroupMember(
      memberId: (json['id'] ?? '').toString(),
      displayName: (json['n'] ?? 'Thành viên').toString(),
      phoneNumber: json['p']?.toString(),
      isHost: json['h'] == true,
      vehicleType: VehicleTypeInfo.fromIndex(json['v'] is int ? json['v'] as int : null),
      colorValue: json['c'] is int ? json['c'] as int : 0xFF06B6D4,
      latitude: (json['lat'] as num?)?.toDouble() ?? 0.0,
      longitude: (json['lng'] as num?)?.toDouble() ?? 0.0,
      speedKmh: (json['spd'] as num?)?.toDouble() ?? 0.0,
      heading: (json['hdg'] as num?)?.toDouble(),
      batteryPercent: json['bat'] is int ? json['bat'] as int : null,
      lastUpdated: json['ts'] is int
          ? DateTime.fromMillisecondsSinceEpoch(json['ts'] as int)
          : DateTime.now(),
    );
  }
}

/// Broadcasted alert / SOS message from a convoy member.
class GroupAlert {
  final String id;
  final String senderId;
  final String senderName;
  final String? senderPhone;
  final GroupAlertType type;
  final String? note;
  final double latitude;
  final double longitude;
  final DateTime timestamp;

  const GroupAlert({
    required this.id,
    required this.senderId,
    required this.senderName,
    this.senderPhone,
    required this.type,
    this.note,
    required this.latitude,
    required this.longitude,
    required this.timestamp,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'sid': senderId,
        'sn': senderName,
        if (senderPhone != null && senderPhone!.trim().isNotEmpty) 'sp': senderPhone!.trim(),
        't': type.name,
        if (note != null && note!.trim().isNotEmpty) 'msg': note!.trim(),
        'lat': double.parse(latitude.toStringAsFixed(6)),
        'lng': double.parse(longitude.toStringAsFixed(6)),
        'ts': timestamp.millisecondsSinceEpoch,
      };

  factory GroupAlert.fromJson(Map<String, dynamic> json) {
    return GroupAlert(
      id: (json['id'] ?? '').toString(),
      senderId: (json['sid'] ?? '').toString(),
      senderName: (json['sn'] ?? 'Thành viên').toString(),
      senderPhone: json['sp']?.toString(),
      type: GroupAlertTypeInfo.fromName(json['t']?.toString()),
      note: json['msg']?.toString(),
      latitude: (json['lat'] as num?)?.toDouble() ?? 0.0,
      longitude: (json['lng'] as num?)?.toDouble() ?? 0.0,
      timestamp: json['ts'] is int
          ? DateTime.fromMillisecondsSinceEpoch(json['ts'] as int)
          : DateTime.now(),
    );
  }
}

/// Broadcasted Push-to-Talk (Walkie-Talkie) voice clip from a convoy member.
class GroupVoiceMessage {
  final String id;
  final String senderId;
  final String senderName;
  final String audioBase64;
  final int durationMs;
  final DateTime timestamp;

  const GroupVoiceMessage({
    required this.id,
    required this.senderId,
    required this.senderName,
    required this.audioBase64,
    required this.durationMs,
    required this.timestamp,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'sid': senderId,
        'sn': senderName,
        'aud': audioBase64,
        'dur': durationMs,
        'ts': timestamp.millisecondsSinceEpoch,
      };

  factory GroupVoiceMessage.fromJson(Map<String, dynamic> json) {
    return GroupVoiceMessage(
      id: (json['id'] ?? '').toString(),
      senderId: (json['sid'] ?? '').toString(),
      senderName: (json['sn'] ?? 'Thành viên').toString(),
      audioBase64: (json['aud'] ?? '').toString(),
      durationMs: (json['dur'] as num?)?.toInt() ?? 0,
      timestamp: json['ts'] is int
          ? DateTime.fromMillisecondsSinceEpoch(json['ts'] as int)
          : DateTime.now(),
    );
  }
}

/// Room-level configuration controlled by the Host (e.g. separation distance threshold).
class GroupRoomConfig {
  final String roomCode;
  final String hostId;
  final String hostName;
  final double separationAlertMeters;
  final bool disbanded;
  final DateTime updatedAt;

  const GroupRoomConfig({
    required this.roomCode,
    required this.hostId,
    required this.hostName,
    this.separationAlertMeters = 1500.0,
    this.disbanded = false,
    required this.updatedAt,
  });

  Map<String, dynamic> toJson() => {
        'code': roomCode,
        'hid': hostId,
        'hn': hostName,
        'sep': separationAlertMeters,
        'dis': disbanded,
        'ts': updatedAt.millisecondsSinceEpoch,
      };

  factory GroupRoomConfig.fromJson(Map<String, dynamic> json) {
    return GroupRoomConfig(
      roomCode: (json['code'] ?? '').toString(),
      hostId: (json['hid'] ?? '').toString(),
      hostName: (json['hn'] ?? 'Trưởng đoàn').toString(),
      separationAlertMeters: (json['sep'] as num?)?.toDouble() ?? 1500.0,
      disbanded: json['dis'] == true,
      updatedAt: json['ts'] is int
          ? DateTime.fromMillisecondsSinceEpoch(json['ts'] as int)
          : DateTime.now(),
    );
  }
}

/// MQTT Broker connection configuration (defaults to public TLS broker, overridable with HiveMQ Cloud).
class MqttBrokerConfig {
  static const String defaultPublicHost = 'broker.emqx.io';
  static const String fallbackPublicHost = 'broker.hivemq.com';
  static const int defaultTlsPort = 8883;

  final String host;
  final int port;
  final bool useTls;
  final String username;
  final String password;

  const MqttBrokerConfig({
    this.host = defaultPublicHost,
    this.port = defaultTlsPort,
    this.useTls = true,
    this.username = '',
    this.password = '',
  });

  bool get isCustomBroker =>
      host.trim().isNotEmpty &&
      host.trim() != defaultPublicHost &&
      host.trim() != fallbackPublicHost;

  String get effectiveHost => host.trim().isEmpty ? defaultPublicHost : host.trim();
  int get effectivePort => port > 0 ? port : (useTls ? 8883 : 1883);
}
