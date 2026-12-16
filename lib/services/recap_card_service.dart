import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:path_provider/path_provider.dart';
import '../models/track_point.dart';
import '../models/trip.dart';
import '../models/waypoint.dart';

/// Service that generates the high-resolution 9:16 "Ảnh Chốt Sổ Hành Trình"
/// and individual animation frames for story video rendering.
class RecapCardService {
  static const double cardWidth = 1080.0;
  static const double cardHeight = 1920.0;

  /// Loads image file from disk and decodes into a [ui.Image] for Canvas drawing.
  ///
  /// [targetWidth] / [targetHeight] describe the box the image must *cover*:
  /// the photo is downscaled (never upscaled) preserving its aspect ratio so
  /// that both sides are >= the box, ready for [drawImageAspectFill] cropping.
  /// (Passing both raw dimensions to the codec would squash it.)
  /// The caller owns the returned image and must `dispose()` it.
  static Future<ui.Image?> loadUiImageFromFile(String filePath, {int? targetWidth, int? targetHeight}) async {
    ui.ImmutableBuffer? buffer;
    ui.ImageDescriptor? descriptor;
    ui.Codec? codec;
    try {
      final file = File(filePath);
      if (!file.existsSync()) return null;
      final bytes = await file.readAsBytes();
      buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
      descriptor = await ui.ImageDescriptor.encoded(buffer);

      int? decodeW;
      int? decodeH;
      final srcW = descriptor.width;
      final srcH = descriptor.height;
      if (srcW > 0 && srcH > 0 && (targetWidth != null || targetHeight != null)) {
        final sx = targetWidth != null ? targetWidth / srcW : 0.0;
        final sy = targetHeight != null ? targetHeight / srcH : 0.0;
        final scale = math.max(sx, sy);
        if (scale < 1.0) {
          decodeW = math.max(1, (srcW * scale).round());
          decodeH = math.max(1, (srcH * scale).round());
        }
      }

      codec = await descriptor.instantiateCodec(
        targetWidth: decodeW,
        targetHeight: decodeH,
      );
      final frame = await codec.getNextFrame();
      return frame.image;
    } catch (_) {
      return null;
    } finally {
      codec?.dispose();
      descriptor?.dispose();
      buffer?.dispose();
    }
  }

  /// Generates the high-resolution 1080x1920 PNG image of the Final Recap Card.
  static Future<Uint8List> generateRecapCardPng({
    required Trip trip,
    required List<TrackPoint> points,
    required List<Waypoint> selectedPhotos,
    Map<String, ui.Image>? preloadedImages,
  }) async {
    // 1. Preload any photos that weren't already preloaded.
    // Images loaded here are owned (and disposed) by this method; images in
    // [preloadedImages] stay owned by the caller.
    final imageMap = Map<String, ui.Image>.from(preloadedImages ?? {});
    final ownedImages = <ui.Image>[];
    ui.Picture? picture;
    ui.Image? uiImage;
    try {
      for (final wp in selectedPhotos) {
        if (wp.photoPath != null && !imageMap.containsKey(wp.photoPath!)) {
          final img = await loadUiImageFromFile(wp.photoPath!, targetWidth: 400, targetHeight: 400);
          if (img != null) {
            imageMap[wp.photoPath!] = img;
            ownedImages.add(img);
          }
        }
      }

      // 2. Setup recorder and canvas
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder, const Rect.fromLTWH(0, 0, cardWidth, cardHeight));

      // 3. Paint the full recap card
      paintRecapCard(
        canvas: canvas,
        size: const Size(cardWidth, cardHeight),
        trip: trip,
        points: points,
        selectedPhotos: selectedPhotos,
        photoImages: imageMap,
      );

      // 4. Finalize image and export PNG bytes
      picture = recorder.endRecording();
      uiImage = await picture.toImage(cardWidth.toInt(), cardHeight.toInt());
      final byteData = await uiImage.toByteData(format: ui.ImageByteFormat.png);
      return byteData!.buffer.asUint8List();
    } finally {
      uiImage?.dispose();
      picture?.dispose();
      for (final img in ownedImages) {
        img.dispose();
      }
    }
  }

  /// Saves the rendered PNG bytes to the application documents or cache directory.
  static Future<File> saveRecapCardToDisk({
    required Trip trip,
    required Uint8List pngBytes,
  }) async {
    final dir = await getApplicationDocumentsDirectory();
    final timestamp = DateFormat('yyyyMMdd_HHmmss').format(DateTime.now());
    final fileName = 'chot_so_${trip.id.replaceAll(RegExp(r'[^a-zA-Z0-9]'), '_')}_$timestamp.png';
    final file = File('${dir.path}/$fileName');
    await file.writeAsBytes(pngBytes, flush: true);
    return file;
  }

  /// Paints the complete Dark Luxury Recap Card onto any [Canvas] at the given [size].
  static void paintRecapCard({
    required Canvas canvas,
    required Size size,
    required Trip trip,
    required List<TrackPoint> points,
    required List<Waypoint> selectedPhotos,
    required Map<String, ui.Image> photoImages,
  }) {
    final scale = size.width / cardWidth;

    // --- A. Background Gradient ---
    final bgPaint = Paint()
      ..shader = ui.Gradient.linear(
        Offset.zero,
        Offset(size.width, size.height),
        [
          const Color(0xFF0F172A), // Deep Slate
          const Color(0xFF090D16),
          const Color(0xFF020617), // Pure Dark
        ],
        [0.0, 0.55, 1.0],
      );
    canvas.drawRect(Rect.fromLTWH(0, 0, size.width, size.height), bgPaint);

    // Subtle background mesh glow circles
    final glowPaint1 = Paint()
      ..color = const Color(0xFF10B981).withValues(alpha: 0.08)
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 120);
    canvas.drawCircle(Offset(size.width * 0.85, size.height * 0.2), 220 * scale, glowPaint1);

    final glowPaint2 = Paint()
      ..color = const Color(0xFF8B5CF6).withValues(alpha: 0.07)
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 140);
    canvas.drawCircle(Offset(size.width * 0.15, size.height * 0.75), 260 * scale, glowPaint2);

    // --- B. Top Header Section ---
    final topTagY = 70.0 * scale;
    _drawBadgePill(
      canvas: canvas,
      rect: Rect.fromCenter(center: Offset(size.width / 2, topTagY), width: 340 * scale, height: 38 * scale),
      text: 'BẢN ĐỒ HÀNH TRÌNH • CHỐT SỔ',
      color: const Color(0xFF10B981),
      scale: scale,
    );

    // Trip Title
    final titleY = 125.0 * scale;
    final titleText = trip.title.trim().isNotEmpty ? trip.title.trim() : 'Chuyến Khám Phá Cung Đường';
    _drawCenteredText(
      canvas: canvas,
      text: titleText,
      center: Offset(size.width / 2, titleY),
      fontSize: 34 * scale,
      fontWeight: FontWeight.w800,
      color: Colors.white,
      maxWidth: size.width - 80 * scale,
    );

    // Date & Vehicle subtitle
    String dateStr;
    try {
      dateStr = DateFormat('EEEE, dd/MM/yyyy • HH:mm', 'vi').format(trip.startTime);
    } catch (_) {
      dateStr = DateFormat('dd/MM/yyyy • HH:mm').format(trip.startTime);
    }
    final vehLabel = trip.vehicleSummaryLabel;
    final subY = 175.0 * scale;
    _drawCenteredText(
      canvas: canvas,
      text: '$dateStr   |   $vehLabel',
      center: Offset(size.width / 2, subY),
      fontSize: 19 * scale,
      fontWeight: FontWeight.w500,
      color: const Color(0xFF94A3B8), // Slate 400
      maxWidth: size.width - 80 * scale,
    );

    // --- C. Mini Neon Map Container ---
    final mapRect = Rect.fromLTWH(
      45 * scale,
      220 * scale,
      size.width - 90 * scale,
      860 * scale,
    );

    // Map container background & border
    final mapRRect = RRect.fromRectAndRadius(mapRect, Radius.circular(28 * scale));
    final mapBgPaint = Paint()..color = const Color(0xFF0B1322);
    canvas.drawRRect(mapRRect, mapBgPaint);

    // Clip to rounded map viewport for drawing grid & route
    canvas.save();
    canvas.clipRRect(mapRRect);

    // Subtle grid pattern
    final gridPaint = Paint()
      ..color = const Color(0xFF1E293B).withValues(alpha: 0.45)
      ..strokeWidth = 1.0 * scale;
    for (double x = mapRect.left; x < mapRect.right; x += 60 * scale) {
      canvas.drawLine(Offset(x, mapRect.top), Offset(x, mapRect.bottom), gridPaint);
    }
    for (double y = mapRect.top; y < mapRect.bottom; y += 60 * scale) {
      canvas.drawLine(Offset(mapRect.left, y), Offset(mapRect.right, y), gridPaint);
    }

    // Draw route & pins
    if (points.isNotEmpty) {
      _drawRouteOnMap(
        canvas: canvas,
        mapRect: mapRect,
        points: points,
        waypoints: selectedPhotos,
        scale: scale,
      );
    } else {
      _drawCenteredText(
        canvas: canvas,
        text: 'Lộ trình khám phá',
        center: mapRect.center,
        fontSize: 22 * scale,
        fontWeight: FontWeight.bold,
        color: Colors.white54,
        maxWidth: 300 * scale,
      );
    }

    canvas.restore();

    // Map border with subtle emerald glow
    final mapBorderPaint = Paint()
      ..color = const Color(0xFF10B981).withValues(alpha: 0.4)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.8 * scale;
    canvas.drawRRect(mapRRect, mapBorderPaint);

    // --- D. 4-Metrics Stats Matrix ---
    final statsTop = 1110.0 * scale;
    final cardW = (size.width - 110 * scale) / 2;
    final cardH = 135.0 * scale;

    final totalKmStr = '${(trip.totalDistance / 1000.0).toStringAsFixed(1)} km';
    final newKmStr = '+${(trip.newDistance / 1000.0).toStringAsFixed(1)} km';
    final newPercent = trip.totalDistance > 0
        ? ((trip.newDistance / trip.totalDistance) * 100).round().clamp(0, 100)
        : 100;
    final durHours = trip.durationSeconds ~/ 3600;
    final durMins = (trip.durationSeconds % 3600) ~/ 60;
    final durStr = durHours > 0 ? '$durHours giờ $durMins phút' : '$durMins phút';
    final maxKmh = (trip.maxSpeed * 3.6).clamp(0.0, 199.0);
    final avgKmh = (trip.avgSpeed * 3.6).clamp(0.0, 150.0);

    // Box 1: Tổng Cự Ly
    _drawStatBox(
      canvas: canvas,
      rect: Rect.fromLTWH(45 * scale, statsTop, cardW, cardH),
      icon: '📍',
      label: 'TỔNG QUÃNG ĐƯỜNG',
      value: totalKmStr,
      subValue: 'Cung đường đã lăn bánh',
      valueColor: Colors.white,
      scale: scale,
    );

    // Box 2: Khám Phá Mới
    _drawStatBox(
      canvas: canvas,
      rect: Rect.fromLTWH(65 * scale + cardW, statsTop, cardW, cardH),
      icon: '✨',
      label: 'KHÁM PHÁ MỚI',
      value: newKmStr,
      subValue: '$newPercent% đường chưa từng đi',
      valueColor: const Color(0xFF34D399), // Emerald Neon
      scale: scale,
    );

    // Box 3: Thời Gian
    final row2Top = statsTop + cardH + 16 * scale;
    _drawStatBox(
      canvas: canvas,
      rect: Rect.fromLTWH(45 * scale, row2Top, cardW, cardH),
      icon: '⏱️',
      label: 'THỜI GIAN DI CHUYỂN',
      value: durStr,
      subValue: 'Hành trình trọn vẹn',
      valueColor: Colors.white,
      scale: scale,
    );

    // Box 4: Vận Tốc
    _drawStatBox(
      canvas: canvas,
      rect: Rect.fromLTWH(65 * scale + cardW, row2Top, cardW, cardH),
      icon: '⚡',
      label: 'VẬN TỐC TỐI ĐA',
      value: '${maxKmh.toStringAsFixed(1)} km/h',
      subValue: 'Trung bình ${avgKmh.toStringAsFixed(1)} km/h',
      valueColor: const Color(0xFF38BDF8), // Cyan Sky
      scale: scale,
    );

    // --- E. Photo Gallery Ribbon ---
    final photoSectionTop = row2Top + cardH + 24 * scale;
    _drawPhotoGalleryRibbon(
      canvas: canvas,
      topY: photoSectionTop,
      width: size.width,
      selectedPhotos: selectedPhotos,
      photoImages: photoImages,
      scale: scale,
    );

    // --- F. Bottom Footer ---
    final footerY = size.height - 42 * scale;
    _drawCenteredText(
      canvas: canvas,
      text: 'BẢN ĐỒ HÀNH TRÌNH • KHÁM PHÁ VIỆT NAM',
      center: Offset(size.width / 2, footerY),
      fontSize: 14 * scale,
      fontWeight: FontWeight.w600,
      color: const Color(0xFF64748B),
      maxWidth: size.width - 60 * scale,
    );
  }

  /// Maps GPS points into the bounding rectangle and draws neon glowing lines.
  static void _drawRouteOnMap({
    required Canvas canvas,
    required Rect mapRect,
    required List<TrackPoint> points,
    required List<Waypoint> waypoints,
    required double scale,
  }) {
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
    final padLat = math.max(latSpan * 0.16, 0.003);
    final padLng = math.max(lngSpan * 0.16, 0.003);
    final bMinLat = minLat - padLat;
    final bMaxLat = maxLat + padLat;
    final bMinLng = minLng - padLng;
    final bMaxLng = maxLng + padLng;

    final drawWidth = mapRect.width;
    final drawHeight = mapRect.height;

    Offset toOffset(double lat, double lng) {
      final xNorm = (lng - bMinLng) / (bMaxLng - bMinLng);
      final yNorm = 1.0 - (lat - bMinLat) / (bMaxLat - bMinLat); // Invert Y
      return Offset(
        mapRect.left + xNorm * drawWidth,
        mapRect.top + yNorm * drawHeight,
      );
    }

    // Build the polyline path
    final path = Path();
    for (int i = 0; i < points.length; i++) {
      final pt = toOffset(points[i].latitude, points[i].longitude);
      if (i == 0) {
        path.moveTo(pt.dx, pt.dy);
      } else {
        path.lineTo(pt.dx, pt.dy);
      }
    }

    // 1. Broad outer glow
    final glowPaint1 = Paint()
      ..color = const Color(0xFF06B6D4).withValues(alpha: 0.28)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 14 * scale
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    canvas.drawPath(path, glowPaint1);

    // 2. Mid intense neon glow
    final glowPaint2 = Paint()
      ..color = const Color(0xFF10B981).withValues(alpha: 0.65)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 6.5 * scale
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    canvas.drawPath(path, glowPaint2);

    // 3. Bright white-green inner core
    final corePaint = Paint()
      ..color = const Color(0xFFE6FFFA)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3.0 * scale
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    canvas.drawPath(path, corePaint);

    // 4. Photo Waypoint markers along route
    for (int i = 0; i < waypoints.length; i++) {
      final wp = waypoints[i];
      final wpOffset = toOffset(wp.latitude, wp.longitude);
      _drawMapPhotoPin(canvas: canvas, center: wpOffset, scale: scale, index: i + 1);
    }

    // 5. Start marker
    final startPt = toOffset(points.first.latitude, points.first.longitude);
    _drawMarkerCircle(
      canvas: canvas,
      center: startPt,
      color: const Color(0xFF10B981),
      label: 'BẮT ĐẦU',
      scale: scale,
    );

    // 6. End marker
    final endPt = toOffset(points.last.latitude, points.last.longitude);
    _drawMarkerCircle(
      canvas: canvas,
      center: endPt,
      color: const Color(0xFFF43F5E), // Rose red
      label: 'KẾT THÚC',
      scale: scale,
    );
  }

  static void _drawMarkerCircle({
    required Canvas canvas,
    required Offset center,
    required Color color,
    required String label,
    required double scale,
  }) {
    // Outer pulse ring
    final pulsePaint = Paint()
      ..color = color.withValues(alpha: 0.3)
      ..style = PaintingStyle.fill;
    canvas.drawCircle(center, 13 * scale, pulsePaint);

    // Main solid circle
    final solidPaint = Paint()..color = color;
    canvas.drawCircle(center, 8 * scale, solidPaint);

    // Inner white dot
    final dotPaint = Paint()..color = Colors.white;
    canvas.drawCircle(center, 3.5 * scale, dotPaint);

    // Mini pill label
    final labelBg = Paint()..color = const Color(0xFF0F172A).withValues(alpha: 0.85);
    final pillRect = Rect.fromCenter(center: Offset(center.dx, center.dy - 18 * scale), width: 62 * scale, height: 18 * scale);
    canvas.drawRRect(RRect.fromRectAndRadius(pillRect, Radius.circular(6 * scale)), labelBg);

    final border = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0 * scale;
    canvas.drawRRect(RRect.fromRectAndRadius(pillRect, Radius.circular(6 * scale)), border);

    _drawCenteredText(
      canvas: canvas,
      text: label,
      center: Offset(center.dx, center.dy - 18 * scale),
      fontSize: 8.5 * scale,
      fontWeight: FontWeight.bold,
      color: Colors.white,
      maxWidth: 60 * scale,
    );
  }

  static void _drawMapPhotoPin({
    required Canvas canvas,
    required Offset center,
    required double scale,
    required int index,
  }) {
    final bgPaint = Paint()..color = const Color(0xFF8B5CF6);
    canvas.drawCircle(center, 10 * scale, bgPaint);

    final borderPaint = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.8 * scale;
    canvas.drawCircle(center, 10 * scale, borderPaint);

    _drawCenteredText(
      canvas: canvas,
      text: '$index',
      center: center,
      fontSize: 10 * scale,
      fontWeight: FontWeight.bold,
      color: Colors.white,
      maxWidth: 20 * scale,
    );
  }

  static void _drawStatBox({
    required Canvas canvas,
    required Rect rect,
    required String icon,
    required String label,
    required String value,
    required String subValue,
    required Color valueColor,
    required double scale,
  }) {
    final rrect = RRect.fromRectAndRadius(rect, Radius.circular(20 * scale));
    final bgPaint = Paint()..color = const Color(0xFF131D31);
    canvas.drawRRect(rrect, bgPaint);

    final borderPaint = Paint()
      ..color = const Color(0xFF334155).withValues(alpha: 0.6)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2 * scale;
    canvas.drawRRect(rrect, borderPaint);

    // Label
    final labelX = rect.left + 18 * scale;
    final labelY = rect.top + 20 * scale;
    _drawLeftText(
      canvas: canvas,
      text: '$icon $label',
      origin: Offset(labelX, labelY),
      fontSize: 11.5 * scale,
      fontWeight: FontWeight.w700,
      color: const Color(0xFF94A3B8),
      maxWidth: rect.width - 36 * scale,
    );

    // Value
    final valY = labelY + 22 * scale;
    _drawLeftText(
      canvas: canvas,
      text: value,
      origin: Offset(labelX, valY),
      fontSize: 27 * scale,
      fontWeight: FontWeight.w800,
      color: valueColor,
      maxWidth: rect.width - 36 * scale,
    );

    // Subtitle
    final subY = valY + 38 * scale;
    _drawLeftText(
      canvas: canvas,
      text: subValue,
      origin: Offset(labelX, subY),
      fontSize: 11 * scale,
      fontWeight: FontWeight.w500,
      color: const Color(0xFF64748B),
      maxWidth: rect.width - 36 * scale,
    );
  }

  static void _drawPhotoGalleryRibbon({
    required Canvas canvas,
    required double topY,
    required double width,
    required List<Waypoint> selectedPhotos,
    required Map<String, ui.Image> photoImages,
    required double scale,
  }) {
    if (selectedPhotos.isEmpty) return;

    // Header label
    _drawLeftText(
      canvas: canvas,
      text: '📸 ẢNH KỶ NIỆM NỔI BẬT DỌC CUNG ĐƯỜNG',
      origin: Offset(48 * scale, topY),
      fontSize: 13.5 * scale,
      fontWeight: FontWeight.bold,
      color: const Color(0xFFCBD5E1),
      maxWidth: width - 96 * scale,
    );

    final displayCount = math.min(selectedPhotos.length, 4);
    final gap = 14.0 * scale;
    final totalPad = 90.0 * scale;
    final thumbW = (width - totalPad - gap * (displayCount - 1)) / displayCount;
    final thumbH = thumbW * 1.15;
    final itemTop = topY + 24 * scale;

    for (int i = 0; i < displayCount; i++) {
      final wp = selectedPhotos[i];
      final itemX = 45 * scale + i * (thumbW + gap);
      final thumbRect = Rect.fromLTWH(itemX, itemTop, thumbW, thumbH);
      final rrect = RRect.fromRectAndRadius(thumbRect, Radius.circular(16 * scale));

      canvas.save();
      canvas.clipRRect(rrect);

      final img = (wp.photoPath != null) ? photoImages[wp.photoPath!] : null;
      if (img != null) {
        // Draw photo aspect fill
        drawImageAspectFill(canvas: canvas, image: img, dstRect: thumbRect);
      } else {
        // Placeholder dark card
        final phPaint = Paint()..color = const Color(0xFF1E293B);
        canvas.drawRect(thumbRect, phPaint);
        _drawCenteredText(
          canvas: canvas,
          text: '📷',
          center: thumbRect.center,
          fontSize: 28 * scale,
          fontWeight: FontWeight.normal,
          color: Colors.white70,
          maxWidth: thumbW,
        );
      }

      // Gradient overlay at bottom of photo for text legibility
      final gradPaint = Paint()
        ..shader = ui.Gradient.linear(
          Offset(thumbRect.left, thumbRect.bottom - 48 * scale),
          Offset(thumbRect.left, thumbRect.bottom),
          [Colors.transparent, Colors.black.withValues(alpha: 0.85)],
        );
      canvas.drawRect(Rect.fromLTWH(thumbRect.left, thumbRect.bottom - 48 * scale, thumbW, 48 * scale), gradPaint);

      canvas.restore();

      // Border around photo
      final borderPaint = Paint()
        ..color = const Color(0xFF8B5CF6).withValues(alpha: 0.65)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5 * scale;
      canvas.drawRRect(rrect, borderPaint);

      // Place name tag inside bottom
      final placeName = wp.name.trim().isNotEmpty ? wp.name.trim() : 'Điểm ${i + 1}';
      _drawCenteredText(
        canvas: canvas,
        text: placeName,
        center: Offset(thumbRect.center.dx, thumbRect.bottom - 12 * scale),
        fontSize: 10 * scale,
        fontWeight: FontWeight.bold,
        color: Colors.white,
        maxWidth: thumbW - 12 * scale,
      );
    }
  }

  static void drawImageAspectFill({
    required Canvas canvas,
    required ui.Image image,
    required Rect dstRect,
  }) {
    final imgW = image.width.toDouble();
    final imgH = image.height.toDouble();
    final imgAspect = imgW / imgH;
    final dstAspect = dstRect.width / dstRect.height;

    Rect srcRect;
    if (imgAspect > dstAspect) {
      // Image is wider than dst -> crop horizontal sides
      final cropW = imgH * dstAspect;
      final cropX = (imgW - cropW) / 2;
      srcRect = Rect.fromLTWH(cropX, 0, cropW, imgH);
    } else {
      // Image is taller than dst -> crop top and bottom
      final cropH = imgW / dstAspect;
      final cropY = (imgH - cropH) / 2;
      srcRect = Rect.fromLTWH(0, cropY, imgW, cropH);
    }
    canvas.drawImageRect(image, srcRect, dstRect, Paint());
  }

  static void _drawBadgePill({
    required Canvas canvas,
    required Rect rect,
    required String text,
    required Color color,
    required double scale,
  }) {
    final rrect = RRect.fromRectAndRadius(rect, Radius.circular(rect.height / 2));
    final bgPaint = Paint()..color = color.withValues(alpha: 0.15);
    canvas.drawRRect(rrect, bgPaint);

    final borderPaint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2 * scale;
    canvas.drawRRect(rrect, borderPaint);

    _drawCenteredText(
      canvas: canvas,
      text: text,
      center: rect.center,
      fontSize: 11 * scale,
      fontWeight: FontWeight.w800,
      color: color,
      maxWidth: rect.width - 12 * scale,
    );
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

  static void _drawLeftText({
    required Canvas canvas,
    required String text,
    required Offset origin,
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
      textAlign: TextAlign.left,
      textDirection: ui.TextDirection.ltr,
      maxLines: 1,
      ellipsis: '...',
    );
    painter.layout(maxWidth: maxWidth);
    painter.paint(canvas, origin);
  }
}
