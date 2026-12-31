import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:xterm/xterm.dart';
import '../../l10n/l10n.dart';

/// The keys a phone keyboard can't type, all in sight and always in the same place: two rows of six, the arrows
/// an inverted T under the right thumb beside Enter; one row where it's wide (a phone on its side, a tablet).
/// CTRL is owned by the screen so it also applies to typed keys.
class KeyboardAccessoryBar extends StatefulWidget {
  final bool ctrl;

  /// CTRL stays armed after a key, until tapped again.
  final bool ctrlLocked;
  final VoidCallback onCtrl;
  final void Function(TerminalKey key, {bool shift}) onKey;
  final void Function(String text) onText;

  /// What leaves the keys (back to the message box); ^D takes its place when there's nowhere to go.
  final Widget? leave;

  /// The button that shows or hides the soft keyboard.
  final Widget keyboard;

  const KeyboardAccessoryBar({
    super.key,
    required this.ctrl,
    this.ctrlLocked = false,
    required this.onCtrl,
    required this.onKey,
    required this.onText,
    this.leave,
    required this.keyboard,
  });

  @override
  State<KeyboardAccessoryBar> createState() => _KeyboardAccessoryBarState();
}

class _KeyboardAccessoryBarState extends State<KeyboardAccessoryBar> {
  static const _gap = 4.0;
  static const _height = 48.0;

  Timer? _repeat;
  int? _held; // the pointer whose arrow repeats

  @override
  void dispose() {
    _repeat?.cancel();
    super.dispose();
  }

  void _press(VoidCallback onTap) {
    HapticFeedback.selectionClick();
    onTap();
  }

  Widget _key(Widget child, VoidCallback onTap, {Color? background, Color? foreground}) {
    final scheme = Theme.of(context).colorScheme;
    final color = foreground ?? scheme.onSecondaryContainer;
    return Semantics(
      button: true,
      child: Material(
        color: background ?? scheme.secondaryContainer,
        borderRadius: BorderRadius.circular(12),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          canRequestFocus: false, // the terminal keeps it, and its keyboard
          onTap: onTap,
          child: Center(
            child: IconTheme.merge(
              data: IconThemeData(color: color, size: 20),
              child: DefaultTextStyle.merge(
                style: Theme.of(context).textTheme.labelLarge?.copyWith(color: color),
                textAlign: TextAlign.center,
                child: FittedBox(fit: BoxFit.scaleDown, child: child),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _text(String label, VoidCallback onTap, {Color? foreground}) =>
      _key(Text(label), () => _press(onTap), foreground: foreground);

  /// Acts as the finger lands, then again every 60 ms once held for 300 ms.
  Widget _arrow(IconData icon, String label, TerminalKey key) {
    void send() => widget.onKey(key);
    void release(PointerEvent e) {
      if (e.pointer != _held) return;
      _repeat?.cancel();
      _held = null;
    }

    return Semantics(
      button: true,
      label: label,
      excludeSemantics: true,
      onTap: () => _press(send), // a screen reader's tap has no pointer
      child: Listener(
        onPointerDown: (e) {
          _press(send);
          // Holding a second arrow takes over from the first.
          _repeat?.cancel();
          _held = e.pointer;
          _repeat = Timer(const Duration(milliseconds: 300), () {
            _repeat = Timer.periodic(const Duration(milliseconds: 60), (_) => send());
          });
        },
        onPointerUp: release,
        onPointerCancel: release,
        // The ink only: the listener has already sent it.
        child: _key(Icon(icon), () {}),
      ),
    );
  }

  Widget _ctrl() {
    final scheme = Theme.of(context).colorScheme;
    return Semantics(
      toggled: widget.ctrl,
      child: _key(
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('Ctrl'),
            if (widget.ctrlLocked) ...[
              const SizedBox(width: 2),
              Icon(Icons.lock, size: 14, semanticLabel: context.l10n.commonLocked),
            ],
          ],
        ),
        () => _press(widget.onCtrl),
        background: widget.ctrl ? scheme.primary : null,
        foreground: widget.ctrl ? scheme.onPrimary : null,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final w = widget;
    final scheme = Theme.of(context).colorScheme;
    final leave = w.leave ?? _text('^D', () => w.onText('\x04'));
    final esc = _text('Esc', () => w.onKey(TerminalKey.escape));
    final tab = _text('Tab', () => w.onKey(TerminalKey.tab));
    final shiftTab = _text('Shift\nTab', () => w.onKey(TerminalKey.tab, shift: true));
    final interrupt = _text('^C', () => w.onText('\x03'), foreground: scheme.error);
    final enter = _key(
      Icon(Icons.keyboard_return, semanticLabel: context.l10n.commonEnter),
      () => _press(() => w.onKey(TerminalKey.enter)),
      background: scheme.primary,
      foreground: scheme.onPrimary,
    );
    final l10n = context.l10n;
    final left = _arrow(Icons.arrow_back, l10n.commonLeft, TerminalKey.arrowLeft);
    final down = _arrow(Icons.arrow_downward, l10n.commonDown, TerminalKey.arrowDown);
    final up = _arrow(Icons.arrow_upward, l10n.commonUp, TerminalKey.arrowUp);
    final right = _arrow(Icons.arrow_forward, l10n.commonRight, TerminalKey.arrowRight);

    return LayoutBuilder(builder: (context, constraints) {
      final rows = constraints.maxWidth >= 12 * (_height + _gap)
          ? [
              [leave, esc, tab, shiftTab, _ctrl(), interrupt, w.keyboard, left, down, up, right, enter],
            ]
          : [
              [esc, tab, shiftTab, _ctrl(), up, enter],
              [leave, interrupt, w.keyboard, left, down, right],
            ];
      return Column(
        mainAxisSize: MainAxisSize.min,
        spacing: _gap,
        children: [
          for (final row in rows)
            SizedBox(
              height: _height,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: _gap,
                children: [for (final key in row) Expanded(child: key)],
              ),
            ),
        ],
      );
    });
  }
}
