import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../theme/app_theme.dart';
import 'glass.dart';

/// Before/after comparison: the original image is clipped to the
/// left of a draggable divider, the result shows on the right.
///
/// Gestures: one-finger horizontal drag moves the divider; pinch
/// zooms (both images share one transform, so they stay in sync);
/// one-finger drag pans while zoomed; double-tap resets divider and
/// zoom. The divider position is in image-box coordinates, so it
/// tracks the same image column while zoomed.
class CompareSlider extends StatefulWidget {
  const CompareSlider({
    super.key,
    required this.originalBytes,
    required this.resultBytes,
    this.originalLabel = '原图',
    this.resultLabel = '结果',
    this.fit = BoxFit.contain,
  });

  final Uint8List originalBytes;
  final Uint8List resultBytes;
  final String originalLabel;
  final String resultLabel;
  final BoxFit fit;

  @override
  State<CompareSlider> createState() => _CompareSliderState();
}

class _CompareSliderState extends State<CompareSlider> {
  double _fraction = 0.5;
  double _scale = 1;
  Offset _offset = Offset.zero;

  double _gestureStartScale = 1;
  Offset _gestureStartOffset = Offset.zero;
  Offset _gestureStartFocal = Offset.zero;
  bool _draggingDivider = false;

  void _reset() {
    HapticFeedback.selectionClick();
    setState(() {
      _fraction = 0.5;
      _scale = 1;
      _offset = Offset.zero;
    });
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final size = Size(constraints.maxWidth, constraints.maxHeight);
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onDoubleTap: _reset,
          onScaleStart: (details) {
            _gestureStartScale = _scale;
            _gestureStartOffset = _offset;
            _gestureStartFocal = details.localFocalPoint;
            // A one-finger drag near the divider (or anywhere while
            // unzoomed) moves the divider; while zoomed it pans.
            _draggingDivider = details.pointerCount == 1 && _scale <= 1.01;
          },
          onScaleUpdate: (details) {
            setState(() {
              if (details.pointerCount >= 2) {
                _draggingDivider = false;
                final newScale = (_gestureStartScale * details.scale).clamp(
                  1.0,
                  8.0,
                );
                // Keep the focal point anchored while zooming.
                final focal = details.localFocalPoint;
                final anchor =
                    (_gestureStartFocal - _gestureStartOffset) /
                    _gestureStartScale;
                _offset = focal - anchor * newScale;
                _scale = newScale;
                if (_scale <= 1.01) _offset = Offset.zero;
              } else if (_draggingDivider) {
                // Convert the touch point back into image-box
                // coordinates so the divider follows the finger.
                final boxX = (details.localFocalPoint.dx - _offset.dx) / _scale;
                _fraction = (boxX / size.width).clamp(0.0, 1.0);
              } else {
                _offset =
                    _gestureStartOffset +
                    (details.localFocalPoint - _gestureStartFocal);
              }
            });
          },
          child: ClipRect(
            child: Stack(
              fit: StackFit.expand,
              children: [
                Transform(
                  transform: Matrix4.identity()
                    ..translateByDouble(_offset.dx, _offset.dy, 0, 1)
                    ..scaleByDouble(_scale, _scale, 1, 1),
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      Image.memory(
                        widget.resultBytes,
                        fit: widget.fit,
                        gaplessPlayback: true,
                        errorBuilder: (context, error, stackTrace) =>
                            const ColoredBox(
                              color: Color(0xFF22262E),
                              child: Icon(
                                Icons.broken_image_rounded,
                                color: Colors.white54,
                              ),
                            ),
                      ),
                      ClipRect(
                        clipper: _LeftClipper(_fraction),
                        child: Image.memory(
                          widget.originalBytes,
                          fit: widget.fit,
                          gaplessPlayback: true,
                          errorBuilder: (context, error, stackTrace) =>
                              const ColoredBox(
                                color: Color(0xFF22262E),
                                child: Icon(
                                  Icons.broken_image_rounded,
                                  color: Colors.white54,
                                ),
                              ),
                        ),
                      ),
                      // Divider + glass handle, inside the transform
                      // so it stays on the same image column.
                      Positioned(
                        left: size.width * _fraction - 1,
                        top: 0,
                        bottom: 0,
                        child: Container(
                          key: const ValueKey('compare-divider'),
                          width: 2,
                          color: Colors.white.withValues(alpha: 0.92),
                        ),
                      ),
                      Positioned(
                        left: size.width * _fraction - 19,
                        top: size.height / 2 - 19,
                        child: IgnorePointer(
                          child: GlassSurface(
                            capsule: true,
                            child: SizedBox(
                              width: 38,
                              height: 38,
                              child: Icon(
                                Icons.swap_horiz_rounded,
                                size: 20,
                                color: AppColors.label(context),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                Positioned(
                  left: 12,
                  bottom: 12,
                  child: IgnorePointer(
                    child: _labelChip(context, widget.originalLabel),
                  ),
                ),
                Positioned(
                  right: 12,
                  bottom: 12,
                  child: IgnorePointer(
                    child: _labelChip(context, widget.resultLabel),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _labelChip(BuildContext context, String label) {
    return GlassSurface(
      capsule: true,
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w600,
          color: AppColors.label(context),
        ),
      ),
    );
  }
}

class _LeftClipper extends CustomClipper<Rect> {
  const _LeftClipper(this.fraction);

  final double fraction;

  @override
  Rect getClip(Size size) =>
      Rect.fromLTWH(0, 0, size.width * fraction, size.height);

  @override
  bool shouldReclip(_LeftClipper oldClipper) => oldClipper.fraction != fraction;
}
