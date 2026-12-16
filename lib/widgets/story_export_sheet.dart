import 'dart:io';
import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';
import '../models/track_point.dart';
import '../models/trip.dart';
import '../models/waypoint.dart';
import '../services/external_map_service.dart';
import '../services/recap_card_service.dart';
import '../services/story_video_service.dart';
import 'info_help_button.dart';

class StoryExportSheet extends StatefulWidget {
  final Trip trip;
  final List<TrackPoint> points;
  final List<Waypoint> waypoints;

  const StoryExportSheet({
    super.key,
    required this.trip,
    required this.points,
    required this.waypoints,
  });

  static Future<void> show(
    BuildContext context, {
    required Trip trip,
    required List<TrackPoint> points,
    required List<Waypoint> waypoints,
  }) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => StoryExportSheet(
        trip: trip,
        points: points,
        waypoints: waypoints,
      ),
    );
  }

  @override
  State<StoryExportSheet> createState() => _StoryExportSheetState();
}

class _StoryExportSheetState extends State<StoryExportSheet> {
  late final List<Waypoint> _availablePhotos;
  final Set<Waypoint> _selectedPhotos = {};
  String _selectedAudio = 'chill'; // 'chill', 'upbeat', 'none'

  bool _isExporting = false;
  double _progress = 0.0;
  String _statusText = '';
  StoryExportResult? _exportResult;
  File? _standaloneRecapFile;
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    // Filter waypoints that have an existing photo file
    _availablePhotos = widget.waypoints.where((wp) {
      if (wp.photoPath == null || wp.photoPath!.trim().isEmpty) return false;
      return File(wp.photoPath!).existsSync();
    }).toList();

    // Default select up to 5 first photos
    for (int i = 0; i < _availablePhotos.length && i < 5; i++) {
      _selectedPhotos.add(_availablePhotos[i]);
    }
  }

  Future<void> _startExportStory() async {
    if (widget.points.length < 2) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Hành trình quá ngắn để tạo video.')),
      );
      return;
    }

    setState(() {
      _isExporting = true;
      _progress = 0.0;
      _statusText = 'Bắt đầu chuẩn bị video...';
      _exportResult = null;
      _errorMessage = null;
    });

    try {
      final result = await StoryVideoService.exportStoryVideoAndRecap(
        trip: widget.trip,
        points: widget.points,
        selectedPhotos: _selectedPhotos.toList(),
        audioTheme: _selectedAudio,
        onProgress: (p, msg) {
          if (mounted) {
            setState(() {
              _progress = p;
              _statusText = msg;
            });
          }
        },
      );

      if (mounted) {
        setState(() {
          _isExporting = false;
          _exportResult = result;
          _progress = 1.0;
          _statusText = 'Hoàn tất!';
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _isExporting = false;
          _errorMessage = 'Lỗi tạo video: $e';
        });
      }
    }
  }

  Future<void> _exportStandaloneRecap() async {
    setState(() {
      _isExporting = true;
      _progress = 0.3;
      _statusText = 'Đang vẽ ảnh chốt sổ độ nét cao 1080x1920...';
      _errorMessage = null;
    });

    try {
      final pngBytes = await RecapCardService.generateRecapCardPng(
        trip: widget.trip,
        points: widget.points,
        selectedPhotos: _selectedPhotos.toList(),
      );

      final file = await RecapCardService.saveRecapCardToDisk(
        trip: widget.trip,
        pngBytes: pngBytes,
      );

      // Save to device gallery
      await StoryVideoService.saveMediaToGallery(
        file.path,
        isVideo: false,
        title: 'Recap_${widget.trip.id}',
      );

      if (mounted) {
        setState(() {
          _isExporting = false;
          _standaloneRecapFile = file;
          _progress = 1.0;
          _statusText = 'Đã lưu ảnh chốt sổ vào Thư viện!';
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _isExporting = false;
          _errorMessage = 'Lỗi vẽ ảnh chốt sổ: $e';
        });
      }
    }
  }

  void _shareBoth() {
    if (_exportResult == null) return;
    Share.shareXFiles(
      [
        XFile(_exportResult!.videoFile.path),
        XFile(_exportResult!.recapImageFile.path),
      ],
      text: 'Hành trình "${widget.trip.title}" • Tạo bởi Bản Đồ Hành Trình 🚀',
    );
  }

  void _shareRecapOnly(File recapFile) {
    Share.shareXFiles(
      [XFile(recapFile.path)],
      text: 'Ảnh chốt sổ hành trình "${widget.trip.title}" 📸',
    );
  }

  @override
  Widget build(BuildContext context) {
    final maxHeight = MediaQuery.of(context).size.height * 0.90;

    return Container(
      constraints: BoxConstraints(maxHeight: maxHeight),
      decoration: const BoxDecoration(
        color: Color(0xFF0F172A), // Dark luxury theme
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Drag handle
              Center(
                child: Container(
                  width: 44,
                  height: 4,
                  margin: const EdgeInsets.only(bottom: 12),
                  decoration: BoxDecoration(
                    color: Colors.white24,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),

              // Header
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      gradient: const LinearGradient(
                        colors: [Color(0xFF38BDF8), Color(0xFF818CF8)],
                      ),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: const Icon(Icons.movie_creation_rounded, color: Colors.white, size: 22),
                  ),
                  const SizedBox(width: 12),
                  const Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Tạo Story & Ảnh Chốt Sổ',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 17,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        SizedBox(height: 2),
                        Text(
                          'Dọc 9:16 chuẩn TikTok, Reels, Story Zalo & Insta',
                          style: TextStyle(
                            color: Colors.white60,
                            fontSize: 11.5,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const InfoHelpButton(
                    title: 'Tạo Video Story & Ảnh Chốt Sổ',
                    description:
                        'Xuất video dọc 9:16 (720x1280) mô phỏng xe lướt vệt sáng neon, tự popup ảnh check-in theo lộ trình và kết thúc bằng Ảnh Chốt Sổ (1080x1920 PNG).',
                    tips: [
                      'Video & ảnh tự lưu vào Thư viện thiết bị (Movies / Pictures) để đăng TikTok, Reels, Story Zalo.',
                      'Chọn "Tắt âm" nếu bạn muốn tự ghép nhạc thịnh hành trên TikTok/Reels.',
                    ],
                    iconColor: Colors.white70,
                  ),
                  IconButton(
                    icon: const Icon(Icons.close_rounded, color: Colors.white70),
                    onPressed: _isExporting ? null : () => Navigator.pop(context),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              const Divider(color: Colors.white12, height: 1),

              // Dynamic content: Exporting, Result, or Configuration
              Flexible(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  child: _isExporting
                      ? _buildProgressView()
                      : (_exportResult != null || _standaloneRecapFile != null)
                          ? _buildResultView()
                          : _buildConfigView(),
                ),
              ),

              // Bottom action buttons
              if (!_isExporting && _exportResult == null && _standaloneRecapFile == null)
                _buildActionButtons(),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildConfigView() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (_errorMessage != null)
          Container(
            padding: const EdgeInsets.all(12),
            margin: const EdgeInsets.only(bottom: 14),
            decoration: BoxDecoration(
              color: Colors.red.withOpacity(0.15),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: Colors.redAccent.withOpacity(0.4)),
            ),
            child: Row(
              children: [
                const Icon(Icons.error_outline, color: Colors.redAccent, size: 20),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    _errorMessage!,
                    style: const TextStyle(color: Colors.white, fontSize: 12),
                  ),
                ),
              ],
            ),
          ),

        // Section: Photos Checklist
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Row(
              children: [
                const Icon(Icons.photo_library_rounded, color: Color(0xFF38BDF8), size: 18),
                const SizedBox(width: 8),
                Text(
                  'Ảnh check-in (${_selectedPhotos.length}/${_availablePhotos.length})',
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 14,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ],
            ),
            if (_availablePhotos.isNotEmpty)
              TextButton(
                onPressed: () {
                  setState(() {
                    if (_selectedPhotos.length == _availablePhotos.length) {
                      _selectedPhotos.clear();
                    } else {
                      _selectedPhotos.addAll(_availablePhotos);
                    }
                  });
                },
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  minimumSize: Size.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                child: Text(
                  _selectedPhotos.length == _availablePhotos.length ? 'Bỏ chọn hết' : 'Chọn hết',
                  style: const TextStyle(color: Color(0xFF38BDF8), fontSize: 12),
                ),
              ),
          ],
        ),
        const SizedBox(height: 8),

        if (_availablePhotos.isEmpty)
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: Colors.white.withOpacity(0.04),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: Colors.white12),
            ),
            child: const Row(
              children: [
                Icon(Icons.info_outline, color: Colors.white54, size: 22),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    'Chuyến đi này chưa có ảnh check-in. Video vẫn sẽ mô phỏng vệt sáng xe chạy tuyệt đẹp và kết thúc bằng ảnh chốt sổ tổng kết hành trình!',
                    style: TextStyle(color: Colors.white70, fontSize: 12, height: 1.35),
                  ),
                ),
              ],
            ),
          )
        else
          SizedBox(
            height: 110,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: _availablePhotos.length,
              separatorBuilder: (_, __) => const SizedBox(width: 10),
              itemBuilder: (context, index) {
                final wp = _availablePhotos[index];
                final isSelected = _selectedPhotos.contains(wp);
                final file = File(wp.photoPath!);

                return GestureDetector(
                  onTap: () {
                    setState(() {
                      if (isSelected) {
                        _selectedPhotos.remove(wp);
                      } else {
                        _selectedPhotos.add(wp);
                      }
                    });
                  },
                  child: Container(
                    width: 90,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: isSelected ? const Color(0xFF38BDF8) : Colors.white24,
                        width: isSelected ? 2 : 1,
                      ),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        Image.file(file, cacheWidth: 400, fit: BoxFit.cover),
                        Container(
                          decoration: const BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              colors: [Colors.black54, Colors.transparent, Colors.black87],
                            ),
                          ),
                        ),
                        // Checkbox on top
                        Positioned(
                          top: 4,
                          right: 4,
                          child: Container(
                            decoration: BoxDecoration(
                              color: isSelected ? const Color(0xFF38BDF8) : Colors.black45,
                              shape: BoxShape.circle,
                            ),
                            padding: const EdgeInsets.all(2),
                            child: Icon(
                              isSelected ? Icons.check : Icons.circle_outlined,
                              size: 14,
                              color: Colors.white,
                            ),
                          ),
                        ),
                        // Label bottom
                        Positioned(
                          bottom: 4,
                          left: 4,
                          right: 4,
                          child: Text(
                            wp.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 10,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),

        const SizedBox(height: 18),

        // Section: Soundscape selector
        const Row(
          children: [
            Icon(Icons.music_note_rounded, color: Color(0xFF818CF8), size: 18),
            SizedBox(width: 8),
            Text(
              'Âm thanh nền (Soundscape)',
              style: TextStyle(
                color: Colors.white,
                fontSize: 14,
                fontWeight: FontWeight.bold,
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),

        Row(
          children: [
            _buildAudioOption(
              key: 'chill',
              title: 'Chill Acoustic',
              subtitle: 'Nhẹ nhàng',
              icon: Icons.spa_outlined,
            ),
            const SizedBox(width: 8),
            _buildAudioOption(
              key: 'upbeat',
              title: 'Upbeat Travel',
              subtitle: 'Sôi động',
              icon: Icons.electric_bolt_outlined,
            ),
            const SizedBox(width: 8),
            _buildAudioOption(
              key: 'none',
              title: 'Tắt âm',
              subtitle: 'Tự thêm nhạc',
              icon: Icons.volume_off_outlined,
            ),
          ],
        ),

        const SizedBox(height: 18),

        // Quick overview specs
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: Colors.white.withOpacity(0.04),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceAround,
            children: [
              _buildSpecItem(Icons.aspect_ratio_rounded, 'Dọc 9:16', '720x1280'),
              Container(width: 1, height: 24, color: Colors.white12),
              _buildSpecItem(Icons.timelapse_rounded, 'Thời lượng', '~15-20s'),
              Container(width: 1, height: 24, color: Colors.white12),
              _buildSpecItem(Icons.hd_rounded, 'Ảnh chốt sổ', '1080x1920'),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildAudioOption({
    required String key,
    required String title,
    required String subtitle,
    required IconData icon,
  }) {
    final isSelected = _selectedAudio == key;

    return Expanded(
      child: InkWell(
        onTap: () => setState(() => _selectedAudio = key),
        borderRadius: BorderRadius.circular(12),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 8),
          decoration: BoxDecoration(
            color: isSelected ? const Color(0xFF818CF8).withOpacity(0.18) : Colors.white.withOpacity(0.03),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: isSelected ? const Color(0xFF818CF8) : Colors.white12,
              width: isSelected ? 1.5 : 1,
            ),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                icon,
                size: 20,
                color: isSelected ? const Color(0xFF818CF8) : Colors.white60,
              ),
              const SizedBox(height: 6),
              Text(
                title,
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: isSelected ? Colors.white : Colors.white70,
                  fontSize: 11,
                  fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                subtitle,
                style: const TextStyle(
                  color: Colors.white38,
                  fontSize: 9.5,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSpecItem(IconData icon, String label, String value) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 13, color: Colors.white60),
            const SizedBox(width: 4),
            Text(label, style: const TextStyle(color: Colors.white60, fontSize: 10.5)),
          ],
        ),
        const SizedBox(height: 2),
        Text(
          value,
          style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.bold),
        ),
      ],
    );
  }

  Widget _buildProgressView() {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const SizedBox(height: 20),
        Stack(
          alignment: Alignment.center,
          children: [
            SizedBox(
              width: 100,
              height: 100,
              child: CircularProgressIndicator(
                value: _progress > 0 ? _progress : null,
                strokeWidth: 6,
                backgroundColor: Colors.white12,
                valueColor: const AlwaysStoppedAnimation<Color>(Color(0xFF38BDF8)),
              ),
            ),
            Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '${(_progress * 100).toInt()}%',
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 22,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 2),
                const Text(
                  'Đang xử lý',
                  style: TextStyle(color: Colors.white54, fontSize: 10),
                ),
              ],
            ),
          ],
        ),
        const SizedBox(height: 24),
        Text(
          _statusText,
          textAlign: TextAlign.center,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 13.5,
            fontWeight: FontWeight.w500,
          ),
        ),
        const SizedBox(height: 8),
        const Text(
          'Đang sử dụng phần cứng MediaCodec trên máy để xuất video mượt mà...',
          textAlign: TextAlign.center,
          style: TextStyle(color: Colors.white38, fontSize: 11),
        ),
        const SizedBox(height: 20),
      ],
    );
  }

  Widget _buildResultView() {
    final recapFile = _exportResult?.recapImageFile ?? _standaloneRecapFile;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Success Banner
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: const Color(0xFF10B981).withOpacity(0.15),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: const Color(0xFF10B981).withOpacity(0.35)),
          ),
          child: const Row(
            children: [
              Icon(Icons.check_circle_rounded, color: Color(0xFF10B981), size: 22),
              SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Đã lưu thành công vào Bộ sưu tập thiết bị!',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),

        // Preview thumbnail of recap card
        if (recapFile != null && recapFile.existsSync())
          Center(
            child: Container(
              height: 240,
              width: 135, // 9:16 aspect ratio
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(14),
                boxShadow: const [
                  BoxShadow(color: Colors.black54, blurRadius: 10, offset: Offset(0, 4)),
                ],
              ),
              clipBehavior: Clip.antiAlias,
              // Decode the 1080x1920 card at preview size only (135dp wide).
              child: Image.file(recapFile, cacheWidth: 405, fit: BoxFit.cover),
            ),
          ),

        const SizedBox(height: 14),

        // File location hints
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: Colors.white.withOpacity(0.04),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (_exportResult != null) ...[
                const Row(
                  children: [
                    Icon(Icons.videocam_rounded, color: Color(0xFF38BDF8), size: 16),
                    SizedBox(width: 8),
                    Text(
                      'Video MP4: Đã lưu vào mục Movies / BanDoHanhTrinh',
                      style: TextStyle(color: Colors.white70, fontSize: 11),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
              ],
              const Row(
                children: [
                  Icon(Icons.image_rounded, color: Color(0xFF818CF8), size: 16),
                  SizedBox(width: 8),
                  Text(
                    'Ảnh chốt sổ: Đã lưu vào mục Pictures / BanDoHanhTrinh',
                    style: TextStyle(color: Colors.white70, fontSize: 11),
                  ),
                ],
              ),
            ],
          ),
        ),

        const SizedBox(height: 18),

        // Sharing action buttons
        if (_exportResult != null)
          ElevatedButton.icon(
            onPressed: _shareBoth,
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFF38BDF8),
              foregroundColor: const Color(0xFF0F172A),
              padding: const EdgeInsets.symmetric(vertical: 14),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
            ),
            icon: const Icon(Icons.share_rounded, size: 20),
            label: const Text(
              'Chia sẻ ngay (Video MP4 + Ảnh)',
              style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold),
            ),
          )
        else if (recapFile != null)
          ElevatedButton.icon(
            onPressed: () => _shareRecapOnly(recapFile),
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFF38BDF8),
              foregroundColor: const Color(0xFF0F172A),
              padding: const EdgeInsets.symmetric(vertical: 14),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
            ),
            icon: const Icon(Icons.share_rounded, size: 20),
            label: const Text(
              'Chia sẻ Ảnh Chốt Sổ',
              style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold),
            ),
          ),

        const SizedBox(height: 8),

        OutlinedButton.icon(
          onPressed: () {
            ExternalMapService().openDeviceGallery();
          },
          style: OutlinedButton.styleFrom(
            foregroundColor: Colors.white,
            side: const BorderSide(color: Colors.white24),
            padding: const EdgeInsets.symmetric(vertical: 12),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          ),
          icon: const Icon(Icons.photo_library_outlined, size: 18),
          label: const Text('Mở Thư viện thiết bị'),
        ),

        const SizedBox(height: 4),

        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Đóng', style: TextStyle(color: Colors.white60)),
        ),
      ],
    );
  }

  Widget _buildActionButtons() {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 10),
        ElevatedButton.icon(
          onPressed: _startExportStory,
          style: ElevatedButton.styleFrom(
            backgroundColor: const Color(0xFF38BDF8),
            foregroundColor: const Color(0xFF0F172A),
            padding: const EdgeInsets.symmetric(vertical: 14),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
            elevation: 3,
          ),
          icon: const Icon(Icons.auto_awesome, size: 20),
          label: const Text(
            'Tạo Video Story (MP4 + Ảnh)',
            style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.bold),
          ),
        ),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          onPressed: _exportStandaloneRecap,
          style: OutlinedButton.styleFrom(
            foregroundColor: Colors.white70,
            side: const BorderSide(color: Colors.white24),
            padding: const EdgeInsets.symmetric(vertical: 12),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          ),
          icon: const Icon(Icons.camera_alt_outlined, size: 18),
          label: const Text(
            'Chỉ xuất Ảnh chốt sổ (1080x1920 PNG)',
            style: TextStyle(fontSize: 13),
          ),
        ),
      ],
    );
  }
}
