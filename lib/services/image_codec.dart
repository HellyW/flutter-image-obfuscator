import 'dart:typed_data';

import 'package:image/image.dart' as img;

import '../obfuscation/obfuscation.dart';

/// Decodes encoded image bytes (PNG/JPEG/WebP/BMP/GIF first frame/...)
/// into an RGBA [PixelImage], applying EXIF orientation so the pixels
/// match what the user sees in a photo viewer.
///
/// Throws [FormatException] if the bytes are not a decodable image.
PixelImage decodeToPixels(Uint8List bytes) {
  final decoded = img.decodeImage(bytes);
  if (decoded == null) {
    throw const FormatException('无法解码这张图片，文件可能已损坏或格式不受支持');
  }
  final oriented = img.bakeOrientation(decoded);
  final rgba = oriented.convert(format: img.Format.uint8, numChannels: 4);
  final raw = rgba.getBytes(order: img.ChannelOrder.rgba);
  return PixelImage(
    rgba: Uint8List.fromList(raw),
    width: rgba.width,
    height: rgba.height,
  );
}

/// Encodes [image] as a lossless PNG. Lossless output is required: any
/// lossy re-encoding (JPEG, platform recompression) destroys the pixel
/// permutation and makes restoration impossible.
Uint8List encodePng(PixelImage image) {
  final png = img.Image.fromBytes(
    width: image.width,
    height: image.height,
    bytes: Uint8List.fromList(image.rgba).buffer,
    numChannels: 4,
    order: img.ChannelOrder.rgba,
  );
  return img.encodePng(png);
}
