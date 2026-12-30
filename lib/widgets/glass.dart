import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:real_liquid_glass/real_liquid_glass.dart';

import '../theme/app_theme.dart';

/// Liquid-glass surface for the control layer (floating bars, capsules,
/// icon button groups, sheets).
///
/// On iOS 26+ this is Apple's real UIGlassEffect material (via
/// real_liquid_glass, so it follows the iOS 27 transparency slider and
/// Reduce Transparency); on Android / web / older iOS it is the same
/// layout with a frosted BackdropFilter fallback. Content surfaces
/// (image stage, result cards) deliberately do not use glass.
///
/// The glass itself is always decorative (non-interactive): taps are
/// handled by a Flutter [GestureDetector] around it. Feeding [onTap]
/// into the container instead makes the native platform view opaque to
/// hit testing and routes the tap through a native
/// UITapGestureRecognizer plus a method-channel round trip — and
/// Flutter holds touches back from platform views while its own
/// gesture arena resolves, so the button feels laggy (the top-right
/// button in v0.0.4). Decorative glass keeps the real material and
/// refraction; only Apple's interactive shimmer is given up, replaced
/// by [Pressable] scale + haptics on tap-down.
class GlassSurface extends StatelessWidget {
  const GlassSurface({
    super.key,
    required this.child,
    this.radius = AppTokens.radiusCard,
    this.capsule = false,
    this.tint,
    this.onTap,
    this.padding,
    this.semanticLabel,
  });

  final Widget child;
  final double radius;
  final bool capsule;
  final Color? tint;
  final VoidCallback? onTap;
  final EdgeInsetsGeometry? padding;

  /// Accessibility label when this surface acts as a button.
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final surface = LiquidGlassContainer(
      shape: capsule
          ? const LiquidGlassShape.capsule()
          : LiquidGlassShape.roundedRectangle(radius),
      tint: tint,
      // Never interactive: see class doc. Taps belong to Flutter.
      interactive: false,
      padding: padding,
      child: child,
    );
    if (onTap == null) return surface;
    return Semantics(
      button: true,
      label: semanticLabel,
      onTap: onTap,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        // Immediate feedback on touch-down, before the tap resolves.
        onTapDown: (_) => HapticFeedback.selectionClick(),
        onTap: onTap,
        child: surface,
      ),
    );
  }
}

/// Ambient backdrop: a soft vertical gradient with coloured glows, so the
/// glass control layer has something rich to refract while content scrolls
/// beneath it. Purely decorative and static (no per-frame cost).
class AmbientBackground extends StatelessWidget {
  const AmbientBackground({super.key});

  @override
  Widget build(BuildContext context) {
    final dark = AppColors.isDark(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: dark
              ? const [Color(0xFF0D1420), Color(0xFF0B0E14), Color(0xFF0A0C11)]
              : const [Color(0xFFEAF2F8), Color(0xFFF2F4F8), Color(0xFFF6F3EE)],
        ),
      ),
      child: Stack(
        fit: StackFit.expand,
        children: [
          _Glow(
            alignment: const Alignment(-1.15, -0.95),
            size: 420,
            color: AppTokens.accentBright.withValues(alpha: dark ? 0.20 : 0.26),
          ),
          _Glow(
            alignment: const Alignment(1.2, -0.55),
            size: 380,
            color: AppTokens.accentViolet.withValues(alpha: dark ? 0.18 : 0.20),
          ),
          _Glow(
            alignment: const Alignment(0.9, 1.05),
            size: 360,
            color: const Color(0xFFFFB37A)
                .withValues(alpha: dark ? 0.10 : 0.16),
          ),
        ],
      ),
    );
  }
}

class _Glow extends StatelessWidget {
  const _Glow({
    required this.alignment,
    required this.size,
    required this.color,
  });

  final Alignment alignment;
  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: alignment,
      child: IgnorePointer(
        child: Container(
          width: size,
          height: size,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            gradient: RadialGradient(
              colors: [color, color.withValues(alpha: 0)],
            ),
          ),
        ),
      ),
    );
  }
}

/// Press feedback: a subtle scale-down while touched. Uses a [Listener]
/// so it never competes with the child's own tap handling; it fires on
/// pointer-down, so feedback is instant even before the tap resolves.
class Pressable extends StatefulWidget {
  const Pressable({super.key, required this.child, this.enabled = true});

  final Widget child;
  final bool enabled;

  @override
  State<Pressable> createState() => _PressableState();
}

class _PressableState extends State<Pressable> {
  bool _down = false;

  @override
  Widget build(BuildContext context) {
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    return Listener(
      onPointerDown: widget.enabled
          ? (_) => setState(() => _down = true)
          : null,
      onPointerUp: (_) => setState(() => _down = false),
      onPointerCancel: (_) => setState(() => _down = false),
      child: AnimatedScale(
        scale: _down && !reduceMotion ? 0.965 : 1,
        duration: AppTokens.motionFast,
        curve: AppTokens.motionCurve,
        child: widget.child,
      ),
    );
  }
}

/// One-shot fade + rise entrance, staggered by [index]. Honours the
/// system reduce-motion setting.
class Entrance extends StatefulWidget {
  const Entrance({super.key, required this.child, this.index = 0});

  final Widget child;
  final int index;

  @override
  State<Entrance> createState() => _EntranceState();
}

class _EntranceState extends State<Entrance> {
  bool _shown = false;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final reduceMotion = MediaQuery.disableAnimationsOf(context);
      if (reduceMotion) {
        setState(() => _shown = true);
        return;
      }
      _timer = Timer(Duration(milliseconds: 45 * widget.index.clamp(0, 8)), () {
        if (mounted) setState(() => _shown = true);
      });
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    return AnimatedSlide(
      offset: _shown || reduceMotion ? Offset.zero : const Offset(0, 0.035),
      duration: reduceMotion ? Duration.zero : AppTokens.motionNormal,
      curve: AppTokens.motionCurve,
      child: AnimatedOpacity(
        opacity: _shown || reduceMotion ? 1 : 0,
        duration: reduceMotion ? Duration.zero : AppTokens.motionNormal,
        curve: AppTokens.motionCurve,
        child: widget.child,
      ),
    );
  }
}
