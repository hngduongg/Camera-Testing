import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';

/// Bộ giao diện "kính lỏng" (liquid glass) hiệu ứng nước, bê từ GPM Maps
/// sang Flutter: panel kính bo 28 làm mờ thật bằng [BackdropFilter],
/// bong bóng kính trượt bằng lò xo (độ cứng ~260, giảm chấn ~21),
/// kéo giãn ngang ~1.16 khi trượt, phình 1.07–1.09 khi ấn/kéo,
/// kéo ngang theo ngón tay rồi thả hút vào mục gần nhất.

/// Panel kính mờ: blur thật + nền bán trong + viền sáng + vệt highlight
/// ở cạnh trên + bóng đổ mềm.
class GlassPanel extends StatelessWidget {
  const GlassPanel({
    super.key,
    required this.child,
    this.borderRadius = 28,
    this.blurSigma = 18,
    this.padding,
    this.strong = false,
  });

  final Widget child;
  final double borderRadius;
  final double blurSigma;
  final EdgeInsetsGeometry? padding;

  /// Nền đậm hơn cho bảng cài đặt/thẻ kết quả cần đọc chữ rõ.
  final bool strong;

  @override
  Widget build(BuildContext context) {
    final BorderRadius radius = BorderRadius.circular(borderRadius);
    return Container(
      decoration: BoxDecoration(
        borderRadius: radius,
        boxShadow: const <BoxShadow>[
          BoxShadow(
            color: Color(0x382B3020),
            offset: Offset(0, 12),
            blurRadius: 40,
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: radius,
        child: BackdropFilter(
          filter: ui.ImageFilter.blur(sigmaX: blurSigma, sigmaY: blurSigma),
          child: Container(
            padding: padding,
            decoration: BoxDecoration(
              borderRadius: radius,
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: strong
                    ? const <Color>[Color(0x8C1C1E1A), Color(0x73121410)]
                    : const <Color>[Color(0x3DFFFFFF), Color(0x1AFFFFFF)],
              ),
              border: Border.all(
                color: const Color(0x59FFFFFF),
                width: 1,
              ),
            ),
            child: Stack(
              children: <Widget>[
                // Vệt sáng mỏng ở cạnh trên, giả khúc xạ của mép kính.
                Positioned(
                  top: 0,
                  left: borderRadius,
                  right: borderRadius,
                  height: 1,
                  child: const DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        colors: <Color>[
                          Color(0x00FFFFFF),
                          Color(0x99FFFFFF),
                          Color(0x00FFFFFF),
                        ],
                      ),
                    ),
                  ),
                ),
                child,
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Nút tròn kính, phình to khi ấn rồi đàn hồi về.
class GlassIconButton extends StatefulWidget {
  const GlassIconButton({
    super.key,
    required this.icon,
    required this.semanticLabel,
    required this.onPressed,
    this.selected = false,
    this.dimmed = false,
    this.size = 44,
    this.badgeText,
  });

  final IconData icon;
  final String semanticLabel;
  final VoidCallback? onPressed;

  /// Trạng thái đang bật (lưới, hẹn giờ...): nền sáng hơn, icon đậm.
  final bool selected;

  /// Hiện mờ vì máy không hỗ trợ; vẫn bấm được để báo lý do.
  final bool dimmed;
  final double size;

  /// Chữ nhỏ ở góc, ví dụ số giây hẹn giờ.
  final String? badgeText;

  @override
  State<GlassIconButton> createState() => _GlassIconButtonState();
}

class _GlassIconButtonState extends State<GlassIconButton>
    with SingleTickerProviderStateMixin {
  late final AnimationController _scale;

  @override
  void initState() {
    super.initState();
    _scale = AnimationController.unbounded(vsync: this, value: 1);
  }

  @override
  void dispose() {
    _scale.dispose();
    super.dispose();
  }

  void _springTo(double target, double stiffness, double damping) {
    unawaited(
      _scale
          .animateWith(
            SpringSimulation(
              SpringDescription(
                mass: 0.9,
                stiffness: stiffness,
                damping: damping,
              ),
              _scale.value,
              target,
              0,
            ),
          )
          .catchError((Object _) {}),
    );
  }

  @override
  Widget build(BuildContext context) {
    final bool enabled = widget.onPressed != null;
    final Color foreground = widget.selected ? Colors.black : Colors.white;
    return Semantics(
      button: true,
      enabled: enabled,
      label: widget.semanticLabel,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: enabled
            ? (_) => _springTo(1.09, 340, 17)
            : null,
        onTapUp: enabled ? (_) => _springTo(1, 320, 14) : null,
        onTapCancel: enabled ? () => _springTo(1, 320, 14) : null,
        onTap: widget.onPressed,
        child: AnimatedBuilder(
          animation: _scale,
          builder: (BuildContext context, Widget? child) {
            return Transform.scale(scale: _scale.value, child: child);
          },
          child: Opacity(
            opacity: !enabled || widget.dimmed ? 0.38 : 1,
            child: Container(
              width: widget.size,
              height: widget.size,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                boxShadow: const <BoxShadow>[
                  BoxShadow(
                    color: Color(0x2E000000),
                    offset: Offset(0, 6),
                    blurRadius: 18,
                  ),
                ],
              ),
              child: ClipOval(
                child: BackdropFilter(
                  filter: ui.ImageFilter.blur(sigmaX: 14, sigmaY: 14),
                  child: Container(
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      gradient: LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: widget.selected
                            ? const <Color>[
                                Color(0xF2FFFFFF),
                                Color(0xD9FFFFFF),
                              ]
                            : const <Color>[
                                Color(0x40FFFFFF),
                                Color(0x1FFFFFFF),
                              ],
                      ),
                      border: Border.all(
                        color: const Color(0x66FFFFFF),
                        width: 1,
                      ),
                    ),
                    child: Stack(
                      alignment: Alignment.center,
                      children: <Widget>[
                        Icon(widget.icon, size: 22, color: foreground),
                        if (widget.badgeText != null)
                          Positioned(
                            right: 5,
                            bottom: 4,
                            child: Text(
                              widget.badgeText!,
                              style: TextStyle(
                                color: foreground,
                                fontSize: 10,
                                fontWeight: FontWeight.w800,
                                height: 1,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Một mục trong thanh chế độ kính lỏng.
class LiquidModeItem {
  const LiquidModeItem({
    required this.key,
    required this.label,
    required this.icon,
    this.enabled = true,
    this.disabledReason,
  });

  final String key;
  final String label;
  final IconData icon;

  /// `false` khi máy không hỗ trợ: mục hiện mờ, bấm vào báo lý do.
  final bool enabled;
  final String? disabledReason;
}

/// Thanh chế độ dạng viên thuốc kính: bong bóng kính của mục đang chọn
/// trượt bằng lò xo, kéo giãn khi di chuyển, phình khi ấn/kéo, kéo ngang
/// theo ngón tay thả ra hút vào mục gần nhất.
class LiquidModeBar extends StatefulWidget {
  const LiquidModeBar({
    super.key,
    required this.items,
    required this.selectedKey,
    required this.onChanged,
    this.onDisabledTap,
  });

  final List<LiquidModeItem> items;
  final String selectedKey;
  final ValueChanged<String> onChanged;

  /// Gọi khi người dùng chạm/kéo tới mục máy không hỗ trợ.
  final ValueChanged<LiquidModeItem>? onDisabledTap;

  @override
  State<LiquidModeBar> createState() => _LiquidModeBarState();
}

class _LiquidModeBarState extends State<LiquidModeBar>
    with TickerProviderStateMixin {
  static const double _barPadding = 6;
  static const double _bubbleInset = 2;

  late final AnimationController _bubbleX;
  late final AnimationController _stretchX;
  late final AnimationController _pressScale;

  double _itemWidth = 0;
  bool _ready = false;
  bool _dragging = false;
  double _dragStartBubble = 0;
  double _dragAccumulated = 0;

  int get _selectedIndex {
    final int index =
        widget.items.indexWhere((LiquidModeItem e) => e.key == widget.selectedKey);
    return index < 0 ? 0 : index;
  }

  @override
  void initState() {
    super.initState();
    _bubbleX = AnimationController.unbounded(vsync: this, value: 0);
    _stretchX = AnimationController.unbounded(vsync: this, value: 1);
    _pressScale = AnimationController.unbounded(vsync: this, value: 1);
  }

  @override
  void didUpdateWidget(LiquidModeBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selectedKey != widget.selectedKey &&
        _ready &&
        !_dragging &&
        _itemWidth > 0) {
      _slideBubbleTo(_selectedIndex * _itemWidth);
    }
  }

  @override
  void dispose() {
    _bubbleX.dispose();
    _stretchX.dispose();
    _pressScale.dispose();
    super.dispose();
  }

  void _spring(
    AnimationController controller,
    double target,
    double stiffness,
    double damping,
  ) {
    unawaited(
      controller
          .animateWith(
            SpringSimulation(
              SpringDescription(
                mass: 0.9,
                stiffness: stiffness,
                damping: damping,
              ),
              controller.value,
              target,
              0,
            ),
          )
          .catchError((Object _) {}),
    );
  }

  /// Bong bóng trượt lò xo tới vị trí mới, kéo giãn 1.16 lúc bắt đầu
  /// rồi đàn hồi về 1, nảy nhẹ quá đà khi dừng.
  void _slideBubbleTo(double target) {
    unawaited(() async {
      try {
        await _stretchX.animateTo(
          1.16,
          duration: const Duration(milliseconds: 90),
          curve: Curves.easeOut,
        );
      } catch (_) {
        return; // Bị cử chỉ mới ngắt quãng, bỏ qua.
      }
      if (mounted) {
        _spring(_stretchX, 1, 240, 13);
      }
    }());
    _spring(_bubbleX, target, 260, 21);
  }

  void _pressTo(double target, double stiffness, double damping) {
    _spring(_pressScale, target, stiffness, damping);
  }

  void _handleTap(LiquidModeItem item) {
    if (!item.enabled) {
      widget.onDisabledTap?.call(item);
      return;
    }
    if (item.key != widget.selectedKey) {
      widget.onChanged(item.key);
    }
  }

  void _onDragStart(DragStartDetails details) {
    if (_itemWidth <= 0) {
      return;
    }
    _dragging = true;
    _dragStartBubble = _bubbleX.value;
    _dragAccumulated = 0;
    _bubbleX.stop();
    _pressTo(1.07, 320, 18);
  }

  void _onDragUpdate(DragUpdateDetails details) {
    if (!_dragging || _itemWidth <= 0) {
      return;
    }
    _dragAccumulated += details.primaryDelta ?? 0;
    final double maxX = _itemWidth * (widget.items.length - 1);
    _bubbleX.value =
        (_dragStartBubble + _dragAccumulated).clamp(0.0, maxX);
    // Kéo càng nhanh bong bóng càng giãn dài như chất lỏng.
    final double speed = (details.primaryDelta ?? 0).abs();
    _stretchX.value = 1 + math.min(0.22, speed * 0.008);
  }

  void _onDragEnd(DragEndDetails details) {
    if (!_dragging || _itemWidth <= 0) {
      return;
    }
    _dragging = false;
    _pressTo(1, 320, 16);
    final int nearest = (_bubbleX.value / _itemWidth)
        .round()
        .clamp(0, widget.items.length - 1);
    final LiquidModeItem item = widget.items[nearest];
    if (item.enabled && nearest != _selectedIndex) {
      // Đổi chế độ: didUpdateWidget trượt bong bóng nốt đoạn còn lại.
      // Tạm tắt cờ kéo trước khi báo lên để hiệu ứng trượt chạy được.
      widget.onChanged(item.key);
      _spring(_stretchX, 1, 240, 13);
    } else {
      if (!item.enabled && nearest != _selectedIndex) {
        widget.onDisabledTap?.call(item);
      }
      // Thả ngay mục cũ hoặc mục không hỗ trợ: bong bóng hút về chỗ.
      _spring(_bubbleX, _selectedIndex * _itemWidth, 260, 20);
      _spring(_stretchX, 1, 240, 13);
    }
  }

  void _onDragCancel() {
    if (!_dragging) {
      return;
    }
    _dragging = false;
    _pressTo(1, 320, 16);
    if (_itemWidth > 0) {
      _spring(_bubbleX, _selectedIndex * _itemWidth, 260, 20);
    }
    _spring(_stretchX, 1, 240, 13);
  }

  @override
  Widget build(BuildContext context) {
    return GlassPanel(
      borderRadius: 999,
      blurSigma: 20,
      padding: const EdgeInsets.all(_barPadding),
      child: LayoutBuilder(
        builder: (BuildContext context, BoxConstraints constraints) {
          final double itemWidth =
              constraints.maxWidth / widget.items.length;
          if ((itemWidth - _itemWidth).abs() > 0.5) {
            _itemWidth = itemWidth;
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (!mounted || _dragging) {
                return;
              }
              // Lần đo đầu tiên (hoặc khi xoay màn hình): đặt thẳng bong
              // bóng vào mục đang chọn, không trượt từ góc trái.
              _bubbleX.value = _selectedIndex * _itemWidth;
              if (!_ready) {
                setState(() => _ready = true);
              }
            });
          }
          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onHorizontalDragStart: _onDragStart,
            onHorizontalDragUpdate: _onDragUpdate,
            onHorizontalDragEnd: _onDragEnd,
            onHorizontalDragCancel: _onDragCancel,
            child: SizedBox(
              height: 52,
              child: Stack(
                children: <Widget>[
                  if (_ready && itemWidth > 0)
                    Positioned.fill(
                      child: AnimatedBuilder(
                        animation: Listenable.merge(
                          <Listenable>[_bubbleX, _stretchX, _pressScale],
                        ),
                        builder: (BuildContext context, Widget? child) {
                          return Align(
                            alignment: Alignment.centerLeft,
                            child: Transform.translate(
                              offset: Offset(
                                _bubbleInset + _bubbleX.value,
                                0,
                              ),
                              child: SizedBox(
                                width: itemWidth - _bubbleInset * 2,
                                height: double.infinity,
                                child: Transform(
                                  alignment: Alignment.center,
                                  transform: Matrix4.diagonal3Values(
                                    _stretchX.value * _pressScale.value,
                                    _pressScale.value,
                                    1,
                                  ),
                                  child: child,
                                ),
                              ),
                            ),
                          );
                        },
                        // Bong bóng kính: nội dung tĩnh, chỉ transform đổi.
                        child: Container(
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(999),
                          gradient: const LinearGradient(
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                            colors: <Color>[
                              Color(0xF5FFFFFF),
                              Color(0xD6FFFFFF),
                            ],
                          ),
                          border: Border.all(
                            color: const Color(0xB3FFFFFF),
                            width: 1,
                          ),
                          boxShadow: const <BoxShadow>[
                            BoxShadow(
                              color: Color(0x38000000),
                              offset: Offset(0, 4),
                              blurRadius: 10,
                            ),
                          ],
                        ),
                        child: const Align(
                          alignment: Alignment.topCenter,
                          child: Padding(
                            padding: EdgeInsets.only(top: 3),
                            child: SizedBox(
                              width: 36,
                              height: 2,
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.all(
                                    Radius.circular(999),
                                  ),
                                  gradient: LinearGradient(
                                    colors: <Color>[
                                      Color(0x00FFFFFF),
                                      Color(0xCCFFFFFF),
                                      Color(0x00FFFFFF),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                        ),
                      ),
                    ),
                  Row(
                    children: widget.items.map((LiquidModeItem item) {
                      final bool selected = item.key == widget.selectedKey;
                      return Expanded(
                        child: Semantics(
                          button: true,
                          selected: selected,
                          enabled: item.enabled,
                          label: item.enabled
                              ? item.label
                              : '${item.label}, máy không hỗ trợ',
                          child: GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTapDown: (_) => _pressTo(1.09, 340, 17),
                            onTapUp: (_) => _pressTo(1, 320, 14),
                            onTapCancel: () => _pressTo(1, 320, 14),
                            onTap: () => _handleTap(item),
                            child: Opacity(
                              opacity: item.enabled ? 1 : 0.35,
                              child: Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: <Widget>[
                                  Icon(
                                    item.icon,
                                    size: 21,
                                    color:
                                        selected ? Colors.black : Colors.white,
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    item.label,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: selected
                                          ? Colors.black
                                          : Colors.white,
                                      fontSize: 10.5,
                                      height: 1.15,
                                      fontWeight: FontWeight.w700,
                                      letterSpacing: -0.2,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      );
                    }).toList(growable: false),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}
