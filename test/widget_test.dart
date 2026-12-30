import 'package:flutter_test/flutter_test.dart';
import 'package:image_obfuscator/main.dart';

void main() {
  testWidgets('home page shows mode switch and algorithm selector', (
    tester,
  ) async {
    await tester.pumpWidget(const ImageObfuscatorApp());
    await tester.pump();

    expect(find.text('混淆图'), findsWidgets);
    expect(find.text('混淆生图'), findsOneWidget);
    expect(find.text('解密还原'), findsOneWidget);
    expect(find.text('小番茄'), findsOneWidget);
    expect(find.text('从相册选择'), findsOneWidget);
    expect(find.text('从文件选择'), findsOneWidget);
  });
}
