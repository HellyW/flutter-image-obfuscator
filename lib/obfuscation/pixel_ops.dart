import 'dart:typed_data';

import 'pixel_image.dart';

/// Bilinear resize of an RGBA image. Used by the robust （抗转发）
/// decoder to restore the original tile grid after a forwarded image
/// was scaled, and by the phantom-tank generator to align two images.
PixelImage resizeBilinear(PixelImage src, int width, int height) {
  if (width == src.width && height == src.height) return src.copy();
  final out = Uint8List(width * height * 4);
  final scaleX = src.width / width;
  final scaleY = src.height / height;
  for (var y = 0; y < height; y++) {
    final srcY = ((y + 0.5) * scaleY - 0.5).clamp(0.0, src.height - 1.0);
    final y0 = srcY.floor();
    final y1 = (y0 + 1).clamp(0, src.height - 1);
    final fy = srcY - y0;
    for (var x = 0; x < width; x++) {
      final srcX = ((x + 0.5) * scaleX - 0.5).clamp(0.0, src.width - 1.0);
      final x0 = srcX.floor();
      final x1 = (x0 + 1).clamp(0, src.width - 1);
      final fx = srcX - x0;
      final d = (y * width + x) * 4;
      for (var c = 0; c < 4; c++) {
        final top =
            src.rgba[(y0 * src.width + x0) * 4 + c] * (1 - fx) +
            src.rgba[(y0 * src.width + x1) * 4 + c] * fx;
        final bottom =
            src.rgba[(y1 * src.width + x0) * 4 + c] * (1 - fx) +
            src.rgba[(y1 * src.width + x1) * 4 + c] * fx;
        out[d + c] = (top * (1 - fy) + bottom * fy).round().clamp(0, 255);
      }
    }
  }
  return PixelImage(rgba: out, width: width, height: height);
}

/// Crops [src] to the rectangle ([left], [top], [width], [height]),
/// which must lie inside the image.
PixelImage cropPixels(
  PixelImage src,
  int left,
  int top,
  int width,
  int height,
) {
  final out = Uint8List(width * height * 4);
  for (var y = 0; y < height; y++) {
    final srcOffset = ((top + y) * src.width + left) * 4;
    out.setRange(y * width * 4, (y + 1) * width * 4, src.rgba, srcOffset);
  }
  return PixelImage(rgba: out, width: width, height: height);
}

/// Composites [src] over an opaque white background. The robust
/// format (and JPEG forwarding in general) has no alpha channel, so
/// transparency is flattened up front instead of turning black.
PixelImage flattenOnWhite(PixelImage src) {
  // Fast path: already opaque (photos/screenshots) — return as-is.
  // Callers must treat the result as read-only.
  var opaque = true;
  for (var i = 3; i < src.rgba.length; i += 4) {
    if (src.rgba[i] != 255) {
      opaque = false;
      break;
    }
  }
  if (opaque) return src;
  final out = Uint8List(src.rgba.length);
  for (var i = 0; i < src.rgba.length; i += 4) {
    final a = src.rgba[i + 3];
    if (a == 255) {
      out[i] = src.rgba[i];
      out[i + 1] = src.rgba[i + 1];
      out[i + 2] = src.rgba[i + 2];
    } else {
      final inv = 255 - a;
      out[i] = (src.rgba[i] * a + 255 * inv) ~/ 255;
      out[i + 1] = (src.rgba[i + 1] * a + 255 * inv) ~/ 255;
      out[i + 2] = (src.rgba[i + 2] * a + 255 * inv) ~/ 255;
    }
    out[i + 3] = 255;
  }
  return PixelImage(rgba: out, width: src.width, height: src.height);
}
