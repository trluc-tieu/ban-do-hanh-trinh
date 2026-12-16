import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../providers/tracking_provider.dart';
import '../services/location_service.dart';
import '../theme/app_theme.dart';
import 'info_help_button.dart';

/// Shows the state of every permission/setting background auto-tracking
/// ("canh gác ngầm") needs, each with a button to fix it, plus the guided
/// setup flow run when the user enables the feature.
///
/// Android only keeps a location app alive with the screen off when:
/// location "while in use" + notification (foreground-service notification)
/// + location "Allow all the time" + battery optimization disabled, and on
/// Samsung/Xiaomi/Oppo/Vivo/Huawei the app is also excluded from their own
/// sleeping-app / autostart restrictions.
class BackgroundTrackingPermissionsPanel extends StatefulWidget {
  const BackgroundTrackingPermissionsPanel({super.key});

  static final ValueNotifier<int> _refreshSignal = ValueNotifier<int>(0);

  /// Guided flow: GPS on -> location while-in-use -> notification ->
  /// "Cho phép mọi lúc" -> battery "Không hạn chế" -> manufacturer guide.
  static Future<void> runSetupWizard(BuildContext context) async {
    final location = LocationService();
    final tracking = Provider.of<TrackingProvider>(context, listen: false);

    try {
      var state = await location.getBackgroundTrackingPermissionState();
      if (!context.mounted) return;

      // 1. GPS switched on
      if (!state.locationServiceEnabled) {
        final go = await _explain(
          context,
          icon: Icons.gps_off_rounded,
          title: 'Bật GPS (Vị trí)',
          message: 'GPS của máy đang tắt. Hãy bật "Vị trí" để ứng dụng có thể canh gác và tự ghi hành trình.',
          confirmLabel: 'Mở cài đặt GPS',
        );
        if (go) await location.openLocationSettings();
        return; // continue after the user comes back (panel refreshes on resume)
      }

      // 2. Location while in use
      if (!state.locationGranted) {
        if (state.locationPermanentlyDenied) {
          if (!context.mounted) return;
          final go = await _explain(
            context,
            icon: Icons.location_disabled_rounded,
            title: 'Quyền vị trí đang bị chặn',
            message:
                'Bạn đã từ chối quyền vị trí. Mở Cài đặt ứng dụng > Quyền > Vị trí và chọn "Cho phép mọi lúc".',
            confirmLabel: 'Mở cài đặt',
          );
          if (go) await location.openAppSystemSettings();
          return;
        }
        final ok = await location.handleLocationPermission();
        if (!ok) {
          if (context.mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text('Cần quyền vị trí để canh gác ngầm và tự động ghi hành trình.'),
                backgroundColor: Colors.orange,
              ),
            );
          }
          return;
        }
        await tracking.ensureBackgroundMonitoringRunning();
        state = await location.getBackgroundTrackingPermissionState();
      }
      if (!context.mounted) return;

      // 3. Notification (needed for the persistent foreground-service notification)
      if (!state.notificationGranted) {
        await location.requestNotificationPermission();
      }
      if (!context.mounted) return;

      // 4. Background location "Allow all the time"
      if (!state.backgroundLocationGranted) {
        final go = await _explain(
          context,
          icon: Icons.my_location_rounded,
          title: 'Cho phép vị trí "mọi lúc"',
          message:
              'Để tự động ghi khi bạn tắt màn hình hoặc không mở ứng dụng, ở màn hình tiếp theo hãy chọn '
              '"Cho phép mọi lúc" (Allow all the time).\n\n'
              'Ứng dụng chỉ dùng vị trí để ghi hành trình của chính bạn, không gửi đi đâu.',
          confirmLabel: 'Tiếp tục',
        );
        if (go) await location.requestBackgroundLocationPermission();
      }
      if (!context.mounted) return;

      // 5. Battery optimization exemption
      state = await location.getBackgroundTrackingPermissionState();
      if (!context.mounted) return;
      if (!state.batteryOptimizationIgnored) {
        final go = await _explain(
          context,
          icon: Icons.battery_alert_rounded,
          title: 'Tắt tối ưu hoá pin',
          message:
              'Chế độ tiết kiệm pin của Android sẽ "đóng băng" ứng dụng khi tắt màn hình, làm việc canh gác ngầm bị dừng.\n\n'
              'Hãy chọn "Cho phép" ở hộp thoại tiếp theo (pin ứng dụng sẽ là "Không hạn chế").',
          confirmLabel: 'Tiếp tục',
        );
        if (go) await location.requestIgnoreBatteryOptimizations();
      }
      if (!context.mounted) return;

      // 6. Manufacturer specific restrictions
      await showManufacturerGuide(context);
      await tracking.ensureBackgroundMonitoringRunning();
    } catch (e) {
      debugPrint('Background tracking setup failed: $e');
    } finally {
      _refreshSignal.value++;
    }
  }

  static Future<bool> _explain(
    BuildContext context, {
    required IconData icon,
    required String title,
    required String message,
    required String confirmLabel,
  }) async {
    final result = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        title: Row(
          children: [
            Icon(icon, color: AppTheme.primary),
            const SizedBox(width: 10),
            Expanded(child: Text(title, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold))),
          ],
        ),
        content: Text(message, style: const TextStyle(fontSize: 13.5, height: 1.45)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Để sau')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(confirmLabel)),
        ],
      ),
    );
    return result == true;
  }

  /// Vietnamese guide for OEM battery killers (Samsung, Xiaomi, Oppo, ...).
  static Future<void> showManufacturerGuide(BuildContext context) async {
    Widget brand(String name, List<String> steps) => Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(name, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13.5)),
              const SizedBox(height: 4),
              ...steps.map(
                (s) => Padding(
                  padding: const EdgeInsets.only(bottom: 3),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('•  ', style: TextStyle(fontSize: 12.5)),
                      Expanded(child: Text(s, style: const TextStyle(fontSize: 12.5, height: 1.35))),
                    ],
                  ),
                ),
              ),
            ],
          ),
        );

    final openSettings = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        title: const Row(
          children: [
            Icon(Icons.phone_android_rounded, color: AppTheme.primary),
            SizedBox(width: 10),
            Expanded(
              child: Text(
                'Giữ ứng dụng chạy ngầm theo hãng máy',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
              ),
            ),
          ],
        ),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Nhiều hãng điện thoại tự tắt ứng dụng chạy ngầm dù đã cấp đủ quyền. Hãy làm thêm các bước sau cho máy của bạn:',
                style: TextStyle(fontSize: 13, height: 1.4),
              ),
              const SizedBox(height: 12),
              brand('Samsung (One UI)', const [
                'Cài đặt > Chăm sóc thiết bị / Pin > Giới hạn sử dụng nền: gỡ "Bản Đồ Hành Trình" khỏi "Ứng dụng ngủ" và "Ứng dụng ngủ sâu".',
                'Thêm ứng dụng vào "Ứng dụng không bao giờ ngủ".',
                'Cài đặt > Ứng dụng > Bản Đồ Hành Trình > Pin: chọn "Không hạn chế".',
              ]),
              brand('Xiaomi / Redmi / POCO (MIUI, HyperOS)', const [
                'Cài đặt > Ứng dụng > Quản lý ứng dụng > Bản Đồ Hành Trình: bật "Tự khởi chạy".',
                'Mục "Tiết kiệm pin": chọn "Không hạn chế".',
                'Mở đa nhiệm, nhấn giữ (hoặc kéo xuống) thẻ ứng dụng và chọn biểu tượng ổ khoá.',
              ]),
              brand('Oppo / Realme / OnePlus (ColorOS)', const [
                'Cài đặt > Ứng dụng > Bản Đồ Hành Trình > Mức sử dụng pin: bật "Cho phép hoạt động nền" và "Cho phép tự khởi động".',
                'Tắt "Tối ưu hoá pin" cho ứng dụng; khoá ứng dụng trong đa nhiệm.',
              ]),
              brand('Vivo / iQOO', const [
                'Cài đặt > Pin > Quản lý tiêu thụ điện nền: chọn "Cho phép chạy nền".',
                'Bật "Tự khởi động" cho Bản Đồ Hành Trình (i Manager > Quản lý ứng dụng).',
              ]),
              brand('Huawei / Honor', const [
                'Cài đặt > Pin > Khởi chạy ứng dụng: tắt "Quản lý tự động" và bật cả 3 mục cho Bản Đồ Hành Trình.',
              ]),
              const Text(
                'Lưu ý chung: không vuốt tắt ứng dụng trong màn hình đa nhiệm và không tắt thông báo "Bản Đồ Hành Trình đang hoạt động".',
                style: TextStyle(fontSize: 12.5, fontStyle: FontStyle.italic, height: 1.35),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Đã hiểu')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Mở cài đặt ứng dụng')),
        ],
      ),
    );
    if (openSettings == true) {
      await LocationService().openAppSystemSettings();
    }
  }

  @override
  State<BackgroundTrackingPermissionsPanel> createState() => _BackgroundTrackingPermissionsPanelState();
}

class _BackgroundTrackingPermissionsPanelState extends State<BackgroundTrackingPermissionsPanel>
    with WidgetsBindingObserver {
  final LocationService _location = LocationService();
  BackgroundTrackingPermissionState? _state;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    BackgroundTrackingPermissionsPanel._refreshSignal.addListener(_refresh);
    _refresh();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    BackgroundTrackingPermissionsPanel._refreshSignal.removeListener(_refresh);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // User may come back from a system settings page.
    if (state == AppLifecycleState.resumed) _refresh();
  }

  Future<void> _refresh() async {
    final s = await _location.getBackgroundTrackingPermissionState();
    if (!mounted) return;
    setState(() => _state = s);
    if (s.canMonitor) {
      // Permission might have just been granted: make sure the monitor runs.
      Provider.of<TrackingProvider>(context, listen: false).ensureBackgroundMonitoringRunning();
    }
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
    } catch (e) {
      debugPrint('Permission action failed: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
      await _refresh();
    }
  }

  Widget _row({
    required bool ok,
    required String title,
    required String okText,
    required String badText,
    required String buttonLabel,
    required Future<void> Function() onFix,
  }) {
    return ListTile(
      dense: true,
      visualDensity: VisualDensity.compact,
      contentPadding: const EdgeInsets.symmetric(horizontal: 16),
      leading: Icon(
        ok ? Icons.check_circle_rounded : Icons.error_outline_rounded,
        color: ok ? Colors.green : Colors.orange.shade700,
        size: 22,
      ),
      title: Text(title, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
      subtitle: Text(ok ? okText : badText, style: const TextStyle(fontSize: 11.5)),
      trailing: ok
          ? null
          : TextButton(
              onPressed: _busy ? null : () => _run(onFix),
              child: Text(buttonLabel, style: const TextStyle(fontSize: 12)),
            ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = _state;
    if (s == null) {
      return const Padding(
        padding: EdgeInsets.all(12),
        child: Center(child: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))),
      );
    }
    final tracking = Provider.of<TrackingProvider>(context);
    final running = tracking.isBackgroundMonitoringActive || tracking.isRecording;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 4, 0),
          child: Row(
            children: [
              Icon(
                running && s.allGranted ? Icons.shield_rounded : Icons.shield_outlined,
                size: 18,
                color: running && s.allGranted ? Colors.green : Colors.orange.shade700,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  !running
                      ? 'Canh gác ngầm chưa chạy — hãy cấp các quyền bên dưới'
                      : (s.allGranted
                          ? 'Đang canh gác ngầm • đã đủ quyền'
                          : 'Đang canh gác, nhưng có thể bị tắt khi tắt màn hình'),
                  style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                ),
              ),
              const InfoHelpButton(
                title: 'Vì sao cần các quyền này?',
                description:
                    'Android chỉ cho ứng dụng theo dõi vị trí khi tắt màn hình nếu có đủ: quyền vị trí "Cho phép mọi lúc", '
                    'quyền thông báo (để hiện thông báo thường trực) và không bị tối ưu hoá pin.',
                tips: [
                  'Samsung, Xiaomi, Oppo, Vivo... còn có chế độ "ngủ" riêng: xem mục Hướng dẫn theo hãng máy.',
                  'Khi đang canh gác sẽ luôn có thông báo "Bản Đồ Hành Trình đang hoạt động" — đừng tắt thông báo này.',
                ],
              ),
            ],
          ),
        ),
        if (!s.locationServiceEnabled)
          _row(
            ok: false,
            title: 'GPS (Vị trí)',
            okText: 'Đang bật',
            badText: 'GPS đang tắt',
            buttonLabel: 'Bật GPS',
            onFix: () async => _location.openLocationSettings(),
          ),
        _row(
          ok: s.locationGranted,
          title: '1. Quyền vị trí',
          okText: 'Đã cho phép',
          badText: s.locationPermanentlyDenied ? 'Đã bị chặn — mở cài đặt để cho phép' : 'Chưa cho phép',
          buttonLabel: s.locationPermanentlyDenied ? 'Mở cài đặt' : 'Cấp quyền',
          onFix: () async {
            if (s.locationPermanentlyDenied) {
              await _location.openAppSystemSettings();
            } else {
              await _location.handleLocationPermission();
            }
          },
        ),
        _row(
          ok: s.notificationGranted,
          title: '2. Thông báo',
          okText: 'Đã cho phép (thông báo thường trực khi chạy ngầm)',
          badText: 'Chưa cho phép — Android có thể dừng chạy ngầm',
          buttonLabel: 'Cấp quyền',
          onFix: () async => _location.requestNotificationPermission(),
        ),
        _row(
          ok: s.backgroundLocationGranted,
          title: '3. Vị trí "Cho phép mọi lúc"',
          okText: 'Đã cho phép',
          badText: 'Đang là "Chỉ khi dùng ứng dụng"',
          buttonLabel: 'Cho phép',
          onFix: () async {
            if (!s.locationGranted) {
              await _location.handleLocationPermission();
            }
            await _location.requestBackgroundLocationPermission();
          },
        ),
        _row(
          ok: s.batteryOptimizationIgnored,
          title: '4. Pin "Không hạn chế"',
          okText: 'Đã tắt tối ưu hoá pin',
          badText: 'Android có thể đóng băng ứng dụng khi tắt màn hình',
          buttonLabel: 'Tắt tối ưu',
          onFix: () async => _location.requestIgnoreBatteryOptimizations(),
        ),
        ListTile(
          dense: true,
          visualDensity: VisualDensity.compact,
          contentPadding: const EdgeInsets.symmetric(horizontal: 16),
          leading: const Icon(Icons.phone_android_rounded, color: AppTheme.primary, size: 22),
          title: const Text('5. Hướng dẫn theo hãng máy', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
          subtitle: const Text(
            'Samsung, Xiaomi, Oppo...: gỡ khỏi "Ứng dụng ngủ", bật tự khởi chạy',
            style: TextStyle(fontSize: 11.5),
          ),
          trailing: TextButton(
            onPressed: _busy
                ? null
                : () => _run(() => BackgroundTrackingPermissionsPanel.showManufacturerGuide(context)),
            child: const Text('Xem', style: TextStyle(fontSize: 12)),
          ),
        ),
      ],
    );
  }
}
