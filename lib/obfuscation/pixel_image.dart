import 'dart:typed_data';

/// A raw RGBA8888 pixel buffer, row-major, top row first.
///
/// The obfuscation layer works only on this representation so it stays
/// independent from any image codec or UI framework and can be unit tested
/// (and reused) in isolation.
class PixelImage {
  PixelImage({required this.rgba, required this.width, required this.height}) {
    if (width <= 0 || height <= 0) {
      throw ArgumentError('width/height must be positive: ${width}x$height');
    }
    if (rgba.length != width * height * 4) {
      throw ArgumentError(
        'rgba length ${rgba.length} does not match ${width}x$height RGBA '
        '(${width * height * 4} bytes expected)',
      );
    }
  }

  /// RGBA bytes, 4 per pixel: R, G, B, A.
  final Uint8List rgba;
  final int width;
  final int height;

  int get pixelCount => width * height;

  PixelImage copy() =>
      PixelImage(rgba: Uint8List.fromList(rgba), width: width, height: height);
}
