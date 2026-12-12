import 'package:flutter/material.dart';
import 'package:qr/qr.dart';

/// رمز QR يُرسم محلياً بالكامل — لا صورة من الإنترنت ولا خدمة خارجية.
class QrView extends StatelessWidget {
  const QrView({super.key, required this.data, this.size = 200});

  final String data;
  final double size;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFFE0E0E0)),
      ),
      child: CustomPaint(painter: _QrPainter(data)),
    );
  }
}

class _QrPainter extends CustomPainter {
  _QrPainter(this.data);

  final String data;

  @override
  void paint(Canvas canvas, Size size) {
    final image = QrImage(
      QrCode.fromData(
        data: data,
        errorCorrectLevel: QrErrorCorrectLevel.M,
      ),
    );
    final modules = image.moduleCount;
    if (modules <= 0) return;
    final cell = size.width / modules;

    canvas.drawRect(Offset.zero & size, Paint()..color = Colors.white);
    final dark = Paint()..color = Colors.black;
    for (var y = 0; y < modules; y++) {
      for (var x = 0; x < modules; x++) {
        if (image.isDark(y, x)) {
          // +0.5 يمنع خطوطاً بيضاء رقيقة بين المربعات عند التقريب.
          canvas.drawRect(
            Rect.fromLTWH(x * cell, y * cell, cell + 0.5, cell + 0.5),
            dark,
          );
        }
      }
    }
  }

  @override
  bool shouldRepaint(covariant _QrPainter oldDelegate) =>
      oldDelegate.data != data;
}
