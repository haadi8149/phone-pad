import 'package:material_ui/material_ui.dart';

class PadTheme {
  static const bg = Color(0xFFF5F5F7);
  static const surface = Color(0xFFFFFFFF);
  static const text = Color(0xFF1D1D1F);
  static const secondary = Color(0xFF86868B);
  static const accent = Color(0xFF3478F6);
  static const line = Color(0xFFE5E5EA);
  static const fill = Color(0xFFF5F5F7);
  static const danger = Color(0xFFFF3B30);
  static const ok = Color(0xFF34C759);

  static const fonts = <String>['Segoe UI Variable', 'Segoe UI', 'SF Pro Display', 'SF Pro Text'];
}

class PadColors extends ThemeExtension<PadColors> {
  final Color bg;
  final Color surface;
  final Color text;
  final Color secondary;
  final Color line;
  final Color fill;
  final Color danger;
  final Color ok;

  const PadColors({
    required this.bg,
    required this.surface,
    required this.text,
    required this.secondary,
    required this.line,
    required this.fill,
    required this.danger,
    required this.ok,
  });

  static const light = PadColors(
    bg: PadTheme.bg,
    surface: PadTheme.surface,
    text: PadTheme.text,
    secondary: PadTheme.secondary,
    line: PadTheme.line,
    fill: PadTheme.fill,
    danger: PadTheme.danger,
    ok: PadTheme.ok,
  );

  static const dark = PadColors(
    bg: Color(0xFF000000),
    surface: Color(0xFF1C1C1E),
    text: Color(0xFFF5F5F7),
    secondary: Color(0xFF98989D),
    line: Color(0xFF3A3A3C),
    fill: Color(0xFF2C2C2E),
    danger: Color(0xFFFF453A),
    ok: Color(0xFF30D158),
  );

  static PadColors of(BuildContext context) => Theme.of(context).extension<PadColors>() ?? light;

  @override
  PadColors copyWith({Color? bg, Color? surface, Color? text, Color? secondary, Color? line, Color? fill, Color? danger, Color? ok}) {
    return PadColors(
      bg: bg ?? this.bg,
      surface: surface ?? this.surface,
      text: text ?? this.text,
      secondary: secondary ?? this.secondary,
      line: line ?? this.line,
      fill: fill ?? this.fill,
      danger: danger ?? this.danger,
      ok: ok ?? this.ok,
    );
  }

  @override
  PadColors lerp(ThemeExtension<PadColors>? other, double t) {
    if (other is! PadColors) return this;
    return PadColors(
      bg: Color.lerp(bg, other.bg, t)!,
      surface: Color.lerp(surface, other.surface, t)!,
      text: Color.lerp(text, other.text, t)!,
      secondary: Color.lerp(secondary, other.secondary, t)!,
      line: Color.lerp(line, other.line, t)!,
      fill: Color.lerp(fill, other.fill, t)!,
      danger: Color.lerp(danger, other.danger, t)!,
      ok: Color.lerp(ok, other.ok, t)!,
    );
  }
}

class PadBackdrop extends StatelessWidget {
  final Widget child;
  const PadBackdrop({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: dark
              ? const [Color(0xFF000000), Color(0xFF0A0A0C), Color(0xFF161618)]
              : const [Color(0xFFE8E8ED), Color(0xFFF5F5F7), Color(0xFFFFFFFF)],
          stops: const [0.0, 0.42, 1.0],
        ),
      ),
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: RadialGradient(
            center: const Alignment(0, 1.05),
            radius: 1.15,
            colors: dark
                ? [const Color(0xFFFFFFFF).withValues(alpha: 0.22), const Color(0xFFFFFFFF).withValues(alpha: 0.06), const Color(0x00FFFFFF)]
                : [const Color(0xFFFFFFFF), const Color(0xCCFFFFFF), const Color(0x00FFFFFF)],
            stops: const [0.0, 0.38, 1.0],
          ),
        ),
        child: child,
      ),
    );
  }
}

class PadMotion {
  static const hover = Duration(milliseconds: 140);
  static const press = Duration(milliseconds: 110);
  static const drop = Duration(milliseconds: 180);
  static const dialog = Duration(milliseconds: 200);
  static const page = Duration(milliseconds: 260);
  static const pair = Duration(milliseconds: 400);
  static const curve = Curves.easeOutCubic;

  static Duration of(BuildContext context, Duration duration) {
    final reduced = MediaQuery.maybeOf(context)?.disableAnimations ?? false;
    return reduced ? Duration.zero : duration;
  }
}

class PadEnter extends StatelessWidget {
  final Widget child;
  final Duration duration;
  final Duration delay;
  final double fromY;
  final double fromScale;
  const PadEnter({
    super.key,
    required this.child,
    this.duration = PadMotion.page,
    this.delay = Duration.zero,
    this.fromY = 14,
    this.fromScale = 1,
  });

  @override
  Widget build(BuildContext context) {
    final motion = PadMotion.of(context, duration);
    if (motion == Duration.zero) return child;
    final total = motion + delay;
    final start = total.inMilliseconds == 0 ? 0.0 : delay.inMilliseconds / total.inMilliseconds;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: total,
      curve: Interval(start.clamp(0, 0.9), 1, curve: PadMotion.curve),
      builder: (context, t, child) {
        if (t >= 0.999) return child!;
        return IgnorePointer(
          child: Opacity(
            opacity: t,
            child: Transform.translate(
              offset: Offset(0, fromY * (1 - t)),
              child: Transform.scale(scale: fromScale + (1 - fromScale) * t, child: child),
            ),
          ),
        );
      },
      child: child,
    );
  }
}

class PadPress extends StatefulWidget {
  final Widget child;
  final bool enabled;
  const PadPress({super.key, required this.child, this.enabled = true});

  @override
  State<PadPress> createState() => _PadPressState();
}

class _PadPressState extends State<PadPress> {
  bool _down = false;

  @override
  Widget build(BuildContext context) {
    return Listener(
      onPointerDown: widget.enabled ? (_) => setState(() => _down = true) : null,
      onPointerUp: (_) => setState(() => _down = false),
      onPointerCancel: (_) => setState(() => _down = false),
      child: AnimatedScale(
        scale: _down && widget.enabled ? 0.98 : 1,
        duration: PadMotion.of(context, PadMotion.press),
        curve: PadMotion.curve,
        child: widget.child,
      ),
    );
  }
}

class PadCard extends StatelessWidget {
  final Widget child;
  final EdgeInsets padding;
  final bool glass;
  const PadCard({super.key, required this.child, this.padding = const EdgeInsets.all(20), this.glass = false});

  @override
  Widget build(BuildContext context) {
    final p = PadColors.of(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    return AnimatedContainer(
      duration: PadMotion.of(context, PadMotion.page),
      curve: PadMotion.curve,
      decoration: BoxDecoration(
        color: glass ? p.surface.withValues(alpha: dark ? 0.42 : 0.72) : p.surface,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: p.line.withValues(alpha: glass ? 0.55 : 1)),
        boxShadow: [
          BoxShadow(color: Colors.black.withValues(alpha: dark ? 0.28 : 0.04), blurRadius: glass ? 28 : 18, offset: const Offset(0, 10)),
        ],
      ),
      child: Padding(padding: padding, child: child),
    );
  }
}

class PadSection extends StatelessWidget {
  final String title;
  const PadSection(this.title, {super.key});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8, top: 4),
      child: Text(title.toUpperCase(), style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, letterSpacing: 0.6, color: PadColors.of(context).secondary)),
    );
  }
}

class PadSwitchRow extends StatelessWidget {
  final String title;
  final String subtitle;
  final bool value;
  final ValueChanged<bool>? onChanged;
  const PadSwitchRow({super.key, required this.title, required this.subtitle, required this.value, this.onChanged});

  @override
  Widget build(BuildContext context) {
    final p = PadColors.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: p.text)),
                const SizedBox(height: 2),
                Text(subtitle, style: TextStyle(fontSize: 13, height: 1.35, color: p.secondary)),
              ],
            ),
          ),
          const SizedBox(width: 12),
          Switch.adaptive(value: value, onChanged: onChanged),
        ],
      ),
    );
  }
}

class PadSliderRow extends StatelessWidget {
  final String label;
  final double value;
  final double min;
  final double max;
  final ValueChanged<double> onChanged;
  final VoidCallback onDone;
  const PadSliderRow({super.key, required this.label, required this.value, required this.min, required this.max, required this.onChanged, required this.onDone});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          SizedBox(width: 96, child: Text(label, style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: PadColors.of(context).text))),
          Expanded(
            child: Slider(value: value, min: min, max: max, activeColor: PadTheme.accent, onChanged: onChanged, onChangeEnd: (_) => onDone()),
          ),
          SizedBox(width: 40, child: Text(value.toStringAsFixed(2), style: TextStyle(fontSize: 12, color: PadColors.of(context).secondary))),
        ],
      ),
    );
  }
}

class PadMenu<T> extends StatelessWidget {
  final T? value;
  final String hint;
  final List<DropdownMenuItem<T>> items;
  final ValueChanged<T?> onChanged;
  const PadMenu({super.key, required this.value, required this.hint, required this.items, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    final p = PadColors.of(context);
    return AnimatedContainer(
      duration: PadMotion.of(context, PadMotion.hover),
      curve: PadMotion.curve,
      decoration: BoxDecoration(color: p.fill, borderRadius: BorderRadius.circular(10), border: Border.all(color: p.line)),
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<T>(
          isExpanded: true,
          borderRadius: BorderRadius.circular(12),
          dropdownColor: p.surface,
          elevation: 8,
          menuMaxHeight: 320,
          style: TextStyle(color: p.text, fontSize: 14, fontFamily: 'Segoe UI Variable'),
          iconEnabledColor: p.secondary,
          value: value,
          hint: Text(hint, overflow: TextOverflow.ellipsis, style: TextStyle(color: p.secondary)),
          items: [
            for (final item in items)
              DropdownMenuItem(
                value: item.value,
                child: Padding(padding: const EdgeInsets.symmetric(vertical: 4), child: item.child),
              ),
          ],
          onChanged: onChanged,
        ),
      ),
    );
  }
}

class PadPrimary extends StatelessWidget {
  final String label;
  final VoidCallback? onPressed;
  const PadPrimary({super.key, required this.label, this.onPressed});

  @override
  Widget build(BuildContext context) {
    final enabled = onPressed != null;
    return PadPress(
      enabled: enabled,
      child: AnimatedOpacity(
        duration: PadMotion.of(context, PadMotion.hover),
        opacity: enabled ? 1 : 0.55,
        child: FilledButton(
          onPressed: onPressed,
          style: FilledButton.styleFrom(
            backgroundColor: PadColors.of(context).text,
            foregroundColor: PadColors.of(context).surface,
            disabledBackgroundColor: const Color(0xFFD2D2D7),
            padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 14),
            animationDuration: PadMotion.hover,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(980)),
          ).copyWith(
            overlayColor: WidgetStateProperty.resolveWith((s) {
              if (s.contains(WidgetState.pressed)) return Colors.white.withValues(alpha: 0.18);
              if (s.contains(WidgetState.hovered)) return Colors.white.withValues(alpha: 0.08);
              return null;
            }),
          ),
          child: AnimatedSwitcher(
            duration: PadMotion.of(context, PadMotion.press),
            child: Text(label, key: ValueKey(label)),
          ),
        ),
      ),
    );
  }
}

class PadGhost extends StatelessWidget {
  final String label;
  final IconData? icon;
  final VoidCallback? onPressed;
  const PadGhost({super.key, required this.label, this.icon, this.onPressed});

  @override
  Widget build(BuildContext context) {
    final p = PadColors.of(context);
    final style = OutlinedButton.styleFrom(
      foregroundColor: p.text,
      side: BorderSide(color: p.line),
      backgroundColor: p.surface,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      animationDuration: PadMotion.hover,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
    ).copyWith(
      overlayColor: WidgetStateProperty.resolveWith((s) {
        if (s.contains(WidgetState.pressed)) return p.fill;
        if (s.contains(WidgetState.hovered)) return p.fill.withValues(alpha: 0.7);
        return null;
      }),
    );
    final labelChild = AnimatedSwitcher(
      duration: PadMotion.of(context, PadMotion.press),
      child: Text(label, key: ValueKey(label)),
    );
    return PadPress(
      enabled: onPressed != null,
      child: icon == null
          ? OutlinedButton(onPressed: onPressed, style: style, child: labelChild)
          : OutlinedButton.icon(onPressed: onPressed, style: style, icon: Icon(icon, size: 16), label: labelChild),
    );
  }
}
