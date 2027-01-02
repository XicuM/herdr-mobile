import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;
import 'dart:io';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_mobile/models/session.dart';
import 'package:herdr_mobile/models/agent_status.dart';
import 'package:herdr_mobile/models/transcript.dart';
import 'package:herdr_mobile/services/attached_image.dart';
import 'package:herdr_mobile/services/harness_models.dart';
import 'package:herdr_mobile/services/hc.dart';
import 'package:herdr_mobile/services/herdr_client.dart';
import 'package:herdr_mobile/ui/screens/agents_home_screen.dart';
import 'package:herdr_mobile/changelog.dart';
import 'package:herdr_mobile/main.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:herdr_mobile/ui/screens/settings_screen.dart';
import 'package:herdr_mobile/ui/screens/space_info_screen.dart';
import 'package:herdr_mobile/ui/screens/terminal_screen.dart';
import 'package:herdr_mobile/ui/widgets/agent_avatar.dart';
import 'package:herdr_mobile/ui/widgets/chat_view.dart';
import 'package:herdr_mobile/ui/widgets/machines.dart';
import 'package:herdr_mobile/ui/widgets/workspaces.dart';
import 'package:xterm/xterm.dart';

// The desktop's synthesized Control keydown, as Omarchy's SUPER+C delivers it: no Control key was
// pressed, so the embedder makes the key event itself.
Future<void> sendSynthesizedControl(WidgetTester tester) async {
  // The deprecated key-data entry point is the only way to hand the framework a synthesized
  // event, as the engine's embedder does for a modifier the desktop put down.
  // ignore: deprecated_member_use
  ServicesBinding.instance.keyEventManager.handleKeyData(ui.KeyData(
    timeStamp: Duration.zero,
    type: ui.KeyEventType.down,
    logical: LogicalKeyboardKey.controlLeft.keyId,
    physical: PhysicalKeyboardKey.controlLeft.usbHidUsage,
    character: null,
    synthesized: true,
  ));
  await tester.pump();
}

void main() {
  group('Herdr Mobile Models Test', () {
    test('SessionSnapshot parses correctly from JSON', () {
      final json = {
        'version': '0.9.3',
        'protocol': 22,
        'focused_workspace_id': 'w1',
        'focused_tab_id': 'w1:t1',
        'focused_pane_id': 'w1:p1',
        'workspaces': [
          {
            'workspace_id': 'w1',
            'number': 1,
            'label': '~',
            'focused': true,
            'pane_count': 1,
            'tab_count': 1,
            'active_tab_id': 'w1:t1',
            'agent_status': 'unknown',
          }
        ],
        'tabs': [
          {
            'tab_id': 'w1:t1',
            'workspace_id': 'w1',
            'number': 1,
            'label': '1',
            'focused': true,
            'pane_count': 1,
            'agent_status': 'unknown',
          }
        ],
        'panes': [
          {
            'pane_id': 'w1:p1',
            'terminal_id': 'term_1',
            'workspace_id': 'w1',
            'tab_id': 'w1:t1',
            'focused': true,
            'cwd': '/home/xicu',
            'terminal_title': 'xicu@raspi: ~',
            'agent_status': 'working',
          }
        ],
        'agents': [
          {
            'name': 'indexer',
            'pane_id': 'w1:p1',
            'agent_status': 'working',
          }
        ],
      };

      final snapshot = SessionSnapshot.fromJson(json);
      expect(snapshot.workspaces.length, equals(1));
      expect(snapshot.panes.length, equals(1));
      expect(snapshot.panes.first.id, equals('w1:p1'));
      expect(snapshot.agents.first.name, equals('indexer'));
      expect(snapshot.agents.first.status, equals('working'));
    });

    test('AgentStatus enum mapping works', () {
      expect(AgentStatus.fromString('blocked'), equals(AgentStatus.blocked));
      expect(AgentStatus.fromString('working'), equals(AgentStatus.working));
      expect(AgentStatus.fromString('done'), equals(AgentStatus.done));
      expect(AgentStatus.done.label, equals('Done'));
      expect(AgentStatus.fromString('idle'), equals(AgentStatus.idle));
      expect(AgentStatus.fromString('random'), equals(AgentStatus.unknown));
    });

    test('HerdrClientService disconnect and connect state', () {
      SharedPreferences.setMockInitialValues({});
      final client = HerdrClientService();
      client.setMachines(['100.1.2.3:7788', '100.1.2.4:7788'], []);
      expect(client.isDisconnected, isFalse);

      client.disconnect();
      expect(client.isDisconnected, isTrue);
      expect(client.connected, isFalse);

      client.connect();
      expect(client.isDisconnected, isFalse);
    });

    // backend: tab "api" split into p1 (coder, blocked) and p2 (helper, working), tab "db" (p3, blocked).
    // frontend: one tab (p4, ui, blocked).
    SessionSnapshot twoWorkspaces() {
      Map<String, dynamic> ws(String id, String label, int tabs, String active) => {
            'workspace_id': id,
            'number': 1,
            'label': label,
            'focused': false,
            'pane_count': 1,
            'tab_count': tabs,
            'active_tab_id': active,
            'agent_status': 'blocked',
            'git_branch': '$label-branch',
          };
      Map<String, dynamic> tab(String id, String ws, int n, String label) => {
            'tab_id': id,
            'workspace_id': ws,
            'number': n,
            'label': label,
            'focused': false,
            'pane_count': 1,
            'agent_status': 'blocked',
          };
      // Like herdr: only one pane in the whole session is focused.
      Map<String, dynamic> pane(String id, String ws, String tab, String status) => {
            'pane_id': id,
            'workspace_id': ws,
            'tab_id': tab,
            'focused': id == 'w1:p1',
            'cwd': '/',
            'agent_status': status,
          };
      return SessionSnapshot.fromJson({
        'workspaces': [ws('w1', 'backend', 2, 'w1:t1'), ws('w2', 'frontend', 1, 'w2:t1')],
        'tabs': [tab('w1:t1', 'w1', 1, 'api'), tab('w1:t2', 'w1', 2, 'db'), tab('w2:t1', 'w2', 1, '')],
        'panes': [
          pane('w1:p1', 'w1', 'w1:t1', 'blocked'),
          pane('w1:p2', 'w1', 'w1:t1', 'working'),
          pane('w1:p3', 'w1', 'w1:t2', 'blocked'),
          pane('w2:p4', 'w2', 'w2:t1', 'blocked'),
        ],
        'agents': [
          {'name': 'helper', 'pane_id': 'w1:p2', 'status': 'working'},
          {'name': 'coder', 'pane_id': 'w1:p1', 'status': 'blocked'},
          {'name': 'ui', 'pane_id': 'w2:p4', 'status': 'blocked'},
        ],
      });
    }

    test('What is closed hides at once, comes back on Undo, and is closed otherwise', () async {
      SharedPreferences.setMockInitialValues({});
      const m = '100.1.2.3:7788';
      final client = HerdrClientService()
        ..setMachines([m], [])
        ..switchMachine(m)
        ..setSnapshotForTesting(twoWorkspaces())
        ..selectPane('w1:p1');

      // A tab: its panes and agents go with it, and the selection moves to the next tab.
      final undo = Completer<bool>();
      var closed = false;
      final done = client.closeUnlessUndone(['$m/w1:t1'], undo.future, () async => closed = true);
      expect(client.snapshot!.tabs.map((t) => t.id), isNot(contains('w1:t1')));
      expect(client.snapshot!.agents.map((a) => a.paneId), ['w2:p4']);
      expect(client.selectedPane?.tabId, 'w1:t2');
      undo.complete(true);
      await done;
      expect(closed, isFalse);
      expect(client.snapshot!.tabs.map((t) => t.id), contains('w1:t1'));

      // A space's last tab, or its last tab's last pane: the space goes with it, as the Herdr app closes it.
      for (final key in ['$m/w2:t1', '$m/w2:p4']) {
        final undo = Completer<bool>();
        final done = client.closeUnlessUndone([key], undo.future, () async {});
        expect(client.snapshot!.workspaces.map((w) => w.id), ['w1'], reason: key);
        expect(client.snapshot!.tabs.map((t) => t.id), isNot(contains('w2:t1')), reason: key);
        undo.complete(true);
        await done;
        expect(client.snapshot!.workspaces.map((w) => w.id), ['w1', 'w2'], reason: key);
      }

      // A workspace, not undone: closed, then shown as herdr has it.
      await client.closeUnlessUndone(['$m/w2'], Future.value(false), () async => closed = true);
      expect(closed, isTrue);
    });

    testWidgets('Tabs that overflow the top bar are reached by sliding the strip', (tester) async {
      SharedPreferences.setMockInitialValues({'last_seen_changelog': changelog.first.$1});
      final client = HerdrClientService()
        ..setMachines(['100.1.2.3:7788'], [])
        ..setSnapshotForTesting(SessionSnapshot.fromJson({
          'workspaces': [
            {'workspace_id': 'w1', 'label': 'backend', 'active_tab_id': 'w1:t0'}
          ],
          'tabs': [
            for (var n = 0; n < 12; n++) {'tab_id': 'w1:t$n', 'workspace_id': 'w1', 'number': n + 1, 'label': 'tab$n'}
          ],
          'panes': [
            for (var n = 0; n < 12; n++)
              {'pane_id': 'w1:p$n', 'workspace_id': 'w1', 'tab_id': 'w1:t$n', 'focused': n == 0}
          ],
        }))
        ..selectPane('w1:p0');
      await tester.pumpWidget(MaterialApp(home: TerminalScreen(client: client)));
      await tester.pump(const Duration(seconds: 1));

      final last = find.text('tab11').hitTestable();
      expect(last, findsNothing); // off the edge
      await tester.drag(find.text('tab1'), const Offset(-2000, 0));
      await tester.pump(const Duration(seconds: 1));
      await tester.tap(last);
      await tester.pump();
      expect(client.selectedPane?.tabId, 'w1:t11');
    });

    testWidgets('Only the tab of a monitoring agent has the monitoring spinner', (tester) async {
      SharedPreferences.setMockInitialValues({'last_seen_changelog': changelog.first.$1});
      const statuses = ['monitoring', 'idle', 'working', 'done'];
      final client = HerdrClientService()
        ..setMachines(['100.1.2.3:7788'], [])
        ..setSnapshotForTesting(SessionSnapshot.fromJson({
          'workspaces': [
            {'workspace_id': 'w1', 'label': 'backend', 'active_tab_id': 'w1:idle'}
          ],
          'tabs': [
            for (final s in statuses) {'tab_id': 'w1:$s', 'workspace_id': 'w1', 'label': s}
          ],
          'panes': [
            for (final s in statuses)
              {'pane_id': 'p:$s', 'workspace_id': 'w1', 'tab_id': 'w1:$s', 'agent_status': s, 'focused': s == 'idle'}
          ],
        }))
        ..setConnectedForTesting('100.1.2.3:7788', true)
        ..selectPane('p:idle');
      await tester.pumpWidget(MaterialApp(home: TerminalScreen(client: client)));
      await tester.pump(const Duration(seconds: 1));

      final ring = find.byKey(const ValueKey('monitoring-ring'));
      expect(ring, findsOneWidget);
      expect(tester.getSize(ring), const Size.square(24));
      expect(find.descendant(of: ring, matching: find.byType(CircularProgressIndicator)), findsOneWidget);
      final chip = find.ancestor(of: find.text('monitoring'), matching: find.byType(InkWell)).first;
      expect(find.descendant(of: chip, matching: ring), findsOneWidget);
    });

    testWidgets('AppBar shows machine name before git summary when multiple machines are configured', (tester) async {
      SharedPreferences.setMockInitialValues({'last_seen_changelog': changelog.first.$1});
      final client = HerdrClientService()
        ..setMachines(['m1', 'm2'], ['m1=vps', 'm2=laptop'])
        ..setSnapshotForTesting(
          SessionSnapshot(
            workspaces: [
              WorkspaceModel(
                id: 'w1',
                number: 1,
                label: 'backend',
                agentStatus: 'idle',
                git: (
                  top: '/home/u/backend',
                  repo: '/home/u/backend/.git',
                  name: 'backend',
                  branch: 'main',
                  ahead: 0,
                  behind: 0,
                  linked: false,
                  changed: 0,
                ),
              ),
            ],
            tabs: [
              TabModel(id: 'w1:t1', workspaceId: 'w1', number: 1, label: 'claude', agentStatus: 'idle'),
            ],
            panes: [
              PaneModel(
                id: 'p1',
                workspaceId: 'w1',
                tabId: 'w1:t1',
                agentStatus: 'idle',
                focused: true,
                terminalTitle: '',
              ),
            ],
            agents: const [],
          ),
        )
        ..setConnectedForTesting('m1', true)
        ..selectPane('p1');
      await tester.pumpWidget(MaterialApp(home: TerminalScreen(client: client)));
      await tester.pump();

      final appBar = find.byType(AppBar);
      expect(
        find.descendant(of: appBar, matching: find.text('vps · main', findRichText: true)),
        findsOneWidget,
      );
    });

    testWidgets('AppBar shows machine name alone without git info or workspace when multiple machines are configured',
        (tester) async {
      SharedPreferences.setMockInitialValues({'last_seen_changelog': changelog.first.$1});
      final client = HerdrClientService()
        ..setMachines(['m1', 'm2'], ['m1=vps', 'm2=laptop'])
        ..setSnapshotForTesting(
          SessionSnapshot(
            workspaces: [
              WorkspaceModel(id: 'w1', number: 1, label: 'notes', agentStatus: 'idle'),
            ],
            tabs: [
              TabModel(id: 'w1:t1', workspaceId: 'w1', number: 1, label: 'shell', agentStatus: 'idle'),
            ],
            panes: [
              PaneModel(
                id: 'p1',
                workspaceId: 'w1',
                tabId: 'w1:t1',
                agentStatus: 'idle',
                focused: true,
                terminalTitle: '',
              ),
              PaneModel(
                id: 'p2',
                workspaceId: '',
                tabId: '',
                agentStatus: 'idle',
                focused: false,
                terminalTitle: 'sub-agent',
              ),
            ],
            agents: const [],
          ),
        )
        ..setConnectedForTesting('m1', true)
        ..selectPane('p1');
      await tester.pumpWidget(MaterialApp(home: TerminalScreen(client: client)));
      await tester.pump();

      final appBar = find.byType(AppBar);
      expect(
        find.descendant(of: appBar, matching: find.text('vps', findRichText: true)),
        findsOneWidget,
      );

      client.selectPane('p2');
      await tester.pump();
      expect(
        find.descendant(of: appBar, matching: find.text('vps', findRichText: true)),
        findsOneWidget,
      );
    });

    testWidgets('AppBar omits machine name when only one machine is configured', (tester) async {
      SharedPreferences.setMockInitialValues({'last_seen_changelog': changelog.first.$1});
      final client = HerdrClientService()
        ..setMachines(['m1'], ['m1=vps'])
        ..setSnapshotForTesting(
          SessionSnapshot(
            workspaces: [
              WorkspaceModel(
                id: 'w1',
                number: 1,
                label: 'backend',
                agentStatus: 'idle',
                git: (
                  top: '/home/u/backend',
                  repo: '/home/u/backend/.git',
                  name: 'backend',
                  branch: 'main',
                  ahead: 0,
                  behind: 0,
                  linked: false,
                  changed: 0,
                ),
              ),
            ],
            tabs: [
              TabModel(id: 'w1:t1', workspaceId: 'w1', number: 1, label: 'claude', agentStatus: 'idle'),
            ],
            panes: [
              PaneModel(
                id: 'p1',
                workspaceId: 'w1',
                tabId: 'w1:t1',
                agentStatus: 'idle',
                focused: true,
                terminalTitle: '',
              ),
            ],
            agents: const [],
          ),
        )
        ..setConnectedForTesting('m1', true)
        ..selectPane('p1');
      await tester.pumpWidget(MaterialApp(home: TerminalScreen(client: client)));
      await tester.pump();

      final appBar = find.byType(AppBar);
      expect(
        find.descendant(of: appBar, matching: find.textContaining('vps', findRichText: true)),
        findsNothing,
      );
      expect(
        find.descendant(of: appBar, matching: find.text('main', findRichText: true)),
        findsOneWidget,
      );
    });

    testWidgets('A tap on the terminal never shows the control keys nor the keyboard', (tester) async {
      SharedPreferences.setMockInitialValues({'last_seen_changelog': changelog.first.$1});
      final client = HerdrClientService()
        ..setMachines(['100.1.2.3:7788'], [])
        ..setSnapshotForTesting(twoWorkspaces())
        ..selectPane('w1:p1');
      await tester.pumpWidget(MaterialApp(home: TerminalScreen(client: client)));
      tester.widget<TerminalView>(find.byType(TerminalView)).terminal.write('\r\n\r\nhello world');
      await tester.pump();
      final terminal = find.byType(TerminalView);
      final hello = tester.getTopLeft(terminal) + const Offset(10, 40);

      // Held down past the tap-down that xterm opens it on, and on to a long-press: no keyboard, and the
      // message box stays. (A test's keyboard takes no room, so it counts as put away, as by back.)
      final press = await tester.startGesture(hello);
      await tester.pump(const Duration(milliseconds: 200));
      expect(tester.testTextInput.isVisible, isFalse);
      await tester.pump(const Duration(milliseconds: 600));
      await press.up(timeStamp: const Duration(milliseconds: 800)); // a test's events are otherwise all at 0
      await tester.pump();
      expect(tester.testTextInput.isVisible, isFalse);
      expect(find.byType(TextField), findsOneWidget);
      expect(find.text('Copy'), findsOneWidget);
      await tester.tap(terminal); // clears the long-press's selection, and only that
      await tester.pump(const Duration(milliseconds: 400));
      expect(tester.testTextInput.isVisible, isFalse);

      // A tap sends a click to the pane but leaves the unified bar alone, and never the keyboard.
      await tester.tap(terminal);
      await tester.pump();
      expect(tester.testTextInput.isVisible, isFalse);
      expect(find.text('Esc'), findsOneWidget);
      expect(find.text('Ctrl'), findsOneWidget);
      expect(find.byType(TextField), findsOneWidget);

      // A double-tap selects nothing.
      await tester.tapAt(hello);
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tapAt(hello);
      await tester.pump();
      expect(find.text('Copy'), findsNothing);
      await tester.pump(const Duration(seconds: 1)); // xterm's double-tap timer
    });

    testWidgets('Tapping an https link in the terminal opens it in the browser', (tester) async {
      SharedPreferences.setMockInitialValues({'last_seen_changelog': changelog.first.$1});
      String? openedUrl;
      final client = HerdrClientService()
        ..setMachines(['100.1.2.3:7788'], [])
        ..setSnapshotForTesting(twoWorkspaces())
        ..selectPane('w1:p1')
        ..onOpenUrl = (url) async => openedUrl = url;
      await tester.pumpWidget(MaterialApp(home: TerminalScreen(client: client)));
      tester.widget<TerminalView>(find.byType(TerminalView)).terminal.write('\r\n\r\nVisit https://herdr.dev for details');
      await tester.pump();
      final terminal = find.byType(TerminalView);
      // Row 2 has "Visit https://herdr.dev for details"
      final linkPos = tester.getTopLeft(terminal) + const Offset(120, 40);

      await tester.tapAt(linkPos);
      await tester.pump();
      expect(openedUrl, 'https://herdr.dev');
      await tester.pump(const Duration(seconds: 1)); // xterm's double-tap timer
    });

    for (final (name, output, row, col, url) in [
      ('an http address', 'at http://10.0.0.2:3000/a now', 0, 8, 'http://10.0.0.2:3000/a'),
      ('a link behind text', 'see \x1b]8;;https://herdr.dev/a;b\x1b\\\x1b[1mthe\x1b[0m docs\x1b]8;;\x1b\\ now', 0, 9, 'https://herdr.dev/a;b'),
      ('text after a link', 'see \x1b]8;;https://herdr.dev\x1b\\docs\x1b]8;;\x1b\\ now', 0, 10, null),
      ('a link to a file', '\x1b]8;;file:///etc/hosts\x1b\\hosts\x1b]8;;\x1b\\', 0, 2, null),
      ('an address after skipped cells', 'a\x1b[20Chttps://herdr.dev', 0, 36, 'https://herdr.dev'),
      ('a skipped cell', 'https://herdr.dev\x1b[20Cz', 0, 25, null),
      ('an address after wide characters', '日本語 https://herdr.dev', 0, 23, 'https://herdr.dev'),
      ("a wrapped, indented address's start", null, 0, 12, 'https://herdr.dev/WIDE/end'),
      ("a wrapped, indented address's end", null, 1, 3, 'https://herdr.dev/WIDE/end'),
    ]) {
      testWidgets('Tapping $name ${url == null ? 'opens nothing' : 'opens it in the browser'}', (tester) async {
        SharedPreferences.setMockInitialValues({'last_seen_changelog': changelog.first.$1});
        String? opened;
        final client = HerdrClientService()
          ..setMachines(['100.1.2.3:7788'], [])
          ..setSnapshotForTesting(twoWorkspaces())
          ..selectPane('w1:p1')
          ..onOpenUrl = (url) async => opened = url;
        await tester.pumpWidget(MaterialApp(home: TerminalScreen(client: client)));
        final view = find.byType(TerminalView);
        final terminal = tester.widget<TerminalView>(view).terminal;
        // Wrapped by the program itself, at the edge and indented, as Claude Code does.
        final wide = 'x' * (terminal.viewWidth - 'ab https://herdr.dev/'.length);
        terminal.write(output ?? 'ab https://herdr.dev/$wide\r\n  /end now');
        await tester.pump();
        final render = tester.state<TerminalViewState>(view).renderTerminal;
        await tester.tapAt(render.localToGlobal(render.getOffset(CellOffset(col, row)) + const Offset(2, 5)));
        await tester.pump();
        expect(opened, url?.replaceFirst('WIDE', wide));
        await tester.pump(const Duration(seconds: 1)); // xterm's double-tap timer
      });
    }

    test('Spaces get their colours as Herdr gives them: the least used, ~ none, a gone one dropped', () {
      SharedPreferences.setMockInitialValues({});
      const root = 'me@laptop';
      final client = HerdrClientService()..setMachines([root], []);
      Map layout(List<String> ids) => {
            'spaces': [for (final id in ids) {'id': id, 'name': id == 'home' ? '~' : id, 'tabs': []}]
          };
      client.resetForTesting(root, [], layout(['home', 's1', 's2', 's3', 's4', 's5', 's6', 's7']));
      String? of(String id) => client.spaceColorOf(root, id);
      expect([for (final id in ['s1', 's2', 's3', 's4', 's5', 's6']) of(id)], HerdrClientService.spacePalette);
      expect(of('s7'), 'ansi6');
      expect(of('home'), isNull);

      client.setSpaceColor(root, 's1', 'ansi1');
      client.resetForTesting(root, [], layout(['home', 's1', 's3', 's4', 's5', 's6', 's7', 's8']));
      expect(of('s1'), 'ansi1');
      expect(of('s2'), isNull);
      expect(of('s8'), 'ansi3'); // s2's, the one now unused
    });

    testWidgets("Tapping a terminal's address switches to it; a path that's no file is just a click", (tester) async {
      SharedPreferences.setMockInitialValues({'last_seen_changelog': changelog.first.$1});
      const root = 'me@laptop';
      final client = HerdrClientService()..setMachines([root], []);
      Map term(String address) => {'address': address, 'state': 'live', 'cwd': '/w', 'turn': 0};
      client
        ..resetForTesting(root, [term('t1'), term('t2')])
        ..selectPane('t1');
      expect(client.terminalAt(root, 't2'), (root, 't2'));
      expect(client.terminalAt(root, 't9'), isNull);
      await tester.pumpWidget(MaterialApp(home: TerminalScreen(client: client)));
      tester.widget<TerminalView>(find.byType(TerminalView)).terminal.write('see lib/x.dart:3 and t2');
      await tester.pump();
      final view = tester.state<TerminalViewState>(find.byType(TerminalView)).renderTerminal;
      final cell = view.cellSize;
      Offset at(int col) => view.localToGlobal(Offset(cell.width * (col + 0.5), cell.height / 2));

      // Not connected, the path reads as no file: it stays a click, and nothing opens.
      await tester.tapAt(at(6));
      await tester.pump(const Duration(seconds: 1));
      expect(find.byType(TerminalView), findsOneWidget);
      expect(client.selectedPaneId, 't1');

      await tester.tapAt(at(21));
      await tester.pump(const Duration(seconds: 1));
      expect(client.selectedPaneId, 't2');
    });

    testWidgets("A selection's handles adjust it, and Copy takes what they cover", (tester) async {
      SharedPreferences.setMockInitialValues({'last_seen_changelog': changelog.first.$1});
      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String;
        return null;
      });
      final client = HerdrClientService()
        ..setMachines(['100.1.2.3:7788'], [])
        ..setSnapshotForTesting(twoWorkspaces())
        ..selectPane('w1:p1');
      await tester.pumpWidget(MaterialApp(home: TerminalScreen(client: client)));
      tester.widget<TerminalView>(find.byType(TerminalView)).terminal.write('hello brave new world');
      await tester.pump();

      // Long-press "hello" (the first cells) to select it, then drag its end handle on past "brave".
      final view = tester.state<TerminalViewState>(find.byType(TerminalView)).renderTerminal;
      final cell = view.cellSize;
      await tester.longPressAt(view.localToGlobal(Offset(cell.width * 2, cell.height / 2)));
      await tester.pump(const Duration(milliseconds: 500));
      final handles = find.byWidgetPredicate((w) => w is GestureDetector && w.onPanUpdate != null);
      expect(handles, findsNWidgets(2));
      await tester.drag(handles.last, Offset(cell.width * 6, 0));
      await tester.pump();
      await tester.tap(find.text('Copy'));
      await tester.pump();
      expect(copied, 'hello brave');
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('Copying a soft-wrapped terminal line joins it without newlines or extra spaces', (tester) async {
      SharedPreferences.setMockInitialValues({'last_seen_changelog': changelog.first.$1});
      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String;
        return null;
      });
      final client = HerdrClientService()
        ..setMachines(['100.1.2.3:7788'], [])
        ..setSnapshotForTesting(twoWorkspaces())
        ..selectPane('w1:p1');
      await tester.pumpWidget(MaterialApp(home: TerminalScreen(client: client)));
      final term = tester.widget<TerminalView>(find.byType(TerminalView)).terminal;
      final width = term.viewWidth;
      final longPath = '/home/user/${'a' * width}file.png';
      term.write('cmd $longPath');
      await tester.pump();

      expect(term.buffer.lines[1].isWrapped, isTrue);

      final view = tester.state<TerminalViewState>(find.byType(TerminalView)).renderTerminal;
      final cell = view.cellSize;
      await tester.longPressAt(view.localToGlobal(Offset(cell.width, cell.height / 2)));
      await tester.pump(const Duration(milliseconds: 500));
      final handles = find.byWidgetPredicate((w) => w is GestureDetector && w.onPanUpdate != null);
      expect(handles, findsNWidgets(2));
      await tester.drag(handles.last, Offset(cell.width * width, cell.height));
      await tester.pump();
      await tester.tap(find.text('Copy'));
      await tester.pump();
      expect(copied, 'cmd $longPath');
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('A tab held and lifted shows its menu; held and dragged, none', (tester) async {
      SharedPreferences.setMockInitialValues({'last_seen_changelog': changelog.first.$1});
      final client = HerdrClientService()
        ..setMachines(['100.1.2.3:7788'], [])
        ..setSnapshotForTesting(twoWorkspaces())
        ..selectPane('w1:p1');
      await tester.pumpWidget(MaterialApp(home: TerminalScreen(client: client)));

      // The Connecting spinner never settles, so step past each animation instead.
      Future<void> settle() async {
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
      }

      final first = find.byType(ReorderableDelayedDragStartListener).first;
      expect(find.descendant(of: find.byType(ReorderableListView), matching: find.byIcon(Icons.more_vert)), findsNothing);
      // A chip per terminal: the split first tab's two, then the second tab's one. Each as wide as its title, and
      // only the current one has its ×, which closes just that pane in a split.
      expect(find.byType(ReorderableDelayedDragStartListener), findsNWidgets(3));
      expect(tester.getSize(first).width, lessThan(200));
      expect(find.byTooltip('Close pane'), findsOneWidget);
      expect(find.byTooltip('Close tab'), findsNothing);

      // Held and moved: a drag, no menu.
      final drag = await tester.startGesture(tester.getCenter(first));
      await tester.pump(kLongPressTimeout + const Duration(milliseconds: 50));
      await drag.moveBy(const Offset(20, 0));
      await tester.pump();
      await drag.up();
      await settle();
      expect(find.text('Close pane'), findsNothing);

      // Held still and lifted: the current pane's menu, which can't move its tab further left nor open it again.
      await tester.longPress(first);
      await settle();
      expect(find.text('Move left'), findsNothing);
      expect(find.text('Open pane'), findsNothing);
      expect(find.text('Move right'), findsOneWidget);
      expect(find.text('Close pane'), findsOneWidget);
    });

    testWidgets('A tab dragged past the last one moves to the end', (tester) async {
      SharedPreferences.setMockInitialValues({'last_seen_changelog': changelog.first.$1});
      final client = HerdrClientService()
        ..setMachines(['100.1.2.3:7788'], [])
        ..setSnapshotForTesting(twoWorkspaces())
        ..selectPane('w1:p1');
      await tester.pumpWidget(MaterialApp(home: TerminalScreen(client: client)));

      final drag = await tester.startGesture(tester.getCenter(find.byType(ReorderableDelayedDragStartListener).first));
      await tester.pump(kLongPressTimeout + const Duration(milliseconds: 50));
      for (var i = 0; i < 10; i++) {
        await drag.moveBy(const Offset(40, 0));
        await tester.pump(const Duration(milliseconds: 50));
      }
      await drag.up();
      // The drop settles into its slot before the move is made.
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect([for (final t in client.snapshot!.tabs) t.id], ['w1:t2', 'w1:t1', 'w2:t1']);
    });

    testWidgets('The top bar shows the workspace and its tabs; tapping a tab shows it', (tester) async {
      SharedPreferences.setMockInitialValues({'last_seen_changelog': changelog.first.$1});
      final client = HerdrClientService()
        ..setMachines(['100.1.2.3:7788'], [])
        ..setSnapshotForTesting(twoWorkspaces())
        ..selectPane('w1:p1');
      await tester.pumpWidget(MaterialApp(home: TerminalScreen(client: client)));

      // Top bar shows the workspace; under it the tabs with their summaries.
      Finder inBar(String t) => find.descendant(of: find.byType(AppBar), matching: find.text(t));
      expect(inBar('backend'), findsOneWidget);
      expect(inBar('coder'), findsOneWidget);
      expect(inBar('db'), findsOneWidget);
      expect(find.byType(TextField), findsOneWidget);

      await tester.tap(inBar('db'));
      expect(client.selectedPaneId, 'w1:p3');

      // The unified terminal bar shows both the control keys and the message box together.
      expect(find.byType(TextField), findsOneWidget);
      expect(find.text('Esc'), findsOneWidget);
      expect(find.text('Ctrl'), findsOneWidget);

      // The header only names the workspace: its actions are in the workspaces panel.
      await tester.tap(inBar('backend'));
      await tester.tap(inBar('backend'), buttons: kSecondaryMouseButton);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1)); // the Connecting spinner never settles
      expect(find.text('Rename'), findsNothing);
    });

    test('Editing a machine renames it and moves it in place', () {
      final client = HerdrClientService()..setMachines(['10.0.0.1:7788', '10.0.0.2:7788'], ['10.0.0.1:7788=old']);
      client.updateMachine('10.0.0.1:7788', to: 'laptop:9000', name: 'work');
      expect(client.machines, ['laptop:9000', '10.0.0.2:7788']);
      expect(client.nameOf('laptop:9000'), 'work');
      expect(client.nameOf('10.0.0.1:7788'), '10.0.0.1:7788');
    });

    testWidgets("Spaces lists the workspaces; tap one for its terminal, hold one for its actions",
        (tester) async {
      SharedPreferences.setMockInitialValues({'last_seen_changelog': changelog.first.$1});
      final client = HerdrClientService()
        ..setMachines(['100.1.2.3:7788'], [])
        ..switchMachine('100.1.2.3:7788')
        ..setSnapshotForTesting(twoWorkspaces())
        ..setConnectedForTesting('100.1.2.3:7788', true)
        ..selectPane('w1:p1');
      await tester.pumpWidget(MaterialApp(home: AgentsHomeScreen(client: client)));
      Future<void> settle() async {
        await tester.pump();
        await tester.pump(const Duration(seconds: 1)); // the Connecting spinner never settles
      }

      expect(find.byType(NavigationBar), findsOneWidget);
      expect(find.descendant(of: find.byType(FloatingActionButton), matching: find.byTooltip('New agent')), findsOneWidget);
      await tester.tap(find.descendant(of: find.byType(NavigationBar), matching: find.text('Spaces')));
      await settle();
      expect(find.descendant(of: find.byType(WorkspaceList), matching: find.text('backend')), findsOneWidget);
      // A single connected machine hides its redundant header in the Spaces tab.
      expect(find.byTooltip('New workspace on 100.1.2.3:7788'), findsNothing);
      expect(find.descendant(of: find.byType(FloatingActionButton), matching: find.byTooltip('New space')), findsOneWidget);

      expect(find.descendant(of: find.byType(WorkspaceList), matching: find.byIcon(Icons.more_vert)), findsNothing);
      await tester.longPress(find.descendant(of: find.byType(WorkspaceList), matching: find.text('backend')));
      await settle();
      expect(find.byType(TerminalScreen), findsNothing); // the hold isn't a tap
      for (final item in ['Rename', 'Close']) {
        expect(find.text(item), findsOneWidget);
      }
      await tester.tapAt(const Offset(10, 10)); // dismiss the menu
      await settle();

      await tester.tap(find.descendant(of: find.byType(WorkspaceList), matching: find.text('frontend')));
      await settle();
      expect(client.selectedPaneId, 'w2:p4');
      expect(find.byType(TerminalScreen), findsOneWidget);
    });

    testWidgets('Changes lists each changed file and shows its diff with line numbers', (tester) async {
      SharedPreferences.setMockInitialValues({'last_seen_changelog': changelog.first.$1});
      final client = _CannedChanges([
        (
          path: 'lib/app.dart',
          diff: 'index 1..2 100644\n--- a/lib/app.dart\n+++ b/lib/app.dart\n'
              '@@ -10,3 +10,3 @@ class App\n keep\n-old line\n+new line\n keep too\n',
        ),
        (path: 'NOTES.md', diff: 'new file mode 100644\n--- /dev/null\n+++ b/NOTES.md\n@@ -0,0 +1 @@\n+hello\n'),
        (path: 'logo.png', diff: 'new file mode 100644\nBinary files /dev/null and b/logo.png differ\n'),
      ])
        ..setMachines(['100.1.2.3:7788'], [])
        ..setSnapshotForTesting(SessionSnapshot(workspaces: [
          WorkspaceModel(
            id: 'w1',
            number: 1,
            label: 'app',
            agentStatus: 'idle',
            git: (top: '/p/app', repo: '/p/app/.git', name: 'app', branch: 'main', ahead: 0, behind: 0, linked: false, changed: 3),
          ),
        ], tabs: [
          TabModel(id: 'w1:t0', workspaceId: 'w1', number: 1, label: 'sh', agentStatus: 'idle'),
        ], panes: [
          PaneModel(id: 'w1:p0', workspaceId: 'w1', tabId: 'w1:t0', focused: true, terminalTitle: '', agentStatus: 'idle'),
        ], agents: []))
        ..selectPane('w1:p0');
      await tester.pumpWidget(MaterialApp(home: TerminalScreen(client: client)));
      // Its changed file count in the top bar.
      final chip = find.byTooltip('Changes');
      expect(find.descendant(of: find.byType(AppBar), matching: chip), findsOneWidget);
      expect(find.descendant(of: chip, matching: find.text('3')), findsOneWidget);
      await tester.tap(chip);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));

      // A summary over every file, and each file's name with its folder under it, its letter and counts.
      expect(find.textContaining('3 files', findRichText: true), findsOneWidget);
      expect(find.textContaining('+2', findRichText: true), findsOneWidget);
      expect(find.text('app.dart'), findsOneWidget);
      expect(find.text('lib'), findsOneWidget);
      expect(find.descendant(of: find.byType(BottomSheet), matching: find.text('A')), findsNWidgets(2));
      expect(find.descendant(of: find.byType(BottomSheet), matching: find.text('M')), findsOneWidget);

      // Tapped, its hunks, each line numbered where it is: a removed one in the old file, the rest the new.
      await tester.tap(find.text('app.dart'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(tester.takeException(), isNull);
      double y(Finder f) => tester.getCenter(f).dy;
      expect(y(find.text('10')), moreOrLessEquals(y(find.text(' keep'))));
      expect(y(find.text('11').first), moreOrLessEquals(y(find.text('-old line'))));
      expect(y(find.text('11').last), moreOrLessEquals(y(find.text('+new line'))));
      expect(y(find.text('12')), moreOrLessEquals(y(find.text(' keep too'))));
      await tester.tap(find.text('logo.png'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('Binary file'), findsOneWidget);
    });

    testWidgets('Top bar shows a monogram when no project icon is set', (tester) async {
      SharedPreferences.setMockInitialValues({'last_seen_changelog': changelog.first.$1});
      final client = HerdrClientService()
        ..setMachines(['100.1.2.3:7788'], [])
        ..setSnapshotForTesting(SessionSnapshot(workspaces: [
          WorkspaceModel(id: 'w1', number: 1, label: 'herdr-mobile', agentStatus: 'idle'),
        ], tabs: [
          TabModel(id: 'w1:t0', workspaceId: 'w1', number: 1, label: 'sh', agentStatus: 'idle'),
        ], panes: [
          PaneModel(id: 'w1:p0', workspaceId: 'w1', tabId: 'w1:t0', focused: true, terminalTitle: '', agentStatus: 'idle'),
        ], agents: []))
        ..selectPane('w1:p0');
      await tester.pumpWidget(MaterialApp(home: TerminalScreen(client: client)));
      final icon = find.byType(ProjectIcon);
      expect(icon, findsOneWidget);
      expect(find.descendant(of: icon, matching: find.text('H')), findsOneWidget);
      expect(find.descendant(of: icon, matching: find.byType(Image)), findsNothing);
    });

    testWidgets('Top bar shows a PNG project icon instead of the monogram', (tester) async {
      SharedPreferences.setMockInitialValues({'last_seen_changelog': changelog.first.$1});
      final png = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==',
      );
      final client = HerdrClientService()
        ..setMachines(['100.1.2.3:7788'], [])
        ..setSnapshotForTesting(SessionSnapshot(workspaces: [
          WorkspaceModel(
            id: 'w1',
            number: 1,
            label: 'herdr-mobile',
            agentStatus: 'idle',
            icon: png,
          ),
        ], tabs: [
          TabModel(id: 'w1:t0', workspaceId: 'w1', number: 1, label: 'sh', agentStatus: 'idle'),
        ], panes: [
          PaneModel(id: 'w1:p0', workspaceId: 'w1', tabId: 'w1:t0', focused: true, terminalTitle: '', agentStatus: 'idle'),
        ], agents: []))
        ..selectPane('w1:p0');
      await tester.pumpWidget(MaterialApp(home: TerminalScreen(client: client)));
      final icon = find.byType(ProjectIcon);
      expect(icon, findsOneWidget);
      expect(find.descendant(of: icon, matching: find.byType(Image)), findsOneWidget);
      expect(find.descendant(of: icon, matching: find.text('H')), findsNothing);
    });

    test("A project's icon is its default branch's logo, as in GitLab", () async {
      final tmp = await Directory.systemTemp.createTemp('icons');
      addTearDown(() => tmp.delete(recursive: true));
      Future<String> git(String repo, List<String> args) async {
        final res = await Process.run('git', ['-C', repo, '-c', 'user.name=t', '-c', 'user.email=t@t', ...args]);
        expect(res.exitCode, 0, reason: '${res.stderr}');
        return '${res.stdout}'.trim();
      }

      Future<String> repo(String name, Map<String, int> files) async {
        final dir = '${tmp.path}/$name';
        await Process.run('git', ['init', '-q', '-b', 'main', dir]);
        for (final MapEntry(key: path, value: size) in files.entries) {
          await (await File('$dir/$path').create(recursive: true)).writeAsString(path.padRight(size, '.'));
        }
        await git(dir, ['add', '-A']);
        await git(dir, ['commit', '-q', '--allow-empty', '-m', 'x']);
        return dir;
      }

      final logo = await repo('a logo', {'logo.png': 20, 'logo.svg': 20, 'icon.png': 20});
      final branch = await repo('branch', {'logo.jpg': 20});
      await git(branch, ['checkout', '-q', '-b', 'feature']);
      await git(branch, ['rm', '-q', 'logo.jpg']);
      await git(branch, ['commit', '-q', '-m', 'y']);
      final others = await repo('others', {
        'logo.svg': 20, 'logo.jpeg': 20, 'logo.webp': 20, 'Logo.png': 20, 'icon.png': 20, //
        '.herdr/icon.png': 20, 'docs/logo.png': 20,
      });
      final uncommitted = await repo('uncommitted', {});
      await File('$uncommitted/logo.png').writeAsString('x');
      final largest = await repo('largest', {'logo.gif': 204800});
      final large = await repo('large', {'logo.gif': 204801});
      final several = await repo('several', {'logo.png': 20, 'logo.gif': 20});
      final noGit = (await Directory('${tmp.path}/plain').create()).path;

      final res = await Process.run('sh', [
        '-c', HerdrClientService.findIconsScript, 'sh', //
        logo, branch, others, uncommitted, largest, large, several, noGit,
      ]);
      expect('${res.stdout}'.split('\n'), [
        await git(logo, ['rev-parse', 'main:logo.png']),
        await git(branch, ['rev-parse', 'main:logo.jpg']),
        '',
        '',
        await git(largest, ['rev-parse', 'main:logo.gif']),
        '',
        await git(several, ['rev-parse', 'main:logo.gif']),
        '',
        '',
      ]);
    });

    testWidgets("A project without a logo has its repo's letter, whatever its space is called", (tester) async {
      SharedPreferences.setMockInitialValues({'last_seen_changelog': changelog.first.$1});
      final client = HerdrClientService()
        ..setMachines(['100.1.2.3:7788'], [])
        ..setSnapshotForTesting(SessionSnapshot(workspaces: [
          WorkspaceModel(id: 'w1', number: 1, label: 'My space', agentStatus: 'idle', git: (
            top: '/src/tree', repo: '/src/poopbook/.git', name: 'poopbook', branch: 'x', //
            ahead: 0, behind: 0, linked: true, changed: 0,
          )),
        ], tabs: [
          TabModel(id: 'w1:t0', workspaceId: 'w1', number: 1, label: 'sh', agentStatus: 'idle'),
        ], panes: [
          PaneModel(id: 'w1:p0', workspaceId: 'w1', tabId: 'w1:t0', focused: true, terminalTitle: '', agentStatus: 'idle'),
        ], agents: []))
        ..selectPane('w1:p0');
      await tester.pumpWidget(MaterialApp(home: TerminalScreen(client: client)));
      expect(find.descendant(of: find.byType(ProjectIcon), matching: find.text('P')), findsOneWidget);
    });

    testWidgets("An agent's row has description first and dimmed space with smaller project icon second", (tester) async {
      SharedPreferences.setMockInitialValues({'last_seen_changelog': changelog.first.$1});
      const m = '100.1.2.3:7788';
      final client = HerdrClientService()
        ..setMachines([m], [])
        ..switchMachine(m)
        ..setSnapshotForTesting(SessionSnapshot(workspaces: [
          WorkspaceModel(id: 'w1', number: 1, label: 'My space', agentStatus: 'idle', git: (
            top: '/src/tree', repo: '/src/poopbook/.git', name: 'poopbook', branch: 'x', //
            ahead: 0, behind: 0, linked: true, changed: 0,
          )),
        ], tabs: [
          TabModel(id: 'w1:t0', workspaceId: 'w1', number: 1, label: 'sh', agentStatus: 'idle'),
        ], panes: [
          PaneModel(id: 'w1:p0', workspaceId: 'w1', tabId: 'w1:t0', focused: true, terminalTitle: 'Fix it', agentStatus: 'idle'),
        ], agents: [
          AgentModel(paneId: 'w1:p0', name: 'claude', status: 'idle'),
        ]))
        ..setConnectedForTesting(m, true);
      await tester.pumpWidget(MaterialApp(home: AgentsHomeScreen(client: client)));
      await tester.pump();
      final scheme = Theme.of(tester.element(find.byType(AgentsHomeScreen))).colorScheme;
      final icon = find.byType(ProjectIcon);
      expect(find.descendant(of: icon, matching: find.text('P')), findsOneWidget);
      expect(tester.getSize(icon).width, 14);
      final desc = find.text('Fix it');
      final name = find.textContaining('My space', findRichText: true);
      expect(tester.getCenter(desc).dy, lessThan(tester.getCenter(name).dy));
      expect(tester.getTopRight(icon).dx, lessThan(tester.getTopLeft(name).dx));
      expect(tester.getCenter(icon).dy, moreOrLessEquals(tester.getCenter(name).dy, epsilon: 1));
      expect(tester.widget<Text>(desc).style?.color, isNot(scheme.onSurfaceVariant));
      expect(tester.widget<RichText>(name).text.style?.color, scheme.onSurfaceVariant);
    });

    testWidgets('WorkspaceList uses ProjectIcon and ProjectIcon uses regular Material corner radius', (tester) async {
      const m = '100.1.2.3:7788';
      final client = HerdrClientService()
        ..setMachines([m], [])
        ..switchMachine(m)
        ..setSnapshotForTesting(SessionSnapshot(workspaces: [
          WorkspaceModel(id: 'w1', number: 1, label: 'My space', agentStatus: 'idle'),
        ], tabs: [], panes: [], agents: []))
        ..setConnectedForTesting(m, true);
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              const ProjectIcon(name: 'herdr', size: 28),
              Expanded(child: WorkspaceList(client: client, open: () {})),
            ],
          ),
        ),
      ));
      await tester.pump();
      final largeContainer = tester.widget<Container>(
        find.descendant(of: find.byType(ProjectIcon).first, matching: find.byType(Container)),
      );
      expect((largeContainer.decoration! as BoxDecoration).borderRadius, BorderRadius.circular(28 * 0.28));
      final drawerIcon = find.descendant(of: find.byType(WorkspaceList), matching: find.byType(ProjectIcon));
      expect(drawerIcon, findsOneWidget);
      expect(find.descendant(of: drawerIcon, matching: find.text('M')), findsOneWidget);
    });

    testWidgets('ProjectIcon handles empty and emoji names', (tester) async {
      await tester.pumpWidget(const MaterialApp(
        home: Scaffold(
          body: Row(
            children: [
              ProjectIcon(name: '   '),
              ProjectIcon(name: '🚀 launch'),
            ],
          ),
        ),
      ));
      expect(tester.takeException(), isNull);
      expect(find.text('?'), findsOneWidget);
      expect(find.text('🚀'), findsOneWidget);
    });

    testWidgets('Spaces nests worktrees under their repo and shows only unusual git', (tester) async {
      SharedPreferences.setMockInitialValues({'last_seen_changelog': changelog.first.$1});
      GitInfo git(String top, String repo, String? branch, {int ahead = 0, bool linked = false}) => (
            top: top,
            repo: '$repo/.git',
            name: repo.split('/').last,
            branch: branch,
            ahead: ahead,
            behind: 0,
            linked: linked,
            changed: 0,
          );
      WorkspaceModel ws(String id, String label, [GitInfo? g]) =>
          WorkspaceModel(id: id, number: 1, label: label, agentStatus: 'idle', git: g);
      final client = HerdrClientService()
        ..setMachines(['100.1.2.3:7788'], [])
        ..switchMachine('100.1.2.3:7788')
        ..setSnapshotForTesting(SessionSnapshot(workspaces: [
          ws('w1', 'openpiton', git('/p/openpiton', '/p/openpiton', 'tmu_dev')),
          ws('w2', 'smart-git', git('/p/smart-git', '/p/smart-git', 'main', ahead: 2)),
          ws('w3', 'wide-noc', git('/w/wide-noc', '/p/openpiton', 'tmu_wide_noc', linked: true)),
        ], tabs: [], panes: [], agents: []))
        ..setConnectedForTesting('100.1.2.3:7788', true);
      await tester.pumpWidget(MaterialApp(home: AgentsHomeScreen(client: client)));
      await tester.tap(find.descendant(of: find.byType(NavigationBar), matching: find.text('Spaces')));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));

      // The worktree comes right after its repo, before the space that was between them.
      double y(String text) => tester.getTopLeft(find.text(text)).dy;
      expect(y('openpiton') < y('wide-noc') && y('wide-noc') < y('smart-git'), isTrue);
      expect(find.text('tmu_dev'), findsOneWidget);
      expect(find.text('tmu_wide_noc'), findsOneWidget);
      expect(find.textContaining('main', findRichText: true), findsOneWidget); // main too, with its ↑2

      // Only a repo with worktrees has the arrow, which hides them (showing their count) and shows them again.
      expect(find.byTooltip('Hide worktrees'), findsOneWidget);
      await tester.tap(find.byTooltip('Hide worktrees'));
      await tester.pump();
      expect(find.text('wide-noc'), findsNothing);
      expect(find.text('1'), findsOneWidget);
      await tester.tap(find.byTooltip('Show worktrees'));
      await tester.pump();
      expect(find.text('wide-noc'), findsOneWidget);
      expect(find.text('1'), findsNothing);

      // Single connected machine hides its redundant header in the Spaces tab.
      expect(find.byTooltip('Hide spaces'), findsNothing);

      // A worktree's menu can remove it; a main checkout's can't.
      Future<void> rightClick(String text) async {
        final g = await tester.startGesture(tester.getCenter(find.text(text)),
            kind: PointerDeviceKind.mouse, buttons: kSecondaryMouseButton);
        await g.up();
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
      }

      await rightClick('wide-noc');
      expect(find.text('New worktree'), findsOneWidget);
      expect(find.text('Remove worktree'), findsOneWidget);
      await tester.tapAt(const Offset(10, 10));
      await tester.pump(const Duration(seconds: 1));
      await rightClick('openpiton');
      expect(find.text('Open worktree'), findsOneWidget);
      expect(find.text('Remove worktree'), findsNothing);
    });

    testWidgets('Spaces marks orphan worktrees, Open worktree tags main/open, Remove offers branch delete',
        (tester) async {
      SharedPreferences.setMockInitialValues({'last_seen_changelog': changelog.first.$1});
      const m = '100.1.2.3:7788';
      final client = HerdrClientService()..setMachines([m], []);
      final wtList = [
        'worktree /p/app',
        'branch refs/heads/main',
        '',
        'worktree /w/orphan',
        'branch refs/heads/feat/orphan',
      ].join('\n');
      final core = _FakeHcLink((method, params) {
        if (method == 'events.subscribe') return {'channel': 1, 'terminals': const []};
        if (method == 'machine.list') return {'machines': const []};
        if (method == 'machine.exec') {
          final argv = (params['argv'] as List).cast<String>();
          if (argv.contains('worktree') && argv.contains('list')) {
            return {'code': 0, 'stdout': base64.encode(utf8.encode(wtList)), 'stderr': ''};
          }
          if (argv.contains('status')) {
            return {'code': 0, 'stdout': '', 'stderr': ''};
          }
          if (argv.first == 'sh' && argv.length > 3 && argv.last == '/w/orphan') {
            return {
              'code': 0,
              'stdout': base64.encode(utf8.encode('/w/orphan\t/p/app/.git\tfeat/orphan\t0\t0\t0\n')),
              'stderr': '',
            };
          }
          return {'code': 0, 'stdout': '', 'stderr': ''};
        }
        return {};
      });
      await client.connectForTesting(m, core);
      client
        ..switchMachine(m)
        ..resetForTesting(m, [
          {
            'address': 't1',
            'state': 'live',
            'cwd': '/w/orphan',
            'title': '',
            'turn': 0,
            'status_ms': 0,
            'labels': const <String, String>{},
            'status': null,
          },
        ]);

      await tester.pumpWidget(MaterialApp(home: AgentsHomeScreen(client: client)));
      await tester.tap(find.descendant(of: find.byType(NavigationBar), matching: find.text('Spaces')));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));

      // Standalone (orphan) linked worktree still shows the branch cue.
      expect(find.byIcon(Icons.call_split), findsOneWidget);

      Future<void> rightClick(String text) async {
        final g = await tester.startGesture(tester.getCenter(find.text(text)),
            kind: PointerDeviceKind.mouse, buttons: kSecondaryMouseButton);
        await g.up();
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
      }

      // Open worktree distinguishes main checkout and marks already-open checkouts.
      await rightClick('orphan');
      await tester.tap(find.text('Open worktree'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(find.byIcon(Icons.folder_outlined), findsOneWidget);
      expect(find.textContaining('Main checkout'), findsOneWidget);
      expect(find.byIcon(Icons.check), findsOneWidget);
      await tester.tapAt(const Offset(10, 10));
      await tester.pump(const Duration(seconds: 1));

      // Remove worktree offers the optional "Also delete branch" checkbox.
      await rightClick('orphan');
      await tester.tap(find.text('Remove worktree'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('Also delete branch feat/orphan'), findsOneWidget);
      expect(find.byType(CheckboxListTile), findsOneWidget);
      await tester.tap(find.text('Keep'));
      await tester.pump();
    });

    testWidgets("Alt+B in the terminal leads back to Spaces, for another workspace",
        (tester) async {
      SharedPreferences.setMockInitialValues({'last_seen_changelog': changelog.first.$1});
      final client = HerdrClientService()
        ..setMachines(['100.1.2.3:7788'], [])
        ..switchMachine('100.1.2.3:7788')
        ..setSnapshotForTesting(twoWorkspaces())
        ..setConnectedForTesting('100.1.2.3:7788', true)
        ..selectPane('w1:p1');
      await tester.pumpWidget(MaterialApp(home: AgentsHomeScreen(client: client)));
      Future<void> settle() async {
        await tester.pump();
        await tester.pump(const Duration(seconds: 1)); // the terminal's own stream never settles
      }

      await tester.tap(find.byKey(const ValueKey('100.1.2.3:7788/w1:p1')));
      await settle();
      // Alt+B goes back to Spaces.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyB);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      await settle();
      expect(find.byType(TerminalScreen), findsNothing);

      // Picking another workspace opens its terminal.
      await tester.tap(find.descendant(of: find.byType(WorkspaceList), matching: find.text('frontend')));
      await settle();
      expect(client.selectedPaneId, 'w2:p4');
      expect(find.byType(TerminalScreen), findsOneWidget);
    });

    testWidgets('A landscape tablet shows the terminal beside the agents, and rotating moves it', (tester) async {
      SharedPreferences.setMockInitialValues({'last_seen_changelog': changelog.first.$1});
      const m = '100.1.2.3:7788';
      final client = HerdrClientService()
        ..setMachines([m], [])
        ..switchMachine(m)
        ..setSnapshotForTesting(twoWorkspaces())
        ..setConnectedForTesting(m, true)
        ..selectPane('w1:p1');
      Future<void> resize(Size size) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        await tester.pump();
        // A pushed or popped screen takes a frame offstage, then its transition.
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
      }

      addTearDown(tester.view.reset);
      await resize(const Size(1280, 800));
      await tester.pumpWidget(MaterialApp(home: AgentsHomeScreen(client: client)));
      await resize(const Size(1280, 800));
      // Beside the list, without a screen of its own (so no back button).
      expect(find.byType(TerminalScreen), findsOneWidget);
      expect(find.byType(BackButton), findsNothing);

      // Tapping an agent shows it there instead of pushing.
      await tester.tap(find.byKey(const ValueKey('$m/w2:p4')));
      await resize(const Size(1280, 800));
      expect(client.selectedPaneId, 'w2:p4');
      expect(find.byType(TerminalScreen), findsOneWidget);
      expect(find.byType(BackButton), findsNothing);

      // A phone in landscape is wide but short: one pane, so the terminal gets its own screen.
      await resize(const Size(900, 412));
      expect(find.byType(TerminalScreen), findsOneWidget);
      expect(find.byType(BackButton), findsOneWidget);

      // Wide again: its screen goes, and it's back beside the list.
      await resize(const Size(1280, 800));
      expect(find.byType(TerminalScreen), findsOneWidget);
      expect(find.byType(BackButton), findsNothing);

      // Spaces and Machines take the left pane, beside the terminal.
      await tester.tap(find.descendant(of: find.byType(NavigationBar), matching: find.text('Spaces')));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(find.byType(WorkspaceList), findsOneWidget);
      await tester.tap(find.descendant(of: find.byType(NavigationBar), matching: find.text('Machines')));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(find.byType(TerminalScreen), findsOneWidget);

      // Tapping a machine opens its dialog, as on a phone; so does Add machine.
      await tester.tap(find.descendant(of: find.byType(MachineList), matching: find.text(m)));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('Save'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      await tester.tap(find.byTooltip('Add machine'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('Add'), findsOneWidget);
      expect(find.byType(TerminalScreen), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));

      // In landscape, Settings opens full-screen as a two-pane master-detail view.
      await tester.tap(find.byTooltip('Settings'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(find.byType(SettingsScreen), findsOneWidget);
      expect(find.byType(TerminalScreen), findsNothing);
      expect(find.byType(NavigationBar), findsNothing);

      // Left menu and default Appearance detail are both visible together.
      for (final item in ['Appearance', 'Notifications', 'Chat', 'Terminal', 'Message bar', "What's new"]) {
        expect(find.text(item), findsWidgets);
      }
      expect(find.text('System'), findsOneWidget);
      expect(find.text('Light'), findsOneWidget);
      expect(find.text('Dark'), findsOneWidget);

      // Selecting Notifications updates the right pane while keeping the left menu visible.
      await tester.tap(find.text('Notifications'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Agent alerts'), findsOneWidget);
      expect(find.text('Appearance'), findsOneWidget);
      expect(find.text('Chat'), findsOneWidget);

      // Selecting What's new shows the changelog in the right pane alongside the menu.
      await tester.tap(find.text("What's new"));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byType(ChangelogView), findsOneWidget);
      expect(find.text('Appearance'), findsOneWidget);

      // Back returns to the home screen with the terminal beside the agents.
      await tester.tap(find.descendant(of: find.byType(SettingsScreen), matching: find.byType(BackButton)));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(find.byType(SettingsScreen), findsNothing);
      expect(find.byType(TerminalScreen), findsOneWidget);
    });

    testWidgets('Search finds agents, workspaces, tabs and machines, a section each', (tester) async {
      SharedPreferences.setMockInitialValues({'last_seen_changelog': changelog.first.$1});
      final client = HerdrClientService()
        ..setMachines(['100.1.2.3:7788'], [])
        ..switchMachine('100.1.2.3:7788')
        ..setSnapshotForTesting(twoWorkspaces())
        ..setConnectedForTesting('100.1.2.3:7788', true)
        ..selectPane('w1:p1');
      await tester.pumpWidget(MaterialApp(home: AgentsHomeScreen(client: client)));
      Future<void> settle() async {
        await tester.pump();
        await tester.pump(const Duration(seconds: 1)); // the Connecting spinner never settles
      }

      await tester.tap(find.byTooltip('Search'));
      await settle();
      expect(find.byType(BackButton), findsOneWidget);

      // An agent by its name, with the workspace it's in; then a workspace, with its agents.
      await tester.enterText(find.byType(TextField), 'coder');
      await settle();
      expect(find.text('Agents'), findsOneWidget);
      expect(find.textContaining('backend'), findsOneWidget);
      expect(find.text('Spaces'), findsNothing);
      await tester.enterText(find.byType(TextField), 'front');
      await settle();
      expect(find.text('Spaces'), findsOneWidget);
      expect(find.text('Agents'), findsOneWidget); // ui, in frontend

      // A plain shell's tab, which the agent list doesn't show; tapping it opens its terminal.
      await tester.enterText(find.byType(TextField), 'db');
      await settle();
      expect(find.text('Tabs'), findsOneWidget);
      expect(find.text('Agents'), findsNothing);
      await tester.tap(find.widgetWithText(ListTile, 'db'));
      await settle();
      expect(client.selectedPaneId, 'w1:p3');
      expect(find.byType(TerminalScreen), findsOneWidget);
      Navigator.of(tester.element(find.byType(TerminalScreen))).pop();
      await settle();

      // Still searching once back; back again closes it.
      expect(find.text('Tabs'), findsOneWidget);
      // A machine's name finds everything on it too, so its own row comes last.
      await tester.enterText(find.byType(TextField), '100.1');
      await settle();
      await tester.scrollUntilVisible(find.byType(Switch), 200,
          scrollable: find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down).first);
      expect(find.byType(Switch), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'zzz');
      await settle();
      expect(find.text('No results'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await settle();
      expect(find.byType(NavigationBar), findsOneWidget);
      expect(find.text('zzz'), findsNothing);
    });

    testWidgets('Each pane keeps its own unsent message, also once its terminal is left', (tester) async {
      SharedPreferences.setMockInitialValues({'last_seen_changelog': changelog.first.$1});
      final client = HerdrClientService()
        ..setMachines(['100.1.2.3:7788'], [])
        ..switchMachine('100.1.2.3:7788')
        ..setSnapshotForTesting(twoWorkspaces())
        ..selectPane('w1:p1');
      await tester.pumpWidget(MaterialApp(home: TerminalScreen(client: client)));
      String box() => tester.widget<TextField>(find.byType(TextField)).controller!.text;

      await tester.enterText(find.byType(TextField), 'half a thought');
      client.selectPane('w1:p2');
      await tester.pump();
      expect(box(), '');
      client.selectPane('w1:p1');
      await tester.pump();
      expect(box(), 'half a thought');

      // A new terminal screen, as after going back to the list, finds it too.
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(MaterialApp(home: TerminalScreen(client: client)));
      expect(box(), 'half a thought');
    });

    testWidgets('A long-press selects, and the Copy button by the selection copies it', (tester) async {
      SharedPreferences.setMockInitialValues({'last_seen_changelog': changelog.first.$1});
      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String;
        return null;
      });
      final client = HerdrClientService()..setMachines(['100.1.2.3:7788'], []);
      await tester.pumpWidget(MaterialApp(home: TerminalScreen(client: client)));
      tester.widget<TerminalView>(find.byType(TerminalView)).terminal.write('\r\n\r\nhello world');
      await tester.pump();
      await tester.longPressAt(tester.getTopLeft(find.byType(TerminalView)) + const Offset(10, 40));
      await tester.pump();
      await tester.tap(find.text('Copy'));
      await tester.pump();
      expect(copied, 'hello');
      expect(find.text('Copy'), findsNothing);
    });

    test('Machines connect and disconnect independently of the one on screen', () {
      SharedPreferences.setMockInitialValues({});
      final client = HerdrClientService()
        ..setMachines(['10.0.0.1:7788', '10.0.0.2:7788'], [], ['10.0.0.2:7788'])
        ..configure('10.0.0.1:7788', connect: false);
      expect(client.isOff('10.0.0.1:7788'), isFalse);
      expect(client.isOff('10.0.0.2:7788'), isTrue);

      client.connect('10.0.0.2:7788');
      client.disconnect('10.0.0.1:7788');
      expect(client.machine, '10.0.0.1:7788'); // still the one on screen
      expect(client.isOff('10.0.0.1:7788'), isTrue);
      expect(client.isOff('10.0.0.2:7788'), isFalse);

      // Each machine keeps its own snapshot and selected pane.
      client.setSnapshotForTesting(twoWorkspaces(), '10.0.0.2:7788');
      expect(client.snapshot, isNull);
      client.switchMachine('10.0.0.2:7788');
      expect(client.snapshot, isNotNull);
      expect(client.selectedPaneId, 'w1:p1');
      expect(client.isOff('10.0.0.1:7788'), isTrue); // switching doesn't touch the others

      // Switching to a disconnected machine shows it disconnected, without its stale snapshot.
      client.setSnapshotForTesting(twoWorkspaces(), '10.0.0.1:7788');
      client.switchMachine('10.0.0.1:7788');
      expect(client.isOff('10.0.0.1:7788'), isTrue);
      expect(client.snapshot, isNull);
    });

    testWidgets('Machines switches each machine on or off; tap one to edit it, Add machine to add one', (tester) async {
      SharedPreferences.setMockInitialValues({'last_seen_changelog': changelog.first.$1});
      final client = HerdrClientService()
        ..setMachines(['10.0.0.1:7788', '10.0.0.2:7788'], ['10.0.0.1:7788=laptop'], ['10.0.0.2:7788'])
        ..configure('10.0.0.1:7788', connect: false);
      await tester.pumpWidget(MaterialApp(home: AgentsHomeScreen(client: client)));
      // The Connecting spinner never settles, so step past each animation instead.
      Future<void> settle() async {
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
      }

      expect(find.byTooltip('New workspace'), findsNothing); // the agents have no +
      await tester.tap(find.descendant(of: find.byType(NavigationBar), matching: find.text('Machines')));
      await settle();
      expect(find.descendant(of: find.byType(MachineList), matching: find.text('laptop')), findsOneWidget);
      // How it is in words (its address is on its page).
      expect(find.descendant(of: find.byType(MachineList), matching: find.text('Connecting…')), findsOneWidget);
      expect(find.byIcon(Icons.warning_amber_rounded), findsNothing);
      expect(find.byType(Switch), findsNWidgets(2));

      await tester.tap(find.byType(Switch).last); // connect the second, keep the first on screen
      await tester.pump();
      expect(client.isOff('10.0.0.2:7788'), isFalse);
      expect(client.machine, '10.0.0.1:7788');

      await tester.tap(find.descendant(of: find.byType(MachineList), matching: find.text('laptop')));
      await settle();
      expect(find.text('Save'), findsOneWidget); // its dialog
      expect(find.text('Remove'), findsOneWidget);
      expect(find.text('Copy login command'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await settle();

      await tester.tap(find.byTooltip('Add machine'));
      await settle();
      expect(find.text('Add'), findsOneWidget);

      // A machine is its SSH target; the phone's key to authorize there is a tap away.
      expect(find.text('Copy login command'), findsOneWidget);
      await tester.enterText(find.widgetWithText(TextField, 'SSH target'), 'me@100.64.0.7');
      await tester.enterText(find.widgetWithText(TextField, 'Name'), 'pi');
      await tester.tap(find.text('Add'));
      await settle();
      expect(client.machines, contains('me@100.64.0.7'));
      expect(client.nameOf('me@100.64.0.7'), 'pi');
    });

    test('Moving a machine keeps those a bridge reaches under it', () {
      SharedPreferences.setMockInitialValues({});
      final client = HerdrClientService()
        ..setMachines(['a:7788', 'a:7788/m/x', 'a:7788/m/y', 'b:7788'], [], ['a:7788', 'b:7788']);
      client.moveMachine('b:7788', 0);
      expect(client.machines, ['b:7788', 'a:7788', 'a:7788/m/x', 'a:7788/m/y']);
      client.moveMachine('a:7788/m/y', 0);
      expect(client.machines, ['b:7788', 'a:7788', 'a:7788/m/y', 'a:7788/m/x']);
    });

    testWidgets('Machines list drags sub-machines and parents directly', (tester) async {
      SharedPreferences.setMockInitialValues({'last_seen_changelog': changelog.first.$1});
      final client = HerdrClientService()
        ..setMachines(
          ['a:7788', 'a:7788/m/x', 'a:7788/m/y', 'b:7788'],
          ['a:7788=Laptop', 'a:7788/m/x=sub-x', 'a:7788/m/y=sub-y', 'b:7788=Home'],
          ['a:7788', 'b:7788'],
        );
      await tester.pumpWidget(MaterialApp(home: AgentsHomeScreen(client: client)));
      await tester.tap(find.descendant(of: find.byType(NavigationBar), matching: find.text('Machines')));
      await tester.pumpAndSettle();

      Future<void> drag(Finder target, double dy) async {
        final gesture = await tester.startGesture(tester.getCenter(target));
        await tester.pump(kLongPressTimeout + const Duration(milliseconds: 50));
        const steps = 10;
        for (var i = 0; i < steps; i++) {
          await gesture.moveBy(Offset(0, dy / steps));
          await tester.pump(const Duration(milliseconds: 20));
        }
        await gesture.up();
        await tester.pumpAndSettle();
      }

      // Long-press and drag sub-y above sub-x.
      await drag(find.text('sub-y'), -100);
      expect(client.machines, ['a:7788', 'a:7788/m/y', 'a:7788/m/x', 'b:7788']);

      // Long-press and drag Home above Laptop (taking Laptop's reordered sub-machines with it).
      await drag(find.text('Home'), -250);
      expect(client.machines, ['b:7788', 'a:7788', 'a:7788/m/y', 'a:7788/m/x']);
    });

    test('Removing the machine on screen shows the next one without connecting it', () {
      SharedPreferences.setMockInitialValues({});
      final client = HerdrClientService()
        ..setMachines(['10.0.0.1:7788', '10.0.0.2:7788'], [], ['10.0.0.2:7788'])
        ..configure('10.0.0.1:7788', connect: false);
      client.removeMachine('10.0.0.1:7788');
      expect(client.machine, '10.0.0.2:7788');
      expect(client.isOff('10.0.0.2:7788'), isTrue);
    });

    test('A bridge\'s switch and removal take the machines it reaches with it', () async {
      SharedPreferences.setMockInitialValues({});
      const laptop = '10.0.0.1:7788', sert = '10.0.0.1:7788/m/abc', other = '10.0.0.2:7788';
      final client = HerdrClientService()
        ..setMachines([laptop, sert, other], ['$sert=sert'])
        ..switchMachine(sert);
      expect(HerdrClientService.parentOf(sert), laptop);
      expect(HerdrClientService.parentOf(laptop), isNull);

      // Muting on the reached machine survives its bridge's own snapshot, where that pane doesn't exist.
      client.setMuted('w1:p1', true);
      client.setSnapshotForTesting(SessionSnapshot.fromJson({'panes': []}), laptop);
      expect(client.isMuted('w1:p1'), isTrue);

      // Disconnecting the bridge leaves other bridges unaffected
      client.disconnect(laptop);
      expect(client.isOff(laptop), isTrue);
      expect(client.isOff(other), isFalse);

      // A machine reached through a bridge remembers its own on/off switch state
      client.disconnect(sert);
      expect(client.isOff(sert), isTrue);
      client.connect(laptop);
      expect(client.isOff(laptop), isFalse);
      expect(client.isOff(sert), isTrue); // sert stays off when laptop connects because sert was individually turned off
      client.connect(sert);
      expect(client.isOff(sert), isFalse);

      // The machine on screen is remembered with its path.
      await pumpEventQueue();
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('hc_active'), sert);
      expect((HerdrClientService()..load(prefs)).machine, sert);

      client.removeMachine(laptop);
      expect(client.machines, [other]);
      expect(client.machine, other);
    });

    testWidgets('Adding an SSH machine through the UI calls addSshMachine', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final client = _RecordingClient()
        ..setMachines(['bridge1:7788', 'bridge2:7788'], [], [])
        ..configure('bridge1:7788', connect: false)
        ..setConnectedForTesting('bridge1:7788', true)
        ..setConnectedForTesting('bridge2:7788', true);

      await tester.pumpWidget(MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: ElevatedButton(
              onPressed: () => showMachinePage(context, client),
              child: const Text('Open'),
            ),
          ),
        ),
      ));

      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      // Machines are connected, so a new one can be dialed from this phone (the default, with its key) or
      // from one of them, which adds it to its herdr-core.
      expect(find.text('Connect from'), findsOneWidget);
      expect(find.text('Copy login command'), findsOneWidget);
      await tester.tap(find.text('This phone'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('bridge1:7788').last);
      await tester.pumpAndSettle();
      expect(find.text('Copy login command'), findsNothing);
      expect(find.widgetWithText(TextField, 'SSH target'), findsOneWidget);

      await tester.enterText(find.widgetWithText(TextField, 'SSH target'), 'dev@remote');
      await tester.enterText(find.widgetWithText(TextField, 'Name'), 'myserver');
      await tester.pumpAndSettle();

      await tester.tap(find.text('Add'));
      await tester.pumpAndSettle();

      expect(client.addedBridge, 'bridge1:7788');
      expect(client.addedTarget, 'dev@remote');
      expect(client.addedName, 'myserver');
      // Dialog has closed
      expect(find.widgetWithText(TextField, 'SSH target'), findsNothing);
    });

    testWidgets('client.onError triggers a SnackBar in HerdrMobileApp', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final client = HerdrClientService();
      await tester.pumpWidget(HerdrMobileApp(client: client));
      client.onError?.call('Could not add machine: Network unreachable');
      await tester.pumpAndSettle();
      expect(find.text('Could not add machine: Network unreachable'), findsOneWidget);
    });

    testWidgets('A finished agent alerts once, even when an older snapshot lands in between', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final alerts = <Object?>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('herdr/android'),
          (call) async {
        if (call.method == 'alert') alerts.add(call.arguments);
        return null;
      });
      final client = HerdrClientService()
        ..setMachines(['10.0.0.1:7788'], [])
        ..setAlertDesktop(false)
        ..setAlertSound(false)
        ..setAlerts(true, ask: false);
      SessionSnapshot snap(int seq) => SessionSnapshot.fromJson({
            'panes': [
              {'pane_id': 'w1:p1', 'workspace_id': 'w1', 'tab_id': 'w1:t1', 'agent_status': 'idle'},
              {'pane_id': 'w1:p2', 'workspace_id': 'w1', 'tab_id': 'w1:t1', 'agent_status': 'idle'},
            ],
            'agents': [
              {'name': 'coder', 'pane_id': 'w1:p2', 'status': 'idle', 'completion_seq': seq},
            ],
          });
      for (final seq in [1, 2, 1, 2]) {
        client.setSnapshotForTesting(snap(seq));
      }
      expect(alerts, hasLength(1));
    });

    testWidgets('A new agent in a closed pane\'s reused id still alerts when it finishes', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final alerts = <Object?>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('herdr/android'),
          (call) async {
        if (call.method == 'alert') alerts.add(call.arguments);
        return null;
      });
      final client = HerdrClientService()
        ..setMachines(['10.0.0.1:7788'], [])
        ..setAlertDesktop(false)
        ..setAlertSound(false)
        ..setAlerts(true, ask: false);
      SessionSnapshot snap(int? seq) => SessionSnapshot.fromJson({
            'panes': [
              {'pane_id': 'w1:p1', 'workspace_id': 'w1', 'tab_id': 'w1:t1', 'agent_status': 'idle'},
              if (seq != null) {'pane_id': 'w1:p2', 'workspace_id': 'w1', 'tab_id': 'w1:t1', 'agent_status': 'idle'},
            ],
            'agents': [
              if (seq != null) {'name': 'coder', 'pane_id': 'w1:p2', 'status': 'idle', 'completion_seq': seq},
            ],
          });
      // The old agent finishes five times, its pane closes, and a new one in the same id finishes once.
      for (final seq in [4, 5, null, 0, 1]) {
        client.setSnapshotForTesting(snap(seq));
      }
      expect(alerts, hasLength(2));
    });

    test('Notification icons warm up, cache bytes and produce Linux icon paths', () async {
      await warmAgentIcons();
      final claudeBytes = agentIconBytes('claude');
      expect(claudeBytes, isNotNull);
      expect(claudeBytes!.lengthInBytes, greaterThan(0));

      final agyBytes = agentIconBytes('antigravity');
      expect(agyBytes, isNotNull);
      expect(agyBytes!.lengthInBytes, greaterThan(0));

      final path = agentIconPath('claude');
      expect(path, isNotNull);
      expect(File(path!).existsSync(), isTrue);

      final unknown = agentIconBytes('unknown-agent-name');
      expect(unknown, isNull);
    });

    test('Alert sounds warm up and cache herdr sound files on Linux', () async {
      await warmAlertSounds();
      final doneFile = File('${Directory.systemTemp.path}/herdr_done.mp3');
      final blockedFile = File('${Directory.systemTemp.path}/herdr_blocked.mp3');
      expect(doneFile.existsSync(), isTrue);
      expect(blockedFile.existsSync(), isTrue);
    });

    testWidgets('Agent alert includes agent icon in notification payload', (tester) async {
      await warmAgentIcons();
      SharedPreferences.setMockInitialValues({});
      final alerts = <Map<dynamic, dynamic>>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('herdr/android'),
          (call) async {
        if (call.method == 'alert') alerts.add(Map<dynamic, dynamic>.from(call.arguments as Map));
        return null;
      });
      final client = HerdrClientService()
        ..setMachines(['10.0.0.1:7788'], [])
        ..setAlertDesktop(false)
        ..setAlertSound(false)
        ..setAlerts(true, ask: false);
      client.setSnapshotForTesting(SessionSnapshot.fromJson({
        'panes': [
          {'pane_id': 'w1:p1', 'workspace_id': 'w1', 'tab_id': 'w1:t1', 'agent_status': 'working'},
        ],
        'agents': [
          {'name': 'claude', 'pane_id': 'w1:p1', 'status': 'working', 'completion_seq': 1},
        ],
      }));
      client.setSnapshotForTesting(SessionSnapshot.fromJson({
        'panes': [
          {'pane_id': 'w1:p1', 'workspace_id': 'w1', 'tab_id': 'w1:t1', 'agent_status': 'idle'},
        ],
        'agents': [
          {'name': 'claude', 'pane_id': 'w1:p1', 'status': 'idle', 'completion_seq': 2},
        ],
      }));
      expect(alerts, hasLength(1));
      expect(alerts.first['title'], contains('finished'));
      expect(alerts.first['icon'], isNotNull);
      expect((alerts.first['icon'] as Uint8List).lengthInBytes, greaterThan(0));
    });





    testWidgets("An agent's helpers fold away under a row that counts them, and back", (tester) async {
      SharedPreferences.setMockInitialValues({'last_seen_changelog': changelog.first.$1});
      const root = 'me@laptop';
      final client = HerdrClientService()
        ..setMachines([root], [])
        ..setConnectedForTesting(root, true);
      Map term(String address, String state, String title, {String? parent}) => {
            'address': address,
            'state': 'live',
            'cwd': '/w',
            'turn': 0,
            'title': title,
            'status_ms': 1000,
            if (parent != null) 'parent': parent,
            'status': {'app': 'claude-code', 'state': state},
          };
      client.resetForTesting(root, [
        term('t1', 'working', 'Main task'),
        term('t2', 'blocked', 'Helper task', parent: 't1'),
        term('t3', 'working', 'Deep task', parent: 't2'),
      ]);
      await tester.pumpWidget(MaterialApp(home: AgentsHomeScreen(client: client)));
      await tester.pump();
      expect(find.text('2 helpers'), findsOneWidget); // t1's, all the way down
      expect(find.text('1 helper'), findsOneWidget); // t2's
      expect(find.text('Deep task'), findsOneWidget);

      await tester.tap(find.text('2 helpers'));
      await tester.pump();
      expect(find.text('Main task'), findsOneWidget);
      for (final gone in ['Helper task', 'Deep task', '1 helper']) {
        expect(find.text(gone), findsNothing);
      }
      expect(find.byType(StatusGlyph), findsNWidgets(2)); // t1's own, and its folded helpers' most urgent

      await tester.tap(find.text('2 helpers'));
      await tester.pump();
      expect(find.text('Helper task'), findsOneWidget);
      expect(find.text('Deep task'), findsOneWidget);
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('AgentsHomeScreen displays machines, agents sorted by urgency, and opens terminal on tap',
        (tester) async {
      SharedPreferences.setMockInitialValues({'last_seen_changelog': changelog.first.$1});
      final client = HerdrClientService()
        ..setMachines(['10.0.0.1:7788'], [])
        ..configure('10.0.0.1:7788', connect: false);

      final snapshot = SessionSnapshot.fromJson({
        'version': '0.9.3',
        'protocol': 22,
        'workspaces': [
          {
            'workspace_id': 'w1',
            'number': 1,
            'label': 'cohort-soc',
            'focused': true,
            'pane_count': 2,
            'tab_count': 1,
            'active_tab_id': 'w1:t1',
            'agent_status': 'blocked',
          }
        ],
        'tabs': [
          {
            'tab_id': 'w1:t1',
            'workspace_id': 'w1',
            'number': 1,
            'label': 'main',
            'focused': true,
            'pane_count': 2,
            'agent_status': 'blocked',
          }
        ],
        'panes': [
          {
            'pane_id': 'w1:p1',
            'terminal_id': 'term_1',
            'workspace_id': 'w1',
            'tab_id': 'w1:t1',
            'focused': false,
            'terminal_title': 'claude-task',
            'agent_status': 'working',
          },
          {
            'pane_id': 'w1:p2',
            'terminal_id': 'term_2',
            'workspace_id': 'w1',
            'tab_id': 'w1:t1',
            'focused': true,
            'terminal_title': 'antigravity-refactor',
            'agent_status': 'blocked',
          },
        ],
        'agents': [
          {
            'name': 'claude',
            'pane_id': 'w1:p1',
            'status': 'working',
          },
          {
            'name': 'antigravity',
            'pane_id': 'w1:p2',
            'status': 'blocked',
          },
        ],
      });

      client.setSnapshotForTesting(snapshot);

      await tester.pumpWidget(MaterialApp(
        home: HerdrMobileApp(client: client),
      ));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      // No machine is connected in a test, so the top bar says so, like WhatsApp's.
      expect(find.text('Connecting…'), findsOneWidget);

      // In Herdr's sections, needing you first; each row is named by its workspace, its summary under it.
      double y(String t) => tester.getTopLeft(find.text(t)).dy;
      expect(y('antigravity-refactor'), lessThan(y('claude-task')));
      expect(find.text('cohort-soc'), findsNWidgets(2));
      expect(find.text('Needs you  1'), findsOneWidget);
      expect(find.text('Working  1'), findsOneWidget);
      // The first snapshot's agents changed before the app saw them: no time.
      expect(client.changedAt('w1:p2'), isNull);

      // The agent logo is vertically centered with the two-line text block.
      final agyTile = find.ancestor(of: find.text('antigravity-refactor'), matching: find.byType(ListTile));
      final iconCenterY = tester.getCenter(find.descendant(of: agyTile, matching: find.byType(AgentIcon))).dy;
      final summaryTop = tester.getTopLeft(find.text('antigravity-refactor')).dy;
      final placeBottom = tester.getBottomLeft(find.descendant(of: agyTile, matching: find.text('cohort-soc'))).dy;
      expect((iconCenterY - (summaryTop + placeBottom) / 2).abs(), lessThan(1.0));

      // Tap on antigravity agent opens the terminal screen
      await tester.tap(find.text('antigravity-refactor'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(client.selectedPaneId, equals('w1:p2'));
      // Back button appears in TerminalScreen
      expect(find.byIcon(Icons.arrow_back), findsOneWidget);

      // Tapping back returns to AgentsHomeScreen
      await tester.tap(find.byIcon(Icons.arrow_back));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(find.text('Connecting…'), findsOneWidget);

      // Long-press selects the agent; the top bar mutes it.
      await tester.longPress(find.text('antigravity-refactor'));
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('1'), findsOneWidget);
      await tester.tap(find.byTooltip('Mute'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('antigravity-refactor'), findsOneWidget);
      expect(client.isMuted('w1:p2', '10.0.0.1:7788'), isTrue);
      expect(find.byIcon(Icons.notifications_off_outlined), findsOneWidget);

      // Tapping an agent's icon selects it; then a tap adds another, and the top bar mutes both.
      final claudeTile = find.ancestor(of: find.text('claude-task'), matching: find.byType(ListTile));
      await tester.tap(find.descendant(of: claudeTile, matching: find.byType(AgentIcon)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.text('antigravity-refactor'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('2'), findsOneWidget);
      await tester.tap(find.byTooltip('Mute'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(client.isMuted('w1:p1'), isTrue);
      expect(client.isMuted('w1:p2'), isTrue);
      expect(find.text('Connecting…'), findsOneWidget); // the selection is over

      // Long-press selects it, and the top bar's Close closes it, with an Undo snackbar.
      await tester.longPress(find.text('antigravity-refactor'));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.byTooltip('Close'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 400)); // the snackbar
      expect(find.text('antigravity-refactor'), findsNothing);
      expect(find.text('Agent closed'), findsOneWidget);

      // Undo brings it back, the snackbar going with it.
      await tester.tap(find.text('Undo'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('antigravity-refactor'), findsOneWidget);
      expect(find.text('Agent closed'), findsNothing);

      // Picking both and closing the selection is undoable too, in one snackbar.
      final claudeTile2 = find.ancestor(of: find.text('claude-task'), matching: find.byType(ListTile));
      await tester.tap(find.descendant(of: claudeTile2, matching: find.byType(AgentIcon)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.text('antigravity-refactor'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.byTooltip('Close'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text('claude-task'), findsNothing);
      expect(find.text('antigravity-refactor'), findsNothing);
      expect(find.text('Agents closed'), findsOneWidget);

      await tester.tap(find.text('Undo'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text('claude-task'), findsOneWidget);
      expect(find.text('antigravity-refactor'), findsOneWidget);
      expect(find.text('Agents closed'), findsNothing);
    });

    testWidgets('Agent timestamps update when state changes and format correctly in AgentsHomeScreen', (tester) async {
      SharedPreferences.setMockInitialValues({'last_seen_changelog': changelog.first.$1});
      final client = HerdrClientService()
        ..setMachines(['10.0.0.1:7788'], [])
        ..configure('10.0.0.1:7788', connect: false)
        ..setConnectedForTesting('10.0.0.1:7788', true);

      SessionSnapshot snap(int? seq, String status) => SessionSnapshot.fromJson({
            'workspaces': [
              {'workspace_id': 'w1', 'label': 'ws1', 'active_tab_id': 'w1:t1'}
            ],
            'tabs': [
              {'tab_id': 'w1:t1', 'workspace_id': 'w1', 'number': 1, 'label': 'main'}
            ],
            'panes': [
              {
                'pane_id': 'w1:p1',
                'workspace_id': 'w1',
                'tab_id': 'w1:t1',
                'terminal_title': 'agent-task',
                'agent_status': status,
              }
            ],
            'agents': [
              {
                'name': 'claude',
                'pane_id': 'w1:p1',
                'status': status,
                'state_change_seq': seq,
              }
            ],
          });

      // No status time yet: none shown
      client.setSnapshotForTesting(snap(null, 'working'));
      expect(client.changedAt('w1:p1'), isNull);

      await tester.pumpWidget(MaterialApp(
        home: HerdrMobileApp(client: client),
      ));
      await tester.pump();

      // herdr-core's status time is when it changed
      final at = DateTime.now().millisecondsSinceEpoch;
      client.setSnapshotForTesting(snap(at, 'blocked'));
      expect(client.changedAt('w1:p1'), DateTime.fromMillisecondsSinceEpoch(at));

      await tester.pump();
      expect(find.text('agent-task'), findsOneWidget);
      expect(find.text('ws1 · main'), findsOneWidget);
      // Under its section's title, its time on the description's line and its status mark on the space's.
      expect(find.text('Needs you  1'), findsOneWidget);
      expect(find.text('<1m'), findsOneWidget);
      expect(tester.getCenter(find.text('<1m')).dy, closeTo(tester.getCenter(find.text('agent-task')).dy, 3.0));
      expect(tester.getCenter(find.byType(StatusGlyph)).dy, closeTo(tester.getCenter(find.text('ws1 · main')).dy, 3.0));
      expect(tester.getTopLeft(find.text('Needs you  1')).dy, lessThan(tester.getTopLeft(find.text('agent-task')).dy));
    });

    test('Agent titles lose their agent tags, and the agent is named by its program', () {
      String title(String t) => PaneModel.fromJson({'terminal_title_stripped': t, 'cwd': '/src/my-repo'}).terminalTitle;
      expect(title('OC | Fix scroll'), 'Fix scroll');
      expect(title('Tab sizes - grok'), 'Tab sizes');
      expect(title('Claude Code'), '');
      expect(title('my-repo'), '');
      expect(title('xicu@host:~/src/my-repo'), 'xicu@host:~/src/my-repo');
      expect(AgentModel.fromJson({'agent': 'opencode', 'name': 'scrollprobe', 'pane_id': 'p'}).name, 'opencode');
    });

    testWidgets("An agent's status is a mark on its row's right, not a ring on its logo", (tester) async {
      SharedPreferences.setMockInitialValues({'last_seen_changelog': changelog.first.$1});
      final client = HerdrClientService()
        ..setMachines(['10.0.0.1:7788'], [])
        ..configure('10.0.0.1:7788', connect: false)
        ..setConnectedForTesting('10.0.0.1:7788', true);

      final snap = SessionSnapshot.fromJson({
        'workspaces': [
          {'workspace_id': 'w1', 'label': 'ws1', 'active_tab_id': 'w1:t1'}
        ],
        'tabs': [
          {'tab_id': 'w1:t1', 'workspace_id': 'w1', 'number': 1, 'label': 'main'}
        ],
        'panes': [
          {
            'pane_id': 'w1:p1',
            'workspace_id': 'w1',
            'tab_id': 'w1:t1',
            'terminal_title': 'agent-task',
            'agent_status': 'working',
          }
        ],
        'agents': [
          {
            'name': 'claude',
            'pane_id': 'w1:p1',
            'status': 'working',
          }
        ],
      });

      client.setSnapshotForTesting(snap);
      await tester.pumpWidget(MaterialApp(home: HerdrMobileApp(client: client)));
      await tester.pump();

      final avatarFinder = find.byType(AgentIcon);
      expect(avatarFinder, findsOneWidget);
      expect(tester.widget<StatusGlyph>(find.byType(StatusGlyph)).status, 'working');
      expect(find.descendant(of: find.byType(StatusGlyph), matching: find.byType(CircularProgressIndicator)),
          findsOneWidget);
    });

    testWidgets('Draft status is shown when draft message exists on the message terminal and clears when removed',
        (tester) async {
      SharedPreferences.setMockInitialValues({'last_seen_changelog': changelog.first.$1});
      TerminalScreen.clearDraftsForTesting();
      final client = HerdrClientService()
        ..setMachines(['10.0.0.1:7788'], [])
        ..configure('10.0.0.1:7788', connect: false);

      final snap = SessionSnapshot.fromJson({
        'workspaces': [
          {'workspace_id': 'w1', 'label': 'ws1', 'active_tab_id': 'w1:t1'}
        ],
        'tabs': [
          {'tab_id': 'w1:t1', 'workspace_id': 'w1', 'number': 1, 'label': 'main'}
        ],
        'panes': [
          {
            'pane_id': 'w1:p1',
            'workspace_id': 'w1',
            'tab_id': 'w1:t1',
            'terminal_title': 'agent-task',
            'agent_status': 'working',
          }
        ],
        'agents': [
          {
            'name': 'claude',
            'pane_id': 'w1:p1',
            'status': 'working',
          }
        ],
      });

      client.setSnapshotForTesting(snap);
      await tester.pumpWidget(MaterialApp(home: HerdrMobileApp(client: client)));
      Future<void> settle() async {
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
      }

      await settle();

      expect(find.text('Working  1'), findsOneWidget);
      expect(find.text('Draft'), findsNothing);

      // Open terminal and type a message into the message box
      await tester.tap(find.widgetWithText(ListTile, 'agent-task'));
      await settle();

      final messageBox = find.descendant(of: find.byType(TerminalScreen), matching: find.byType(TextField));
      await tester.enterText(messageBox, 'Unsent draft text');
      await settle();

      // Navigate back to home screen
      await tester.tap(find.byIcon(Icons.arrow_back));
      await settle();
      await settle();

      // "Draft" is shown in draftColor, darker on the light theme, beside its status
      expect(find.text('Draft'), findsOneWidget);
      final draftText = tester.widget<Text>(find.text('Draft'));
      expect(draftText.style?.color, AgentStatus.readable(tester.element(find.text('Draft')), AgentStatus.draftColor));

      // Reopen terminal, clear text, and navigate back
      await tester.tap(find.widgetWithText(ListTile, 'agent-task'));
      await settle();

      final messageBox2 = find.descendant(of: find.byType(TerminalScreen), matching: find.byType(TextField));
      await tester.enterText(messageBox2, '');
      await settle();

      await tester.tap(find.byIcon(Icons.arrow_back));
      await settle();
      await settle();

      expect(find.text('Draft'), findsNothing);
    });

    testWidgets('Neither top bar shows the machine: it is under Machines',
        (tester) async {
      SharedPreferences.setMockInitialValues({'last_seen_changelog': changelog.first.$1});
      final client = HerdrClientService()
        ..setMachines(['10.0.0.1:7788'], ['10.0.0.1:7788=MacBook Pro'])
        ..configure('10.0.0.1:7788', connect: false);

      final snap = SessionSnapshot.fromJson({
        'workspaces': [
          {'workspace_id': 'w1', 'label': 'ws1', 'active_tab_id': 'w1:t1', 'git_branch': 'feat-test'}
        ],
        'tabs': [
          {'tab_id': 'w1:t1', 'workspace_id': 'w1', 'number': 1, 'label': 'main'}
        ],
        'panes': [
          {
            'pane_id': 'w1:p1',
            'workspace_id': 'w1',
            'tab_id': 'w1:t1',
            'terminal_title': 'agent-task',
            'agent_status': 'working',
          }
        ],
        'agents': [
          {
            'name': 'claude',
            'pane_id': 'w1:p1',
            'status': 'working',
          }
        ],
      });
      client.setSnapshotForTesting(snap);

      await tester.pumpWidget(MaterialApp(home: AgentsHomeScreen(client: client)));
      Future<void> settle() async {
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
      }

      await settle();

      // The home screen has Machines in its bottom bar, not a chip
      expect(find.byType(ActionChip), findsNothing);
      expect(find.descendant(of: find.byType(NavigationBar), matching: find.text('Machines')), findsOneWidget);

      // Open conversation / terminal screen
      await tester.tap(find.text('agent-task'));
      await settle();

      // Nor does the terminal's
      expect(find.byType(ActionChip), findsNothing);
      expect(find.text('MacBook Pro'), findsNothing);
    });

    testWidgets('AgentsHomeScreen displays workspace · machine in agent subtitle', (tester) async {
      SharedPreferences.setMockInitialValues({'last_seen_changelog': changelog.first.$1});
      final client = HerdrClientService()
        ..setMachines(['10.0.0.1:7788', '10.0.0.2:7788'], ['10.0.0.1:7788=MacBook', '10.0.0.2:7788=Server'])
        ..configure('10.0.0.1:7788', connect: false);

      final snap1 = SessionSnapshot.fromJson({
        'version': '0.9.3',
        'protocol': 22,
        'workspaces': [
          {
            'workspace_id': 'w1',
            'number': 1,
            'label': 'herdr-mobile',
            'git_branch': 'feat-home',
            'pane_count': 2,
            'tab_count': 2,
            'active_tab_id': 'w1:t1',
            'agent_status': 'working',
          }
        ],
        'tabs': [
          {
            'tab_id': 'w1:t1',
            'workspace_id': 'w1',
            'number': 1,
            'label': 'feat-agents',
            'agent_status': 'working',
          },
          {
            'tab_id': 'w1:t2',
            'workspace_id': 'w1',
            'number': 2,
            'label': 'bugfix',
            'agent_status': 'idle',
          }
        ],
        'panes': [
          {
            'pane_id': 'w1:p1',
            'terminal_id': 'term_1',
            'workspace_id': 'w1',
            'tab_id': 'w1:t1',
            'focused': true,
            'terminal_title': 'agent-task',
            'agent_status': 'working',
          }
        ],
        'agents': [
          {
            'name': 'claude',
            'pane_id': 'w1:p1',
            'status': 'working',
          }
        ],
      });
      client.setSnapshotForTesting(snap1, '10.0.0.1:7788');

      await tester.pumpWidget(MaterialApp(home: AgentsHomeScreen(client: client)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      // With multiple machines: workspace · the name a person gave it · machine
      expect(find.text('herdr-mobile · feat-agents · MacBook'), findsOneWidget);
    });

    testWidgets('Hide message bar option in settings hides the message bar in TerminalScreen',
        (tester) async {
      SharedPreferences.setMockInitialValues({'last_seen_changelog': changelog.first.$1});
      final client = HerdrClientService()
        ..setMachines(['10.0.0.1:7788'], [])
        ..configure('10.0.0.1:7788', connect: false);

      final snap = SessionSnapshot.fromJson({
        'workspaces': [
          {'workspace_id': 'w1', 'label': 'ws1', 'active_tab_id': 'w1:t1'}
        ],
        'tabs': [
          {'tab_id': 'w1:t1', 'workspace_id': 'w1', 'number': 1, 'label': 'main'}
        ],
        'panes': [
          {
            'pane_id': 'w1:p1',
            'workspace_id': 'w1',
            'tab_id': 'w1:t1',
            'terminal_title': 'agent-task',
            'agent_status': 'working',
          }
        ],
        'agents': [
          {
            'name': 'claude',
            'pane_id': 'w1:p1',
            'status': 'working',
          }
        ],
      });
      client.setSnapshotForTesting(snap);

      // Verify SettingsScreen has "Hide message bar" switch
      await tester.pumpWidget(MaterialApp(home: SettingsScreen(client: client)));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Message bar'));
      await tester.pumpAndSettle();
      final switchTile = find.widgetWithText(SwitchListTile, 'Hide message bar');
      await tester.scrollUntilVisible(switchTile, 200);
      await tester.pumpAndSettle();
      expect(switchTile, findsOneWidget);
      expect(client.hideMessageTerminal, isFalse);

      // Toggle switch to hide message terminal
      await tester.tap(switchTile);
      await tester.pumpAndSettle();
      expect(client.hideMessageTerminal, isTrue);

      client.setChatByDefault(false); // a chat has no control keys
      // In TerminalScreen, the message terminal (TextField) should not be rendered
      await tester.pumpWidget(MaterialApp(home: TerminalScreen(client: client)));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byType(TextField), findsNothing);
      expect(find.text('Esc'), findsNothing);

      // Toggle back in client
      client.setHideMessageTerminal(false);
      await tester.pumpWidget(MaterialApp(home: TerminalScreen(client: client)));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byType(TextField), findsOneWidget);
      expect(find.text('Esc'), findsOneWidget);
    });

    testWidgets('SettingsScreen shows the app version in its top bar and opens What\'s new on tap', (tester) async {
      final client = HerdrClientService();
      await tester.pumpWidget(MaterialApp(home: SettingsScreen(client: client)));
      await tester.pumpAndSettle();

      final versionButton = find.descendant(
        of: find.byType(AppBar),
        matching: find.text('v${changelog.first.$1}'),
      );
      expect(versionButton, findsOneWidget);
      await tester.tap(versionButton);
      await tester.pumpAndSettle();
      expect(find.byType(ChangelogView), findsOneWidget);
    });

    testWidgets('SettingsScreen displays notification options when alerts are enabled', (tester) async {
      final client = HerdrClientService();
      client.setAlerts(true);

      await tester.pumpWidget(MaterialApp(home: SettingsScreen(client: client)));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Notifications'));
      await tester.pumpAndSettle();
      expect(find.text('Agent alerts'), findsOneWidget);
      expect(find.text('Needs you'), findsOneWidget);
      expect(find.text('Finished'), findsOneWidget);

      // Verify toggling options updates client state
      expect(client.alertBlocked, isTrue);
      await tester.tap(find.widgetWithText(SwitchListTile, 'Needs you'));
      await tester.pumpAndSettle();
      expect(client.alertBlocked, isFalse);

      if (Platform.isLinux) {
        await tester.scrollUntilVisible(find.widgetWithText(SwitchListTile, 'Sound'), 100);
        await tester.pumpAndSettle();
        expect(client.alertSound, isTrue);
        await tester.tap(find.widgetWithText(SwitchListTile, 'Sound'));
        await tester.pumpAndSettle();
        expect(client.alertSound, isFalse);

        expect(client.alertDesktop, isTrue);
        await tester.scrollUntilVisible(find.widgetWithText(SwitchListTile, 'Desktop notifications'), 100);
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(SwitchListTile, 'Desktop notifications'));
        await tester.pumpAndSettle();
        expect(client.alertDesktop, isFalse);
      }
    });

    testWidgets('Ctrl + and Ctrl - change terminal zoom on Linux/desktop', (tester) async {
      final client = HerdrClientService();
      client.setFontSize(14);
      final snap = SessionSnapshot.fromJson({
        'version': '0.9.3',
        'protocol': 22,
        'focused_workspace_id': 'w1',
        'focused_tab_id': 'w1:t1',
        'focused_pane_id': 'w1:p1',
        'workspaces': [
          {
            'workspace_id': 'w1',
            'number': 1,
            'label': 'main',
            'focused': true,
            'pane_count': 1,
            'tab_count': 1,
            'active_tab_id': 'w1:t1',
            'agent_status': 'unknown',
          }
        ],
        'tabs': [
          {
            'tab_id': 'w1:t1',
            'workspace_id': 'w1',
            'number': 1,
            'label': 'tab1',
            'focused': true,
            'pane_count': 1,
            'agent_status': 'unknown',
          }
        ],
        'panes': [
          {
            'pane_id': 'w1:p1',
            'terminal_id': 'term_1',
            'workspace_id': 'w1',
            'tab_id': 'w1:t1',
            'focused': true,
            'terminal_title': 'agent',
            'agent_status': 'working',
          }
        ],
        'agents': [
          {
            'name': 'coder',
            'pane_id': 'w1:p1',
            'status': 'working',
          }
        ],
      });
      client.setSnapshotForTesting(snap);
      client.selectPane('w1:p1');

      await tester.pumpWidget(MaterialApp(home: TerminalScreen(client: client)));
      await tester.pump(const Duration(milliseconds: 300));

      expect(client.fontSize, equals(14.0));

      // Press Ctrl + (equal key) to zoom in
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.equal);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
      expect(client.fontSize, equals(15.0));

      // Press Ctrl + (numpadAdd key) to zoom in
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.numpadAdd);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
      expect(client.fontSize, equals(16.0));

      // Press Ctrl - to zoom out
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.minus);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
      expect(client.fontSize, equals(15.0));

      // Press Ctrl 0 to reset zoom to 14
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.digit0);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
      expect(client.fontSize, equals(14.0));

      // Pressing minus without Ctrl should not change font size
      await tester.sendKeyEvent(LogicalKeyboardKey.minus);
      await tester.pump();
      expect(client.fontSize, equals(14.0));
    });

    test('AgentUsage reads a herdr-usage.v1 entry', () {
      final now = DateTime.now();
      final agent = AgentModel.fromJson({
        'name': 'claude',
        'pane_id': 't1',
        'usage': {
          'at': now.millisecondsSinceEpoch,
          'limitsAt': now.millisecondsSinceEpoch,
          'usage': {
            'tier_label': 'Team',
            'limits': [
              {'label': 'Session (5-hour)', 'percent': 0.52, 'resets_at': now.add(const Duration(hours: 2)).toIso8601String()},
              {'label': 'Weekly (7-day)', 'percent': 0.47, 'resets_at': now.add(const Duration(days: 3)).toIso8601String()},
              // Not the headline: a passed window, extra usage, a balance.
              {'label': 'Weekly · Opus', 'percent': 0.99, 'resets_at': now.subtract(const Duration(hours: 1)).toIso8601String()},
              {'label': 'Extra usage', 'percent': 0.95, 'detail': r'$47.50 of $50.00', 'bar': false},
              {'label': 'Balance', 'percent': 0, 'title': r'$12.34'},
            ],
            'today_tokens': 105691105,
            'today_prompts': 645,
            'reset_note': '1 limit reset available',
          },
        },
      });
      final usage = agent.usage!;
      expect(usage.tierLabel, equals('Team'));
      expect(usage.limits.length, equals(5));
      expect(usage.highestPercent, equals(0.52));
      expect(usage.limits[0].elapsed, closeTo(0.6, 0.01));
      expect(usage.limits[2].expired, isTrue);
      expect(usage.limits[3].detail, equals(r'$47.50 of $50.00'));
      expect(usage.limits[4].title, equals(r'$12.34'));
      expect(usage.todayTokens, equals(105691105));
      expect(usage.todayPrompts, equals(645));
      expect(usage.resetNote, equals('1 limit reset available'));
      expect(usage.stale, isFalse);

      // A failed read keeps its last good numbers, dimmed; so does one over 15 minutes old.
      expect(AgentUsage.fromJson({'failed': true, 'usage': {}}).stale, isTrue);
      final old = DateTime.now().subtract(const Duration(minutes: 20)).millisecondsSinceEpoch;
      expect(AgentUsage.fromJson({'at': old, 'usage': {}}).stale, isTrue);
    });

    test('AgentUsage headline ignores only limits marked secondary', () {
      final usage = AgentUsage.fromJson({
        'usage': {
          'limits': [
            {'label': 'Session (5-hour)', 'percent': 0.4, 'primary': true},
            {'label': 'Claude Models Session', 'percent': 1.0, 'primary': false},
          ],
        },
      });
      expect(usage.highestPercent, equals(0.4));

      // Codex's per-model windows name their model, and still count.
      final codex = AgentUsage.fromJson({
        'usage': {
          'limits': [
            {'label': '5-hour window', 'percent': 0.2},
            {'label': 'Weekly · gpt-5-codex', 'percent': 0.7},
          ],
        },
      });
      expect(codex.highestPercent, equals(0.7));
    });

    testWidgets('TerminalScreen message box has quota bolt button that opens usage sheet', (tester) async {
      final client = HerdrClientService();
      final snap = SessionSnapshot.fromJson({
        'version': '0.9.3',
        'protocol': 22,
        'focused_workspace_id': 'w1',
        'focused_tab_id': 'w1:t1',
        'focused_pane_id': 'w1:p1',
        'workspaces': [
          {'workspace_id': 'w1', 'number': 1, 'label': 'main', 'active_tab_id': 'w1:t1', 'agent_status': 'working'},
        ],
        'tabs': [
          {'tab_id': 'w1:t1', 'workspace_id': 'w1', 'number': 1, 'label': 'Tab 1', 'agent_status': 'working'},
        ],
        'panes': [
          {'pane_id': 'w1:p1', 'workspace_id': 'w1', 'tab_id': 'w1:t1', 'focused': true, 'agent_status': 'working', 'terminal_title': 'Task'},
        ],
        'agents': [
          {
            'name': 'claude',
            'pane_id': 'w1:p1',
            'agent_status': 'working',
            'usage': {'usage': {
              'tier_label': 'Team Plan',
              'limits': [
                {
                  'label': 'Session (5-hour)',
                  'percent': 0.85,
                  'resets_at': DateTime.now().add(const Duration(hours: 2)).toIso8601String(),
                },
                {
                  'label': 'Weekly (7-day)',
                  'percent': 0.47,
                  'resets_at': DateTime.now().add(const Duration(days: 3, hours: 23, minutes: 15)).toIso8601String(),
                },
                {
                  'label': 'Monthly',
                  'percent': 0.10,
                  'resets_at': DateTime.now().add(const Duration(days: 4, minutes: 10)).toIso8601String(),
                },
              ],
              'today_tokens': 50000,
              'today_prompts': 10,
            }}
          }
        ],
      });
      client.setSnapshotForTesting(snap);
      client.selectPane('w1:p1');

      await tester.pumpWidget(MaterialApp(home: TerminalScreen(client: client)));
      await tester.pump(const Duration(milliseconds: 300));

      // The usage chip shows the remaining quota percentage
      final quotaFinder = find.text('15%');
      expect(find.descendant(of: find.byType(AppBar), matching: quotaFinder), findsNothing); // in the message box
      expect(quotaFinder, findsOneWidget);

      // Tap the quota chip to open the usage sheet
      await tester.tap(quotaFinder);
      // The working tab's spinner never settles.
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));

      expect(find.text('claude'), findsOneWidget);
      expect(find.text('Team Plan'), findsOneWidget);
      expect(find.byType(AgentIcon), findsWidgets);
      expect(find.text('Session (5-hour)'), findsOneWidget);
      expect(find.text('Weekly (7-day)'), findsOneWidget);
      expect(find.text('Resets in 3d 23h'), findsOneWidget);
      expect(find.text('Resets in 4d 0h'), findsOneWidget);
      expect(find.text('15% left'), findsOneWidget);
      expect(find.text('85% used · ahead of pace'), findsOneWidget);
      expect(find.text('Today: 50.0k tokens · 10 prompts'), findsOneWidget);
    });

    testWidgets('TerminalScreen hides usage chip when agent has no usage data', (tester) async {
      final client = HerdrClientService();
      final snap = SessionSnapshot.fromJson({
        'version': '0.9.3',
        'protocol': 22,
        'focused_workspace_id': 'w1',
        'focused_tab_id': 'w1:t1',
        'focused_pane_id': 'w1:p1',
        'workspaces': [
          {'workspace_id': 'w1', 'number': 1, 'label': 'main', 'active_tab_id': 'w1:t1', 'agent_status': 'working'},
        ],
        'tabs': [
          {'tab_id': 'w1:t1', 'workspace_id': 'w1', 'number': 1, 'label': 'Tab 1', 'agent_status': 'working'},
        ],
        'panes': [
          {'pane_id': 'w1:p1', 'workspace_id': 'w1', 'tab_id': 'w1:t1', 'focused': true, 'agent_status': 'working', 'terminal_title': 'Task'},
        ],
        'agents': [
          {
            'name': 'antigravity',
            'pane_id': 'w1:p1',
            'agent_status': 'working',
          }
        ],
      });
      client.setSnapshotForTesting(snap);
      client.selectPane('w1:p1');

      await tester.pumpWidget(MaterialApp(home: TerminalScreen(client: client)));
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.byTooltip('Usage and quotas'), findsNothing);
    });

    testWidgets('Composer has no recent messages button or menu', (tester) async {
      SharedPreferences.setMockInitialValues({
        'message_history': ['fix bug in layout', 'run tests'],
        'recent_commands': ['/help', '/clear'],
      });
      final client = HerdrClientService();
      final snap = SessionSnapshot.fromJson({
        'version': '0.9.3',
        'protocol': 22,
        'focused_workspace_id': 'w1',
        'focused_tab_id': 'w1:t1',
        'focused_pane_id': 'w1:p1',
        'workspaces': [
          {'workspace_id': 'w1', 'number': 1, 'label': 'main', 'active_tab_id': 'w1:t1', 'agent_status': 'idle'},
        ],
        'tabs': [
          {'tab_id': 'w1:t1', 'workspace_id': 'w1', 'number': 1, 'label': 'Tab 1', 'agent_status': 'idle'},
        ],
        'panes': [
          {'pane_id': 'w1:p1', 'workspace_id': 'w1', 'tab_id': 'w1:t1', 'focused': true, 'agent_status': 'idle', 'terminal_title': ''},
        ],
        'agents': [],
      });
      client.setSnapshotForTesting(snap);
      client.selectPane('w1:p1');

      await tester.pumpWidget(MaterialApp(home: TerminalScreen(client: client)));
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.byTooltip('History and recent commands'), findsNothing);
      expect(find.text('Recent messages'), findsNothing);
      expect(find.byTooltip('Model'), findsNothing);
      expect(find.byTooltip('Attach file'), findsOneWidget);
      expect(find.text('Esc'), findsOneWidget);
      TerminalScreen.clearDraftsForTesting();
    });

    testWidgets('Arrow Up/Down in message TextField navigates history', (tester) async {
      SharedPreferences.setMockInitialValues({'message_history': ['first command', 'second command']});
      final client = HerdrClientService();
      final snap = SessionSnapshot.fromJson({
        'version': '0.9.3',
        'protocol': 22,
        'focused_workspace_id': 'w1',
        'focused_tab_id': 'w1:t1',
        'focused_pane_id': 'w1:p1',
        'workspaces': [
          {'workspace_id': 'w1', 'number': 1, 'label': 'main', 'active_tab_id': 'w1:t1', 'agent_status': 'idle'},
        ],
        'tabs': [
          {'tab_id': 'w1:t1', 'workspace_id': 'w1', 'number': 1, 'label': 'Tab 1', 'agent_status': 'idle'},
        ],
        'panes': [
          {'pane_id': 'w1:p1', 'workspace_id': 'w1', 'tab_id': 'w1:t1', 'focused': true, 'agent_status': 'idle', 'terminal_title': ''},
        ],
        'agents': [],
      });
      client.setSnapshotForTesting(snap);
      client.selectPane('w1:p1');

      await tester.pumpWidget(MaterialApp(home: TerminalScreen(client: client)));
      await tester.pump(const Duration(milliseconds: 300));

      final textField = find.byType(TextField);
      await tester.tap(textField);
      await tester.pump();

      // Press Arrow Up to get first history entry
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pump();
      expect(find.text('first command'), findsOneWidget);

      // Press Arrow Up to get second history entry
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pump();
      expect(find.text('second command'), findsOneWidget);

      // Press Arrow Down to go back to first history entry
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      expect(find.text('first command'), findsOneWidget);

      // Press Arrow Down to go back to empty draft
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      expect(find.text('first command'), findsNothing);
    });

    testWidgets('Ctrl+V with an empty clipboard pastes nothing', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final client = HerdrClientService();
      final snap = SessionSnapshot.fromJson({
        'version': '0.9.3',
        'protocol': 22,
        'focused_workspace_id': 'w1',
        'focused_tab_id': 'w1:t1',
        'focused_pane_id': 'w1:p1',
        'workspaces': [
          {'workspace_id': 'w1', 'number': 1, 'label': 'main', 'active_tab_id': 'w1:t1', 'agent_status': 'idle'},
        ],
        'tabs': [
          {'tab_id': 'w1:t1', 'workspace_id': 'w1', 'number': 1, 'label': 'Tab 1', 'agent_status': 'idle'},
        ],
        'panes': [
          {'pane_id': 'w1:p1', 'workspace_id': 'w1', 'tab_id': 'w1:t1', 'focused': true, 'agent_status': 'idle', 'terminal_title': ''},
        ],
        'agents': [],
      });
      client.setSnapshotForTesting(snap);
      client.selectPane('w1:p1');

      await tester.pumpWidget(MaterialApp(home: TerminalScreen(client: client)));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.byType(TextField));
      await tester.pump();

      // No text clipboard and (in tests) no connection: the field's own paste finds nothing,
      // and the image path bails before touching the clipboard tools. No error shows.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(tester.widget<TextField>(find.byType(TextField)).controller?.text ?? '', isEmpty);
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('Ctrl+V with clipboard text pastes the text once', (tester) async {
      SharedPreferences.setMockInitialValues({});
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.getData') return {'text': 'hello'};
        return null;
      });
      final client = HerdrClientService();
      final snap = SessionSnapshot.fromJson({
        'version': '0.9.3',
        'protocol': 22,
        'focused_workspace_id': 'w1',
        'focused_tab_id': 'w1:t1',
        'focused_pane_id': 'w1:p1',
        'workspaces': [
          {'workspace_id': 'w1', 'number': 1, 'label': 'main', 'active_tab_id': 'w1:t1', 'agent_status': 'idle'},
        ],
        'tabs': [
          {'tab_id': 'w1:t1', 'workspace_id': 'w1', 'number': 1, 'label': 'Tab 1', 'agent_status': 'idle'},
        ],
        'panes': [
          {'pane_id': 'w1:p1', 'workspace_id': 'w1', 'tab_id': 'w1:t1', 'focused': true, 'agent_status': 'idle', 'terminal_title': ''},
        ],
        'agents': [],
      });
      client.setSnapshotForTesting(snap);
      client.selectPane('w1:p1');

      await tester.pumpWidget(MaterialApp(home: TerminalScreen(client: client)));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.byType(TextField));
      await tester.pump();

      // Text wins: the field pastes it, and the image path stands down (no @-reference, no error).
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(tester.widget<TextField>(find.byType(TextField)).controller?.text, 'hello');
      expect(find.text('@'), findsNothing);
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('Shift+Enter in message TextField inserts newline, Enter sends message', (tester) async {
      final client = HerdrClientService();
      final snap = SessionSnapshot.fromJson({
        'version': '0.9.3',
        'protocol': 22,
        'focused_workspace_id': 'w1',
        'focused_tab_id': 'w1:t1',
        'focused_pane_id': 'w1:p1',
        'workspaces': [
          {'workspace_id': 'w1', 'number': 1, 'label': 'main', 'active_tab_id': 'w1:t1', 'agent_status': 'idle'},
        ],
        'tabs': [
          {'tab_id': 'w1:t1', 'workspace_id': 'w1', 'number': 1, 'label': 'Tab 1', 'agent_status': 'idle'},
        ],
        'panes': [
          {'pane_id': 'w1:p1', 'workspace_id': 'w1', 'tab_id': 'w1:t1', 'focused': true, 'agent_status': 'idle', 'terminal_title': ''},
        ],
        'agents': [],
      });
      client.setSnapshotForTesting(snap);
      client.setConnectedForTesting(client.machine, true);
      client.selectPane('w1:p1');

      await tester.pumpWidget(MaterialApp(home: TerminalScreen(client: client)));
      await tester.pump(const Duration(milliseconds: 300));

      final textField = find.byType(TextField);
      await tester.tap(textField);
      await tester.enterText(textField, 'line 1');
      await tester.pump();

      // Press ShiftLeft + Enter to insert a newline
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pump();

      var editableText = tester.widget<EditableText>(find.byType(EditableText));
      expect(editableText.controller.text, equals('line 1\n'));

      // Type line 2
      await tester.enterText(textField, 'line 1\nline 2');
      await tester.pump();

      // Press ShiftRight + Enter to insert another newline
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftRight);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftRight);
      await tester.pump();

      // Press Enter alone to insert a newline in message bar
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();

      editableText = tester.widget<EditableText>(find.byType(EditableText));
      expect(editableText.controller.text, equals('line 1\nline 2\n\n'));

      // Tapping the send button sends the message
      await tester.tap(find.byTooltip('Send'));
      await tester.pump(const Duration(milliseconds: 200));

      editableText = tester.widget<EditableText>(find.byType(EditableText));
      expect(editableText.controller.text, equals(''));
    });

    testWidgets('TerminalView Shift+Enter sends newline', (tester) async {
      final client = HerdrClientService();
      final snap = SessionSnapshot.fromJson({
        'version': '0.9.3',
        'protocol': 22,
        'focused_workspace_id': 'w1',
        'focused_tab_id': 'w1:t1',
        'focused_pane_id': 'w1:p1',
        'workspaces': [
          {'workspace_id': 'w1', 'number': 1, 'label': 'main', 'active_tab_id': 'w1:t1', 'agent_status': 'idle'},
        ],
        'tabs': [
          {'tab_id': 'w1:t1', 'workspace_id': 'w1', 'number': 1, 'label': 'Tab 1', 'agent_status': 'idle'},
        ],
        'panes': [
          {'pane_id': 'w1:p1', 'workspace_id': 'w1', 'tab_id': 'w1:t1', 'focused': true, 'agent_status': 'idle', 'terminal_title': ''},
        ],
        'agents': [],
      });
      client.setSnapshotForTesting(snap);
      client.setConnectedForTesting(client.machine, true);
      client.selectPane('w1:p1');

      await tester.pumpWidget(MaterialApp(home: TerminalScreen(client: client)));
      await tester.pump(const Duration(milliseconds: 300));

      final terminalView = find.byType(TerminalView);
      await tester.tap(terminalView);
      await tester.pump(const Duration(milliseconds: 350));
      // Focus the terminal directly to exercise its hardware key handler.
      final termFocus = tester.widget<TerminalView>(terminalView).focusNode!;
      termFocus.canRequestFocus = true;
      termFocus.requestFocus();
      await tester.pump(const Duration(milliseconds: 350));

      // What xterm itself would type: Shift+Enter is the screen's newline, never xterm's Enter (\r).
      final typed = <String>[];
      tester.widget<TerminalView>(terminalView).terminal.onOutput = typed.add;
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pump(const Duration(milliseconds: 350));
      expect(typed, isEmpty);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      expect(typed, ['\r']);
    });

    testWidgets('Ctrl+C copies the terminal selection, and only without one does xterm see it', (tester) async {
      SharedPreferences.setMockInitialValues({'last_seen_changelog': changelog.first.$1});
      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String;
        return null;
      });
      final client = HerdrClientService()
        ..setMachines(['100.1.2.3:7788'], [])
        ..setSnapshotForTesting(twoWorkspaces())
        ..selectPane('w1:p1');
      await tester.pumpWidget(MaterialApp(home: TerminalScreen(client: client)));
      await tester.pump(const Duration(milliseconds: 300));
      // The terminal's focus, as its keyboard button gives it. A pointer-down would gate that away
      // ([_gateKeyboard]), so the selection is made through the controller instead of a press.
      tester.state<TerminalViewState>(find.byType(TerminalView)).requestKeyboard();
      await tester.pump();

      final view = tester.widget<TerminalView>(find.byType(TerminalView));
      final typed = <String>[];
      view.terminal.write('hello brave new world');
      await tester.pump();
      view.terminal.onOutput = typed.add;
      final buffer = view.terminal.buffer;
      view.controller!.setSelection(
        buffer.createAnchorFromOffset(const CellOffset(0, 0)),
        buffer.createAnchorFromOffset(const CellOffset(5, 0)),
      );
      await tester.pump();
      expect(find.text('Copy'), findsOneWidget);

      // Omarchy's Super+C arrives as a synthesized Ctrl+C: a selection copies, as in VS Code.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
      expect(copied, 'hello');
      expect(typed, isEmpty);

      // With nothing selected it stays xterm's interrupt.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
      expect(typed, ['\x03']);
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets("Omarchy's Super+C never interrupts the pane", (tester) async {
      SharedPreferences.setMockInitialValues({'last_seen_changelog': changelog.first.$1});
      final client = HerdrClientService()
        ..setMachines(['100.1.2.3:7788'], [])
        ..setSnapshotForTesting(twoWorkspaces())
        ..selectPane('w1:p1');
      await tester.pumpWidget(MaterialApp(home: TerminalScreen(client: client)));
      await tester.pump(const Duration(milliseconds: 300));
      tester.state<TerminalViewState>(find.byType(TerminalView)).requestKeyboard();
      await tester.pump();

      final view = tester.widget<TerminalView>(find.byType(TerminalView));
      final typed = <String>[];
      view.terminal.write('hello brave new world');
      await tester.pump();
      view.terminal.onOutput = typed.add;

      // Omarchy's Super+C arrives as a Ctrl+C whose Control key event the desktop synthesized,
      // since no Control key was pressed. With nothing selected that must stay a no-op rather
      // than reaching the pane as an interrupt.
      await sendSynthesizedControl(tester);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyC, character: 'c');
      await tester.pump();
      expect(typed, isEmpty);

      // With a selection it copies, like the real Ctrl+C.
      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String;
        return null;
      });
      final buffer = view.terminal.buffer;
      view.controller!.setSelection(
        buffer.createAnchorFromOffset(const CellOffset(0, 0)),
        buffer.createAnchorFromOffset(const CellOffset(5, 0)),
      );
      await tester.pump();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyC, character: 'c');
      await tester.pump();
      expect(copied, 'hello');
      expect(typed, isEmpty);

      // A real Ctrl+C, whose own Control key is pressed, still interrupts.
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyC);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyC, character: 'c');
      await tester.pump();
      expect(typed, ['\x03']);
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('Send button is not made larger when multiline', (tester) async {
      TerminalScreen.clearDraftsForTesting();
      final client = HerdrClientService();
      final snap = SessionSnapshot.fromJson({
        'version': '0.9.3',
        'protocol': 22,
        'focused_workspace_id': 'w1',
        'focused_tab_id': 'w1:t1',
        'focused_pane_id': 'w1:p1',
        'workspaces': [
          {'workspace_id': 'w1', 'number': 1, 'label': 'main', 'active_tab_id': 'w1:t1', 'agent_status': 'idle'},
        ],
        'tabs': [
          {'tab_id': 'w1:t1', 'workspace_id': 'w1', 'number': 1, 'label': 'Tab 1', 'agent_status': 'idle'},
        ],
        'panes': [
          {'pane_id': 'w1:p1', 'workspace_id': 'w1', 'tab_id': 'w1:t1', 'focused': true, 'agent_status': 'idle', 'terminal_title': ''},
        ],
        'agents': [],
      });
      client.setSnapshotForTesting(snap);
      client.selectPane('w1:p1');

      await tester.pumpWidget(MaterialApp(home: TerminalScreen(client: client)));
      await tester.pump(const Duration(milliseconds: 300));

      final textFieldFinder = find.byType(TextField);
      final sendButtonFinder = find.byTooltip('Enter');

      final initialSendButtonSize = tester.getSize(sendButtonFinder);

      // Enter multi-line text to make the message pill larger
      await tester.enterText(textFieldFinder, 'Line 1\nLine 2\nLine 3');
      await tester.pump();

      final multilineTextFieldSize = tester.getSize(textFieldFinder);
      final multilineSendButtonSize = tester.getSize(find.byTooltip('Send'));

      // Message pill grew larger, but send button did not grow
      expect(multilineTextFieldSize.height, greaterThan(initialSendButtonSize.height));
      expect(multilineSendButtonSize.height, equals(initialSendButtonSize.height));
    });

    test("herdr-core's terminals and the Herdr app's layout make the snapshot", () {
      const root = 'me@laptop';
      final client = HerdrClientService()..setMachines([root, '$root/m/vps'], []);
      Map term(String address, {String? state, String? app, int turn = 0, String cwd = '/home/me/proj', String? title}) => {
            'address': address,
            'state': 'live',
            'cwd': cwd,
            'title': title,
            'turn': turn,
            'status_ms': 1000,
            'status': state == null ? null : {'app': app ?? 'claude-code', 'state': state},
          };
      client.resetForTesting(root, [
        term('t1', state: 'working', title: 'Fixing the parser'),
        term('t2'),
        {...term('t3', state: 'blocked', app: 'opencode'), 'parent': 't1'}, // a sub-agent, in no tab
        {...term('t4', state: 'done'), 'state': 'finished'},
        term('vps/t1', state: 'error', app: 'codex'),
      ], {
        'spaces': [
          {
            'id': 'spc1',
            'name': '',
            'folder': '/home/me/proj',
            'tabs': [
              {
                'id': 'tb1',
                'name': '',
                'root': {
                  'type': 'row',
                  'children': [
                    {'type': 'block', 'id': 'p1', 'content': {'terminal': 't1'}},
                    {'type': 'block', 'id': 'p2', 'content': {'terminal': 't2'}},
                  ],
                },
              },
              {'id': 'tb2', 'name': 'logs', 'root': {'type': 'block', 'id': 'p4', 'content': {'terminal': 't4'}}},
            ],
          },
        ],
      });
      final s = client.snapshotOf(root)!;
      // An unnamed space is named after where its first terminal is, as the Herdr app does.
      expect(s.workspaces.single.displayName, 'proj');
      expect(s.workspaces.single.agentStatus, 'working'); // its tabs' most urgent agent
      expect(s.tabs.map((t) => t.displayName), ['Tab 1', 'logs']);
      expect(s.panes.map((p) => p.id), ['t1', 't2', 't3']); // finished t4 is gone
      expect(s.panes.firstWhere((p) => p.id == 't3').tabId, '');
      expect(s.panes.first.terminalTitle, 'Fixing the parser');
      expect({for (final a in s.agents) a.paneId: '${a.name} ${a.status}'}, {'t1': 'claude working', 't3': 'opencode blocked'});
      expect(client.changedAt('t1', root), DateTime.fromMillisecondsSinceEpoch(1000));
      // A machine the root's core reaches has its own terminals, by their local address; an error needs you.
      expect(client.snapshotOf('$root/m/vps')!.agents.single.paneId, 't1');
      expect(client.snapshotOf('$root/m/vps')!.agents.single.status, 'blocked');

      // Events keep it live.
      client.handleNotificationForTesting(root, {
        'method': 'event',
        'params': {'type': 'status', 'terminal': 't1', 'data': {'status': {'app': 'claude-code', 'state': 'done'}, 'reported': true}},
      });
      expect(client.snapshotOf(root)!.agentOf('t1')!.status, 'done');
      // A `done` the program reports is idle once its turn is viewed.
      client.handleNotificationForTesting(root, {
        'method': 'event',
        'params': {'type': 'labels', 'terminal': 't1', 'data': {'labels': {'herdr.seen': '0'}}},
      });
      expect(client.snapshotOf(root)!.agentOf('t1')!.status, 'idle');
      // A background shell it started still running, after its turn or waited on within it, is monitoring.
      client.handleNotificationForTesting(root, {
        'method': 'event',
        'params': {'type': 'status', 'terminal': 't1', 'data': {
          'status': {'app': 'claude-code', 'state': 'done'},
          'records': {'b1': {'app': 'claude-code', 'state': 'working', 'title': 'gh run watch'}},
          'reported': true,
        }},
      });
      expect(client.snapshotOf(root)!.agentOf('t1')!.status, 'monitoring');
      client.handleNotificationForTesting(root, {
        'method': 'event',
        'params': {'type': 'status', 'terminal': 't1', 'data': {
          'status': {'app': 'claude-code', 'state': 'working', 'msg': '1 shell still running'},
          'reported': true,
        }},
      });
      expect(client.snapshotOf(root)!.agentOf('t1')!.status, 'monitoring');
      client.handleNotificationForTesting(root, {
        'method': 'event',
        'params': {'type': 'status', 'terminal': 't1', 'data': {'status': {'app': 'claude-code', 'state': 'done'}, 'reported': true}},
      });
      expect(client.snapshotOf(root)!.agentOf('t1')!.status, 'idle');
      expect(client.changedAt('t1', root)!.isAfter(DateTime.fromMillisecondsSinceEpoch(1000)), isTrue);
      client.handleNotificationForTesting(root, {
        'method': 'event',
        'params': {'type': 'finished', 'terminal': 'vps/t1', 'data': {'reason': 'exited'}},
      });
      expect(client.snapshotOf('$root/m/vps')!.agents, isEmpty);
      client.handleNotificationForTesting(root, {
        'method': 'event',
        'params': {'type': 'created', 'terminal': 't9', 'data': term('t9', state: 'idle', app: 'pi')},
      });
      expect(client.snapshotOf(root)!.agentOf('t9')!.name, 'pi');
      client.handleNotificationForTesting(root, {'method': 'missed', 'params': {'seq': 9, 'terminals': [term('t1')]}});
      expect(client.snapshotOf(root)!.agents, isEmpty);
      expect(client.snapshotOf(root)!.panes.map((p) => p.id), ['t1']);
    });

    test("Terminals in none of the app's tabs: the phone's own in their space, others loose, children of none", () {
      const root = 'me@laptop';
      final client = HerdrClientService()..setMachines([root], []);
      Map term(String address, {Map? labels, String? parent}) =>
          {'address': address, 'state': 'live', 'cwd': '/home/me/proj', 'turn': 0, 'labels': labels, 'parent': parent};
      client.resetForTesting(root, [
        term('t1'),
        term('t2', labels: {HerdrClientService.spaceLabel: 'spc1'}), // made by the phone without the app
        term('t3', labels: {HerdrClientService.spaceLabel: 'gone'}), // its space was closed
        term('t4'), // an editor's shell
        {...term('t5', parent: 't1'), 'status': {'app': 'claude-code', 'state': 'working'}}, // a sub-agent
        term('t6', parent: 't1'), // a helper shell
      ], {
        'spaces': [
          {
            'id': 'spc1',
            'name': 'proj',
            'tabs': [
              {'id': 'tb1', 'name': '', 'root': {'type': 'block', 'id': 'p1', 'content': {'terminal': 't1'}}},
            ],
          },
        ],
      });
      final s = client.snapshotOf(root)!;
      expect(s.workspaces.map((w) => w.displayName), ['proj', 'proj']);
      expect(s.tabs.map((t) => '${t.workspaceId}/${t.id}'), [
        'spc1/tb1',
        'spc1/${HerdrClientService.termTab}t2',
        'loose:/home/me/proj/${HerdrClientService.termTab}t3',
        'loose:/home/me/proj/${HerdrClientService.termTab}t4',
      ]);
      expect(s.panes.map((p) => '${p.id}:${p.tabId}'),
          ['t1:tb1', 't2:term:t2', 't3:term:t3', 't4:term:t4', 't5:']); // the helper shell shows nowhere
    });

    test('Spaces with no live terminals are skipped', () {
      const root = 'me@raspi';
      final client = HerdrClientService()..setMachines([root], []);
      client.resetForTesting(root, [
        {'address': 't1w', 'state': 'finished', 'cwd': '/home/me', 'turn': 0},
        {'address': 't1z', 'state': 'live', 'cwd': '/home/me/proj', 'turn': 0},
      ], {
        'spaces': [
          {
            'id': 'stale',
            'name': '',
            'folder': '',
            'tabs': [
              {'id': 'tb-stale', 'name': '', 'root': {'type': 'block', 'id': 'p1', 'content': {'terminal': 't1w'}}},
            ],
          },
          {
            'id': 'live',
            'name': '',
            'folder': '/home/me/proj',
            'tabs': [
              {'id': 'tb-live', 'name': '', 'root': {'type': 'block', 'id': 'p2', 'content': {'terminal': 't1z'}}},
            ],
          },
        ],
      });
      final s = client.snapshotOf(root)!;
      expect(s.workspaces.map((w) => '${w.id}:${w.number}:${w.displayName}'), ['live:1:proj']);
      expect(s.tabs.map((t) => '${t.workspaceId}/${t.id}'), ['live/tb-live']);
    });

    test('Phone-made spaces without the Herdr app derive their name from their folder and support custom names', () {
      const root = 'me@server';
      final client = HerdrClientService()..setMachines([root], []);
      Map term(String address, String cwd, {Map? labels}) =>
          {'address': address, 'state': 'live', 'cwd': cwd, 'turn': 0, 'labels': labels};
      const spcHome = '${HerdrClientService.phoneSpace}1';
      const spcProj = '${HerdrClientService.phoneSpace}2';
      client.resetForTesting(root, [
        term('t1', '/home/me', labels: {HerdrClientService.spaceLabel: spcHome}),
        term('t2', '/home/me/herdr-mobile', labels: {HerdrClientService.spaceLabel: spcProj}),
        term('t3', '/home/me/herdr-mobile', labels: {HerdrClientService.spaceLabel: spcProj}),
        term('t4', '/tmp'), // an agent run without the app: a space of its folder
        term('t5', '/home/me'), // another, at home: not the phone-made space there
        term('t6', '/tmp'),
      ], null);
      var s = client.snapshotOf(root)!;
      expect(s.workspaces.map((w) => '${w.id}:${w.displayName}'), [
        '$spcHome:~',
        '$spcProj:herdr-mobile',
        '${HerdrClientService.looseSpace}/tmp:tmp',
        '${HerdrClientService.looseSpace}/home/me:~',
      ]);
      expect(s.tabs.map((t) => '${t.workspaceId}/${t.id}'), [
        '$spcHome/${HerdrClientService.termTab}t1',
        '$spcProj/${HerdrClientService.termTab}t2',
        '$spcProj/${HerdrClientService.termTab}t3',
        '${HerdrClientService.looseSpace}/tmp/${HerdrClientService.termTab}t4',
        '${HerdrClientService.looseSpace}/tmp/${HerdrClientService.termTab}t6',
        '${HerdrClientService.looseSpace}/home/me/${HerdrClientService.termTab}t5',
      ]);

      // Renaming via spaceNameLabel overrides the folder name; clearing it falls back to the folder name.
      client.handleNotificationForTesting(root, {
        'method': 'event',
        'params': {
          'type': 'labels',
          'terminal': 't2',
          'data': {'labels': {HerdrClientService.spaceLabel: spcProj, HerdrClientService.spaceNameLabel: 'Backend'}},
        },
      });
      s = client.snapshotOf(root)!;
      expect(s.workspaces.firstWhere((w) => w.id == spcProj).displayName, 'Backend');
      expect(s.workspaces.firstWhere((w) => w.id == spcProj).name, 'Backend');

      client.handleNotificationForTesting(root, {
        'method': 'event',
        'params': {
          'type': 'labels',
          'terminal': 't2',
          'data': {'labels': {HerdrClientService.spaceLabel: spcProj, HerdrClientService.spaceNameLabel: ''}},
        },
      });
      s = client.snapshotOf(root)!;
      expect(s.workspaces.firstWhere((w) => w.id == spcProj).displayName, 'herdr-mobile');
      expect(s.workspaces.firstWhere((w) => w.id == spcProj).name, '');

      // Changing foreground cwd updates the derived folder name, as herdr-app does.
      client.handleNotificationForTesting(root, {
        'method': 'event',
        'params': {'type': 'foreground', 'terminal': 't1', 'data': {'cwd': '/home/me/notes'}},
      });
      s = client.snapshotOf(root)!;
      expect(s.workspaces.firstWhere((w) => w.id == spcHome).displayName, 'notes');
    });

    test("The phone's terminals carry Herdr's space label, and stay the same space once Herdr places them", () async {
      const root = 'me@raspi', space = '${HerdrClientService.phoneSpace}1';
      final client = HerdrClientService()..setMachines([root], []);
      final terminals = [
        {
          'address': 't1',
          'state': 'live',
          'cwd': '/home/me/proj',
          'turn': 0,
          'labels': {
            HerdrClientService.oldSpaceLabel: space,
            HerdrClientService.spaceNameLabel: 'Backend',
            HerdrClientService.tabNameLabel: 'api',
          },
          'status': {'app': 'claude-code', 'state': 'working'},
        },
      ];
      client.resetForTesting(root, terminals);
      final labels = terminals.single['labels'] as Map;
      expect(labels[HerdrClientService.spaceLabel], space);
      expect(labels.containsKey(HerdrClientService.oldSpaceLabel), isFalse);
      var s = client.snapshotOf(root)!;
      expect((s.workspaces.single.id, s.workspaces.single.displayName, s.tabs.single.label), (space, 'Backend', 'api'));

      // As a Herdr window writes it: no names, and a tab of its own making.
      client.resetForTesting(root, terminals, {
        'spaces': [
          {
            'id': space,
            'name': '',
            'folder': '/home/me/proj',
            'tabs': [
              {
                'id': '${HerdrClientService.adoptedTab}t1',
                'name': '',
                'root': {
                  'type': 'row',
                  'children': [
                    {'type': 'block', 'id': 'adopt:p:t1', 'content': {'terminal': 't1'}},
                  ],
                },
              },
            ],
          },
        ],
      });
      s = client.snapshotOf(root)!;
      expect((s.workspaces.single.id, s.workspaces.single.displayName, s.tabs.single.label), (space, 'Backend', 'api'));
      expect(s.agents.single.paneId, 't1');
    });

    test("An agent's finished turn alerts once", () {
      const root = 'me@laptop';
      final calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(const MethodChannel('herdr/android'), (c) async {
        calls.add(c);
        return null;
      });
      final client = HerdrClientService()
        ..setMachines([root], [])
        ..setAlerts(true, ask: false);
      Map term(int turn, String state) => {
            'address': 't1',
            'state': 'live',
            'cwd': '/w',
            'turn': turn,
            'status': {'app': 'claude-code', 'state': state},
          };
      client.resetForTesting(root, [term(3, 'working')]);
      for (final (turn, state) in [(4, 'idle'), (4, 'idle'), (4, 'working')]) {
        client.handleNotificationForTesting(root, {
          'method': 'event',
          'params': {'type': 'turn', 'terminal': 't1', 'data': {'turn': turn, 'state': state}},
        });
        client.handleNotificationForTesting(root, {
          'method': 'event',
          'params': {'type': 'status', 'terminal': 't1', 'data': {'status': {'app': 'claude-code', 'state': state}}},
        });
      }
      final alerts = calls.where((c) => c.method == 'alert').toList();
      expect(alerts.length, 1);
      expect(alerts.single.arguments['title'], 'Claude finished');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(const MethodChannel('herdr/android'), null);
    });

    test("A pane's name is its block's title, and the phone's own tabs take their tab name label", () async {
      const root = 'me@laptop';
      final client = HerdrClientService()..setMachines([root], []);
      Map term(String address) => {'address': address, 'state': 'live', 'cwd': '/w', 'turn': 0};
      client.resetForTesting(root, [term('t1'), term('t2'), term('t3')], {
        'spaces': [
          {
            'id': 'spc1',
            'tabs': [
              {
                'id': 'tb1',
                'name': 'servers',
                'root': {
                  'type': 'row',
                  'children': [
                    {'type': 'block', 'id': 'p1', 'title': 'api', 'content': {'terminal': 't1'}},
                    {'type': 'block', 'id': 'p2', 'content': {'terminal': 't2'}},
                  ],
                },
              },
            ],
          },
        ],
      });
      final s = client.snapshotOf(root)!;
      expect(s.panes.firstWhere((p) => p.id == 't1').name, 'api');
      expect(s.panes.firstWhere((p) => p.id == 't2').name, '');
      expect(s.tabs.first.displayName, 'servers');
      expect(HerdrClientService.isAppTab('tb1'), isTrue);
      final own = s.tabs.firstWhere((t) => t.id != 'tb1'); // t3's own
      expect(HerdrClientService.isAppTab(own.id), isFalse);
      expect(own.label, '');

      await client.renameTab(own.id, 'shell');
      expect(client.snapshotOf(root)!.tabs.firstWhere((t) => t.id == own.id).label, 'shell');

      // A labels event (from herdr-core, or another client) wins over the local name too.
      client.handleNotificationForTesting(root, {
        'method': 'event',
        'params': {
          'type': 'labels',
          'terminal': 't3',
          'data': {'labels': {HerdrClientService.tabNameLabel: 'notes'}},
        },
      });
      expect(client.snapshotOf(root)!.tabs.firstWhere((t) => t.id == own.id).label, 'notes');

      await client.renameTab(own.id, '');
      expect(client.snapshotOf(root)!.tabs.firstWhere((t) => t.id == own.id).label, '');
    });

    test("Sub-agents list under their agent, in its section; a helper's done doesn't move it", () {
      const root = 'me@laptop';
      final client = HerdrClientService()..setMachines([root], []);
      Map term(String address, String state, {String? parent, int ms = 1000}) => {
            'address': address,
            'state': 'live',
            'cwd': '/w',
            'turn': 1,
            'status_ms': ms,
            'labels': {'herdr.seen': '0'},
            if (parent != null) 'parent': parent,
            'status': {'app': 'claude-code', 'state': state},
          };
      client.resetForTesting(root, [
        term('t1', 'working', ms: 3000),
        term('t2', 'idle', parent: 't1', ms: 2000), // a turn not read: done, its own news
        term('t3', 'working', ms: 4000),
        term('t4', 'blocked', parent: 't3'), // needs you: so does its agent's place
        term('t5', 'working', parent: 't4'), // a helper's helper
      ]);
      expect([for (final n in client.agentTree()) (n.row.$3.paneId, n.depth, n.section)], [
        ('t3', 0, 'blocked'),
        ('t4', 1, 'blocked'),
        ('t5', 2, 'blocked'),
        ('t1', 0, 'working'),
        ('t2', 1, 'working'),
      ]);
      expect(client.agentRows().map((r) => r.$3.paneId), ['t3', 't4', 't5', 't1', 't2']);
    });

    test('Pins (herdr.pinned) come first, and herdr.seen says what can be marked read or unread', () {
      const root = 'me@laptop';
      final client = HerdrClientService()..setMachines([root], []);
      Map term(String address, String state, int turn, Map labels) => {
            'address': address,
            'state': 'live',
            'cwd': '/w',
            'turn': turn,
            'status_ms': 1000,
            'labels': labels,
            'status': {'app': 'claude-code', 'state': state},
          };
      client.resetForTesting(root, [
        term('t1', 'idle', 2, {'herdr.seen': '2'}), // its last turn read
        term('t2', 'working', 0, {'herdr.pinned': '1'}),
        term('t3', 'idle', 1, {'herdr.seen': '0'}), // a turn not yet read: done
      ]);
      expect([for (final r in client.agentRows()) r.$3.paneId], ['t2', 't3', 't1']);
      expect(client.isPinned('t2', root), isTrue);
      expect(client.isRead('t1', root), isTrue);
      expect(client.isRead('t3', root), isFalse);
      expect(client.isRead('t2', root), isNull); // working: nothing to read yet

      // Unpinned elsewhere (an empty label is none), it takes its status's place again.
      client.handleNotificationForTesting(root, {
        'method': 'event',
        'params': {'type': 'labels', 'terminal': 't2', 'data': {'labels': {'herdr.pinned': ''}}},
      });
      expect(client.isPinned('t2', root), isFalse);
      expect([for (final r in client.agentRows()) r.$3.paneId], ['t3', 't2', 't1']);
    });

    test('HerdrClientService tab and workspace navigation and jumpToAttention', () {
      final client = HerdrClientService();
      final snap = SessionSnapshot.fromJson({
        'workspaces': [
          {'workspace_id': 'w1', 'number': 1, 'label': 'ws1', 'active_tab_id': 't1', 'agent_status': 'idle'},
          {'workspace_id': 'w2', 'number': 2, 'label': 'ws2', 'active_tab_id': 't3', 'agent_status': 'blocked'},
        ],
        'tabs': [
          {'tab_id': 't1', 'workspace_id': 'w1', 'number': 1, 'label': 'Tab 1', 'agent_status': 'idle'},
          {'tab_id': 't2', 'workspace_id': 'w1', 'number': 2, 'label': 'Tab 2', 'agent_status': 'idle'},
          {'tab_id': 't3', 'workspace_id': 'w2', 'number': 1, 'label': 'Tab 3', 'agent_status': 'blocked'},
        ],
        'panes': [
          {'pane_id': 'p1', 'workspace_id': 'w1', 'tab_id': 't1', 'focused': true, 'agent_status': 'idle', 'terminal_title': ''},
          {'pane_id': 'p2', 'workspace_id': 'w1', 'tab_id': 't2', 'focused': false, 'agent_status': 'idle', 'terminal_title': ''},
          {'pane_id': 'p3', 'workspace_id': 'w2', 'tab_id': 't3', 'focused': true, 'agent_status': 'blocked', 'terminal_title': ''},
        ],
        'agents': [
          {'pane_id': 'p1', 'name': 'agent1', 'status': 'idle'},
          {'pane_id': 'p3', 'name': 'agent3', 'status': 'blocked'},
        ],
      });
      client.setMachines(['127.0.0.1:7788'], []);
      client.setSnapshotForTesting(snap);
      client.selectPane('p1');

      // Tab navigation
      expect(client.selectedPaneId, 'p1');
      client.nextTab();
      expect(client.selectedPaneId, 'p2');
      client.previousTab();
      expect(client.selectedPaneId, 'p1');
      client.selectTabAt(1);
      expect(client.selectedPaneId, 'p2');

      // Workspace selection
      client.selectWorkspace('w2');
      expect(client.selectedPaneId, 'p3');
      client.selectWorkspace('w1');
      expect(client.selectedPaneId, 'p1');

      // Attention jump
      client.jumpToAttention();
      expect(client.selectedPaneId, 'p3');
    });

    test('HerdrClientService agentRows and stepAgent follow agent page order', () {
      final client = HerdrClientService();
      final snap = SessionSnapshot.fromJson({
        'workspaces': [
          {'workspace_id': 'w1', 'number': 1, 'label': 'ws1', 'active_tab_id': 't1', 'agent_status': 'idle'},
        ],
        'tabs': [
          {'tab_id': 't1', 'workspace_id': 'w1', 'number': 1, 'label': 'Tab 1', 'agent_status': 'idle'},
        ],
        'panes': [
          {'pane_id': 'p_done', 'workspace_id': 'w1', 'tab_id': 't1', 'focused': false, 'agent_status': 'done', 'terminal_title': ''},
          {'pane_id': 'p_blocked', 'workspace_id': 'w1', 'tab_id': 't1', 'focused': false, 'agent_status': 'blocked', 'terminal_title': ''},
          {'pane_id': 'p_working', 'workspace_id': 'w1', 'tab_id': 't1', 'focused': false, 'agent_status': 'working', 'terminal_title': ''},
        ],
        'agents': [
          {'pane_id': 'p_done', 'name': 'agent_done', 'status': 'done'},
          {'pane_id': 'p_blocked', 'name': 'agent_blocked', 'status': 'blocked'},
          {'pane_id': 'p_working', 'name': 'agent_working', 'status': 'working'},
        ],
      });
      client.setMachines(['127.0.0.1:7788'], []);
      client.setSnapshotForTesting(snap);

      // Order on agent page, Herdr's sections: blocked, done, working
      final rows = client.agentRows();
      expect(rows.map((r) => r.$3.paneId).toList(), ['p_blocked', 'p_done', 'p_working']);

      // Stepping forward (down the list)
      client.selectPane('p_blocked');
      client.stepAgent(1);
      expect(client.selectedPaneId, 'p_done');
      client.stepAgent(1);
      expect(client.selectedPaneId, 'p_working');
      client.stepAgent(1);
      expect(client.selectedPaneId, 'p_blocked');

      // Stepping backward (up the list)
      client.stepAgent(-1);
      expect(client.selectedPaneId, 'p_working');
      client.stepAgent(-1);
      expect(client.selectedPaneId, 'p_done');
      client.stepAgent(-1);
      expect(client.selectedPaneId, 'p_blocked');
    });

    testWidgets('TerminalScreen responds to Alt keybindings', (tester) async {
      final client = HerdrClientService();
      final snap = SessionSnapshot.fromJson({
        'workspaces': [
          {'workspace_id': 'w1', 'number': 1, 'label': 'ws1', 'active_tab_id': 't1', 'agent_status': 'idle'},
          {'workspace_id': 'w2', 'number': 2, 'label': 'ws2', 'active_tab_id': 't3', 'agent_status': 'blocked'},
        ],
        'tabs': [
          {'tab_id': 't1', 'workspace_id': 'w1', 'number': 1, 'label': 'Tab 1', 'agent_status': 'idle'},
          {'tab_id': 't2', 'workspace_id': 'w1', 'number': 2, 'label': 'Tab 2', 'agent_status': 'idle'},
          {'tab_id': 't3', 'workspace_id': 'w2', 'number': 1, 'label': 'Tab 3', 'agent_status': 'blocked'},
        ],
        'panes': [
          {'pane_id': 'p1', 'workspace_id': 'w1', 'tab_id': 't1', 'focused': true, 'agent_status': 'idle', 'terminal_title': ''},
          {'pane_id': 'p2', 'workspace_id': 'w1', 'tab_id': 't2', 'focused': false, 'agent_status': 'idle', 'terminal_title': ''},
          {'pane_id': 'p3', 'workspace_id': 'w2', 'tab_id': 't3', 'focused': true, 'agent_status': 'blocked', 'terminal_title': ''},
        ],
        'agents': [
          {'pane_id': 'p1', 'name': 'agent1', 'status': 'idle'},
          {'pane_id': 'p3', 'name': 'agent3', 'status': 'blocked'},
        ],
      });
      client.setMachines(['127.0.0.1:7788'], []);
      client.setSnapshotForTesting(snap);
      client.setConnectedForTesting('127.0.0.1:7788', true);
      client.selectPane('p1');

      var searchOpened = false;
      var spacesOpened = false;
      var machinesOpened = false;

      await tester.pumpWidget(MaterialApp(
        home: TerminalScreen(
          client: client,
          embedded: true,
          onOpenSearch: () => searchOpened = true,
          onOpenSpaces: () => spacesOpened = true,
          onOpenMachines: () => machinesOpened = true,
        ),
      ));
      await tester.pump(const Duration(milliseconds: 300));

      // Alt + Right -> next tab
      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      await tester.pump();
      expect(client.selectedPaneId, 'p2');

      // Alt + Left -> previous tab
      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      await tester.pump();
      expect(client.selectedPaneId, 'p1');

      // Alt + 2 -> tab 2
      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.digit2);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      await tester.pump();
      expect(client.selectedPaneId, 'p2');

      // Alt + Down -> next agent (from a plain shell, the first one on the agents page)
      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      await tester.pump();
      expect(client.selectedPaneId, 'p3');

      // Alt + Up -> previous agent, wrapping around to the last one
      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      await tester.pump();
      expect(client.selectedPaneId, 'p1');

      // Alt + O -> jump to attention
      client.selectPane('p1');
      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyO);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      await tester.pump();
      expect(client.selectedPaneId, 'p3');

      // Alt + G -> search callback
      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyG);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      await tester.pump();
      expect(searchOpened, isTrue);

      // Alt + B -> spaces callback
      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyB);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      await tester.pump();
      expect(spacesOpened, isTrue);

      // Alt + M -> machines callback
      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyM);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      await tester.pump();
      expect(machinesOpened, isTrue);

      // Alt + I -> toggle message focus
      final textField = find.byType(TextField);
      expect(tester.widget<TextField>(textField).focusNode?.hasFocus, isFalse);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyI);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      await tester.pump();
      expect(tester.widget<TextField>(textField).focusNode?.hasFocus, isTrue);

      // Alt + N and Alt + T -> create tab
      String? lastError;
      client.onError = (e) => lastError = e;
      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyN);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      await tester.pump();
      expect(lastError, contains('create tab'));

      lastError = null;
      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyT);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      await tester.pump();
      expect(lastError, contains('create tab'));
    });

    testWidgets('Tapping an agent notification opens TerminalScreen, but general notification does not', (tester) async {
      SharedPreferences.setMockInitialValues({'last_seen_changelog': changelog.first.$1});
      const m = '100.1.2.3:7788';
      final client = HerdrClientService()
        ..setMachines([m], [])
        ..switchMachine(m)
        ..setSnapshotForTesting(twoWorkspaces())
        ..selectPane('w1:p1');

      await tester.pumpWidget(MaterialApp(home: AgentsHomeScreen(client: client)));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(find.byType(TerminalScreen), findsNothing);

      // 1. General notification (empty pane or null): does not open terminal
      await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        'herdr/android',
        const StandardMethodCodec().encodeMethodCall(const MethodCall('open', {'machine': m, 'pane': ''})),
        (data) {},
      );
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(find.byType(TerminalScreen), findsNothing);

      // 2. Agent notification (has pane): opens terminal view for that agent
      await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        'herdr/android',
        const StandardMethodCodec().encodeMethodCall(const MethodCall('open', {'machine': m, 'pane': 'w2:p4'})),
        (data) {},
      );
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(find.byType(TerminalScreen), findsOneWidget);
      expect(client.selectedPaneId, 'w2:p4');
    });
  });
  testWidgets('Fast typing into the terminal sends each character once', (tester) async {
    // Voxtype types through wtype a character a millisecond, faster than the input method takes a reset,
    // so its text keeps growing: each update must send only what is new, and a correction backspaces.
    final terminal = Terminal();
    final out = StringBuffer();
    terminal.onOutput = out.write;
    final focus = FocusNode();
    await tester.pumpWidget(MaterialApp(home: TerminalView(terminal, focusNode: focus, autofocus: true)));
    await tester.pump();
    for (final text in ['p', 'pr', 'pro', 'prob', 'probl', 'proble', 'problem', 'problems', 'problem']) {
      tester.testTextInput.updateEditingValue(TextEditingValue(text: text));
    }
    expect(out.toString(), 'problems\x7f');
    focus.dispose();
  });
  test('Colon subparameters in SGR are read as such, not run together', () {
    // Claude Code underlines a path with `4:4` (dotted); read as 44 it was a blue background that stayed on,
    // and every cell it then skipped with CSI G showed as a black hole in it.
    final terminal = Terminal()..write('\x1b[4:4mpath\x1b[24m\x1b[39m, \x1b[38:2::1:2:3mx\x1b[48:5:9my\x1b[4:0mz');
    final cell = CellData.empty();
    final line = terminal.buffer.lines[0];
    line.getCellData(0, cell);
    expect(cell.flags & CellFlags.underline, isNot(0));
    expect(cell.background, 0);
    line.getCellData(4, cell);
    expect(cell.flags & CellFlags.underline, 0);
    expect(cell.background, 0);
    line.getCellData(6, cell);
    expect(cell.foreground, CellColor.rgb | 0x010203);
    line.getCellData(7, cell);
    expect(cell.background, CellColor.palette | 9);
    line.getCellData(8, cell);
    expect(cell.flags & CellFlags.underline, 0);
  });
  test('APC, DCS, SOS and PM strings are dropped, not printed', () {
    // Claude Code asks for kitty graphics on start; its query showed in the prompt.
    final terminal = Terminal()
      ..write('a\x1b_Gi=31,s=1,v=1,a=q,t=d,f=24;AAAA\x1b\\b\x1bP+q544e\x1b\\c\x1bXs\x07d\x1b^p')
      ..write('m\x1b\\e');
    expect(terminal.buffer.lines[0].toString().trimRight(), 'abcde');
  });

  group('Deliveries', () {
    test('Delivery.fromLabel parses full JSON, minimal JSON, plain path, and rejects empty', () {
      final apk = Delivery.fromLabel(
        'me@box',
        't1',
        '${HerdrClientService.deliverLabel}.abc',
        jsonEncode({
          'id': 'abc',
          'path': '/tmp/app-release.apk',
          'name': 'app-release.apk',
          'size': 61022208,
          'title': 'Debug build',
        }),
      )!;
      expect(apk.isApk, isTrue);
      expect(apk.mime, 'application/vnd.android.package-archive');
      expect(apk.detail, 'Debug build · 58.2 MB');
      expect(apk.paneId, 't1');
      expect(apk.remotePath, '/tmp/app-release.apk');

      final minimal = Delivery.fromLabel(
        'me@box',
        't1',
        '${HerdrClientService.deliverLabel}.xyz',
        jsonEncode({'path': '/home/me/report.pdf'}),
      )!;
      expect(minimal.id, 'xyz');
      expect(minimal.name, 'report.pdf');
      expect(minimal.mime, 'application/pdf');
      expect(minimal.detail, '');

      final plain = Delivery.fromLabel('me@box', 't2', HerdrClientService.deliverLabel, '/var/log/shot.png')!;
      expect(plain.name, 'shot.png');
      expect(plain.mime, 'image/png');
      expect(plain.remotePath, '/var/log/shot.png');

      expect(Delivery.fromLabel('me@box', 't1', HerdrClientService.deliverLabel, '   '), isNull);
      expect(Delivery.isBinaryName('app-release.apk'), isTrue);
      expect(Delivery.isBinaryName('diagram.png'), isTrue);
      expect(Delivery.isBinaryName('lib/main.dart'), isFalse);
    });

    test('labels event adds multiple deliveries, and a dismissed one is seen but keeps its label', () async {
      SharedPreferences.setMockInitialValues({});
      const root = 'me@box';
      final calls = <Map<String, dynamic>>[];
      final link = _FakeHcLink((method, params) {
        calls.add({'method': method, 'params': params});
        if (method == 'events.subscribe') return {'channel': 1, 'terminals': const []};
        if (method == 'machine.list') return {'machines': const []};
        return {};
      });
      final client = HerdrClientService()..setMachines([root], []);
      client.resetForTesting(root, [
        {'address': 't1', 'state': 'live', 'cwd': '/home/me', 'turn': 0, 'labels': <String, String>{}},
      ]);
      await client.connectForTesting(root, link);
      client.resetForTesting(root, [
        {'address': 't1', 'state': 'live', 'cwd': '/home/me', 'turn': 0, 'labels': <String, String>{}},
      ]);

      final l1 = jsonEncode({'id': 'd1', 'path': '/tmp/a.apk', 'name': 'a.apk', 'size': 2048});
      final l2 = jsonEncode({'id': 'd2', 'path': '/tmp/b.pdf', 'name': 'b.pdf', 'size': 4096});
      client.handleNotificationForTesting(root, {
        'method': 'event',
        'params': {
          'type': 'labels',
          'terminal': 't1',
          'data': {
            'labels': {
              '${HerdrClientService.deliverLabel}.d1': l1,
              '${HerdrClientService.deliverLabel}.d2': l2,
            },
          },
        },
      });

      final items = client.deliveriesOf(root, 't1');
      expect(items.map((d) => d.id).toSet(), {'d1', 'd2'});

      final first = items.firstWhere((d) => d.id == 'd1');
      client.dismissDelivery(first);
      expect([for (final d in items) if (!client.isFileSeen(d)) d.id], ['d2']);
      expect(client.deliveriesOf(root, 't1'), hasLength(2), reason: 'its chat still has it');
      expect(calls.where((c) => c['method'] == 'terminal.label'), isEmpty, reason: 'other phones too');
    });

    test('openDelivery downloads via hook and resets progress', () async {
      SharedPreferences.setMockInitialValues({});
      final tempDir = await Directory.systemTemp.createTemp('herdr_deliv_test_');
      try {
        final d = Delivery(
          machine: 'me@box',
          id: 't_dl',
          remotePath: '/tmp/out.bin',
          name: 'out.bin',
          mime: 'application/octet-stream',
          size: 5,
          paneId: 't1',
        );
        final client = HerdrClientService();
        client.onDownload = (delivery, sink) async {
          delivery.progress.value = 0.5;
          sink.add([1, 2, 3, 4, 5]);
        };
        // Pre-seed path in temp dir after download by pointing HOME for Linux Downloads fallback.
        final target = File('${tempDir.path}/out.bin');
        d.path = null;
        await client.openDelivery(d);
        expect(d.progress.value, isNull);
        expect(d.path, isNotNull);
        expect(File(d.path!).existsSync(), isTrue);
        expect(File(d.path!).lengthSync(), 5);
        File(d.path!).deleteSync();
        if (target.existsSync()) target.deleteSync();
        client.dispose();
      } finally {
        tempDir.deleteSync(recursive: true);
      }
    });

    testWidgets('TerminalScreen shows delivery card and collapses extras behind N more', (tester) async {
      SharedPreferences.setMockInitialValues({'last_seen_changelog': changelog.first.$1});
      const root = 'me@box';
      final client = HerdrClientService()
        ..setMachines([root], [])
        ..configure(root, connect: false);
      client.resetForTesting(root, [
        {
          'address': 't1',
          'state': 'live',
          'cwd': '/home/me',
          'turn': 0,
          'status': {'app': 'claude-code', 'state': 'idle'},
          'labels': {
            '${HerdrClientService.deliverLabel}.1':
                jsonEncode({'id': '1', 'path': '/tmp/one.pdf', 'name': 'one.pdf', 'size': 3000}),
            '${HerdrClientService.deliverLabel}.2':
                jsonEncode({'id': '2', 'path': '/tmp/two.apk', 'name': 'two.apk', 'size': 1048576, 'title': 'Release'}),
          },
        },
      ]);
      client.selectPane('t1');

      await tester.pumpWidget(MaterialApp(home: TerminalScreen(client: client)));
      await tester.pump();

      expect(find.text('two.apk'), findsOneWidget);
      expect(find.text('Release · 1.0 MB'), findsOneWidget);
      expect(find.text('1 more'), findsOneWidget);
      expect(find.text('one.pdf'), findsNothing);

      await tester.tap(find.text('1 more'));
      await tester.pump();
      expect(find.text('one.pdf'), findsOneWidget);
      expect(find.text('Show fewer'), findsOneWidget);
    });

    testWidgets('AgentsHomeScreen shows paperclip and delivered filename on agent row', (tester) async {
      SharedPreferences.setMockInitialValues({'last_seen_changelog': changelog.first.$1});
      const root = 'me@box';
      final client = HerdrClientService()
        ..setMachines([root], [])
        ..configure(root, connect: false);
      client.resetForTesting(root, [
        {
          'address': 't1',
          'state': 'live',
          'cwd': '/home/me/app',
          'title': 'Built APK',
          'turn': 0,
          'status': {'app': 'claude-code', 'state': 'idle'},
          'labels': {
            '${HerdrClientService.deliverLabel}.1':
                jsonEncode({'id': '1', 'path': '/tmp/app.apk', 'name': 'app.apk', 'size': 2097152}),
          },
        },
      ]);

      await tester.pumpWidget(MaterialApp(home: AgentsHomeScreen(client: client)));
      await tester.pump();

      expect(find.byIcon(Icons.attach_file), findsOneWidget);
      expect(find.textContaining('app.apk'), findsOneWidget);
    });

    testWidgets('closeWithUndo tracks its LayerLink target on the same frame the keyboard closes', (tester) async {
      tester.view.physicalSize = const Size(400, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final link = LayerLink();
      final barKey = GlobalKey();
      final client = HerdrClientService();
      var closed = false;
      final viewInsets = ValueNotifier(const EdgeInsets.only(bottom: 300));
      late BuildContext scaffoldContext;

      await tester.pumpWidget(
        ValueListenableBuilder<EdgeInsets>(
          valueListenable: viewInsets,
          builder: (_, insets, __) => MediaQuery(
            data: MediaQueryData(size: const Size(400, 800), viewInsets: insets),
            child: MaterialApp(
              home: Scaffold(
                body: Builder(
                  builder: (ctx) {
                    scaffoldContext = ctx;
                    return Column(
                      children: [
                        const Expanded(child: SizedBox()),
                        CompositedTransformTarget(
                          link: link,
                          child: SizedBox(key: barKey, width: 400, height: 80),
                        ),
                      ],
                    );
                  },
                ),
              ),
            ),
          ),
        ),
      );

      closeWithUndo(scaffoldContext, client, 'Tab closed', ['m/t1'], () async {
        closed = true;
      }, above: link);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));

      final barTopOpen = tester.getTopLeft(find.byKey(barKey)).dy;
      final snackMaterial = find.ancestor(
        of: find.text('Tab closed'),
        matching: find.byType(Material),
      ).first;
      expect(barTopOpen, 420);
      expect(tester.getBottomLeft(snackMaterial).dy, closeTo(barTopOpen - 8, 0.5));

      // Dismiss the keyboard in a single frame and verify the banner moves down immediately.
      viewInsets.value = EdgeInsets.zero;
      await tester.pump();

      final barTopClosed = tester.getTopLeft(find.byKey(barKey)).dy;
      expect(barTopClosed, 720);
      expect(tester.getBottomLeft(snackMaterial).dy, closeTo(barTopClosed - 8, 0.5));

      // Tapping Undo still hits the moved banner and cancels the close.
      await tester.tap(find.text('Undo'));
      await tester.pump();
      expect(find.text('Tab closed'), findsNothing);
      expect(closed, isFalse);
    });

    testWidgets('closeWithUndo with above: null sits above homeBottomBarLink', (tester) async {
      tester.view.physicalSize = const Size(400, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final navKey = GlobalKey();
      final client = HerdrClientService();
      var closed = false;
      late BuildContext scaffoldContext;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (ctx) {
                scaffoldContext = ctx;
                return const SizedBox.expand();
              },
            ),
            bottomNavigationBar: CompositedTransformTarget(
              link: homeBottomBarLink,
              child: NavigationBar(
                key: navKey,
                destinations: const [
                  NavigationDestination(icon: Icon(Icons.smart_toy), label: 'Agents'),
                  NavigationDestination(icon: Icon(Icons.workspaces), label: 'Spaces'),
                ],
              ),
            ),
          ),
        ),
      );

      closeWithUndo(scaffoldContext, client, 'Tab closed', ['m/t1'], () async {
        closed = true;
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));

      final navTop = tester.getTopLeft(find.byKey(navKey)).dy;
      final snackMaterial = find.ancestor(
        of: find.text('Tab closed'),
        matching: find.byType(Material),
      ).first;
      expect(tester.getBottomLeft(snackMaterial).dy, closeTo(navTop - 8, 0.5));

      await tester.tap(find.text('Undo'));
      await tester.pump();
      expect(find.text('Tab closed'), findsNothing);
      expect(closed, isFalse);
    });

    testWidgets('closeWithUndo moves above homeBottomBarLink after pushed route pops', (tester) async {
      tester.view.physicalSize = const Size(400, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final navKey = GlobalKey();
      final termBarLink = LayerLink();
      final termBarKey = GlobalKey();
      final client = HerdrClientService();
      var closed = false;
      late BuildContext homeContext;
      late BuildContext termContext;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (ctx) {
                homeContext = ctx;
                return const SizedBox.expand();
              },
            ),
            bottomNavigationBar: CompositedTransformTarget(
              link: homeBottomBarLink,
              child: NavigationBar(
                key: navKey,
                destinations: const [
                  NavigationDestination(icon: Icon(Icons.smart_toy), label: 'Agents'),
                  NavigationDestination(icon: Icon(Icons.workspaces), label: 'Spaces'),
                ],
              ),
            ),
          ),
        ),
      );

      Navigator.of(homeContext).push(
        MaterialPageRoute<void>(
          builder: (_) => Scaffold(
            body: Builder(
              builder: (ctx) {
                termContext = ctx;
                return Column(
                  children: [
                    const Expanded(child: SizedBox()),
                    CompositedTransformTarget(
                      link: termBarLink,
                      child: SizedBox(key: termBarKey, width: 400, height: 120),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      closeWithUndo(termContext, client, 'Tab closed', ['m/t1'], () async {
        closed = true;
      }, above: termBarLink);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));

      final termBarTop = tester.getTopLeft(find.byKey(termBarKey)).dy;
      final snackMaterial = find.ancestor(
        of: find.text('Tab closed'),
        matching: find.byType(Material),
      ).first;
      expect(tester.getBottomLeft(snackMaterial).dy, closeTo(termBarTop - 8, 0.5));

      Navigator.of(termContext).pop();
      await tester.pumpAndSettle();

      final navTop = tester.getTopLeft(find.byKey(navKey)).dy;
      expect(tester.getBottomLeft(snackMaterial).dy, closeTo(navTop - 8, 0.5));

      await tester.tap(find.text('Undo'));
      await tester.pump();
      expect(find.text('Tab closed'), findsNothing);
      expect(closed, isFalse);
    });
  });

  group('Consistency fixes', () {
    test('AttachedImage.formatReference treats antigravity like agy', () {
      expect(
        AttachedImage.formatReference('antigravity', 'a b.png'),
        AttachedImage.formatReference('agy', 'a b.png'),
      );
      expect(AttachedImage.formatReference('antigravity', 'a b.png'), '@a b.png ');
    });

    test('placeFiles handles Delivery with null sentAt without throwing', () {
      final items = <ChatItem>[ChatNote('n1', DateTime(2026, 1, 1), NoteKind.info, 'hi')];
      final d = Delivery(
        id: 'not-a-timestamp',
        machine: 'm',
        paneId: 't1',
        labelKey: 'deliver',
        remotePath: '/tmp/report.txt',
        name: 'report.txt',
        mime: 'text/plain',
      );
      expect(d.sentAt, isNull);
      final placed = placeFiles(items, [d]);
      expect(placed.items.length, 2);
      expect(placed.items.last, isA<ChatFile>());
      expect(placed.out, isEmpty);
    });

    test('Delivery.isBinaryName covers legacy Office extensions', () {
      expect(Delivery.isBinaryName('notes.doc'), isTrue);
      expect(Delivery.isBinaryName('budget.xls'), isTrue);
      expect(Delivery.isBinaryName('slides.ppt'), isTrue);
    });
  });

  test('activeModelFor keeps picked Orchestrator variant while screen reports Orchestrator', () async {
    final client = _NoopSendClient();
    const choice = ModelChoice(id: 'gemini-pro-orchestrator-neon', label: 'Orchestrator (Neon)');
    expect(
      await client.switchModel('m1', 't1', 'antigravity', choice, transcriptModel: 'Gemini Neon (Medium)'),
      isTrue,
    );
    expect(client.activeModelFor('m1', 't1', 'antigravity', 'Gemini Neon (Medium)'), 'Orchestrator (Neon)');
    expect(client.activeModelFor('m1', 't1', 'antigravity', 'Orchestrator'), 'Orchestrator (Neon)');
    expect(client.activeModelFor('m1', 't1', 'antigravity', 'Claude Opus 5.6 (High)'), 'Claude Opus 5.6 (High)');
  });

  group('OpenCode model switching', () {
    HerdrClientService openCodeClient({bool session = true}) {
      SharedPreferences.setMockInitialValues({});
      final client = HerdrClientService()
        ..setMachines(['m1'], [])
        ..resetForTesting('m1', [
          {
            'address': 'p1',
            'state': 'live',
            'status': {'app': 'opencode', 'state': 'idle'},
            'foreground': {'pid': 7, 'name': 'opencode', 'cwd': '/x'},
            'cwd': '/x',
            if (session) 'records': {'ses_test': {'app': 'opencode'}},
          }
        ]);
      return client;
    }

    test('switches model and variant through its session API', () async {
      final calls = <List<String>>[];
      final client = openCodeClient()
        ..chatExec = (argv) async {
          calls.add(argv);
          return (code: 0, out: '', err: '', truncated: false);
        };
      const choice = ModelChoice(
        id: 'opencode/deepseek-v4.1-flash-free',
        label: 'DeepSeek V4.1 Flash 1214 Free',
        efforts: [(level: 'low', id: null), (level: 'max', id: null)],
      );
      expect(
        await client.switchModel('m1', 'p1', 'opencode', choice,
            transcriptModel: 'opencode/big-pickle', effort: 'max'),
        isTrue,
      );
      expect(calls, hasLength(1));
      final argv = calls.single;
      expect(argv[0], 'sh');
      expect(argv[1], '-c');
      expect(argv[2], contains('opencode api'));
      expect(argv[3], 'sh');
      expect(argv[4], 'POST');
      expect(argv[5], '/api/session/ses_test/model');
      expect(jsonDecode(argv[6]), {
        'model': {'id': 'deepseek-v4.1-flash-free', 'providerID': 'opencode', 'variant': 'max'}
      });
      expect(client.activeModelFor('m1', 'p1', 'opencode', 'opencode/big-pickle'), 'DeepSeek V4.1 Flash 1214 Free');
      expect(client.activeEffortFor('m1', 'p1', 'opencode', transcriptEffort: null), 'max');

      // Another model with no variant picked uses its default, and drops the old model's effort.
      const other = ModelChoice(id: 'opencode/crux-alpha-free', label: 'Crux-Alpha Free');
      expect(
        await client.switchModel('m1', 'p1', 'opencode', other,
            transcriptModel: 'opencode/deepseek-v4.1-flash-free', transcriptEffort: 'max'),
        isTrue,
      );
      expect(calls, hasLength(2));
      expect(jsonDecode(calls.last[6]), {
        'model': {'id': 'crux-alpha-free', 'providerID': 'opencode'}
      });
      expect(client.activeModelFor('m1', 'p1', 'opencode', 'opencode/deepseek-v4.1-flash-free'), 'Crux-Alpha Free');
      expect(client.activeEffortFor('m1', 'p1', 'opencode', transcriptEffort: 'max'), isNull);
    });

    test('changes the variant of the session\'s current model', () async {
      final calls = <List<String>>[];
      final client = openCodeClient()
        ..chatExec = (argv) async {
          calls.add(argv);
          if (argv[4] == 'GET') {
            return (
              code: 0,
              out: jsonEncode({
                'data': {
                  'id': 'ses_test',
                  'model': {'id': 'deepseek-v4.1-flash-free', 'providerID': 'opencode', 'variant': 'high'},
                },
              }),
              err: '',
              truncated: false,
            );
          }
          return (code: 0, out: '', err: '', truncated: false);
        };
      expect(await client.switchEffort('m1', 'p1', 'low', harness: 'opencode'), isTrue);
      expect(calls, hasLength(2));
      expect(calls.first.sublist(4), ['GET', '/api/session/ses_test']);
      expect(calls.last.sublist(4, 6), ['POST', '/api/session/ses_test/model']);
      expect(jsonDecode(calls.last[6]), {
        'model': {'id': 'deepseek-v4.1-flash-free', 'providerID': 'opencode', 'variant': 'low'}
      });
      expect(client.activeEffortFor('m1', 'p1', 'opencode', transcriptEffort: null), 'low');
      expect(client.activeEffortFor('m1', 'p1', 'opencode', transcriptEffort: 'low'), 'low');
    });

    test('falls back to its picker without a usable session or API', () async {
      for (final mode in ['no session', 'api fails', 'throws']) {
        final sent = <String>[];
        final client = openCodeClient(session: mode != 'no session')
          ..chatSend = ((text) async => sent.add(text))
          ..chatExec = (argv) async {
            if (mode == 'throws') throw 'not connected';
            return (code: 1, out: '{"message":"Session not found: ses_test"}HTTP 404', err: '', truncated: false);
          };
        const choice = ModelChoice(id: 'opencode/deepseek-v4.1-flash-free', label: 'DeepSeek V4.1 Flash 1214 Free');
        expect(
          await client.switchModel('m1', 'p1', 'opencode', choice, transcriptModel: 'opencode/big-pickle'),
          isFalse,
        );
        expect(sent, ['/models'], reason: mode);
        expect(client.activeModelFor('m1', 'p1', 'opencode', 'opencode/big-pickle'), 'big-pickle');
        expect(await client.switchEffort('m1', 'p1', 'low', harness: 'opencode'), isFalse);
        expect(sent, ['/models', '/models'], reason: '$mode effort');
      }
    });
  });

  group('Phase 1 Navigation IA', () {
    SessionSnapshot phase1Spaces() => SessionSnapshot.fromJson({
          'workspaces': [
            {'workspace_id': 'w1', 'number': 1, 'label': 'backend', 'active_tab_id': 't1'},
            {'workspace_id': 'w2', 'number': 2, 'label': 'frontend', 'active_tab_id': 't2'},
          ],
          'tabs': [
            {'tab_id': 't1', 'workspace_id': 'w1', 'number': 1, 'label': 'api'},
            {'tab_id': 't2', 'workspace_id': 'w2', 'number': 1, 'label': 'ui'},
          ],
          'panes': [
            {'pane_id': 'w1:p1', 'workspace_id': 'w1', 'tab_id': 't1', 'focused': true, 'agent_status': 'blocked'},
            {'pane_id': 'w2:p1', 'workspace_id': 'w2', 'tab_id': 't2', 'focused': false, 'agent_status': 'working'},
          ],
          'agents': [
            {'name': 'claude', 'pane_id': 'w1:p1', 'status': 'blocked'},
            {'name': 'codex', 'pane_id': 'w2:p1', 'status': 'working'},
          ],
        });

    testWidgets('NavigationBar switches between Agents and Spaces, Alt+B toggles, and Agents badges blocked count',
        (tester) async {
      SharedPreferences.setMockInitialValues({'last_seen_changelog': changelog.first.$1});
      final client = HerdrClientService()
        ..setMachines(['100.1.2.3:7788'], [])
        ..switchMachine('100.1.2.3:7788')
        ..setSnapshotForTesting(SessionSnapshot.fromJson({
          'workspaces': [
            {'workspace_id': 'w1', 'number': 1, 'label': 'backend', 'active_tab_id': 't1'},
          ],
          'tabs': [
            {'tab_id': 't1', 'workspace_id': 'w1', 'number': 1, 'label': 'api'},
            {'tab_id': 't2', 'workspace_id': 'w1', 'number': 2, 'label': 'worker'},
          ],
          'panes': [
            {'pane_id': 'w1:p1', 'workspace_id': 'w1', 'tab_id': 't1', 'focused': true, 'agent_status': 'blocked'},
            {'pane_id': 'w1:p2', 'workspace_id': 'w1', 'tab_id': 't2', 'focused': false, 'agent_status': 'working'},
          ],
          'agents': [
            {'name': 'claude', 'pane_id': 'w1:p1', 'status': 'blocked'},
            {'name': 'codex', 'pane_id': 'w1:p2', 'status': 'working'},
          ],
        }))
        ..setConnectedForTesting('100.1.2.3:7788', true)
        ..selectPane('w1:p1');
      await tester.pumpWidget(MaterialApp(home: AgentsHomeScreen(client: client)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      final badge = tester.widget<Badge>(find.descendant(
        of: find.byType(NavigationBar),
        matching: find.byType(Badge),
      ).first);
      expect(badge.isLabelVisible, isTrue);

      // Switch to Spaces via NavigationBar.
      await tester.tap(find.descendant(of: find.byType(NavigationBar), matching: find.text('Spaces')));
      await tester.pump();
      expect(find.byType(WorkspaceList), findsOneWidget);

      // Toggle back to Agents via Alt+B.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyB);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyB);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      await tester.pump();
      expect(find.byType(WorkspaceList), findsNothing);
      expect(find.text('claude'), findsWidgets);
    });

    testWidgets('The bottom bar has Machines, with MachineList and Add machine',
        (tester) async {
      SharedPreferences.setMockInitialValues({'last_seen_changelog': changelog.first.$1});
      final client = HerdrClientService()
        ..setMachines(['10.0.0.1:7788'], ['10.0.0.1:7788=workstation'])
        ..switchMachine('10.0.0.1:7788')
        ..setConnectedForTesting('10.0.0.1:7788', true);
      await tester.pumpWidget(MaterialApp(home: AgentsHomeScreen(client: client)));
      await tester.pump();

      await tester.tap(find.descendant(of: find.byType(NavigationBar), matching: find.text('Machines')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(find.byType(MachineList), findsOneWidget);
      expect(find.descendant(of: find.byType(MachineList), matching: find.text('workstation')), findsOneWidget);
      expect(find.byTooltip('Add machine'), findsOneWidget);
    });

    testWidgets('New FAB on Agents starts a tab and New space FAB on Spaces creates a workspace', (tester) async {
      SharedPreferences.setMockInitialValues({'last_seen_changelog': changelog.first.$1});
      final client = _Phase1Client()
        ..setMachines(['m1'], ['m1=box'])
        ..switchMachine('m1')
        ..setSnapshotForTesting(phase1Spaces())
        ..setConnectedForTesting('m1', true)
        ..selectPane('w1:p1');
      await tester.pumpWidget(MaterialApp(home: AgentsHomeScreen(client: client)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      // Open + New sheet on Agents and pick Terminal.
      await tester.tap(find.byTooltip('New agent'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('Terminal'), findsOneWidget);
      await tester.tap(find.text('Terminal'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(client.createdTabWs, 'w1');

      // Pop back to home if TerminalScreen opened.
      if (find.byType(TerminalScreen).evaluate().isNotEmpty) {
        Navigator.of(tester.element(find.byType(TerminalScreen))).pop();
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
      }

      // Switch to Spaces and tap + New space.
      await tester.tap(find.descendant(of: find.byType(NavigationBar), matching: find.text('Spaces')));
      await tester.pump();
      await tester.tap(find.byTooltip('New space'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('Create in ~'), findsOneWidget);
      await tester.tap(find.text('Create in ~'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(client.createdWorkspaceOn, 'm1');
      expect(client.createdWorkspaceFolder, '/home/u');
    });

    testWidgets('New space folder picker browses into folders and navigates to parent', (tester) async {
      SharedPreferences.setMockInitialValues({'last_seen_changelog': changelog.first.$1});
      final client = _Phase1Client()
        ..setMachines(['m1'], ['m1=box'])
        ..switchMachine('m1')
        ..setSnapshotForTesting(phase1Spaces())
        ..setConnectedForTesting('m1', true);
      await tester.pumpWidget(MaterialApp(home: AgentsHomeScreen(client: client)));
      await tester.pump();
      await tester.tap(find.descendant(of: find.byType(NavigationBar), matching: find.text('Spaces')));
      await tester.pump();
      await tester.tap(find.byTooltip('New space'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      await tester.tap(find.text('Projects'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('~/Projects'), findsOneWidget);
      expect(find.text('Create in Projects'), findsOneWidget);

      await tester.tap(find.byTooltip('Parent folder'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.descendant(of: find.byType(BottomSheet), matching: find.text('~')), findsOneWidget);

      await tester.tap(find.text('Projects'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.text('herdr-mobile'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Create in herdr-mobile'), findsOneWidget);
      await tester.tap(find.text('Create in herdr-mobile'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(client.createdWorkspaceOn, 'm1');
      expect(client.createdWorkspaceFolder, '/home/u/Projects/herdr-mobile');
    });

    testWidgets('New space folder picker filters list and opens typed path', (tester) async {
      SharedPreferences.setMockInitialValues({'last_seen_changelog': changelog.first.$1});
      final client = _Phase1Client()
        ..setMachines(['m1'], ['m1=box'])
        ..switchMachine('m1')
        ..setSnapshotForTesting(phase1Spaces())
        ..setConnectedForTesting('m1', true);
      await tester.pumpWidget(MaterialApp(home: AgentsHomeScreen(client: client)));
      await tester.pump();
      await tester.tap(find.descendant(of: find.byType(NavigationBar), matching: find.text('Spaces')));
      await tester.pump();
      await tester.tap(find.byTooltip('New space'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      final filterField = find.widgetWithText(TextField, 'Filter or enter path');
      await tester.enterText(filterField, 'proj');
      await tester.pump();
      expect(find.text('Projects'), findsOneWidget);
      expect(find.text('docs'), findsNothing);

      await tester.enterText(filterField, '~/docs');
      await tester.pump();
      expect(find.text('Open ~/docs'), findsOneWidget);
      await tester.tap(find.text('Open ~/docs'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('~/docs'), findsOneWidget);
      expect(find.text('Create in docs'), findsOneWidget);
    });

    testWidgets('New space folder picker toggles hidden folders', (tester) async {
      SharedPreferences.setMockInitialValues({'last_seen_changelog': changelog.first.$1});
      final client = _Phase1Client()
        ..setMachines(['m1'], ['m1=box'])
        ..switchMachine('m1')
        ..setSnapshotForTesting(phase1Spaces())
        ..setConnectedForTesting('m1', true);
      await tester.pumpWidget(MaterialApp(home: AgentsHomeScreen(client: client)));
      await tester.pump();
      await tester.tap(find.descendant(of: find.byType(NavigationBar), matching: find.text('Spaces')));
      await tester.pump();
      await tester.tap(find.byTooltip('New space'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(find.text('.config'), findsNothing);
      await tester.tap(find.byTooltip('Show hidden folders'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(client.listFolderCalls.last.showHidden, isTrue);
      expect(find.text('.config'), findsOneWidget);
    });

    testWidgets('New space folder picker switches between connected machines', (tester) async {
      SharedPreferences.setMockInitialValues({'last_seen_changelog': changelog.first.$1});
      final client = _Phase1Client()
        ..setMachines(['m1', 'm2'], ['m1=box', 'm2=server'])
        ..switchMachine('m1')
        ..setSnapshotForTesting(phase1Spaces())
        ..setConnectedForTesting('m1', true)
        ..setConnectedForTesting('m2', true);
      await tester.pumpWidget(MaterialApp(home: AgentsHomeScreen(client: client)));
      await tester.pump();
      await tester.tap(find.descendant(of: find.byType(NavigationBar), matching: find.text('Spaces')));
      await tester.pump();
      await tester.tap(find.byTooltip('New space'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      await tester.tap(find.text('box'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Choose machine'), findsOneWidget);
      await tester.tap(find.text('server'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('srv-apps'), findsOneWidget);
      await tester.tap(find.text('srv-apps'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.text('Create in srv-apps'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(client.createdWorkspaceOn, 'm2');
      expect(client.createdWorkspaceFolder, '/srv/srv-apps');
    });

    test('HerdrClientService.listFolders parses stdout and throws stderr on non-zero exit', () async {
      SharedPreferences.setMockInitialValues({});
      const root = 'me@box';
      var fail = false;
      final link = _FakeHcLink((method, params) {
        if (method == 'events.subscribe') return {'channel': 1, 'terminals': const []};
        if (method == 'machine.list') return {'machines': const []};
        if (method == 'machine.exec') {
          if (fail) {
            return {'code': 1, 'stdout': '', 'stderr': base64Encode(utf8.encode('Folder not found: /nope\n'))};
          }
          return {
            'code': 0,
            'stdout': base64Encode(utf8.encode('/home/me\n/home/me\nzebra\nAlpha\nbeta\n')),
            'stderr': '',
          };
        }
        return {};
      });
      final client = HerdrClientService()..setMachines([root], []);
      await client.connectForTesting(root, link);

      final res = await client.listFolders(root);
      expect(res.path, '/home/me');
      expect(res.home, '/home/me');
      expect(res.dirs, ['Alpha', 'beta', 'zebra']);

      fail = true;
      await expectLater(client.listFolders(root, path: '/nope'), throwsA('Folder not found: /nope'));
    });

    test('HerdrClientService.listFolders shell script exits 0 when last entry is a file or folder is empty', () async {
      SharedPreferences.setMockInitialValues({});
      final tmp = Directory.systemTemp.createTempSync('herdr_list_folders_');
      addTearDown(() => tmp.deleteSync(recursive: true));
      Directory('${tmp.path}/alpha').createSync();
      File('${tmp.path}/zzz.txt').writeAsStringSync('hi');
      Directory('${tmp.path}/.hidden').createSync();
      File('${tmp.path}/.zzz').writeAsStringSync('hi');
      Directory('${tmp.path}/empty').createSync();

      const root = 'me@box';
      final link = _FakeHcLink((method, params) {
        if (method == 'events.subscribe') return {'channel': 1, 'terminals': const []};
        if (method == 'machine.list') return {'machines': const []};
        if (method == 'machine.exec') {
          final argv = (params['argv'] as List).cast<String>();
          final res = Process.runSync(argv.first, argv.skip(1).toList());
          return {
            'code': res.exitCode,
            'stdout': base64Encode(utf8.encode('${res.stdout}')),
            'stderr': base64Encode(utf8.encode('${res.stderr}')),
          };
        }
        return {};
      });
      final client = HerdrClientService()..setMachines([root], []);
      await client.connectForTesting(root, link);

      final visible = await client.listFolders(root, path: tmp.path);
      expect(visible.dirs, ['alpha', 'empty']);

      final hidden = await client.listFolders(root, path: tmp.path, showHidden: true);
      expect(hidden.dirs, ['.hidden', 'alpha', 'empty']);

      final empty = await client.listFolders(root, path: '${tmp.path}/empty');
      expect(empty.dirs, isEmpty);
    }, skip: Platform.isWindows);

    testWidgets('Agents group-by-space has each space\'s agents under it, most urgent first', (tester) async {
      SharedPreferences.setMockInitialValues({'last_seen_changelog': changelog.first.$1});
      Map<String, dynamic> pane(String id, String ws, String tab, String title) =>
          {'pane_id': id, 'workspace_id': ws, 'tab_id': tab, 'terminal_title': title};
      final client = HerdrClientService()
        ..setMachines(['m1'], [])
        ..switchMachine('m1')
        ..setSnapshotForTesting(SessionSnapshot.fromJson({
          'workspaces': [
            {'workspace_id': 'w1', 'number': 1, 'label': 'backend', 'active_tab_id': 't1'},
            {'workspace_id': 'w2', 'number': 2, 'label': 'frontend', 'active_tab_id': 't3'},
          ],
          'tabs': [
            {'tab_id': 't1', 'workspace_id': 'w1', 'number': 1, 'label': 'api'},
            {'tab_id': 't2', 'workspace_id': 'w1', 'number': 2, 'label': ''},
            {'tab_id': 't3', 'workspace_id': 'w2', 'number': 1, 'label': ''},
          ],
          'panes': [
            pane('p1', 'w1', 't1', 'Resting'),
            pane('p2', 'w1', 't2', 'Fixing'),
            pane('p3', 'w2', 't3', 'Asking'),
          ],
          'agents': [
            {'name': 'claude', 'pane_id': 'p1', 'status': 'idle'},
            {'name': 'codex', 'pane_id': 'p2', 'status': 'working'},
            {'name': 'claude', 'pane_id': 'p3', 'status': 'blocked'},
          ],
        }))
        ..setConnectedForTesting('m1', true);
      await tester.pumpWidget(MaterialApp(home: AgentsHomeScreen(client: client)));
      await tester.pump();
      double y(String text) => tester.getTopLeft(find.textContaining(text)).dy;
      expect(y('Asking') < y('Fixing') && y('Fixing') < y('Resting'), isTrue); // priority view: by urgency alone

      await tester.tap(find.byTooltip('Group by space'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      final order = ['backend', 'Fixing', 'Resting', 'frontend', 'Asking'].map(y).toList();
      expect(order, [...order]..sort());

      await tester.tap(find.text('Fixing'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(client.selectedPaneId, 'p2');
      expect(find.byType(TerminalScreen), findsOneWidget);
    });

    testWidgets("Spaces' and Machines' names start where the agents' do", (tester) async {
      SharedPreferences.setMockInitialValues({'last_seen_changelog': changelog.first.$1});
      final client = HerdrClientService()
        ..setMachines(['m1'], ['m1=solo'])
        ..switchMachine('m1')
        ..setSnapshotForTesting(phase1Spaces())
        ..setConnectedForTesting('m1', true);
      await tester.pumpWidget(MaterialApp(home: AgentsHomeScreen(client: client)));
      for (final (tab, list, name) in [('Spaces', WorkspaceList, 'backend'), ('Machines', MachineList, 'solo')]) {
        await tester.tap(find.descendant(of: find.byType(NavigationBar), matching: find.text(tab)));
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        final text = find.descendant(of: find.byType(list), matching: find.text(name));
        expect(tester.getTopLeft(text).dx, 72, reason: tab);
        final tile = find.ancestor(of: text, matching: find.byType(ListTile));
        expect(tester.getSize(tile), const Size(800, 72), reason: tab);
      }
    });

    testWidgets('Single connected machine hides header in Spaces tab; multiple machines show headers',
        (tester) async {
      SharedPreferences.setMockInitialValues({'last_seen_changelog': changelog.first.$1});
      final client = HerdrClientService()
        ..setMachines(['m1'], ['m1=solo'])
        ..switchMachine('m1')
        ..setSnapshotForTesting(phase1Spaces())
        ..setConnectedForTesting('m1', true);
      await tester.pumpWidget(MaterialApp(home: AgentsHomeScreen(client: client)));
      await tester.pump();
      await tester.tap(find.descendant(of: find.byType(NavigationBar), matching: find.text('Spaces')));
      await tester.pump();
      expect(find.descendant(of: find.byType(WorkspaceList), matching: find.text('solo')), findsNothing);

      client
        ..setMachines(['m1', 'm2'], ['m1=solo', 'm2=server'])
        ..setSnapshotForTesting(phase1Spaces(), 'm2')
        ..setConnectedForTesting('m2', true);
      await tester.pump();
      expect(find.descendant(of: find.byType(WorkspaceList), matching: find.text('solo')), findsOneWidget);
      expect(find.descendant(of: find.byType(WorkspaceList), matching: find.text('server')), findsOneWidget);
      expect(find.byType(Switch), findsNothing);

      // Only connected machines have their spaces here; with none, it says so instead.
      client.setConnectedForTesting('m2', false);
      await tester.pump();
      expect(find.text('server'), findsNothing);
      expect(find.text('backend'), findsOneWidget);
      client.setConnectedForTesting('m1', false);
      await tester.pump();
      expect(find.byType(WorkspaceList), findsNothing);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
    });
  });

  group('Phase 2 TerminalScreen De-clutter', () {
    testWidgets('Single-tab workspace shows tab strip and tapping header opens SpaceInfoScreen',
        (tester) async {
      SharedPreferences.setMockInitialValues({'last_seen_changelog': changelog.first.$1});
      final client = HerdrClientService()
        ..setMachines(['m1'], [])
        ..switchMachine('m1')
        ..setSnapshotForTesting(SessionSnapshot.fromJson({
          'workspaces': [
            {'workspace_id': 'w1', 'number': 1, 'label': 'solo-space', 'active_tab_id': 't1'},
          ],
          'tabs': [
            {'tab_id': 't1', 'workspace_id': 'w1', 'number': 1, 'label': 'sh'},
          ],
          'panes': [
            {'pane_id': 'w1:p1', 'workspace_id': 'w1', 'tab_id': 't1', 'focused': true, 'terminal_title': 'bash'},
          ],
          'agents': [],
        }))
        ..selectPane('w1:p1');
      var spacesOpened = false;
      await tester.pumpWidget(
        MaterialApp(
          home: TerminalScreen(client: client, onOpenSpaces: () => spacesOpened = true),
        ),
      );
      await tester.pump();

      expect(find.byTooltip('New tab'), findsOneWidget);
      await tester.tap(find.text('solo-space'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(spacesOpened, isFalse);
      expect(find.byType(SpaceInfoScreen), findsOneWidget);
      expect(find.text('Rename space'), findsOneWidget);
      expect(find.text('Change icon'), findsOneWidget);
      expect(find.text('Close space'), findsOneWidget);
    });

    testWidgets('SpaceInfoScreen changes emoji, custom image, and resets to default icon', (tester) async {
      SharedPreferences.setMockInitialValues({'last_seen_changelog': changelog.first.$1});
      // Valid 1x1 transparent PNG.
      final png = base64.decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=',
      );
      final client = HerdrClientService()
        ..setMachines(['m1'], [])
        ..switchMachine('m1')
        ..setSnapshotForTesting(SessionSnapshot.fromJson({
          'workspaces': [
            {'workspace_id': 'w1', 'number': 1, 'label': 'my-app', 'active_tab_id': 't1'},
          ],
          'tabs': [],
          'panes': [],
          'agents': [],
        }));
      await tester.pumpWidget(
        MaterialApp(
          home: SpaceInfoScreen(
            client: client,
            machine: 'm1',
            workspaceId: 'w1',
            pickImage: () async => png,
          ),
        ),
      );
      await tester.pump();
      expect(find.text('Reset icon'), findsNothing);

      // Set emoji icon.
      await tester.tap(find.text('Change icon'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Choose emoji'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '🚀');
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
      expect(client.spaceEmoji('m1', 'w1'), '🚀');
      expect(find.text('Reset icon'), findsOneWidget);

      // Set custom image icon (replaces emoji).
      await tester.tap(find.text('Change icon'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Choose image'));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      await tester.pumpAndSettle();
      expect(client.spaceImage('m1', 'w1'), isNotNull);
      expect(client.spaceEmoji('m1', 'w1'), isNull);
      expect(find.text('Reset icon'), findsOneWidget);

      // Reset to default icon.
      await tester.tap(find.text('Reset icon'));
      await tester.pumpAndSettle();
      expect(client.spaceImage('m1', 'w1'), isNull);
      expect(client.spaceEmoji('m1', 'w1'), isNull);
      expect(find.text('Reset icon'), findsNothing);
    });

    testWidgets('Multi-tab workspace in Chat mode keeps its tab strip and switches pane from it',
        (tester) async {
      SharedPreferences.setMockInitialValues({'last_seen_changelog': changelog.first.$1});
      final client = HerdrClientService()
        ..setMachines(['m1'], [])
        ..switchMachine('m1')
        ..setSnapshotForTesting(SessionSnapshot.fromJson({
          'workspaces': [
            {'workspace_id': 'w1', 'number': 1, 'label': 'app', 'active_tab_id': 't1'},
          ],
          'tabs': [
            {'tab_id': 't1', 'workspace_id': 'w1', 'number': 1, 'label': 'agent-tab'},
            {'tab_id': 't2', 'workspace_id': 'w1', 'number': 2, 'label': 'shell-tab'},
          ],
          'panes': [
            {'pane_id': 'w1:p1', 'workspace_id': 'w1', 'tab_id': 't1', 'focused': true, 'agent_status': 'idle'},
            {'pane_id': 'w1:p2', 'workspace_id': 'w1', 'tab_id': 't2', 'focused': false, 'terminal_title': 'zsh'},
          ],
          'agents': [
            {'name': 'claude', 'pane_id': 'w1:p1', 'status': 'idle'},
          ],
        }))
        ..selectPane('w1:p1');
      await tester.pumpWidget(MaterialApp(home: TerminalScreen(client: client)));
      await tester.pump();

      expect(find.byType(ChatView), findsOneWidget);
      expect(find.byTooltip('New tab'), findsOneWidget);
      await tester.tap(find.text('shell-tab'));
      await tester.pump();
      expect(client.selectedPaneId, 'w1:p2');
      await tester.tap(find.text('agent-tab'));
      await tester.pump();
      expect(client.selectedPaneId, 'w1:p1');
    });

    testWidgets('Swiping the chat area steps through the chats with PageView, past terminals, only in a chat',
        (tester) async {
      SharedPreferences.setMockInitialValues({'last_seen_changelog': changelog.first.$1});
      Map<String, dynamic> tab(int n) => {'tab_id': 't$n', 'workspace_id': 'w1', 'number': n, 'label': 'tab$n'};
      Map<String, dynamic> pane(int n) => {'pane_id': 'p$n', 'workspace_id': 'w1', 'tab_id': 't$n', 'agent_status': 'idle'};
      final client = HerdrClientService()
        ..setMachines(['m1'], [])
        ..switchMachine('m1')
        ..setSnapshotForTesting(SessionSnapshot.fromJson({
          'workspaces': [
            {'workspace_id': 'w1', 'number': 1, 'label': 'app', 'active_tab_id': 't1'},
          ],
          'tabs': [tab(1), tab(2), tab(3)],
          'panes': [pane(1), pane(2), pane(3)],
          'agents': [
            {'name': 'claude', 'pane_id': 'p1', 'status': 'idle'},
            {'name': 'claude', 'pane_id': 'p3', 'status': 'idle'},
          ],
        }))
        ..selectPane('p1');
      await tester.pumpWidget(MaterialApp(home: TerminalScreen(client: client)));
      await tester.pump();
      expect(find.byType(PageView), findsOneWidget);
      final chat = find.byType(ChatView);
      final title = find.text('app'), clip = find.byTooltip('Attach file');
      Future<void> settlePage() async {
        for (var i = 0; i < 20; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
      }

      // Top bar and composer bottom row no longer switch chats.
      await tester.fling(title, const Offset(-300, 0), 1000);
      await settlePage();
      expect(client.selectedPaneId, 'p1');
      await tester.fling(clip, const Offset(-300, 0), 1000);
      await settlePage();
      expect(client.selectedPaneId, 'p1');

      // Nothing before the first chat.
      await tester.fling(chat, const Offset(300, 0), 1000);
      await settlePage();
      expect(client.selectedPaneId, 'p1');

      // Short drag snaps back.
      await tester.drag(chat, const Offset(-30, 0));
      await settlePage();
      expect(client.selectedPaneId, 'p1');

      // Mid-drag shows both adjacent chats side-by-side.
      final gesture = await tester.startGesture(tester.getCenter(chat));
      await gesture.moveBy(const Offset(-200, 0));
      await tester.pump();
      expect(find.byType(ChatView), findsNWidgets(2), reason: 'adjacent chat slides alongside current');
      await gesture.up();
      await settlePage();
      expect(client.selectedPaneId, 'p1', reason: 'releasing below 50% snaps back');
      expect(find.byType(ChatView), findsOneWidget);

      // Fling switches to p3 (skipping plain terminal p2) and settles to one ChatView.
      await tester.fling(chat, const Offset(-300, 0), 1000);
      await settlePage();
      expect(client.selectedPaneId, 'p3', reason: 'p2 is a plain terminal');
      expect(find.byType(ChatView), findsOneWidget);

      // Nothing after the last chat.
      await tester.fling(chat, const Offset(-300, 0), 1000);
      await settlePage();
      expect(client.selectedPaneId, 'p3');

      // Fling right returns to p1.
      await tester.fling(chat, const Offset(300, 0), 1000);
      await settlePage();
      expect(client.selectedPaneId, 'p1');
      expect(find.byType(BottomSheet), findsNothing);

      // Programmatic selection syncs the PageView.
      client.selectPane('p3');
      await settlePage();
      final pageView = tester.widget<PageView>(find.byType(PageView));
      expect(pageView.controller?.page?.round(), 1);
      client.selectPane('p1');
      await settlePage();

      client.setChat('m1', 'p1', false);
      await tester.pump();
      expect(find.byType(ChatView), findsNothing);
      expect(find.byType(PageView), findsNothing);
      await tester.fling(find.byType(TerminalView), const Offset(-300, 0), 1000);
      await settlePage();
      expect(client.selectedPaneId, 'p1');
    });

    testWidgets('Swiping past the last chat opens the New tab page and dismisses cleanly', (tester) async {
      SharedPreferences.setMockInitialValues({'last_seen_changelog': changelog.first.$1});
      Map<String, dynamic> tab(int n) => {'tab_id': 't$n', 'workspace_id': 'w1', 'number': n, 'label': 'tab$n'};
      Map<String, dynamic> pane(int n) => {'pane_id': 'p$n', 'workspace_id': 'w1', 'tab_id': 't$n', 'agent_status': 'idle'};
      final client = HerdrClientService()
        ..setMachines(['m1'], [])
        ..switchMachine('m1')
        ..setConnectedForTesting('m1', true)
        ..setSnapshotForTesting(SessionSnapshot.fromJson({
          'workspaces': [
            {'workspace_id': 'w1', 'number': 1, 'label': 'app', 'active_tab_id': 't1'},
          ],
          'tabs': [tab(1)],
          'panes': [pane(1)],
          'agents': [
            {'name': 'claude', 'pane_id': 'p1', 'status': 'idle'},
          ],
        }))
        ..selectPane('p1');
      await tester.pumpWidget(MaterialApp(home: TerminalScreen(client: client)));
      await tester.pump();
      Future<void> settlePage() async {
        for (var i = 0; i < 20; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
      }

      // 1. Swipe left past the last chat opens New tab page.
      await tester.fling(find.byType(ChatView), const Offset(-300, 0), 1000);
      await settlePage();
      expect(find.text('New tab'), findsOneWidget);
      expect(find.text('Terminal'), findsOneWidget);
      expect(find.byTooltip('Attach file'), findsNothing);
      expect(client.selectedPaneId, 'p1');

      // 2. Background notifyListeners keeps the user on the New tab page.
      client.notifyListeners();
      await settlePage();
      expect(find.text('New tab'), findsOneWidget);
      expect(find.byTooltip('Attach file'), findsNothing);

      // 3. Swiping right returns to the last chat tab.
      await tester.fling(find.byType(PageView), const Offset(300, 0), 1000);
      await settlePage();
      expect(find.byType(ChatView), findsOneWidget);
      expect(find.byTooltip('Attach file'), findsOneWidget);

      // 4. Swipe left again and tap the last chat's tab chip in the strip.
      await tester.fling(find.byType(ChatView), const Offset(-300, 0), 1000);
      await settlePage();
      expect(find.text('New tab'), findsOneWidget);
      await tester.tap(find.text('tab1'));
      await settlePage();
      expect(find.byType(ChatView), findsOneWidget);
      expect(find.byTooltip('Attach file'), findsOneWidget);

      // 5. Swipe left again and maybePop returns to the last chat tab without popping TerminalScreen.
      await tester.fling(find.byType(ChatView), const Offset(-300, 0), 1000);
      await settlePage();
      expect(find.text('New tab'), findsOneWidget);
      final ctx = tester.element(find.byType(TerminalScreen));
      final popped = await Navigator.of(ctx).maybePop();
      await settlePage();
      // PopScope(canPop: false) intercepts the pop, so maybePop reports true while leaving TerminalScreen mounted.
      expect(popped, isTrue);
      expect(find.byType(TerminalScreen), findsOneWidget);
      expect(find.byType(ChatView), findsOneWidget);
      expect(find.byTooltip('Attach file'), findsOneWidget);
    });

    testWidgets('Changes chip hides from AppBar when clean', (tester) async {
      SharedPreferences.setMockInitialValues({'last_seen_changelog': changelog.first.$1});
      final client = _CannedChanges([])
        ..setMachines(['m1'], [])
        ..switchMachine('m1')
        ..setSnapshotForTesting(SessionSnapshot(workspaces: [
          WorkspaceModel(
            id: 'w1',
            number: 1,
            label: 'clean-repo',
            agentStatus: 'idle',
            git: (
              top: '/p/clean',
              repo: '/p/clean/.git',
              name: 'clean',
              branch: 'main',
              ahead: 0,
              behind: 0,
              linked: false,
              changed: 0,
            ),
          ),
        ], tabs: [
          TabModel(id: 'w1:t0', workspaceId: 'w1', number: 1, label: 'sh', agentStatus: 'idle'),
        ], panes: [
          PaneModel(id: 'w1:p0', workspaceId: 'w1', tabId: 'w1:t0', focused: true, terminalTitle: '', agentStatus: 'idle'),
        ], agents: []))
        ..selectPane('w1:p0');
      await tester.pumpWidget(MaterialApp(home: TerminalScreen(client: client)));
      await tester.pump();

      expect(find.descendant(of: find.byType(AppBar), matching: find.byTooltip('Changes')), findsNothing);
    });

    testWidgets('The top bar button leads back to the chat, with no banner over the terminal', (tester) async {
      SharedPreferences.setMockInitialValues({'last_seen_changelog': changelog.first.$1});
      final client = HerdrClientService()
        ..setMachines(['m1'], [])
        ..switchMachine('m1')
        ..setSnapshotForTesting(SessionSnapshot.fromJson({
          'workspaces': [
            {'workspace_id': 'w1', 'number': 1, 'label': 'app', 'active_tab_id': 't1'},
          ],
          'tabs': [
            {'tab_id': 't1', 'workspace_id': 'w1', 'number': 1, 'label': 'claude'},
          ],
          'panes': [
            {'pane_id': 'w1:p1', 'workspace_id': 'w1', 'tab_id': 't1', 'focused': true, 'agent_status': 'idle'},
          ],
          'agents': [
            {'name': 'claude', 'pane_id': 'w1:p1', 'status': 'idle'},
          ],
        }))
        ..selectPane('w1:p1');
      await tester.pumpWidget(MaterialApp(home: TerminalScreen(client: client)));
      await tester.pump();

      expect(find.byType(ChatView), findsOneWidget);
      await tester.tap(find.byTooltip('More'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.text('Show terminal'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byType(ChatView), findsNothing);
      expect(find.text('Terminal view'), findsNothing);

      await tester.tap(find.byTooltip('More'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.text('Show as chat'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byType(ChatView), findsOneWidget);
    });
  });

  group('Phase 3 Interactive Diff & Queue', () {
    testWidgets('Comment on file button inserts @path into composer and closes Changes sheet', (tester) async {
      TerminalScreen.clearDraftsForTesting();
      SharedPreferences.setMockInitialValues({'last_seen_changelog': changelog.first.$1});
      final client = _CannedChanges([
        (
          path: 'lib/app.dart',
          diff: 'index 1..2 100644\n--- a/lib/app.dart\n+++ b/lib/app.dart\n'
              '@@ -10,3 +10,3 @@ class App\n keep\n-old line\n+new line\n keep too\n',
        ),
      ])
        ..setMachines(['100.1.2.3:7788'], [])
        ..setSnapshotForTesting(SessionSnapshot(workspaces: [
          WorkspaceModel(
            id: 'w1',
            number: 1,
            label: 'app',
            agentStatus: 'idle',
            git: (
              top: '/p/app',
              repo: '/p/app/.git',
              name: 'app',
              branch: 'main',
              ahead: 0,
              behind: 0,
              linked: false,
              changed: 1,
            ),
          ),
        ], tabs: [
          TabModel(id: 'w1:t0', workspaceId: 'w1', number: 1, label: 'sh', agentStatus: 'idle'),
        ], panes: [
          PaneModel(id: 'w1:p0', workspaceId: 'w1', tabId: 'w1:t0', focused: true, terminalTitle: '', agentStatus: 'idle'),
        ], agents: []))
        ..selectPane('w1:p0');
      await tester.pumpWidget(MaterialApp(home: TerminalScreen(client: client)));
      await tester.tap(find.byTooltip('Changes'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));

      await tester.tap(find.byTooltip('Comment on file'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(find.byType(BottomSheet), findsNothing);
      expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, '@lib/app.dart ');
    });

    testWidgets('Tapping a numbered diff line inserts @path:line into composer and closes Changes sheet',
        (tester) async {
      TerminalScreen.clearDraftsForTesting();
      SharedPreferences.setMockInitialValues({'last_seen_changelog': changelog.first.$1});
      final client = _CannedChanges([
        (
          path: 'lib/app.dart',
          diff: 'index 1..2 100644\n--- a/lib/app.dart\n+++ b/lib/app.dart\n'
              '@@ -10,3 +10,3 @@ class App\n keep\n-old line\n+new line\n keep too\n',
        ),
      ])
        ..setMachines(['100.1.2.3:7788'], [])
        ..setSnapshotForTesting(SessionSnapshot(workspaces: [
          WorkspaceModel(
            id: 'w1',
            number: 1,
            label: 'app',
            agentStatus: 'idle',
            git: (
              top: '/p/app',
              repo: '/p/app/.git',
              name: 'app',
              branch: 'main',
              ahead: 0,
              behind: 0,
              linked: false,
              changed: 1,
            ),
          ),
        ], tabs: [
          TabModel(id: 'w1:t0', workspaceId: 'w1', number: 1, label: 'sh', agentStatus: 'idle'),
        ], panes: [
          PaneModel(id: 'w1:p0', workspaceId: 'w1', tabId: 'w1:t0', focused: true, terminalTitle: '', agentStatus: 'idle'),
        ], agents: []))
        ..selectPane('w1:p0');
      await tester.pumpWidget(MaterialApp(home: TerminalScreen(client: client)));
      await tester.tap(find.byTooltip('Changes'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));

      await tester.tap(find.text('+new line'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(find.byType(BottomSheet), findsNothing);
      expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, '@lib/app.dart:11 ');
    });
  });

  group('Home redesign: Agents / Spaces / Machines', () {
    testWidgets('NavigationBar shows Agents, Spaces, Machines and no Inbox', (tester) async {
      SharedPreferences.setMockInitialValues({'last_seen_changelog': changelog.first.$1});
      final client = HerdrClientService()
        ..setMachines(['m1'], ['m1=box'])
        ..switchMachine('m1')
        ..setConnectedForTesting('m1', true);
      await tester.pumpWidget(MaterialApp(home: AgentsHomeScreen(client: client)));
      await tester.pump();

      final nav = find.byType(NavigationBar);
      expect(find.descendant(of: nav, matching: find.text('Agents')), findsOneWidget);
      expect(find.descendant(of: nav, matching: find.text('Spaces')), findsOneWidget);
      expect(find.descendant(of: nav, matching: find.text('Machines')), findsOneWidget);
      expect(find.descendant(of: nav, matching: find.text('Inbox')), findsNothing);
    });

    testWidgets('Swiping sideways switches between Agents, Spaces and Machines, and search keeps the tab',
        (tester) async {
      SharedPreferences.setMockInitialValues({'last_seen_changelog': changelog.first.$1});
      final client = HerdrClientService()
        ..setMachines(['m1'], ['m1=box'])
        ..switchMachine('m1')
        ..setConnectedForTesting('m1', true)
        ..setSnapshotForTesting(SessionSnapshot(
          workspaces: [
            WorkspaceModel(id: 'w1', number: 1, label: 'backend', agentStatus: 'idle', folder: '/home/u/backend'),
          ],
          tabs: const [],
          panes: const [],
          agents: const [],
        ));
      await tester.pumpWidget(MaterialApp(home: AgentsHomeScreen(client: client)));
      await tester.pumpAndSettle();

      int selectedIndex() => tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex;
      Finder appBarTitle(String text) => find.descendant(of: find.byType(AppBar), matching: find.text(text));

      expect(selectedIndex(), 0);
      expect(appBarTitle('Agents'), findsOneWidget);

      await tester.drag(find.byType(PageView), const Offset(-500, 0));
      await tester.pumpAndSettle();
      expect(selectedIndex(), 1);
      expect(appBarTitle('Spaces'), findsOneWidget);

      // Opening and closing search preserves the active tab.
      await tester.tap(find.byTooltip('Search'));
      await tester.pumpAndSettle();
      expect(find.byType(BackButton), findsOneWidget);
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      expect(selectedIndex(), 1);
      expect(appBarTitle('Spaces'), findsOneWidget);

      await tester.drag(find.byType(PageView), const Offset(-500, 0));
      await tester.pumpAndSettle();
      expect(selectedIndex(), 2);
      expect(appBarTitle('Machines'), findsOneWidget);

      await tester.drag(find.byType(PageView), const Offset(500, 0));
      await tester.pumpAndSettle();
      expect(selectedIndex(), 1);
      expect(appBarTitle('Spaces'), findsOneWidget);

      await tester.drag(find.byType(PageView), const Offset(500, 0));
      await tester.pumpAndSettle();
      expect(selectedIndex(), 0);
      expect(appBarTitle('Agents'), findsOneWidget);
    });

    testWidgets('Agents tab toggles between priority and group-by-space views', (tester) async {
      SharedPreferences.setMockInitialValues({'last_seen_changelog': changelog.first.$1});
      final client = HerdrClientService()
        ..setMachines(['m1'], ['m1=box'])
        ..switchMachine('m1')
        ..setSnapshotForTesting(SessionSnapshot(
          workspaces: [
            WorkspaceModel(id: 'w1', number: 1, label: 'backend', agentStatus: 'blocked', folder: '/home/u/Projects/backend'),
            WorkspaceModel(id: 'w2', number: 2, label: 'frontend', agentStatus: 'working', folder: '/home/u/Projects/frontend'),
          ],
          tabs: [
            TabModel(id: 't1', workspaceId: 'w1', number: 1, label: '', agentStatus: 'blocked'),
            TabModel(id: 't2', workspaceId: 'w2', number: 1, label: '', agentStatus: 'working'),
          ],
          panes: [
            PaneModel(id: 'p1', workspaceId: 'w1', tabId: 't1', focused: true, terminalTitle: 'Fix API', agentStatus: 'blocked'),
            PaneModel(id: 'p2', workspaceId: 'w2', tabId: 't2', focused: false, terminalTitle: 'Build UI', agentStatus: 'working'),
          ],
          agents: [
            AgentModel(name: 'claude', paneId: 'p1', status: 'blocked'),
            AgentModel(name: 'codex', paneId: 'p2', status: 'working'),
          ],
        ))
        ..setConnectedForTesting('m1', true);
      await tester.pumpWidget(MaterialApp(home: AgentsHomeScreen(client: client)));
      await tester.pump();

      // Default: grouped by priority.
      expect(find.byTooltip('Group by space'), findsOneWidget);
      expect(find.textContaining('Needs you'), findsOneWidget);
      expect(find.textContaining('Working'), findsOneWidget);
      expect(find.text('backend'), findsOneWidget);
      expect(find.text('frontend'), findsOneWidget);

      // Toggle to group by space.
      await tester.tap(find.byTooltip('Group by space'));
      await tester.pump();
      expect(client.groupBySpace, isTrue);
      expect(find.byTooltip('Sort by priority'), findsOneWidget);
      expect(find.text('Fix API'), findsOneWidget);
      expect(find.text('Build UI'), findsOneWidget);
      // Space headers appear, and rows show status labels.
      expect(find.textContaining('backend'), findsOneWidget);
      expect(find.textContaining('frontend'), findsOneWidget);
      expect(find.text('Needs you'), findsOneWidget);
      expect(find.text('Working…'), findsOneWidget);
    });

    testWidgets('Group-by-space view places hibernated agents inside their own spaces', (tester) async {
      SharedPreferences.setMockInitialValues({'last_seen_changelog': changelog.first.$1});
      final client = HerdrClientService()
        ..setMachines(['m1'], ['m1=box'])
        ..switchMachine('m1')
        ..setSnapshotForTesting(SessionSnapshot(
          workspaces: [
            WorkspaceModel(id: 'w1', number: 1, label: 'backend', agentStatus: 'working', folder: '/home/u/Projects/backend'),
            WorkspaceModel(id: 'w2', number: 2, label: 'frontend', agentStatus: 'idle', folder: '/home/u/Projects/frontend'),
          ],
          tabs: [
            TabModel(id: 't1', workspaceId: 'w1', number: 1, label: '', agentStatus: 'working'),
            TabModel(id: 't2', workspaceId: 'w1', number: 2, label: '', agentStatus: 'idle'),
            TabModel(id: 't3', workspaceId: 'w2', number: 1, label: '', agentStatus: 'idle'),
          ],
          panes: [
            PaneModel(id: 'p1', workspaceId: 'w1', tabId: 't1', focused: true, terminalTitle: 'Fix API', agentStatus: 'working'),
            PaneModel(id: 'p2', workspaceId: 'w1', tabId: 't2', focused: false, terminalTitle: 'Old backend', agentStatus: 'idle'),
            PaneModel(id: 'p3', workspaceId: 'w2', tabId: 't3', focused: false, terminalTitle: 'Old frontend', agentStatus: 'idle'),
          ],
          agents: [
            AgentModel(name: 'claude', paneId: 'p1', status: 'working'),
          ],
          hibernated: const [
            HibernatedAgent(
              paneId: 'p2',
              agentKey: 'claude',
              agentName: 'Claude',
              command: 'claude --resume s1',
              title: 'Sleeping API task',
              workspaceId: 'w1',
              tabId: 't2',
              placeName: 'backend',
            ),
            HibernatedAgent(
              paneId: 'p3',
              agentKey: 'claude',
              agentName: 'Claude',
              command: 'claude --resume s2',
              title: 'Sleeping UI task',
              workspaceId: 'w2',
              tabId: 't3',
              placeName: 'frontend',
            ),
          ],
        ))
        ..setConnectedForTesting('m1', true);
      await tester.pumpWidget(MaterialApp(home: AgentsHomeScreen(client: client)));
      await tester.pump();

      // Priority view keeps a separate Hibernated section.
      expect(find.text('Hibernated  2'), findsOneWidget);

      // Toggle to group by space.
      await tester.tap(find.byTooltip('Group by space'));
      await tester.pump();

      // No separate Hibernated section header; both spaces show with combined counts.
      expect(find.text('Hibernated  2'), findsNothing);
      expect(find.text('backend  2'), findsOneWidget);
      expect(find.text('frontend  1'), findsOneWidget);

      // Hibernated rows are labeled explicitly and ordered under their own space headers.
      expect(find.textContaining('Hibernated before restart'), findsNWidgets(2));
      final backendY = tester.getTopLeft(find.text('backend  2')).dy;
      final activeApiY = tester.getTopLeft(find.text('Fix API')).dy;
      final hibernatedApiY = tester.getTopLeft(find.text('Sleeping API task')).dy;
      final frontendY = tester.getTopLeft(find.text('frontend  1')).dy;
      final hibernatedUiY = tester.getTopLeft(find.text('Sleeping UI task')).dy;

      expect(backendY, lessThan(activeApiY));
      expect(activeApiY, lessThan(hibernatedApiY));
      expect(hibernatedApiY, lessThan(frontendY));
      expect(frontendY, lessThan(hibernatedUiY));
    });

    testWidgets('Spaces tab shows formatted paths and no nested agent rows', (tester) async {
      SharedPreferences.setMockInitialValues({'last_seen_changelog': changelog.first.$1});
      final client = HerdrClientService()
        ..setMachines(['m1'], ['m1=box'])
        ..switchMachine('m1')
        ..setSnapshotForTesting(SessionSnapshot(
          workspaces: [
            WorkspaceModel(
              id: 'w1',
              number: 1,
              label: 'herdr-mobile',
              agentStatus: 'working',
              folder: '/home/xicu/Projects/herdr-mobile',
            ),
          ],
          tabs: [
            TabModel(id: 't1', workspaceId: 'w1', number: 1, label: '', agentStatus: 'working'),
          ],
          panes: [
            PaneModel(
              id: 'p1',
              workspaceId: 'w1',
              tabId: 't1',
              focused: true,
              terminalTitle: 'Refactor UI',
              agentStatus: 'working',
            ),
          ],
          agents: [
            AgentModel(name: 'claude', paneId: 'p1', status: 'working'),
          ],
        ))
        ..setConnectedForTesting('m1', true);
      await tester.pumpWidget(MaterialApp(home: AgentsHomeScreen(client: client)));
      await tester.pump();

      await tester.tap(find.descendant(of: find.byType(NavigationBar), matching: find.text('Spaces')));
      await tester.pump();

      expect(find.byType(WorkspaceList), findsOneWidget);
      expect(find.text('~/Projects/herdr-mobile'), findsOneWidget);
      expect(find.text('Refactor UI'), findsNothing);
    });

    testWidgets('Machines tab has no Reorder machines button and uses ReorderableListView', (tester) async {
      SharedPreferences.setMockInitialValues({'last_seen_changelog': changelog.first.$1});
      final client = HerdrClientService()
        ..setMachines(['m1', 'm2'], ['m1=laptop', 'm2=server'])
        ..switchMachine('m1')
        ..setConnectedForTesting('m1', true)
        ..setConnectedForTesting('m2', true);
      await tester.pumpWidget(MaterialApp(home: AgentsHomeScreen(client: client)));
      await tester.pump();

      await tester.tap(find.descendant(of: find.byType(NavigationBar), matching: find.text('Machines')));
      await tester.pump();

      expect(find.byTooltip('Reorder machines'), findsNothing);
      expect(find.descendant(of: find.byType(MachineList), matching: find.byType(ReorderableListView)), findsOneWidget);
      expect(find.text('laptop'), findsOneWidget);
      expect(find.text('server'), findsOneWidget);
    });

    testWidgets('Custom emojis render for ProjectIcon and AgentIcon', (tester) async {
      SharedPreferences.setMockInitialValues({'last_seen_changelog': changelog.first.$1});
      final client = HerdrClientService()
        ..setMachines(['m1'], ['m1=box'])
        ..switchMachine('m1')
        ..setSpaceEmoji('m1', 'w1', '💰')
        ..setAgentEmoji('m1', 'p1', '🧠');
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Row(
            children: [
              ProjectIcon(name: 'Finanzas', emoji: client.spaceEmoji('m1', 'w1')),
              AgentIcon(name: 'claude', emoji: client.agentEmoji('m1', 'p1')),
            ],
          ),
        ),
      ));
      await tester.pump();

      expect(find.text('💰'), findsOneWidget);
      expect(find.text('🧠'), findsOneWidget);
    });

    testWidgets('Tab chips show hibernated over muted icon, and tab menu includes agent actions', (tester) async {
      SharedPreferences.setMockInitialValues({'last_seen_changelog': changelog.first.$1});
      final client = HerdrClientService()
        ..setMachines(['m1'], ['m1=box'])
        ..switchMachine('m1')
        ..setMuted('p1', true, 'm1')
        ..setMuted('p2', true, 'm1')
        ..setSnapshotForTesting(SessionSnapshot(
          workspaces: [
            WorkspaceModel(id: 'w1', number: 1, label: 'app', agentStatus: 'idle'),
          ],
          tabs: [
            TabModel(id: 't1', workspaceId: 'w1', number: 1, label: 'Both', agentStatus: 'idle'),
            TabModel(id: 't2', workspaceId: 'w1', number: 2, label: 'Muted', agentStatus: 'idle'),
            TabModel(id: 't3', workspaceId: 'w1', number: 3, label: 'Plain', agentStatus: 'idle'),
          ],
          panes: [
            PaneModel(id: 'p1', workspaceId: 'w1', tabId: 't1', focused: true, terminalTitle: '', agentStatus: 'idle'),
            PaneModel(id: 'p2', workspaceId: 'w1', tabId: 't2', focused: false, terminalTitle: '', agentStatus: 'idle'),
            PaneModel(id: 'p3', workspaceId: 'w1', tabId: 't3', focused: false, terminalTitle: '', agentStatus: 'idle'),
          ],
          agents: [
            AgentModel(name: 'claude', paneId: 'p1', status: 'idle'),
            AgentModel(name: 'claude', paneId: 'p2', status: 'idle'),
            AgentModel(name: 'claude', paneId: 'p3', status: 'idle'),
          ],
          hibernated: const [
            HibernatedAgent(
              paneId: 'p1',
              agentKey: 'claude',
              agentName: 'Claude Code',
              command: 'claude --resume abc',
              title: 'Sleeping',
              sleepAt: 1000,
            ),
          ],
        ))
        ..selectPane('p1');
      await tester.pumpWidget(MaterialApp(home: TerminalScreen(client: client)));
      await tester.pump();

      final appBar = find.byType(AppBar);
      // p1 is both hibernated and muted: only bedtime icon shows (not muted icon).
      expect(find.descendant(of: appBar, matching: find.byIcon(Icons.bedtime_outlined)), findsOneWidget);
      // p2 is only muted: muted icon shows.
      expect(find.descendant(of: appBar, matching: find.byIcon(Icons.notifications_off_outlined)), findsOneWidget);

      // Long-press on p2's tab shows agent actions (Pin, Unmute, Close tab).
      await tester.longPress(find.descendant(of: appBar, matching: find.text('Muted')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Pin'), findsOneWidget);
      expect(find.text('Unmute'), findsOneWidget);
      expect(find.text('Close tab'), findsOneWidget);
    });

    testWidgets('Usage button sits to the left of the model selector', (tester) async {
      SharedPreferences.setMockInitialValues({'last_seen_changelog': changelog.first.$1});
      final client = HerdrClientService()
        ..setMachines(['m1'], ['m1=box'])
        ..switchMachine('m1')
        ..setSnapshotForTesting(SessionSnapshot(
          workspaces: [
            WorkspaceModel(id: 'w1', number: 1, label: 'app', agentStatus: 'idle'),
          ],
          tabs: [
            TabModel(id: 't1', workspaceId: 'w1', number: 1, label: 'One', agentStatus: 'idle'),
          ],
          panes: [
            PaneModel(id: 'p1', workspaceId: 'w1', tabId: 't1', focused: true, terminalTitle: '', agentStatus: 'idle'),
          ],
          agents: [
            AgentModel(
              name: 'claude',
              paneId: 'p1',
              status: 'idle',
              usage: AgentUsage.fromJson({
                'at': DateTime.now().millisecondsSinceEpoch,
                'usage': {
                  'limits': [
                    {'label': '5h', 'percent': 0.25},
                  ],
                },
              }),
            ),
          ],
        ))
        ..selectPane('p1');
      await tester.pumpWidget(MaterialApp(home: TerminalScreen(client: client)));
      await tester.pump();

      final usageBox = tester.getCenter(find.byTooltip('Usage and quotas'));
      final modelBox = tester.getCenter(find.byTooltip('Model'));
      expect((usageBox.dy - modelBox.dy).abs(), lessThan(4));
      expect(usageBox.dx, lessThan(modelBox.dx));
    });

    testWidgets('Hibernated agent shows renamed label and Select all includes hibernated agents', (tester) async {
      SharedPreferences.setMockInitialValues({'last_seen_changelog': changelog.first.$1});
      final client = _HomeTestClient()
        ..connectedMachines.add('m1')
        ..labels['m1/p2'] = 'Renamed sleeper'
        ..setMachines(['m1'], ['m1=box'])
        ..switchMachine('m1')
        ..setSnapshotForTesting(SessionSnapshot(
          workspaces: [WorkspaceModel(id: 'w1', number: 1, label: 'app', agentStatus: 'idle')],
          tabs: [TabModel(id: 't1', workspaceId: 'w1', number: 1, label: 'main', agentStatus: 'idle')],
          panes: [PaneModel(id: 'p1', workspaceId: 'w1', tabId: 't1', focused: true, terminalTitle: 'Live agent', agentStatus: 'idle')],
          agents: [AgentModel(paneId: 'p1', name: 'claude', status: 'idle')],
          hibernated: const [
            HibernatedAgent(
              paneId: 'p2',
              agentKey: 'claude',
              agentName: 'Claude',
              command: 'claude --resume p2',
              title: 'Old title',
              placeName: 'app',
              sleepAt: 0,
            ),
          ],
        ));

      await tester.pumpWidget(MaterialApp(home: AgentsHomeScreen(client: client)));
      await tester.pumpAndSettle();

      // Renamed label is visible on the hibernated row.
      expect(find.text('Renamed sleeper'), findsOneWidget);

      // Select live agent via long press, then tap More -> Select all.
      await tester.longPress(find.byKey(const ValueKey('m1/p1')));
      await tester.pumpAndSettle();
      expect(find.text('1'), findsOneWidget);

      await tester.tap(find.byTooltip('More'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Select all'));
      await tester.pumpAndSettle();
      expect(find.text('2'), findsOneWidget);
    });

    testWidgets('Hibernated wake icon right edge aligns with active agent trailing edge', (tester) async {
      SharedPreferences.setMockInitialValues({'last_seen_changelog': changelog.first.$1});
      final now = DateTime.now().millisecondsSinceEpoch;
      final client = _HomeTestClient()
        ..connectedMachines.add('m1')
        ..setMachines(['m1'], ['m1=box'])
        ..switchMachine('m1')
        ..setSnapshotForTesting(SessionSnapshot(
          workspaces: [WorkspaceModel(id: 'w1', number: 1, label: 'app', agentStatus: 'idle')],
          tabs: [TabModel(id: 't1', workspaceId: 'w1', number: 1, label: 'main', agentStatus: 'idle')],
          panes: [PaneModel(id: 'p1', workspaceId: 'w1', tabId: 't1', focused: true, terminalTitle: 'Live agent', agentStatus: 'idle')],
          agents: [AgentModel(paneId: 'p1', name: 'claude', status: 'idle')],
          hibernated: [
            HibernatedAgent(
              paneId: 'p2',
              agentKey: 'claude',
              agentName: 'Claude',
              command: 'claude --resume p2',
              title: 'Sleeping task',
              placeName: 'app',
              sleepAt: now - 3600000,
            ),
          ],
        ));

      await tester.pumpWidget(MaterialApp(home: AgentsHomeScreen(client: client)));
      await tester.pumpAndSettle();

      final wakeIconRight = tester.getTopRight(find.byIcon(Icons.wb_sunny_outlined)).dx;
      final wakeTileRight = tester.getTopRight(find.ancestor(
        of: find.byIcon(Icons.wb_sunny_outlined),
        matching: find.byType(ListTile),
      )).dx;
      final activeTile = find.descendant(
        of: find.byKey(const ValueKey('m1/p1')),
        matching: find.byType(ListTile),
      );
      final activeMarkRight = tester.getTopRight(find.descendant(
        of: activeTile,
        matching: find.byType(StatusGlyph),
      )).dx;

      expect(wakeIconRight, closeTo(activeMarkRight, 0.5));
      expect(wakeTileRight - wakeIconRight, closeTo(24.0, 0.5));
    });

    testWidgets('MachineDialog handles disconnecting bridge without assertion', (tester) async {
      SharedPreferences.setMockInitialValues({'last_seen_changelog': changelog.first.$1});
      final client = _HomeTestClient()
        ..connectedMachines.add('bridge')
        ..setMachines(['bridge'], ['bridge=Bridge'])
        ..switchMachine('bridge')
        ..setSnapshotForTesting(SessionSnapshot(workspaces: [], tabs: [], panes: [], agents: []));

      await tester.pumpWidget(MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: ElevatedButton(
              onPressed: () => showMachinePage(context, client),
              child: const Text('Open'),
            ),
          ),
        ),
      ));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      // Select the connected bridge in "Connect from".
      await tester.tap(find.byType(DropdownButtonFormField<String?>));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Bridge').last);
      await tester.pumpAndSettle();

      // Now disconnect the bridge while the dialog is open.
      client.connectedMachines.remove('bridge');
      client.disconnect('bridge');
      await tester.pumpAndSettle();

      // No exception / assertion, and dialog stays usable.
      expect(tester.takeException(), isNull);
      expect(find.text('Add machine'), findsOneWidget);
    });

    testWidgets('Workspace search matches folder and git branch with ProjectIcon and gitTail', (tester) async {
      SharedPreferences.setMockInitialValues({'last_seen_changelog': changelog.first.$1});
      final client = _HomeTestClient()
        ..connectedMachines.add('m1')
        ..setMachines(['m1'], ['m1=box'])
        ..switchMachine('m1')
        ..setSnapshotForTesting(SessionSnapshot(
          workspaces: [
            WorkspaceModel(
              id: 'w1',
              number: 1,
              label: 'Alpha',
              folder: '/home/u/src/secret-repo',
              agentStatus: 'idle',
              git: (
                repo: '/home/u/src/secret-repo/.git',
                top: '/home/u/src/secret-repo',
                name: 'secret-repo',
                branch: 'feat/cool-search',
                ahead: 1,
                behind: 0,
                linked: false,
                changed: 0,
              ),
            ),
          ],
          tabs: [],
          panes: [],
          agents: [],
        ));

      await tester.pumpWidget(MaterialApp(home: AgentsHomeScreen(client: client)));
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('Search'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'cool-search');
      await tester.pumpAndSettle();

      expect(find.text('Alpha'), findsOneWidget);
      expect(find.byType(ProjectIcon), findsOneWidget);
      expect(find.textContaining('feat/cool-search'), findsOneWidget);
    });
  });
}

class _NoopSendClient extends HerdrClientService {
  @override
  Future<String?> sendChat(String m, String paneId, String text) async => null;
}

class _Phase1Client extends HerdrClientService {
  String? createdTabWs;
  String? createdWorkspaceOn;
  String? createdWorkspaceFolder;
  final List<({String m, String? path, bool showHidden})> listFolderCalls = [];

  @override
  Future<String?> createTab(String workspaceId, [Map? agent]) async {
    createdTabWs = workspaceId;
    return 'w1:p1';
  }

  @override
  Future<String?> createWorkspace({String? folder, String? on}) async {
    createdWorkspaceOn = on;
    createdWorkspaceFolder = folder;
    return 'w1:p1';
  }

  @override
  Future<({String path, String home, List<String> dirs})> listFolders(
    String m, {
    String? path,
    bool showHidden = false,
  }) async {
    listFolderCalls.add((m: m, path: path, showHidden: showHidden));
    final home = m == 'm2' ? '/srv' : '/home/u';
    final raw = (path == null || path.isEmpty || path == '~')
        ? home
        : path.startsWith('~/')
            ? '$home/${path.substring(2)}'
            : path;
    final tree = m == 'm2'
        ? <String, List<String>>{
            '/srv': ['srv-apps', 'logs'],
            '/srv/srv-apps': ['api'],
          }
        : <String, List<String>>{
            '/home/u': ['Projects', 'docs', if (showHidden) '.config'],
            '/home/u/Projects': ['herdr-mobile'],
            '/home/u/Projects/herdr-mobile': [],
            '/home/u/docs': [],
          };
    final dirs = tree[raw];
    if (dirs == null) throw 'Folder not found: $raw';
    return (path: raw, home: home, dirs: dirs);
  }
}

class _FakeHcLink extends HcLink {
  _FakeHcLink(this._handler) : super(const Stream.empty(), (_) {}, () {});
  final dynamic Function(String method, Map<String, dynamic> params) _handler;

  @override
  Future<dynamic> call(String method, [Map<String, dynamic> params = const {}]) async => _handler(method, params);
}

class _RecordingClient extends HerdrClientService {
  String? addedBridge;
  String? addedTarget;
  String? addedName;

  @override
  Future<bool> addSshMachine(String bridge, String target, String name, {bool installFileSkill = false}) async {
    addedBridge = bridge;
    addedTarget = target;
    addedName = name;
    return true;
  }
}


/// A client whose space's changes are [changes], with no machine to ask.
class _CannedChanges extends HerdrClientService {
  _CannedChanges(this.changes);
  final List<({String path, String diff})> changes;
  @override
  Future<List<({String path, String diff})>> changesOf(WorkspaceModel ws, {required String on}) async => changes;
}

class _HomeTestClient extends HerdrClientService {
  final Set<String> connectedMachines = {};
  final Map<String, String> labels = {};

  @override
  bool isConnected(String m) => connectedMachines.contains(m);

  @override
  String agentLabel(String m, String paneId) => labels['$m/$paneId'] ?? super.agentLabel(m, paneId);
}
