import 'dart:math' show min;
import 'dart:ui' show lerpDouble;

import 'package:flutter/material.dart';

import '../app_theme.dart';

/// One entry of [UnrollingIcons]: an icon that opens into [card].
class UnrollingIcon {
  /// Identifies the entry across rebuilds.
  final Object id;
  final IconData icon;

  /// Under the icon; short, it only gets the icon's width.
  final String label;

  /// Full name, for the tooltip and screen readers.
  final String title;
  final List<Color> colors;

  /// Shown on the icon's corner; 0 shows a check instead.
  final int count;

  /// Full-width card with [UnrollingIcons.cardRadius] corners and
  /// [UnrollingIcons.cardGap] of space under it.
  final Widget card;

  const UnrollingIcon({
    required this.id,
    required this.icon,
    required this.label,
    required this.title,
    required this.colors,
    required this.count,
    required this.card,
  });
}

/// A row of small icons, like a phone's home screen. An open one leaves the
/// row and its card unrolls below, growing out of where the icon was;
/// closing rolls it back up into the icon.
class UnrollingIcons extends StatelessWidget {
  static const duration = Duration(milliseconds: 320);
  static const double cardRadius = 20;
  static const double cardGap = 12;

  final List<UnrollingIcon> items;

  /// The [UnrollingIcon.id]s that are open.
  final Set<Object> open;
  final ValueChanged<Object> onOpen;

  /// How many icons must fit in the width.
  final int columns;

  const UnrollingIcons({
    super.key,
    required this.items,
    required this.open,
    required this.onOpen,
    this.columns = 6,
  });

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) return const SizedBox.shrink();
    return LayoutBuilder(builder: (context, constraints) {
      final slot = min(constraints.maxWidth / columns, 72.0);
      final cards = <Widget>[];
      var closedBefore = 0;
      for (final item in items) {
        final isOpen = open.contains(item.id);
        cards.add(_Unroll(
          key: ValueKey(item.id),
          open: isOpen,
          originX: slot * (closedBefore + 0.5),
          originWidth: _iconSize(slot),
          child: item.card,
        ));
        if (!isOpen) closedBefore++;
      }
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // The row itself goes away while everything is open.
          _Shrink(
            shown: closedBefore > 0,
            axis: Axis.vertical,
            child: Padding(
              padding: const EdgeInsets.only(top: 6, bottom: cardGap),
              child: Row(
                children: [
                  for (final item in items)
                    _Shrink(
                      key: ValueKey(item.id),
                      shown: !open.contains(item.id),
                      axis: Axis.horizontal,
                      child: SizedBox(width: slot, child: _tile(item, slot)),
                    ),
                ],
              ),
            ),
          ),
          ...cards,
        ],
      );
    });
  }

  static double _iconSize(double slot) => min(slot - 8, 50);

  Widget _tile(UnrollingIcon item, double slot) {
    final size = _iconSize(slot);
    return Tooltip(
      message: item.title,
      excludeFromSemantics: true,
      child: Semantics(
        button: true,
        label: '${item.title}, ${item.count}',
        excludeSemantics: true,
        onTap: () => onOpen(item.id),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => onOpen(item.id),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Stack(
                clipBehavior: Clip.none,
                children: [
                  Container(
                    width: size,
                    height: size,
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: item.colors,
                      ),
                      borderRadius: BorderRadius.circular(size * 0.3),
                      boxShadow: [
                        BoxShadow(
                          color: item.colors.first.withValues(alpha: 0.3),
                          blurRadius: 8,
                          offset: const Offset(0, 3),
                        ),
                      ],
                    ),
                    child: Icon(item.icon,
                        color: Colors.white, size: size * 0.52),
                  ),
                  Positioned(
                    top: -5,
                    right: -5,
                    child: Container(
                      constraints:
                          const BoxConstraints(minWidth: 20, minHeight: 20),
                      padding: const EdgeInsets.symmetric(horizontal: 5),
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                            color: item.colors.first, width: 1.5),
                      ),
                      child: item.count == 0
                          ? Icon(Icons.check_rounded,
                              size: 12, color: item.colors.first)
                          : Text(
                              '${item.count}',
                              textScaler: TextScaler.noScaling,
                              style: TextStyle(
                                color: item.colors.first,
                                fontSize: 11,
                                height: 1.2,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 2),
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    item.label,
                    maxLines: 1,
                    style: TextStyle(
                      color: AppTheme.darkBrown,
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Fades [child] out while its space along [axis] closes up.
class _Shrink extends StatelessWidget {
  final bool shown;
  final Axis axis;
  final Widget child;

  const _Shrink({
    super.key,
    required this.shown,
    required this.axis,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    final horizontal = axis == Axis.horizontal;
    return IgnorePointer(
      ignoring: !shown,
      child: ExcludeSemantics(
        excluding: !shown,
        child: TweenAnimationBuilder<double>(
          tween: Tween(end: shown ? 1 : 0),
          duration: UnrollingIcons.duration,
          curve: Curves.easeInOutCubic,
          builder: (_, t, child) => Align(
            alignment: Alignment.topLeft,
            widthFactor: horizontal ? t : null,
            heightFactor: horizontal ? null : t,
            // Gone by halfway, before the neighbors slide over it.
            child: Opacity(
              opacity: (2 * t - 1).clamp(0.0, 1.0),
              child: Transform.scale(scale: 0.6 + 0.4 * t, child: child),
            ),
          ),
          child: child,
        ),
      ),
    );
  }
}

/// Reveals [child] through a window that starts as the icon (centered on
/// [originX]) and grows to the whole card, first sideways, then down.
class _Unroll extends StatefulWidget {
  final bool open;
  final double originX;
  final double originWidth;
  final Widget child;

  const _Unroll({
    super.key,
    required this.open,
    required this.originX,
    required this.originWidth,
    required this.child,
  });

  @override
  State<_Unroll> createState() => _UnrollState();
}

class _UnrollState extends State<_Unroll>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: UnrollingIcons.duration,
    value: widget.open ? 1 : 0,
  );
  late final _across = CurvedAnimation(
    parent: _controller,
    curve: const Interval(0, 0.7, curve: Curves.easeOutCubic),
  );
  late final _down =
      CurvedAnimation(parent: _controller, curve: Curves.easeInOutCubic);

  @override
  void didUpdateWidget(_Unroll old) {
    super.didUpdateWidget(old);
    if (widget.open == old.open) return;
    widget.open ? _controller.forward() : _controller.reverse();
  }

  @override
  void dispose() {
    _across.dispose();
    _down.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      builder: (_, child) {
        if (_controller.isDismissed) return const SizedBox.shrink();
        return IgnorePointer(
          ignoring: !widget.open,
          child: ClipRRect(
            // Fully open, nothing is cut, so the card's shadow shows.
            clipBehavior:
                _controller.isCompleted ? Clip.none : Clip.antiAlias,
            clipper: _WindowClipper(
              across: _across.value,
              gap: UnrollingIcons.cardGap * _down.value,
              originX: widget.originX,
              originWidth: widget.originWidth,
            ),
            child: Align(
              alignment: Alignment.topCenter,
              heightFactor: _down.value,
              child: SizedBox(width: double.infinity, child: child),
            ),
          ),
        );
      },
      child: widget.child,
    );
  }
}

class _WindowClipper extends CustomClipper<RRect> {
  final double across;
  final double gap;
  final double originX;
  final double originWidth;

  const _WindowClipper({
    required this.across,
    required this.gap,
    required this.originX,
    required this.originWidth,
  });

  @override
  RRect getClip(Size size) => RRect.fromLTRBR(
        lerpDouble(originX - originWidth / 2, 0, across)!,
        0,
        lerpDouble(originX + originWidth / 2, size.width, across)!,
        size.height - gap,
        const Radius.circular(UnrollingIcons.cardRadius),
      );

  @override
  bool shouldReclip(_WindowClipper old) =>
      across != old.across ||
      gap != old.gap ||
      originX != old.originX ||
      originWidth != old.originWidth;
}
