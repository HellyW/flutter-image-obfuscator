import 'package:flutter/services.dart';

/// A picture handed to the app from outside (share sheet, clipboard,
/// latest screenshot).
class ExternalImage {
  const ExternalImage({required this.name, required this.bytes});

  final String name;
  final Uint8List bytes;
}

/// How the app was opened from outside.
class ExternalEntry {
  const ExternalEntry({this.mode, this.entry, this.images = const []});

  /// 'encrypt' or 'decrypt', if specified.
  final String? mode;

  /// 'latestScreenshot' or 'clipboard', if the entry should load an image
  /// from that source on arrival.
  final String? entry;

  /// Images shared into the app (Android ACTION_SEND / SEND_MULTIPLE).
  final List<ExternalImage> images;

  bool get isEmpty => mode == null && entry == null && images.isEmpty;
}

/// Bridge to the native side (Android MainActivity / iOS AppDelegate) for
/// things Flutter plugins do not cover: latest screenshot, clipboard
/// image, incoming share intents, app shortcuts and the
/// imageobfuscator:// URL scheme.
class PlatformBridge {
  PlatformBridge._();

  static const _channel = MethodChannel('com.hellyw.image_obfuscator/platform');

  /// Latest screenshot from the photo library / MediaStore, or null when
  /// none is available. Throws [PlatformException] with code
  /// PERMISSION_DENIED when photo access was refused.
  static Future<ExternalImage?> latestScreenshot() async {
    final result = await _channel.invokeMapMethod<String, Object?>(
      'getLatestScreenshot',
    );
    return _toImage(result);
  }

  /// Image currently on the clipboard, or null when the clipboard holds
  /// no image.
  static Future<ExternalImage?> clipboardImage() async {
    final result = await _channel.invokeMapMethod<String, Object?>(
      'getClipboardImage',
    );
    return _toImage(result);
  }

  /// Entry that cold-started the app, if any. Consumed once natively.
  static Future<ExternalEntry?> initialEntry() async {
    final result = await _channel.invokeMapMethod<String, Object?>(
      'getInitialEntry',
    );
    return _toEntry(result);
  }

  /// Entries arriving while the app is already running (share intent,
  /// shortcut, URL scheme).
  static void onEntry(void Function(ExternalEntry entry) handler) {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'onEntry') {
        final entry = _toEntry(
          (call.arguments as Map?)?.cast<String, Object?>(),
        );
        if (entry != null) handler(entry);
      }
    });
  }

  static ExternalImage? _toImage(Map<String, Object?>? map) {
    if (map == null) return null;
    final bytes = map['bytes'];
    if (bytes is! Uint8List || bytes.isEmpty) return null;
    return ExternalImage(
      name: (map['name'] as String?) ?? 'image.png',
      bytes: bytes,
    );
  }

  static ExternalEntry? _toEntry(Map<String, Object?>? map) {
    if (map == null) return null;
    final images = <ExternalImage>[];
    final rawImages = map['images'];
    if (rawImages is List) {
      for (final raw in rawImages) {
        if (raw is Map) {
          final image = _toImage(raw.cast<String, Object?>());
          if (image != null) images.add(image);
        }
      }
    }
    final entry = ExternalEntry(
      mode: map['mode'] as String?,
      entry: map['entry'] as String?,
      images: images,
    );
    return entry.isEmpty ? null : entry;
  }
}
