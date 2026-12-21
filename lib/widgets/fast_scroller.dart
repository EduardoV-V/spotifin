import 'dart:async';

import 'package:flutter/material.dart';

import '../app/theme.dart';

/// Alça de rolagem rápida (estilo Spotify): aparece ao rolar listas longas e
/// pode ser arrastada para ir direto a qualquer ponto, inclusive o fim.
class FastScroller extends StatefulWidget {
  final ScrollController controller;
  final Widget child;

  /// Espaço reservado no topo (barra fixa) e no fim (mini player/navegação).
  final double topInset;
  final double bottomInset;

  /// Só aparece quando o conteúdo tem pelo menos [minPages] telas.
  final double minPages;

  const FastScroller({
    super.key,
    required this.controller,
    required this.child,
    this.topInset = 0,
    this.bottomInset = 0,
    this.minPages = 2.5,
  });

  @override
  State<FastScroller> createState() => _FastScrollerState();
}

class _FastScrollerState extends State<FastScroller> {
  static const _thumbH = 52.0;
  static const _thumbW = 8.0;
  static const _hitW = 36.0;

  bool _visible = false;
  bool _dragging = false;
  Timer? _hide;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onScroll);
  }

  @override
  void didUpdateWidget(covariant FastScroller old) {
    super.didUpdateWidget(old);
    if (old.controller != widget.controller) {
      old.controller.removeListener(_onScroll);
      widget.controller.addListener(_onScroll);
    }
  }

  @override
  void dispose() {
    _hide?.cancel();
    widget.controller.removeListener(_onScroll);
    super.dispose();
  }

  ScrollPosition? get _pos => widget.controller.hasClients &&
          widget.controller.positions.length == 1
      ? widget.controller.position
      : null;

  bool get _long {
    final p = _pos;
    if (p == null || !p.hasContentDimensions) return false;
    return p.maxScrollExtent > p.viewportDimension * (widget.minPages - 1);
  }

  void _onScroll() {
    if (!_long) {
      if (_visible) setState(() => _visible = false);
      return;
    }
    _visible = true;
    _scheduleHide();
    setState(() {}); // reposiciona a alça
  }

  void _scheduleHide() {
    _hide?.cancel();
    if (_dragging) return;
    _hide = Timer(const Duration(milliseconds: 1400), () {
      if (mounted && !_dragging) setState(() => _visible = false);
    });
  }

  double _track(BoxConstraints c) =>
      (c.maxHeight - widget.topInset - widget.bottomInset - _thumbH)
          .clamp(1.0, double.infinity);

  void _jump(double localY, BoxConstraints c) {
    final p = _pos;
    if (p == null) return;
    final f = ((localY - widget.topInset - _thumbH / 2) / _track(c))
        .clamp(0.0, 1.0);
    p.jumpTo(p.minScrollExtent + f * (p.maxScrollExtent - p.minScrollExtent));
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, c) {
      final p = _pos;
      var f = 0.0;
      if (p != null && p.hasContentDimensions && p.maxScrollExtent > 0) {
        f = ((p.pixels - p.minScrollExtent) /
                (p.maxScrollExtent - p.minScrollExtent))
            .clamp(0.0, 1.0);
      }
      final top = widget.topInset + f * _track(c);
      return Stack(children: [
        widget.child,
        Positioned(
          right: 0,
          top: top,
          width: _hitW,
          height: _thumbH,
          child: IgnorePointer(
            ignoring: !_visible,
            child: AnimatedOpacity(
              opacity: _visible ? 1 : 0,
              duration: const Duration(milliseconds: 180),
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onVerticalDragStart: (d) {
                  _hide?.cancel();
                  setState(() => _dragging = true);
                },
                onVerticalDragUpdate: (d) {
                  final box = context.findRenderObject() as RenderBox?;
                  if (box == null) return;
                  _jump(box.globalToLocal(d.globalPosition).dy, c);
                },
                onVerticalDragEnd: (_) {
                  setState(() => _dragging = false);
                  _scheduleHide();
                },
                onVerticalDragCancel: () {
                  setState(() => _dragging = false);
                  _scheduleHide();
                },
                child: Align(
                  alignment: Alignment.centerRight,
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 120),
                    margin: const EdgeInsets.only(right: 4),
                    width: _dragging ? _thumbW + 4 : _thumbW,
                    height: _thumbH,
                    decoration: BoxDecoration(
                      color: _dragging
                          ? AppColors.accent
                          : const Color(0xCCB3B3B3),
                      borderRadius: BorderRadius.circular(8),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ]);
    });
  }
}
