import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'pixel_image.dart';
import 'pixel_ops.dart';

/// 抗转发 (robust-to-forwarding) obfuscation format.
///
/// Unlike the six pixel-permutation formats, this one is designed to
/// survive the lossy forwarding chain of chat apps (JPEG recompression,
/// downscaling, small crops) and still restore a recognisable image:
///
/// * The image is split into BxB tiles (B adaptive, see
///   [robustBlockSize]), tiles are permuted and each tile is rotated /
///   flipped by a key-derived PRNG. Tile *contents* stay intact, so
///   JPEG / scaling only damage tile boundaries — measured PSNR after
///   JPEG75 is ~30, after scale-50% + JPEG75 ~24 (experiments,
///   2026-12-30). The trade-off is weaker confusion than pixel-level
///   formats: a single tile's content remains guessable.
/// * A magenta locator frame (24 px, 16 px for small images) wraps the
///   scrambled area. It absorbs crops of a few percent: the decoder
///   finds the frame, realigns the tile grid and rescales back. A crop
///   that eats through the frame destroys alignment and is reported
///   as an explicit error instead of producing garbage.
/// * The frame redundantly encodes a 20-byte parameter header
///   (version / original size / block size / key seed / CRC) twice:
///   as magenta-shade cells in the frame's middle band, and as
///   DCT-QIM modulation (Q = [robustQimQ]) of the frame's 8x8 blocks.
///   Both channels repeat every bit across the whole perimeter with
///   majority voting, so the recipient normally needs no key at all:
///   parameters are extracted automatically even after recompression.
///   QIM lives in the frame blocks, not the picture, so a lossless
///   transfer still restores pixel-exactly. If extraction fails, the
///   manually entered key is the fallback.
/// * Alpha is flattened on white (JPEG forwarding has no alpha).
///
/// This is obfuscation, not encryption: anyone with this app can
/// restore the image, by design (the parameters travel with it).

/// QIM quantisation step. The 2026-12-30 experiment recommended
/// Q = 32 for cover-image embedding; the frame is a solid colour, so
/// the embedded coefficient sits exactly on a lattice point and a
/// larger step survives JPEG quantisation of that coefficient more
/// reliably while staying invisible inside the loud frame.
const int robustQimQ = 48;

/// DCT coefficient used for QIM (u = vertical, v = horizontal
/// frequency). Lower than the experiment's (2, 3): the frame does not
/// need stealth, and a lower frequency survives downscaling better.
const int _qimU = 1;
const int _qimV = 2;

const int _payloadBytes = 20;
const int _payloadBits = _payloadBytes * 8;

/// Tile size for an image of the given dimensions: 16 px up to a
/// 768 px long edge, then longEdge/64 rounded to a multiple of 8,
/// clamped to [16, 64] (4032 px photo -> 64). Tiny images use 8.
int robustBlockSize(int width, int height) {
  final longEdge = math.max(width, height);
  if (longEdge < 64) return 8;
  if (longEdge <= 768) return 16;
  final rounded = (longEdge / 64 / 8).round() * 8;
  return rounded.clamp(16, 64);
}

/// Locator frame thickness: 24 px, or 16 px for small images whose
/// short side is under 192 px (so the frame does not dominate).
int robustBorderSize(int width, int height) =>
    math.min(width, height) < 192 ? 16 : 24;

/// Parameters carried in the frame header.
class RobustParams {
  const RobustParams({
    required this.version,
    required this.blockSize,
    required this.border,
    required this.width,
    required this.height,
    required this.seed,
  });

  final int version;
  final int blockSize;
  final int border;

  /// Original image dimensions (before tile padding / frame).
  final int width;
  final int height;

  /// 8-byte key seed derived from the string key. Whoever extracts
  /// the header can decode — that is the point (no key entry needed).
  final Uint8List seed;

  int get paddedWidth => ((width + blockSize - 1) ~/ blockSize) * blockSize;
  int get paddedHeight => ((height + blockSize - 1) ~/ blockSize) * blockSize;
  int get canvasWidth => paddedWidth + border * 2;
  int get canvasHeight => paddedHeight + border * 2;
}

/// Derives the 8-byte seed stored in the header from a string key.
Uint8List robustSeedForKey(String key) => Uint8List.fromList(
  md5.convert(utf8.encode('robust:$key')).bytes.sublist(0, 8),
);

// ---------------------------------------------------------------------------
// PRNG (splitmix32) + tile permutation / orientation
// ---------------------------------------------------------------------------

class _Prng {
  _Prng(Uint8List seed)
    : _state =
          (seed[0] | (seed[1] << 8) | (seed[2] << 16) | (seed[3] << 24)) ^
          (seed[4] | (seed[5] << 8) | (seed[6] << 16) | (seed[7] << 24)) ^
          0x9E3779B9;

  int _state;

  int next() {
    _state = (_state + 0x9E3779B9) & 0xFFFFFFFF;
    var z = _state;
    z = ((z ^ (z >> 16)) * 0x21F0AAAD) & 0xFFFFFFFF;
    z = ((z ^ (z >> 15)) * 0x735A2D97) & 0xFFFFFFFF;
    return (z ^ (z >> 15)) & 0xFFFFFFFF;
  }

  int nextInt(int bound) => next() % bound;
}

class _TilePlan {
  _TilePlan(this.permutation, this.rotations, this.flips);

  /// permutation[sourceTile] = destination tile in the scrambled grid.
  final List<int> permutation;
  final List<int> rotations; // 0..3, quarter turns clockwise
  final List<bool> flips; // horizontal flip before rotation
}

_TilePlan _tilePlan(int tileCount, Uint8List seed) {
  final prng = _Prng(seed);
  final rotations = [for (var i = 0; i < tileCount; i++) prng.nextInt(4)];
  final flips = [for (var i = 0; i < tileCount; i++) prng.nextInt(2) == 1];
  final permutation = List<int>.generate(tileCount, (i) => i);
  for (var i = tileCount - 1; i > 0; i--) {
    final j = prng.nextInt(i + 1);
    final tmp = permutation[i];
    permutation[i] = permutation[j];
    permutation[j] = tmp;
  }
  return _TilePlan(permutation, rotations, flips);
}

/// Maps a pixel inside a tile through flip + rotation (encrypt side).
(int, int) _transformPoint(int x, int y, int b, int rotation, bool flip) {
  var px = flip ? b - 1 - x : x;
  var py = y;
  for (var r = 0; r < rotation; r++) {
    final nx = b - 1 - py;
    final ny = px;
    px = nx;
    py = ny;
  }
  return (px, py);
}

/// Precomputed per-pixel destination offsets inside a tile for every
/// (rotation, flip) combination: index = rotation * 2 + (flip ? 1 : 0),
/// entry [y * b + x] = dy * b + dx. Avoids per-pixel function calls
/// and rotation loops on multi-megapixel images.
List<Int32List> _transformTables(int b, {required bool inverse}) {
  return [
    for (var rotation = 0; rotation < 4; rotation++)
      for (final flip in const [false, true])
        Int32List.fromList([
          for (var y = 0; y < b; y++)
            for (var x = 0; x < b; x++)
              () {
                final (dx, dy) = inverse
                    ? _inverseTransformPoint(x, y, b, rotation, flip)
                    : _transformPoint(x, y, b, rotation, flip);
                return dy * b + dx;
              }(),
        ]),
  ];
}

/// Inverse of [_transformPoint].
(int, int) _inverseTransformPoint(
  int x,
  int y,
  int b,
  int rotation,
  bool flip,
) {
  var px = x;
  var py = y;
  for (var r = 0; r < (4 - rotation) % 4; r++) {
    final nx = b - 1 - py;
    final ny = px;
    px = nx;
    py = ny;
  }
  if (flip) px = b - 1 - px;
  return (px, py);
}

// ---------------------------------------------------------------------------
// Header payload (20 bytes) + CRC16
// ---------------------------------------------------------------------------

int _crc16(Uint8List data, int length) {
  var crc = 0xFFFF;
  for (var i = 0; i < length; i++) {
    crc ^= data[i] << 8;
    for (var bit = 0; bit < 8; bit++) {
      crc = (crc & 0x8000) != 0
          ? ((crc << 1) ^ 0x1021) & 0xFFFF
          : (crc << 1) & 0xFFFF;
    }
  }
  return crc;
}

Uint8List _encodePayload(RobustParams params) {
  final out = Uint8List(_payloadBytes);
  out[0] = 0x52; // 'R'
  out[1] = 0x46; // 'F'
  out[2] = params.version;
  out[3] = params.blockSize;
  out[4] = params.border;
  out[5] = (params.width >> 8) & 0xFF;
  out[6] = params.width & 0xFF;
  out[7] = (params.height >> 8) & 0xFF;
  out[8] = params.height & 0xFF;
  out.setRange(9, 17, params.seed);
  var check = 0;
  for (final byte in params.seed) {
    check ^= byte;
  }
  out[17] = check;
  final crc = _crc16(out, 18);
  out[18] = (crc >> 8) & 0xFF;
  out[19] = crc & 0xFF;
  return out;
}

RobustParams? _decodePayload(Uint8List bytes) {
  if (bytes.length != _payloadBytes) return null;
  if (bytes[0] != 0x52 || bytes[1] != 0x46) return null;
  if (bytes[2] != 1) return null;
  final blockSize = bytes[3];
  if (!const {8, 16, 24, 32, 40, 48, 56, 64}.contains(blockSize)) {
    return null;
  }
  final border = bytes[4];
  if (border != 16 && border != 24) return null;
  final width = (bytes[5] << 8) | bytes[6];
  final height = (bytes[7] << 8) | bytes[8];
  if (width < 8 || height < 8 || width > 20000 || height > 20000) {
    return null;
  }
  final seed = Uint8List.fromList(bytes.sublist(9, 17));
  var check = 0;
  for (final byte in seed) {
    check ^= byte;
  }
  if (check != bytes[17]) return null;
  final crc = _crc16(bytes, 18);
  if (crc != ((bytes[18] << 8) | bytes[19])) return null;
  return RobustParams(
    version: bytes[2],
    blockSize: blockSize,
    border: border,
    width: width,
    height: height,
    seed: seed,
  );
}

List<int> _payloadBitsOf(Uint8List payload) => [
  for (final byte in payload)
    for (var bit = 7; bit >= 0; bit--) (byte >> bit) & 1,
];

Uint8List _bitsToPayload(List<int> bits) {
  final out = Uint8List(_payloadBytes);
  for (var i = 0; i < _payloadBits; i++) {
    if (bits[i] == 1) out[i >> 3] |= 1 << (7 - (i & 7));
  }
  return out;
}

/// Which payload bit the [ordinal]-th repeated carrier (frame block /
/// frame cell) holds. The stride spreads neighbouring carriers across
/// the payload so local damage hits many bits once instead of one bit
/// many times; majority voting does the rest.
int _carrierBit(int ordinal) => (ordinal * 37) % _payloadBits;

// ---------------------------------------------------------------------------
// Frame geometry
// ---------------------------------------------------------------------------

/// The located scrambled area inside a (possibly cropped / scaled)
/// robust image, plus the remaining frame thickness on each side.
class RobustFrame {
  const RobustFrame({
    required this.left,
    required this.top,
    required this.width,
    required this.height,
    required this.thicknessLeft,
    required this.thicknessTop,
    required this.thicknessRight,
    required this.thicknessBottom,
  });

  final int left;
  final int top;
  final int width;
  final int height;
  final int thicknessLeft;
  final int thicknessTop;
  final int thicknessRight;
  final int thicknessBottom;

  int get minThickness => math.min(
    math.min(thicknessLeft, thicknessTop),
    math.min(thicknessRight, thicknessBottom),
  );
}

bool _isMagenta(int r, int g, int b) =>
    r > 140 && b > 140 && g < 120 && r - g > 70 && b - g > 70;

/// Finds the locator frame: rows/columns that are mostly magenta are
/// frame; the content rectangle is the span of rows/columns that are
/// not. Returns null when no convincing frame exists.
RobustFrame? robustDetectFrame(PixelImage image) {
  final w = image.width;
  final h = image.height;
  if (w < 48 || h < 48) return null;
  final rowMagenta = List<double>.filled(h, 0);
  final colMagenta = List<double>.filled(w, 0);
  for (var y = 0; y < h; y++) {
    var rowCount = 0;
    for (var x = 0; x < w; x++) {
      final o = (y * w + x) * 4;
      if (_isMagenta(image.rgba[o], image.rgba[o + 1], image.rgba[o + 2])) {
        rowCount++;
        colMagenta[x]++;
      }
    }
    rowMagenta[y] = rowCount / w;
  }
  for (var x = 0; x < w; x++) {
    colMagenta[x] /= h;
  }
  final contentRows = [
    for (var y = 0; y < h; y++)
      if (rowMagenta[y] < 0.5) y,
  ];
  final contentCols = [
    for (var x = 0; x < w; x++)
      if (colMagenta[x] < 0.5) x,
  ];
  if (contentRows.isEmpty || contentCols.isEmpty) return null;
  final top = contentRows.first;
  final bottom = contentRows.last;
  final left = contentCols.first;
  final right = contentCols.last;
  final frame = RobustFrame(
    left: left,
    top: top,
    width: right - left + 1,
    height: bottom - top + 1,
    thicknessLeft: left,
    thicknessTop: top,
    thicknessRight: w - 1 - right,
    thicknessBottom: h - 1 - bottom,
  );
  // A real frame surrounds the content on all four sides (a crop may
  // thin it, but some magenta must remain on every side) and the
  // content must dominate the picture.
  if (frame.minThickness < 2) return null;
  if (frame.width < w * 0.5 || frame.height < h * 0.5) return null;
  // The frame bands themselves must actually be magenta, not just
  // "not content": sample the four side midpoints.
  bool magentaAt(int x, int y) {
    final o = (y * w + x) * 4;
    return _isMagenta(image.rgba[o], image.rgba[o + 1], image.rgba[o + 2]);
  }

  final midX = left + frame.width ~/ 2;
  final midY = top + frame.height ~/ 2;
  final samples = [
    magentaAt(midX, math.max(0, top - 2)),
    magentaAt(midX, math.min(h - 1, bottom + 2)),
    magentaAt(math.max(0, left - 2), midY),
    magentaAt(math.min(w - 1, right + 2), midY),
  ];
  if (samples.where((s) => s).length < 3) return null;
  return frame;
}

// ---------------------------------------------------------------------------
// QIM + cell carriers in the frame
// ---------------------------------------------------------------------------

final List<double> _basisU = _dctBasis(_qimU);
final List<double> _basisV = _dctBasis(_qimV);

List<double> _dctBasis(int u) => [
  for (var x = 0; x < 8; x++)
    math.sqrt(2 / 8) * math.cos((2 * x + 1) * u * math.pi / 16),
];

/// Perimeter 8x8 blocks of a canvas, in row-major order. The frame is
/// exactly [border]/8 blocks thick, so these blocks are pure frame.
List<(int, int)> _perimeterBlocks(int canvasW, int canvasH, int border) {
  final bw = canvasW ~/ 8;
  final bh = canvasH ~/ 8;
  final depth = border ~/ 8;
  return [
    for (var by = 0; by < bh; by++)
      for (var bx = 0; bx < bw; bx++)
        if (bx < depth || by < depth || bx >= bw - depth || by >= bh - depth)
          (bx, by),
  ];
}

/// Frame middle-band cells (8x8 each), ordered clockwise: top row
/// left-to-right, right column, bottom row right-to-left, left column.
/// Each entry is the cell's top-left corner in canvas coordinates.
List<(int, int)> _frameCells(int canvasW, int canvasH, int border) {
  final cells = <(int, int)>[];
  final mid = border ~/ 2 - 4; // middle 8px band offset from the edge
  for (var x = border; x + 8 <= canvasW - border; x += 8) {
    cells.add((x, mid));
  }
  for (var y = border; y + 8 <= canvasH - border; y += 8) {
    cells.add((canvasW - border + mid, y));
  }
  for (var x = canvasW - border - 8; x >= border; x -= 8) {
    cells.add((x, canvasH - border + mid));
  }
  for (var y = canvasH - border - 8; y >= border; y -= 8) {
    cells.add((mid, y));
  }
  return cells;
}

void _embedHeader(PixelImage canvas, RobustParams params) {
  final bits = _payloadBitsOf(_encodePayload(params));
  final w = canvas.width;
  // Cells: bit 1 = dark magenta, bit 0 = bright magenta. Both pass
  // the magenta detector, so frame location is unaffected.
  final cells = _frameCells(w, canvas.height, params.border);
  for (var i = 0; i < cells.length; i++) {
    final (cx, cy) = cells[i];
    final dark = bits[_carrierBit(i)] == 1;
    final value = dark ? 150 : 255;
    for (var y = cy; y < cy + 8; y++) {
      for (var x = cx; x < cx + 8; x++) {
        final o = (y * w + x) * 4;
        canvas.rgba[o] = value;
        canvas.rgba[o + 1] = 0;
        canvas.rgba[o + 2] = value;
        canvas.rgba[o + 3] = 255;
      }
    }
  }
  // QIM: modulate the (_qimU, _qimV) luminance coefficient of every
  // perimeter block onto the lattice offset by the bit.
  final blocks = _perimeterBlocks(w, canvas.height, params.border);
  for (var i = 0; i < blocks.length; i++) {
    final (bx, by) = blocks[i];
    final bit = bits[_carrierBit(i)];
    var coeff = 0.0;
    for (var y = 0; y < 8; y++) {
      for (var x = 0; x < 8; x++) {
        final o = ((by * 8 + y) * w + bx * 8 + x) * 4;
        final lum =
            (canvas.rgba[o] + canvas.rgba[o + 1] + canvas.rgba[o + 2]) / 3;
        coeff += lum * _basisU[y] * _basisV[x];
      }
    }
    final target =
        ((coeff - bit * robustQimQ / 2) / robustQimQ).round() * robustQimQ +
        bit * robustQimQ / 2;
    final delta = target - coeff;
    if (delta == 0) continue;
    for (var y = 0; y < 8; y++) {
      for (var x = 0; x < 8; x++) {
        final o = ((by * 8 + y) * w + bx * 8 + x) * 4;
        final d = (delta * _basisU[y] * _basisV[x]).round();
        for (var c = 0; c < 3; c++) {
          canvas.rgba[o + c] = (canvas.rgba[o + c] + d).clamp(0, 255);
        }
      }
    }
  }
}

/// Affine map from nominal canvas coordinates to source-image
/// coordinates, for reading the header under crop/scale hypotheses
/// without materialising a resized canvas per hypothesis.
class _CanvasTransform {
  const _CanvasTransform({
    required this.canvasW,
    required this.canvasH,
    required this.scaleX,
    required this.scaleY,
    required this.offsetX,
    required this.offsetY,
  });

  final int canvasW;
  final int canvasH;
  final double scaleX;
  final double scaleY;
  final double offsetX;
  final double offsetY;

  /// Bilinear luminance sample at nominal point (x, y); null when the
  /// point falls outside the source image (cropped away).
  double? sampleLuminance(PixelImage src, double x, double y) {
    final sx = x * scaleX + offsetX;
    final sy = y * scaleY + offsetY;
    if (sx < -0.5 ||
        sy < -0.5 ||
        sx > src.width - 0.5 ||
        sy > src.height - 0.5) {
      return null;
    }
    final cx = sx.clamp(0.0, src.width - 1.0);
    final cy = sy.clamp(0.0, src.height - 1.0);
    final x0 = cx.floor();
    final y0 = cy.floor();
    final x1 = math.min(x0 + 1, src.width - 1);
    final y1 = math.min(y0 + 1, src.height - 1);
    final fx = cx - x0;
    final fy = cy - y0;
    double lum(int px, int py) {
      final o = (py * src.width + px) * 4;
      return (src.rgba[o] + src.rgba[o + 1] + src.rgba[o + 2]) / 3;
    }

    final top = lum(x0, y0) * (1 - fx) + lum(x1, y0) * fx;
    final bottom = lum(x0, y1) * (1 - fx) + lum(x1, y1) * fx;
    return top * (1 - fy) + bottom * fy;
  }
}

RobustParams? _extractWithTransform(
  PixelImage src,
  _CanvasTransform transform,
  int border,
) {
  // Channel 1: QIM majority vote over perimeter blocks.
  final qimVotes = List<int>.filled(_payloadBits, 0);
  final blocks = _perimeterBlocks(transform.canvasW, transform.canvasH, border);
  for (var i = 0; i < blocks.length; i++) {
    final (bx, by) = blocks[i];
    var coeff = 0.0;
    var sampled = 0;
    for (var y = 0; y < 8; y++) {
      for (var x = 0; x < 8; x++) {
        final lum = transform.sampleLuminance(
          src,
          bx * 8 + x + 0.5,
          by * 8 + y + 0.5,
        );
        if (lum == null) continue;
        coeff += lum * _basisU[y] * _basisV[x];
        sampled++;
      }
    }
    if (sampled < 48) continue; // block mostly cropped away
    final r = coeff % robustQimQ;
    final bit = (r - robustQimQ / 2).abs() < math.min(r, robustQimQ - r)
        ? 1
        : 0;
    qimVotes[_carrierBit(i)] += bit == 1 ? 1 : -1;
  }
  final fromQim = _decodePayload(
    _bitsToPayload([for (final v in qimVotes) v > 0 ? 1 : 0]),
  );
  if (fromQim != null && fromQim.border == border) return fromQim;

  // Channel 2: magenta-shade cells, sampled at cell centres.
  // Bright magenta luminance ~170, dark ~100; threshold in between.
  final cellVotes = List<int>.filled(_payloadBits, 0);
  final cells = _frameCells(transform.canvasW, transform.canvasH, border);
  for (var i = 0; i < cells.length; i++) {
    final (cx, cy) = cells[i];
    var sum = 0.0;
    var sampled = 0;
    for (final dy in const [2.5, 5.5]) {
      for (final dx in const [2.5, 5.5]) {
        final lum = transform.sampleLuminance(src, cx + dx, cy + dy);
        if (lum == null) continue;
        sum += lum;
        sampled++;
      }
    }
    if (sampled == 0) continue;
    final dark = sum / sampled < 135;
    cellVotes[_carrierBit(i)] += dark ? 1 : -1;
  }
  final fromCells = _decodePayload(
    _bitsToPayload([for (final v in cellVotes) v > 0 ? 1 : 0]),
  );
  if (fromCells != null && fromCells.border == border) return fromCells;
  return null;
}

/// Tries to extract the parameter header from a robust image under
/// geometry hypotheses (exact / cropped / scaled), validating magic
/// + CRC each time. Returns null when no hypothesis yields a valid
/// header (frame destroyed, or not a robust image).
RobustParams? robustExtractParams(PixelImage image) {
  final frame = robustDetectFrame(image);
  if (frame == null) return null;
  return _extractParams(image, frame);
}

RobustParams? _extractParams(PixelImage image, RobustFrame frame) {
  final hypotheses = <(_CanvasTransform, int)>[];

  // 1. Exact geometry (lossless or JPEG-only forwarding).
  for (final border in const [24, 16]) {
    hypotheses.add((
      _CanvasTransform(
        canvasW: image.width & ~7,
        canvasH: image.height & ~7,
        scaleX: 1,
        scaleY: 1,
        offsetX: 0,
        offsetY: 0,
      ),
      border,
    ));
  }
  // 2. Cropped frame, no scaling: pad back to a full frame.
  for (final border in const [24, 16]) {
    hypotheses.add((
      _CanvasTransform(
        canvasW: frame.width + border * 2,
        canvasH: frame.height + border * 2,
        scaleX: 1,
        scaleY: 1,
        offsetX: (frame.left - border).toDouble(),
        offsetY: (frame.top - border).toDouble(),
      ),
      border,
    ));
  }
  // 3. Scaled (possibly also cropped): enumerate plausible nominal
  // padded widths, most likely first (scale implied by the remaining
  // frame thickness, then common forwarding scales).
  final scaled = <(double, _CanvasTransform, int)>[];
  for (final border in const [24, 16]) {
    final thicknessScale = frame.minThickness / border;
    for (
      var paddedW = ((frame.width / 1.05) / 8).ceil() * 8;
      paddedW <= frame.width / 0.18;
      paddedW += 8
    ) {
      final scaleX = frame.width / paddedW;
      final paddedH = ((frame.height / scaleX) / 8).round() * 8;
      if (paddedH < 16) continue;
      final scaleY = frame.height / paddedH;
      if ((scaleX - scaleY).abs() / scaleX > 0.03) continue;
      // Remaining thickness cannot exceed the scaled full frame.
      if (frame.minThickness > border * scaleX + 2) continue;
      final closeness = (math.log(scaleX / thicknessScale)).abs();
      scaled.add((
        closeness,
        _CanvasTransform(
          canvasW: paddedW + border * 2,
          canvasH: paddedH + border * 2,
          scaleX: scaleX,
          scaleY: scaleY,
          offsetX: frame.left - border * scaleX,
          offsetY: frame.top - border * scaleY,
        ),
        border,
      ));
    }
  }
  scaled.sort((a, b) => a.$1.compareTo(b.$1));
  for (final (_, transform, border) in scaled.take(160)) {
    hypotheses.add((transform, border));
  }

  for (final (transform, border) in hypotheses) {
    final params = _extractWithTransform(image, transform, border);
    if (params == null) continue;
    // Cross-check geometry: the header's padded size must be
    // consistent with the detected content rectangle.
    final scaleX = frame.width / params.paddedWidth;
    final scaleY = frame.height / params.paddedHeight;
    if (scaleX < 0.15 || scaleX > 1.1) continue;
    if ((scaleX - scaleY).abs() / scaleX > 0.04) continue;
    return params;
  }
  return null;
}

// ---------------------------------------------------------------------------
// Encrypt / decrypt
// ---------------------------------------------------------------------------

/// Obfuscates [source] into the robust format. Output is larger than
/// the input by the frame (and tile padding on the right/bottom).
PixelImage robustEncrypt(PixelImage source, String key) {
  // The frame header needs enough perimeter carriers to repeat the
  // 160-bit payload; below this size extraction cannot be reliable.
  if (source.width < 192 || source.height < 144) {
    throw ArgumentError(
      '抗转发适合较大的图（至少 192×144），这张图 '
      '${source.width}×${source.height} 太小，请换其他算法',
    );
  }
  final flat = flattenOnWhite(source);
  final blockSize = robustBlockSize(flat.width, flat.height);
  final border = robustBorderSize(flat.width, flat.height);
  final params = RobustParams(
    version: 1,
    blockSize: blockSize,
    border: border,
    width: flat.width,
    height: flat.height,
    seed: robustSeedForKey(key),
  );
  final gw = params.paddedWidth ~/ blockSize;
  final gh = params.paddedHeight ~/ blockSize;
  final plan = _tilePlan(gw * gh, params.seed);
  final canvas = PixelImage(
    rgba: Uint8List(params.canvasWidth * params.canvasHeight * 4),
    width: params.canvasWidth,
    height: params.canvasHeight,
  );
  // Frame base colour (magenta), filled as 32-bit words: on
  // little-endian ABGR packing this is A=255 B=255 G=0 R=255. The
  // tile copy below overwrites the interior.
  canvas.rgba.buffer.asUint32List().fillRange(
    0,
    canvas.pixelCount,
    0xFFFF00FF,
  );
  final tables = _transformTables(blockSize, inverse: false);
  for (var tile = 0; tile < gw * gh; tile++) {
    final srcTx = tile % gw;
    final srcTy = tile ~/ gw;
    final dest = plan.permutation[tile];
    final destTx = dest % gw;
    final destTy = dest ~/ gw;
    final table = tables[plan.rotations[tile] * 2 + (plan.flips[tile] ? 1 : 0)];
    final destOriginX = border + destTx * blockSize;
    final destOriginY = border + destTy * blockSize;
    for (var y = 0; y < blockSize; y++) {
      // Edge-replicate padding beyond the original bounds.
      final sy = math.min(srcTy * blockSize + y, flat.height - 1);
      final srcRow = sy * flat.width;
      for (var x = 0; x < blockSize; x++) {
        final sx = math.min(srcTx * blockSize + x, flat.width - 1);
        final offset = table[y * blockSize + x];
        final s = (srcRow + sx) * 4;
        final d =
            ((destOriginY + offset ~/ blockSize) * canvas.width +
                destOriginX +
                offset % blockSize) *
            4;
        canvas.rgba[d] = flat.rgba[s];
        canvas.rgba[d + 1] = flat.rgba[s + 1];
        canvas.rgba[d + 2] = flat.rgba[s + 2];
        canvas.rgba[d + 3] = 255;
      }
    }
  }
  _embedHeader(canvas, params);
  return canvas;
}

/// Restores a robust-format image. Parameters are extracted from the
/// frame automatically; [key] is only the fallback when extraction
/// fails (then block size is guessed and the result is sanity-checked
/// for naturalness). Throws [FormatException] with a user-facing
/// message when the frame is missing / cropped through, or when
/// neither extraction nor the manual key can restore the image.
PixelImage robustDecrypt(PixelImage source, String key) {
  final frame = robustDetectFrame(source);
  if (frame == null) {
    throw const FormatException(
      '没有找到抗转发定位边框：这张图可能不是抗转发格式，'
      '或边框已被裁掉/压缩得太厉害，无法对齐还原',
    );
  }
  final params = _extractParams(source, frame);
  if (params != null) {
    return _restore(source, frame, params);
  }
  // Fallback: manual key + guessed geometry. Try plausible block
  // sizes, keep the most natural-looking result, and refuse to emit
  // noise when even the best guess looks wrong.
  PixelImage? best;
  var bestScore = double.infinity;
  for (final blockSize in const [16, 24, 32, 48, 64, 8]) {
    final guess = RobustParams(
      version: 1,
      blockSize: blockSize,
      border: 24,
      width: frame.width,
      height: frame.height,
      seed: robustSeedForKey(key),
    );
    final restored = _restore(source, frame, guess, cropToOriginal: false);
    final score = _gradientScore(restored);
    if (score < bestScore) {
      bestScore = score;
      best = restored;
    }
  }
  if (best == null || bestScore > 26) {
    throw const FormatException(
      '参数头提取失败，手动密钥也无法还原（密钥可能不对，'
      '或图片被压缩/裁剪得太厉害）',
    );
  }
  return best;
}

PixelImage _restore(
  PixelImage source,
  RobustFrame frame,
  RobustParams params, {
  bool cropToOriginal = true,
}) {
  final inner = cropPixels(
    source,
    frame.left,
    frame.top,
    frame.width,
    frame.height,
  );
  final grid =
      (inner.width == params.paddedWidth && inner.height == params.paddedHeight)
      ? inner
      : resizeBilinear(inner, params.paddedWidth, params.paddedHeight);
  final b = params.blockSize;
  final gw = params.paddedWidth ~/ b;
  final gh = params.paddedHeight ~/ b;
  final plan = _tilePlan(gw * gh, params.seed);
  final out = PixelImage(
    rgba: Uint8List(params.paddedWidth * params.paddedHeight * 4),
    width: params.paddedWidth,
    height: params.paddedHeight,
  );
  final tables = _transformTables(b, inverse: true);
  for (var tile = 0; tile < gw * gh; tile++) {
    final dest = plan.permutation[tile];
    final destTx = dest % gw;
    final destTy = dest ~/ gw;
    final srcTx = tile % gw;
    final srcTy = tile ~/ gw;
    final table = tables[plan.rotations[tile] * 2 + (plan.flips[tile] ? 1 : 0)];
    for (var y = 0; y < b; y++) {
      final srcRow = (destTy * b + y) * grid.width + destTx * b;
      for (var x = 0; x < b; x++) {
        final offset = table[y * b + x];
        final s = (srcRow + x) * 4;
        final d =
            ((srcTy * b + offset ~/ b) * out.width + srcTx * b + offset % b) *
            4;
        out.rgba[d] = grid.rgba[s];
        out.rgba[d + 1] = grid.rgba[s + 1];
        out.rgba[d + 2] = grid.rgba[s + 2];
        out.rgba[d + 3] = 255;
      }
    }
  }
  if (!cropToOriginal ||
      (params.width == params.paddedWidth &&
          params.height == params.paddedHeight)) {
    return out;
  }
  return cropPixels(out, 0, 0, params.width, params.height);
}

/// Mean capped adjacent-pixel difference (lower = more natural).
/// Local copy of the recogniser's idea, kept here so the obfuscation
/// layer does not depend on services.
double _gradientScore(PixelImage image) {
  var sum = 0.0;
  var count = 0;
  final stepX = math.max(1, image.width ~/ 128);
  final stepY = math.max(1, image.height ~/ 128);
  double diff(int a, int b) {
    final d =
        ((image.rgba[a] - image.rgba[b]).abs() +
            (image.rgba[a + 1] - image.rgba[b + 1]).abs() +
            (image.rgba[a + 2] - image.rgba[b + 2]).abs()) /
        3;
    return d > 64 ? 64 : d;
  }

  for (var y = 0; y < image.height; y += stepY) {
    for (var x = 0; x < image.width - 1; x += stepX) {
      sum += diff((y * image.width + x) * 4, (y * image.width + x + 1) * 4);
      count++;
    }
  }
  for (var y = 0; y < image.height - 1; y += stepY) {
    for (var x = 0; x < image.width; x += stepX) {
      sum += diff((y * image.width + x) * 4, ((y + 1) * image.width + x) * 4);
      count++;
    }
  }
  return count == 0 ? 0 : sum / count;
}
