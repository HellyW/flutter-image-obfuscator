import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:image_obfuscator/obfuscation/obfuscation.dart';
import 'package:image_obfuscator/services/image_codec.dart';

void main() {
  test('PNG encode -> decode is pixel-lossless', () {
    final rgba = Uint8List(5 * 4 * 4);
    for (var i = 0; i < 20; i++) {
      rgba[i * 4] = (i * 37) % 256;
      rgba[i * 4 + 1] = (i * 91) % 256;
      rgba[i * 4 + 2] = (i * 53) % 256;
      rgba[i * 4 + 3] = 128 + i;
    }
    final source = PixelImage(rgba: rgba, width: 5, height: 4);
    final decoded = decodeToPixels(encodePng(source));
    expect(decoded.width, 5);
    expect(decoded.height, 4);
    expect(decoded.rgba, rgba);
  });

  test('JPEG input decodes to opaque RGBA', () {
    final image = img.Image(width: 6, height: 3, numChannels: 3);
    for (final pixel in image) {
      pixel
        ..r = 200
        ..g = 100
        ..b = 50;
    }
    final decoded = decodeToPixels(img.encodeJpg(image));
    expect(decoded.width, 6);
    expect(decoded.height, 3);
    expect(decoded.rgba.length, 6 * 3 * 4);
    for (var i = 0; i < 18; i++) {
      expect(decoded.rgba[i * 4 + 3], 255);
    }
  });

  test('garbage bytes throw FormatException', () {
    expect(
      () => decodeToPixels(Uint8List.fromList([1, 2, 3, 4, 5])),
      throwsFormatException,
    );
  });

  test('full pipeline: obfuscate PNG bytes and restore', () {
    final rgba = Uint8List(24 * 18 * 4);
    for (var i = 0; i < 24 * 18; i++) {
      rgba[i * 4] = i % 256;
      rgba[i * 4 + 1] = (i ~/ 24) % 256;
      rgba[i * 4 + 2] = (i * 3) % 256;
      rgba[i * 4 + 3] = 255;
    }
    final source = PixelImage(rgba: rgba, width: 24, height: 18);
    for (final algorithm in ObfuscationAlgorithm.values) {
      // Robust needs >=192x144 and has dedicated pipeline tests.
      if (algorithm == ObfuscationAlgorithm.robust) continue;
      final enc = processPixels(
        decodeToPixels(encodePng(source)),
        algorithm,
        ProcessMode.encrypt,
        const ObfuscationOptions(),
      );
      final dec = processPixels(
        decodeToPixels(encodePng(enc)),
        algorithm,
        ProcessMode.decrypt,
        const ObfuscationOptions(),
      );
      // Block pads 24x18 -> 32x32; original is the top-left region.
      for (var j = 0; j < 18; j++) {
        expect(
          dec.rgba.sublist(j * dec.width * 4, (j * dec.width + 24) * 4),
          rgba.sublist(j * 24 * 4, (j + 1) * 24 * 4),
          reason: algorithm.name,
        );
      }
    }
  });
}
