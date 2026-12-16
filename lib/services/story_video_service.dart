import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:path_provider/path_provider.dart';
import '../models/track_point.dart';
import '../models/trip.dart';
import '../models/vehicle_type.dart';
import '../models/waypoint.dart';
import 'recap_card_service.dart';

class StoryExportResult {
  final File videoFile;
  final File recapImageFile;
  final String? galleryVideoUri;
  final String? galleryImageUri;

  const StoryExportResult({
    required this.videoFile,
    required this.recapImageFile,
    this.galleryVideoUri,
    this.galleryImageUri,
  });
}

class StoryVideoService {
  static const MethodChannel _channel = MethodChannel('trluc.top/story_creator');

  static const int videoWidth = 720;
  static const int videoHeight = 1280;
  static const int fps = 20;

  /// Saves a media file to the device gallery / media library.
  static Future<String?> saveMediaToGallery(
    String filePath, {
    required bool isVideo,
    required String title,
  }) async {
    try {
      return await _channel.invokeMethod<String>('saveMediaToGallery', {
        'filePath': filePath,
        'isVideo': isVideo,
        'title': title,
      });
    } catch (_) {
      return null;
    }
  }

  /// Main entrypoint to generate the animated MP4 video and final recap image.
  static Future<StoryExportResult> exportStoryVideoAndRecap({
    required Trip trip,
    required List<TrackPoint> points,
    required List<Waypoint> selectedPhotos,
    String audioTheme = 'chill', // 'chill', 'upbeat', 'none'
    void Function(double progress, String statusText)? onProgress,
  }) async {
    final tempDir = await getTemporaryDirectory();
    final uniqueId = DateTime.now().millisecondsSinceEpoch;
    final frameDir = Directory('${tempDir.path}/story_frames_$uniqueId');
    if (!frameDir.existsSync()) {
      frameDir.createSync(recursive: true);
    }

    // GPU-backed images are released explicitly in `finally` (not left to GC).
    final Map<String, ui.Image> photoImages = {};
    ui.Image? recapUiImage;
    try {
      onProgress?.call(0.05, 'Đang chuẩn bị dữ liệu và hình ảnh...');

      // 1. Preload photos (aspect preserved, scaled to cover a 500x500 box)
      for (final wp in selectedPhotos) {
        if (wp.photoPath != null && !photoImages.containsKey(wp.photoPath!)) {
          final img = await RecapCardService.loadUiImageFromFile(
            wp.photoPath!,
            targetWidth: 500,
            targetHeight: 500,
          );
          if (img != null) {
            photoImages[wp.photoPath!] = img;
          }
        }
      }

      onProgress?.call(0.12, 'Đang thiết kế Ảnh Chốt Sổ Hành Trình...');

      // 2. Generate and save the Final Recap Card Image (1080x1920)
      final recapBytes = await RecapCardService.generateRecapCardPng(
        trip: trip,
        points: points,
        selectedPhotos: selectedPhotos,
        preloadedImages: photoImages,
      );
      final recapFile = await RecapCardService.saveRecapCardToDisk(
        trip: trip,
        pngBytes: recapBytes,
      );

      // Preload the rendered recap card as a ui.Image for the ending video transition
      // (recap card is 1080x1920 = same 9:16 aspect as the video, so no squash)
      final recapCodec = await ui.instantiateImageCodec(
        recapBytes,
        targetWidth: videoWidth,
        targetHeight: videoHeight,
      );
      try {
        recapUiImage = (await recapCodec.getNextFrame()).image;
      } finally {
        recapCodec.dispose();
      }

      onProgress?.call(0.20, 'Đang kết xuất hoạt ảnh cung đường và ảnh nổi bật...');

      // 3. Calculate video timeline and photo triggers
      final validPts = points.isNotEmpty
          ? points
          : [
              TrackPoint(tripId: trip.id, latitude: 10.776, longitude: 106.700, timestamp: trip.startTime),
              TrackPoint(tripId: trip.id, latitude: 10.780, longitude: 106.705, timestamp: trip.startTime.add(const Duration(minutes: 5))),
            ];

      final routeDurationSec = math.max(8.0, 7.0 + selectedPhotos.length * 1.8);
      final recapDurationSec = 4.0;
      final totalDurationSec = routeDurationSec + recapDurationSec;

      final totalFrames = (totalDurationSec * fps).toInt();
      final routeEndFrame = (routeDurationSec * fps).toInt();

      // Map each photo to an index along the points
      final photoTriggerPoints = _assignPhotoTriggers(validPts, selectedPhotos);

      // 4. Render frames to frameDir
      for (int f = 0; f < totalFrames; f++) {
        final recorder = ui.PictureRecorder();
        final canvas = Canvas(recorder, Rect.fromLTWH(0, 0, videoWidth.toDouble(), videoHeight.toDouble()));

        if (f < routeEndFrame) {
          // Progress of the route animation (0.0 to 1.0)
          final progress = f / routeEndFrame.toDouble();
          _paintVideoRouteFrame(
            canvas: canvas,
            size: Size(videoWidth.toDouble(), videoHeight.toDouble()),
            trip: trip,
            points: validPts,
            progress: progress,
            selectedPhotos: selectedPhotos,
            photoTriggers: photoTriggerPoints,
            photoImages: photoImages,
            frameIndex: f,
            fps: fps,
          );
        } else {
          // Transition / Ending Recap Card frame
          final recapAlpha = ((f - routeEndFrame) / (fps * 0.8)).clamp(0.0, 1.0);
          canvas.drawImage(recapUiImage, Offset.zero, Paint());

          if (recapAlpha < 1.0) {
            // Draw fade from the previous scene
            final fadePaint = Paint()..color = const Color(0xFF0F172A).withValues(alpha: 1.0 - recapAlpha);
            canvas.drawRect(Rect.fromLTWH(0, 0, videoWidth.toDouble(), videoHeight.toDouble()), fadePaint);
          }
        }

        final pic = recorder.endRecording();
        final Uint8List frameBytes;
        try {
          final img = await pic.toImage(videoWidth, videoHeight);
          try {
            final byteData = await img.toByteData(format: ui.ImageByteFormat.png);
            frameBytes = byteData!.buffer.asUint8List();
          } finally {
            img.dispose();
          }
        } finally {
          pic.dispose();
        }

        final framePath = '${frameDir.path}/frame_${f.toString().padLeft(4, '0')}.jpg';
        await File(framePath).writeAsBytes(frameBytes, flush: false);

        if (f % 12 == 0) {
          final pct = 0.20 + (f / totalFrames.toDouble()) * 0.50;
          onProgress?.call(pct, 'Đang vẽ khung hình ${f + 1}/$totalFrames...');
        }
      }

      onProgress?.call(0.75, 'Đang nén video MP4 với chất lượng HD...');

      // 5. Call Native Android MediaCodec encoder
      final videoOutDir = await getApplicationDocumentsDirectory();
      final ts = DateFormat('yyyyMMdd_HHmmss').format(DateTime.now());
      final videoName = 'story_${trip.id.replaceAll(RegExp(r'[^a-zA-Z0-9]'), '_')}_$ts.mp4';
      final videoOutputFile = File('${videoOutDir.path}/$videoName');

      final encodedPath = await _channel.invokeMethod<String>('encodeStoryVideo', {
        'frameDir': frameDir.path,
        'frameCount': totalFrames,
        'width': videoWidth,
        'height': videoHeight,
        'fps': fps,
        'outputPath': videoOutputFile.path,
        'audioTheme': audioTheme,
      });

      if (encodedPath == null || !File(encodedPath).existsSync()) {
        throw Exception('Không thể tạo file video MP4 từ các khung hình');
      }

      onProgress?.call(0.90, 'Đang lưu Video & Ảnh vào thư viện ảnh máy...');

      // 6. Save both to Android Gallery / MediaStore
      String? galleryVideoUri;
      String? galleryImageUri;

      try {
        galleryVideoUri = await _channel.invokeMethod<String>('saveMediaToGallery', {
          'filePath': videoOutputFile.path,
          'isVideo': true,
          'title': trip.title,
        });

        galleryImageUri = await _channel.invokeMethod<String>('saveMediaToGallery', {
          'filePath': recapFile.path,
          'isVideo': false,
          'title': '${trip.title} (Chốt sổ)',
        });
      } catch (_) {
        // MediaStore save is best-effort; files are already safely in App Documents
      }

      onProgress?.call(1.0, 'Hoàn thành!');

      return StoryExportResult(
        videoFile: videoOutputFile,
        recapImageFile: recapFile,
        galleryVideoUri: galleryVideoUri,
        galleryImageUri: galleryImageUri,
      );
    } finally {
      for (final img in photoImages.values) {
        img.dispose();
      }
      recapUiImage?.dispose();
      // Clean up temporary frame folder to free disk storage
      try {
        if (frameDir.existsSync()) {
          frameDir.deleteSync(recursive: true);
        }
      } catch (_) {}
    }
  }

  /// Calculates which route point index corresponds to each photo waypoint.
  static List<({Waypoint photo, int pointIndex})> _assignPhotoTriggers(
    List<TrackPoint> points,
    List<Waypoint> photos,
  ) {
    final list = <({Waypoint photo, int pointIndex})>[];
    for (final ph in photos) {
      int bestIdx = 0;
      double bestDist = double.infinity;
      for (int i = 0; i < points.length; i++) {
        final dLat = points[i].latitude - ph.latitude;
        final dLng = points[i].longitude - ph.longitude;
        final d = dLat * dLat + dLng * dLng;
        if (d < bestDist) {
          bestDist = d;
          bestIdx = i;
        }
      }
      list.add((photo: ph, pointIndex: bestIdx));
    }
    // Sort chronologically along the route
    list.sort((a, b) => a.pointIndex.compareTo(b.pointIndex));
    return list;
  }

  /// Paints a single frame of the live vehicle tracking along the route.
  static void _paintVideoRouteFrame({
    required Canvas canvas,
    required Size size,
    required Trip trip,
    required List<TrackPoint> points,
    required double progress,
    required List<Waypoint> selectedPhotos,
    required List<({Waypoint photo, int pointIndex})> photoTriggers,
    required Map<String, ui.Image> photoImages,
    required int frameIndex,
    required int fps,
  }) {
    final width = size.width;
    final height = size.height;

    // --- 1. Background Gradient ---
    final bgPaint = Paint()
      ..shader = ui.Gradient.linear(
        Offset.zero,
        Offset(width, height),
        [const Color(0xFF0A0F1D), const Color(0xFF030712)],
      );
    canvas.drawRect(Rect.fromLTWH(0, 0, width, height), bgPaint);

    // Bounding box of full trip
    double minLat = 90.0, maxLat = -90.0;
    double minLng = 180.0, maxLng = -180.0;
    for (final p in points) {
      if (p.latitude < minLat) minLat = p.latitude;
      if (p.latitude > maxLat) maxLat = p.latitude;
      if (p.longitude < minLng) minLng = p.longitude;
      if (p.longitude > maxLng) maxLng = p.longitude;
    }

    final latSpan = (maxLat - minLat).abs();
    final lngSpan = (maxLng - minLng).abs();
    final padLat = math.max(latSpan * 0.18, 0.003);
    final padLng = math.max(lngSpan * 0.18, 0.003);
    final bMinLat = minLat - padLat;
    final bMaxLat = maxLat + padLat;
    final bMinLng = minLng - padLng;
    final bMaxLng = maxLng + padLng;

    final mapRect = Rect.fromLTWH(24, 180, width - 48, height - 380);

    Offset toOffset(double lat, double lng) {
      final xNorm = (lng - bMinLng) / (bMaxLng - bMinLng);
      final yNorm = 1.0 - (lat - bMinLat) / (bMaxLat - bMinLat);
      return Offset(
        mapRect.left + xNorm * mapRect.width,
        mapRect.top + yNorm * mapRect.height,
      );
    }

    // Clip to map container
    final mapRRect = RRect.fromRectAndRadius(mapRect, const Radius.circular(24));
    final mapBgPaint = Paint()..color = const Color(0xFF0D1627);
    canvas.drawRRect(mapRRect, mapBgPaint);

    canvas.save();
    canvas.clipRRect(mapRRect);

    // Subtle grid lines
    final gridPaint = Paint()
      ..color = const Color(0xFF1E293B).withValues(alpha: 0.5)
      ..strokeWidth = 1.0;
    for (double x = mapRect.left; x < mapRect.right; x += 50) {
      canvas.drawLine(Offset(x, mapRect.top), Offset(x, mapRect.bottom), gridPaint);
    }
    for (double y = mapRect.top; y < mapRect.bottom; y += 50) {
      canvas.drawLine(Offset(mapRect.left, y), Offset(mapRect.right, y), gridPaint);
    }

    // 2. Faint baseline full path (faded planned road)
    final basePath = Path();
    for (int i = 0; i < points.length; i++) {
      final pt = toOffset(points[i].latitude, points[i].longitude);
      if (i == 0) basePath.moveTo(pt.dx, pt.dy);
      else basePath.lineTo(pt.dx, pt.dy);
    }
    final baseLinePaint = Paint()
      ..color = const Color(0xFF334155).withValues(alpha: 0.35)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3.5
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    canvas.drawPath(basePath, baseLinePaint);

    // 3. Active glowing polyline up to current progress
    final currentPointFraction = (progress * (points.length - 1)).clamp(0.0, points.length - 1.0);
    final curIndex = currentPointFraction.floor();
    final subFraction = currentPointFraction - curIndex;

    final activePath = Path();
    for (int i = 0; i <= curIndex; i++) {
      final pt = toOffset(points[i].latitude, points[i].longitude);
      if (i == 0) activePath.moveTo(pt.dx, pt.dy);
      else activePath.lineTo(pt.dx, pt.dy);
    }

    // Interpolate current head position
    Offset curHeadOffset;
    if (curIndex < points.length - 1) {
      final p1 = toOffset(points[curIndex].latitude, points[curIndex].longitude);
      final p2 = toOffset(points[curIndex + 1].latitude, points[curIndex + 1].longitude);
      curHeadOffset = Offset(
        p1.dx + (p2.dx - p1.dx) * subFraction,
        p1.dy + (p2.dy - p1.dy) * subFraction,
      );
      activePath.lineTo(curHeadOffset.dx, curHeadOffset.dy);
    } else {
      curHeadOffset = toOffset(points.last.latitude, points.last.longitude);
    }

    // Outer neon glow
    final glowPaint = Paint()
      ..color = const Color(0xFF06B6D4).withValues(alpha: 0.35)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 12.0
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    canvas.drawPath(activePath, glowPaint);

    // Mid neon
    final midGlow = Paint()
      ..color = const Color(0xFF10B981)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 5.5
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    canvas.drawPath(activePath, midGlow);

    // Inner bright core
    final corePaint = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.5
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    canvas.drawPath(activePath, corePaint);

    // Start Pin
    final startPt = toOffset(points.first.latitude, points.first.longitude);
    canvas.drawCircle(startPt, 8.0, Paint()..color = const Color(0xFF10B981));
    canvas.drawCircle(startPt, 3.5, Paint()..color = Colors.white);

    // Waypoint Photo pins that have already been passed
    for (final trigger in photoTriggers) {
      if (trigger.pointIndex <= curIndex) {
        final pinOffset = toOffset(trigger.photo.latitude, trigger.photo.longitude);
        canvas.drawCircle(pinOffset, 9.0, Paint()..color = const Color(0xFF8B5CF6));
        canvas.drawCircle(pinOffset, 8.0, Paint()..color = Colors.white..style = PaintingStyle.stroke..strokeWidth = 2.0);
        _drawCenteredEmoji(canvas: canvas, emoji: '📸', center: pinOffset, size: 10);
      }
    }

    // Active Vehicle Icon Head
    _drawVehicleMarkerHead(canvas: canvas, center: curHeadOffset, vehicleType: trip.vehicleType);

    canvas.restore();

    // Map Border
    canvas.drawRRect(
      mapRRect,
      Paint()
        ..color = const Color(0xFF10B981).withValues(alpha: 0.45)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.8,
    );

    // --- 4. Top Video HUD ---
    _drawTopHud(canvas: canvas, width: width, trip: trip, progress: progress);

    // --- 5. Active Floating Photo Card Popup (if near a photo trigger) ---
    _drawActivePhotoPopup(
      canvas: canvas,
      width: width,
      curIndex: curIndex,
      points: points,
      photoTriggers: photoTriggers,
      photoImages: photoImages,
      progress: progress,
    );

    // --- 6. Bottom Progress Ribbon ---
    _drawBottomHud(canvas: canvas, width: width, height: height, trip: trip, progress: progress);
  }

  static void _drawVehicleMarkerHead({
    required Canvas canvas,
    required Offset center,
    required VehicleType vehicleType,
  }) {
    // Pulse ring
    canvas.drawCircle(
      center,
      22.0,
      Paint()..color = const Color(0xFF10B981).withValues(alpha: 0.28),
    );

    // Circle background
    canvas.drawCircle(center, 14.0, Paint()..color = const Color(0xFF0F172A));
    canvas.drawCircle(
      center,
      14.0,
      Paint()
        ..color = const Color(0xFF10B981)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.5,
    );

    // Vehicle Icon
    _drawCenteredIcon(canvas: canvas, icon: vehicleType.icon, center: center, size: 16, color: Colors.white);
  }

  static void _drawTopHud({
    required Canvas canvas,
    required double width,
    required Trip trip,
    required double progress,
  }) {
    final title = trip.title.trim().isNotEmpty ? trip.title.trim() : 'Bản Đồ Hành Trình';
    _drawCenteredText(
      canvas: canvas,
      text: title,
      center: Offset(width / 2, 70),
      fontSize: 24,
      fontWeight: FontWeight.bold,
      color: Colors.white,
      maxWidth: width - 60,
    );

    final currentDistanceKm = (trip.totalDistance * progress / 1000.0).toStringAsFixed(1);
    final totalDistanceKm = (trip.totalDistance / 1000.0).toStringAsFixed(1);
    final dateStr = DateFormat('dd/MM/yyyy HH:mm').format(trip.startTime);

    _drawCenteredText(
      canvas: canvas,
      text: '$dateStr   •   $currentDistanceKm / $totalDistanceKm km',
      center: Offset(width / 2, 108),
      fontSize: 16,
      fontWeight: FontWeight.w600,
      color: const Color(0xFF38BDF8), // Cyan
      maxWidth: width - 60,
    );
  }

  static void _drawBottomHud({
    required Canvas canvas,
    required double width,
    required double height,
    required Trip trip,
    required double progress,
  }) {
    final barY = height - 120.0;
    final barWidth = width - 80.0;
    final barRect = Rect.fromLTWH(40, barY, barWidth, 6);

    // Progress track
    canvas.drawRRect(
      RRect.fromRectAndRadius(barRect, const Radius.circular(3)),
      Paint()..color = const Color(0xFF334155),
    );

    // Active progress bar
    final activeWidth = (barWidth * progress).clamp(0.0, barWidth);
    canvas.drawRRect(
      RRect.fromRectAndRadius(Rect.fromLTWH(40, barY, activeWidth, 6), const Radius.circular(3)),
      Paint()..color = const Color(0xFF10B981),
    );

    // Stats indicator
    final vehLabel = trip.vehicleSummaryLabel;
    _drawCenteredText(
      canvas: canvas,
      text: 'Đang di chuyển: $vehLabel   •   Khám phá Việt Nam',
      center: Offset(width / 2, barY + 36),
      fontSize: 13,
      fontWeight: FontWeight.w500,
      color: const Color(0xFF94A3B8),
      maxWidth: width - 60,
    );
  }

  static void _drawActivePhotoPopup({
    required Canvas canvas,
    required double width,
    required int curIndex,
    required List<TrackPoint> points,
    required List<({Waypoint photo, int pointIndex})> photoTriggers,
    required Map<String, ui.Image> photoImages,
    required double progress,
  }) {
    // Find if the vehicle is currently within proximity (+/- 8 points) of a photo trigger
    for (final trigger in photoTriggers) {
      final diff = (curIndex - trigger.pointIndex).abs();
      if (diff <= 10) {
        // Compute animation curve (0.0 -> 1.0 -> 0.0)
        final curve = 1.0 - (diff / 10.0);
        final scale = (0.7 + curve * 0.3).clamp(0.0, 1.0);
        final alpha = (curve * 1.4).clamp(0.0, 1.0);

        final cardW = 320.0 * scale;
        final cardH = 290.0 * scale;
        final cardCenter = Offset(width / 2, 380);
        final cardRect = Rect.fromCenter(center: cardCenter, width: cardW, height: cardH);

        final rrect = RRect.fromRectAndRadius(cardRect, Radius.circular(22 * scale));

        // Dark glass background
        canvas.drawRRect(
          rrect,
          Paint()..color = const Color(0xFF0F172A).withValues(alpha: 0.94 * alpha),
        );

        // Neon border
        canvas.drawRRect(
          rrect,
          Paint()
            ..color = const Color(0xFF8B5CF6).withValues(alpha: 0.8 * alpha)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2.2 * scale,
        );

        // Thumbnail image
        final img = (trigger.photo.photoPath != null) ? photoImages[trigger.photo.photoPath!] : null;
        final imgRect = Rect.fromLTWH(
          cardRect.left + 14 * scale,
          cardRect.top + 14 * scale,
          cardRect.width - 28 * scale,
          cardH - 85 * scale,
        );

        canvas.save();
        canvas.clipRRect(RRect.fromRectAndRadius(imgRect, Radius.circular(14 * scale)));
        if (img != null) {
          RecapCardService.drawImageAspectFill(canvas: canvas, image: img, dstRect: imgRect);
        } else {
          canvas.drawRect(imgRect, Paint()..color = const Color(0xFF1E293B));
          _drawCenteredEmoji(canvas: canvas, emoji: '📸', center: imgRect.center, size: 36 * scale);
        }
        canvas.restore();

        // Place name
        _drawCenteredText(
          canvas: canvas,
          text: trigger.photo.name,
          center: Offset(cardCenter.dx, cardRect.bottom - 46 * scale),
          fontSize: 14 * scale,
          fontWeight: FontWeight.bold,
          color: Colors.white.withValues(alpha: alpha),
          maxWidth: cardW - 30 * scale,
        );

        // Time tag
        final timeStr = DateFormat('HH:mm • dd/MM/yyyy').format(trigger.photo.timestamp);
        _drawCenteredText(
          canvas: canvas,
          text: timeStr,
          center: Offset(cardCenter.dx, cardRect.bottom - 22 * scale),
          fontSize: 11 * scale,
          fontWeight: FontWeight.w500,
          color: const Color(0xFF38BDF8).withValues(alpha: alpha),
          maxWidth: cardW - 30 * scale,
        );
        break; // Show one photo card at a time
      }
    }
  }

  static void _drawCenteredText({
    required Canvas canvas,
    required String text,
    required Offset center,
    required double fontSize,
    required FontWeight fontWeight,
    required Color color,
    required double maxWidth,
  }) {
    final span = TextSpan(
      text: text,
      style: TextStyle(
        fontSize: fontSize,
        fontWeight: fontWeight,
        color: color,
        fontFamily: 'sans-serif',
      ),
    );
    final painter = TextPainter(
      text: span,
      textAlign: TextAlign.center,
      textDirection: ui.TextDirection.ltr,
      maxLines: 1,
      ellipsis: '...',
    );
    painter.layout(maxWidth: maxWidth);
    painter.paint(canvas, Offset(center.dx - painter.width / 2, center.dy - painter.height / 2));
  }

  static void _drawCenteredEmoji({
    required Canvas canvas,
    required String emoji,
    required Offset center,
    required double size,
  }) {
    final span = TextSpan(
      text: emoji,
      style: TextStyle(fontSize: size),
    );
    final painter = TextPainter(
      text: span,
      textDirection: ui.TextDirection.ltr,
    );
    painter.layout();
    painter.paint(canvas, Offset(center.dx - painter.width / 2, center.dy - painter.height / 2));
  }

  static void _drawCenteredIcon({
    required Canvas canvas,
    required IconData icon,
    required Offset center,
    required double size,
    required Color color,
  }) {
    final span = TextSpan(
      text: String.fromCharCode(icon.codePoint),
      style: TextStyle(
        fontSize: size,
        fontFamily: icon.fontFamily,
        package: icon.fontPackage,
        color: color,
      ),
    );
    final painter = TextPainter(
      text: span,
      textDirection: ui.TextDirection.ltr,
    );
    painter.layout();
    painter.paint(canvas, Offset(center.dx - painter.width / 2, center.dy - painter.height / 2));
  }
}
