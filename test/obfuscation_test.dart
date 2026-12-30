import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image_obfuscator/obfuscation/obfuscation.dart';

/// Builds an image whose pixel i is (i, 255 - i, i * 7 % 256, 255), so any
/// misplaced pixel is visible in every channel. Pixel identity is tracked
/// through the red channel for sizes up to 256 pixels.
PixelImage makeImage(int width, int height) {
  final rgba = Uint8List(width * height * 4);
  for (var i = 0; i < width * height; i++) {
    rgba[i * 4] = i % 256;
    rgba[i * 4 + 1] = 255 - (i % 256);
    rgba[i * 4 + 2] = (i * 7) % 256;
    rgba[i * 4 + 3] = 255;
  }
  return PixelImage(rgba: rgba, width: width, height: height);
}

/// Red-channel values, used as pixel identities in the golden vectors.
List<int> ids(PixelImage image) => [
  for (var i = 0; i < image.pixelCount; i++) image.rgba[i * 4],
];

void main() {
  group('golden vectors (reference-format formulas)', () {
    // Expected values were derived by independently re-implementing the
    // published reference formulas (ObfuscationUtils, MIT) in Python and
    // cross-checking the mappings by hand for the 4x3 case; they pin the
    // exact permutation direction, MD5 derivation, Logistic chaining and
    // Gilbert traversal so a refactor cannot silently change the format.
    final src = makeImage(4, 3); // pixel ids 0..11 row-major

    test('md5Shuffle', () {
      expect(md5Shuffle(8, '0.666'), [2, 6, 5, 7, 3, 4, 1, 0]);
      expect(md5Shuffle(32, '0.666'), [
        19, 6, 5, 7, 3, 9, 11, 29, 12, 4, 22, 17, 16, 27, 13, 10, //
        25, 23, 28, 18, 24, 30, 8, 1, 2, 20, 21, 15, 14, 31, 0, 26,
      ]);
      expect(md5Shuffle(1, 'anything'), [0]);
      expect(md5Shuffle(0, 'anything'), isEmpty);
    });

    test('logisticPositions', () {
      expect(logisticPositions(0.666, 8).positions, [7, 4, 2, 5, 0, 1, 3, 6]);
      expect(logisticPositions(0.666, 1).positions, [0]);
      expect(logisticPositions(0.666, 1).lastValue, 0.666);
    });

    test('tomato 4x3', () {
      final enc = processPixels(
        src,
        ObfuscationAlgorithm.tomato,
        ProcessMode.encrypt,
        const ObfuscationOptions(),
      );
      expect(ids(enc), [9, 10, 4, 8, 7, 11, 5, 1, 6, 2, 3, 0]);
      final enc2 = processPixels(
        src,
        ObfuscationAlgorithm.tomato,
        ProcessMode.encrypt,
        const ObfuscationOptions(tomatoTimes: 2),
      );
      expect(ids(enc2), [2, 3, 7, 6, 1, 0, 11, 10, 5, 4, 8, 9]);
    });

    test('picEncryptRow 4x3 key 0.666', () {
      final enc = processPixels(
        src,
        ObfuscationAlgorithm.picEncryptRow,
        ProcessMode.encrypt,
        const ObfuscationOptions(),
      );
      expect(ids(enc), [2, 0, 1, 3, 6, 4, 5, 7, 10, 8, 9, 11]);
    });

    test('picEncryptRowColumn 4x3 key 0.666', () {
      final enc = processPixels(
        src,
        ObfuscationAlgorithm.picEncryptRowColumn,
        ProcessMode.encrypt,
        const ObfuscationOptions(),
      );
      expect(ids(enc), [9, 10, 1, 7, 2, 0, 4, 8, 5, 6, 11, 3]);
    });

    test('rowPixel 4x3 key "0.666"', () {
      final enc = processPixels(
        src,
        ObfuscationAlgorithm.rowPixel,
        ProcessMode.encrypt,
        const ObfuscationOptions(),
      );
      expect(ids(enc), [3, 0, 2, 1, 5, 7, 4, 6, 8, 10, 9, 11]);
    });

    test('perPixel 4x3 key "0.666"', () {
      final enc = processPixels(
        src,
        ObfuscationAlgorithm.perPixel,
        ProcessMode.encrypt,
        const ObfuscationOptions(),
      );
      expect(ids(enc), [3, 0, 10, 5, 1, 11, 8, 6, 4, 2, 9, 7]);
    });

    test('shared golden_vectors.json (also pins the Swift port)', () {
      final json = jsonDecode(
        File('test/golden_vectors.json').readAsStringSync(),
      ) as Map<String, dynamic>;
      final expected = (json['expectedRedChannelIds'] as Map)
          .cast<String, dynamic>();
      const algorithms = {
        'tomato': ObfuscationAlgorithm.tomato,
        'picEncryptRow': ObfuscationAlgorithm.picEncryptRow,
        'picEncryptRowColumn': ObfuscationAlgorithm.picEncryptRowColumn,
        'rowPixel': ObfuscationAlgorithm.rowPixel,
        'perPixel': ObfuscationAlgorithm.perPixel,
      };
      for (final entry in algorithms.entries) {
        final enc = processPixels(
          src,
          entry.value,
          ProcessMode.encrypt,
          const ObfuscationOptions(),
        );
        expect(ids(enc), expected[entry.key], reason: entry.key);
      }
    });

    test('block 3x2 pads to 32x32 with wrap-around sampling', () {
      final enc = processPixels(
        makeImage(3, 2),
        ObfuscationAlgorithm.block,
        ProcessMode.encrypt,
        const ObfuscationOptions(),
      );
      expect(enc.width, 32);
      expect(enc.height, 32);
      expect(ids(enc).sublist(0, 64), [
        0, 3, 3, 2, 4, 5, 2, 0, 0, 5, 4, 0, 2, 1, 3, 2, //
        4, 3, 3, 5, 2, 3, 4, 1, 5, 1, 0, 4, 1, 1, 2, 4, //
        2, 5, 3, 4, 1, 2, 4, 3, 1, 4, 1, 5, 1, 3, 3, 0, //
        5, 4, 5, 2, 0, 3, 5, 4, 0, 2, 1, 0, 2, 1, 0, 3,
      ]);
      var checksum = 0;
      final all = ids(enc);
      for (var i = 0; i < all.length; i++) {
        checksum = (checksum + (i + 1) * all[i]) % 1000000007;
      }
      expect(checksum, 1295312);
    });
  });

  group('encrypt -> decrypt round trip', () {
    const sizes = [
      (1, 1),
      (1, 7),
      (7, 1),
      (2, 2),
      (3, 5),
      (5, 3),
      (16, 16),
      (17, 11),
      (31, 65),
      (33, 17),
      (64, 48),
      (100, 37),
      (256, 192),
    ];
    const optionSets = [
      ObfuscationOptions(),
      ObfuscationOptions(
        tomatoTimes: 3,
        logisticKey: 0.114514,
        stringKey: 'hello 世界',
      ),
      ObfuscationOptions(tomatoTimes: 10, logisticKey: 0.999, stringKey: ''),
    ];

    for (final algorithm in ObfuscationAlgorithm.values) {
      test(algorithm.displayName, () {
        for (final (w, h) in sizes) {
          // Robust needs a minimum size for its frame header and
          // changes dimensions; dedicated tests cover it.
          if (algorithm == ObfuscationAlgorithm.robust &&
              (w < 192 || h < 144)) {
            continue;
          }
          for (final options in optionSets) {
            final src = makeImage(w, h);
            final enc = processPixels(
              src,
              algorithm,
              ProcessMode.encrypt,
              options,
            );
            final dec = processPixels(
              enc,
              algorithm,
              ProcessMode.decrypt,
              options,
            );
            if (algorithm == ObfuscationAlgorithm.block) {
              // Output is padded to a multiple of 32; the original image
              // is restored in the top-left w x h region.
              expect(enc.width % 32, 0);
              expect(enc.height % 32, 0);
              expect(dec.width, enc.width);
              expect(dec.height, enc.height);
              for (var j = 0; j < h; j++) {
                final row = dec.rgba.sublist(
                  j * dec.width * 4,
                  (j * dec.width + w) * 4,
                );
                expect(
                  row,
                  src.rgba.sublist(j * w * 4, (j + 1) * w * 4),
                  reason: '${algorithm.name} ${w}x$h row $j',
                );
              }
            } else if (algorithm == ObfuscationAlgorithm.robust) {
              expect(enc.width, greaterThan(w));
              expect(dec.width, w);
              expect(dec.height, h);
              expect(dec.rgba, src.rgba, reason: '${algorithm.name} ${w}x$h');
            } else {
              expect(enc.width, w);
              expect(enc.height, h);
              expect(
                dec.rgba,
                src.rgba,
                reason: '${algorithm.name} ${w}x$h options=$options',
              );
            }
          }
        }
      });
    }

    test('block with size already a multiple of 32 keeps size exactly', () {
      final src = makeImage(64, 32);
      final enc = processPixels(
        src,
        ObfuscationAlgorithm.block,
        ProcessMode.encrypt,
        const ObfuscationOptions(stringKey: 'k'),
      );
      expect(enc.width, 64);
      expect(enc.height, 32);
      final dec = processPixels(
        enc,
        ObfuscationAlgorithm.block,
        ProcessMode.decrypt,
        const ObfuscationOptions(stringKey: 'k'),
      );
      expect(dec.rgba, src.rgba);
    });

    test('encryption actually changes pixels (not identity)', () {
      final src = makeImage(16, 16);
      for (final algorithm in ObfuscationAlgorithm.values) {
        if (algorithm == ObfuscationAlgorithm.robust) continue; // min size

        final enc = processPixels(
          src,
          algorithm,
          ProcessMode.encrypt,
          const ObfuscationOptions(),
        );
        if (enc.width == src.width && enc.height == src.height) {
          expect(enc.rgba, isNot(src.rgba), reason: algorithm.name);
        }
      }
    });

    test('tomato times n equals n single passes', () {
      final src = makeImage(13, 9);
      var repeated = src;
      for (var i = 0; i < 5; i++) {
        repeated = processPixels(
          repeated,
          ObfuscationAlgorithm.tomato,
          ProcessMode.encrypt,
          const ObfuscationOptions(),
        );
      }
      final once = processPixels(
        src,
        ObfuscationAlgorithm.tomato,
        ProcessMode.encrypt,
        const ObfuscationOptions(tomatoTimes: 5),
      );
      expect(once.rgba, repeated.rgba);
    });

    test('wrong key does not crash and does not restore', () {
      final src = makeImage(20, 14);
      for (final algorithm in ObfuscationAlgorithm.values) {
        // Tomato has no key; robust restores without the key by
        // design (parameters travel in the frame).
        if (algorithm == ObfuscationAlgorithm.tomato ||
            algorithm == ObfuscationAlgorithm.robust) {
          continue;
        }
        final enc = processPixels(
          src,
          algorithm,
          ProcessMode.encrypt,
          const ObfuscationOptions(logisticKey: 0.666, stringKey: 'right'),
        );
        final dec = processPixels(
          enc,
          algorithm,
          ProcessMode.decrypt,
          const ObfuscationOptions(logisticKey: 0.667, stringKey: 'wrong'),
        );
        // Compare the overlapping region for block padding.
        final w = src.width;
        final h = src.height;
        var same = true;
        for (var j = 0; j < h && same; j++) {
          for (var i = 0; i < w * 4; i++) {
            if (dec.rgba[j * dec.width * 4 + i] != src.rgba[j * w * 4 + i]) {
              same = false;
              break;
            }
          }
        }
        expect(same, isFalse, reason: algorithm.name);
      }
    });

    test('alpha channel is permuted together with color', () {
      final rgba = Uint8List(4 * 3 * 4);
      for (var i = 0; i < 12; i++) {
        rgba[i * 4 + 3] = i * 20; // distinct alpha per pixel
      }
      final src = PixelImage(rgba: rgba, width: 4, height: 3);
      for (final algorithm in ObfuscationAlgorithm.values) {
        // Robust flattens alpha on white (JPEG forwarding has none).
        if (algorithm == ObfuscationAlgorithm.robust) continue;
        final enc = processPixels(
          src,
          algorithm,
          ProcessMode.encrypt,
          const ObfuscationOptions(),
        );
        final dec = processPixels(
          enc,
          algorithm,
          ProcessMode.decrypt,
          const ObfuscationOptions(),
        );
        if (algorithm != ObfuscationAlgorithm.block) {
          expect(dec.rgba, src.rgba, reason: algorithm.name);
        }
      }
    });
  });

  group('validation', () {
    final src = makeImage(4, 4);

    test('logistic key must be in (0, 1)', () {
      for (final bad in [0.0, 1.0, -0.5, 1.5, double.nan, double.infinity]) {
        expect(
          () => processPixels(
            src,
            ObfuscationAlgorithm.picEncryptRow,
            ProcessMode.encrypt,
            ObfuscationOptions(logisticKey: bad),
          ),
          throwsArgumentError,
          reason: '$bad',
        );
      }
    });

    test('tomato times must be >= 1', () {
      expect(
        () => processPixels(
          src,
          ObfuscationAlgorithm.tomato,
          ProcessMode.encrypt,
          const ObfuscationOptions(tomatoTimes: 0),
        ),
        throwsArgumentError,
      );
    });

    test('PixelImage rejects mismatched buffer', () {
      expect(
        () => PixelImage(rgba: Uint8List(10), width: 4, height: 4),
        throwsArgumentError,
      );
      expect(
        () => PixelImage(rgba: Uint8List(0), width: 0, height: 4),
        throwsArgumentError,
      );
    });
  });
}
