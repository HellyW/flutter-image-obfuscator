import 'dart:math' as math;
import 'dart:typed_data';

import 'pixel_image.dart';
import 'pixel_ops.dart';

/// Independent playground formats: LSB steganography cover and
/// phantom tank (dual image on white/black backgrounds).
///
/// LSB: payload bytes are hidden in the least significant bit of the
/// R/G/B channels (1 bit per channel, alpha untouched). The cover
/// looks unchanged (measured PSNR ~58), but the payload survives
/// only a lossless channel — any JPEG recompression destroys it
/// completely (bit error rate 0.5 in the 2026-12-30 experiment), so
/// the UI must say "原图/文件直传" in plain words.
///
/// Phantom tank: two grayscale images are alpha-blended so one shows
/// on a white background and the other on black. Mathematically
/// exact, but grayscale-only, each image loses half its contrast,
/// and compression / platform background changes break the effect.

/// Payload header: magic 'IMGO' + version + flags + length + CRC32.
const int lsbHeaderBytes = 4 + 1 + 1 + 4 + 4;

/// Flag: the hidden image was tomato-obfuscated before embedding
/// (extraction restores it automatically).
const int lsbFlagTomato = 1;

/// How many payload bytes a cover of [width]x[height] can hide.
int lsbCapacityBytes(int width, int height) =>
    width * height * 3 ~/ 8 - lsbHeaderBytes;

int _crc32(Uint8List data) {
  var crc = 0xFFFFFFFF;
  for (final byte in data) {
    crc ^= byte;
    for (var bit = 0; bit < 8; bit++) {
      crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xEDB88320 : crc >> 1;
    }
  }
  return crc ^ 0xFFFFFFFF;
}

/// Hides [payload] in [cover] and returns the stego image (same
/// size). Throws [ArgumentError] with capacities when it does not fit.
PixelImage lsbEmbed(PixelImage cover, Uint8List payload, {int flags = 0}) {
  final capacity = lsbCapacityBytes(cover.width, cover.height);
  if (payload.length > capacity) {
    throw ArgumentError(
      '封面容量不足：这张封面最多能藏 $capacity 字节，'
      '要藏的内容有 ${payload.length} 字节，请换更大的封面图',
    );
  }
  final stream = Uint8List(lsbHeaderBytes + payload.length);
  stream.setRange(0, 4, 'IMGO'.codeUnits);
  stream[4] = 1;
  stream[5] = flags & 0xFF;
  final length = payload.length;
  stream[6] = (length >> 24) & 0xFF;
  stream[7] = (length >> 16) & 0xFF;
  stream[8] = (length >> 8) & 0xFF;
  stream[9] = length & 0xFF;
  final crc = _crc32(payload);
  stream[10] = (crc >> 24) & 0xFF;
  stream[11] = (crc >> 16) & 0xFF;
  stream[12] = (crc >> 8) & 0xFF;
  stream[13] = crc & 0xFF;
  stream.setRange(lsbHeaderBytes, stream.length, payload);

  final out = cover.copy();
  var bitIndex = 0;
  final totalBits = stream.length * 8;
  for (
    var pixel = 0;
    pixel < cover.pixelCount && bitIndex < totalBits;
    pixel++
  ) {
    for (var channel = 0; channel < 3 && bitIndex < totalBits; channel++) {
      final bit = (stream[bitIndex >> 3] >> (7 - (bitIndex & 7))) & 1;
      final o = pixel * 4 + channel;
      out.rgba[o] = (out.rgba[o] & 0xFE) | bit;
      bitIndex++;
    }
  }
  return out;
}

/// Extracts a payload hidden by [lsbEmbed]. Throws [FormatException]
/// when the image carries no (intact) payload — wrong image, or the
/// payload was destroyed by recompression.
({Uint8List payload, int flags}) lsbExtract(PixelImage image) {
  final totalBytes = image.pixelCount * 3 ~/ 8;
  if (totalBytes < lsbHeaderBytes) {
    throw const FormatException('这张图太小，不可能藏有内容');
  }
  Uint8List readBytes(int count) {
    final out = Uint8List(count);
    var bitIndex = 0;
    final totalBits = count * 8;
    for (
      var pixel = 0;
      pixel < image.pixelCount && bitIndex < totalBits;
      pixel++
    ) {
      for (var channel = 0; channel < 3 && bitIndex < totalBits; channel++) {
        final bit = image.rgba[pixel * 4 + channel] & 1;
        if (bit == 1) out[bitIndex >> 3] |= 1 << (7 - (bitIndex & 7));
        bitIndex++;
      }
    }
    return out;
  }

  final header = readBytes(lsbHeaderBytes);
  if (String.fromCharCodes(header.sublist(0, 4)) != 'IMGO' || header[4] != 1) {
    throw const FormatException(
      '没有检测到隐藏内容：这张图不是隐写封面图，'
      '或隐藏内容已被压缩/转码破坏（隐写图必须以 PNG 原图直传）',
    );
  }
  final length =
      (header[6] << 24) | (header[7] << 16) | (header[8] << 8) | header[9];
  if (length < 0 || length > totalBytes - lsbHeaderBytes) {
    throw const FormatException('隐藏内容已损坏（长度校验失败），可能被压缩过');
  }
  final stream = readBytes(lsbHeaderBytes + length);
  final payload = Uint8List.fromList(stream.sublist(lsbHeaderBytes));
  final expectedCrc =
      (header[10] << 24) | (header[11] << 16) | (header[12] << 8) | header[13];
  if (_crc32(payload) != expectedCrc) {
    throw const FormatException('隐藏内容已损坏（校验和不一致），可能被压缩过');
  }
  return (payload: payload, flags: header[5]);
}

/// Builds a phantom-tank image: [onWhite] shows on a white
/// background, [onBlack] on black. Both are converted to grayscale
/// and contrast-compressed into opposite halves (white image into
/// [0.5, 1], black image into [0, 0.5]) so the alpha blend is exact:
/// alpha = 1 - (A - B), rgb = B / alpha. [onBlack] is resized to
/// [onWhite]'s size. Output carries real alpha — save as PNG.
PixelImage phantomTank(PixelImage onWhite, PixelImage onBlack) {
  final white = flattenOnWhite(onWhite);
  final black = onBlack.width == white.width && onBlack.height == white.height
      ? flattenOnWhite(onBlack)
      : flattenOnWhite(resizeBilinear(onBlack, white.width, white.height));
  final out = Uint8List(white.rgba.length);
  // Integer luminance (x1000) keeps multi-megapixel images fast.
  int gray1000(PixelImage image, int o) =>
      image.rgba[o] * 299 + image.rgba[o + 1] * 587 + image.rgba[o + 2] * 114;
  for (var o = 0; o < white.rgba.length; o += 4) {
    final a = 0.5 + gray1000(white, o) / 510000;
    final b = gray1000(black, o) / 510000;
    final alpha = (1 - (a - b)).clamp(0.02, 1.0);
    final rgb = (b / alpha).clamp(0.0, 1.0);
    final value = (rgb * 255).round();
    out[o] = value;
    out[o + 1] = value;
    out[o + 2] = value;
    out[o + 3] = (alpha * 255).round().clamp(1, 255);
  }
  return PixelImage(rgba: out, width: white.width, height: white.height);
}

/// Composites an RGBA image over a solid background colour — used to
/// preview a phantom tank on white / black and to verify the effect.
PixelImage compositeOver(PixelImage image, int background) {
  final out = Uint8List(image.rgba.length);
  for (var o = 0; o < image.rgba.length; o += 4) {
    final alpha = image.rgba[o + 3] / 255;
    for (var c = 0; c < 3; c++) {
      out[o + c] = (image.rgba[o + c] * alpha + background * (1 - alpha))
          .round()
          .clamp(0, 255);
    }
    out[o + 3] = 255;
  }
  return PixelImage(rgba: out, width: image.width, height: image.height);
}

/// PSNR between two same-sized images (RGB), capped at 99 for
/// identical images. Exposed for tests / quality reporting.
double psnr(PixelImage a, PixelImage b) {
  var sum = 0.0;
  final count = math.min(a.pixelCount, b.pixelCount);
  for (var pixel = 0; pixel < count; pixel++) {
    for (var c = 0; c < 3; c++) {
      final d = a.rgba[pixel * 4 + c] - b.rgba[pixel * 4 + c];
      sum += d * d;
    }
  }
  if (sum == 0) return 99;
  final mse = sum / (count * 3);
  return 10 * math.log(255 * 255 / mse) / math.ln10;
}
