import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:image_obfuscator/obfuscation/obfuscation.dart';
import 'package:image_obfuscator/services/image_codec.dart';
import 'package:image_obfuscator/services/recognizer.dart';

/// Photo-like synthetic scene (smooth gradients + shapes + detail),
/// 512x384 like the feasibility experiments.
PixelImage scene(int width, int height) {
  final rgba = Uint8List(width * height * 4);
  final random = math.Random(42);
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
      var r = (90 + 120 * t).round();
      var g = (150 + 60 * (1 - t)).round();
      var b = (220 - 90 * t).round();
      final dx = x - width * 0.78;
      final dy = y - height * 0.21;
      if (dx * dx + dy * dy < 45 * 45) {
        r = 250;
        g = 220;
        b = 90;
      }
      if (y > height * 0.55 + 30 * math.sin(x / 70)) {
        r = 70;
        g = 110;
        b = 80;
      }
      if (y > height * 0.8) {
        r = 60;
        g = 130;
        b = 60;
      }
      // Photo-like texture so JPEG has something to damage.
      final n = random.nextInt(17) - 8;
      set(x, y, r + n, g + n, b + n);
    }
  }
  for (var y = 230; y < 320; y++) {
    for (var x = 80; x < 200; x++) {
      set(x, y, 210, 180, 150);
    }
  }
  for (var i = 0; i < 8; i++) {
    for (var j = 0; j < 8; j++) {
      final c = (i + j) % 2 == 0 ? 240 : 20;
      for (var y = 250 + j * 12; y < 262 + j * 12; y++) {
        for (var x = 300 + i * 12; x < 312 + i * 12; x++) {
          set(x, y, c, c, c);
        }
      }
    }
  }
  return PixelImage(rgba: rgba, width: width, height: height);
}

PixelImage jpegRoundTrip(PixelImage image, int quality) {
  final encoded = img.encodeJpg(
    img.Image.fromBytes(
      width: image.width,
      height: image.height,
      bytes: Uint8List.fromList(image.rgba).buffer,
      numChannels: 4,
      order: img.ChannelOrder.rgba,
    ),
    quality: quality,
  );
  return decodeToPixels(encoded);
}

void main() {
  group('robust 抗转发', () {
    final original = scene(512, 384);
    final encrypted = robustEncrypt(original, '0.666');

    test('frame + adaptive parameters', () {
      expect(robustBlockSize(512, 384), 16);
      expect(robustBlockSize(4032, 3024), 64);
      expect(robustBorderSize(512, 384), 24);
      expect(encrypted.width, 512 + 48);
      expect(encrypted.height, 384 + 48);
      expect(robustDetectFrame(encrypted), isNotNull);
    });

    test('lossless round trip is pixel-exact, no key needed', () {
      // Wrong manual key on purpose: header extraction must carry it.
      final restored = robustDecrypt(encrypted, 'wrong-key');
      expect(restored.width, 512);
      expect(restored.height, 384);
      expect(restored.rgba, original.rgba);
    });

    test('header extraction survives JPEG75 and scale 50%', () {
      for (final damaged in [
        jpegRoundTrip(encrypted, 75),
        resizeBilinear(encrypted, encrypted.width ~/ 2, encrypted.height ~/ 2),
      ]) {
        final params = robustExtractParams(damaged);
        expect(params, isNotNull);
        expect(params!.width, 512);
        expect(params.height, 384);
        expect(params.blockSize, 16);
        expect(params.seed, robustSeedForKey('0.666'));
      }
    });

    test('JPEG75 forwarding restores recognisably (PSNR)', () {
      final restored = robustDecrypt(jpegRoundTrip(encrypted, 75), 'x');
      final value = psnr(restored, original);
      // ignore: avoid_print
      print('robust JPEG75 PSNR = ${value.toStringAsFixed(2)}');
      expect(value, greaterThan(26));
    });

    test('scale 50% + JPEG75 forwarding restores (PSNR)', () {
      final scaled = resizeBilinear(
        encrypted,
        encrypted.width ~/ 2,
        encrypted.height ~/ 2,
      );
      final restored = robustDecrypt(jpegRoundTrip(scaled, 75), 'x');
      expect(restored.width, 512);
      final value = psnr(restored, original);
      // ignore: avoid_print
      print('robust scale50+JPEG75 PSNR = ${value.toStringAsFixed(2)}');
      expect(value, greaterThan(20));
    });

    test('crop 2% is absorbed by the frame', () {
      final dx = (encrypted.width * 0.02).round();
      final dy = (encrypted.height * 0.02).round();
      final cropped = cropPixels(
        encrypted,
        dx,
        dy,
        encrypted.width - dx * 2,
        encrypted.height - dy * 2,
      );
      final restored = robustDecrypt(cropped, 'x');
      expect(restored.rgba, original.rgba);
    });

    test('crop through the frame errors clearly', () {
      final cropped = cropPixels(
        encrypted,
        40,
        40,
        encrypted.width - 80,
        encrypted.height - 80,
      );
      expect(
        () => robustDecrypt(cropped, '0.666'),
        throwsA(isA<FormatException>()),
      );
    });

    test('non-robust image errors clearly', () {
      expect(
        () => robustDecrypt(original, '0.666'),
        throwsA(isA<FormatException>()),
      );
    });

    test('odd sizes round trip', () {
      final odd = scene(500, 333);
      final restored = robustDecrypt(robustEncrypt(odd, 'k'), 'x');
      expect(restored.width, 500);
      expect(restored.height, 333);
      expect(restored.rgba, odd.rgba);
    });

    test('auto-recognition hits robust first, reliably', () {
      final damaged = jpegRoundTrip(encrypted, 75);
      final outcome = recognizePixels(damaged);
      expect(outcome.best.candidate.algorithm, ObfuscationAlgorithm.robust);
      expect(outcome.reliable, isTrue);
      expect(outcome.best.preview, isNotNull);
    });
  });

  group('LSB stego', () {
    test('embed/extract round trip, cover barely changes', () {
      final cover = scene(512, 384);
      final payload = Uint8List.fromList(
        List<int>.generate(15000, (i) => (i * 37) % 256),
      );
      final stego = lsbEmbed(cover, payload, flags: lsbFlagTomato);
      expect(psnr(stego, cover), greaterThan(50));
      final extracted = lsbExtract(stego);
      expect(extracted.payload, payload);
      expect(extracted.flags, lsbFlagTomato);
    });

    test('capacity overflow errors with numbers', () {
      final cover = scene(64, 64);
      expect(lsbCapacityBytes(64, 64), 64 * 64 * 3 ~/ 8 - lsbHeaderBytes);
      expect(
        () => lsbEmbed(cover, Uint8List(100000)),
        throwsA(isA<ArgumentError>()),
      );
    });

    test('plain image and JPEG-damaged stego error clearly', () {
      final cover = scene(256, 192);
      expect(() => lsbExtract(cover), throwsA(isA<FormatException>()));
      final stego = lsbEmbed(cover, Uint8List.fromList([1, 2, 3, 4, 5]));
      expect(
        () => lsbExtract(jpegRoundTrip(stego, 90)),
        throwsA(isA<FormatException>()),
      );
    });
  });

  group('phantom tank', () {
    test('white shows first image, black shows second (grayscale)', () {
      final white = scene(256, 192);
      final black = scene(256, 192);
      // Make the black-background image clearly different.
      for (var i = 0; i < black.rgba.length; i += 4) {
        black.rgba[i] = 255 - black.rgba[i];
        black.rgba[i + 1] = 255 - black.rgba[i + 1];
        black.rgba[i + 2] = 255 - black.rgba[i + 2];
      }
      final phantom = phantomTank(white, black);
      PixelImage grayOf(PixelImage image, double lo, double hi) {
        final out = Uint8List(image.rgba.length);
        for (var o = 0; o < image.rgba.length; o += 4) {
          final gray =
              (image.rgba[o] * 0.299 +
                  image.rgba[o + 1] * 0.587 +
                  image.rgba[o + 2] * 0.114) /
              255;
          final value = ((lo + (hi - lo) * gray) * 255).round();
          out[o] = value;
          out[o + 1] = value;
          out[o + 2] = value;
          out[o + 3] = 255;
        }
        return PixelImage(rgba: out, width: image.width, height: image.height);
      }

      final onWhite = compositeOver(phantom, 255);
      final onBlack = compositeOver(phantom, 0);
      expect(psnr(onWhite, grayOf(white, 0.5, 1)), greaterThan(35));
      expect(psnr(onBlack, grayOf(black, 0, 0.5)), greaterThan(35));
      // And the two composites really differ from each other.
      expect(psnr(onWhite, onBlack), lessThan(20));
    });
  });
}
