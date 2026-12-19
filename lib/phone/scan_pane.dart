import 'package:material_ui/material_ui.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

class ScanPane extends StatefulWidget {
  final ValueChanged<String> onCode;

  const ScanPane({super.key, required this.onCode});

  @override
  State<ScanPane> createState() => _ScanPaneState();
}

class _ScanPaneState extends State<ScanPane> with SingleTickerProviderStateMixin {
  final MobileScannerController _controller = MobileScannerController(
    detectionSpeed: DetectionSpeed.noDuplicates,
    facing: CameraFacing.back,
    formats: const [BarcodeFormat.qrCode],
  );
  late final AnimationController _sweep;
  bool _handled = false;

  @override
  void initState() {
    super.initState();
    _sweep = AnimationController(vsync: this, duration: const Duration(milliseconds: 2400))..repeat(reverse: true);
  }

  @override
  void dispose() {
    _sweep.dispose();
    _controller.dispose();
    super.dispose();
  }

  void _detect(BarcodeCapture capture) {
    if (_handled) return;
    for (final code in capture.barcodes) {
      final raw = code.rawValue;
      if (raw == null || raw.isEmpty) continue;
      _handled = true;
      widget.onCode(raw);
      return;
    }
  }

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(28),
      child: Stack(
        fit: StackFit.expand,
        children: [
          ColoredBox(
            color: const Color(0xFF101218),
            child: MobileScanner(
              controller: _controller,
              onDetect: _detect,
              placeholderBuilder: (_) => const ColoredBox(color: Color(0xFF101218)),
              errorBuilder: (context, error) {
                final denied = error.errorCode == MobileScannerErrorCode.permissionDenied;
                return ColoredBox(
                  color: const Color(0xFF101218),
                  child: Center(
                    child: Padding(
                      padding: const EdgeInsets.all(28),
                      child: Text(
                        denied ? 'Allow the camera to scan the code on your PC.' : 'The camera is unavailable. Type the PC address below.',
                        textAlign: TextAlign.center,
                        style: const TextStyle(color: Color(0xFFA1A1A6), fontSize: 15, height: 1.4),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
          IgnorePointer(
            child: AnimatedBuilder(
              animation: _sweep,
              builder: (context, _) => CustomPaint(painter: _FramePainter(_sweep.value)),
            ),
          ),
        ],
      ),
    );
  }
}

class _FramePainter extends CustomPainter {
  final double t;
  const _FramePainter(this.t);

  @override
  void paint(Canvas canvas, Size size) {
    final window = Rect.fromLTWH(size.width * 0.12, size.height * 0.16, size.width * 0.76, size.height * 0.62);
    final dim = Paint()..color = const Color(0x8C101218);
    canvas.drawRect(Rect.fromLTRB(0, 0, size.width, window.top), dim);
    canvas.drawRect(Rect.fromLTRB(0, window.bottom, size.width, size.height), dim);
    canvas.drawRect(Rect.fromLTRB(0, window.top, window.left, window.bottom), dim);
    canvas.drawRect(Rect.fromLTRB(window.right, window.top, size.width, window.bottom), dim);

    final stroke = Paint()
      ..color = const Color(0xFFF5F5F7)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3
      ..strokeCap = StrokeCap.round;
    const arm = 28.0;
    const radius = 10.0;
    void corner(Offset origin, int dx, int dy) {
      final path = Path()
        ..moveTo(origin.dx + arm * dx, origin.dy)
        ..lineTo(origin.dx + radius * dx, origin.dy)
        ..quadraticBezierTo(origin.dx, origin.dy, origin.dx, origin.dy + radius * dy)
        ..lineTo(origin.dx, origin.dy + arm * dy);
      canvas.drawPath(path, stroke);
    }

    corner(window.topLeft, 1, 1);
    corner(window.topRight, -1, 1);
    corner(window.bottomLeft, 1, -1);
    corner(window.bottomRight, -1, -1);

    final y = window.top + 18 + (window.height - 36) * t;
    final beam = Paint()
      ..shader = LinearGradient(
        colors: [const Color(0x0030D158), const Color(0xFF30D158), const Color(0x0030D158)],
      ).createShader(Rect.fromLTWH(window.left, y, window.width, 2));
    canvas.drawRect(Rect.fromLTWH(window.left + 12, y, window.width - 24, 2), beam);
  }

  @override
  bool shouldRepaint(_FramePainter oldDelegate) => oldDelegate.t != t;
}
