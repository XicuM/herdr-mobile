import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_mobile/changelog.dart';
import 'package:herdr_mobile/services/hc.dart';
import 'package:herdr_mobile/services/herdr_client.dart';
import 'package:herdr_mobile/ui/screens/agents_home_screen.dart';
import 'package:herdr_mobile/ui/screens/terminal_screen.dart';
import 'package:herdr_mobile/ui/widgets/assistant_panel.dart';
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

const AssistantSetup setup = (space: chats, folder: '/home/me/Assistant', agent: 'claude');

/// A phone in assistant mode, connected to a computer with two chats, one of them with a helper, and an agent
/// in another space that needs the person.
Future<(HerdrClientService, List<(String, Map)>)> phone(
    {bool ready = true, bool assistant = true, List<Map>? agents}) async {
  TerminalScreen.clearDraftsForTesting();
  SharedPreferences.setMockInitialValues(
      {'last_seen_changelog': changelog.first.$1, 'background_alerts': true, 'chat_by_default': true});
  final calls = <(String, Map)>[];
  final client = HerdrClientService()
    ..load(await SharedPreferences.getInstance())
    ..setMachines([m, other], ['$m=My computer', '$other=Work'])
    ..configure(m, connect: false);
  await client.connectForTesting(m, FakeLink(calls, agents: agents));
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
  if (ready) client.setAssistantSetup(m, setup);
  if (assistant) client.setAssistant(true);
  calls.clear();
  return (client, calls);
}

void main() {
  Future<void> show(WidgetTester tester, HerdrClientService client) async {
    tester.view
      ..physicalSize = const Size(1080, 2340)
      ..devicePixelRatio = 2.625;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(TestApp(client: client));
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

  group('What it shows', () {
    test("only its space's chats, and their helpers only while one needs you", () async {
      final (client, _) = await phone();
      List<String> shown() => [for (final r in client.agentRows()) r.$3.paneId]..sort();
      expect(shown(), ['t1', 't2']);
      expect(client.waitingInCoder, 1);
      client.resetForTesting(m, terminals(helper: 'blocked'));
      expect(shown(), ['t1', 't2', 't4']);
      expect(client.waitingInCoder, 1, reason: "a chat's helper is in its chat");
      client.setAssistant(false);
      expect(shown(), ['t1', 't2', 't3', 't4']);
    });

    test('a chat is called as the person named it, else by its summary', () async {
      final (client, _) = await phone();
      expect(client.chatTitle(m, 't1'), 'Trip to Rome');
      expect(client.chatTitle(m, 't2'), 'Invoice');
      await client.renameChat(m, 't1', 'Holidays');
      expect(client.chatTitle(m, 't1'), 'Holidays');
      await client.renameChat(m, 't1', '');
      expect(client.chatTitle(m, 't1'), 'Trip to Rome');
    });

    test('agents outside its space raise no alert, until back in coder mode', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      final alerts = <String>[];
      const channel = MethodChannel('herdr/android');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (c) async {
        if (c.method == 'alert') alerts.add(c.arguments['pane'] as String);
        return null;
      });
      addTearDown(() => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null));
      final (client, _) = await phone();
      alerts.clear(); // those of connecting, before the mode was on
      client.resetForTesting(m, terminals(codeState: 'idle', turn: 1));
      expect(alerts, ['t1']);
      expect(client.isMuted('t3', m), isFalse, reason: "its own mute isn't touched");
      client.setAssistant(false);
      client.resetForTesting(m, terminals(codeState: 'idle', turn: 2));
      expect(alerts, ['t1', 't1', 't3']);
    });
  });

  group('New chat', () {
    test("runs the default agent in its space's folder", () async {
      final (client, calls) = await phone();
      expect(await client.newChat(), isTrue);
      final run = calls.singleWhere((c) => c.$1 == 'terminal.run').$2;
      expect(run['argv'], ['claude']);
      expect(run['cwd'], '/home/me/Assistant');
      expect(run['labels'], {HerdrClientService.spaceLabel: chats});
      expect(client.selectedPaneId, 't9');
      expect(client.isStarting(m, 't9'), isTrue);
      client.resetForTesting(m, [...terminals(), terminal('t9', chats, '/home/me/Assistant', '', 'idle')]);
      expect(client.isStarting(m, 't9'), isFalse);
      expect(client.inAssistant(m, 't9'), isTrue);
    });

    test('makes its space again when its last chat has gone', () async {
      final (client, calls) = await phone();
      client.resetForTesting(m, [terminals()[2]]);
      expect(client.agentRows(), isEmpty);
      expect(await client.newChat(), isTrue);
      expect(calls.singleWhere((c) => c.$1 == 'terminal.run').$2['cwd'], '/home/me/Assistant');
    });

    test("one of the app's that has gone gives way to one of the phone's", () async {
      final (client, calls) = await phone();
      client.setAssistantSetup(m, (space: 'gone', folder: '/home/me/x', agent: 'claude'));
      expect(await client.newChat(), isTrue);
      final space = client.assistantSetup(m)!.space;
      expect(HerdrClientService.isPhoneSpace(space), isTrue);
      final run = calls.singleWhere((c) => c.$1 == 'terminal.run').$2;
      expect((run['cwd'], (run['labels'] as Map)[HerdrClientService.spaceLabel]), ('/home/me/x', space));
    });

    test("doesn't start without a connection", () async {
      final (client, calls) = await phone();
      final errors = <String>[];
      client
        ..onError = errors.add
        ..setConnectedForTesting(m, false);
      expect(await client.newChat(), isFalse);
      expect(errors, ['My computer is not connected']);
      expect(calls.where((c) => c.$1 == 'terminal.run'), isEmpty);
    });
  });

  test('The mode and its setup are kept, and go with their computer', () async {
    final (client, _) = await phone();
    await Future<void>.delayed(Duration.zero);
    final again = HerdrClientService()..load(await SharedPreferences.getInstance());
    expect(again.assistant, isTrue);
    expect((again.assistantMachine, again.assistantSetup(m)), (m, setup));

    client.updateMachine(m, to: 'me@new', name: 'My computer');
    expect((client.assistantMachine, client.assistantSetup('me@new')), ('me@new', setup));
    client.removeMachine('me@new');
    await Future<void>.delayed(Duration.zero);
    expect(client.assistantSetup('me@new'), isNull);
    expect(client.assistantMachine, other);
    final saved = jsonDecode((await SharedPreferences.getInstance()).getString('assistant_setups')!) as Map;
    expect(saved, isEmpty);
  });

  test("Coder mode's settings are left as they were", () async {
    final (client, _) = await phone(assistant: false);
    client
      ..setChat(m, 't1', false)
      ..setHideMessageTerminal(true)
      ..setAssistant(true);
    expect(client.isChat(m, 't1'), isTrue);
    expect(client.hideMessageTerminal, isFalse);
    client
      ..setChat(m, 't1', true)
      ..setAssistant(false);
    expect(client.isChat(m, 't1'), isFalse);
    expect(client.hideMessageTerminal, isTrue);
  });

  testWidgets('The list has the chats, their computer and New chat, and nothing of the rest', (tester) async {
    final (client, _) = await phone();
    await show(tester, client);
    expect(find.text('Trip to Rome'), findsOneWidget);
    expect(find.text('Invoice'), findsOneWidget);
    expect(find.text('Claude needs you'), findsOneWidget);
    expect(find.text('Fix the parser'), findsNothing);
    expect(find.textContaining('My computer'), findsNothing);
    expect(find.byType(NavigationBar), findsNothing);
    expect(find.byTooltip('Workspaces'), findsNothing);
    expect(find.text('Search chats'), findsOneWidget);
    expect(find.text('New chat'), findsOneWidget);

    await tester.tap(find.byTooltip('Computer: Connected'));
    await settle(tester);
    expect(find.text('My computer'), findsOneWidget);
    expect(find.text('Assistant'), findsOneWidget); // its folder
    expect(find.text('Claude Code'), findsOneWidget);
    expect(find.text('Start'), findsNothing);
    await tester.tapAt(const Offset(200, 60));
    await settle(tester);

    await tester.tap(find.text('Open')); // the line of the one that needs you in coder mode
    await tester.pump();
    expect(client.assistant, isFalse);
    expect(find.textContaining('app · My computer'), findsOneWidget);
    expect(find.byType(NavigationBar), findsOneWidget);
    expect(find.text('Spaces'), findsOneWidget);
    await close(tester);
  });

  testWidgets('A chat has only its messages and terminal button; its terminal is also under ⋮, with a way back',
      (tester) async {
    final (client, _) = await phone();
    await show(tester, client);
    await tester.tap(find.text('Trip to Rome'));
    await settle(tester);
    expect(find.byType(ChatView), findsOneWidget);
    for (final gone in ['New tab', 'Changes', 'Control keys', 'Open workspaces']) {
      expect(find.byTooltip(gone), findsNothing, reason: gone);
    }
    expect(find.byTooltip('Show terminal'), findsOneWidget);
    await tester.tap(find.byTooltip('Show terminal'));
    await settle(tester);
    expect(find.byType(ChatView), findsNothing);
    await tester.tap(find.text('Back to chat'));
    await settle(tester);
    expect(find.byType(ChatView), findsOneWidget);
    await tester.tap(find.byTooltip('More'));
    await settle(tester);
    for (final item in ['Rename', 'Pin', 'Mute', 'Open terminal', 'Close chat']) {
      expect(find.text(item), findsOneWidget, reason: item);
    }
    await tester.tap(find.text('Open terminal'));
    await settle(tester);
    expect(find.byType(ChatView), findsNothing);
    await tester.tap(find.text('Back to chat'));
    await settle(tester);
    expect(find.byType(ChatView), findsOneWidget);
    await close(tester);
  });

  testWidgets('Closing a chat goes back to the list, and Undo brings it back', (tester) async {
    final (client, calls) = await phone();
    await show(tester, client);
    await tester.tap(find.text('Trip to Rome'));
    await settle(tester);
    await tester.tap(find.byTooltip('More'));
    await settle(tester);
    await tester.tap(find.text('Close chat'));
    await settle(tester);
    expect(find.byType(TerminalScreen), findsNothing);
    expect(find.text('Trip to Rome'), findsNothing);
    await tester.tap(find.text('Undo'));
    await settle(tester);
    expect(find.text('Trip to Rome'), findsOneWidget);
    expect(calls.where((c) => c.$1 == 'terminal.kill'), isEmpty);
    await close(tester);
  });

  testWidgets('A new chat waits for its agent, and nothing can be typed at it meanwhile', (tester) async {
    final (client, _) = await phone();
    await show(tester, client);
    await tester.tap(find.text('New chat'));
    await settle(tester);
    final starting = {...terminal('t9', chats, '/home/me/Assistant', '', 'idle')}..remove('status');
    client.resetForTesting(m, [...terminals(), starting]);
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

  testWidgets('Its computer is turned on in its panel alone', (tester) async {
    final (client, _) = await phone();
    await show(tester, client);
    client.disconnect(m);
    await settle(tester);
    expect(find.textContaining('is off'), findsOneWidget);
    expect(find.text('Turn on'), findsNothing);
    expect(find.byType(Switch), findsNothing);
    await tester.tap(find.byTooltip('Computer: Off'));
    await settle(tester);
    expect(find.descendant(of: find.byType(AssistantPanel), matching: find.byType(Switch)), findsOneWidget);
    await close(tester);
  });

  testWidgets('Until it is set up the list leads to its panel, already filled in', (tester) async {
    final (client, _) = await phone(ready: false);
    await show(tester, client);
    expect(find.byType(AssistantPanel), findsNothing);
    await tester.tap(find.text('Set up'));
    await settle(tester);
    expect(find.byType(AssistantPanel), findsOneWidget);
    expect(find.text('New chat'), findsNothing);
    expect(find.textContaining('in coder mode'), findsNothing);
    await tester.tap(find.text('Start'));
    await settle(tester);
    expect(client.assistantSetup(m), setup);
    expect(find.byType(AssistantPanel), findsNothing);
    expect(find.text('Trip to Rome'), findsOneWidget);
    await close(tester);
  });

  testWidgets('With no computer saved it asks for its address', (tester) async {
    SharedPreferences.setMockInitialValues({'last_seen_changelog': changelog.first.$1, 'assistant_mode': true});
    final client = HerdrClientService()..load(await SharedPreferences.getInstance());
    await show(tester, client);
    await tester.tap(find.text('Set up'));
    await settle(tester);
    expect(find.text('Copy login command'), findsOneWidget);
    await tester.enterText(find.widgetWithText(TextField, '1. Its address'), 'me@home');
    await tester.tap(find.text('Connect'));
    await tester.pump();
    expect(client.machines, ['me@home']);
    expect(client.assistantMachine, 'me@home');
    expect(find.text('Connecting…'), findsWidgets);
    await close(tester);
  });

  testWidgets('Top left switches modes and Settings leaves out what it has no use for', (tester) async {
    final (client, _) = await phone();
    await show(tester, client);
    await tester.tap(find.byTooltip('Settings'));
    await settle(tester);
    expect(find.text('Chat list'), findsOneWidget);
    expect(find.text('Font size, zoom and volume keys'), findsOneWidget);
    expect(find.text('Mode'), findsNothing);
    expect(find.text('Coder'), findsNothing);
    await tester.pageBack();
    await settle(tester);

    await tester.tap(find.byTooltip('Computer: Connected'));
    await settle(tester);
    await tester.tap(find.text('Coder mode'));
    await settle(tester);
    expect(client.assistant, isFalse);
    expect(find.byType(AssistantPanel), findsNothing);

    await tester.tap(find.byTooltip('Settings'));
    await settle(tester);
    expect(find.text('Agent list'), findsOneWidget);
    expect(find.text('Font size, zoom and volume keys'), findsOneWidget);
    expect(find.text('Mode'), findsNothing);
    await tester.pageBack();
    await settle(tester);

    await tester.tap(find.byTooltip('Assistant mode'));
    await settle(tester);
    expect(client.assistant, isTrue);
    await close(tester);
  });

  testWidgets('New chat shows a harness picker when more than one agent is installed', (tester) async {
    final (single, _) = await phone();
    await show(tester, single);
    expect(find.text('New chat'), findsOneWidget);
    expect(find.byTooltip('Choose agent'), findsNothing);
    await close(tester);

    final (multi, calls) = await phone(agents: const [
      {'key': 'claude', 'name': 'Claude Code', 'installed': true, 'run': ['claude']},
      {'key': 'opencode', 'name': 'OpenCode', 'installed': true, 'run': ['opencode']},
    ]);
    await show(tester, multi);
    expect(find.text('New chat'), findsOneWidget);
    expect(find.byTooltip('Choose agent'), findsOneWidget);
    await tester.tap(find.byTooltip('Choose agent'));
    await settle(tester);
    expect(find.text('New chat with'), findsOneWidget);
    expect(find.text('Claude Code'), findsOneWidget);
    expect(find.text('Default'), findsOneWidget);
    expect(find.text('OpenCode'), findsOneWidget);
    await tester.tap(find.text('OpenCode'));
    await settle(tester);
    final run = calls.singleWhere((c) => c.$1 == 'terminal.run').$2;
    expect(run['argv'], ['opencode']);
    await close(tester);
  });
}

/// The app around the home screen, as `main.dart`'s, without its themes.
class TestApp extends StatelessWidget {
  const TestApp({super.key, required this.client});
  final HerdrClientService client;

  @override
  Widget build(BuildContext context) => MaterialApp(home: AgentsHomeScreen(client: client));
}
