import 'package:material_ui/material_ui.dart';

import 'pages/home_page.dart';
import 'theme/app_theme.dart';

void main() {
  runApp(const ImageObfuscatorApp());
}

class ImageObfuscatorApp extends StatelessWidget {
  const ImageObfuscatorApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: '混淆图',
      debugShowCheckedModeBanner: false,
      theme: buildAppTheme(Brightness.light),
      darkTheme: buildAppTheme(Brightness.dark),
      themeMode: ThemeMode.system,
      home: const HomePage(),
    );
  }
}
