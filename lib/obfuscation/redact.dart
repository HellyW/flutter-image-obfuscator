import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'pixel_image.dart';

/// Smart local redaction （智能打码）: only the sensitive rectangles of
/// an image are scrambled / mosaicked, the rest stays untouched.
///
/// Regions are stored in normalised coordinates (0..1, top-left
/// origin) so a token stays valid if the recipient's copy has the
/// same aspect ratio; the pixel rectangle is derived per image size.
///
/// Reversible mode shuffles the pixels inside each rectangle with a
/// key-derived Fisher-Yates permutation. Restoration needs the exact
/// same pixel rectangles, so the token also records the source image
/// size and restoration warns when the size differs (a resized /
/// recompressed copy cannot be restored pixel-exactly).
enum RedactMethod {
  /// Key-derived pixel shuffle inside each region; restorable with
  /// the token. Lossless transfer required.
  reversible,

  /// Block-average mosaic; not restorable.
  mosaic,

  /// Box blur; not restorable.
  blur,
}

extension RedactMethodInfo on RedactMethod {
  String get displayName => switch (this) {
    RedactMethod.reversible => '可逆混淆',
    RedactMethod.mosaic => '马赛克',
    RedactMethod.blur => '模糊',
  };

  bool get restorable => this == RedactMethod.reversible;
}

/// What a region was detected as (or manually added).
enum RegionKind { face, text, barcode, plate, idCard, manual }

extension RegionKindInfo on RegionKind {
  String get displayName => switch (this) {
    RegionKind.face => '人脸',
    RegionKind.text => '文字',
    RegionKind.barcode => '二维码/条码',
    RegionKind.plate => '疑似车牌',
    RegionKind.idCard => '疑似证件号',
    RegionKind.manual => '手动区域',
  };
}

/// One sensitive rectangle in normalised coordinates.
class SensitiveRegion {
  const SensitiveRegion({
    required this.kind,
    required this.left,
    required this.top,
    required this.width,
    required this.height,
    this.label,
    this.enabled = true,
  });

  final RegionKind kind;

  /// Normalised 0..1, top-left origin.
  final double left;
  final double top;
  final double width;
  final double height;

  /// Optional recognised text snippet (never the full sensitive
  /// string in UI; kept for classification only, not serialised).
  final String? label;

  final bool enabled;

  double get right => left + width;
  double get bottom => top + height;

  SensitiveRegion copyWith({bool? enabled, RegionKind? kind}) {
    return SensitiveRegion(
      kind: kind ?? this.kind,
      left: left,
      top: top,
      width: width,
      height: height,
      label: label,
      enabled: enabled ?? this.enabled,
    );
  }

  /// Grows the rectangle by [fraction] of its own size on each side
  /// (clamped to the image), so detection boxes that hug a face or a
  /// plate still cover the edges.
  SensitiveRegion expanded(double fraction) {
    final dx = width * fraction;
    final dy = height * fraction;
    final l = (left - dx).clamp(0.0, 1.0);
    final t = (top - dy).clamp(0.0, 1.0);
    final r = (right + dx).clamp(0.0, 1.0);
    final b = (bottom + dy).clamp(0.0, 1.0);
    return SensitiveRegion(
      kind: kind,
      left: l,
      top: t,
      width: r - l,
      height: b - t,
      label: label,
      enabled: enabled,
    );
  }

  /// Pixel rectangle (x, y, w, h) for an image of [imageWidth] x
  /// [imageHeight], clamped inside the image. May be empty.
  (int, int, int, int) pixelRect(int imageWidth, int imageHeight) {
    final x = (left * imageWidth).floor().clamp(0, imageWidth);
    final y = (top * imageHeight).floor().clamp(0, imageHeight);
    final r = (right * imageWidth).ceil().clamp(0, imageWidth);
    final b = (bottom * imageHeight).ceil().clamp(0, imageHeight);
    return (x, y, r - x, b - y);
  }

  Map<String, Object?> toJson() => {
    'k': kind.name,
    // Per-mille integers keep the token short and stable.
    'x': (left * 10000).round(),
    'y': (top * 10000).round(),
    'w': (width * 10000).round(),
    'h': (height * 10000).round(),
  };

  static SensitiveRegion? fromJson(Object? raw) {
    if (raw is! Map) return null;
    try {
      return SensitiveRegion(
        kind: RegionKind.values.byName(raw['k'] as String? ?? 'manual'),
        left: (raw['x'] as num) / 10000,
        top: (raw['y'] as num) / 10000,
        width: (raw['w'] as num) / 10000,
        height: (raw['h'] as num) / 10000,
      );
    } catch (_) {
      return null;
    }
  }
}

/// Classifies a recognised text block: Chinese licence plate or ID
/// number patterns get their own kind so the UI can call them out.
/// This is a heuristic on OCR output, not a guarantee — the UI
/// labels them 疑似 and the user confirms every region.
RegionKind classifyTextRegion(String text) {
  final compact = text.replaceAll(RegExp(r'[\s·•\-]'), '');
  // 18-digit ID number (last char may be X) or 15-digit legacy.
  if (RegExp(r'^\d{17}[\dXx]$').hasMatch(compact) ||
      RegExp(r'^\d{15}$').hasMatch(compact)) {
    return RegionKind.idCard;
  }
  // Plate: province char + letter + 5-6 alphanumerics (new energy 6).
  if (RegExp(
    r'^[京津沪渝冀豫云辽黑湘皖鲁新苏浙赣鄂桂甘晋蒙陕吉闽贵粤青藏川宁琼使领][A-Z][A-Z0-9]{5,6}$',
  ).hasMatch(compact)) {
    return RegionKind.plate;
  }
  // Long digit runs (bank card / phone) are worth flagging as ID-ish.
  if (RegExp(r'^\d{11,19}$').hasMatch(compact)) {
    return RegionKind.idCard;
  }
  return RegionKind.text;
}

/// Deterministic PRNG stream derived from key + region identity, so
/// the same token restores exactly what was scrambled.
class _KeyStream {
  _KeyStream(String seed) : _seed = seed;

  final String _seed;
  int _counter = 0;
  List<int> _block = const [];
  int _offset = 0;

  int nextInt(int bound) {
    // Rejection-free modulo bias is acceptable for a visual shuffle;
    // determinism is what matters here.
    var value = 0;
    for (var i = 0; i < 4; i++) {
      value = (value << 8) | _nextByte();
    }
    return value % bound;
  }

  int _nextByte() {
    if (_offset >= _block.length) {
      _block = md5.convert(utf8.encode('$_seed#${_counter++}')).bytes;
      _offset = 0;
    }
    return _block[_offset++];
  }
}

List<int> _permutation(int count, String seed) {
  final perm = List<int>.generate(count, (i) => i);
  final stream = _KeyStream(seed);
  for (var i = count - 1; i > 0; i--) {
    final j = stream.nextInt(i + 1);
    final tmp = perm[i];
    perm[i] = perm[j];
    perm[j] = tmp;
  }
  return perm;
}

String _regionSeed(String key, int index, (int, int, int, int) rect) =>
    'redact|$key|$index|${rect.$1},${rect.$2},${rect.$3},${rect.$4}';

/// Applies [method] to every enabled region of [source] and returns
/// a new image; pixels outside all regions are byte-identical.
PixelImage applyRedaction(
  PixelImage source,
  List<SensitiveRegion> regions, {
  required RedactMethod method,
  String key = '0.666',
}) {
  final out = source.copy();
  final active = regions.where((r) => r.enabled).toList();
  for (var i = 0; i < active.length; i++) {
    final rect = active[i].pixelRect(source.width, source.height);
    if (rect.$3 <= 0 || rect.$4 <= 0) continue;
    switch (method) {
      case RedactMethod.reversible:
        _shuffleRegion(out, rect, _regionSeed(key, i, rect), inverse: false);
      case RedactMethod.mosaic:
        _mosaicRegion(out, rect);
      case RedactMethod.blur:
        _blurRegion(out, rect);
    }
  }
  return out;
}

/// Restores a reversibly-redacted image. Regions are undone in
/// reverse order so overlapping regions round-trip exactly.
PixelImage restoreRedaction(
  PixelImage source,
  List<SensitiveRegion> regions, {
  String key = '0.666',
}) {
  final out = source.copy();
  final active = regions.where((r) => r.enabled).toList();
  for (var i = active.length - 1; i >= 0; i--) {
    final rect = active[i].pixelRect(source.width, source.height);
    if (rect.$3 <= 0 || rect.$4 <= 0) continue;
    _shuffleRegion(out, rect, _regionSeed(key, i, rect), inverse: true);
  }
  return out;
}

void _shuffleRegion(
  PixelImage image,
  (int, int, int, int) rect,
  String seed, {
  required bool inverse,
}) {
  final (x, y, w, h) = rect;
  final count = w * h;
  if (count < 2) return;
  final perm = _permutation(count, seed);
  final src = Uint8List.fromList(image.rgba);
  int offsetOf(int index) =>
      ((y + index ~/ w) * image.width + (x + index % w)) * 4;
  for (var i = 0; i < count; i++) {
    // Forward: out[perm[i]] = src[i]. Inverse: out[i] = src[perm[i]].
    final from = inverse ? perm[i] : i;
    final to = inverse ? i : perm[i];
    final s = offsetOf(from);
    final d = offsetOf(to);
    image.rgba[d] = src[s];
    image.rgba[d + 1] = src[s + 1];
    image.rgba[d + 2] = src[s + 2];
    image.rgba[d + 3] = src[s + 3];
  }
}

void _mosaicRegion(PixelImage image, (int, int, int, int) rect) {
  final (x, y, w, h) = rect;
  // Block size scales with the region so faces/plates are unreadable
  // but the block structure still reads as mosaic, not a solid fill.
  final block = (w > h ? w : h) ~/ 8;
  final size = block < 6 ? 6 : (block > 32 ? 32 : block);
  final src = Uint8List.fromList(image.rgba);
  for (var by = y; by < y + h; by += size) {
    for (var bx = x; bx < x + w; bx += size) {
      final bw = (bx + size > x + w) ? x + w - bx : size;
      final bh = (by + size > y + h) ? y + h - by : size;
      var r = 0, g = 0, b = 0, a = 0;
      for (var yy = by; yy < by + bh; yy++) {
        for (var xx = bx; xx < bx + bw; xx++) {
          final o = (yy * image.width + xx) * 4;
          r += src[o];
          g += src[o + 1];
          b += src[o + 2];
          a += src[o + 3];
        }
      }
      final n = bw * bh;
      r ~/= n;
      g ~/= n;
      b ~/= n;
      a ~/= n;
      for (var yy = by; yy < by + bh; yy++) {
        for (var xx = bx; xx < bx + bw; xx++) {
          final o = (yy * image.width + xx) * 4;
          image.rgba[o] = r;
          image.rgba[o + 1] = g;
          image.rgba[o + 2] = b;
          image.rgba[o + 3] = a;
        }
      }
    }
  }
}

void _blurRegion(PixelImage image, (int, int, int, int) rect) {
  final (x, y, w, h) = rect;
  final radius = ((w > h ? w : h) ~/ 12).clamp(3, 24);
  // Two box-blur passes (horizontal then vertical) approximate a
  // gaussian; edges clamp to the region so outside pixels never
  // bleed in or out.
  for (var pass = 0; pass < 2; pass++) {
    final src = Uint8List.fromList(image.rgba);
    for (var yy = y; yy < y + h; yy++) {
      for (var xx = x; xx < x + w; xx++) {
        var r = 0, g = 0, b = 0, a = 0, n = 0;
        for (var d = -radius; d <= radius; d++) {
          final sx = pass == 0 ? (xx + d).clamp(x, x + w - 1) : xx;
          final sy = pass == 0 ? yy : (yy + d).clamp(y, y + h - 1);
          final o = (sy * image.width + sx) * 4;
          r += src[o];
          g += src[o + 1];
          b += src[o + 2];
          a += src[o + 3];
          n++;
        }
        final o = (yy * image.width + xx) * 4;
        image.rgba[o] = r ~/ n;
        image.rgba[o + 1] = g ~/ n;
        image.rgba[o + 2] = b ~/ n;
        image.rgba[o + 3] = a ~/ n;
      }
    }
  }
}

/// Redaction 口令: regions + key + source size, copyable as text.
/// Separate prefix from the whole-image IMGOBF1 token so old tokens
/// keep parsing exactly as before; the key is in plain sight, same
/// as the parameter token, and the UI says so.
const redactTokenPrefix = 'IMGRED1:';

class RedactToken {
  const RedactToken({
    required this.regions,
    required this.key,
    required this.sourceWidth,
    required this.sourceHeight,
  });

  final List<SensitiveRegion> regions;
  final String key;
  final int sourceWidth;
  final int sourceHeight;
}

String encodeRedactToken({
  required List<SensitiveRegion> regions,
  required String key,
  required int sourceWidth,
  required int sourceHeight,
}) {
  final payload = jsonEncode({
    'v': 1,
    'key': key,
    'sw': sourceWidth,
    'sh': sourceHeight,
    'regions': [
      for (final region in regions.where((r) => r.enabled)) region.toJson(),
    ],
  });
  return '$redactTokenPrefix${base64Url.encode(utf8.encode(payload))}';
}

/// Parses a redaction token found anywhere in [text]; null when
/// absent or invalid.
RedactToken? decodeRedactToken(String text) {
  final match = RegExp(
    '${RegExp.escape(redactTokenPrefix)}([A-Za-z0-9_\\-=]+)',
  ).firstMatch(text);
  if (match == null) return null;
  try {
    var encoded = match.group(1)!;
    while (encoded.length % 4 != 0) {
      encoded += '=';
    }
    final decoded = jsonDecode(utf8.decode(base64Url.decode(encoded)));
    if (decoded is! Map) return null;
    final rawRegions = decoded['regions'];
    if (rawRegions is! List || rawRegions.isEmpty) return null;
    final regions = <SensitiveRegion>[];
    for (final raw in rawRegions) {
      final region = SensitiveRegion.fromJson(raw);
      if (region == null) return null;
      regions.add(region);
    }
    return RedactToken(
      regions: regions,
      key: decoded['key'] as String? ?? '0.666',
      sourceWidth: (decoded['sw'] as num?)?.toInt() ?? 0,
      sourceHeight: (decoded['sh'] as num?)?.toInt() ?? 0,
    );
  } catch (_) {
    return null;
  }
}
