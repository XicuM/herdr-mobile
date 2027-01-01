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
              compact: compact,
              onKey: (key, {shift = false}) => sent.add('${shift ? 'shift ' : ''}${key.name}'),
              onText: sent.add,
            ),
          ),
        ),
      ),
    ));
  }

  testWidgets('All 8 control keys fit in one row and send their own', (tester) async {
    await bar(tester, 360);
    for (final key in ['Esc', 'Tab', 'Ctrl', '^C']) {
      await tester.tap(find.text(key));
    }
    expect(sent, ['escape', 'tab', 'ctrl', '\x03']);
    expect(find.byType(Scrollable), findsNothing);
    expect(tester.getSize(find.byType(KeyboardAccessoryBar)).height, 38);

    // Every key sits on the same horizontal row, with arrows ordered left, down, up, right.
    final rowY = tester.getCenter(find.text('Esc')).dy;
    for (final icon in [Icons.arrow_back, Icons.arrow_downward, Icons.arrow_upward, Icons.arrow_forward]) {
      expect(tester.getCenter(find.byIcon(icon)).dy, rowY);
    }
    expect(tester.getCenter(find.byIcon(Icons.arrow_back)).dx, lessThan(tester.getCenter(find.byIcon(Icons.arrow_downward)).dx));
    expect(tester.getCenter(find.byIcon(Icons.arrow_downward)).dx, lessThan(tester.getCenter(find.byIcon(Icons.arrow_upward)).dx));
    expect(tester.getCenter(find.byIcon(Icons.arrow_upward)).dx, lessThan(tester.getCenter(find.byIcon(Icons.arrow_forward)).dx));

    // Secondary actions on long-press.
    sent.clear();
    await tester.longPress(find.text('^C'));
    await tester.longPress(find.text('Tab'));
    expect(sent, ['\x04', 'shift tab']);

    await bar(tester, 360, compact: true);
    expect(tester.getSize(find.byType(KeyboardAccessoryBar)).height, 34);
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
    expect(find.byType(KeyboardAccessoryBar), findsOneWidget);
    expect(find.byType(TextField), findsOneWidget);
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

    await tester.pump(const Duration(seconds: 1));
  });
}
