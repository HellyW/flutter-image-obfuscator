import 'dart:math' as math;
import 'dart:typed_data';

import '../obfuscation/obfuscation.dart';

/// Auto-recognition of an obfuscated image's algorithm + parameters.
///
/// The input is trial-decrypted under a candidate set of common
/// parameters (plus parameters the user has used before) and each
/// trial is scored by image naturalness: in a real image neighbouring
/// pixels are similar, in a wrongly decrypted one they are noise.
///
/// Performance design (the important part): a trial never decrypts
/// the whole image, and the image is never downscaled before trial
/// decryption (that would destroy the pixel permutation). Instead
/// each candidate exposes an inverse mapping `output (x, y) -> source
/// pixel index`, and only a sampled grid of adjacent pixel pairs is
/// evaluated through it:
///
/// * 小番茄: Gilbert order is generated once (O(n)) and shared by all
///   times candidates; inverse indices for the sampled positions are
///   found with one marker scan instead of a full inverse table.
/// * PicEncrypt 行 / 行像素 / 逐像素 / 方块: the inverse mapping is
///   O(1) per sampled pair after an O(width) permutation setup.
/// * PicEncrypt 行列: the row/column Logistic seed chains cost O(n)
///   simple iterations per key (unavoidable — every row/column seed
///   depends on all previous ones), but no per-row/per-column sort of
///   the full image happens: row permutations are built only for
///   sampled rows, and the column inverse is a rank query over the
///   Logistic orbit (O(height) per sampled pair, no sort). The
///   sample grid is coarser for this family to bound the rank cost.
///
/// Scoring uses the mean capped colour difference of adjacent pairs,
/// taking the worse of the horizontal / vertical directions (a wrong
/// row-only permutation still looks smooth vertically) and including
/// pairs straddling the 32x32 block grid lines (a wrong 方块 key
/// keeps block interiors smooth; only the boundaries jump).
class RecognitionCandidate {
  const RecognitionCandidate({
    required this.algorithm,
    required this.options,
    this.fromUser = false,
    this.paramLabelOverride,
  });

  final ObfuscationAlgorithm algorithm;
  final ObfuscationOptions options;

  /// True when the parameters came from the user's presets / history.
  /// Such candidates get a small ranking bonus: parameters the user
  /// actually uses are more likely than generic defaults.
  final bool fromUser;

  /// Overrides [paramLabel] (robust images whose parameters were
  /// extracted from the frame need no key at all).
  final String? paramLabelOverride;

  String get paramLabel =>
      paramLabelOverride ??
      switch (algorithm.keyKind) {
        KeyKind.none => '次数 ×${options.tomatoTimes}',
        KeyKind.logisticDecimal => '密钥 ${options.logisticKey}',
        KeyKind.string =>
          options.stringKey.isEmpty ? '空密钥' : '密钥 ${options.stringKey}',
      };

  String get label => '${algorithm.displayName} · $paramLabel';

  String get dedupeKey => switch (algorithm.keyKind) {
    KeyKind.none => '${algorithm.name}|${options.tomatoTimes}',
    KeyKind.logisticDecimal => '${algorithm.name}|${options.logisticKey}',
    KeyKind.string => '${algorithm.name}|${options.stringKey}',
  };
}

/// One scored candidate. Lower [score] is more natural.
class ScoredCandidate {
  const ScoredCandidate({
    required this.candidate,
    required this.score,
    required this.confidence,
    this.preview,
  });

  final RecognitionCandidate candidate;

  /// Mean capped adjacent-pixel colour difference of the trial
  /// decryption (0 = perfectly smooth, ~70+ = noise).
  final double score;

  /// Heuristic 0-100 confidence, from the absolute score and the
  /// margin to the runner-up. Not a probability.
  final int confidence;

  /// Small preview rendered through the inverse mapping (nearest
  /// sampling), for the top candidates only.
  final PixelImage? preview;
}

class RecognitionOutcome {
  const RecognitionOutcome({required this.ranked, required this.reliable});

  /// All candidates, best first.
  final List<ScoredCandidate> ranked;

  /// Whether the best candidate looks like a real image and clearly
  /// beats the runner-up. When false the parameters are probably
  /// outside the candidate set, or the image was recompressed.
  final bool reliable;

  ScoredCandidate get best => ranked.first;
}

/// The default candidate set: every algorithm with the parameters
/// other tools ship as defaults, plus [extra] user parameters first
/// (deduplicated, capped so a long history cannot blow up the cost).
List<RecognitionCandidate> recognitionCandidates({
  List<RecognitionCandidate> extra = const [],
}) {
  final seen = <String>{};
  final result = <RecognitionCandidate>[];
  void add(RecognitionCandidate c) {
    if (seen.add(c.dedupeKey)) result.add(c);
  }

  for (final c in extra.take(8)) {
    add(
      RecognitionCandidate(
        algorithm: c.algorithm,
        options: c.options,
        fromUser: true,
      ),
    );
  }
  for (final times in [1, 2, 3]) {
    add(
      RecognitionCandidate(
        algorithm: ObfuscationAlgorithm.tomato,
        options: ObfuscationOptions(tomatoTimes: times),
      ),
    );
  }
  for (final algorithm in [
    ObfuscationAlgorithm.picEncryptRowColumn,
    ObfuscationAlgorithm.picEncryptRow,
  ]) {
    for (final key in [0.666, 0.114514, 0.1145, 0.5]) {
      add(
        RecognitionCandidate(
          algorithm: algorithm,
          options: ObfuscationOptions(logisticKey: key),
        ),
      );
    }
  }
  for (final algorithm in [
    ObfuscationAlgorithm.robust,
    ObfuscationAlgorithm.rowPixel,
    ObfuscationAlgorithm.perPixel,
    ObfuscationAlgorithm.block,
  ]) {
    for (final key in ['0.666', '0.114514', '']) {
      add(
        RecognitionCandidate(
          algorithm: algorithm,
          options: ObfuscationOptions(stringKey: key),
        ),
      );
    }
  }
  return result;
}

/// Mean capped colour difference between two RGBA pixels (alpha
/// ignored; fully transparent pairs carry no signal and are skipped
/// by the caller). Capping damps genuine strong edges (text, line
/// art) so they do not drown the noise signal.
double pixelDifference(Uint8List rgba, int indexA, int indexB) {
  final a = indexA * 4;
  final b = indexB * 4;
  final diff =
      ((rgba[a] - rgba[b]).abs() +
          (rgba[a + 1] - rgba[b + 1]).abs() +
          (rgba[a + 2] - rgba[b + 2]).abs()) /
      3;
  return diff > 64 ? 64 : diff;
}

/// Naturalness score of a decoded image directly (lower = more
/// natural). Exposed for tests and as the reference definition of
/// the sampled score used during recognition.
double naturalnessScore(PixelImage image) {
  final samples = _SampleGrid(image.width, image.height, dense: true);
  return _scorePairs(image, samples, (x, y) => y * image.width + x);
}

/// Trial-decrypts [source] under every candidate and ranks them.
/// Runs synchronously; callers put it in a background isolate.
RecognitionOutcome recognizePixels(
  PixelImage source, {
  List<RecognitionCandidate> extra = const [],
  int previewCount = 5,
}) {
  // Robust （抗转发） images announce themselves: locator frame +
  // parameter header. When the header extracts, that is conclusive —
  // no trial decryption needed, and no key either.
  if (robustDetectFrame(source) != null) {
    final params = robustExtractParams(source);
    if (params != null) {
      final decoded = robustDecrypt(source, '');
      final previewWidth = math.min(144, decoded.width);
      return RecognitionOutcome(
        reliable: true,
        ranked: [
          ScoredCandidate(
            candidate: const RecognitionCandidate(
              algorithm: ObfuscationAlgorithm.robust,
              options: ObfuscationOptions(stringKey: ''),
              paramLabelOverride: '参数自动提取 · 免口令',
            ),
            score: naturalnessScore(decoded),
            confidence: 99,
            preview: resizeBilinear(
              decoded,
              previewWidth,
              math.max(
                1,
                (previewWidth * decoded.height / decoded.width).round(),
              ),
            ),
          ),
        ],
      );
    }
  }
  final allCandidates = recognitionCandidates(extra: extra);
  final robustCandidates = allCandidates
      .where((c) => c.algorithm == ObfuscationAlgorithm.robust)
      .toList();
  final candidates = allCandidates
      .where((c) => c.algorithm != ObfuscationAlgorithm.robust)
      .toList();
  final robustPreviews = <String, PixelImage>{};
  final shared = _SharedSetup(source);
  final scored = <({RecognitionCandidate candidate, double score})>[];
  final mappings = <String, _DecryptMapping>{};

  void scoreCandidate(RecognitionCandidate candidate) {
    final mapping = _DecryptMapping.build(source, candidate, shared);
    mappings[candidate.dedupeKey] = mapping;
    final dense =
        candidate.algorithm != ObfuscationAlgorithm.picEncryptRowColumn;
    final grid = _SampleGrid(mapping.outWidth, mapping.outHeight, dense: dense);
    mapping.prepare(grid.neededPositions);
    var score = _scorePairs(source, grid, mapping.sourceIndexAt);
    // Small prior for parameters the user actually uses.
    if (candidate.fromUser) score *= 0.98;
    scored.add((candidate: candidate, score: score));
  }

  // Staged elimination: PicEncrypt 行列 candidates cost O(n) seed
  // chains each, everything else is near-free. A wrong trial cannot
  // produce a natural image, so when a cheap candidate already
  // decrypts to a clearly natural image with a wide margin, the
  // 行列 family cannot be the answer and is skipped entirely. When
  // the image really is 行列, every cheap trial stays noise and the
  // expensive family runs.
  final expensive = candidates
      .where((c) => c.algorithm == ObfuscationAlgorithm.picEncryptRowColumn)
      .toList();
  for (final candidate in candidates) {
    if (candidate.algorithm != ObfuscationAlgorithm.picEncryptRowColumn) {
      scoreCandidate(candidate);
    }
  }
  scored.sort((a, b) => a.score.compareTo(b.score));
  final cheapBest = scored.first.score;
  final cheapSecond = scored.length > 1 ? scored[1].score : cheapBest * 2;
  final cheapDecisive = cheapBest <= 9 && cheapSecond >= cheapBest * 2;
  if (!cheapDecisive) {
    for (final candidate in expensive) {
      scoreCandidate(candidate);
    }
    scored.sort((a, b) => a.score.compareTo(b.score));
  }

  // Frame present but header extraction failed: trial the robust
  // candidates with manual keys and merge them into the ranking.
  if (robustDetectFrame(source) != null) {
    for (final candidate in robustCandidates) {
      try {
        final decoded = robustDecrypt(source, candidate.options.stringKey);
        final previewWidth = math.min(144, decoded.width);
        robustPreviews[candidate.dedupeKey] = resizeBilinear(
          decoded,
          previewWidth,
          math.max(1, (previewWidth * decoded.height / decoded.width).round()),
        );
        scored.add((
          candidate: candidate,
          score: naturalnessScore(decoded) * (candidate.fromUser ? 0.98 : 1),
        ));
      } on FormatException {
        // Manual key cannot restore it; not a candidate.
      }
    }
    scored.sort((a, b) => a.score.compareTo(b.score));
  }

  final best = scored.first.score;
  final second = scored.length > 1 ? scored[1].score : best * 2;
  final reliable = best <= 22 && second >= best * 1.5;
  final bestConfidence = _confidence(best, second);

  final ranked = <ScoredCandidate>[];
  for (var i = 0; i < scored.length; i++) {
    final entry = scored[i];
    PixelImage? preview;
    if (i < previewCount) {
      preview =
          robustPreviews[entry.candidate.dedupeKey] ??
          mappings[entry.candidate.dedupeKey]!.renderPreview(source);
    }
    ranked.add(
      ScoredCandidate(
        candidate: entry.candidate,
        score: entry.score,
        confidence: i == 0
            ? bestConfidence
            : (bestConfidence * best / math.max(entry.score, 0.001))
                  .round()
                  .clamp(0, 99),
        preview: preview,
      ),
    );
  }
  return RecognitionOutcome(ranked: ranked, reliable: reliable);
}

int _confidence(double best, double second) {
  final quality = (1 - best / 45).clamp(0.0, 1.0);
  final margin = second + best <= 0
      ? 1.0
      : ((second - best) / (second + best)).clamp(0.0, 1.0);
  return (100 * (0.55 * quality + 0.45 * margin)).round().clamp(0, 99);
}

/// Sampled adjacent pairs: a general grid plus pairs straddling the
/// 32x32 block-grid lines.
class _SampleGrid {
  _SampleGrid(int width, int height, {required bool dense}) {
    final target = dense ? 96 : 32;
    final stepX = math.max(1, width ~/ target);
    final stepY = math.max(1, height ~/ target);
    for (var y = stepY ~/ 2; y < height - 1; y += stepY) {
      for (var x = stepX ~/ 2; x < width - 1; x += stepX) {
        generalH.add((x, y));
        generalV.add((x, y));
      }
    }
    if (width >= 64 && height >= 64) {
      final boundaryTarget = dense ? 64 : 24;
      final bStepY = math.max(1, height ~/ boundaryTarget);
      final bStepX = math.max(1, width ~/ boundaryTarget);
      for (var k = 1; k < 32; k++) {
        final bx = (k * width) ~/ 32;
        if (bx <= 0 || bx >= width) continue;
        for (var y = bStepY ~/ 2; y < height; y += bStepY) {
          boundaryH.add((bx - 1, y));
        }
        final by = (k * height) ~/ 32;
        if (by <= 0 || by >= height) continue;
        for (var x = bStepX ~/ 2; x < width; x += bStepX) {
          boundaryV.add((x, by - 1));
        }
      }
    }
    if (generalH.isEmpty) {
      // Tiny image: sample everything.
      for (var y = 0; y < height - 1; y++) {
        for (var x = 0; x < width - 1; x++) {
          generalH.add((x, y));
          generalV.add((x, y));
        }
      }
    }
  }

  final List<(int, int)> generalH = [];
  final List<(int, int)> generalV = [];
  final List<(int, int)> boundaryH = [];
  final List<(int, int)> boundaryV = [];

  /// Every output position the score touches (both pair members),
  /// for mappings that need preparation (小番茄 inverse lookup).
  Set<(int, int)> get neededPositions {
    final needed = <(int, int)>{};
    for (final (x, y) in generalH) {
      needed.add((x, y));
      needed.add((x + 1, y));
    }
    for (final (x, y) in generalV) {
      needed.add((x, y));
      needed.add((x, y + 1));
    }
    for (final (x, y) in boundaryH) {
      needed.add((x, y));
      needed.add((x + 1, y));
    }
    for (final (x, y) in boundaryV) {
      needed.add((x, y));
      needed.add((x, y + 1));
    }
    return needed;
  }
}

double _meanPairDiff(
  PixelImage source,
  List<(int, int)> pairs,
  int dx,
  int dy,
  int Function(int x, int y) sourceIndexAt,
) {
  if (pairs.isEmpty) return 0;
  var sum = 0.0;
  var count = 0;
  for (final (x, y) in pairs) {
    final a = sourceIndexAt(x, y);
    final b = sourceIndexAt(x + dx, y + dy);
    // Skip pairs that are transparent on both sides: no signal.
    if (source.rgba[a * 4 + 3] < 10 && source.rgba[b * 4 + 3] < 10) {
      continue;
    }
    sum += pixelDifference(source.rgba, a, b);
    count++;
  }
  return count == 0 ? 0 : sum / count;
}

double _scorePairs(
  PixelImage source,
  _SampleGrid grid,
  int Function(int x, int y) sourceIndexAt,
) {
  final general = math.max(
    _meanPairDiff(source, grid.generalH, 1, 0, sourceIndexAt),
    _meanPairDiff(source, grid.generalV, 0, 1, sourceIndexAt),
  );
  final boundary = math.max(
    _meanPairDiff(source, grid.boundaryH, 1, 0, sourceIndexAt),
    _meanPairDiff(source, grid.boundaryV, 0, 1, sourceIndexAt),
  );
  // Boundary pairs are a subset of image content for non-block
  // formats, so they get slightly less weight; for a wrong 方块 key
  // they are the only place the noise shows.
  return math.max(general, boundary * 0.9);
}

/// Setup shared across candidates (Gilbert order, MD5 shuffles).
class _SharedSetup {
  _SharedSetup(this.source);

  final PixelImage source;
  Int32List? _gilbert;
  final Map<String, List<int>> _shuffles = {};
  final Map<String, List<int>> _inverseShuffles = {};

  Int32List get gilbert => _gilbert ??= _gilbertPositionsFor(source);

  List<int> shuffle(int length, String key) =>
      _shuffles.putIfAbsent('$length|$key', () => md5Shuffle(length, key));

  List<int> inverseShuffle(int length, String key) =>
      _inverseShuffles.putIfAbsent('$length|$key', () {
        final shuffle = this.shuffle(length, key);
        final inverse = List<int>.filled(length, 0);
        for (var i = 0; i < length; i++) {
          inverse[shuffle[i]] = i;
        }
        return inverse;
      });
}

/// Inverse mapping of one candidate's decryption:
/// output pixel (x, y) comes from source pixel [sourceIndexAt].
abstract class _DecryptMapping {
  _DecryptMapping(this.source);

  final PixelImage source;
  int get outWidth => source.width;
  int get outHeight => source.height;

  /// Prepares any lookup the sampled [positions] need.
  void prepare(Set<(int, int)> positions) {}

  int sourceIndexAt(int x, int y);

  /// Nearest-sampled preview through the mapping. Aliased, but a
  /// correct candidate is recognisable and a wrong one is noise —
  /// which is all a candidate card needs.
  PixelImage renderPreview(PixelImage source) {
    final previewWidth = math.min(144, outWidth);
    final previewHeight = math.max(
      1,
      (previewWidth * outHeight / outWidth).round(),
    );
    final needed = <(int, int)>{};
    for (var py = 0; py < previewHeight; py++) {
      final y = (py * outHeight) ~/ previewHeight;
      for (var px = 0; px < previewWidth; px++) {
        needed.add(((px * outWidth) ~/ previewWidth, y));
      }
    }
    prepare(needed);
    final rgba = Uint8List(previewWidth * previewHeight * 4);
    for (var py = 0; py < previewHeight; py++) {
      final y = (py * outHeight) ~/ previewHeight;
      for (var px = 0; px < previewWidth; px++) {
        final x = (px * outWidth) ~/ previewWidth;
        final s = sourceIndexAt(x, y) * 4;
        final d = (py * previewWidth + px) * 4;
        rgba[d] = source.rgba[s];
        rgba[d + 1] = source.rgba[s + 1];
        rgba[d + 2] = source.rgba[s + 2];
        rgba[d + 3] = source.rgba[s + 3];
      }
    }
    return PixelImage(rgba: rgba, width: previewWidth, height: previewHeight);
  }

  static _DecryptMapping build(
    PixelImage source,
    RecognitionCandidate candidate,
    _SharedSetup shared,
  ) {
    final options = candidate.options;
    return switch (candidate.algorithm) {
      ObfuscationAlgorithm.tomato => _TomatoMapping(
        source,
        shared,
        options.tomatoTimes,
      ),
      ObfuscationAlgorithm.picEncryptRow => _PicRowMapping(
        source,
        options.logisticKey,
      ),
      ObfuscationAlgorithm.picEncryptRowColumn => _PicRowColumnMapping(
        source,
        options.logisticKey,
      ),
      ObfuscationAlgorithm.rowPixel => _RowPixelMapping(
        source,
        shared,
        options.stringKey,
      ),
      ObfuscationAlgorithm.perPixel => _PerPixelMapping(
        source,
        shared,
        options.stringKey,
      ),
      ObfuscationAlgorithm.block => _BlockMapping(
        source,
        shared,
        options.stringKey,
      ),
      // Filtered out before trial scoring; see recognizePixels.
      ObfuscationAlgorithm.robust => _BlockMapping(
        source,
        shared,
        options.stringKey,
      ),
    };
  }
}

class _TomatoMapping extends _DecryptMapping {
  _TomatoMapping(super.source, this._shared, this._times);

  final _SharedSetup _shared;
  final int _times;
  final Map<int, int> _inverse = {};

  int get _offset {
    final n = source.pixelCount;
    final base = (((math.sqrt(5) - 1) / 2) * n + 0.5).floor() % n;
    return (_times % n) * base % n;
  }

  @override
  void prepare(Set<(int, int)> positions) {
    final wanted = <int>{
      for (final (x, y) in positions)
        if (!_inverse.containsKey(y * source.width + x)) y * source.width + x,
    };
    if (wanted.isEmpty) return;
    // One marker scan over the Gilbert order finds the curve index
    // of every wanted position: O(n) time, O(n) bytes, no full
    // inverse table (which would be another O(n) ints).
    final marker = Uint8List(source.pixelCount);
    for (final p in wanted) {
      marker[p] = 1;
    }
    final order = _shared.gilbert;
    for (var i = 0; i < order.length; i++) {
      final p = order[i];
      if (marker[p] == 1) _inverse[p] = i;
    }
  }

  @override
  int sourceIndexAt(int x, int y) {
    final n = source.pixelCount;
    final i = _inverse[y * source.width + x]!;
    return _shared.gilbert[(i + _offset) % n];
  }
}

class _PicRowMapping extends _DecryptMapping {
  _PicRowMapping(super.source, double key)
    : _inverse = _inverseOf(logisticPositions(key, source.width).positions);

  final List<int> _inverse;

  static List<int> _inverseOf(List<int> positions) {
    final inverse = List<int>.filled(positions.length, 0);
    for (var i = 0; i < positions.length; i++) {
      inverse[positions[i]] = i;
    }
    return inverse;
  }

  @override
  int sourceIndexAt(int x, int y) => y * source.width + _inverse[x];
}

/// PicEncrypt 行列 inverse mapping. See the library doc for the cost
/// design: seed chains are O(n) iterations, row permutations are
/// sorted only for sampled rows, the column inverse is a rank query.
class _PicRowColumnMapping extends _DecryptMapping {
  _PicRowColumnMapping(super.source, this._key) {
    _rowSeeds = _chainSeeds(_key, source.height, source.width);
    _colSeeds = _chainSeeds(_key, source.width, source.height);
    _orbitBuffer = Float64List(math.max(source.width, source.height));
  }

  final double _key;
  late final Float64List _rowSeeds;
  late final Float64List _colSeeds;
  late final Float64List _orbitBuffer;
  final Map<int, List<int>> _rowInverseCache = {};

  /// Seeds for successive rows/columns: seed[0] = key, seed[k+1] is
  /// the last Logistic value of the sequence starting at seed[k].
  /// The whole chain is one orbit sampled every (length - 1) steps.
  static Float64List _chainSeeds(double key, int count, int length) {
    final seeds = Float64List(count);
    var x = key;
    for (var k = 0; k < count; k++) {
      seeds[k] = x;
      for (var i = 1; i < length; i++) {
        x = 3.9999999 * x * (1 - x);
      }
    }
    return seeds;
  }

  List<int> _rowInverse(int y) => _rowInverseCache.putIfAbsent(y, () {
    final positions = logisticPositions(_rowSeeds[y], source.width).positions;
    final inverse = List<int>.filled(positions.length, 0);
    for (var i = 0; i < positions.length; i++) {
      inverse[positions[i]] = i;
    }
    return inverse;
  });

  /// Rank of the y-th Logistic value (from column [i]'s seed) among
  /// the column's values: that rank is inv_pc_i[y], the source row
  /// that lands on output row y. O(height), no sort.
  int _columnInverseAt(int i, int y) {
    final h = source.height;
    final buffer = _orbitBuffer;
    var x = _colSeeds[i];
    for (var j = 0; j < h; j++) {
      buffer[j] = x;
      x = 3.9999999 * x * (1 - x);
    }
    final target = buffer[y];
    var rank = 0;
    for (var j = 0; j < h; j++) {
      if (buffer[j] < target || (buffer[j] == target && j < y)) rank++;
    }
    return rank;
  }

  @override
  PixelImage renderPreview(PixelImage source) {
    // Each preview pixel costs an O(height) rank query; keep this
    // family's preview small.
    final previewWidth = math.min(64, outWidth);
    final previewHeight = math.max(
      1,
      (previewWidth * outHeight / outWidth).round(),
    );
    final rgba = Uint8List(previewWidth * previewHeight * 4);
    for (var py = 0; py < previewHeight; py++) {
      final y = (py * outHeight) ~/ previewHeight;
      for (var px = 0; px < previewWidth; px++) {
        final x = (px * outWidth) ~/ previewWidth;
        final s = sourceIndexAt(x, y) * 4;
        final d = (py * previewWidth + px) * 4;
        rgba[d] = source.rgba[s];
        rgba[d + 1] = source.rgba[s + 1];
        rgba[d + 2] = source.rgba[s + 2];
        rgba[d + 3] = source.rgba[s + 3];
      }
    }
    return PixelImage(rgba: rgba, width: previewWidth, height: previewHeight);
  }

  @override
  int sourceIndexAt(int x, int y) {
    final i = _rowInverse(y)[x];
    final j = _columnInverseAt(i, y);
    return j * source.width + i;
  }
}

class _RowPixelMapping extends _DecryptMapping {
  _RowPixelMapping(super.source, _SharedSetup shared, String key)
    : _xArray = shared.shuffle(source.width, key),
      _inverseX = shared.inverseShuffle(source.width, key);

  final List<int> _xArray;
  final List<int> _inverseX;

  @override
  int sourceIndexAt(int x, int y) {
    final w = source.width;
    final i = (_inverseX[x] - _xArray[y % w]) % w;
    return y * w + i;
  }
}

class _PerPixelMapping extends _DecryptMapping {
  _PerPixelMapping(super.source, _SharedSetup shared, String key)
    : _xArray = shared.shuffle(source.width, key),
      _inverseX = shared.inverseShuffle(source.width, key),
      _yArray = shared.shuffle(source.height, key),
      _inverseY = shared.inverseShuffle(source.height, key);

  final List<int> _xArray;
  final List<int> _inverseX;
  final List<int> _yArray;
  final List<int> _inverseY;

  @override
  int sourceIndexAt(int x, int y) {
    final w = source.width;
    final h = source.height;
    // j first (it depends only on x), then i, which depends on j.
    final j = (_inverseY[y] - _yArray[x % h]) % h;
    final i = (_inverseX[x] - _xArray[j % w]) % w;
    return j * w + i;
  }
}

class _BlockMapping extends _DecryptMapping {
  _BlockMapping(super.source, _SharedSetup shared, String key)
    : _array = shared.shuffle(32, key),
      _inverse = shared.inverseShuffle(32, key) {
    final w = source.width;
    final h = source.height;
    _outWidth = w % 32 > 0 ? w + 32 - w % 32 : w;
    _outHeight = h % 32 > 0 ? h + 32 - h % 32 : h;
  }

  final List<int> _array;
  final List<int> _inverse;
  late final int _outWidth;
  late final int _outHeight;

  @override
  int get outWidth => _outWidth;
  @override
  int get outHeight => _outHeight;

  @override
  int sourceIndexAt(int x, int y) {
    final bw = _outWidth ~/ 32;
    final bh = _outHeight ~/ 32;
    // Invert the reference scatter (see obfuscator.dart _block):
    // given output (x, y) = (m, n), recover the input (i, j).
    final m1 = _inverse[x ~/ bw] * bw + x % bw;
    final n1 = _inverse[y ~/ bh] * bh + y % bh;
    final j = (n1 - _array[(x ~/ bw) % 32] * bh) % _outHeight;
    final i = (m1 - _array[(j ~/ bh) % 32] * bw) % _outWidth;
    return (j % source.height) * source.width + (i % source.width);
  }
}

/// Gilbert curve order, mirroring the algorithm layer's traversal.
/// Duplicated here (rather than exported from the algorithm layer)
/// so the core mapping code stays untouched; the equivalence test
/// pins this copy to the real decryption output.
Int32List _gilbertPositionsFor(PixelImage image) {
  final width = image.width;
  final height = image.height;
  final positions = Int32List(width * height);
  var pos = 0;

  int floorDiv2(int a) => (a - a % 2) ~/ 2;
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

/// Test hook: the inverse mapping of one candidate, prepared for
/// every output position. Lets tests pin the mapping to the real
/// [processPixels] decryption pixel for pixel.
int Function(int x, int y) debugDecryptMapping(
  PixelImage source,
  RecognitionCandidate candidate,
) {
  final mapping = _DecryptMapping.build(
    source,
    candidate,
    _SharedSetup(source),
  );
  mapping.prepare({
    for (var y = 0; y < mapping.outHeight; y++)
      for (var x = 0; x < mapping.outWidth; x++) (x, y),
  });
  return mapping.sourceIndexAt;
}

/// Test hook: output dimensions of a candidate's decryption.
({int width, int height}) debugDecryptSize(
  PixelImage source,
  RecognitionCandidate candidate,
) {
  final mapping = _DecryptMapping.build(
    source,
    candidate,
    _SharedSetup(source),
  );
  return (width: mapping.outWidth, height: mapping.outHeight);
}
