import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/group_ride.dart';
import '../models/vehicle_type.dart';
import '../providers/group_ride_provider.dart';
import '../providers/map_settings_provider.dart';
import '../providers/tracking_provider.dart';
import '../providers/trip_provider.dart';
import '../services/android_auto_service.dart';

/// Invisible wrapper (placed around `MainScreen` in `main.dart`) that keeps the
/// Android Auto car screen in sync with [TrackingProvider] / [GroupRideProvider]
/// and executes the buttons tapped on the car display.
class AndroidAutoBridge extends StatefulWidget {
  final Widget child;
  const AndroidAutoBridge({super.key, required this.child});

  @override
  State<AndroidAutoBridge> createState() => _AndroidAutoBridgeState();
}

class _AndroidAutoBridgeState extends State<AndroidAutoBridge> {
  final _service = AndroidAutoService.instance;
  TrackingProvider? _tracking;
  GroupRideProvider? _group;
  Timer? _ticker;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _service.setActionHandler(_handleCarAction);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _tracking = context.read<TrackingProvider>()..addListener(_push);
      _group = context.read<GroupRideProvider>()..addListener(_push);
      // Duration/speed change every second while recording without always notifying.
      _ticker = Timer.periodic(const Duration(seconds: 2), (_) => _push());
      _push();
    });
  }

  @override
  void dispose() {
    _ticker?.cancel();
    _tracking?.removeListener(_push);
    _group?.removeListener(_push);
    _service.clearActionHandler();
    super.dispose();
  }

  void _push() {
    final tracking = _tracking;
    final group = _group;
    if (tracking == null || group == null) return;

    final now = DateTime.now();
    int lost = 0;
    if (group.isInGroup) {
      for (final m in group.otherMembersOnMap) {
        if (!m.isSignalFresh(now)) lost++;
      }
    }
    String lastAlert = '';
    if (group.isInGroup && group.recentAlerts.isNotEmpty) {
      final a = group.recentAlerts.first;
      final hh = a.timestamp.hour.toString().padLeft(2, '0');
      final mm = a.timestamp.minute.toString().padLeft(2, '0');
      lastAlert = '${a.type.emoji} ${a.senderName}: ${a.type.label} ($hh:$mm)';
    }

    _service.pushState({
      'isRecording': tracking.isRecording,
      'isPaused': tracking.isPaused,
      'isBusy': _busy || tracking.isStarting,
      'distanceKm': double.parse(tracking.currentDistanceKm.toStringAsFixed(2)),
      'newDistanceKm': double.parse(tracking.currentNewDistanceKm.toStringAsFixed(2)),
      'duration': tracking.formattedDuration,
      'speedKmh': tracking.currentSpeedKmh.roundToDouble(),
      'vehicleLabel': tracking.currentVehicleType.label,
      'backgroundMonitoring': tracking.isBackgroundMonitoringActive,
      'inGroup': group.isInGroup,
      'roomCode': group.roomCode,
      'memberCount': group.memberCount,
      'lostMembers': lost,
      'lastAlert': lastAlert,
    });
  }

  Future<void> _handleCarAction(String action, String? arg) async {
    if (!mounted) return;
    final tracking = context.read<TrackingProvider>();
    final settings = context.read<MapSettingsProvider>();
    final trips = context.read<TripProvider>();
    final group = context.read<GroupRideProvider>();

    switch (action) {
      case 'start':
        if (tracking.isRecording) return;
        await tracking.startTracking(
          distanceFilter: settings.distanceFilter,
          autoStop: settings.autoStopWhenStationary,
          autoStopMins: settings.autoStopStationaryMinutes,
          homeLat: settings.homeLat,
          homeLng: settings.homeLng,
          homeRadiusMeters: settings.homeRadiusMeters,
          vehicleType: settings.vehicleType,
          priorRoutes: trips.allExplorationRoutes,
        );
        break;
      case 'stop':
        if (!tracking.isRecording || _busy) return;
        _busy = true;
        _push();
        try {
          final trip = await tracking.stopTracking();
          if (trip != null) await trips.refreshAll();
        } finally {
          _busy = false;
          _push();
        }
        break;
      case 'pause':
        if (tracking.isRecording && !tracking.isPaused) tracking.pauseTracking();
        break;
      case 'resume':
        if (tracking.isRecording && tracking.isPaused) tracking.resumeTracking();
        break;
      case 'alert':
        if (!group.isInGroup || arg == null) return;
        final type = GroupAlertType.values.where((t) => t.name == arg);
        if (type.isNotEmpty) group.sendAlert(type.first);
        break;
    }
    _push();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
