import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'algorithms.dart';
import 'pixel_image.dart';
import 'robust.dart';

/// Applies [algorithm] to [source] in [mode] and returns a new image.
///
/// Decryption is the strict inverse of encryption for the same algorithm
/// and options. The only size change is [ObfuscationAlgorithm.block],
/// whose output is padded up to a multiple of 32 in both dimensions (on
/// decrypt, an already-padded input keeps its size, so the restored image
/// may carry the padding on its right/bottom edges).
///
/// The mapping formulas follow the reference formats (see NOTICE.md) so
/// results are pixel-compatible with other tools implementing them.
PixelImage processPixels(
  PixelImage source,
  ObfuscationAlgorithm algorithm,
  ProcessMode mode,
  ObfuscationOptions options,
) {
  options.validateFor(algorithm);
  final encrypt = mode == ProcessMode.encrypt;
  return switch (algorithm) {
    ObfuscationAlgorithm.robust =>
      encrypt
          ? robustEncrypt(source, options.stringKey)
          : robustDecrypt(source, options.stringKey),
    ObfuscationAlgorithm.tomato => _tomato(
      source,
      encrypt,
      options.tomatoTimes,
    ),
    ObfuscationAlgorithm.picEncryptRowColumn => _picEncryptRowColumn(
      source,
      encrypt,
      options.logisticKey,
    ),
    ObfuscationAlgorithm.picEncryptRow => _picEncryptRow(
      source,
      encrypt,
      options.logisticKey,
    ),
    ObfuscationAlgorithm.rowPixel => _rowPixel(
      source,
      encrypt,
      options.stringKey,
    ),
    ObfuscationAlgorithm.perPixel => _perPixel(
      source,
      encrypt,
      options.stringKey,
    ),
    ObfuscationAlgorithm.block => _block(source, encrypt, options.stringKey),
  };
}

void _copyPixel(Uint8List out, int outIndex, Uint8List src, int srcIndex) {
  final o = outIndex * 4;
  final s = srcIndex * 4;
  out[o] = src[s];
  out[o + 1] = src[s + 1];
  out[o + 2] = src[s + 2];
  out[o + 3] = src[s + 3];
}

// ---------------------------------------------------------------------------
// Shared permutation generators
// ---------------------------------------------------------------------------

/// MD5-derived Fisher-Yates shuffle used by 行像素 / 逐像素 / 方块.
///
/// For i from length-1 down to 1: take MD5 of the UTF-8 bytes of
/// `"$key$i"`, interpret the first 7 hex digits as an integer, reduce it
/// modulo (i + 1) to get the swap partner for position i.
List<int> md5Shuffle(int length, String key) {
  final arr = List<int>.generate(length, (i) => i);
  for (var i = length - 1; i > 0; i--) {
    final digest = md5.convert(utf8.encode('$key$i'));
    final rand =
        int.parse(digest.toString().substring(0, 7), radix: 16) % (i + 1);
    final tmp = arr[rand];
    arr[rand] = arr[i];
    arr[i] = tmp;
  }
  return arr;
}

/// Logistic-map permutation used by the PicEncrypt formats.
///
/// Generates [n] values: v[0] = [x1], v[i] = 3.9999999 * v[i-1] *
/// (1 - v[i-1]). The permutation is the indices sorted by value ascending
/// (ties keep the smaller index first). Also returns the last generated
/// value v[n-1], which the row/column format chains into the next
/// row/column.
({List<int> positions, double lastValue}) logisticPositions(double x1, int n) {
  final values = Float64List(n);
  var x = x1;
  if (n > 0) {
    values[0] = x;
    for (var i = 1; i < n; i++) {
      x = 3.9999999 * x * (1 - x);
      values[i] = x;
    }
  }
  final positions = List<int>.generate(n, (i) => i);
  positions.sort((a, b) {
    final byValue = values[a].compareTo(values[b]);
    return byValue != 0 ? byValue : a.compareTo(b);
  });
  return (positions: positions, lastValue: n == 0 ? x1 : values[n - 1]);
}

// ---------------------------------------------------------------------------
// 小番茄 (Tomato)
// ---------------------------------------------------------------------------

PixelImage _tomato(PixelImage src, bool encrypt, int times) {
  final n = src.pixelCount;
  final positions = _gilbertPositions(src.width, src.height);
  // Java Math.round(x) == floor(x + 0.5) for the positive values here.
  final baseOffset = (((math.sqrt(5) - 1) / 2) * n + 0.5).floor() % n;
  final offset = (times % n) * baseOffset % n;
  final out = Uint8List(src.rgba.length);
  for (var i = 0; i < n; i++) {
    final shifted = positions[(i + offset) % n];
    if (encrypt) {
      _copyPixel(out, shifted, src.rgba, positions[i]);
    } else {
      _copyPixel(out, positions[i], src.rgba, shifted);
    }
  }
  return PixelImage(rgba: out, width: src.width, height: src.height);
}

/// Gilbert space-filling curve traversal order (pixel indices).
Int32List _gilbertPositions(int width, int height) {
  final positions = Int32List(width * height);
  var pos = 0;

  int floorDiv2(int a) => (a - a % 2) ~/ 2; // Dart % is Euclidean for b > 0.
  int signum(int a) => a > 0 ? 1 : (a < 0 ? -1 : 0);

  void generate(int x, int y, int ax, int ay, int bx, int by) {
    final w = (ax + ay).abs();
    final h = (bx + by).abs();
    final dax = signum(ax);
    final day = signum(ay);
    final dbx = signum(bx);
    final dby = signum(by);

    if (h == 1) {
      var cx = x;
      var cy = y;
      for (var i = 0; i < w; i++) {
        positions[pos++] = cx + cy * width;
        cx += dax;
        cy += day;
      }
      return;
    }
    if (w == 1) {
      var cx = x;
      var cy = y;
      for (var i = 0; i < h; i++) {
        positions[pos++] = cx + cy * width;
        cx += dbx;
        cy += dby;
      }
      return;
    }

    var ax2 = floorDiv2(ax);
    var ay2 = floorDiv2(ay);
    var bx2 = floorDiv2(bx);
    var by2 = floorDiv2(by);
    final w2 = (ax2 + ay2).abs();
    final h2 = (bx2 + by2).abs();

    if (2 * w > 3 * h) {
      if ((w2 & 1) == 1 && w > 2) {
        ax2 += dax;
        ay2 += day;
      }
      generate(x, y, ax2, ay2, bx, by);
      generate(x + ax2, y + ay2, ax - ax2, ay - ay2, bx, by);
    } else {
      if ((h2 & 1) == 1 && h > 2) {
        bx2 += dbx;
        by2 += dby;
      }
      generate(x, y, bx2, by2, ax2, ay2);
      generate(x + bx2, y + by2, ax, ay, bx - bx2, by - by2);
      generate(
        x + (ax - dax) + (bx2 - dbx),
        y + (ay - day) + (by2 - dby),
        -bx2,
        -by2,
        -(ax - ax2),
        -(ay - ay2),
      );
    }
  }

  if (width >= height) {
    generate(0, 0, width, 0, 0, height);
  } else {
    generate(0, 0, 0, height, width, 0);
  }
  return positions;
}

// ---------------------------------------------------------------------------
// PicEncrypt 行 / 行列
// ---------------------------------------------------------------------------

PixelImage _picEncryptRow(PixelImage src, bool encrypt, double key) {
  final w = src.width;
  final h = src.height;
  final positions = logisticPositions(key, w).positions;
  final out = Uint8List(src.rgba.length);
  for (var i = 0; i < w; i++) {
    final m = positions[i];
    for (var j = 0; j < h; j++) {
      if (encrypt) {
        _copyPixel(out, i + j * w, src.rgba, m + j * w);
      } else {
        _copyPixel(out, m + j * w, src.rgba, i + j * w);
      }
    }
  }
  return PixelImage(rgba: out, width: w, height: h);
}

PixelImage _picEncryptRowColumn(PixelImage src, bool encrypt, double key) {
  final w = src.width;
  final h = src.height;

  // One pass over rows; each row's Logistic sequence starts where the
  // previous row's sequence ended (the chain restarts from the key for
  // the column pass).
  Uint8List rowPass(Uint8List input, bool inverse) {
    final out = Uint8List(input.length);
    var x = key;
    for (var j = 0; j < h; j++) {
      final result = logisticPositions(x, w);
      x = result.lastValue;
      final positions = result.positions;
      final offset = j * w;
      for (var i = 0; i < w; i++) {
        if (!inverse) {
          _copyPixel(out, i + offset, input, positions[i] + offset);
        } else {
          _copyPixel(out, positions[i] + offset, input, i + offset);
        }
      }
    }
    return out;
  }

  Uint8List columnPass(Uint8List input, bool inverse) {
    final out = Uint8List(input.length);
    var x = key;
    for (var i = 0; i < w; i++) {
      final result = logisticPositions(x, h);
      x = result.lastValue;
      final positions = result.positions;
      for (var j = 0; j < h; j++) {
        if (!inverse) {
          _copyPixel(out, i + j * w, input, i + positions[j] * w);
        } else {
          _copyPixel(out, i + positions[j] * w, input, i + j * w);
        }
      }
    }
    return out;
  }

  final Uint8List result;
  if (encrypt) {
    result = columnPass(rowPass(src.rgba, false), false);
  } else {
    result = rowPass(columnPass(src.rgba, true), true);
  }
  return PixelImage(rgba: result, width: w, height: h);
}

// ---------------------------------------------------------------------------
// 行像素 / 逐像素
// ---------------------------------------------------------------------------

PixelImage _rowPixel(PixelImage src, bool encrypt, String key) {
  final w = src.width;
  final h = src.height;
  final xArray = md5Shuffle(w, key);
  final out = Uint8List(src.rgba.length);
  for (var i = 0; i < w; i++) {
    for (var j = 0; j < h; j++) {
      final m = xArray[(xArray[j % w] + i) % w];
      if (encrypt) {
        _copyPixel(out, i + j * w, src.rgba, m + j * w);
      } else {
        _copyPixel(out, m + j * w, src.rgba, i + j * w);
      }
    }
  }
  return PixelImage(rgba: out, width: w, height: h);
}

PixelImage _perPixel(PixelImage src, bool encrypt, String key) {
  final w = src.width;
  final h = src.height;
  final xArray = md5Shuffle(w, key);
  final yArray = md5Shuffle(h, key);
  final out = Uint8List(src.rgba.length);
  for (var i = 0; i < w; i++) {
    for (var j = 0; j < h; j++) {
      final m = xArray[(xArray[j % w] + i) % w];
      final n = yArray[(yArray[m % h] + j) % h];
      if (encrypt) {
        _copyPixel(out, i + j * w, src.rgba, m + n * w);
      } else {
        _copyPixel(out, m + n * w, src.rgba, i + j * w);
      }
    }
  }
  return PixelImage(rgba: out, width: w, height: h);
}

// ---------------------------------------------------------------------------
// 方块 (Block)
// ---------------------------------------------------------------------------

PixelImage _block(PixelImage src, bool encrypt, String key) {
  const xBlockCount = 32;
  const yBlockCount = 32;
  final w = src.width;
  final h = src.height;
  // Note: both shuffles use the same key and length, so xArray == yArray;
  // that is part of the reference format and kept for compatibility.
  final xArray = md5Shuffle(xBlockCount, key);
  final yArray = md5Shuffle(yBlockCount, key);

  final newWidth = w % xBlockCount > 0 ? w + xBlockCount - w % xBlockCount : w;
  final newHeight = h % yBlockCount > 0 ? h + yBlockCount - h % yBlockCount : h;
  final blockWidth = newWidth ~/ xBlockCount;
  final blockHeight = newHeight ~/ yBlockCount;

  final out = Uint8List(newWidth * newHeight * 4);
  for (var i = 0; i < newWidth; i++) {
    for (var j = 0; j < newHeight; j++) {
      var n = j;
      var m =
          (xArray[(n ~/ blockHeight) % xBlockCount] * blockWidth + i) %
          newWidth;
      m = xArray[m ~/ blockWidth] * blockWidth + m % blockWidth;
      n =
          (yArray[(m ~/ blockWidth) % yBlockCount] * blockHeight + n) %
          newHeight;
      n = yArray[n ~/ blockHeight] * blockHeight + n % blockHeight;
      if (encrypt) {
        // Padded area samples the source with wrap-around (tiling).
        _copyPixel(out, i + j * newWidth, src.rgba, (m % w) + (n % h) * w);
      } else {
        _copyPixel(out, m + n * newWidth, src.rgba, (i % w) + (j % h) * w);
      }
    }
  }
  return PixelImage(rgba: out, width: newWidth, height: newHeight);
}
