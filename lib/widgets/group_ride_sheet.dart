import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:latlong2/latlong.dart';
import 'package:provider/provider.dart';
import 'package:share_plus/share_plus.dart';
import '../models/group_ride.dart';
import '../models/vehicle_type.dart';
import '../providers/group_ride_provider.dart';
import '../providers/map_settings_provider.dart';
import '../providers/tracking_provider.dart';
import '../theme/app_theme.dart';
import 'group_route_planner_sheet.dart';
import 'info_help_button.dart';

/// Bottom sheet for creating/joining a Group Ride convoy, viewing live members,
/// tuning separation alerts, sending quick alerts, and 1-tap calling teammates.
class GroupRideSheet extends StatefulWidget {
  final void Function(LatLng target)? onFocusLocation;

  const GroupRideSheet({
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
      builder: (_) => GroupRideSheet(onFocusLocation: onFocusLocation),
    );
  }

  @override
  State<GroupRideSheet> createState() => _GroupRideSheetState();
}

class _GroupRideSheetState extends State<GroupRideSheet> {
  final TextEditingController _nameController = TextEditingController();
  final TextEditingController _phoneController = TextEditingController();
  final TextEditingController _codeController = TextEditingController();
  double _selectedSepMeters = 1500.0;
  bool _initialized = false;

  static const List<double> _sepOptions = [500, 1000, 1500, 3000, 5000];

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_initialized) {
      final group = Provider.of<GroupRideProvider>(context, listen: false);
      _nameController.text = group.myDisplayName;
      _phoneController.text = group.myPhoneNumber;
      _selectedSepMeters = group.separationAlertMeters;
      _initialized = true;
    }
  }

  @override
  void dispose() {
    _nameController.dispose();
    _phoneController.dispose();
    _codeController.dispose();
    super.dispose();
  }

  String _formatDistance(double meters) {
    if (meters < 1000) return '${meters.round()} m';
    return '${(meters / 1000.0).toStringAsFixed(1)} km';
  }

  Future<void> _onCreateGroup() async {
    final group = Provider.of<GroupRideProvider>(context, listen: false);
    final settings = Provider.of<MapSettingsProvider>(context, listen: false);
    final tracking = Provider.of<TrackingProvider>(context, listen: false);

    final ok = await group.createGroup(
      displayName: _nameController.text,
      phoneNumber: _phoneController.text,
      vehicleType: settings.vehicleType,
      vehicleColor: settings.vehicleColor,
      brokerConfig: settings.mqttBrokerConfig,
      separationAlertMeters: _selectedSepMeters,
      initialLat: tracking.currentPosition?.latitude,
      initialLng: tracking.currentPosition?.longitude,
    );

    if (!ok && mounted && group.lastError != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(group.lastError!), backgroundColor: Colors.redAccent),
      );
    }
  }

  Future<void> _onJoinGroup() async {
    final group = Provider.of<GroupRideProvider>(context, listen: false);
    final settings = Provider.of<MapSettingsProvider>(context, listen: false);
    final tracking = Provider.of<TrackingProvider>(context, listen: false);

    final ok = await group.joinGroup(
      roomCode: _codeController.text,
      displayName: _nameController.text,
      phoneNumber: _phoneController.text,
      vehicleType: settings.vehicleType,
      vehicleColor: settings.vehicleColor,
      brokerConfig: settings.mqttBrokerConfig,
      initialLat: tracking.currentPosition?.latitude,
      initialLng: tracking.currentPosition?.longitude,
    );

    if (!ok && mounted && group.lastError != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(group.lastError!), backgroundColor: Colors.redAccent),
      );
    }
  }

  void _copyRoomCode(String code) {
    Clipboard.setData(ClipboardData(text: code));
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Đã sao chép mã đoàn: $code'),
        duration: const Duration(seconds: 2),
      ),
    );
  }

  void _shareRoomCode(String code) {
    SharePlus.instance.share(
      ShareParams(
        text: 'Tham gia đoàn hành trình cùng mình trên app Bản Đồ Hành Trình!\nMã phòng đoàn: $code',
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final group = Provider.of<GroupRideProvider>(context);
    final settings = Provider.of<MapSettingsProvider>(context);
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;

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
            // Drag handle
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
                      color: AppTheme.primary.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: const Icon(Icons.groups_rounded, color: AppTheme.primary, size: 22),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          group.isInGroup ? 'Đang Đi Đoàn (${group.memberCount} xe)' : 'Đi Theo Đoàn (4G • E2EE)',
                          style: const TextStyle(fontSize: 16.5, fontWeight: FontWeight.bold),
                        ),
                        const SizedBox(height: 2),
                        Row(
                          children: [
                            Icon(
                              Icons.lock_rounded,
                              size: 12,
                              color: group.isConnected ? Colors.green : Colors.grey,
                            ),
                            const SizedBox(width: 4),
                            Flexible(
                              child: Text(
                                group.isInGroup
                                    ? (group.isConnected
                                        ? 'Mã hóa AES-256 • ${group.activeBrokerHost}'
                                        : 'Đang kết nối lại 4G...')
                                    : (settings.mqttBrokerConfig.isCustomBroker
                                        ? 'Mã hóa AES-256 • ${settings.mqttBrokerConfig.effectiveHost}'
                                        : 'Mã hóa AES-256 • Kênh HTTPS 443 (Wi-Fi / 4G)'),
                                style: const TextStyle(fontSize: 11, color: Colors.grey),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  const InfoHelpButton(
                    title: 'Đi Theo Đoàn & Bảo mật E2EE',
                    description:
                        'Chia sẻ vị trí trực tiếp theo thời gian thực qua mạng Wi-Fi hoặc 4G mà không cần thuê máy chủ riêng.',
                    tips: [
                      'Mọi tọa độ, tên, SĐT và giọng nói được mã hóa AES-256-CBC + HMAC-SHA256 ngay trên máy.',
                      'Máy chủ chỉ chuyển tiếp trên RAM, không lưu lịch sử và không đọc được vị trí của bạn.',
                      'Chạm 1 lần nút Nói trên bản đồ để mở bộ đàm — tự ngắt sau ~1.6 giây ngừng nói.',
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
                child: group.isInGroup
                    ? _buildActiveGroupBody(context, group)
                    : _buildLobbyBody(context, group),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildLobbyBody(BuildContext context, GroupRideProvider group) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (group.lastError != null)
          Container(
            margin: const EdgeInsets.only(bottom: 12),
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: Colors.red.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: Colors.redAccent.withValues(alpha: 0.4)),
            ),
            child: Row(
              children: [
                const Icon(Icons.error_outline, color: Colors.redAccent, size: 18),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    group.lastError!,
                    style: const TextStyle(fontSize: 12, color: Colors.redAccent),
                  ),
                ),
              ],
            ),
          ),

        // Rider profile fields
        Row(
          children: [
            Expanded(
              flex: 6,
              child: TextField(
                controller: _nameController,
                decoration: InputDecoration(
                  labelText: 'Tên của bạn trong đoàn',
                  prefixIcon: const Icon(Icons.person_outline, size: 18),
                  isDense: true,
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              flex: 5,
              child: TextField(
                controller: _phoneController,
                keyboardType: TextInputType.phone,
                decoration: InputDecoration(
                  labelText: 'SĐT (tuỳ chọn)',
                  hintText: 'Để gọi nhanh',
                  prefixIcon: const Icon(Icons.phone_outlined, size: 18),
                  isDense: true,
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 16),

        // Card 1: Create Group (Host)
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: AppTheme.primary.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: AppTheme.primary.withValues(alpha: 0.3)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Row(
                children: [
                  Icon(Icons.star_rounded, color: AppTheme.primary, size: 20),
                  SizedBox(width: 8),
                  Text(
                    'Làm Trưởng Đoàn (Tạo Mã Mới)',
                    style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              const Text(
                'Ngưỡng tự động báo lạc đoàn khi xe tụt lại:',
                style: TextStyle(fontSize: 12, color: Colors.grey),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: _sepOptions.map((m) {
                  final selected = _selectedSepMeters == m;
                  return ChoiceChip(
                    label: Text(_formatDistance(m), style: const TextStyle(fontSize: 11.5)),
                    selected: selected,
                    selectedColor: AppTheme.primary.withValues(alpha: 0.22),
                    onSelected: group.isConnecting ? null : (_) => setState(() => _selectedSepMeters = m),
                  );
                }).toList(),
              ),
              const SizedBox(height: 12),
              ElevatedButton.icon(
                onPressed: group.isConnecting ? null : _onCreateGroup,
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppTheme.primary,
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                ),
                icon: group.isConnecting
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                      )
                    : const Icon(Icons.add_circle_outline_rounded, size: 20),
                label: const Text('Tạo phòng đoàn ngay', style: TextStyle(fontWeight: FontWeight.bold)),
              ),
            ],
          ),
        ),

        const SizedBox(height: 14),

        // Card 2: Join existing Group
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: Colors.indigo.withValues(alpha: 0.07),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: Colors.indigo.withValues(alpha: 0.28)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Row(
                children: [
                  Icon(Icons.login_rounded, color: Colors.indigoAccent, size: 20),
                  SizedBox(width: 8),
                  Text(
                    'Tham Gia Đoàn Có Sẵn',
                    style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _codeController,
                      textCapitalization: TextCapitalization.characters,
                      maxLength: 8,
                      decoration: InputDecoration(
                        counterText: '',
                        hintText: 'Nhập mã 6 ký tự (VD: K7M4P9)',
                        prefixIcon: const Icon(Icons.vpn_key_outlined, size: 18),
                        isDense: true,
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  ElevatedButton(
                    onPressed: group.isConnecting ? null : _onJoinGroup,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.indigo,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 13),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                    ),
                    child: const Text('Vào đoàn', style: TextStyle(fontWeight: FontWeight.bold)),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildActiveGroupBody(BuildContext context, GroupRideProvider group) {
    final members = group.allMembers;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Room Code Hero Card
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            gradient: const LinearGradient(
              colors: [Color(0xFF0F172A), Color(0xFF1E293B)],
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: AppTheme.primary.withValues(alpha: 0.45)),
          ),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      group.isHost ? 'MÃ PHÒNG ĐOÀN (BẠN LÀ HOST)' : 'MÃ PHÒNG ĐOÀN',
                      style: const TextStyle(
                        color: Colors.white60,
                        fontSize: 10.5,
                        fontWeight: FontWeight.bold,
                        letterSpacing: 0.8,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      group.roomCode,
                      style: const TextStyle(
                        color: AppTheme.discoveryNeon,
                        fontSize: 26,
                        fontWeight: FontWeight.w900,
                        letterSpacing: 4,
                      ),
                    ),
                  ],
                ),
              ),
              IconButton(
                onPressed: () => _copyRoomCode(group.roomCode),
                tooltip: 'Sao chép mã',
                style: IconButton.styleFrom(backgroundColor: Colors.white12),
                icon: const Icon(Icons.copy_rounded, color: Colors.white, size: 18),
              ),
              const SizedBox(width: 6),
              IconButton(
                onPressed: () => _shareRoomCode(group.roomCode),
                tooltip: 'Chia sẻ mã đoàn',
                style: IconButton.styleFrom(backgroundColor: AppTheme.primary),
                icon: const Icon(Icons.share_rounded, color: Colors.white, size: 18),
              ),
            ],
          ),
        ),

        const SizedBox(height: 14),

        // Quick 1-Tap Alert Buttons
        const Text(
          'Phát cảnh báo nhanh cho cả đoàn:',
          style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 8),
        Row(
          children: GroupAlertType.values.map((type) {
            return Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 3),
                child: InkWell(
                  onTap: () {
                    group.sendAlert(type);
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text('Đã gửi cảnh báo "${type.label}" tới cả đoàn!'),
                        backgroundColor: type.color,
                        duration: const Duration(seconds: 2),
                      ),
                    );
                  },
                  borderRadius: BorderRadius.circular(12),
                  child: Container(
                    padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 4),
                    decoration: BoxDecoration(
                      color: type.color.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: type.color.withValues(alpha: 0.5)),
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(type.icon, color: type.color, size: 22),
                        const SizedBox(height: 4),
                        Text(
                          type.shortLabel,
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.bold,
                            color: type.color,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            );
          }).toList(),
        ),

        // Shared Convoy Planned Route Card
        const SizedBox(height: 14),
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: Colors.amber.withValues(alpha: 0.10),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: Colors.amber.withValues(alpha: 0.4)),
          ),
          child: Row(
            children: [
              Icon(Icons.alt_route_rounded, color: Colors.amber.shade700, size: 22),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      group.plannedRoute != null
                          ? group.plannedRoute!.title
                          : 'Lộ trình đoàn',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13.5),
                    ),
                    Text(
                      group.plannedRoute != null
                          ? '${group.plannedRoute!.distanceKm.toStringAsFixed(1)} km • ${group.plannedRoute!.formattedDuration} (${group.plannedRoute!.stops.length} điểm)'
                          : (group.isHost ? 'Chưa lên lộ trình chung' : 'Trưởng đoàn chưa chia sẻ'),
                      style: const TextStyle(fontSize: 11.5, color: Colors.grey),
                    ),
                  ],
                ),
              ),
              if (group.isHost || group.plannedRoute != null)
                FilledButton(
                  onPressed: () {
                    Navigator.pop(context);
                    GroupRoutePlannerSheet.show(
                      context,
                      onFocusLocation: widget.onFocusLocation,
                    );
                  },
                  style: FilledButton.styleFrom(
                    backgroundColor: Colors.amber.shade700,
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    minimumSize: Size.zero,
                  ),
                  child: Text(
                    group.isHost
                        ? (group.plannedRoute != null ? 'Sửa' : 'Lên tuyến')
                        : 'Xem',
                    style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
                  ),
                ),
            ],
          ),
        ),

        // Host Separation Threshold Control
        if (group.isHost) ...[
          const SizedBox(height: 14),
          Row(
            children: [
              const Icon(Icons.radar_rounded, size: 16, color: Colors.orange),
              const SizedBox(width: 6),
              Text(
                'Báo lạc đoàn khi cách > ${_formatDistance(group.separationAlertMeters)}:',
                style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: _sepOptions.map((m) {
              return ChoiceChip(
                label: Text(_formatDistance(m), style: const TextStyle(fontSize: 11)),
                selected: group.separationAlertMeters == m,
                selectedColor: Colors.orange.withValues(alpha: 0.22),
                onSelected: (_) => group.updateSeparationThreshold(m),
              );
            }).toList(),
          ),
        ],

        const SizedBox(height: 14),

        // Member List
        Text(
          'Thành viên trong đoàn (${members.length})',
          style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 8),
        ...members.map((m) {
          final isMe = m.memberId == group.myMemberId;
          final dist = isMe ? 0.0 : group.distanceToMemberMeters(m);
          final fresh = m.isSignalFresh();
          final tooFar = dist != null && dist > group.separationAlertMeters;
          final isAlerted = !isMe && (!fresh || tooFar);

          return Card(
            margin: const EdgeInsets.only(bottom: 8),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
              side: BorderSide(
                color: isAlerted ? Colors.redAccent : Colors.grey.withValues(alpha: 0.18),
                width: isAlerted ? 1.5 : 1,
              ),
            ),
            child: ListTile(
              dense: true,
              leading: CircleAvatar(
                backgroundColor: m.color.withValues(alpha: 0.18),
                child: Icon(m.vehicleType.icon, color: m.color, size: 20),
              ),
              title: Row(
                children: [
                  Flexible(
                    child: Text(
                      m.displayName,
                      style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (m.isHost) ...[
                    const SizedBox(width: 6),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                      decoration: BoxDecoration(
                        color: Colors.amber.withValues(alpha: 0.22),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: const Text(
                        'HOST',
                        style: TextStyle(fontSize: 9.5, fontWeight: FontWeight.w800, color: Colors.amber),
                      ),
                    ),
                  ],
                  if (isMe) ...[
                    const SizedBox(width: 6),
                    const Text('(Bạn)', style: TextStyle(fontSize: 11, color: Colors.grey)),
                  ],
                  if (m.batteryPercent != null) ...[
                    const SizedBox(width: 6),
                    Icon(
                      m.batteryPercent! <= 20
                          ? Icons.battery_alert_rounded
                          : Icons.battery_std_rounded,
                      size: 13,
                      color: m.batteryPercent! <= 20 ? Colors.redAccent : Colors.green,
                    ),
                    Text(
                      '${m.batteryPercent}%',
                      style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w600,
                        color: m.batteryPercent! <= 20 ? Colors.redAccent : Colors.grey,
                      ),
                    ),
                  ],
                ],
              ),
              subtitle: Text(
                isMe
                    ? '${m.speedKmh.toStringAsFixed(0)} km/h • Đang phát tín hiệu'
                    : !fresh
                        ? '⚠️ Mất tín hiệu ${m.secondsSinceUpdate() ~/ 60} phút trước'
                        : '${m.speedKmh.toStringAsFixed(0)} km/h • ${dist != null ? "Cách ${_formatDistance(dist)}" : "Đang định vị..."}${tooFar ? " ⚠️ Lạc đoàn!" : ""}',
                style: TextStyle(
                  fontSize: 11.5,
                  color: isAlerted ? Colors.redAccent : Colors.grey,
                  fontWeight: isAlerted ? FontWeight.w600 : FontWeight.normal,
                ),
              ),
              trailing: isMe
                  ? null
                  : Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (m.hasValidLocation && widget.onFocusLocation != null)
                          IconButton(
                            icon: const Icon(Icons.my_location_rounded, color: AppTheme.primary, size: 20),
                            tooltip: 'Xem trên bản đồ',
                            onPressed: () {
                              Navigator.pop(context);
                              widget.onFocusLocation!(LatLng(m.latitude, m.longitude));
                            },
                          ),
                        if (m.phoneNumber != null && m.phoneNumber!.isNotEmpty)
                          IconButton(
                            icon: const Icon(Icons.call_rounded, color: Colors.green, size: 20),
                            tooltip: 'Gọi điện cho ${m.displayName}',
                            onPressed: () => group.callMember(m.phoneNumber!),
                          ),
                      ],
                    ),
            ),
          );
        }),

        // Walkie-Talkie Auto-play toggle with (?) info
        Row(
          children: [
            Expanded(
              child: SwitchListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                secondary: Icon(
                  group.autoPlayVoice ? Icons.volume_up_rounded : Icons.volume_off_rounded,
                  color: group.autoPlayVoice ? AppTheme.primary : Colors.grey,
                ),
                title: const Text('Tự phát bộ đàm', style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600)),
                value: group.autoPlayVoice,
                onChanged: group.setAutoPlayVoice,
              ),
            ),
            const InfoHelpButton(
              title: 'Bộ đàm 1-chạm rảnh tay',
              description:
                  'Chạm 1 lần nút Nói trên bản đồ để bắt đầu nói. Sau khi bạn dứt câu ~1.6 giây, bộ đàm sẽ tự ngắt và gửi ngay cho cả đoàn.',
              tips: ['Khi bật "Tự phát bộ đàm", tin nhắn thoại mới sẽ tự phát qua loa ngoài hoặc tai nghe Bluetooth ngay cả khi tắt màn hình hoặc thoát giao diện chính.'],
            ),
          ],
        ),

        // Floating Bubble Overlay toggle (Zalo/Messenger style over other apps)
        Row(
          children: [
            Expanded(
              child: SwitchListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                secondary: Icon(
                  Icons.bubble_chart_rounded,
                  color: group.bubbleEnabled ? AppTheme.primary : Colors.grey,
                ),
                title: const Text('Bong bóng nổi trên app khác', style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600)),
                value: group.bubbleEnabled,
                onChanged: (val) async {
                  await group.setBubbleEnabled(val);
                  if (val && !group.hasOverlayPermission) {
                    await group.requestOverlayPermission();
                  }
                },
              ),
            ),
            const InfoHelpButton(
              title: 'Bong bóng nổi kiểu Zalo / Messenger',
              description:
                  'Hiển thị bong bóng tròn nổi trên các ứng dụng khác (như Google Maps) để bạn không cần quay lại app.',
              tips: [
                'Khi đội viên bấm SOS, Đổ xăng, Nghỉ chân hoặc Đợi đoàn, thông báo sẽ bật nổi cạnh bong bóng.',
                'Chạm vào bong bóng để xem lịch sử cảnh báo, gửi cảnh báo nhanh hoặc bấm bộ đàm 1 chạm.',
              ],
            ),
          ],
        ),
        if (group.bubbleEnabled && !group.hasOverlayPermission)
          Container(
            margin: const EdgeInsets.only(bottom: 8),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: Colors.amber.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: Colors.amber.withValues(alpha: 0.5)),
            ),
            child: Row(
              children: [
                const Icon(Icons.layers_rounded, color: Colors.amber, size: 18),
                const SizedBox(width: 8),
                const Expanded(
                  child: Text(
                    'Chưa cấp quyền vẽ trên ứng dụng khác.',
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                  ),
                ),
                TextButton(
                  onPressed: () async {
                    await group.requestOverlayPermission();
                  },
                  child: const Text('Cấp quyền'),
                ),
              ],
            ),
          ),

        if (group.recentVoices.isNotEmpty) ...[
          const SizedBox(height: 6),
          const Text(
            'Tin nhắn thoại bộ đàm gần đây',
            style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 6),
          ...group.recentVoices.take(5).map((v) => Container(
                margin: const EdgeInsets.only(bottom: 6),
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(
                  color: AppTheme.primary.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Row(
                  children: [
                    IconButton(
                      icon: const Icon(Icons.play_circle_fill_rounded, color: AppTheme.primary, size: 24),
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(),
                      onPressed: () => group.playVoiceMessage(v),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        '${v.senderName} • ${(v.durationMs / 1000).toStringAsFixed(1)}s',
                        style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                      ),
                    ),
                    Text(
                      DateFormat('HH:mm').format(v.timestamp),
                      style: const TextStyle(fontSize: 11, color: Colors.grey),
                    ),
                  ],
                ),
              )),
        ],

        // Recent alerts log
        if (group.recentAlerts.isNotEmpty) ...[
          const SizedBox(height: 10),
          const Text(
            'Cảnh báo gần đây',
            style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 6),
          ...group.recentAlerts.take(5).map((a) => Container(
                margin: const EdgeInsets.only(bottom: 6),
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                decoration: BoxDecoration(
                  color: a.type.color.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Row(
                  children: [
                    Icon(a.type.icon, color: a.type.color, size: 18),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        '${a.senderName}: ${a.type.label}',
                        style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                      ),
                    ),
                    Text(
                      DateFormat('HH:mm').format(a.timestamp),
                      style: const TextStyle(fontSize: 11, color: Colors.grey),
                    ),
                  ],
                ),
              )),
        ],

        const SizedBox(height: 14),

        // Leave / Disband button
        OutlinedButton.icon(
          // Disabled while leaving: a double tap used to run the teardown twice and pop
          // the main route underneath the sheet.
          onPressed: group.isLeaving
              ? null
              : () async {
                  final route = ModalRoute.of(context);
                  final navigator = Navigator.of(context);
                  await group.leaveOrDisbandGroup();
                  // Only close this sheet if it is still the top-most route.
                  if (route != null && route.isCurrent) {
                    navigator.maybePop();
                  }
                },
          style: OutlinedButton.styleFrom(
            foregroundColor: Colors.redAccent,
            side: const BorderSide(color: Colors.redAccent),
            padding: const EdgeInsets.symmetric(vertical: 12),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          ),
          icon: group.isLeaving
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : Icon(group.isHost ? Icons.cancel_outlined : Icons.logout_rounded, size: 18),
          label: Text(
            group.isLeaving
                ? 'Đang rời đoàn...'
                : (group.isHost ? 'Giải tán đoàn & Xóa dữ liệu phòng' : 'Rời khỏi đoàn'),
            style: const TextStyle(fontWeight: FontWeight.bold),
          ),
        ),
      ],
    );
  }
}
