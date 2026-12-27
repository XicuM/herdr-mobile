import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:xterm/core.dart';
import 'package:xterm/src/ui/infinite_scroll_view.dart';

/// Handles scrolling gestures in the alternate screen buffer. In alternate
/// screen buffer, the terminal don't have a scrollback buffer, instead, the
/// scroll gestures are converted to escape sequences based on the current
/// report mode declared by the application.
class TerminalScrollGestureHandler extends StatefulWidget {
  const TerminalScrollGestureHandler({
    super.key,
    required this.terminal,
    required this.getCellOffset,
    required this.getLineHeight,
    required this.getCellWidth,
    this.simulateScroll = true,
    required this.child,
  });

  final Terminal terminal;

  /// Returns the cell offset for the pixel offset.
  final CellOffset Function(Offset) getCellOffset;

  /// Returns the pixel height of lines in the terminal.
  final double Function() getLineHeight;

  /// Returns the pixel width of a cell in the terminal.
  final double Function() getCellWidth;

  /// Whether to simulate scroll events in the terminal when the application
  /// doesn't declare it supports mouse wheel events. true by default as it
  /// is the default behavior of most terminals.
  final bool simulateScroll;

  final Widget child;

  @override
  State<TerminalScrollGestureHandler> createState() =>
      _TerminalScrollGestureHandlerState();
}

class _TerminalScrollGestureHandlerState
    extends State<TerminalScrollGestureHandler> {
  /// Whether the application is in alternate screen buffer. If false, then this
  /// widget does nothing.
  var isAltBuffer = false;

  /// The variable that tracks the line offset in last scroll event. Used to
  /// determine how many the scroll events should be sent to the terminal.
  var lastLineOffset = 0;

  /// This variable tracks the last offset where the scroll gesture started.
  /// Used to calculate the cell offset of the terminal mouse event.
  var lastPointerPosition = Offset.zero;

  /// How far a sideways drag has gone past the last tick sent for it.
  var _dx = 0.0;

  /// The fingers down, and whether this gesture has had two: a pinch never
  /// scrolls sideways, not even with the finger left after it.
  final _pointers = <int>{};
  var _multiTouch = false;

  @override
  void initState() {
    widget.terminal.addListener(_onTerminalUpdated);
    isAltBuffer = widget.terminal.isUsingAltBuffer;
    super.initState();
  }

  @override
  void dispose() {
    widget.terminal.removeListener(_onTerminalUpdated);
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant TerminalScrollGestureHandler oldWidget) {
    if (oldWidget.terminal != widget.terminal) {
      oldWidget.terminal.removeListener(_onTerminalUpdated);
      widget.terminal.addListener(_onTerminalUpdated);
      isAltBuffer = widget.terminal.isUsingAltBuffer;
    }
    super.didUpdateWidget(oldWidget);
  }

  void _onTerminalUpdated() {
    if (isAltBuffer != widget.terminal.isUsingAltBuffer) {
      isAltBuffer = widget.terminal.isUsingAltBuffer;
      setState(() {});
    }
  }

  /// Send a single scroll event to the terminal. If [simulateScroll] is true,
  /// then if the application doesn't recognize mouse wheel events, this method
  /// will simulate scroll events by sending up/down arrow keys.
  void _sendScrollEvent(bool up) {
    final position = widget.getCellOffset(lastPointerPosition);

    final handled = widget.terminal.mouseInput(
      up ? TerminalMouseButton.wheelUp : TerminalMouseButton.wheelDown,
      TerminalMouseButtonState.down,
      position,
    );

    if (!handled && widget.simulateScroll) {
      widget.terminal.keyInput(
        up ? TerminalKey.arrowUp : TerminalKey.arrowDown,
      );
    }
  }

  void _onScroll(double offset) {
    final currentLineOffset = offset ~/ widget.getLineHeight();

    final delta = currentLineOffset - lastLineOffset;

    for (var i = 0; i < delta.abs(); i++) {
      _sendScrollEvent(delta < 0);
    }

    lastLineOffset = currentLineOffset;
  }

  /// A sideways drag is a wheel tick per cell, for programs that scroll wide
  /// content sideways (Claude Code's tables and code blocks). They go to the
  /// cell the drag started on, so that what's under the finger scrolls. Those
  /// that don't take the mouse get nothing: arrow keys would move their cursor.
  void _onHorizontalDrag(DragUpdateDetails details) {
    if (_multiTouch) return;
    _dx += details.delta.dx;
    final width = widget.getCellWidth();
    final ticks = _dx ~/ width;
    if (ticks == 0) return;
    _dx -= ticks * width;
    final position = widget.getCellOffset(lastPointerPosition);
    for (var i = 0; i < ticks.abs(); i++) {
      widget.terminal.mouseInput(
        // The content follows the finger: dragging left shows what's right.
        ticks < 0
            ? TerminalMouseButton.wheelRight
            : TerminalMouseButton.wheelLeft,
        TerminalMouseButtonState.down,
        position,
      );
    }
  }

  void _onPointerGone(PointerEvent event) => _pointers.remove(event.pointer);

  @override
  Widget build(BuildContext context) {
    if (!isAltBuffer) {
      return widget.child;
    }

    return Listener(
      onPointerSignal: (event) {
        lastPointerPosition = event.localPosition;
      },
      onPointerDown: (event) {
        lastPointerPosition = event.localPosition;
        _pointers.add(event.pointer);
        _multiTouch = _pointers.length > 1;
      },
      onPointerUp: _onPointerGone,
      onPointerCancel: _onPointerGone,
      child: GestureDetector(
        // A mouse's drag selects text.
        supportedDevices: const {
          PointerDeviceKind.touch,
          PointerDeviceKind.stylus,
        },
        excludeFromSemantics: true,
        onHorizontalDragStart: (_) => _dx = 0,
        onHorizontalDragUpdate: _onHorizontalDrag,
        child: InfiniteScrollView(
          onScroll: _onScroll,
          child: widget.child,
        ),
      ),
    );
  }
}
