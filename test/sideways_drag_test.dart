import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xterm/xterm.dart';

void main() {
  late List<String> sent;
  late Terminal terminal;

  Future<(Offset, double)> show(WidgetTester tester, String modes) async {
    sent = [];
    terminal = Terminal(onOutput: sent.add);
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: TerminalView(terminal, simulateScroll: false))));
    terminal.write(modes);
    await tester.pumpAndSettle();
    sent.clear();
    final render = tester.state<TerminalViewState>(find.byType(TerminalView)).renderTerminal;
    final cell = render.cellSize;
    // The middle of the cell at column 20, row 5 (21, 6 as reported).
    return (render.localToGlobal(Offset(cell.width * 20.5, cell.height * 5.5)), cell.width);
  }

  const claude = '\x1b[?1049h\x1b[?1000h\x1b[?1006h'; // full screen, taking the mouse

  Future<void> drag(WidgetTester tester, Offset from, double dx,
      {PointerDeviceKind kind = PointerDeviceKind.touch}) async {
    final finger = await tester.startGesture(from, kind: kind);
    await finger.moveBy(Offset(dx.sign * 40, 0)); // past the slop
    sent.clear();
    await finger.moveBy(Offset(dx, 0));
    await finger.up();
    await tester.pumpAndSettle();
  }

  testWidgets('a sideways drag is a wheel tick per cell, where it started', (tester) async {
    final (at, width) = await show(tester, claude);
    await drag(tester, at, -width * 3.01);
    expect(sent.length, inInclusiveRange(3, 4));
    expect(sent.toSet(), {'\x1b[<67;21;6M'});
    await drag(tester, at, width * 3.01);
    expect(sent.length, inInclusiveRange(3, 4));
    expect(sent.toSet(), {'\x1b[<66;21;6M'});
  });

  testWidgets('a vertical drag still scrolls only vertically', (tester) async {
    final (at, _) = await show(tester, claude);
    await tester.dragFrom(at, const Offset(6, 200));
    await tester.pumpAndSettle();
    expect(sent.toSet(), {'\x1b[<64;21;6M'});
  });

  testWidgets('nothing is sent to a program without the mouse, or at a shell', (tester) async {
    for (final modes in ['\x1b[?1049h', '\x1b[?1000h\x1b[?1006h']) {
      final (at, width) = await show(tester, modes);
      await drag(tester, at, -width * 5);
      expect(sent, isEmpty);
    }
  });

  testWidgets('a pinch or a mouse drag does not scroll sideways', (tester) async {
    final (at, width) = await show(tester, claude);
    final one = await tester.startGesture(at);
    final two = await tester.startGesture(at + const Offset(100, 0));
    for (var i = 0; i < 5; i++) {
      await one.moveBy(const Offset(-20, 0));
      await two.moveBy(const Offset(20, 0));
    }
    await two.up();
    await one.moveBy(const Offset(-40, 0)); // the finger left after it
    await one.up();
    await tester.pumpAndSettle();
    expect(sent.where((s) => s.contains('<66') || s.contains('<67')), isEmpty);
    await drag(tester, at, -width * 5, kind: PointerDeviceKind.mouse);
    expect(sent.where((s) => s.contains('<66') || s.contains('<67')), isEmpty);
  });
}
