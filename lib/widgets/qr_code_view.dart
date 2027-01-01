import 'package:material_ui/material_ui.dart';
import 'package:qr/qr.dart';

/// Renders [data] as a QR code (pure-Dart encoder, generated locally;
/// no network). White quiet zone included so scanners lock on even
/// over the glass sheet in dark mode.
class QrCodeView extends StatelessWidget {
  const QrCodeView({super.key, required this.data, this.size = 216});

  final String data;
  final double size;

  @override
  Widget build(BuildContext context) {
    final QrImage image;
    try {
      image = QrImage(
        QrCode(
          payload: QrPayload.fromString(data),
          errorCorrectLevel: QrErrorCorrectLevel.medium,
        ),
      );
    } on InputTooLongException {
      return SizedBox(
        width: size,
        height: size,
        child: const Center(child: Text('链接太长，无法生成二维码')),
      );
    }
    return Container(
      width: size,
      height: size,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
      ),
      child: CustomPaint(painter: _QrPainter(image)),
    );
  }
}

class _QrPainter extends CustomPainter {
  _QrPainter(this.image);

  final QrImage image;

  @override
  void paint(Canvas canvas, Size size) {
    final count = image.moduleCount;
    final cell = size.width / count;
    final paint = Paint()..color = Colors.black;
    for (var row = 0; row < count; row++) {
      for (var col = 0; col < count; col++) {
        if (image.isDark(row, col)) {
          // Slight overlap avoids hairline gaps between modules.
          canvas.drawRect(
            Rect.fromLTWH(col * cell, row * cell, cell + 0.5, cell + 0.5),
            paint,
          );
        }
      }
    }
  }

  @override
  bool shouldRepaint(_QrPainter oldDelegate) => oldDelegate.image != image;
}
