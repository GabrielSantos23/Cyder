import 'dart:async';

import 'package:flutter/material.dart';

import '../i18n.dart';
import 'win_platform_service.dart' show WinPlatformService;

/// Wraps [child] with the custom frameless desktop window chrome:
/// - Top drag strip (drag to move, double-click to maximize/restore)
/// - 7 edge/corner resize handles (hidden when maximized)
/// - Top-right Minimize / Maximize-Restore / Close caption buttons
///
/// When [exitOnClose] is true (e.g. on [AuthPage] before sign-in), clicking Close
/// quits the application instead of hiding an unsigned-in window to the system tray.
class DesktopWindowFrame extends StatelessWidget {
  const DesktopWindowFrame({
    super.key,
    required this.child,
    this.exitOnClose = false,
    this.stripHeight = 32,
    this.dragStrip = true,
  });

  final Widget child;
  final bool exitOnClose;

  /// Height of the row the window's buttons are centred in.
  final double stripHeight;

  /// False when [child] has its own [DesktopWindowDragArea]s, under its buttons.
  final bool dragStrip;

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        child,
        if (dragStrip)
          Positioned(
            top: 0,
            left: 0,
            right: 138,
            height: stripHeight,
            child: const DesktopWindowDragArea(),
          ),
        const _DesktopWindowResizeZones(),
        Positioned(
          top: (stripHeight - 32) / 2,
          right: 0,
          height: 32,
          child: DesktopWindowControls(exitOnClose: exitOnClose),
        ),
      ],
    );
  }
}

/// Moves the window when dragged, maximizes or restores it on double-click.
class DesktopWindowDragArea extends StatelessWidget {
  const DesktopWindowDragArea({super.key});

  @override
  Widget build(BuildContext context) {
    final winSvc = WinPlatformService.instance;
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onPanStart: (_) => unawaited(winSvc.startWindowDrag()),
      onDoubleTap: () => unawaited(winSvc.toggleMaximizeWindow()),
    );
  }
}

class DesktopWindowControls extends StatelessWidget {
  const DesktopWindowControls({super.key, this.exitOnClose = false});

  final bool exitOnClose;

  @override
  Widget build(BuildContext context) {
    final winSvc = WinPlatformService.instance;
    return ValueListenableBuilder<bool>(
      valueListenable: winSvc.windowMaximized,
      builder: (context, maximized, _) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _CaptionBtn(
            tooltip: tr('Minimizar janela'),
            icon: Icons.horizontal_rule_rounded,
            iconSize: 15,
            onTap: () => unawaited(winSvc.minimizeWindow()),
          ),
          _CaptionBtn(
            tooltip: maximized ? tr('Restaurar') : tr('Maximizar'),
            icon: maximized
                ? Icons.filter_none_rounded
                : Icons.crop_square_rounded,
            iconSize: maximized ? 12.5 : 14,
            onTap: () => unawaited(winSvc.toggleMaximizeWindow()),
          ),
          _CaptionBtn(
            tooltip: tr('Fechar'),
            icon: Icons.close_rounded,
            iconSize: 16,
            isClose: true,
            onTap: () => unawaited(
              exitOnClose ? winSvc.quitApp() : winSvc.closeWindow(),
            ),
          ),
        ],
      ),
    );
  }
}

class _CaptionBtn extends StatefulWidget {
  const _CaptionBtn({
    required this.tooltip,
    required this.icon,
    required this.iconSize,
    required this.onTap,
    this.isClose = false,
  });

  final String tooltip;
  final IconData icon;
  final double iconSize;
  final VoidCallback onTap;
  final bool isClose;

  @override
  State<_CaptionBtn> createState() => _CaptionBtnState();
}

class _CaptionBtnState extends State<_CaptionBtn> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final bg = _hovered
        ? (widget.isClose
            ? const Color(0xFFE81123)
            : onSurface.withValues(alpha: 0.08))
        : Colors.transparent;
    final fg = (_hovered && widget.isClose)
        ? Colors.white
        : onSurface.withValues(alpha: _hovered ? 0.96 : 0.78);

    return Tooltip(
      message: widget.tooltip,
      waitDuration: const Duration(milliseconds: 650),
      child: MouseRegion(
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: SizedBox(
            width: 46,
            height: 32,
            child: ColoredBox(
              color: bg,
              child: Center(
                child: Icon(widget.icon, size: widget.iconSize, color: fg),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _DesktopWindowResizeZones extends StatelessWidget {
  const _DesktopWindowResizeZones();

  static const double _edge = 5.0;
  static const double _corner = 9.0;

  Widget _zone({
    required MouseCursor cursor,
    required int htCode,
    double? left,
    double? right,
    double? top,
    double? bottom,
    double? width,
    double? height,
  }) =>
      Positioned(
        left: left,
        right: right,
        top: top,
        bottom: bottom,
        width: width,
        height: height,
        child: MouseRegion(
          cursor: cursor,
          opaque: false,
          child: GestureDetector(
            behavior: HitTestBehavior.translucent,
            onPanStart: (_) =>
                unawaited(WinPlatformService.instance.startWindowResize(htCode)),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: WinPlatformService.instance.windowMaximized,
      builder: (context, maximized, _) {
        if (maximized) return const SizedBox.shrink();
        return Stack(
          fit: StackFit.expand,
          children: [
            _zone(
              cursor: SystemMouseCursors.resizeLeftRight,
              htCode: 10,
              left: 0,
              top: _corner,
              bottom: _corner,
              width: _edge,
            ),
            _zone(
              cursor: SystemMouseCursors.resizeLeftRight,
              htCode: 11,
              right: 0,
              top: 32,
              bottom: _corner,
              width: _edge,
            ),
            _zone(
              cursor: SystemMouseCursors.resizeUpDown,
              htCode: 12,
              top: 0,
              left: _corner,
              right: 140,
              height: _edge,
            ),
            _zone(
              cursor: SystemMouseCursors.resizeUpLeftDownRight,
              htCode: 13,
              top: 0,
              left: 0,
              width: _corner,
              height: _corner,
            ),
            _zone(
              cursor: SystemMouseCursors.resizeUpDown,
              htCode: 15,
              bottom: 0,
              left: _corner,
              right: _corner,
              height: _edge,
            ),
            _zone(
              cursor: SystemMouseCursors.resizeUpRightDownLeft,
              htCode: 16,
              bottom: 0,
              left: 0,
              width: _corner,
              height: _corner,
            ),
            _zone(
              cursor: SystemMouseCursors.resizeUpLeftDownRight,
              htCode: 17,
              bottom: 0,
              right: 0,
              width: _corner,
              height: _corner,
            ),
          ],
        );
      },
    );
  }
}
