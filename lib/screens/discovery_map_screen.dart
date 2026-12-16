import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:provider/provider.dart';
import '../models/group_ride.dart';
import '../models/vehicle_type.dart';
import '../providers/group_ride_provider.dart';
import '../providers/map_settings_provider.dart';
import '../providers/tracking_provider.dart';
import '../providers/trip_provider.dart';
import '../theme/app_theme.dart';
import '../widgets/add_waypoint_dialog.dart';
import '../widgets/goong_map_widget.dart';
import '../widgets/group_ride_sheet.dart';
import '../widgets/group_route_planner_sheet.dart';
import '../widgets/pending_stay_dialog.dart';
import '../widgets/vehicle_picker_sheet.dart';
import 'settings_screen.dart';
import 'trip_detail_screen.dart';

/// Unified Map & Live Exploration screen (Tab 1):
/// - Renders all historical explored routes AND continuously draws the live active polyline while moving.
/// - Updates unlocked km & traveled km in real time ONLY while actively recording (conserves battery when idle).
/// - Automatically hides check-in & photo pins while recording and restores them when stopped.
/// - Minimalist circular Play/Stop button + circular Vehicle icon picker button.
class DiscoveryMapScreen extends StatefulWidget {
  const DiscoveryMapScreen({super.key});

  @override
  State<DiscoveryMapScreen> createState() => _DiscoveryMapScreenState();
}

class _DiscoveryMapScreenState extends State<DiscoveryMapScreen> {
  bool _showWaypoints = true;
  MapController? _mapController;

  void _focusMapOn(LatLng target) {
    try {
      _mapController?.move(target, 16.0);
    } catch (_) {}
  }

  String _getExplorerTitle(double totalKm) {
    if (totalKm < 10) return 'Tân Binh Khám Phá';
    if (totalKm < 50) return 'Nhà Du Hành Phố Thị';
    if (totalKm < 150) return 'Phượt Thủ Dày Dạn';
    if (totalKm < 500) return 'Bậc Thầy Cung Đường';
    return 'Huyền Thoại Khám Phá';
  }

  Future<void> _onPlayPressed(BuildContext context) async {
    final tracking = Provider.of<TrackingProvider>(context, listen: false);
    if (tracking.isRecording || tracking.isStarting) return;
    final settings = Provider.of<MapSettingsProvider>(context, listen: false);
    final tripProvider = Provider.of<TripProvider>(context, listen: false);

    tracking.setPinnedPlaces(tripProvider.pinnedPlaces);
    final success = await tracking.startTracking(
      distanceFilter: settings.distanceFilter,
      autoStop: settings.autoStopWhenStationary,
      autoStopMins: settings.autoStopStationaryMinutes,
      homeLat: settings.homeLat,
      homeLng: settings.homeLng,
      homeRadiusMeters: settings.homeRadiusMeters,
      vehicleType: settings.vehicleType,
      priorRoutes: tripProvider.allExplorationRoutes,
    );

    if (!success && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Vui lòng cấp quyền vị trí GPS để bắt đầu ghi hành trình.'),
          backgroundColor: Colors.redAccent,
        ),
      );
    }
  }

  Future<void> _onStopPressed(BuildContext context) async {
    final tracking = Provider.of<TrackingProvider>(context, listen: false);
    // Double taps / a tap while the previous stop is still finalizing must not
    // stop (or null) a trip twice.
    if (!tracking.isRecording || tracking.isStopping || tracking.isStarting) return;
    final settings = Provider.of<MapSettingsProvider>(context, listen: false);
    final tripProvider = Provider.of<TripProvider>(context, listen: false);

    tracking.setHomeConfig(
      lat: settings.homeLat,
      lng: settings.homeLng,
      radiusMeters: settings.homeRadiusMeters,
    );
    tracking.setPinnedPlaces(tripProvider.pinnedPlaces);

    final completedTrip = await tracking.stopTracking();
    if (completedTrip != null) {
      await tripProvider.refreshAll();
      if (!context.mounted) return;

      final savedTrip = tripProvider.trips.cast<dynamic>().firstWhere(
            (t) => t.id == completedTrip.id,
            orElse: () => completedTrip,
          );
      final double tripKm = savedTrip.distanceKm as double;
      final double newKm = savedTrip.newDistanceKm as double;
      final double repeatedKm = savedTrip.repeatedDistanceKm as double;

      showDialog(
        context: context,
        builder: (ctx) => AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          title: const Row(
            children: [
              Icon(Icons.emoji_events_rounded, color: Colors.amber, size: 28),
              SizedBox(width: 8),
              Expanded(child: Text('Hoàn thành chuyến đi!')),
            ],
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Khám phá mới: +${newKm.toStringAsFixed(2)} km!',
                style: const TextStyle(
                  fontWeight: FontWeight.bold,
                  fontSize: 16,
                  color: AppTheme.primary,
                ),
              ),
              const SizedBox(height: 6),
              Text('Chuyến đi dài: ${tripKm.toStringAsFixed(2)} km'),
              if (repeatedKm >= 0.01)
                Text(
                  'Đường đã đi trước đó: ${repeatedKm.toStringAsFixed(2)} km',
                  style: TextStyle(color: Colors.grey.shade600, fontSize: 13),
                ),
              Text(
                'Tổng đã khám phá: ${tripProvider.uniqueExploredKm.toStringAsFixed(2)} km',
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              const Divider(height: 16),
              Row(
                children: [
                  Icon(completedTrip.vehicleType.icon, size: 16, color: AppTheme.primary),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      'Phương tiện: ${completedTrip.vehicleSummaryLabel}',
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Text('Thời gian: ${completedTrip.formattedDuration}'),
              Text('Vận tốc TB: ${completedTrip.avgSpeedKmh.toStringAsFixed(1)} km/h'),
              Text('Điểm đã đến: ${completedTrip.waypoints.length} mốc'),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Đóng'),
            ),
            ElevatedButton(
              onPressed: () {
                Navigator.pop(ctx);
                Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => TripDetailScreen(tripId: completedTrip.id),
                  ),
                );
              },
              child: const Text('Xem chi tiết'),
            ),
          ],
        ),
      );
    }
  }

  Future<void> _onAddWaypoint(BuildContext context) async {
    final tracking = Provider.of<TrackingProvider>(context, listen: false);
    final result = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (_) => AddWaypointDialog(
        initialLat: tracking.currentPosition?.latitude,
        initialLng: tracking.currentPosition?.longitude,
      ),
    );

    if (result != null && result['name'] != null) {
      final wp = await tracking.addWaypoint(
        result['name'] as String,
        note: result['note'] as String?,
        latitude: result['latitude'] as double?,
        longitude: result['longitude'] as double?,
      );
      if (wp != null && context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Đã đánh dấu điểm đến: ${wp.name}'),
            backgroundColor: Colors.orange,
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final tripProvider = Provider.of<TripProvider>(context);
    final tracking = Provider.of<TrackingProvider>(context);
    final settings = Provider.of<MapSettingsProvider>(context);
    final group = Provider.of<GroupRideProvider>(context);
    final size = MediaQuery.of(context).size;
    final isCompactLandscape = size.width > size.height && size.height < 520;

    final isRecording = tracking.isRecording;

    // Sync live GPS & vehicle changes to Group Ride convoy if currently in a group
    if (group.isInGroup && tracking.currentPosition != null) {
      final pos = tracking.currentPosition!;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        group.updateMyLocation(
          lat: pos.latitude,
          lng: pos.longitude,
          speedKmh: (pos.speed < 0 ? 0.0 : pos.speed) * 3.6,
          heading: tracking.courseHeading ?? (pos.heading >= 0 ? pos.heading : null),
          vehicleType: settings.vehicleType,
          vehicleColor: settings.vehicleColor,
        );
      });
    }

    // Real-time distance totals (only accumulate active session when recording!)
    final liveUniqueKm =
        tripProvider.uniqueExploredKm + (isRecording ? tracking.currentNewDistanceKm : 0.0);
    final liveTraveledKm =
        tripProvider.totalTraveledKm + (isRecording ? tracking.currentDistanceKm : 0.0);

    final routes = tripProvider.allExplorationRoutes;
    // Automatically hide check-in & photo pins while moving/recording; restore when stopped!
    final visibleWaypoints = (!isRecording && _showWaypoints) ? tripProvider.allWaypoints : null;

    LatLng? userLatLng;
    if (tracking.currentPosition != null) {
      userLatLng = LatLng(
        tracking.currentPosition!.latitude,
        tracking.currentPosition!.longitude,
      );
    }

    LatLng? initialCenter = userLatLng;
    if (initialCenter == null && routes.isNotEmpty) {
      final firstTripPoints = routes.values.first;
      if (firstTripPoints.isNotEmpty) {
        initialCenter = LatLng(
          firstTripPoints.first.latitude,
          firstTripPoints.first.longitude,
        );
      }
    }

    final topCardOffset = isCompactLandscape ? 50.0 : 94.0;

    return Scaffold(
      appBar: AppBar(
        toolbarHeight: isCompactLandscape ? 46 : null,
        title: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(6),
              decoration: BoxDecoration(
                color: AppTheme.primary.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(10),
              ),
              child: const Icon(Icons.explore_rounded, color: AppTheme.primary, size: 20),
            ),
            const SizedBox(width: 8),
            const Flexible(
              child: Text(
                'Bản Đồ Hành Trình',
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
              ),
            ),
          ],
        ),
        actions: [
          if (!isRecording)
            IconButton(
              visualDensity: VisualDensity.compact,
              icon: Icon(
                _showWaypoints ? Icons.pin_drop_rounded : Icons.pin_drop_outlined,
                color: _showWaypoints ? Colors.orange : null,
              ),
              tooltip: _showWaypoints ? 'Ẩn điểm check-in & ảnh' : 'Hiện điểm check-in & ảnh',
              onPressed: () => setState(() => _showWaypoints = !_showWaypoints),
            ),
          IconButton(
            visualDensity: VisualDensity.compact,
            icon: Icon(
              settings.backgroundAutoTrack
                  ? Icons.directions_run_rounded
                  : Icons.bedtime_outlined,
              color: settings.backgroundAutoTrack ? AppTheme.primary : null,
            ),
            tooltip: settings.backgroundAutoTrack
                ? 'Chạy ngầm tự động ghi: ĐANG BẬT'
                : 'Bật chạy ngầm tự động ghi hành trình',
            onPressed: () {
              final next = !settings.backgroundAutoTrack;
              settings.setBackgroundAutoTrack(next);
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  duration: const Duration(seconds: 2),
                  content: Text(
                    next
                        ? 'Đã BẬT tự động ghi hành trình chạy ngầm (>= ${settings.autoTrackMinSpeedKmh.toInt()} km/h).'
                        : 'Đã TẮT chạy ngầm để tối ưu tiết kiệm pin.',
                  ),
                ),
              );
            },
          ),
          IconButton(
            visualDensity: VisualDensity.compact,
            icon: const Icon(Icons.settings_outlined),
            tooltip: 'Cài đặt',
            onPressed: () {
              Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const SettingsScreen()),
              );
            },
          ),
        ],
      ),
      body: Stack(
        children: [
          // Unified Map rendering BOTH historical explored routes AND live growing polyline!
          GoongMapWidget(
            center: initialCenter,
            userLocation: userLatLng,
            initialZoom: 15.0,
            showExplorationMode: true,
            explorationRoutes: routes,
            activePoints: isRecording ? tracking.currentPoints : null,
            waypoints: visibleWaypoints,
            groupMembers: group.isInGroup ? group.otherMembersOnMap : null,
            plannedRoute: group.isInGroup ? group.plannedRoute : null,
            onGroupMemberTap: (member) {
              GroupRideSheet.show(context, onFocusLocation: _focusMapOn);
            },
            onMapReady: (ctrl) => _mapController = ctrl,
            hasLiveFix: tracking.hasLiveFix,
            isVehicleMode: isRecording,
            movementHeading: tracking.courseHeading,
            autoFollowUser: isRecording,
            controlsBottomOffset: isCompactLandscape
                ? 14.0
                : (group.isInGroup ? 138.0 : 90.0),
          ),

          // Top Real-Time Summary / Live Status Overlay
          Positioned(
            top: isCompactLandscape ? 8 : 10,
            left: isCompactLandscape ? 12 : 14,
            right: isCompactLandscape ? null : 14,
            child: isRecording
                ? _buildLiveTopBanner(tracking, liveUniqueKm, compact: isCompactLandscape)
                : _buildIdleTopBanner(
                    tripProvider,
                    liveUniqueKm,
                    liveTraveledKm,
                    compact: isCompactLandscape,
                  ),
          ),

          // Notification banners (Urgent Group SOS / Separation Warning / Pending Stay / Auto-Start / Auto-Stop)
          if (group.activeAlertBanner != null)
            Positioned(
              top: topCardOffset,
              left: isCompactLandscape ? 12 : 14,
              right: isCompactLandscape ? null : 14,
              width: isCompactLandscape ? 340 : null,
              child: _buildGroupAlertBanner(context, group, group.activeAlertBanner!),
            )
          else if (group.isInGroup && group.separationWarnings.isNotEmpty)
            Positioned(
              top: topCardOffset,
              left: isCompactLandscape ? 12 : 14,
              right: isCompactLandscape ? null : 14,
              width: isCompactLandscape ? 340 : null,
              child: GestureDetector(
                onTap: () => GroupRideSheet.show(context, onFocusLocation: _focusMapOn),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                  decoration: BoxDecoration(
                    color: Colors.redAccent.shade700,
                    borderRadius: BorderRadius.circular(14),
                    boxShadow: const [BoxShadow(color: Colors.black26, blurRadius: 6)],
                  ),
                  child: Row(
                    children: [
                      const Icon(Icons.warning_amber_rounded, color: Colors.white, size: 19),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'Cảnh báo lạc đoàn: ${group.separationWarnings.first.member.displayName}'
                          '${group.separationWarnings.length > 1 ? " (+${group.separationWarnings.length - 1} xe)" : ""}'
                          '${group.separationWarnings.first.isSignalLost ? " mất sóng GPS!" : " đang tụt xa!"}',
                          style: const TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.bold,
                            fontSize: 12,
                          ),
                        ),
                      ),
                      const Icon(Icons.arrow_forward_ios, color: Colors.white, size: 13),
                    ],
                  ),
                ),
              ),
            )
          else if (group.isInGroup && group.plannedRoute != null)
            Positioned(
              top: topCardOffset,
              left: isCompactLandscape ? 12 : 14,
              right: isCompactLandscape ? null : 14,
              width: isCompactLandscape ? 320 : null,
              child: GestureDetector(
                onTap: () => GroupRoutePlannerSheet.show(context, onFocusLocation: _focusMapOn),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(
                    color: const Color(0xFF0F172A).withValues(alpha: 0.90),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: Colors.amber.withValues(alpha: 0.6), width: 1),
                    boxShadow: const [BoxShadow(color: Colors.black26, blurRadius: 6)],
                  ),
                  child: Row(
                    children: [
                      const Icon(Icons.alt_route_rounded, color: Colors.amber, size: 18),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '${group.plannedRoute!.title} (${group.plannedRoute!.distanceKm.toStringAsFixed(1)} km)',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.w600,
                            fontSize: 12,
                          ),
                        ),
                      ),
                      const Icon(Icons.chevron_right_rounded, color: Colors.amber, size: 18),
                    ],
                  ),
                ),
              ),
            )
          else if (tracking.pendingStayPoints.isNotEmpty)
            Positioned(
              top: topCardOffset,
              left: isCompactLandscape ? 12 : 14,
              right: isCompactLandscape ? null : 14,
              width: isCompactLandscape ? 320 : null,
              child: GestureDetector(
                onTap: () => PendingStayDialog.show(context, tracking.pendingStayPoints.first),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                  decoration: BoxDecoration(
                    color: Colors.amber.shade700,
                    borderRadius: BorderRadius.circular(14),
                    boxShadow: const [BoxShadow(color: Colors.black26, blurRadius: 6)],
                  ),
                  child: Row(
                    children: [
                      const Icon(Icons.timer_rounded, color: Colors.white, size: 18),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'Phát hiện ${tracking.pendingStayPoints.length} điểm dừng chân! Chạm xác nhận.',
                          style: const TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.bold,
                            fontSize: 12,
                          ),
                        ),
                      ),
                      const Icon(Icons.arrow_forward_ios, color: Colors.white, size: 13),
                    ],
                  ),
                ),
              ),
            )
          else if (tracking.lastAutoStartedMessage != null ||
              tracking.lastAutoStoppedMessage != null)
            Positioned(
              top: topCardOffset,
              left: isCompactLandscape ? 12 : 14,
              right: isCompactLandscape ? null : 14,
              width: isCompactLandscape ? 320 : null,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: tracking.lastAutoStartedMessage != null
                      ? AppTheme.primary
                      : const Color(0xFF1E293B),
                  borderRadius: BorderRadius.circular(14),
                  boxShadow: const [BoxShadow(color: Colors.black26, blurRadius: 6)],
                ),
                child: Row(
                  children: [
                    Icon(
                      tracking.lastAutoStartedMessage != null
                          ? Icons.directions_run_rounded
                          : Icons.timer_off_outlined,
                      color: Colors.white,
                      size: 18,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        tracking.lastAutoStartedMessage ?? tracking.lastAutoStoppedMessage!,
                        style: const TextStyle(color: Colors.white, fontSize: 11.5),
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.close, color: Colors.white70, size: 16),
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(),
                      onPressed: () {
                        if (tracking.lastAutoStartedMessage != null) {
                          tracking.dismissAutoStartMessage();
                        } else {
                          tracking.dismissAutoStopMessage();
                        }
                      },
                    ),
                  ],
                ),
              ),
            ),

          // Quick 1-tap Group Alert Strip when in a convoy
          if (group.isInGroup && !isCompactLandscape)
            Positioned(
              bottom: 94,
              left: 0,
              right: 0,
              child: Center(child: _buildQuickGroupAlertStrip(context, group)),
            ),

          // Minimalist Circular Bottom Controls: Vehicle Picker + Play/Stop + Group Ride (+ Pause & Check-in when recording)
          Positioned(
            bottom: isCompactLandscape ? 14 : 18,
            left: isCompactLandscape ? 14 : 0,
            right: isCompactLandscape ? null : 0,
            child: Center(
              child: _buildCircularBottomControls(context, tracking, settings, group),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildIdleTopBanner(
    TripProvider tripProvider,
    double uniqueKm,
    double traveledKm, {
    required bool compact,
  }) {
    if (compact) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: const Color(0xFF0F172A).withValues(alpha: 0.90),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: AppTheme.discoveryNeon.withValues(alpha: 0.4), width: 1.2),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.military_tech_rounded, color: Colors.amber, size: 17),
            const SizedBox(width: 6),
            Text(
              _getExplorerTitle(uniqueKm),
              style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 12),
            ),
            const SizedBox(width: 10),
            Text(
              '• Khám phá ${uniqueKm.toStringAsFixed(1)} km (tổng ${traveledKm.toStringAsFixed(1)} km) • ${tripProvider.trips.length} chuyến',
              style: const TextStyle(
                color: AppTheme.discoveryNeon,
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: const Color(0xFF0F172A).withValues(alpha: 0.90),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppTheme.discoveryNeon.withValues(alpha: 0.38), width: 1.2),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.18),
            blurRadius: 10,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Row(
                children: [
                  const Icon(Icons.military_tech_rounded, color: Colors.amber, size: 19),
                  const SizedBox(width: 6),
                  Text(
                    _getExplorerTitle(uniqueKm),
                    style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.bold,
                      fontSize: 13,
                    ),
                  ),
                ],
              ),
              Text(
                '${tripProvider.trips.length} cung đường • ${tripProvider.allWaypoints.length} mốc',
                style: const TextStyle(
                  color: Colors.white70,
                  fontSize: 11,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              _miniMetric('ĐÃ KHÁM PHÁ', '${uniqueKm.toStringAsFixed(2)} km', AppTheme.discoveryNeon),
              _miniMetric('TỔNG ĐI', '${traveledKm.toStringAsFixed(2)} km', Colors.cyanAccent),
              _miniMetric(
                'THỜI GIAN',
                '${tripProvider.totalExploredHours.toStringAsFixed(1)} giờ',
                Colors.lightGreenAccent,
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildLiveTopBanner(
    TrackingProvider tracking,
    double liveUniqueKm, {
    required bool compact,
  }) {
    final statusColor = tracking.isPaused ? Colors.amber : Colors.greenAccent;
    return Container(
      padding: EdgeInsets.symmetric(horizontal: 14, vertical: compact ? 7 : 10),
      decoration: BoxDecoration(
        color: const Color(0xFF0F172A).withValues(alpha: 0.93),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: statusColor.withValues(alpha: 0.65), width: 1.4),
        boxShadow: const [
          BoxShadow(color: Colors.black26, blurRadius: 10, offset: Offset(0, 3)),
        ],
      ),
      child: compact
          ? Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.fiber_manual_record, size: 11, color: statusColor),
                const SizedBox(width: 6),
                Text(
                  tracking.formattedDuration,
                  style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 12),
                ),
                const SizedBox(width: 10),
                Text(
                  'Chuyến ${tracking.currentDistanceKm.toStringAsFixed(2)} km (+${tracking.currentNewDistanceKm.toStringAsFixed(2)} mới) • Tổng ${liveUniqueKm.toStringAsFixed(2)} km • ${tracking.currentSpeedKmh.toStringAsFixed(1)} km/h',
                  style: const TextStyle(
                    color: AppTheme.discoveryNeon,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            )
          : Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Row(
                      children: [
                        Container(
                          width: 8,
                          height: 8,
                          decoration: BoxDecoration(color: statusColor, shape: BoxShape.circle),
                        ),
                        const SizedBox(width: 6),
                        Text(
                          tracking.isPaused ? 'TẠM DỪNG' : 'ĐANG DI CHUYỂN (ẨN GHIM ẢNH/MỐC)',
                          style: TextStyle(
                            color: statusColor,
                            fontSize: 11,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ],
                    ),
                    Text(
                      'Tổng mở khoá: ${liveUniqueKm.toStringAsFixed(2)} km',
                      style: const TextStyle(
                        color: AppTheme.discoveryNeon,
                        fontSize: 11,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    _miniMetric('THỜI GIAN', tracking.formattedDuration, Colors.white),
                    _miniMetric(
                      'CHUYẾN NÀY',
                      '${tracking.currentDistanceKm.toStringAsFixed(2)} km',
                      Colors.cyanAccent,
                    ),
                    _miniMetric(
                      'MỚI MỞ KHOÁ',
                      '+${tracking.currentNewDistanceKm.toStringAsFixed(2)} km',
                      AppTheme.discoveryNeon,
                    ),
                    _miniMetric(
                      'TỐC ĐỘ',
                      '${tracking.currentSpeedKmh.toStringAsFixed(1)} km/h',
                      AppTheme.accent,
                    ),
                  ],
                ),
              ],
            ),
    );
  }

  Widget _buildGroupAlertBanner(
    BuildContext context,
    GroupRideProvider group,
    GroupAlert alert,
  ) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: alert.type.color,
        borderRadius: BorderRadius.circular(14),
        boxShadow: const [BoxShadow(color: Colors.black38, blurRadius: 8)],
      ),
      child: Row(
        children: [
          Icon(alert.type.icon, color: Colors.white, size: 22),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '${alert.senderName} • ${alert.type.label}',
                  style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.bold,
                    fontSize: 12.5,
                  ),
                ),
                const Text(
                  'Bấm biểu tượng định vị để xem vị trí đồng đội',
                  style: TextStyle(color: Colors.white70, fontSize: 10.5),
                ),
              ],
            ),
          ),
          if (alert.latitude != 0.0 || alert.longitude != 0.0)
            IconButton(
              icon: const Icon(Icons.my_location_rounded, color: Colors.white, size: 19),
              tooltip: 'Xem vị trí',
              padding: const EdgeInsets.all(4),
              constraints: const BoxConstraints(),
              onPressed: () => _focusMapOn(LatLng(alert.latitude, alert.longitude)),
            ),
          if (alert.senderPhone != null && alert.senderPhone!.isNotEmpty)
            IconButton(
              icon: const Icon(Icons.call_rounded, color: Colors.white, size: 19),
              tooltip: 'Gọi điện',
              padding: const EdgeInsets.all(4),
              constraints: const BoxConstraints(),
              onPressed: () => group.callMember(alert.senderPhone!),
            ),
          IconButton(
            icon: const Icon(Icons.close, color: Colors.white70, size: 17),
            padding: const EdgeInsets.all(4),
            constraints: const BoxConstraints(),
            onPressed: group.dismissAlertBanner,
          ),
        ],
      ),
    );
  }

  Widget _buildQuickGroupAlertStrip(BuildContext context, GroupRideProvider group) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
      decoration: BoxDecoration(
        color: const Color(0xFF0F172A).withValues(alpha: 0.88),
        borderRadius: BorderRadius.circular(24),
        boxShadow: const [BoxShadow(color: Colors.black26, blurRadius: 8)],
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          // 1-Tap Hands-Free Walkie-Talkie (auto-stops after ~1.6s silence)
          Padding(
            padding: const EdgeInsets.only(right: 4),
            child: InkWell(
              onTap: () async {
                await group.togglePushToTalk();
                if (!context.mounted) return;
                if (group.lastError != null && !group.isRecordingPtt) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text(group.lastError!), backgroundColor: Colors.redAccent),
                  );
                }
              },
              borderRadius: BorderRadius.circular(18),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 200),
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                decoration: BoxDecoration(
                  color: group.isRecordingPtt
                      ? Colors.redAccent
                      : (group.isPlayingPtt
                          ? const Color(0xFF10B981)
                          : AppTheme.primary.withValues(alpha: 0.28)),
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(
                    color: group.isRecordingPtt
                        ? Colors.white
                        : (group.isPlayingPtt ? Colors.white : AppTheme.discoveryNeon),
                    width: 1.2,
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      group.isRecordingPtt
                          ? Icons.graphic_eq_rounded
                          : (group.isPlayingPtt ? Icons.volume_up_rounded : Icons.mic_rounded),
                      color: Colors.white,
                      size: 15,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      group.isRecordingPtt
                          ? 'Đang nói...'
                          : (group.isPlayingPtt
                              ? (group.activeSpeakerName ?? 'Đang phát')
                              : 'Nói'),
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 10.5,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          ...GroupAlertType.values.map((type) {
          return Padding(
            padding: const EdgeInsets.symmetric(horizontal: 3),
            child: InkWell(
              onTap: () {
                group.sendAlert(type);
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text('Đã phát cảnh báo "${type.label}" tới cả đoàn!'),
                    backgroundColor: type.color,
                    duration: const Duration(seconds: 2),
                  ),
                );
              },
              borderRadius: BorderRadius.circular(18),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                decoration: BoxDecoration(
                  color: type.color.withValues(alpha: 0.22),
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(color: type.color.withValues(alpha: 0.7), width: 1),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(type.icon, color: type.color, size: 14),
                    const SizedBox(width: 4),
                    Text(
                      type.shortLabel,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 10.5,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        }),
        ],
      ),
    );
  }

  Widget _buildCircularBottomControls(
    BuildContext context,
    TrackingProvider tracking,
    MapSettingsProvider settings,
    GroupRideProvider group,
  ) {
    final isRecording = tracking.isRecording;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.92),
        borderRadius: BorderRadius.circular(40),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.16),
            blurRadius: 14,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          // Circular Vehicle Icon Picker (tap anytime — idle or mid-ride!)
          Tooltip(
            message: 'Đổi phương tiện (Đang chọn: ${settings.vehicleType.label})',
            child: InkWell(
              onTap: () => VehiclePickerSheet.show(context),
              customBorder: const CircleBorder(),
              child: Container(
                width: 48,
                height: 48,
                decoration: BoxDecoration(
                  color: settings.vehicleColor.withValues(alpha: 0.15),
                  shape: BoxShape.circle,
                  border: Border.all(color: settings.vehicleColor, width: 2),
                ),
                child: Icon(
                  settings.vehicleType.icon,
                  color: settings.vehicleColor,
                  size: 24,
                ),
              ),
            ),
          ),

          const SizedBox(width: 12),

          // Main Circular Play / Stop Button
          Tooltip(
            message: isRecording ? 'Kết thúc & Lưu hành trình' : 'Bắt đầu ghi hành trình',
            child: InkWell(
              onTap: (tracking.isStarting || tracking.isStopping)
                  ? null
                  : () => isRecording ? _onStopPressed(context) : _onPlayPressed(context),
              customBorder: const CircleBorder(),
              child: Container(
                width: 60,
                height: 60,
                decoration: BoxDecoration(
                  color: isRecording ? Colors.redAccent : AppTheme.primary,
                  shape: BoxShape.circle,
                  boxShadow: [
                    BoxShadow(
                      color: (isRecording ? Colors.redAccent : AppTheme.primary)
                          .withValues(alpha: 0.42),
                      blurRadius: 12,
                      offset: const Offset(0, 4),
                    ),
                  ],
                ),
                alignment: Alignment.center,
                child: (tracking.isStarting || tracking.isStopping)
                    ? const SizedBox(
                        width: 24,
                        height: 24,
                        child: CircularProgressIndicator(strokeWidth: 2.5, color: Colors.white),
                      )
                    : Icon(
                        isRecording ? Icons.stop_rounded : Icons.play_arrow_rounded,
                        color: Colors.white,
                        size: isRecording ? 34 : 38,
                      ),
              ),
            ),
          ),

          const SizedBox(width: 12),

          // Circular Group Ride ("Đi Đoàn") button with live member badge
          Tooltip(
            message: group.isInGroup
                ? 'Đang đi đoàn (${group.roomCode} • ${group.memberCount} xe)'
                : 'Đi theo đoàn (Tạo / Nhập mã phòng)',
            child: InkWell(
              onTap: () => GroupRideSheet.show(context, onFocusLocation: _focusMapOn),
              customBorder: const CircleBorder(),
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  Container(
                    width: 48,
                    height: 48,
                    decoration: BoxDecoration(
                      color: group.isInGroup
                          ? (group.separationWarnings.isNotEmpty
                              ? Colors.redAccent.withValues(alpha: 0.18)
                              : Colors.indigo.withValues(alpha: 0.16))
                          : Colors.grey.withValues(alpha: 0.12),
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: group.isInGroup
                            ? (group.separationWarnings.isNotEmpty
                                ? Colors.redAccent
                                : Colors.indigo)
                            : Colors.grey.shade500,
                        width: 2,
                      ),
                    ),
                    child: Icon(
                      Icons.groups_rounded,
                      color: group.isInGroup
                          ? (group.separationWarnings.isNotEmpty
                              ? Colors.redAccent
                              : Colors.indigo)
                          : Colors.grey.shade700,
                      size: 23,
                    ),
                  ),
                  if (group.isInGroup)
                    Positioned(
                      right: -3,
                      top: -3,
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
                        decoration: BoxDecoration(
                          color: group.separationWarnings.isNotEmpty
                              ? Colors.redAccent
                              : Colors.green,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: Colors.white, width: 1.5),
                        ),
                        child: Text(
                          '${group.memberCount}',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 9.5,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),

          // Compact round Pause/Resume & Check-in buttons while actively recording
          if (isRecording) ...[
            const SizedBox(width: 12),
            Tooltip(
              message: tracking.isPaused ? 'Tiếp tục ghi' : 'Tạm dừng',
              child: InkWell(
                onTap: () => tracking.isPaused
                    ? tracking.resumeTracking()
                    : tracking.pauseTracking(),
                customBorder: const CircleBorder(),
                child: Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    color: Colors.amber.withValues(alpha: 0.18),
                    shape: BoxShape.circle,
                    border: Border.all(color: Colors.amber.shade700, width: 1.8),
                  ),
                  child: Icon(
                    tracking.isPaused ? Icons.play_arrow_rounded : Icons.pause_rounded,
                    color: Colors.amber.shade800,
                    size: 22,
                  ),
                ),
              ),
            ),
            const SizedBox(width: 8),
            Tooltip(
              message: 'Check-in điểm đến nhanh',
              child: InkWell(
                onTap: () => _onAddWaypoint(context),
                customBorder: const CircleBorder(),
                child: Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    color: Colors.orange.withValues(alpha: 0.16),
                    shape: BoxShape.circle,
                    border: Border.all(color: Colors.orange.shade700, width: 1.8),
                  ),
                  child: Icon(
                    Icons.add_location_alt_rounded,
                    color: Colors.orange.shade800,
                    size: 21,
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _miniMetric(String label, String value, Color color) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: const TextStyle(fontSize: 9.5, color: Colors.white60, fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 1),
        Text(
          value,
          style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.bold, color: color),
        ),
      ],
    );
  }
}
