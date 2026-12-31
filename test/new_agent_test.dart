import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_mobile/changelog.dart';
import 'package:herdr_mobile/services/hc.dart';
import 'package:herdr_mobile/services/herdr_client.dart';
import 'package:herdr_mobile/ui/screens/agents_home_screen.dart';
import 'package:herdr_mobile/ui/screens/terminal_screen.dart';
import 'package:herdr_mobile/ui/widgets/chat_view.dart';
import 'package:shared_preferences/shared_preferences.dart';

const m = 'me@home', other = 'me@work';
const chats = 'space:chats', code = 'space:code';

class FakeLink extends HcLink {
  FakeLink(this.calls, {this.agents}) : super(const Stream.empty(), (_) {}, () {});
  final List<(String, Map)> calls;
  final List<Map>? agents;

  @override
  Future<dynamic> call(String method, [Map<String, dynamic> params = const {}]) async {
    calls.add((method, params));
    return switch (method) {
      'events.subscribe' => {'channel': 1, 'terminals': const []},
      'machine.list' => {'machines': const []},
      'file.read' when agents != null => {'text': jsonEncode({'new-menu.agents': {'': agents}})},
      'terminal.run' => {'address': 't9'},
      _ => {},
    };
  }
}

Map<String, dynamic> terminal(String id, String space, String folder, String title, String state,
        {int turn = 0, String? parent, String? name}) =>
    {
      'address': id,
      'state': 'live',
      'cwd': folder,
      'title': title,
      'turn': turn,
      'status_ms': 1000,
      'parent': parent,
      'labels': {
        if (parent == null) HerdrClientService.spaceLabel: space,
        if (name != null) HerdrClientService.tabNameLabel: name,
      },
      'status': {'app': 'claude-code', 'state': state},
      'foreground': {'pid': 7, 'name': 'claude', 'cwd': folder},
    };

List<Map<String, dynamic>> terminals({String codeState = 'blocked', String helper = 'working', int turn = 0}) => [
      terminal('t1', chats, '/home/me/Assistant', 'Trip to Rome', 'idle', turn: turn),
      terminal('t2', chats, '/home/me/Assistant', '', 'blocked', name: 'Invoice'),
      terminal('t3', code, '/home/me/app', 'Fix the parser', codeState, turn: turn),
      terminal('t4', '', '/home/me/Assistant', 'Reading files', helper, parent: 't1'),
    ];

final log = [
  jsonEncode({'type': 'user', 'uuid': 'u1', 'message': {'content': 'Plan three days in Rome in May'}}),
  jsonEncode({
    'type': 'assistant', 'uuid': 'a1', 'message': {
      'id': 'a1', 'model': 'claude-opus-5-6',
      'content': [{'type': 'text', 'text': 'Here is a plan:\n\n- **Day 1**: the Forum\n- **Day 2**: the Vatican\n- **Day 3**: Trastevere'}]
    }
  }),
];

const installed = [
  {'key': 'claude', 'name': 'Claude Code', 'installed': true, 'run': ['claude']},
  {'key': 'opencode', 'name': 'OpenCode', 'installed': true, 'run': ['opencode']},
];

/// A phone connected to a computer with two spaces, one with two agents, one of them with a helper.
Future<(HerdrClientService, List<(String, Map)>)> phone({bool chatByDefault = true}) async {
  TerminalScreen.clearDraftsForTesting();
  SharedPreferences.setMockInitialValues(
      {'last_seen_changelog': changelog.first.$1, 'chat_by_default': chatByDefault});
  final calls = <(String, Map)>[];
  final client = HerdrClientService()
    ..load(await SharedPreferences.getInstance())
    ..setMachines([m, other], ['$m=My computer', '$other=Work'])
    ..configure(m, connect: false);
  await client.connectForTesting(m, FakeLink(calls, agents: installed));
  client
    ..resetForTesting(m, terminals())
    ..chatExec = (argv) async {
      final have = argv[5] == 's1' ? int.parse(argv[6]) : 0;
      return (
        code: 0,
        out: 'chat s1 ${have + 1} ${log.length} x ${have > 0 ? 'more' : 'reset'}\n${log.skip(have).map((l) => '$l\n').join()}',
        err: '',
        truncated: false,
      );
    };
  calls.clear();
  return (client, calls);
}

void main() {
  Future<void> show(WidgetTester tester, HerdrClientService client) async {
    tester.view
      ..physicalSize = const Size(1080, 2340)
      ..devicePixelRatio = 2.625;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(home: AgentsHomeScreen(client: client)));
    await tester.pump();
    await tester.pump();
  }

  /// Ends the timers of what's on screen.
  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 6));
  }

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  /// t9 as [New] leaves it, before its agent has said it's there.
  Map<String, dynamic> booting() => {...terminal('t9', chats, '/home/me/Assistant', '', 'idle')}..remove('status');

  test('An agent is called as the person named it, else nothing', () async {
    final (client, _) = await phone();
    expect(client.agentLabel(m, 't1'), '');
    expect(client.agentLabel(m, 't2'), 'Invoice');
    await client.renameAgent(m, 't1', 'Holidays');
    expect(client.agentLabel(m, 't1'), 'Holidays');
    await client.renameAgent(m, 't1', '');
    expect(client.agentLabel(m, 't1'), '');
  });

  test('Only an agent known to report itself is waited for', () async {
    final (client, _) = await phone();
    await client.createTab(chats, installed.first);
    expect(client.isStarting(m, 't9'), isTrue);
    client.resetForTesting(m, [...terminals(), terminal('t9', chats, '/home/me/Assistant', '', 'idle')]);
    expect(client.isStarting(m, 't9'), isFalse);

    final (again, _) = await phone();
    await again.createTab(chats, {'key': 'other', 'name': 'Other', 'run': ['other']});
    expect(again.isStarting(m, 't9'), isFalse);
    await again.createTab(chats);
    expect(again.isStarting(m, 't9'), isFalse);
  });

  testWidgets('New starts an agent where it was last used, and offers the last one first', (tester) async {
    final (client, calls) = await phone();
    client.setLastNew(m, code, installed.last);
    await show(tester, client);
    await tester.tap(find.byTooltip('New Agent'));
    await settle(tester);
    final sheet = find.byType(BottomSheet);
    expect(find.descendant(of: sheet, matching: find.text('app')), findsOneWidget); // the last space
    expect(find.text('Last used'), findsOneWidget);
    expect(tester.getTopLeft(find.text('OpenCode')).dy, lessThan(tester.getTopLeft(find.text('Terminal')).dy));

    await tester.tap(find.descendant(of: sheet, matching: find.text('app')));
    await settle(tester);
    await tester.tap(find.descendant(of: sheet, matching: find.text('Assistant')));
    await settle(tester);
    await tester.tap(find.text('Claude Code'));
    await settle(tester);
    final run = calls.singleWhere((c) => c.$1 == 'terminal.run').$2;
    expect(run['argv'], ['claude']);
    expect(run['cwd'], '/home/me/Assistant');
    expect(client.lastNew, (machine: m, space: chats, agent: 'claude'));
    expect(find.byType(TerminalScreen), findsOneWidget);
    await close(tester);

    final again = HerdrClientService()..load(await SharedPreferences.getInstance());
    expect(again.lastNew, (machine: m, space: chats, agent: 'claude'));
  });

  testWidgets('An agent starting is waited for, and nothing can be typed at it meanwhile', (tester) async {
    final (client, _) = await phone();
    await show(tester, client);
    await tester.tap(find.byTooltip('New Agent'));
    await settle(tester);
    await tester.tap(find.text('Claude Code'));
    await settle(tester);
    client.resetForTesting(m, [...terminals(), booting()]);
    await settle(tester);
    expect(find.text('Starting…'), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
    client.resetForTesting(m, [...terminals(), terminal('t9', chats, '/home/me/Assistant', '', 'idle')]);
    await settle(tester);
    expect(find.text('Starting…'), findsNothing);
    expect(find.byType(ChatView), findsOneWidget);
    expect(find.byType(TextField), findsOneWidget);
    await close(tester);
  });

  testWidgets('Its terminal can be opened while it starts; with the terminal as default it just shows',
      (tester) async {
    for (final chat in [true, false]) {
      final (client, _) = await phone(chatByDefault: chat);
      await client.createTab(chats, installed.first);
      client.resetForTesting(m, [...terminals(), booting()]);
      await tester.pumpWidget(MaterialApp(home: TerminalScreen(client: client)));
      await settle(tester);
      expect(find.text('Starting…'), chat ? findsOneWidget : findsNothing);
      if (chat) {
        await tester.tap(find.text('Open terminal'));
        await settle(tester);
        expect(find.text('Starting…'), findsNothing);
      }
      await close(tester);
    }
  });

  testWidgets("The top bar's ⋮ shows terminal/chat toggle, read aloud and close space, back to the list with Undo", (tester) async {
    final (client, calls) = await phone();
    await show(tester, client);
    await tester.tap(find.text('Trip to Rome'));
    await settle(tester);
    expect(find.byType(ChatView), findsOneWidget);
    await tester.tap(find.byTooltip('More'));
    await settle(tester);
    for (final item in ['Show terminal', 'Close space']) {
      expect(find.text(item), findsOneWidget, reason: item);
    }
    for (final removed in ['Rename', 'Pin', 'Mute', 'Close agent']) {
      expect(find.text(removed), findsNothing, reason: removed);
    }
    await tester.tap(find.text('Close space'));
    await settle(tester);
    expect(find.byType(TerminalScreen), findsNothing);
    expect(find.text('Trip to Rome'), findsNothing);
    await tester.tap(find.text('Undo'));
    await settle(tester);
    expect(find.text('Trip to Rome'), findsOneWidget);
    expect(calls.where((c) => c.$1 == 'terminal.kill'), isEmpty);
    await close(tester);
  });

  test('Every agent shows, whatever was set up for the old Assistant mode', () async {
    final (client, _) = await phone();
    SharedPreferences.setMockInitialValues({'last_seen_changelog': changelog.first.$1, 'assistant_mode': true});
    client.load(await SharedPreferences.getInstance());
    client.setMachines([m, other], []);
    expect([for (final r in client.agentRows()) r.$3.paneId]..sort(), ['t1', 't2', 't3', 't4']);
  });
}
