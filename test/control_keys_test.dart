import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_mobile/changelog.dart';
import 'package:herdr_mobile/models/session.dart';
import 'package:herdr_mobile/services/herdr_client.dart';
import 'package:herdr_mobile/ui/screens/terminal_screen.dart';
import 'package:herdr_mobile/ui/widgets/keyboard_accessory_bar.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xterm/xterm.dart';

void main() {
  final sent = <String>[];

  Future<void> bar(
    WidgetTester tester,
    double width, {
    Widget? leave,
    bool shift = false,
    bool shiftLocked = false,
    VoidCallback? onShift,
    bool compact = false,
  }) async {
    sent.clear();
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Center(
          child: SizedBox(
            width: width,
            child: KeyboardAccessoryBar(
              ctrl: false,
              onCtrl: () => sent.add('ctrl'),
              shift: shift,
              shiftLocked: shiftLocked,
              onShift: onShift ?? () => sent.add('shift'),
              compact: compact,
              onKey: (key, {shift = false}) => sent.add('${shift ? 'shift ' : ''}${key.name}'),
              onText: sent.add,
              leave: leave,
              keyboard: const Icon(Icons.keyboard_outlined),
            ),
          ),
        ),
      ),
    ));
  }

  testWidgets('Every key is in sight on a narrow phone, Enter included, and sends its own', (tester) async {
    await bar(tester, 312);
    for (final key in ['Esc', 'Tab', '⇧ Tab', 'Ctrl', 'Shift', '^C']) {
      await tester.tap(find.text(key));
    }
    await tester.tap(find.byIcon(Icons.keyboard_return));
    expect(sent, ['escape', 'tab', 'shift tab', 'ctrl', 'shift', '\x03', 'enter']);
    expect(find.byType(Scrollable), findsNothing);
    for (final e in find.byType(InkWell).evaluate()) {
      expect(e.size!.width, greaterThanOrEqualTo(48));
      expect(e.size!.height, 48);
    }
    // The arrows are an inverted T, with Enter over the right one.
    Offset at(IconData icon) => tester.getCenter(find.byIcon(icon));
    expect(at(Icons.arrow_upward).dx, at(Icons.arrow_downward).dx);
    expect(at(Icons.arrow_upward).dy, lessThan(at(Icons.arrow_downward).dy));
    expect(at(Icons.arrow_back).dy, at(Icons.arrow_downward).dy);
    expect(at(Icons.keyboard_return).dx, at(Icons.arrow_forward).dx);

    // Secondary actions on long-press.
    sent.clear();
    await tester.longPress(find.text('^C'));
    await tester.longPress(find.byIcon(Icons.keyboard_return));
    await tester.longPress(find.text('Tab'));
    expect(sent, ['\x04', 'shift enter', 'shift tab']);
  });

  testWidgets('What leaves the keys takes the place of Shift+Tab, and a wide bar is one row', (tester) async {
    await bar(tester, 780, leave: const Text('box'));
    expect(find.text('Shift'), findsOneWidget);
    expect(find.text('⇧ Tab'), findsNothing);
    expect(tester.getSize(find.byType(KeyboardAccessoryBar)).height, 48);
    expect(tester.getCenter(find.text('box')).dy, tester.getCenter(find.text('Esc')).dy);

    await bar(tester, 780, leave: const Text('box'), compact: true);
    expect(tester.getSize(find.byType(KeyboardAccessoryBar)).height, 40);

    await bar(tester, 312, compact: true);
    expect(tester.getSize(find.byType(KeyboardAccessoryBar)).height, 84);
  });

  testWidgets('An arrow acts on touch-down and repeats while held; the last one held wins', (tester) async {
    await bar(tester, 352);
    final up = await tester.startGesture(tester.getCenter(find.byIcon(Icons.arrow_upward)));
    expect(sent, ['arrowUp']);
    await tester.pump(const Duration(milliseconds: 290));
    expect(sent, ['arrowUp']);
    await tester.pump(const Duration(milliseconds: 10));
    await tester.pump(const Duration(milliseconds: 60));
    await tester.pump(const Duration(milliseconds: 60));
    expect(sent, ['arrowUp', 'arrowUp', 'arrowUp']);

    final down = await tester.startGesture(tester.getCenter(find.byIcon(Icons.arrow_downward)));
    sent.clear();
    await up.up(); // no longer the one that repeats
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 60));
    expect(sent, ['arrowDown']);
    await down.up();
    await tester.pump(const Duration(seconds: 1));
    expect(sent, ['arrowDown']);
  });

  testWidgets('An arrow can be pressed by a screen reader', (tester) async {
    final handle = tester.ensureSemantics();
    await bar(tester, 352);
    tester.semantics.tap(find.semantics.byLabel('Up'));
    expect(sent, ['arrowUp']);
    handle.dispose();
  });

  testWidgets('Ctrl arms for one key and opens the keyboard; a double tap locks it', (tester) async {
    SharedPreferences.setMockInitialValues({'last_seen_changelog': changelog.first.$1});
    final client = HerdrClientService()
      ..setMachines(['m1'], [])
      ..setSnapshotForTesting(SessionSnapshot.fromJson({
        'workspaces': [
          {'workspace_id': 'w1', 'number': 1, 'label': 'w', 'focused': true, 'active_tab_id': 'w1:t1'},
        ],
        'tabs': [
          {'tab_id': 'w1:t1', 'workspace_id': 'w1', 'number': 1, 'label': 'Tab 1'},
        ],
        'panes': [
          {'pane_id': 'w1:p1', 'workspace_id': 'w1', 'tab_id': 'w1:t1', 'focused': true},
        ],
        'agents': [],
      }))
      ..selectPane('w1:p1');
    await tester.pumpWidget(MaterialApp(home: TerminalScreen(client: client)));
    // On a computer, as here, the terminal starts focused; a touch puts its keyboard away, as on a phone.
    await tester.tap(find.byType(TerminalView));
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.testTextInput.isVisible, isFalse);
    await tester.tap(find.byTooltip('Control keys'));
    await tester.pump();
    KeyboardAccessoryBar keys() => tester.widget(find.byType(KeyboardAccessoryBar));
    final terminal = tester.widget<TerminalView>(find.byType(TerminalView)).terminal;

    // Used by an arrow before a second tap could come: the keyboard stays away.
    await tester.tap(find.text('Ctrl'));
    await tester.pump(const Duration(milliseconds: 50));
    expect(keys().ctrl, isTrue);
    await tester.tap(find.byIcon(Icons.arrow_upward));
    await tester.pump(const Duration(milliseconds: 400));
    expect(keys().ctrl, isFalse);
    expect(tester.testTextInput.isVisible, isFalse);

    await tester.tap(find.text('Ctrl'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.testTextInput.isVisible, isTrue);
    terminal.onOutput!('r');
    await tester.pump();
    expect(keys().ctrl, isFalse);

    await tester.tap(find.text('Ctrl'));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tap(find.text('Ctrl'));
    await tester.pump();
    expect(keys().ctrlLocked, isTrue);
    terminal.onOutput!('r');
    await tester.pump();
    expect(keys().ctrl, isTrue);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.text('Ctrl'));
    await tester.pump();
    expect((keys().ctrl, keys().ctrlLocked), (false, false));

    // Enter confirms, as the keyboard's own.
    final typed = <String>[];
    terminal.onOutput = typed.add;
    await tester.tap(find.byIcon(Icons.keyboard_return));
    expect(typed, ['\r']);

    // Shift arms without opening the keyboard; Shift+Enter sends ESC+CR and disarms.
    await tester.tap(find.byType(TerminalView));
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.testTextInput.isVisible, isFalse);
    typed.clear();
    await tester.tap(find.text('Shift'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(keys().shift, isTrue);
    expect(tester.testTextInput.isVisible, isFalse);
    await tester.tap(find.byIcon(Icons.keyboard_return));
    await tester.pump();
    expect(typed, ['\x1b\r']);
    expect(keys().shift, isFalse);

    // Double tap locks Shift; Tab sends backtab and keeps Shift armed; tapping Shift releases it.
    typed.clear();
    await tester.tap(find.text('Shift'));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tap(find.text('Shift'));
    await tester.pump();
    expect(keys().shiftLocked, isTrue);
    await tester.tap(find.text('Tab'));
    await tester.pump();
    expect(typed, ['\x1b[Z']);
    expect(keys().shift, isTrue);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.text('Shift'));
    await tester.pump();
    expect((keys().shift, keys().shiftLocked), (false, false));

    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('Tapping Shift cancels a pending Ctrl double-tap timer', (tester) async {
    SharedPreferences.setMockInitialValues({'last_seen_changelog': changelog.first.$1});
    final client = HerdrClientService()
      ..setMachines(['m1'], [])
      ..setSnapshotForTesting(SessionSnapshot.fromJson({
        'workspaces': [
          {'workspace_id': 'w1', 'number': 1, 'label': 'w', 'focused': true, 'active_tab_id': 'w1:t1'},
        ],
        'tabs': [
          {'tab_id': 'w1:t1', 'workspace_id': 'w1', 'number': 1, 'label': 'Tab 1'},
        ],
        'panes': [
          {'pane_id': 'w1:p1', 'workspace_id': 'w1', 'tab_id': 'w1:t1', 'focused': true},
        ],
        'agents': [],
      }))
      ..selectPane('w1:p1');
    await tester.pumpWidget(MaterialApp(home: TerminalScreen(client: client)));
    await tester.tap(find.byType(TerminalView));
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.testTextInput.isVisible, isFalse);
    await tester.tap(find.byTooltip('Control keys'));
    await tester.pump();
    KeyboardAccessoryBar keys() => tester.widget(find.byType(KeyboardAccessoryBar));

    await tester.tap(find.text('Ctrl'));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tap(find.text('Shift'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(keys().ctrl, isTrue);
    expect(keys().shift, isTrue);
    expect(tester.testTextInput.isVisible, isFalse);

    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('KeyboardAccessoryBar stays two rows across compact toggle at intermediate width', (tester) async {
    // Between 12 * (40 + 4) = 528 and 12 * (48 + 4) = 624.
    await bar(tester, 560, compact: false);
    expect(tester.getSize(find.byType(KeyboardAccessoryBar)).height, 100);
    await bar(tester, 560, compact: true);
    expect(tester.getSize(find.byType(KeyboardAccessoryBar)).height, 84);
  });
}
