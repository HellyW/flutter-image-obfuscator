import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_obfuscator/main.dart';

void main() {
  testWidgets('home page shows mode switch and algorithm selector', (
    tester,
  ) async {
    await tester.pumpWidget(const ImageObfuscatorApp());
    await tester.pump(const Duration(milliseconds: 600));

    expect(find.text('混淆生图'), findsOneWidget);
    expect(find.text('解密还原'), findsOneWidget);
    expect(find.text('生成混淆图'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('小番茄'), 200);
    expect(find.text('小番茄'), findsOneWidget);
    expect(find.text('相册'), findsOneWidget);
    expect(find.text('文件'), findsOneWidget);
    expect(find.text('最新截屏'), findsOneWidget);
    expect(find.text('剪贴板'), findsOneWidget);
    expect(find.text('先选择图片'), findsOneWidget);
  });

  testWidgets('mode switch flips the headline', (tester) async {
    await tester.pumpWidget(const ImageObfuscatorApp());
    await tester.pump(const Duration(milliseconds: 600));

    await tester.tap(find.text('解密还原'));
    await tester.pump(const Duration(milliseconds: 600));

    expect(find.text('还原混淆图'), findsOneWidget);
  });

  // Layout must not overflow at phone and tablet widths, in either
  // brightness. takeException surfaces RenderFlex overflow errors.
  for (final size in const [
    Size(360, 640),
    Size(393, 852),
    Size(820, 1180),
  ]) {
    for (final brightness in Brightness.values) {
      testWidgets('no overflow at $size $brightness', (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        tester.platformDispatcher.platformBrightnessTestValue = brightness;
        addTearDown(tester.view.reset);
        addTearDown(
          tester.platformDispatcher.clearPlatformBrightnessTestValue,
        );

        await tester.pumpWidget(const ImageObfuscatorApp());
        await tester.pump(const Duration(milliseconds: 600));
        expect(tester.takeException(), isNull);

        // Scroll to the bottom so the key editor and note lay out too.
        await tester.drag(
          find.byType(ListView).first,
          const Offset(0, -900),
        );
        await tester.pump(const Duration(milliseconds: 600));
        expect(tester.takeException(), isNull);
      });
    }
  }
}
