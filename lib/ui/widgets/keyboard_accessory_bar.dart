import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:xterm/xterm.dart';
import '../../l10n/l10n.dart';

/// The keys a phone keyboard can't type, in one compact row above the terminal message box:
/// Esc, Tab (long-press ⇧Tab), Ctrl, ^C (long-press ^D), and the four arrows.
/// CTRL is owned by the screen so it also applies to typed keys.
class KeyboardAccessoryBar extends StatefulWidget {
  final bool ctrl;

  /// CTRL stays armed after a key, until tapped again.
  final bool ctrlLocked;
  final VoidCallback onCtrl;

  /// Shrinks the row slightly when the soft keyboard is already visible.
  final bool compact;
  final void Function(TerminalKey key, {bool shift}) onKey;
  final void Function(String text) onText;

  const KeyboardAccessoryBar({
    super.key,
    required this.ctrl,
    this.ctrlLocked = false,
    required this.onCtrl,
    this.compact = false,
    required this.onKey,
    required this.onText,
  });

  @override
  State<KeyboardAccessoryBar> createState() => _KeyboardAccessoryBarState();
}

class _KeyboardAccessoryBarState extends State<KeyboardAccessoryBar> {
  static const _gap = 4.0;
  static const _radius = 8.0;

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

  void _longPress(VoidCallback onLongPress) {
    HapticFeedback.mediumImpact();
    onLongPress();
  }

  Widget _key(
    Widget child,
    VoidCallback? onTap, {
    VoidCallback? onLongPress,
    String? hint,
    Color? background,
    Color? foreground,
    BorderSide? border,
  }) {
    final scheme = Theme.of(context).colorScheme;
    final color = foreground ?? scheme.onSurface;
    Widget content = Center(
      child: IconTheme.merge(
        data: IconThemeData(color: color, size: 18),
        child: DefaultTextStyle.merge(
          style: Theme.of(context).textTheme.labelLarge?.copyWith(color: color),
          textAlign: TextAlign.center,
          child: FittedBox(fit: BoxFit.scaleDown, child: child),
        ),
      ),
    );
    if (hint != null) {
      content = Stack(
        children: [
          content,
          Positioned(
            top: 2,
            right: 4,
            child: IgnorePointer(
              child: Text(
                hint,
                style: Theme.of(context).textTheme.labelSmall?.copyWith(
                      fontSize: 9,
                      height: 1.0,
                      color: color.withValues(alpha: 0.75),
                    ),
              ),
            ),
          ),
        ],
      );
    }
    return Semantics(
      button: true,
      child: Material(
        color: background ?? scheme.surfaceContainerHigh,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(_radius),
          side: border ?? BorderSide.none,
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          canRequestFocus: false, // the terminal keeps it, and its keyboard
          onTap: onTap,
          onLongPress: onLongPress == null ? null : () => _longPress(onLongPress),
          child: content,
        ),
      ),
    );
  }

  Widget _standardKey(
    String label,
    VoidCallback onTap, {
    VoidCallback? onLongPress,
    String? hint,
  }) {
    final scheme = Theme.of(context).colorScheme;
    return _key(
      Text(label),
      () => _press(onTap),
      onLongPress: onLongPress,
      hint: hint,
      background: scheme.surfaceContainerHigh,
      foreground: scheme.onSurface,
      border: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.35)),
    );
  }

  /// Acts as the finger lands, then again every 60 ms once held for 300 ms.
  Widget _arrow(IconData icon, String label, TerminalKey key) {
    final scheme = Theme.of(context).colorScheme;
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
        child: _key(
          Icon(icon),
          () {},
          background: scheme.secondaryContainer,
          foreground: scheme.onSecondaryContainer,
        ),
      ),
    );
  }

  Widget _modifier(
    String label, {
    required bool active,
    required bool locked,
    required VoidCallback onTap,
  }) {
    final scheme = Theme.of(context).colorScheme;
    return Semantics(
      toggled: active,
      child: _key(
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(label),
            if (locked) ...[
              const SizedBox(width: 2),
              Icon(Icons.lock, size: 12, semanticLabel: context.l10n.commonLocked),
            ],
          ],
        ),
        () => _press(onTap),
        background: active ? scheme.primary : scheme.surfaceContainerHigh,
        foreground: active ? scheme.onPrimary : scheme.onSurface,
        border: active ? null : BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.35)),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final w = widget;
    final scheme = Theme.of(context).colorScheme;
    final height = w.compact ? 34.0 : 38.0;

    final esc = _standardKey('Esc', () => w.onKey(TerminalKey.escape));
    final tab = _standardKey(
      'Tab',
      () => w.onKey(TerminalKey.tab),
      onLongPress: () => w.onKey(TerminalKey.tab, shift: true),
      hint: '⇧',
    );
    final ctrl = _modifier('Ctrl', active: w.ctrl, locked: w.ctrlLocked, onTap: w.onCtrl);
    final interrupt = _key(
      const Text('^C'),
      () => _press(() => w.onText('\x03')),
      onLongPress: () => w.onText('\x04'),
      hint: '^D',
      background: scheme.errorContainer.withValues(alpha: 0.6),
      foreground: scheme.onErrorContainer,
    );
    final left = _arrow(Icons.arrow_back, context.l10n.commonLeft, TerminalKey.arrowLeft);
    final down = _arrow(Icons.arrow_downward, context.l10n.commonDown, TerminalKey.arrowDown);
    final up = _arrow(Icons.arrow_upward, context.l10n.commonUp, TerminalKey.arrowUp);
    final right = _arrow(Icons.arrow_forward, context.l10n.commonRight, TerminalKey.arrowRight);

    return SizedBox(
      height: height,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: _gap,
        children: [
          for (final key in [esc, tab, ctrl, interrupt, left, down, up, right]) Expanded(child: key),
        ],
      ),
    );
  }
}
