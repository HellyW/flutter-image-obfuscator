import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image_obfuscator/obfuscation/obfuscation.dart';
import 'package:image_obfuscator/pages/redact_page.dart';
import 'package:material_ui/material_ui.dart';

PixelImage synthetic(int w, int h) {
  final rgba = Uint8List(w * h * 4);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final o = (y * w + x) * 4;
      rgba[o] = (x * 7 + y * 3) % 256;
      rgba[o + 1] = (x * 5 + y * 11) % 256;
      rgba[o + 2] = (x * 13 + y) % 256;
      rgba[o + 3] = 255;
    }
  }
  return PixelImage(rgba: rgba, width: w, height: h);
}

void main() {
  group('smart redaction', () {
    final regions = [
      const SensitiveRegion(
        kind: RegionKind.face,
        left: 0.1,
        top: 0.1,
        width: 0.3,
        height: 0.4,
      ),
      const SensitiveRegion(
        kind: RegionKind.text,
        left: 0.5,
        top: 0.6,
        width: 0.4,
        height: 0.2,
      ),
    ];

    test('reversible round-trip is pixel exact, outside untouched', () {
      final source = synthetic(120, 90);
      final redacted = applyRedaction(
        source,
        regions,
        method: RedactMethod.reversible,
        key: 'k1',
      );
      // Inside changed, outside identical.
      var insideChanged = false;
      for (var y = 0; y < 90; y++) {
        for (var x = 0; x < 120; x++) {
          final o = (y * 120 + x) * 4;
          final inFirst = x >= 12 && x < 48 && y >= 9 && y < 45;
          final inSecond = x >= 60 && x < 108 && y >= 54 && y < 72;
          if (!inFirst && !inSecond) {
            expect(redacted.rgba[o], source.rgba[o]);
          } else if (redacted.rgba[o] != source.rgba[o]) {
            insideChanged = true;
          }
        }
      }
      expect(insideChanged, isTrue);
      final restored = restoreRedaction(redacted, regions, key: 'k1');
      expect(restored.rgba, source.rgba);
    });

    test('overlapping regions round-trip (reverse restore)', () {
      final source = synthetic(80, 80);
      final overlapping = [
        const SensitiveRegion(
          kind: RegionKind.manual,
          left: 0.1,
          top: 0.1,
          width: 0.6,
          height: 0.6,
        ),
        const SensitiveRegion(
          kind: RegionKind.manual,
          left: 0.4,
          top: 0.4,
          width: 0.5,
          height: 0.5,
        ),
      ];
      final redacted = applyRedaction(
        source,
        overlapping,
        method: RedactMethod.reversible,
        key: 'overlap',
      );
      final restored = restoreRedaction(redacted, overlapping, key: 'overlap');
      expect(restored.rgba, source.rgba);
    });

    test('wrong key does not restore', () {
      final source = synthetic(60, 60);
      final redacted = applyRedaction(
        source,
        regions,
        method: RedactMethod.reversible,
        key: 'right',
      );
      final restored = restoreRedaction(redacted, regions, key: 'wrong');
      expect(restored.rgba, isNot(source.rgba));
    });

    test('disabled regions are skipped both ways', () {
      final source = synthetic(60, 60);
      final disabled = [regions.first.copyWith(enabled: false)];
      final redacted = applyRedaction(
        source,
        disabled,
        method: RedactMethod.reversible,
      );
      expect(redacted.rgba, source.rgba);
    });

    test('mosaic flattens blocks and leaves outside untouched', () {
      final source = synthetic(100, 100);
      final redacted = applyRedaction(
        source,
        regions,
        method: RedactMethod.mosaic,
      );
      // Corner outside regions unchanged.
      expect(redacted.rgba[0], source.rgba[0]);
      // Variance inside first region collapses.
      final values = <int>{};
      for (var y = 12; y < 20; y++) {
        for (var x = 12; x < 20; x++) {
          values.add(redacted.rgba[(y * 100 + x) * 4]);
        }
      }
      expect(values.length, lessThan(8));
    });

    test('blur reduces local contrast, outside untouched', () {
      final source = synthetic(100, 100);
      final redacted = applyRedaction(
        source,
        regions,
        method: RedactMethod.blur,
      );
      expect(redacted.rgba[0], source.rgba[0]);
      var diff = 0;
      for (var i = 0; i < source.rgba.length; i++) {
        diff += (redacted.rgba[i] - source.rgba[i]).abs();
      }
      expect(diff, greaterThan(0));
    });

    test('token round-trip, embedded in chat text', () {
      final token = encodeRedactToken(
        regions: regions,
        key: 'secret-key',
        sourceWidth: 120,
        sourceHeight: 90,
      );
      final decoded = decodeRedactToken('看图，口令是 $token 别外传');
      expect(decoded, isNotNull);
      expect(decoded!.key, 'secret-key');
      expect(decoded.sourceWidth, 120);
      expect(decoded.regions.length, 2);
      expect(decoded.regions.first.kind, RegionKind.face);
      expect(decoded.regions.first.left, closeTo(0.1, 0.001));
      expect(decodeRedactToken('没有口令'), isNull);
      expect(decodeRedactToken('IMGRED1:!!!'), isNull);
    });

    test('token regions restore a redacted image end to end', () {
      final source = synthetic(120, 90);
      final redacted = applyRedaction(
        source,
        regions,
        method: RedactMethod.reversible,
        key: 'e2e',
      );
      final token = decodeRedactToken(
        encodeRedactToken(
          regions: regions,
          key: 'e2e',
          sourceWidth: 120,
          sourceHeight: 90,
        ),
      )!;
      final restored = restoreRedaction(
        redacted,
        token.regions,
        key: token.key,
      );
      expect(restored.rgba, source.rgba);
    });

    test('expanded clamps to image bounds', () {
      const edge = SensitiveRegion(
        kind: RegionKind.face,
        left: 0,
        top: 0,
        width: 0.2,
        height: 0.2,
      );
      final grown = edge.expanded(0.5);
      expect(grown.left, 0);
      expect(grown.top, 0);
      expect(grown.width, closeTo(0.3, 1e-9));
    });

    test('text classification: plate / ID / plain', () {
      expect(classifyTextRegion('苏A12345'), RegionKind.plate);
      expect(classifyTextRegion('沪AD12345'), RegionKind.plate);
      expect(classifyTextRegion('110101199001011234'), RegionKind.idCard);
      expect(classifyTextRegion('13800138000'), RegionKind.idCard);
      expect(classifyTextRegion('今天天气不错'), RegionKind.text);
    });
  });

  testWidgets('redact page renders pick stage and modes', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: RedactPage()),
    );
    await tester.pump();
    expect(find.text('智能打码'), findsWidgets);
    expect(find.text('选择要打码的图片'), findsOneWidget);
    expect(find.text('开始打码'), findsOneWidget);
    await tester.tap(find.text('口令还原'));
    await tester.pump();
    expect(find.text('选择打码图'), findsOneWidget);
    expect(find.text('还原局部'), findsOneWidget);
  });
}
