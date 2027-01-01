import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_mobile/changelog.dart';
import 'package:herdr_mobile/l10n/generated/app_localizations_en.dart';
import 'package:herdr_mobile/models/session.dart';
import 'package:herdr_mobile/services/hc.dart';
import 'package:herdr_mobile/services/herdr_client.dart';
import 'package:herdr_mobile/ui/screens/agents_home_screen.dart';
import 'package:herdr_mobile/ui/screens/terminal_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

const m = 'me@home', vps = '$m/m/vps';

/// A core with one idle Claude Code whose prompt line shows some text, a draft or Claude's own suggestion:
/// [paint] is what observing the terminal gives.
class IdleClaude extends HcLink {
  IdleClaude({this.paint = '', this.onCall}) : super(const Stream.empty(), (_) {}, () {});
  final String paint;
  final Future<dynamic> Function(String method, Map<String, dynamic> params)? onCall;
  final calls = <(String, Map)>[];

  @override
  final Future<String?> done = Completer<String?>().future;

  List<List> get execs => [for (final (method, p) in calls) if (method == 'machine.exec') p['argv'] as List];
  bool get killed => execs.any((a) => a.first == 'kill');

  @override
  Future<dynamic> call(String method, [Map<String, dynamic> params = const {}]) async {
    calls.add((method, params));
    if (onCall != null) {
      final res = await onCall!(method, params);
      if (res != _fallthrough) return res;
    }
    Map out(String s, [int code = 0]) => {'code': code, 'stdout': base64.encode(utf8.encode(s)), 'stderr': ''};
    switch (method) {
      case 'events.subscribe':
        return {'channel': 1, 'terminals': const []};
      case 'machine.list':
        return {'machines': [{'name': 'vps', 'target': 'vps', 'state': 'connected'}]};
      case 'terminal.get':
        return {'pid': 1, 'foreground': {'name': 'claude', 'pid': 7}};
      case 'terminal.read':
        return {'text': 'hello\n❯ fix the tests\n'};
      case 'machine.exec':
        final argv = params['argv'] as List;
        if (argv.first == 'test' || (argv.length > 2 && '${argv[2]}'.contains('kill -0'))) {
          return out('', 1); // gone
        }
        final script = argv.length > 2 ? '${argv[2]}' : '';
        if (script.contains('/sessions/')) return out('{"sessionId":"s1","status":"idle","statusUpdatedAt":1}');
        if (script.contains('child')) return out('saved\n');
        if (script.contains('--observe')) return out(paint);
        return out('');
      default:
        return {};
    }
  }

  @override
  void listen(int channel, void Function(int kind, Uint8List payload) onFrame) {}
  @override
  void send(int channel, int kind, List<int> payload) {}
}

const _fallthrough = Object();

Map claude({int since = 1000, String address = 't1'}) => {
      'address': address, 'state': 'live', 'cwd': '/x', 'title': 'Fix login', 'turn': 1, 'status_ms': since,
      'labels': const <String, String>{}, 'status': {'app': 'claude-code', 'state': 'idle'},
      'foreground': {'pid': 7, 'name': 'claude'},
    };

Future<HerdrClientService> connected(IdleClaude core, List<Map> terminals) async {
  SharedPreferences.setMockInitialValues({'last_seen_changelog': changelog.first.$1});
  final client = HerdrClientService()..setMachines([m], []);
  await client.connectForTesting(m, core);
  client.resetForTesting(m, terminals);
  core.calls.clear();
  return client;
}

void main() {
  group('hibernateAgent', () {
    setUp(TestWidgetsFlutterBinding.ensureInitialized);

    test('leaves an agent running when its prompt has a draft, or cannot be read', () async {
      for (final (paint, why) in [
        ('❯ fix the tests\r\n', 'its prompt has unsent text'),
        ('', 'its prompt could not be read'),
      ]) {
        final core = IdleClaude(paint: paint);
        final client = await connected(core, [claude()]);
        expect(await client.hibernateAgent('t1', machine: m), why);
        expect(core.killed, isFalse);
      }
    });

    test('takes a dim suggestion for no draft', () async {
      final core = IdleClaude(paint: '❯ \x1b[2mfix the tests\x1b[0m\r\n');
      final client = await connected(core, [claude()]);
      expect(await client.hibernateAgent('t1', machine: m), isNull);
      expect(core.killed, isTrue);
    });

    test("observes a reached machine's terminal by its address there", () async {
      final core = IdleClaude(paint: '❯ draft\r\n');
      final client = await connected(core, [claude(address: 'vps/t1')]);
      expect(await client.hibernateAgent('t1', machine: vps), 'its prompt has unsent text');
      expect(core.execs.singleWhere((a) => '${a[2]}'.contains('--observe')).last, 't1');
      expect(core.calls.where((c) => c.$1 == 'terminal.get').single.$2['terminal'], 'vps/t1');
    });

    test('concurrent hibernateAgent calls for the same pane are locked', () async {
      final gate = Completer<void>();
      final core = IdleClaude(
        paint: '❯ \x1b[2mfix the tests\x1b[0m\r\n',
        onCall: (method, _) async {
          if (method == 'terminal.get') await gate.future;
          return _fallthrough;
        },
      );
      final client = await connected(core, [claude()]);
      final first = client.hibernateAgent('t1', machine: m);
      final second = await client.hibernateAgent('t1', machine: m);
      expect(second, isNull);
      expect(core.calls.where((c) => c.$1 == 'terminal.get'), hasLength(1));
      gate.complete();
      expect(await first, isNull);
      expect(core.killed, isTrue);

      // Once finished, the lock is released and another call can run.
      core.calls.clear();
      await client.hibernateAgent('t1', machine: m);
      expect(core.calls.where((c) => c.$1 == 'terminal.get'), hasLength(1));
    });

    test('auto: true terminal.label failure suppresses onError and returns error', () async {
      final errors = <String>[];
      final core = IdleClaude(
        paint: '❯ \x1b[2mfix the tests\x1b[0m\r\n',
        onCall: (method, _) async {
          if (method == 'terminal.label') throw HcError('failed', 'label refused');
          return _fallthrough;
        },
      );
      final client = await connected(core, [claude()]);
      client.onError = errors.add;
      final why = await client.hibernateAgent('t1', machine: m, auto: true);
      expect(why, isNotNull);
      expect(why, contains('label refused'));
      expect(errors, isEmpty);
      expect(client.hibernatedOf('t1', m), isNull);
    });
  });

  test('clearingHibernate does not mutate labels or leak when disconnected', () async {
    SharedPreferences.setMockInitialValues({'last_seen_changelog': changelog.first.$1});
    final client = HerdrClientService()..setMachines([m], []);
    final staleHibernated = {
      ...claude(),
      'labels': {
        'hibernate.cmd': 'claude --resume abc',
        'hibernate.title': 'Fix login',
        'hibernate.at': '1000',
      },
    };
    // No link connected for m yet.
    client.resetForTesting(m, [staleHibernated]);
    final core = IdleClaude();
    await client.connectForTesting(m, core);
    // Now connected: triggering rebuild clears labels via terminal.label.
    client.resetForTesting(m, [staleHibernated]);
    await pumpEventQueue();
    expect(core.calls.where((c) => c.$1 == 'terminal.label'), hasLength(1));
  });

  testWidgets('wakeAgent 15s timer does not clear a newer wake', (tester) async {
    final hibernated = {
      ...claude(),
      'status': null,
      'foreground': {'pid': 1, 'name': 'bash'},
      'labels': {
        'hibernate.cmd': 'claude --resume abc',
        'hibernate.title': 'Fix login',
        'hibernate.at': '1000',
      },
    };
    final core = IdleClaude(
      onCall: (method, _) async {
        if (method == 'terminal.get') {
          return {'pid': 1, 'foreground': {'pid': 1, 'name': 'bash'}, 'labels': hibernated['labels']};
        }
        return _fallthrough;
      },
    );
    final client = await connected(core, [hibernated]);
    expect(await client.wakeAgent('t1', m), isNull);
    expect(client.isWaking('t1', m), isTrue);

    // After 10s, the agent briefly reports status (clearing wake #1 in _waking),
    // then goes back to hibernated and wake #2 starts with a newer timestamp.
    await tester.pump(const Duration(seconds: 10));
    client.resetForTesting(m, [claude()]);
    expect(client.isWaking('t1', m), isFalse);
    await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 5)));
    client.resetForTesting(m, [hibernated]);
    expect(await client.wakeAgent('t1', m), isNull);
    expect(client.isWaking('t1', m), isTrue);

    // At 15s from wake #1, wake #1's timer fires and must NOT clear wake #2.
    await tester.pump(const Duration(seconds: 5));
    expect(client.isWaking('t1', m), isTrue);

    // At 15s from wake #2, wake #2's timer fires and clears it.
    await tester.pump(const Duration(seconds: 10));
    expect(client.isWaking('t1', m), isFalse);
    client.dispose();
  });

  test('Hibernating by itself asks only about agents idle long enough, and not again at once', () async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final core = IdleClaude();
    final client = await connected(core, [claude(since: now - 60000)]);
    client.setHibernateHours(1);
    client.autoHibernateForTesting();
    await pumpEventQueue();
    expect(core.calls.where((c) => c.$1 == 'terminal.get'), isEmpty);

    client.resetForTesting(m, [claude(since: now - 2 * 3600000)]);
    core.calls.clear();
    client.autoHibernateForTesting();
    await pumpEventQueue();
    expect(core.calls.where((c) => c.$1 == 'terminal.get'), hasLength(1));
    expect(core.killed, isFalse); // its prompt couldn't be read
    client.autoHibernateForTesting();
    await pumpEventQueue();
    expect(core.calls.where((c) => c.$1 == 'terminal.get'), hasLength(1));
  });

  testWidgets('A hibernated agent is found by searching, and a tap opens it as it wakes', (tester) async {
    final core = IdleClaude();
    final client = await connected(core, [
      {...claude(), 'status': null, 'foreground': {'pid': 1, 'name': 'bash'}, 'labels': {
        'hibernate.cmd': 'claude --resume abc', 'hibernate.title': 'Fix login', 'hibernate.at': '1000',
      }},
    ]);
    client.switchMachine(m);
    await tester.pumpWidget(MaterialApp(home: AgentsHomeScreen(client: client)));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.byTooltip('Search').first);
    await tester.pump();
    await tester.enterText(find.byType(TextField), 'nothing like it');
    await tester.pump();
    expect(find.text('No results'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'login hibernated');
    await tester.pump();
    await tester.tap(find.text('Fix login').last);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(TerminalScreen), findsOneWidget);
    expect(client.selectedPaneId, 't1');
    expect(core.calls.where((c) => c.$1 == 'terminal.get'), isNotEmpty);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 20));
    client.dispose();
  });

  group('hibernatedCommand', () {
    test('uses explicit hibernate.cmd when present', () {
      expect(
        HerdrClientService.hibernatedCommand({
          'hibernate.cmd': 'claude --model opus --resume abc-123',
          'resume.agent': 'codex',
          'resume.session': 'ignored',
        }),
        'claude --model opus --resume abc-123',
      );
    });

    test('reconstructs resume command for all supported agents', () {
      expect(
        HerdrClientService.hibernatedCommand({
          'resume.agent': 'claude',
          'resume.session': 'sess-1',
          'resume.args': '--dangerously-skip-permissions',
        }),
        'claude --dangerously-skip-permissions --resume sess-1',
      );
      expect(
        HerdrClientService.hibernatedCommand({
          'resume.agent': 'codex',
          'resume.session': 'codex_42',
          'resume.args': '',
        }),
        'codex resume codex_42',
      );
      expect(
        HerdrClientService.hibernatedCommand({
          'resume.agent': 'agy',
          'resume.session': 'conv-99',
        }),
        'agy --conversation conv-99',
      );
      expect(
        HerdrClientService.hibernatedCommand({
          'resume.agent': 'opencode',
          'resume.session': 'oc-7',
          'resume.args': '--model gpt-5',
        }),
        'opencode --model gpt-5 --session oc-7',
      );
    });

    test('rejects unknown agents and unsafe session ids or args', () {
      expect(HerdrClientService.hibernatedCommand(null), isNull);
      expect(HerdrClientService.hibernatedCommand({}), isNull);
      expect(
        HerdrClientService.hibernatedCommand({'resume.agent': 'unknown', 'resume.session': 'a'}),
        isNull,
      );
      expect(
        HerdrClientService.hibernatedCommand({'resume.agent': 'claude', 'resume.session': 'a; rm -rf /'}),
        isNull,
      );
      expect(
        HerdrClientService.hibernatedCommand({
          'resume.agent': 'claude',
          'resume.session': 'ok-1',
          'resume.args': '\$(whoami)',
        }),
        isNull,
      );
    });
  });

  group('SessionSnapshot.hibernatedOf', () {
    test('finds hibernated agent by paneId', () {
      const h = HibernatedAgent(
        paneId: 't7',
        agentKey: 'claude',
        agentName: 'Claude Code',
        command: 'claude --resume abc',
        title: 'Fix login',
        sleepAt: 1000,
      );
      final snap = SessionSnapshot(
        workspaces: const [],
        tabs: const [],
        panes: const [],
        agents: const [],
        hibernated: const [h],
      );
      expect(snap.hibernatedOf('t7')?.title, 'Fix login');
      expect(snap.hibernatedOf('t8'), isNull);
    });
  });

  group('hibernateAgoText', () {
    final l10n = AppLocalizationsEn();

    test('formats restart, just now, minutes, hours, and days', () {
      final now = DateTime.now().millisecondsSinceEpoch;
      expect(hibernateAgoText(l10n, 0), 'before restart');
      expect(hibernateAgoText(l10n, now - 10000), 'just now');
      expect(hibernateAgoText(l10n, now - 5 * 60000), '5m ago');
      expect(hibernateAgoText(l10n, now - 3 * 3600000), '3h ago');
      expect(hibernateAgoText(l10n, now - 2 * 86400000), '2d ago');
    });
  });

  group('wake alert suppression', () {
    const android = MethodChannel('herdr/android');
    late List<MethodCall> alerts;

    Map hibernatedTerminal({String address = 't1', int turn = 1}) => {
          ...claude(address: address),
          'turn': turn,
          'status': null,
          'foreground': {'pid': 1, 'name': 'bash'},
          'labels': {
            'hibernate.cmd': 'claude --resume abc',
            'hibernate.title': 'Fix login',
            'hibernate.at': '1000',
          },
        };

    Map statusEvent(String state, {String terminal = 't1'}) => {
          'method': 'event',
          'params': {
            'terminal': terminal,
            'type': 'status',
            'data': {
              'status': {'app': 'claude-code', 'state': state},
              'records': const {},
              'reported': true,
            },
          },
        };

    Map turnEvent(int turn, {String terminal = 't1'}) => {
          'method': 'event',
          'params': {
            'terminal': terminal,
            'type': 'turn',
            'data': {'turn': turn},
          },
        };

    Future<HerdrClientService> setup(WidgetTester tester, List<Map> terminals, {IdleClaude? core}) async {
      alerts = [];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(android, (call) async {
        if (call.method == 'alert' || call.method == 'sound') alerts.add(call);
        return null;
      });
      final link = core ??
          IdleClaude(
            onCall: (method, params) async {
              if (method == 'terminal.get') {
                final t = terminals.firstWhere((e) => e['address'] == params['terminal'], orElse: () => terminals.first);
                return {'pid': 1, 'foreground': {'pid': 1, 'name': 'bash'}, 'labels': t['labels']};
              }
              return _fallthrough;
            },
          );
      final client = await connected(link, terminals);
      client
        ..setAlerts(true)
        ..setAlertDesktop(false)
        ..setAlertSound(false);
      return client;
    }

    testWidgets('wakeAgent suppresses wake status/turn alerts and absorbs turn', (tester) async {
      var now = DateTime(2027, 1, 1, 12, 0, 0);
      final client = await setup(tester, [hibernatedTerminal(turn: 1)]);
      client.clock = () => now;

      expect(await client.wakeAgent('t1', m), isNull);
      client.handleNotificationForTesting(m, statusEvent('working'));
      client.handleNotificationForTesting(m, statusEvent('idle'));
      client.handleNotificationForTesting(m, turnEvent(2));
      expect(alerts, isEmpty);

      // After the 15s grace period, an unrelated event does NOT fire a delayed alert for turn 2.
      now = now.add(const Duration(seconds: 16));
      client.handleNotificationForTesting(m, statusEvent('working'));
      client.handleNotificationForTesting(m, statusEvent('idle'));
      expect(alerts, isEmpty);

      // Pump past wakeAgent's 15s spinner timer before disposing.
      await tester.pump(const Duration(seconds: 16));
      client.dispose();
    });

    testWidgets('external wake suppresses working->idle turn and blocked alerts', (tester) async {
      var now = DateTime(2027, 1, 1, 12, 0, 0);
      final client = await setup(tester, [hibernatedTerminal(turn: 1)]);
      client.clock = () => now;

      // Without calling wakeAgent, the agent transitions straight out of hibernation.
      client.handleNotificationForTesting(m, statusEvent('working'));
      client.handleNotificationForTesting(m, statusEvent('idle'));
      client.handleNotificationForTesting(m, turnEvent(2));
      expect(alerts, isEmpty);

      // A blocked state arriving during the wake grace window is also suppressed.
      client.handleNotificationForTesting(m, statusEvent('blocked'));
      expect(alerts, isEmpty);

      // After advancing past the 15s grace window, real alerts fire again.
      now = now.add(const Duration(seconds: 16));
      client.handleNotificationForTesting(m, statusEvent('working'));
      client.handleNotificationForTesting(m, statusEvent('idle'));
      client.handleNotificationForTesting(m, turnEvent(3));
      expect(alerts, hasLength(1));
      expect(alerts.single.arguments['title'], 'Claude finished');

      client.dispose();
    });

    testWidgets('sending a chat message clears the wake grace period', (tester) async {
      final now = DateTime(2027, 1, 1, 12, 0, 0);
      final client = await setup(tester, [hibernatedTerminal(turn: 1)]);
      client.clock = () => now;

      // Wake externally (starts the 15s grace window).
      client.handleNotificationForTesting(m, statusEvent('idle'));
      expect(alerts, isEmpty);

      // User immediately sends a real prompt within the 15s window.
      expect(await client.sendChat(m, 't1', 'hello'), isNull);

      client.handleNotificationForTesting(m, statusEvent('working'));
      client.handleNotificationForTesting(m, statusEvent('idle'));
      client.handleNotificationForTesting(m, turnEvent(2));
      expect(alerts, hasLength(1));
      expect(alerts.single.arguments['title'], 'Claude finished');

      client.dispose();
    });

    testWidgets('waking one hibernated pane does not suppress alerts on another', (tester) async {
      final now = DateTime(2027, 1, 1, 12, 0, 0);
      final client = await setup(tester, [
        hibernatedTerminal(address: 't1', turn: 1),
        claude(address: 't2'),
      ]);
      client.clock = () => now;

      expect(await client.wakeAgent('t1', m), isNull);
      client.handleNotificationForTesting(m, statusEvent('working', terminal: 't1'));
      client.handleNotificationForTesting(m, statusEvent('idle', terminal: 't1'));
      client.handleNotificationForTesting(m, turnEvent(2, terminal: 't1'));
      expect(alerts, isEmpty);

      // Another pane finishing still alerts normally.
      client.handleNotificationForTesting(m, statusEvent('working', terminal: 't2'));
      client.handleNotificationForTesting(m, statusEvent('idle', terminal: 't2'));
      client.handleNotificationForTesting(m, turnEvent(2, terminal: 't2'));
      expect(alerts, hasLength(1));
      expect(alerts.single.arguments['pane'], 't2');

      await tester.pump(const Duration(seconds: 16));
      client.dispose();
    });
  });
}
