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

  String get emoji {
    switch (this) {
      case GroupAlertType.sos:
        return '🆘';
      case GroupAlertType.fuel:
        return '⛽';
      case GroupAlertType.rest:
        return '☕';
      case GroupAlertType.wait:
        return '⏳';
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
  /// Sender-side timestamp (sender's clock, may be skewed).
  final DateTime lastUpdated;

  /// Local-clock time this update reached the relay/broker (ntfy server time mapped to
  /// the local clock, or local receive time). Not serialized. Used for freshness so a
  /// rider whose phone clock is behind is not shown as permanently "lost".
  final DateTime? receivedAt;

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
    this.receivedAt,
  });

  Color get color => Color(colorValue);

  bool get hasValidLocation => latitude != 0.0 || longitude != 0.0;

  /// Reference time for freshness checks: local receive time when known,
  /// otherwise the sender's own timestamp.
  DateTime get freshnessTime => receivedAt ?? lastUpdated;

  /// True when the member reported a GPS heartbeat within the last 2 minutes.
  bool isSignalFresh([DateTime? now]) {
    final ref = now ?? DateTime.now();
    return ref.difference(freshnessTime).inSeconds <= 120;
  }

  int secondsSinceUpdate([DateTime? now]) {
    final ref = now ?? DateTime.now();
    return ref.difference(freshnessTime).inSeconds.clamp(0, 86400);
  }

  GroupMember withReceivedAt(DateTime? time) => GroupMember(
        memberId: memberId,
        displayName: displayName,
        phoneNumber: phoneNumber,
        isHost: isHost,
        vehicleType: vehicleType,
        colorValue: colorValue,
        latitude: latitude,
        longitude: longitude,
        speedKmh: speedKmh,
        heading: heading,
        batteryPercent: batteryPercent,
        lastUpdated: lastUpdated,
        receivedAt: time,
      );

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

  /// Local-clock time the alert reached the relay/broker (not serialized).
  final DateTime? receivedAt;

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
    this.receivedAt,
  });

  /// Reference time for staleness checks (receive time when known).
  DateTime get freshnessTime => receivedAt ?? timestamp;

  GroupAlert withReceivedAt(DateTime? time) => GroupAlert(
        id: id,
        senderId: senderId,
        senderName: senderName,
        senderPhone: senderPhone,
        type: type,
        note: note,
        latitude: latitude,
        longitude: longitude,
        timestamp: timestamp,
        receivedAt: time,
      );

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

  /// Local-clock time the clip reached the relay/broker (not serialized).
  final DateTime? receivedAt;

  const GroupVoiceMessage({
    required this.id,
    required this.senderId,
    required this.senderName,
    required this.audioBase64,
    required this.durationMs,
    required this.timestamp,
    this.receivedAt,
  });

  /// Reference time for staleness checks (receive time when known).
  DateTime get freshnessTime => receivedAt ?? timestamp;

  GroupVoiceMessage withReceivedAt(DateTime? time) => GroupVoiceMessage(
        id: id,
        senderId: senderId,
        senderName: senderName,
        audioBase64: audioBase64,
        durationMs: durationMs,
        timestamp: timestamp,
        receivedAt: time,
      );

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

/// One stop (start, intermediate waypoint, or destination) on a shared convoy route.
class GroupPlannedStop {
  final String name;
  final double latitude;
  final double longitude;

  const GroupPlannedStop({
    required this.name,
    required this.latitude,
    required this.longitude,
  });

  Map<String, dynamic> toJson() => {
        'n': name,
        'lat': double.parse(latitude.toStringAsFixed(6)),
        'lng': double.parse(longitude.toStringAsFixed(6)),
      };

  factory GroupPlannedStop.fromJson(Map<String, dynamic> json) {
    return GroupPlannedStop(
      name: (json['n'] ?? 'Điểm dừng').toString(),
      latitude: (json['lat'] as num?)?.toDouble() ?? 0.0,
      longitude: (json['lng'] as num?)?.toDouble() ?? 0.0,
    );
  }
}

/// Planned convoy route shared by the Host to all group members (E2EE).
class GroupPlannedRoute {
  final String id;
  final String title;
  final List<GroupPlannedStop> stops;
  /// Compact `[lat, lng]` polyline pairs along real roads.
  final List<List<double>> polylinePoints;
  final double distanceMeters;
  final int durationSeconds;
  final String createdBy;
  final bool cleared;
  final DateTime updatedAt;

  const GroupPlannedRoute({
    required this.id,
    required this.title,
    required this.stops,
    required this.polylinePoints,
    required this.distanceMeters,
    required this.durationSeconds,
    required this.createdBy,
    this.cleared = false,
    required this.updatedAt,
  });

  double get distanceKm => distanceMeters / 1000.0;

  String get formattedDuration {
    final mins = (durationSeconds / 60).round();
    if (mins < 60) return '$mins phút';
    final h = mins ~/ 60;
    final m = mins % 60;
    return m == 0 ? '$h giờ' : '${h}g ${m}p';
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        't': title,
        'st': stops.map((s) => s.toJson()).toList(),
        'pts': polylinePoints
            .map((p) => [
                  double.parse(p[0].toStringAsFixed(5)),
                  double.parse(p[1].toStringAsFixed(5)),
                ])
            .toList(),
        'd': distanceMeters.round(),
        'dur': durationSeconds,
        'by': createdBy,
        'clr': cleared,
        'ts': updatedAt.millisecondsSinceEpoch,
      };

  factory GroupPlannedRoute.fromJson(Map<String, dynamic> json) {
    final rawStops = json['st'] is List ? json['st'] as List : const [];
    final rawPts = json['pts'] is List ? json['pts'] as List : const [];

    final stops = <GroupPlannedStop>[];
    for (final item in rawStops) {
      if (item is Map<String, dynamic>) {
        stops.add(GroupPlannedStop.fromJson(item));
      }
    }

    final pts = <List<double>>[];
    for (final p in rawPts) {
      if (p is List && p.length >= 2) {
        final lat = (p[0] as num?)?.toDouble();
        final lng = (p[1] as num?)?.toDouble();
        if (lat != null && lng != null) {
          pts.add([lat, lng]);
        }
      }
    }

    return GroupPlannedRoute(
      id: (json['id'] ?? '').toString(),
      title: (json['t'] ?? 'Lộ trình đoàn').toString(),
      stops: stops,
      polylinePoints: pts,
      distanceMeters: (json['d'] as num?)?.toDouble() ?? 0.0,
      durationSeconds: (json['dur'] as num?)?.toInt() ?? 0,
      createdBy: (json['by'] ?? 'Trưởng đoàn').toString(),
      cleared: json['clr'] == true,
      updatedAt: json['ts'] is int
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

  /// Local-clock time the config reached the relay/broker (not serialized).
  final DateTime? receivedAt;

  const GroupRoomConfig({
    required this.roomCode,
    required this.hostId,
    required this.hostName,
    this.separationAlertMeters = 1500.0,
    this.disbanded = false,
    required this.updatedAt,
    this.receivedAt,
  });

  GroupRoomConfig withReceivedAt(DateTime? time) => GroupRoomConfig(
        roomCode: roomCode,
        hostId: hostId,
        hostName: hostName,
        separationAlertMeters: separationAlertMeters,
        disbanded: disbanded,
        updatedAt: updatedAt,
        receivedAt: time,
      );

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
