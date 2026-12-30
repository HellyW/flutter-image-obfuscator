import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image_obfuscator/obfuscation/obfuscation.dart';
import 'package:image_obfuscator/services/recognizer.dart';

/// A synthetic but photo-like scene: sky gradient, sun, mountains,
/// a house, a checker patch, a noise-texture patch and text-like
/// bars. Smooth regions dominate, like a real photo / screenshot.
PixelImage syntheticScene(int width, int height) {
  final rgba = Uint8List(width * height * 4);
  final random = math.Random(7);
  void set(int x, int y, int r, int g, int b) {
    if (x < 0 || x >= width || y < 0 || y >= height) return;
    final o = (y * width + x) * 4;
    rgba[o] = r.clamp(0, 255);
    rgba[o + 1] = g.clamp(0, 255);
    rgba[o + 2] = b.clamp(0, 255);
    rgba[o + 3] = 255;
  }

  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      final t = y / height;
      // Sky-to-ground gradient.
      var r = (90 + 120 * t).round();
      var g = (150 + 40 * t).round();
      var b = (220 - 110 * t).round();
      // Sun.
      final dx = x - width * 0.78;
      final dy = y - height * 0.22;
      if (dx * dx + dy * dy < (width * 0.09) * (width * 0.09)) {
        r = 252;
        g = 214;
        b = 90;
      }
      // Mountains (two triangles).
      final ridge = height * (0.62 - 0.28 * (1 - (x / width - 0.3).abs() * 2));
      if (y > ridge && y < height * 0.72) {
        r = 70;
        g = 110;
        b = 90;
      }
      // House body + roof.
      if (x > width * 0.14 &&
          x < width * 0.4 &&
          y > height * 0.58 &&
          y < height * 0.86) {
        r = 232;
        g = 220;
        b = 200;
      }
      if (x > width * 0.11 &&
          x < width * 0.43 &&
          y > height * 0.5 &&
          y < height * 0.58) {
        r = 178;
        g = 74;
        b = 60;
      }
      // Checker patch (fine detail).
      if (x > width * 0.55 &&
          x < width * 0.75 &&
          y > height * 0.55 &&
          y < height * 0.8) {
        final cell = ((x ~/ 6) + (y ~/ 6)) % 2 == 0;
        r = cell ? 30 : 235;
        g = cell ? 30 : 235;
        b = cell ? 40 : 230;
      }
      // Noise-texture patch (grass-like).
      if (x > width * 0.8 && y > height * 0.55) {
        final n = random.nextInt(50);
        r = 60 + n;
        g = 140 + n;
        b = 70 + n ~/ 2;
      }
      // Text-like bars.
      if (x > width * 0.06 && x < width * 0.5 && y < height * 0.3) {
        final line = (y ~/ 14) % 2 == 0;
        final inBar = line && (x % 90) < 62 && (y % 14) > 3 && (y % 14) < 10;
        if (inBar) {
          r = 25;
          g = 28;
          b = 36;
        } else {
          r = 246;
          g = 247;
          b = 249;
        }
      }
      set(x, y, r, g, b);
    }
  }
  return PixelImage(rgba: rgba, width: width, height: height);
}

void main() {
  group('naturalness score', () {
    test('natural image scores far below scrambled', () {
      final scene = syntheticScene(320, 240);
      final scrambled = processPixels(
        scene,
        ObfuscationAlgorithm.perPixel,
        ProcessMode.encrypt,
        const ObfuscationOptions(stringKey: '0.666'),
      );
      final natural = naturalnessScore(scene);
      final noise = naturalnessScore(scrambled);
      // ignore: avoid_print
      print('natural=$natural noise=$noise');
      expect(natural, lessThan(22));
      expect(noise, greaterThan(natural * 3));
    });
  });

  group('inverse mapping equivalence', () {
    test('mapping matches processPixels decrypt for every algorithm', () {
      final scene = syntheticScene(96, 72);
      final candidates = <RecognitionCandidate>[
        const RecognitionCandidate(
          algorithm: ObfuscationAlgorithm.tomato,
          options: ObfuscationOptions(tomatoTimes: 2),
        ),
        const RecognitionCandidate(
          algorithm: ObfuscationAlgorithm.picEncryptRowColumn,
          options: ObfuscationOptions(logisticKey: 0.114514),
        ),
        const RecognitionCandidate(
          algorithm: ObfuscationAlgorithm.picEncryptRow,
          options: ObfuscationOptions(logisticKey: 0.5),
        ),
        const RecognitionCandidate(
          algorithm: ObfuscationAlgorithm.rowPixel,
          options: ObfuscationOptions(stringKey: 'abc'),
        ),
        const RecognitionCandidate(
          algorithm: ObfuscationAlgorithm.perPixel,
          options: ObfuscationOptions(stringKey: 'abc'),
        ),
        const RecognitionCandidate(
          algorithm: ObfuscationAlgorithm.block,
          options: ObfuscationOptions(stringKey: 'abc'),
        ),
      ];
      for (final candidate in candidates) {
        final encrypted = processPixels(
          scene,
          candidate.algorithm,
          ProcessMode.encrypt,
          candidate.options,
        );
        final decrypted = processPixels(
          encrypted,
          candidate.algorithm,
          ProcessMode.decrypt,
          candidate.options,
        );
        final size = debugDecryptSize(encrypted, candidate);
        expect(size.width, decrypted.width, reason: candidate.label);
        expect(size.height, decrypted.height, reason: candidate.label);
        final mapping = debugDecryptMapping(encrypted, candidate);
        for (var y = 0; y < decrypted.height; y++) {
          for (var x = 0; x < decrypted.width; x++) {
            final s = mapping(x, y) * 4;
            final d = (y * decrypted.width + x) * 4;
            expect(
              encrypted.rgba.sublist(s, s + 4),
              decrypted.rgba.sublist(d, d + 4),
              reason: '${candidate.label} at ($x,$y)',
            );
          }
        }
      }
    });
  });

  group('auto recognition accuracy', () {
    final scene = syntheticScene(320, 240);

    test('every default candidate is recognised as itself', () {
      for (final candidate in recognitionCandidates()) {
        final encrypted = processPixels(
          scene,
          candidate.algorithm,
          ProcessMode.encrypt,
          candidate.options,
        );
        final outcome = recognizePixels(encrypted);
        // ignore: avoid_print
        print(
          '${candidate.label}: best=${outcome.best.candidate.label} '
          'score=${outcome.best.score.toStringAsFixed(2)} '
          'second=${outcome.ranked[1].candidate.label} '
          '${outcome.ranked[1].score.toStringAsFixed(2)} '
          'conf=${outcome.best.confidence} reliable=${outcome.reliable}',
        );
        expect(
          outcome.best.candidate.dedupeKey,
          candidate.dedupeKey,
          reason: candidate.label,
        );
        expect(outcome.reliable, isTrue, reason: candidate.label);
        expect(outcome.best.preview, isNotNull);
      }
    });

    test('user parameters from history/presets are recognised', () {
      const custom = RecognitionCandidate(
        algorithm: ObfuscationAlgorithm.perPixel,
        options: ObfuscationOptions(stringKey: 'wilson-123'),
      );
      final encrypted = processPixels(
        scene,
        custom.algorithm,
        ProcessMode.encrypt,
        custom.options,
      );
      final withExtra = recognizePixels(encrypted, extra: [custom]);
      expect(withExtra.best.candidate.dedupeKey, custom.dedupeKey);
      expect(withExtra.reliable, isTrue);
      // Without the user parameter in the set it must not claim a
      // reliable match.
      final without = recognizePixels(encrypted);
      expect(without.reliable, isFalse);
    });

    test('plain (unobfuscated) image is not reliably matched', () {
      // Every trial decryption scrambles it further, except none is
      // the identity, so no candidate should look natural... except
      // row-preserving ones keep vertical smoothness; the max() of
      // directions must still reject them.
      final outcome = recognizePixels(scene);
      // ignore: avoid_print
      print(
        'plain: best=${outcome.best.candidate.label} '
        '${outcome.best.score.toStringAsFixed(2)} reliable=${outcome.reliable}',
      );
      expect(outcome.reliable, isFalse);
    });
  });
}
