import 'dart:math';

import 'package:material_ui/material_ui.dart';

import 'pad_state.dart';

class AssembledPad extends StatelessWidget {
  final PadFrame frame;
  final bool interactive;
  final void Function(int bit, bool down)? onBit;
  final void Function(double x, double y)? onLeftStick;
  final void Function(double x, double y)? onRightStick;
  final void Function(int bit)? onStickClick;

  const AssembledPad({
    super.key,
    required this.frame,
    this.interactive = false,
    this.onBit,
    this.onLeftStick,
    this.onRightStick,
    this.onStickClick,
  });

  static const shell = Size(818, 537);

  bool _on(int bit) => (frame.buttons & bit) != 0;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, box) {
        final maxW = box.maxWidth;
        final maxH = box.maxHeight.isFinite ? box.maxHeight : maxW * shell.height / shell.width;
        var w = maxW;
        var h = w * shell.height / shell.width;
        if (h > maxH) {
          h = maxH;
          w = h * shell.width / shell.height;
        }
        Widget pad = SizedBox(
          width: w,
          height: h,
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              const Positioned.fill(
                child: Image(image: AssetImage('assets/controller/parts/shell.png'), fit: BoxFit.fill, filterQuality: FilterQuality.high),
              ),
              if (interactive) ...[
                _shoulder(w, h, left: 0.00, top: 0.01, nw: 0.21, nh: 0.19, file: 'lt.png', bit: PadButtons.lt, align: Alignment.bottomRight, pressed: frame.lt > 0.04),
                _shoulder(w, h, left: 0.00, top: 0.17, nw: 0.18, nh: 0.14, file: 'lb.png', bit: PadButtons.lb, align: Alignment.topRight, pressed: _on(PadButtons.lb)),
                _shoulder(w, h, left: 0.79, top: 0.01, nw: 0.21, nh: 0.19, file: 'rt.png', bit: PadButtons.rt, align: Alignment.bottomLeft, pressed: frame.rt > 0.04),
                _shoulder(w, h, left: 0.82, top: 0.17, nw: 0.18, nh: 0.14, file: 'rb.png', bit: PadButtons.rb, align: Alignment.topLeft, pressed: _on(PadButtons.rb)),
              ],
              if (!interactive) ...[
                _art(w, h, 'ring.png', 0.260, 0.307, 0.145, 0.145),
                _art(w, h, 'ring.png', 0.643, 0.538, 0.145, 0.145),
              ],
              _stick(w, h, 0.260, 0.307, 0.132, frame.lx, -frame.ly, PadButtons.ls, onLeftStick, true),
              _stick(w, h, 0.643, 0.538, 0.132, frame.rx, frame.ry, PadButtons.rs, onRightStick, false),
              _art(w, h, 'dpad.png', 0.392, 0.534, 0.175, 0.26),
              _dpad(w, h),
              _art(w, h, 'view_btn.png', 0.405, 0.322, 0.052, 0.048, pressed: _on(PadButtons.back), glow: _on(PadButtons.back) ? 1 : 0, bit: interactive ? PadButtons.back : null),
              _art(w, h, 'menu_btn.png', 0.575, 0.322, 0.052, 0.048, pressed: _on(PadButtons.start), glow: _on(PadButtons.start) ? 1 : 0, bit: interactive ? PadButtons.start : null),
              _art(w, h, 'share.png', 0.490, 0.395, 0.046, 0.042),
              _art(w, h, 'btn_y.png', 0.762, 0.205, 0.095, 0.095, pressed: _on(PadButtons.y), glow: _on(PadButtons.y) ? 1 : 0, glowColor: const Color(0xFFE1B000), bit: interactive ? PadButtons.y : null),
              _art(w, h, 'btn_x.png', 0.697, 0.302, 0.095, 0.095, pressed: _on(PadButtons.x), glow: _on(PadButtons.x) ? 1 : 0, glowColor: const Color(0xFF0A84FF), bit: interactive ? PadButtons.x : null),
              _art(w, h, 'btn_b.png', 0.825, 0.301, 0.095, 0.095, pressed: _on(PadButtons.b), glow: _on(PadButtons.b) ? 1 : 0, glowColor: const Color(0xFFFF453A), bit: interactive ? PadButtons.b : null),
              _art(w, h, 'btn_a.png', 0.762, 0.394, 0.095, 0.095, pressed: _on(PadButtons.a), glow: _on(PadButtons.a) ? 1 : 0, glowColor: const Color(0xFF30D158), bit: interactive ? PadButtons.a : null),
            ],
          ),
        );
        if (!interactive) pad = IgnorePointer(child: pad);
        return Center(child: pad);
      },
    );
  }

  Widget _shoulder(
    double w,
    double h, {
    required double left,
    required double top,
    required double nw,
    required double nh,
    required String file,
    required int bit,
    required Alignment align,
    required bool pressed,
  }) {
    return Positioned(
      left: w * left,
      top: h * top,
      width: w * nw,
      height: h * nh,
      child: Listener(
        onPointerDown: (_) => onBit?.call(bit, true),
        onPointerUp: (_) => onBit?.call(bit, false),
        onPointerCancel: (_) => onBit?.call(bit, false),
        child: Align(
          alignment: align,
          child: FractionallySizedBox(
            widthFactor: 0.88,
            heightFactor: 0.78,
            child: Transform.scale(
              scale: pressed ? 0.92 : 1,
              child: Image.asset('assets/controller/parts/$file', fit: BoxFit.contain, filterQuality: FilterQuality.high),
            ),
          ),
        ),
      ),
    );
  }

  Widget _stick(double w, double h, double x, double y, double sizeN, double sx, double sy, int clickBit, void Function(double, double)? onChanged, bool invertY) {
    final size = w * sizeN;
    if (interactive && onChanged != null) {
      return Positioned(
        left: w * x - size / 2,
        top: h * y - size / 2,
        width: size,
        height: size,
        child: _LiveStick(
          size: size,
          invertY: invertY,
          onChanged: onChanged,
          onClick: () => onStickClick?.call(clickBit),
        ),
      );
    }
    return _art(
      w,
      h,
      'stick_cap.png',
      x,
      y,
      sizeN,
      sizeN * w / h,
      shiftX: sx * w * 0.028,
      shiftY: sy * h * 0.045,
      pressed: _on(clickBit),
    );
  }

  Widget _dpad(double w, double h) {
    const cx = 0.392;
    const cy = 0.534;
    Widget arm(double x, double y, int bit) {
      final on = _on(bit);
      final child = DecoratedBox(
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: on ? Colors.white.withValues(alpha: 0.28) : Colors.transparent,
        ),
      );
      return Positioned(
        left: w * x - w * 0.04,
        top: h * y - h * 0.055,
        width: w * 0.08,
        height: h * 0.11,
        child: interactive
            ? Listener(
                onPointerDown: (_) => onBit?.call(bit, true),
                onPointerUp: (_) => onBit?.call(bit, false),
                onPointerCancel: (_) => onBit?.call(bit, false),
                child: child,
              )
            : child,
      );
    }

    return Stack(
      children: [
        arm(cx, cy - 0.055, PadButtons.up),
        arm(cx, cy + 0.055, PadButtons.down),
        arm(cx - 0.055, cy, PadButtons.left),
        arm(cx + 0.055, cy, PadButtons.right),
      ],
    );
  }

  Widget _art(
    double w,
    double h,
    String file,
    double x,
    double y,
    double nw,
    double nh, {
    double shiftX = 0,
    double shiftY = 0,
    bool pressed = false,
    double glow = 0,
    Color glowColor = Colors.white,
    int? bit,
  }) {
    final pw = w * nw;
    final ph = h * nh;
    Widget img = Transform.scale(
      scale: pressed ? 0.90 : 1,
      child: DecoratedBox(
        decoration: glow > 0.04
            ? BoxDecoration(
                shape: BoxShape.circle,
                boxShadow: [BoxShadow(color: glowColor.withValues(alpha: 0.5 * glow.clamp(0, 1)), blurRadius: 14, spreadRadius: 1)],
              )
            : const BoxDecoration(),
        child: Image.asset('assets/controller/parts/$file', fit: BoxFit.contain, filterQuality: FilterQuality.high),
      ),
    );
    if (bit != null && interactive) {
      img = Listener(
        onPointerDown: (_) => onBit?.call(bit, true),
        onPointerUp: (_) => onBit?.call(bit, false),
        onPointerCancel: (_) => onBit?.call(bit, false),
        child: img,
      );
    }
    return Positioned(
      left: w * x - pw / 2 + shiftX,
      top: h * y - ph / 2 + shiftY,
      width: pw,
      height: ph,
      child: img,
    );
  }
}

class _LiveStick extends StatefulWidget {
  final double size;
  final bool invertY;
  final void Function(double x, double y) onChanged;
  final VoidCallback? onClick;
  const _LiveStick({required this.size, required this.invertY, required this.onChanged, this.onClick});

  @override
  State<_LiveStick> createState() => _LiveStickState();
}

class _LiveStickState extends State<_LiveStick> {
  Offset _knob = Offset.zero;
  Offset? _origin;
  DateTime _lastTap = DateTime.fromMillisecondsSinceEpoch(0);

  void _drag(Offset global) {
    final origin = _origin;
    if (origin == null) return;
    final radius = widget.size * 0.36;
    var dx = global.dx - origin.dx;
    var dy = global.dy - origin.dy;
    final dist = sqrt(dx * dx + dy * dy);
    if (dist > radius && dist > 0) {
      dx *= radius / dist;
      dy *= radius / dist;
    }
    setState(() => _knob = Offset(dx, dy));
    widget.onChanged(dx / radius, widget.invertY ? -dy / radius : dy / radius);
  }

  void _end() {
    _origin = null;
    setState(() => _knob = Offset.zero);
    widget.onChanged(0, 0);
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      onPointerDown: (e) {
        final now = DateTime.now();
        if (widget.onClick != null && now.difference(_lastTap).inMilliseconds < 280) widget.onClick!();
        _lastTap = now;
        _origin = e.position;
        _knob = Offset.zero;
        widget.onChanged(0, 0);
      },
      onPointerMove: (e) => _drag(e.position),
      onPointerUp: (_) => _end(),
      onPointerCancel: (_) => _end(),
      child: Stack(
        alignment: Alignment.center,
        children: [
          Image.asset('assets/controller/parts/ring.png', width: widget.size, height: widget.size, fit: BoxFit.contain, filterQuality: FilterQuality.high),
          Transform.translate(
            offset: _knob,
            child: Image.asset('assets/controller/parts/stick_cap.png', width: widget.size * 0.78, height: widget.size * 0.78, fit: BoxFit.contain, filterQuality: FilterQuality.high),
          ),
        ],
      ),
    );
  }
}
