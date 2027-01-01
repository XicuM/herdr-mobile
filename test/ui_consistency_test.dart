// What a press, a shortcut or a setting does matches what's on screen: holds, hidden bars, split shells, layouts.
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_mobile/changelog.dart';
import 'package:herdr_mobile/l10n/l10n.dart';
import 'package:herdr_mobile/models/agent_status.dart';
import 'package:herdr_mobile/models/session.dart';
import 'package:herdr_mobile/services/herdr_client.dart';
import 'package:herdr_mobile/ui/screens/agents_home_screen.dart';
import 'package:herdr_mobile/ui/screens/settings_screen.dart';
import 'package:herdr_mobile/ui/screens/terminal_screen.dart';
import 'package:herdr_mobile/ui/widgets/chat_view.dart';
import 'package:herdr_mobile/ui/widgets/keyboard_accessory_bar.dart';
import 'package:herdr_mobile/ui/widgets/machines.dart';
import 'package:herdr_mobile/ui/widgets/workspaces.dart';
import 'package:shared_preferences/shared_preferences.dart';

const m = 'me@home', other = 'me@work';

GitInfo git(String top, String repo, {bool linked = false, String? branch = 'main', int changed = 0}) => (
      top: top, repo: '$repo/.git', name: repo.split('/').last, branch: branch, //
      ahead: 0, behind: 0, linked: linked, changed: changed,
    );
WorkspaceModel ws(String id, String label, [GitInfo? g]) =>
    WorkspaceModel(id: id, number: 1, label: label, agentStatus: 'idle', git: g, folder: '/p/$label');
TabModel tab(String id, String w) => TabModel(id: id, workspaceId: w, number: 1, label: '', agentStatus: 'idle');
PaneModel pane(String id, String w, String t, [String title = '', String status = 'idle']) =>
    PaneModel(id: id, workspaceId: w, tabId: t, focused: false, terminalTitle: title, agentStatus: status);
AgentModel agent(String p, {String name = 'claude', String status = 'idle', String? parent}) =>
    AgentModel(name: name, paneId: p, status: status, parent: parent);

/// A space with a tab and terminal for each of [spaces].
SessionSnapshot plain(List<WorkspaceModel> spaces) => SessionSnapshot(workspaces: spaces, tabs: [
      for (final w in spaces) tab('${w.id}:t', w.id),
    ], panes: [
      for (final w in spaces) pane('${w.id}:p', w.id, '${w.id}:t', 'sh'),
    ], agents: []);

SessionSnapshot one({String name = 'claude', String status = 'idle', GitInfo? g}) => SessionSnapshot(
    workspaces: [ws('w1', 'solo', g)], tabs: [tab('a', 'w1')],
    panes: [pane('p1', 'w1', 'a', 'Fix it', status)], agents: [agent('p1', name: name, status: status)]);

class FakeClient extends HerdrClientService {
  final reads = <String>[];
  String? fault;
  @override
  String? errorOf(String m) => fault ?? super.errorOf(m);
  @override
  Future<List<({String path, String diff})>> changesOf(WorkspaceModel ws, {required String on}) async =>
      [(path: 'lib/a.dart', diff: '@@ -1 +1 @@\n-x\n+y\n')];
  @override
  Future<({String text, int lines})?> readFile(String m, String path, {String? cwd, int limit = 10000}) async {
    reads.add(path);
    return path.endsWith('.dart') ? (text: 'void main() {}', lines: 1) : null;
  }
  @override
  Future<String?> createWorkspace({String? folder, String? on}) async => 'w1:p';
  @override
  Future<({String path, String home, List<String> dirs})> listFolders(String m,
          {String? path, bool showHidden = false}) async =>
      (path: path ?? '/home/me', home: '/home/me', dirs: const <String>[]);
}

Future<FakeClient> client({List<String> machines = const [m], Map<String, Object> prefs = const {}}) async {
  SharedPreferences.setMockInitialValues({'last_seen_changelog': changelog.first.$1, ...prefs});
  return FakeClient()
    ..load(await SharedPreferences.getInstance())
    ..setMachines(machines, [])
    ..switchMachine(machines.first);
}

/// The Connecting and working spinners never settle, so step past each animation instead.
Future<void> settle(WidgetTester t) async {
  for (var i = 0; i < 6; i++) {
    await t.pump(const Duration(milliseconds: 300));
  }
}

void size(WidgetTester t, double w, double h) {
  t.view.physicalSize = Size(w, h);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
}

Future<void> openTab(WidgetTester t, String name) async {
  await t.tap(find.descendant(of: find.byType(NavigationBar), matching: find.text(name)));
  await settle(t);
}

Future<void> chord(WidgetTester t, LogicalKeyboardKey held, LogicalKeyboardKey key) async {
  await t.sendKeyDownEvent(held);
  await t.sendKeyEvent(key);
  await t.sendKeyUpEvent(held);
  await settle(t);
}

/// The SDK's own Roboto, since the tests' font is a square a letter, which fits nowhere. False where it isn't there.
Future<bool> loadRoboto() async {
  final dir = '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts';
  final files = [for (final w in ['Regular', 'Medium', 'Bold', 'Black']) File('$dir/Roboto-$w.ttf')];
  if (!files.every((f) => f.existsSync())) return false;
  final loader = FontLoader('Roboto');
  for (final f in files) {
    loader.addFont(Future.value(ByteData.sublistView(f.readAsBytesSync())));
  }
  await loader.load();
  return true;
}

void main() {
  for (final (what, spaces) in [
    ('the only space', [ws('w1', 'solo')]),
    ('a worktree', [
      ws('w1', 'app', git('/p/app', '/p/app')),
      ws('w2', 'solo', git('/w/solo', '/p/app', linked: true, branch: 'x')),
      ws('w3', 'last'),
    ]),
    ('one of several', [ws('w1', 'solo'), ws('w2', 'last')]),
  ]) {
    testWidgets('Holding $what shows its menu and nothing else; a tap opens it', (t) async {
      size(t, 400, 800);
      final c = await client()
        ..setSnapshotForTesting(plain(spaces))
        ..setConnectedForTesting(m, true);
      await t.pumpWidget(MaterialApp(home: AgentsHomeScreen(client: c)));
      await openTab(t, 'Spaces');
      final row = find.descendant(of: find.byType(WorkspaceList), matching: find.text('solo'));
      await t.longPress(row);
      await settle(t);
      expect(find.text('Rename'), findsOneWidget);
      expect(find.byType(TerminalScreen), findsNothing);
      await t.tapAt(const Offset(390, 790));
      await settle(t);
      await t.tap(row);
      await settle(t);
      expect(find.byType(TerminalScreen), findsOneWidget);
    });
  }

  testWidgets('Holding a space found by searching shows its menu, not its terminal', (t) async {
    size(t, 400, 800);
    final c = await client()
      ..setSnapshotForTesting(plain([ws('w1', 'solo'), ws('w2', 'last')]))
      ..setConnectedForTesting(m, true);
    await t.pumpWidget(MaterialApp(home: AgentsHomeScreen(client: c)));
    await t.tap(find.byTooltip('Search'));
    await settle(t);
    await t.enterText(find.byType(TextField), 'solo');
    await settle(t);
    await t.longPress(find.widgetWithText(ListTile, 'solo').first);
    await settle(t);
    expect(find.text('Rename'), findsOneWidget);
    expect(find.byType(TerminalScreen), findsNothing);
  });

  testWidgets("Another machine's space menu leaves the one on screen there", (t) async {
    size(t, 1200, 900);
    final c = await client(machines: [m, other]);
    for (final (x, n) in [(m, 'home'), (other, 'work')]) {
      c
        ..setSnapshotForTesting(plain([ws('w1', 'at $n'), ws('w2', 'more $n')]), x)
        ..setConnectedForTesting(x, true);
    }
    c
      ..switchMachine(m)
      ..selectPane('w1:p');
    await t.pumpWidget(MaterialApp(home: AgentsHomeScreen(client: c)));
    await settle(t);
    await openTab(t, 'Spaces');
    final g = await t.startGesture(t.getCenter(find.text('at work')),
        kind: PointerDeviceKind.mouse, buttons: kSecondaryMouseButton);
    await g.up();
    await settle(t);
    expect(find.text('Rename'), findsOneWidget);
    expect(c.machine, m);
  });

  testWidgets('A new space opens, on its own machine', (t) async {
    size(t, 400, 800);
    final c = await client()
      ..setSnapshotForTesting(plain([ws('w1', 'solo')]))
      ..setConnectedForTesting(m, true);
    await t.pumpWidget(MaterialApp(home: AgentsHomeScreen(client: c)));
    await openTab(t, 'Spaces');
    await t.tap(find.byTooltip('New space'));
    await settle(t);
    await t.tap(find.descendant(of: find.byType(BottomSheet), matching: find.byType(FilledButton)));
    await settle(t);
    expect(find.byType(TerminalScreen), findsOneWidget);
  });

  testWidgets('A shell split beside an agent has none of its model, usage or commands', (t) async {
    size(t, 400, 800);
    final c = await client()
      ..setSnapshotForTesting(SessionSnapshot(workspaces: [ws('w1', 'solo')], tabs: [tab('a', 'w1')], panes: [
        pane('p1', 'w1', 'a', 'zsh', 'unknown'),
        pane('p2', 'w1', 'a', 'Fix it'),
      ], agents: [agent('p2', name: 'grok')]))
      ..setConnectedForTesting(m, true)
      ..selectPane('p1');
    await t.pumpWidget(MaterialApp(home: TerminalScreen(client: c)));
    await settle(t);
    expect(find.byTooltip('Model'), findsNothing);
    await t.enterText(find.byType(TextField), '/mod');
    await settle(t);
    expect(find.textContaining('/model'), findsNothing);
    c.selectPane('p2');
    await settle(t);
    expect(find.byTooltip('Model'), findsNothing);
    await t.enterText(find.byType(TextField), '/mod');
    await settle(t);
    expect(find.textContaining('/model'), findsOneWidget);
  });

  testWidgets('With the message bar hidden the keyboard and its keys can still be reached', (t) async {
    size(t, 400, 800);
    final c = await client(prefs: {'hide_message_terminal': true})
      ..setChatByDefault(false)
      ..setSnapshotForTesting(one())
      ..setConnectedForTesting(m, true)
      ..selectPane('p1');
    await t.pumpWidget(MaterialApp(home: TerminalScreen(client: c)));
    await settle(t);
    expect(find.byType(TextField), findsNothing);
    expect(find.byType(KeyboardAccessoryBar), findsNothing);

    // Its button, in the top bar, opens the keyboard, which brings the unified terminal bar.
    await t.tap(find.byTooltip('Keyboard'));
    t.view.viewInsets = const FakeViewPadding(bottom: 300);
    await settle(t);
    expect(find.byType(KeyboardAccessoryBar), findsOneWidget);
    expect(find.byType(TextField), findsOneWidget);
    expect(find.byTooltip('Keyboard'), findsNothing);
    await t.tap(find.byTooltip('Hide keyboard'));
    t.view.viewInsets = FakeViewPadding.zero;
    await settle(t);
    expect(find.byType(KeyboardAccessoryBar), findsNothing);

    // So does an agent that asks something.
    c.setSnapshotForTesting(one(status: 'blocked'));
    await settle(t);
    expect(find.byType(KeyboardAccessoryBar), findsOneWidget);
  });

  for (final (what, name, prefs, chats) in [
    ('the bar is hidden', 'grok', {'hide_message_terminal': true}, false),
    ('a chat agent shows its terminal', 'claude', <String, Object>{}, true),
  ]) {
    testWidgets('Commenting on a changed file shows the box it goes in when $what', (t) async {
      size(t, 400, 800);
      final c = await client(prefs: prefs)
        ..setSnapshotForTesting(one(name: name, g: git('/p', '/p', changed: 1)))
        ..setConnectedForTesting(m, true)
        ..selectPane('p1');
      TerminalScreen.clearDraftsForTesting();
      if (chats) c.setChat(m, 'p1', false);
      await t.pumpWidget(MaterialApp(home: TerminalScreen(client: c)));
      await settle(t);
      if (!chats) expect(find.byType(TextField), findsNothing);
      await t.tap(find.byTooltip('Changes').first);
      await settle(t);
      await t.tap(find.byIcon(Icons.add_comment_outlined).first);
      await settle(t);
      expect(t.widget<TextField>(find.byType(TextField)).controller!.text, '@lib/a.dart ');
    });
  }

  testWidgets("The phone's own tabs offer no move, and an app's dropped past them goes last of its own", (t) async {
    size(t, 400, 800);
    final c = await client()
      ..setSnapshotForTesting(SessionSnapshot(workspaces: [ws('w1', 'solo')], tabs: [
        for (final id in ['w1:a', 'w1:b', 'term:t1', 'term:t2']) tab(id, 'w1'),
      ], panes: [
        for (final id in ['w1:a', 'w1:b', 'term:t1', 'term:t2']) pane('p-$id', 'w1', id, 'n-$id'),
      ], agents: []))
      ..setConnectedForTesting(m, true)
      ..selectPane('p-w1:b');
    await t.pumpWidget(MaterialApp(home: TerminalScreen(client: c)));
    await settle(t);
    Future<void> menu(String name) async {
      await t.longPress(find.text(name));
      await settle(t);
      expect(find.text('Rename tab'), findsOneWidget);
    }

    Future<void> dismiss() async {
      await t.tapAt(const Offset(200, 790));
      await settle(t);
    }

    await menu('n-w1:b');
    expect(find.text('Move left'), findsOneWidget);
    expect(find.text('Move right'), findsNothing); // the phone's come after
    await dismiss();
    await menu('n-term:t1');
    expect(find.text('Move left'), findsNothing);
    expect(find.text('Move right'), findsNothing);
    expect(c.selectedPaneId, 'p-w1:b'); // held, not tapped
    await dismiss();
    c.moveTab('w1:a', 'term:t2').ignore();
    expect(c.snapshot!.tabs.map((x) => x.id), ['w1:b', 'w1:a', 'term:t1', 'term:t2']);
  });

  testWidgets('A helper in no tab keeps the name it is given', (t) async {
    final c = await client();
    Map<String, dynamic> term(String a, [String? parent]) => {
          'address': a, 'state': 'live', 'cwd': '/w/app', 'title': 'Title $a', 'labels': <String, dynamic>{},
          'status': {'app': 'claude-code', 'state': 'idle'}, if (parent != null) 'parent': parent, //
        };
    c.resetForTesting(m, [term('t1'), term('t2', 't1')], null);
    await c.renameAgent(m, 't2', 'Reviewer');
    expect(c.agentLabel(m, 't2'), 'Reviewer');
    await c.renameAgent(m, 't2', '');
    expect(c.agentLabel(m, 't2'), '');
    c.dispose();
  });

  testWidgets('Up moves the caret in a draft, and brings the last message from its first line', (t) async {
    size(t, 400, 800);
    final c = await client(prefs: {'message_history': ['old message']})
      ..setSnapshotForTesting(one(name: 'grok'))
      ..setConnectedForTesting(m, true)
      ..selectPane('p1');
    await t.pumpWidget(MaterialApp(home: TerminalScreen(client: c)));
    await settle(t);
    String text() => t.widget<TextField>(find.byType(TextField)).controller!.text;
    await t.enterText(find.byType(TextField), 'one\ntwo');
    await settle(t);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await settle(t);
    expect(text(), 'one\ntwo');
    await t.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await settle(t);
    expect(text(), 'old message');
    await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await settle(t);
    expect(text(), 'one\ntwo');
  });

  testWidgets('On the list Alt+W closes only what is selected, and Undo clears the button', (t) async {
    size(t, 400, 800);
    final c = await client()
      ..setSnapshotForTesting(SessionSnapshot(workspaces: [ws('w1', 'solo')], tabs: [tab('a', 'w1'), tab('b', 'w1')],
          panes: [pane('p1', 'w1', 'a', 'One'), pane('p2', 'w1', 'b', 'Two')], agents: [agent('p1'), agent('p2')]))
      ..setConnectedForTesting(m, true)
      ..selectPane('p2');
    await t.pumpWidget(MaterialApp(home: AgentsHomeScreen(client: c)));
    await settle(t);
    await chord(t, LogicalKeyboardKey.altLeft, LogicalKeyboardKey.keyW);
    expect(find.text('Two'), findsOneWidget);
    await chord(t, LogicalKeyboardKey.altLeft, LogicalKeyboardKey.arrowLeft);
    expect(c.selectedPaneId, 'p2');

    await t.longPress(find.text('One'));
    await settle(t);
    await chord(t, LogicalKeyboardKey.altLeft, LogicalKeyboardKey.keyW);
    expect(find.text('One'), findsNothing);
    final bar = find.ancestor(of: find.text('Agent closed'), matching: find.byType(Material)).first;
    expect(t.getRect(bar).overlaps(t.getRect(find.byType(FloatingActionButton))), isFalse);
    await t.tap(find.text('Undo'));
    await settle(t);
    expect(find.text('One'), findsOneWidget);
  });

  testWidgets('Why a machine is out of reach shows over what was last seen, with Retry', (t) async {
    size(t, 400, 800);
    final c = await client()
      ..setChatByDefault(false)
      ..setSnapshotForTesting(one());
    c
      ..fault = 'No answer from it'
      ..selectPane('p1');
    await t.pumpWidget(MaterialApp(home: TerminalScreen(client: c)));
    await settle(t);
    expect(find.textContaining('No answer from it'), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
    await t.pumpWidget(MaterialApp(home: AgentsHomeScreen(client: c)));
    await settle(t);
    expect(find.text('Connecting…'), findsNothing);
    await openTab(t, 'Machines');
    expect(find.descendant(of: find.byType(MachineList), matching: find.byIcon(Icons.warning_amber_rounded)), findsOneWidget);
  });

  testWidgets("A file's link in a chat opens the file, and Ctrl + and - size the chat", (t) async {
    size(t, 400, 800);
    final c = await client()
      ..setSnapshotForTesting(one())
      ..setConnectedForTesting(m, true)
      ..selectPane('p1');
    await t.pumpWidget(MaterialApp(home: TerminalScreen(client: c)));
    await settle(t);
    final chat = t.widget<ChatView>(find.byType(ChatView));
    final font = c.fontSize;
    await chord(t, LogicalKeyboardKey.controlLeft, LogicalKeyboardKey.equal);
    expect((c.chatOptions.textScale, c.fontSize), (1.125, font));
    await chord(t, LogicalKeyboardKey.controlLeft, LogicalKeyboardKey.digit0);
    expect(c.chatOptions.textScale, 1);

    chat.onOpenUrl('mailto:me@example.com');
    chat.onOpenUrl('lib/gone.txt#L3');
    await settle(t);
    expect(find.text("Can't open lib/gone.txt"), findsOneWidget);
    chat.onOpenUrl('file:///p/my%20lib/main.dart:42');
    await settle(t);
    expect(c.reads, ['lib/gone.txt', '/p/my lib/main.dart']);
    expect(find.text('void main() {}', findRichText: true), findsWidgets);
  });

  testWidgets('The terminal says a detached checkout in the language picked', (t) async {
    size(t, 400, 800);
    final c = await client()
      ..setSnapshotForTesting(plain([ws('w1', 'solo', git('/p/solo', '/p/solo', branch: null))]))
      ..setConnectedForTesting(m, true)
      ..selectPane('w1:p');
    await t.pumpWidget(MaterialApp(
        locale: const Locale('es'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: TerminalScreen(client: c)));
    await settle(t);
    expect(find.textContaining('(desvinculado)', findRichText: true), findsOneWidget);
  });

  test('The green of what is added reads on a light surface', () {
    final surface = ColorScheme.fromSeed(seedColor: const Color(0xFF38BDF8)).surface.computeLuminance();
    final green = AgentStatus.green(Brightness.light).computeLuminance();
    expect((surface + .05) / (green + .05), greaterThan(4.5));
  });

  // Anything that doesn't fit throws, and fails the test.
  var roboto = false;
  setUpAll(() async => roboto = await loadRoboto());
  for (final lang in ['en', 'es', 'de', 'ca']) {
    for (final (w, h, scale) in [(360.0, 740.0, 1.0), (360.0, 740.0, 1.3), (360.0, 740.0, 2.0), (740.0, 360.0, 1.0)]) {
      testWidgets('Everything fits in $lang at ${w.toInt()}x${h.toInt()}, text x$scale', (t) async {
        if (!roboto) return markTestSkipped('no Roboto in the SDK');
        size(t, w, h);
        final l = lookupAppLocalizations(Locale(lang));
        Widget app(Widget home) => MaterialApp(
            locale: Locale(lang),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)), child: child!),
            home: home);
        final none = await client()..removeMachine(m);
        await t.pumpWidget(app(AgentsHomeScreen(key: UniqueKey(), client: none)));
        await settle(t);

        final c = await client()
          ..setSnapshotForTesting(one(status: 'blocked'))
          ..setConnectedForTesting(m, true);
        await t.pumpWidget(app(AgentsHomeScreen(key: UniqueKey(), client: c)));
        await settle(t);
        for (final name in [l.homeSpaces, l.homeMachines]) {
          await openTab(t, name);
        }
        for (final which in [m, null]) {
          final home = t.element(find.byType(AgentsHomeScreen));
          showMachinePage(home, c, which);
          await settle(t);
          Navigator.pop(t.element(find.byType(AlertDialog)));
          await settle(t);
        }
        await t.pumpWidget(app(SettingsScreen(client: c)));
        await settle(t);
        for (final title in [l.settingsAppearanceTitle, l.settingsChatTitle, l.settingsTerminalTitle]) {
          await t.scrollUntilVisible(find.widgetWithText(ListTile, title), 60, scrollable: find.byType(Scrollable).first);
          await t.ensureVisible(find.widgetWithText(ListTile, title));
          await settle(t);
          await t.tap(find.widgetWithText(ListTile, title));
          await settle(t);
          await t.tap(find.byType(BackButton));
          await settle(t);
        }
        await t.pumpWidget(app(TerminalScreen(key: UniqueKey(), client: c..selectPane('p1'))));
        await settle(t);
      });
    }
  }
}
