import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

/// Pixel-tile morph animation for the encrypt / decrypt transition.
///
/// The current image is cut into a grid of tiles (a single
/// [CustomPainter] issuing `drawImageRect` per tile — no hundreds of
/// widgets). Encrypt: tidy tiles scatter with staggered delays,
/// rotation and a scan-light sweep, then land back home as the
/// scrambled result. Decrypt: tiles start displaced and rotate back
/// into place, assembling the restored image.
///
/// The animation runs in parallel with the real (isolate) processing:
/// it scatters first, hovers while [resultImage] is still null, and
/// settles once the result arrives. Tapping skips to the end (or arms
/// an instant settle if the result is not ready yet).
class PixelMorphView extends StatefulWidget {
  const PixelMorphView({
    super.key,
    required this.sourceImage,
    required this.resultImage,
    required this.encrypt,
    this.onSettled,
  });

  /// Downsampled source image (stage-sized is plenty).
  final ui.Image sourceImage;

  /// Downsampled result image; null while processing is still running.
  final ui.Image? resultImage;

  /// True for 混淆 (scatter), false for 解密 (assemble).
  final bool encrypt;

  /// Called once the tiles have landed on the result image.
  final VoidCallback? onSettled;

  @override
  State<PixelMorphView> createState() => _PixelMorphViewState();
}

class _PixelMorphViewState extends State<PixelMorphView>
    with TickerProviderStateMixin {
  late final AnimationController _scatter;
  late final AnimationController _hover;
  late final AnimationController _settle;
  bool _skipArmed = false;
  bool _settled = false;

  @override
  void initState() {
    super.initState();
    _scatter = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 920),
      value: widget.encrypt ? 0 : 1,
    );
    _hover = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1800),
    )..repeat();
    _settle = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 760),
    );
    if (widget.encrypt) _scatter.forward();
    if (widget.resultImage != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _beginSettle());
    }
  }

  @override
  void didUpdateWidget(PixelMorphView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.resultImage == null && widget.resultImage != null) {
      _beginSettle();
    }
  }

  void _beginSettle() {
    if (_settled || !mounted) return;
    if (_skipArmed) {
      _finish();
      return;
    }
    // If the scatter is still running, let it mostly play out first so
    // a fast result does not cut the morph short.
    final remaining = widget.encrypt ? (1 - _scatter.value) * 920 : 0.0;
    if (remaining > 120) {
      Future<void>.delayed(Duration(milliseconds: remaining.round()), () {
        if (mounted && !_settled) _runSettle();
      });
    } else {
      _runSettle();
    }
  }

  void _runSettle() {
    if (_settled || !mounted) return;
    if (_skipArmed) {
      _finish();
      return;
    }
    _settle.forward().whenComplete(_finish);
  }

  void _finish() {
    if (_settled) return;
    _settled = true;
    _hover.stop();
    widget.onSettled?.call();
  }

  void _skip() {
    if (_settled) return;
    _skipArmed = true;
    _scatter.value = 1;
    if (widget.resultImage != null) {
      _settle.value = 1;
      _finish();
    }
  }

  @override
  void dispose() {
    _scatter.dispose();
    _hover.dispose();
    _settle.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: _skip,
      child: AnimatedBuilder(
        animation: Listenable.merge([_scatter, _hover, _settle]),
        builder: (context, _) => CustomPaint(
          painter: _PixelMorphPainter(
            source: widget.sourceImage,
            result: widget.resultImage,
            encrypt: widget.encrypt,
            scatterT: _scatter.value,
            settleT: _settled ? 1 : _settle.value,
            hoverT: _hover.value,
            waiting: widget.resultImage == null,
          ),
          size: Size.infinite,
        ),
      ),
    );
  }
}

class _PixelMorphPainter extends CustomPainter {
  const _PixelMorphPainter({
    required this.source,
    required this.result,
    required this.encrypt,
    required this.scatterT,
    required this.settleT,
    required this.hoverT,
    required this.waiting,
  });

  final ui.Image source;
  final ui.Image? result;
  final bool encrypt;
  final double scatterT;
  final double settleT;
  final double hoverT;
  final bool waiting;

  static const _accent = Color(0xFF00C2D8);
  static const _violet = Color(0xFF6C5CE7);
  static const _warm = Color(0xFFFFB37A);

  double _stagger(double t, double delay) {
    final local = ((t - delay) / (1 - delay)).clamp(0.0, 1.0);
    // easeInOutCubic
    return local < 0.5
        ? 4 * local * local * local
        : 1 - math.pow(-2 * local + 2, 3) / 2;
  }

  double _hash(int i, int salt) {
    var x = (i + 1) * 2654435761 + salt * 40503;
    x = (x ^ (x >> 13)) * 1274126177;
    return ((x ^ (x >> 16)) & 0xFFFF) / 0xFFFF;
  }

  @override
  void paint(Canvas canvas, Size size) {
    final aspect = source.width / source.height;
    final rect = _containRect(size, aspect);
    final cols = (13 * math.sqrt(aspect)).round().clamp(10, 16);
    final rows = (cols / aspect).round().clamp(8, 18);
    final tileW = rect.width / cols;
    final tileH = rect.height / rows;
    final count = cols * rows;

    final order = List<int>.generate(count, (i) => i)
      ..shuffle(math.Random(20261230));
    // order[cell] = tile shown there; invert to tile -> shuffled cell.
    final shuffledCell = List<int>.filled(count, 0);
    for (var cell = 0; cell < count; cell++) {
      shuffledCell[order[cell]] = cell;
    }

    final motion = settleT > 0 ? settleT : scatterT;
    final glowAlpha = (math.sin(motion * math.pi)).clamp(0.0, 1.0);

    // Soft glow behind the stage while tiles are in flight.
    if (glowAlpha > 0.01) {
      final glow = Paint()
        ..shader = RadialGradient(
          colors: [
            _accent.withValues(alpha: 0.22 * glowAlpha),
            _violet.withValues(alpha: 0.10 * glowAlpha),
            const Color(0x00000000),
          ],
        ).createShader(rect.inflate(40));
      canvas.drawRect(rect.inflate(40), glow);
    }

    final srcTileW = source.width / cols;
    final srcTileH = source.height / rows;
    final resTileW = (result?.width ?? source.width) / cols;
    final resTileH = (result?.height ?? source.height) / rows;
    final imagePaint = Paint()..filterQuality = FilterQuality.medium;
    final strokePaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;

    for (var i = 0; i < count; i++) {
      final homeX = i % cols;
      final homeY = i ~/ cols;
      final cell = shuffledCell[i];
      final cellX = cell % cols;
      final cellY = cell ~/ cols;
      final delay = _hash(i, 7) * 0.38;
      final p = _stagger(scatterT, delay);
      final q = _stagger(settleT, delay * 0.7);

      // Position: home -> shuffled (scatter), then shuffled -> home.
      final double fx;
      final double fy;
      if (settleT > 0) {
        fx = _lerp(cellX.toDouble(), homeX.toDouble(), q);
        fy = _lerp(cellY.toDouble(), homeY.toDouble(), q);
      } else {
        fx = _lerp(homeX.toDouble(), cellX.toDouble(), p);
        fy = _lerp(homeY.toDouble(), cellY.toDouble(), p);
      }
      // Arc lift + hover float while waiting for the result.
      final flight = settleT > 0
          ? math.sin(q * math.pi)
          : math.sin(p * math.pi);
      final hover = waiting && scatterT >= 1
          ? math.sin(hoverT * math.pi * 2 + _hash(i, 13) * math.pi * 2) * 2.2
          : 0.0;
      final center = Offset(
        rect.left + (fx + 0.5) * tileW,
        rect.top + (fy + 0.5) * tileH - flight * tileH * 0.35 + hover,
      );
      final dir = _hash(i, 21) > 0.5 ? 1.0 : -1.0;
      final rotation = dir * 0.5 * flight * (0.4 + _hash(i, 29) * 0.6);
      final scale = 1 - 0.16 * flight;
      final gap = 2.4 * flight;

      canvas.save();
      canvas.translate(center.dx, center.dy);
      canvas.rotate(rotation);
      canvas.scale(scale);
      final dst = Rect.fromCenter(
        center: Offset.zero,
        width: tileW - gap,
        height: tileH - gap,
      );
      final srcRect = Rect.fromLTWH(
        homeX * srcTileW,
        homeY * srcTileH,
        srcTileW,
        srcTileH,
      );
      if (result != null && q > 0) {
        // Crossfade tile content source -> result while landing.
        if (q < 1) {
          imagePaint.color = Color.fromRGBO(255, 255, 255, 1 - q);
          canvas.drawImageRect(source, srcRect, dst, imagePaint);
        }
        imagePaint.color = Color.fromRGBO(255, 255, 255, q);
        canvas.drawImageRect(
          result!,
          Rect.fromLTWH(homeX * resTileW, homeY * resTileH, resTileW, resTileH),
          dst,
          imagePaint,
        );
        imagePaint.color = const Color(0xFFFFFFFF);
      } else {
        canvas.drawImageRect(source, srcRect, dst, imagePaint);
      }
      if (flight > 0.03) {
        strokePaint.color = Color.lerp(
          _accent,
          _violet,
          _hash(i, 37),
        )!.withValues(alpha: 0.55 * flight);
        canvas.drawRRect(
          RRect.fromRectAndRadius(dst, const Radius.circular(3)),
          strokePaint,
        );
      }
      canvas.restore();
    }

    _paintScanBand(canvas, rect, motion);
    _paintParticles(canvas, rect, glowAlpha);
  }

  void _paintScanBand(Canvas canvas, Rect rect, double motion) {
    if (motion <= 0.01 || motion >= 0.99) return;
    final bandX = rect.left + rect.width * motion;
    final band = Rect.fromLTWH(bandX - 34, rect.top, 68, rect.height);
    final paint = Paint()
      ..blendMode = BlendMode.plus
      ..shader = LinearGradient(
        colors: [
          const Color(0x0000C2D8),
          _accent.withValues(alpha: 0.20),
          Color(0xFFFFFFFF).withValues(alpha: 0.28),
          _violet.withValues(alpha: 0.16),
          const Color(0x006C5CE7),
        ],
      ).createShader(band);
    canvas.save();
    canvas.clipRect(rect);
    canvas.drawRect(band, paint);
    canvas.restore();
  }

  void _paintParticles(Canvas canvas, Rect rect, double intensity) {
    if (intensity <= 0.02) return;
    final paint = Paint();
    const colors = [_accent, _violet, _warm, Color(0xFFFFFFFF)];
    for (var i = 0; i < 40; i++) {
      final seedX = _hash(i, 41);
      final drift = (hoverT + _hash(i, 47)) % 1.0;
      final x = rect.left + seedX * rect.width;
      final y = rect.bottom - drift * rect.height;
      final alpha = math.sin(drift * math.pi) * 0.7 * intensity;
      if (alpha <= 0.01) continue;
      paint.color = colors[i % colors.length].withValues(alpha: alpha);
      canvas.drawCircle(Offset(x, y), 1.2 + _hash(i, 53) * 2.0, paint);
    }
  }

  Rect _containRect(Size size, double aspect) {
    var width = size.width;
    var height = width / aspect;
    if (height > size.height) {
      height = size.height;
      width = height * aspect;
    }
    return Rect.fromCenter(
      center: Offset(size.width / 2, size.height / 2),
      width: width,
      height: height,
    );
  }

  double _lerp(double a, double b, double t) => a + (b - a) * t;

  @override
  bool shouldRepaint(_PixelMorphPainter old) =>
      old.source != source ||
      old.result != result ||
      old.encrypt != encrypt ||
      old.scatterT != scatterT ||
      old.settleT != settleT ||
      old.hoverT != hoverT ||
      old.waiting != waiting;
}
