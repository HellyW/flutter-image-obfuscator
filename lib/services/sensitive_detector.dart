import 'package:flutter/services.dart';

import '../obfuscation/redact.dart';

/// On-device sensitive-region detection （智能打码）.
///
/// iOS: Vision framework (face rectangles / text recognition /
/// barcodes) in AppDelegate. Android: ML Kit bundled models
/// (face / Chinese+Latin text / barcode) in MainActivity — models
/// ship inside the APK, nothing is downloaded, and the merged
/// INTERNET permission is stripped in the manifest, so detection
/// stays fully offline like the rest of the app.
///
/// Returns normalised regions (0..1, top-left origin). Text blocks
/// are classified in Dart (plate / ID heuristics) so both platforms
/// behave identically. Throws [PlatformException] with code
/// UNSUPPORTED on platforms without a native detector; the UI then
/// falls back to fully manual region selection.
class SensitiveDetector {
  SensitiveDetector._();

  static const _channel = MethodChannel('com.hellyw.image_obfuscator/platform');

  static Future<List<SensitiveRegion>> detect(Uint8List imageBytes) async {
    final raw = await _channel.invokeListMethod<Object?>(
      'detectSensitiveRegions',
      {'bytes': imageBytes},
    );
    if (raw == null) return const [];
    final regions = <SensitiveRegion>[];
    for (final item in raw) {
      if (item is! Map) continue;
      final map = item.cast<String, Object?>();
      double numOf(String key) => (map[key] as num?)?.toDouble() ?? 0;
      final width = numOf('w');
      final height = numOf('h');
      if (width <= 0 || height <= 0) continue;
      final kindName = map['kind'] as String? ?? 'manual';
      final text = map['text'] as String?;
      var kind = switch (kindName) {
        'face' => RegionKind.face,
        'barcode' => RegionKind.barcode,
        'text' =>
          text == null ? RegionKind.text : classifyTextRegion(text),
        _ => RegionKind.manual,
      };
      regions.add(
        SensitiveRegion(
          kind: kind,
          left: numOf('x').clamp(0.0, 1.0),
          top: numOf('y').clamp(0.0, 1.0),
          width: width.clamp(0.0, 1.0),
          height: height.clamp(0.0, 1.0),
          label: text,
        ),
      );
    }
    // Faces and barcodes first: they are the highest-confidence hits.
    regions.sort((a, b) => a.kind.index.compareTo(b.kind.index));
    return regions;
  }
}
