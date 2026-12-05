import 'package:flutter/material.dart';

/// Classic red page-corner bookmark that can drop onto the page when added.
class PageBookmarkRibbon extends StatefulWidget {
  const PageBookmarkRibbon({
    super.key,
    required this.visible,
    this.playAddAnimation = false,
    this.onAddAnimationDone,
    this.color = const Color(0xFFC62828),
    this.width = 28,
    this.height = 52,
  });

  final bool visible;
  final bool playAddAnimation;
  final VoidCallback? onAddAnimationDone;
  final Color color;
  final double width;
  final double height;

  @override
  State<PageBookmarkRibbon> createState() => _PageBookmarkRibbonState();
}

class _PageBookmarkRibbonState extends State<PageBookmarkRibbon>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final Animation<double> _drop;
  late final Animation<double> _scale;
  late final Animation<double> _opacity;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 780),
    );
    _drop = CurvedAnimation(
      parent: _controller,
      curve: const Interval(0.0, 0.75, curve: Curves.easeOutBack),
    );
    _scale = TweenSequence<double>([
      TweenSequenceItem(tween: Tween(begin: 0.72, end: 1.08), weight: 55),
      TweenSequenceItem(tween: Tween(begin: 1.08, end: 1.0), weight: 45),
    ]).animate(
      CurvedAnimation(
        parent: _controller,
        curve: const Interval(0.0, 0.85, curve: Curves.easeOutCubic),
      ),
    );
    _opacity = CurvedAnimation(
      parent: _controller,
      curve: const Interval(0.0, 0.35, curve: Curves.easeOut),
    );

    if (widget.visible && widget.playAddAnimation) {
      _controller.forward().whenComplete(_notifyDone);
    } else if (widget.visible) {
      _controller.value = 1;
    }
  }

  @override
  void didUpdateWidget(covariant PageBookmarkRibbon oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.playAddAnimation && !oldWidget.playAddAnimation) {
      _controller.forward(from: 0).whenComplete(_notifyDone);
      return;
    }
    if (widget.visible && !oldWidget.visible && !widget.playAddAnimation) {
      _controller.value = 1;
    } else if (!widget.visible && oldWidget.visible) {
      _controller.reverse();
    }
  }

  void _notifyDone() {
    if (mounted) widget.onAddAnimationDone?.call();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.visible && _controller.isDismissed) {
      return const SizedBox.shrink();
    }

    return AnimatedBuilder(
      animation: _controller,
      builder: (context, child) {
        final t = _drop.value;
        return Opacity(
          opacity: _opacity.value.clamp(0.0, 1.0),
          child: Transform.translate(
            offset: Offset(0, -56 * (1 - t)),
            child: Transform.scale(
              scale: _scale.value,
              alignment: Alignment.topCenter,
              child: child,
            ),
          ),
        );
      },
      child: CustomPaint(
        size: Size(widget.width, widget.height),
        painter: _RibbonPainter(color: widget.color),
      ),
    );
  }
}

class _RibbonPainter extends CustomPainter {
  const _RibbonPainter({required this.color});

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final ribbon = Path()
      ..moveTo(0, 0)
      ..lineTo(size.width, 0)
      ..lineTo(size.width, size.height - 10)
      ..lineTo(size.width / 2, size.height - 22)
      ..lineTo(0, size.height - 10)
      ..close();

    final shadow = Paint()
      ..color = Colors.black.withValues(alpha: 0.22)
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 3);
    canvas.drawPath(ribbon.shift(const Offset(1.5, 2)), shadow);

    final fill = Paint()..color = color;
    canvas.drawPath(ribbon, fill);

    final gloss = Paint()
      ..shader = LinearGradient(
        begin: Alignment.centerLeft,
        end: Alignment.centerRight,
        colors: [
          Colors.white.withValues(alpha: 0.22),
          Colors.transparent,
          Colors.black.withValues(alpha: 0.12),
        ],
        stops: const [0.0, 0.45, 1.0],
      ).createShader(Rect.fromLTWH(0, 0, size.width, size.height));
    canvas.drawPath(ribbon, gloss);
  }

  @override
  bool shouldRepaint(covariant _RibbonPainter oldDelegate) =>
      oldDelegate.color != color;
}
