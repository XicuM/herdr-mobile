import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_mobile/models/session.dart';
import 'package:herdr_mobile/services/chat_feed.dart';
import 'package:herdr_mobile/services/harness_models.dart';
import 'package:herdr_mobile/services/herdr_client.dart';
import 'package:herdr_mobile/ui/screens/terminal_screen.dart';
import 'package:herdr_mobile/ui/widgets/chat_view.dart';
import 'package:shared_preferences/shared_preferences.dart';

SessionSnapshot _snapshot(String status, {int completionSeq = 0}) => SessionSnapshot(
      workspaces: [WorkspaceModel(id: 'w1', number: 1, label: 'app', agentStatus: status, folder: '/home/u/app')],
      tabs: [TabModel(id: 't1', workspaceId: 'w1', number: 1, label: 'claude', agentStatus: status)],
      panes: [
        PaneModel(
          id: 'p1',
          workspaceId: 'w1',
          tabId: 't1',
          focused: true,
          terminalTitle: 'Working on task',
          agentStatus: status,
        ),
      ],
      agents: [
        AgentModel(
          name: 'claude',
          paneId: 'p1',
          status: status,
          completionSeq: completionSeq,
        ),
      ],
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({'chat_by_default': true});
  });

  group('HarnessModelConfig.stopKeys', () {
    test('defaults to esc for agent harnesses', () {
      for (final h in ['claude', 'antigravity', 'codex', 'opencode', 'hermes', 'copilot', 'unknown']) {
        expect(HarnessModels.configFor(h).stopKeys, ['esc'], reason: h);
      }
    });
  });

  group('HerdrClientService.stopAgent', () {
    test('sends stop keys, sets isStopping, and clears on grace timer if still working', () async {
      final pressed = <List<String>>[];
      final client = HerdrClientService()
        ..setMachines(['m1'], ['m1=box'])
        ..switchMachine('m1')
        ..setConnectedForTesting('m1', true)
        ..setSnapshotForTesting(_snapshot('working'))
        ..pressKeys = (keys) async => pressed.add(keys);

      addTearDown(client.dispose);

      expect(client.isStopping('m1', 'p1'), isFalse);
      final future = client.stopAgent('m1', 'p1');
      expect(client.isStopping('m1', 'p1'), isTrue);
      await future;
      expect(pressed, [
        ['esc']
      ]);
      // Still working, so isStopping remains true until status leaves working or grace elapses.
      expect(client.isStopping('m1', 'p1'), isTrue);

      // Re-tapping while stopping is ignored.
      await client.stopAgent('m1', 'p1');
      expect(pressed.length, 1);

      // Leaving working clears isStopping immediately.
      client.setSnapshotForTesting(_snapshot('idle'));
      expect(client.isStopping('m1', 'p1'), isFalse);
    });

    test('clears isStopping after grace period when agent stays working', () async {
      final client = HerdrClientService()
        ..setMachines(['m1'], ['m1=box'])
        ..switchMachine('m1')
        ..setConnectedForTesting('m1', true)
        ..setSnapshotForTesting(_snapshot('working'))
        ..pressKeys = (_) async {};

      addTearDown(client.dispose);

      await client.stopAgent('m1', 'p1');
      expect(client.isStopping('m1', 'p1'), isTrue);

      // Wait just past the 5s grace period.
      await Future.delayed(const Duration(milliseconds: 5100));
      expect(client.isStopping('m1', 'p1'), isFalse);
    });

    test('holds queued messages when stopped instead of auto-draining', () async {
      final client = HerdrClientService()
        ..setMachines(['m1'], ['m1=box'])
        ..switchMachine('m1')
        ..setConnectedForTesting('m1', true)
        ..setSnapshotForTesting(_snapshot('working'))
        ..pressKeys = (_) async {};

      addTearDown(client.dispose);

      final feed = client.chatFeed('m1', 'p1');
      addTearDown(feed.dispose);

      final queued = feed.queue('follow up message');
      expect(queued.queued, isTrue);

      await client.stopAgent('m1', 'p1');
      expect(client.isStopping('m1', 'p1'), isTrue);

      // Agent leaves working; queued message should stay queued (held).
      client.setSnapshotForTesting(_snapshot('idle', completionSeq: 1));
      await Future<void>.delayed(Duration.zero);
      expect(queued.queued, isTrue);
      expect(queued.sent, isFalse);
    });
  });

  group('ChatView Stop button', () {
    Future<ChatFeed> readyFeed() async {
      final feed = ChatFeed(
        pid: () => 123,
        exec: (_) async => (
          code: 0,
          out: 'chat s1 1 1 sum reset\n'
              '{"type":"user","uuid":"u1","message":{"content":"hi"}}\n',
          err: '',
          truncated: false,
        ),
      );
      await feed.poll();
      return feed;
    }

    testWidgets('shows Stop on Working row when onStop is provided and fires callback', (tester) async {
      var stopped = 0;
      final feed = await readyFeed();
      addTearDown(feed.dispose);

      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: ChatView(
            feed: feed,
            status: 'working',
            background: const Color(0xFF1E1E2E),
            onOpenUrl: (_) {},
            onTerminal: () {},
            onRetry: (_) {},
            onSendNow: (_) {},
            onStop: () => stopped++,
          ),
        ),
      ));
      await tester.pump();

      expect(find.text('Working…'), findsOneWidget);
      expect(find.text('Stop'), findsOneWidget);

      await tester.tap(find.text('Stop'));
      expect(stopped, 1);
    });

    testWidgets('shows Stopping… and disables Stop button when stopping is true', (tester) async {
      var stopped = 0;
      final feed = await readyFeed();
      addTearDown(feed.dispose);

      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: ChatView(
            feed: feed,
            status: 'working',
            stopping: true,
            background: const Color(0xFF1E1E2E),
            onOpenUrl: (_) {},
            onTerminal: () {},
            onRetry: (_) {},
            onSendNow: (_) {},
            onStop: () => stopped++,
          ),
        ),
      ));
      await tester.pump();

      expect(find.text('Stopping…'), findsOneWidget);
      final btn = tester.widget<TextButton>(find.widgetWithText(TextButton, 'Stop'));
      expect(btn.onPressed, isNull);
      await tester.tap(find.text('Stop'));
      expect(stopped, 0);
    });

    testWidgets('hides Stop button when status is monitoring or idle', (tester) async {
      final feed = await readyFeed();
      addTearDown(feed.dispose);

      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: ChatView(
            feed: feed,
            status: 'monitoring',
            background: const Color(0xFF1E1E2E),
            onOpenUrl: (_) {},
            onTerminal: () {},
            onRetry: (_) {},
            onSendNow: (_) {},
            onStop: () {},
          ),
        ),
      ));
      await tester.pump();
      expect(find.text('Stop'), findsNothing);

      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: ChatView(
            feed: feed,
            status: 'idle',
            background: const Color(0xFF1E1E2E),
            onOpenUrl: (_) {},
            onTerminal: () {},
            onRetry: (_) {},
            onSendNow: (_) {},
            onStop: () {},
          ),
        ),
      ));
      await tester.pump();
      expect(find.text('Stop'), findsNothing);
    });
  });

  group('TerminalScreen composer Stop button', () {
    testWidgets('shows Stop in Send slot when working + connected + empty, switches to Send on input', (tester) async {
      final pressed = <List<String>>[];
      final client = HerdrClientService()
        ..setMachines(['m1'], ['m1=box'])
        ..switchMachine('m1')
        ..setConnectedForTesting('m1', true)
        ..setSnapshotForTesting(_snapshot('working'))
        ..selectPane('p1');
      client.pressKeys = (keys) async => pressed.add(keys);
      client.chatExec = (_) async => (code: 0, out: '', err: '', truncated: false);

      addTearDown(client.dispose);

      await tester.pumpWidget(MaterialApp(home: TerminalScreen(client: client)));
      await tester.pump();

      // Empty composer + working + connected -> Stop button in Send slot.
      expect(find.byTooltip('Stop'), findsOneWidget);
      expect(find.byTooltip('Send'), findsNothing);

      // Typing text switches back to Send so user can queue follow-up messages.
      await tester.enterText(find.byType(TextField), 'next question');
      await tester.pump();
      expect(find.byTooltip('Send'), findsOneWidget);
      expect(find.byTooltip('Stop'), findsNothing);

      // Clearing text returns to Stop.
      await tester.enterText(find.byType(TextField), '');
      await tester.pump();
      expect(find.byTooltip('Stop'), findsOneWidget);

      // Tapping Stop sends esc and switches to Stopping….
      await tester.tap(find.byTooltip('Stop'));
      await tester.pump();
      expect(pressed, [
        ['esc']
      ]);
      expect(find.byTooltip('Stopping…'), findsOneWidget);

      // Status leaving working restores Send slot.
      client.setSnapshotForTesting(_snapshot('idle'));
      await tester.pump();
      expect(find.byTooltip('Stop'), findsNothing);
      expect(find.byTooltip('Stopping…'), findsNothing);
      expect(find.byTooltip('Send'), findsOneWidget);
    });

    testWidgets('does not show Stop when blocked, monitoring, or disconnected', (tester) async {
      for (final (status, connected) in [('blocked', true), ('monitoring', true), ('working', false)]) {
        final client = HerdrClientService()
          ..setMachines(['m1'], ['m1=box'])
          ..switchMachine('m1')
          ..setConnectedForTesting('m1', connected)
          ..setSnapshotForTesting(_snapshot(status))
          ..selectPane('p1')
          ..chatExec = (_) async => (code: 0, out: '', err: '', truncated: false);

        await tester.pumpWidget(MaterialApp(home: TerminalScreen(client: client)));
        await tester.pump();

        expect(find.byTooltip('Stop'), findsNothing, reason: 'status=$status connected=$connected');
        expect(find.byTooltip('Send'), findsOneWidget, reason: 'status=$status connected=$connected');
        client.dispose();
      }
    });
  });
}
