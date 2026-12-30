import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_obfuscator/main.dart';
import 'package:image_obfuscator/widgets/algorithm_preview.dart';
import 'package:image_obfuscator/widgets/pixel_morph.dart';

Future<ui.Image> _testImage(Color color) async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  canvas.drawRect(
    const Rect.fromLTWH(0, 0, 120, 90),
    ui.Paint()..color = color,
  );
  return recorder.endRecording().toImage(120, 90);
}

void main() {
  testWidgets('spare home: mode capsule, stage hint, compact controls', (
    tester,
  ) async {
    await tester.pumpWidget(const ImageObfuscatorApp());
    await tester.pump(const Duration(milliseconds: 600));

    expect(find.text('混淆生图'), findsOneWidget);
    expect(find.text('解密还原'), findsOneWidget);
    expect(find.text('点此选图，开始混淆'), findsOneWidget);
    expect(find.text('小番茄'), findsOneWidget);
    expect(find.text('无密钥 · 可叠加'), findsOneWidget);
    expect(find.byType(AlgorithmPreviewImage), findsWidgets);
    expect(find.text('先点图片选择'), findsOneWidget);
    // The old source button row and explanatory copy are gone.
    expect(find.text('相册'), findsNothing);
    expect(find.text('生成混淆图'), findsNothing);
    expect(find.textContaining('二次压缩'), findsNothing);
  });

  testWidgets('tapping the stage opens the source sheet', (tester) async {
    await tester.pumpWidget(const ImageObfuscatorApp());
    await tester.pump(const Duration(milliseconds: 600));

    await tester.tap(find.text('点此选图，开始混淆'));
    await tester.pump(const Duration(milliseconds: 600));

    expect(find.text('选择图片'), findsOneWidget);
    expect(find.text('相册'), findsOneWidget);
    expect(find.text('文件'), findsOneWidget);
    expect(find.text('最新截屏'), findsOneWidget);
    expect(find.text('剪贴板'), findsOneWidget);
  });

  testWidgets('algorithm preview cards select and link the key editor', (
    tester,
  ) async {
    await tester.pumpWidget(const ImageObfuscatorApp());
    await tester.pump(const Duration(milliseconds: 600));

    expect(find.byType(AlgorithmPreviewImage), findsWidgets);
    // Scroll the card strip until 逐像素 is visible, then select it.
    await tester.scrollUntilVisible(
      find.text('逐像素'),
      120,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('逐像素'));
    await tester.pump(const Duration(milliseconds: 600));

    expect(find.text('密钥'), findsOneWidget);
    expect(find.textContaining('MD5 派生置换决定'), findsOneWidget);
  });

  testWidgets('mode switch flips the stage hint', (tester) async {
    await tester.pumpWidget(const ImageObfuscatorApp());
    await tester.pump(const Duration(milliseconds: 600));

    await tester.tap(find.text('解密还原'));
    await tester.pump(const Duration(milliseconds: 600));

    expect(find.text('点此选混淆图，开始还原'), findsOneWidget);
  });

  testWidgets('pixel morph scatters, settles on result, and reports done', (
    tester,
  ) async {
    final source = await _testImage(const Color(0xFF00C2D8));
    final result = await _testImage(const Color(0xFF6C5CE7));
    var settled = false;
    Widget app(ui.Image? resultImage) => Directionality(
      textDirection: TextDirection.ltr,
      child: SizedBox(
        width: 360,
        height: 270,
        child: PixelMorphView(
          sourceImage: source,
          resultImage: resultImage,
          encrypt: true,
          onSettled: () => settled = true,
        ),
      ),
    );

    await tester.pumpWidget(app(null));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byType(PixelMorphView), findsOneWidget);
    expect(settled, isFalse);

    await tester.pumpWidget(app(result));
    // Scatter remainder + settle flight, pumped frame by frame.
    for (var i = 0; i < 30 && !settled; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(settled, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('pixel morph tap skips straight to settled', (tester) async {
    final source = await _testImage(const Color(0xFF00C2D8));
    final result = await _testImage(const Color(0xFFFFB37A));
    var settled = false;
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: SizedBox(
          width: 360,
          height: 270,
          child: PixelMorphView(
            sourceImage: source,
            resultImage: result,
            encrypt: false,
            onSettled: () => settled = true,
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(find.byType(PixelMorphView));
    await tester.pump();
    expect(settled, isTrue);
  });

  // Layout must not overflow at phone and tablet widths, in either
  // brightness. takeException surfaces RenderFlex overflow errors.
  for (final size in const [Size(360, 640), Size(393, 852), Size(820, 1180)]) {
    for (final brightness in Brightness.values) {
      testWidgets('no overflow at $size $brightness', (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        tester.platformDispatcher.platformBrightnessTestValue = brightness;
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);

        await tester.pumpWidget(const ImageObfuscatorApp());
        await tester.pump(const Duration(milliseconds: 600));
        expect(tester.takeException(), isNull);

        await tester.drag(find.byType(ListView).first, const Offset(0, -600));
        await tester.pump(const Duration(milliseconds: 600));
        expect(tester.takeException(), isNull);
      });
    }
  }
}
