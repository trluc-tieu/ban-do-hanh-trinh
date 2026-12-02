import 'dart:async';
import 'package:flutter/material.dart';
import 'package:latlong2/latlong.dart';
import 'package:provider/provider.dart';
import '../models/group_ride.dart';
import '../providers/group_ride_provider.dart';
import '../providers/tracking_provider.dart';
import '../services/external_map_service.dart';
import '../services/group_route_service.dart';
import '../services/place_search_service.dart';
import '../theme/app_theme.dart';
import 'info_help_button.dart';

/// Modal sheet for Host to plan & share a convoy route, or for members to inspect stops.
class GroupRoutePlannerSheet extends StatefulWidget {
  final void Function(LatLng target)? onFocusLocation;

  const GroupRoutePlannerSheet({
    super.key,
    this.onFocusLocation,
  });

  static Future<void> show(
    BuildContext context, {
    void Function(LatLng target)? onFocusLocation,
  }) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => GroupRoutePlannerSheet(onFocusLocation: onFocusLocation),
    );
  }

  @override
  State<GroupRoutePlannerSheet> createState() => _GroupRoutePlannerSheetState();
}

class _GroupRoutePlannerSheetState extends State<GroupRoutePlannerSheet> {
  final TextEditingController _searchController = TextEditingController();
  final List<GroupPlannedStop> _stops = [];
  List<PlaceSearchResult> _searchResults = [];
  Timer? _debounce;
  bool _isSearching = false;
  bool _isBuildingRoute = false;
  bool _initialized = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_initialized) {
      final group = Provider.of<GroupRideProvider>(context, listen: false);
      if (group.plannedRoute != null && group.plannedRoute!.stops.isNotEmpty) {
        _stops.addAll(group.plannedRoute!.stops);
      } else {
        final tracking = Provider.of<TrackingProvider>(context, listen: false);
        final pos = tracking.currentPosition;
        if (pos != null) {
          _stops.add(GroupPlannedStop(
            name: 'Vị trí xuất phát',
            latitude: pos.latitude,
            longitude: pos.longitude,
          ));
        }
      }
      _initialized = true;
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  void _onSearchChanged(String query) {
    _debounce?.cancel();
    final trimmed = query.trim();
    if (trimmed.length < 2) {
      setState(() {
        _searchResults = [];
        _isSearching = false;
      });
      return;
    }

    _debounce = Timer(const Duration(milliseconds: 350), () async {
      if (!mounted) return;
      setState(() => _isSearching = true);
      final tracking = Provider.of<TrackingProvider>(context, listen: false);
      final pos = tracking.currentPosition;
      final results = await PlaceSearchService().searchPlaces(
        trimmed,
        biasLat: pos?.latitude,
        biasLng: pos?.longitude,
        limit: 6,
      );
      if (mounted) {
        setState(() {
          _searchResults = results;
          _isSearching = false;
        });
      }
    });
  }

  void _addStop(PlaceSearchResult place) {
    setState(() {
      _stops.add(GroupPlannedStop(
        name: place.name,
        latitude: place.latitude,
        longitude: place.longitude,
      ));
      _searchController.clear();
      _searchResults = [];
    });
  }

  void _addCurrentLocationStop() {
    final tracking = Provider.of<TrackingProvider>(context, listen: false);
    final pos = tracking.currentPosition;
    if (pos == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Chưa có tín hiệu GPS hiện tại.')),
      );
      return;
    }
    setState(() {
      _stops.insert(
        0,
        GroupPlannedStop(
          name: 'Vị trí hiện tại',
          latitude: pos.latitude,
          longitude: pos.longitude,
        ),
      );
    });
  }

  Future<void> _buildAndShareRoute() async {
    if (_stops.length < 2) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Cần ít nhất 2 điểm (Xuất phát & Điểm đến).')),
      );
      return;
    }

    setState(() => _isBuildingRoute = true);
    final group = Provider.of<GroupRideProvider>(context, listen: false);

    final route = await GroupRouteService.buildRoute(
      stops: List<GroupPlannedStop>.from(_stops),
      createdBy: group.myDisplayName,
    );
    group.setPlannedRoute(route);

    if (!mounted) return;
    setState(() => _isBuildingRoute = false);
    widget.onFocusLocation?.call(LatLng(_stops.first.latitude, _stops.first.longitude));
    Navigator.pop(context);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Đã chia sẻ lộ trình "${route.title}" (${route.distanceKm.toStringAsFixed(1)} km) cho cả đoàn!'),
        backgroundColor: Colors.amber.shade800,
      ),
    );
  }

  String _stopBadge(int index, int total) {
    if (index == 0) return 'A';
    if (index == total - 1) return 'B';
    return '$index';
  }

  @override
  Widget build(BuildContext context) {
    final group = Provider.of<GroupRideProvider>(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;
    final activeRoute = group.plannedRoute;

    return Container(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.of(context).size.height * 0.88,
      ),
      padding: EdgeInsets.only(bottom: bottomInset),
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF0F172A) : Colors.white,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
      ),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 42,
              height: 4,
              margin: const EdgeInsets.only(top: 10, bottom: 8),
              decoration: BoxDecoration(
                color: Colors.grey.withValues(alpha: 0.4),
                borderRadius: BorderRadius.circular(2),
              ),
            ),

            // Header
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 4),
              child: Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(9),
                    decoration: BoxDecoration(
                      color: Colors.amber.withValues(alpha: 0.16),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Icon(Icons.alt_route_rounded, color: Colors.amber.shade700, size: 22),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          group.isHost ? 'Lên Lộ Trình Đoàn' : 'Lộ Trình Đoàn',
                          style: const TextStyle(fontSize: 16.5, fontWeight: FontWeight.bold),
                        ),
                        if (activeRoute != null)
                          Text(
                            '${activeRoute.distanceKm.toStringAsFixed(1)} km • ${activeRoute.formattedDuration}',
                            style: TextStyle(fontSize: 11.5, color: Colors.amber.shade700, fontWeight: FontWeight.w600),
                          ),
                      ],
                    ),
                  ),
                  const InfoHelpButton(
                    title: 'Lộ trình chung của đoàn',
                    description:
                        'Trưởng đoàn tìm và thêm các điểm dừng theo thứ tự, hệ thống tự vẽ tuyến đường thực tế và đồng bộ tức thì lên bản đồ của mọi thành viên.',
                    tips: [
                      'Mọi người vào đoàn sau cũng tự động nhận được lộ trình này.',
                      'Chạm vào từng điểm dừng để xem trên bản đồ hoặc mở chỉ đường Google Maps.',
                    ],
                  ),
                  IconButton(
                    icon: const Icon(Icons.close_rounded),
                    onPressed: () => Navigator.pop(context),
                  ),
                ],
              ),
            ),
            const Divider(height: 12),

            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(18, 6, 18, 18),
                child: group.isHost
                    ? _buildHostEditor(context, group)
                    : _buildMemberViewer(context, activeRoute),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildHostEditor(BuildContext context, GroupRideProvider group) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Search box to add stops
        TextField(
          controller: _searchController,
          onChanged: _onSearchChanged,
          decoration: InputDecoration(
            hintText: 'Tìm điểm dừng / điểm đến...',
            prefixIcon: const Icon(Icons.search_rounded, size: 20),
            suffixIcon: _isSearching
                ? const Padding(
                    padding: EdgeInsets.all(12),
                    child: SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
                  )
                : (_searchController.text.isNotEmpty
                    ? IconButton(
                        icon: const Icon(Icons.clear, size: 18),
                        onPressed: () {
                          _searchController.clear();
                          setState(() => _searchResults = []);
                        },
                      )
                    : null),
            isDense: true,
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
          ),
        ),

        if (_searchResults.isNotEmpty)
          Container(
            margin: const EdgeInsets.only(top: 6),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: Colors.grey.withValues(alpha: 0.25)),
            ),
            child: Column(
              children: _searchResults.map((r) {
                return ListTile(
                  dense: true,
                  leading: const Icon(
                    Icons.place_rounded,
                    color: AppTheme.primary,
                    size: 19,
                  ),
                  title: Text(r.name, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                  subtitle: Text(
                    r.address,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 11),
                  ),
                  trailing: const Icon(Icons.add_circle_outline_rounded, color: AppTheme.primary, size: 20),
                  onTap: () => _addStop(r),
                );
              }).toList(),
            ),
          ),

        const SizedBox(height: 10),

        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: _addCurrentLocationStop,
            icon: const Icon(Icons.my_location_rounded, size: 16),
            label: const Text('Thêm vị trí hiện tại làm điểm đầu', style: TextStyle(fontSize: 12)),
          ),
        ),

        const SizedBox(height: 6),

        if (_stops.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 16),
            child: Text(
              'Chưa có điểm nào. Tìm kiếm địa điểm ở trên để thêm vào lộ trình.',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 12.5, color: Colors.grey),
            ),
          )
        else
          ...List.generate(_stops.length, (i) {
            final stop = _stops[i];
            final badge = _stopBadge(i, _stops.length);
            return Card(
              margin: const EdgeInsets.only(bottom: 8),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              child: ListTile(
                dense: true,
                leading: CircleAvatar(
                  radius: 14,
                  backgroundColor: i == 0
                      ? Colors.green
                      : (i == _stops.length - 1 ? Colors.redAccent : Colors.amber.shade700),
                  child: Text(
                    badge,
                    style: const TextStyle(color: Colors.white, fontSize: 11.5, fontWeight: FontWeight.bold),
                  ),
                ),
                title: Text(stop.name, style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600)),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (i > 0)
                      IconButton(
                        icon: const Icon(Icons.arrow_upward_rounded, size: 18),
                        tooltip: 'Đưa lên',
                        onPressed: () {
                          setState(() {
                            final item = _stops.removeAt(i);
                            _stops.insert(i - 1, item);
                          });
                        },
                      ),
                    IconButton(
                      icon: const Icon(Icons.delete_outline, size: 18, color: Colors.redAccent),
                      tooltip: 'Xoá điểm',
                      onPressed: () => setState(() => _stops.removeAt(i)),
                    ),
                  ],
                ),
              ),
            );
          }),

        const SizedBox(height: 14),

        FilledButton.icon(
          onPressed: (_isBuildingRoute || _stops.length < 2) ? null : _buildAndShareRoute,
          style: FilledButton.styleFrom(
            backgroundColor: Colors.amber.shade700,
            padding: const EdgeInsets.symmetric(vertical: 13),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          ),
          icon: _isBuildingRoute
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                )
              : const Icon(Icons.share_location_rounded, size: 20),
          label: const Text('Tính đường & Chia sẻ cho đoàn', style: TextStyle(fontWeight: FontWeight.bold)),
        ),

        if (group.plannedRoute != null) ...[
          const SizedBox(height: 8),
          TextButton.icon(
            onPressed: () {
              group.clearPlannedRoute();
              Navigator.pop(context);
            },
            icon: const Icon(Icons.clear_rounded, color: Colors.redAccent, size: 18),
            label: const Text('Xoá lộ trình hiện tại', style: TextStyle(color: Colors.redAccent)),
          ),
        ],
      ],
    );
  }

  Widget _buildMemberViewer(BuildContext context, GroupPlannedRoute? route) {
    if (route == null || route.stops.isEmpty) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 24),
        child: Text(
          'Trưởng đoàn chưa chia sẻ lộ trình nào.',
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 13, color: Colors.grey),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ...List.generate(route.stops.length, (i) {
          final stop = route.stops[i];
          final badge = _stopBadge(i, route.stops.length);
          return Card(
            margin: const EdgeInsets.only(bottom: 8),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            child: ListTile(
              dense: true,
              leading: CircleAvatar(
                radius: 14,
                backgroundColor: i == 0
                    ? Colors.green
                    : (i == route.stops.length - 1 ? Colors.redAccent : Colors.amber.shade700),
                child: Text(
                  badge,
                  style: const TextStyle(color: Colors.white, fontSize: 11.5, fontWeight: FontWeight.bold),
                ),
              ),
              title: Text(stop.name, style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600)),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (widget.onFocusLocation != null)
                    IconButton(
                      icon: const Icon(Icons.my_location_rounded, color: AppTheme.primary, size: 19),
                      tooltip: 'Xem trên bản đồ',
                      onPressed: () {
                        Navigator.pop(context);
                        widget.onFocusLocation!(LatLng(stop.latitude, stop.longitude));
                      },
                    ),
                  IconButton(
                    icon: const Icon(Icons.directions_rounded, color: Colors.blue, size: 20),
                    tooltip: 'Mở Google Maps',
                    onPressed: () => ExternalMapService().openGoogleMaps(
                      stop.latitude,
                      stop.longitude,
                      label: stop.name,
                    ),
                  ),
                ],
              ),
            ),
          );
        }),
      ],
    );
  }
}
