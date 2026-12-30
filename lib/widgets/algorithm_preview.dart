import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../obfuscation/obfuscation.dart';
import '../services/image_codec.dart';
import '../theme/app_theme.dart';

/// Real effect previews for every algorithm.
///
/// A synthetic sample scene (gradient sky, sun, mountains, house,
/// checker detail) is generated in code, then actually run through
/// each algorithm with its default key — so every card shows the true
/// visual character of that format, not a fake texture. Generated
/// once in a background isolate and cached for the app's lifetime;
/// no binary assets are stored in the repo. A synthetic sample (not
/// the user's photo) keeps previews instant, stable and private.
abstract final class AlgorithmPreviews {
  static Future<Map<ObfuscationAlgorithm, Uint8List>>? _future;

  static Future<Map<ObfuscationAlgorithm, Uint8List>> load() {
    return _future ??= compute(_generateAll, null).then(
      (byName) => {
        for (final entry in byName.entries)
          ObfuscationAlgorithm.values.byName(entry.key): entry.value,
      },
    );
  }
}

Map<String, Uint8List> _generateAll(Object? _) {
  final sample = _sampleScene();
  return {
    for (final algorithm in ObfuscationAlgorithm.values)
      algorithm.name: encodePng(
        processPixels(
          // Robust needs >=192x144 for its frame header; preview it
          // from an upscaled sample so the frame/tiles read clearly.
          algorithm == ObfuscationAlgorithm.robust
              ? resizeBilinear(sample, 256, 192)
              : sample,
          algorithm,
          ProcessMode.encrypt,
          const ObfuscationOptions(),
        ),
      ),
  };
}

/// 128×96 sample (both sides multiples of 32, so the block format
/// preview keeps the same size). Bold shapes + fine checker detail
/// make row / column / block / per-pixel scrambling easy to tell apart.
PixelImage _sampleScene() {
  const width = 128;
  const height = 96;
  final rgba = Uint8List(width * height * 4);

  void setPixel(int x, int y, int r, int g, int b) {
    if (x < 0 || x >= width || y < 0 || y >= height) return;
    final i = (y * width + x) * 4;
    rgba[i] = r;
    rgba[i + 1] = g;
    rgba[i + 2] = b;
    rgba[i + 3] = 255;
  }

  int lerp(int a, int b, double t) => (a + (b - a) * t).round();

  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      final t = (x / width * 0.45 + y / height * 0.55).clamp(0.0, 1.0);
      // Sky: cyan -> violet diagonal gradient.
      var r = lerp(0, 108, t);
      var g = lerp(194, 92, t);
      var b = lerp(216, 231, t);
      // Sun.
      final sunDist = math.sqrt(math.pow(x - 96, 2) + math.pow(y - 24, 2));
      if (sunDist < 13) {
        r = 255;
        g = 179;
        b = 122;
      } else if (sunDist < 17) {
        r = 255;
        g = 214;
        b = 170;
      }
      // Mountains.
      final ridge = 58 - (x < 44 ? x * 0.55 : (88 - x) * 0.45);
      if (y > ridge && y < 76) {
        r = 18;
        g = 92;
        b = 110;
      }
      // Ground.
      if (y >= 76) {
        r = 34;
        g = 160;
        b = 110;
      }
      // House: white walls, red roof, dark door.
      if (x >= 22 && x < 52 && y >= 56 && y < 82) {
        r = 245;
        g = 247;
        b = 250;
      }
      if (y >= 44 && y < 57 && x >= 18 + (57 - y) && x < 56 - (57 - y)) {
        r = 232;
        g = 72;
        b = 72;
      }
      if (x >= 34 && x < 42 && y >= 66 && y < 82) {
        r = 40;
        g = 44;
        b = 64;
      }
      if (x >= 25 && x < 31 && y >= 60 && y < 66) {
        r = 255;
        g = 209;
        b = 102;
      }
      // Fine checker strip along the bottom for pixel-level detail.
      if (y >= 86 && ((x ~/ 4) + (y ~/ 4)).isEven) {
        r = 16;
        g = 21;
        b = 31;
      }
      setPixel(x, y, r, g, b);
    }
  }
  return PixelImage(rgba: rgba, width: width, height: height);
}

/// Preview image for one algorithm card, with a quiet placeholder
/// while the (one-off) generation runs.
class AlgorithmPreviewImage extends StatelessWidget {
  const AlgorithmPreviewImage({super.key, required this.algorithm});

  final ObfuscationAlgorithm algorithm;

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<Map<ObfuscationAlgorithm, Uint8List>>(
      future: AlgorithmPreviews.load(),
      builder: (context, snapshot) {
        final bytes = snapshot.data?[algorithm];
        if (bytes == null) {
          return DecoratedBox(
            decoration: const BoxDecoration(gradient: AppTokens.accentGradient),
            child: const Center(
              child: Icon(Icons.blur_on_rounded, color: Colors.white, size: 22),
            ),
          );
        }
        return Image.memory(
          bytes,
          fit: BoxFit.cover,
          gaplessPlayback: true,
          filterQuality: FilterQuality.medium,
        );
      },
    );
  }
}
