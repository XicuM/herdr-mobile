// What the app presses, runs or removes goes only where it was meant to: not into a permission prompt, another
// machine, or a repo an agent is committing in.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_mobile/changelog.dart';
import 'package:herdr_mobile/models/session.dart';
import 'package:herdr_mobile/models/transcript.dart';
import 'package:herdr_mobile/services/hc.dart';
import 'package:herdr_mobile/services/herdr_client.dart';
import 'package:herdr_mobile/services/pty_channel.dart';
import 'package:herdr_mobile/ui/screens/terminal_screen.dart';
import 'package:herdr_mobile/ui/widgets/composer_panel.dart';
import 'package:herdr_mobile/ui/widgets/workspaces.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xterm/xterm.dart';

const m = 'me@home', other = 'me@work';

/// Answers calls with [answer] (else as an idle core), and keeps them and the keys sent.
class FakeCore extends HcLink {
  FakeCore([this.answer]) : super(const Stream.empty(), (_) {}, () {});
  final Object? Function(String method, Map params)? answer;
  final calls = <(String, Map)>[];
  final keys = <String>[];

  /// Never ends, where the empty stream it's given has.
  @override
  final Future<String?> done = Completer<String?>().future;

  @override
  Future<dynamic> call(String method, [Map<String, dynamic> params = const {}]) async {
    calls.add((method, params));
    if (answer?.call(method, params) case final Object res) return res;
    return switch (method) {
      'events.subscribe' => {'channel': 1, 'terminals': const []},
      'machine.list' => {'machines': const []},
      'terminal.attach' => {'channel': 5},
      'machine.exec' => {'code': 0, 'stdout': '', 'stderr': ''},
      _ => {},
    };
  }

  @override
  void listen(int channel, void Function(int kind, Uint8List payload) onFrame) {
    if (channel == 5) onFrame(HcLink.data, Uint8List(0)); // the first paint
  }

  @override
  void send(int channel, int kind, List<int> payload) {
    if (channel == 5 && kind == HcLink.data) keys.add(utf8.decode(payload));
  }
}

String user(String id, String text) => jsonEncode({'type': 'user', 'uuid': id, 'message': {'content': text}});
String tool(String id, String name, Map input) => jsonEncode({
      'type': 'assistant', 'uuid': 'a$id', 'message': {
        'id': 'a$id', 'content': [{'type': 'tool_use', 'id': id, 'name': name, 'input': input}]
      }
    });
String result(String id) => jsonEncode({
      'type': 'user', 'uuid': 'r$id', 'message': {'content': [{'type': 'tool_result', 'tool_use_id': id, 'content': 'ok'}]}
    });
String question(String id) => tool(id, 'AskUserQuestion', {
      'questions': [
        {'question': 'Which target?', 'options': [{'label': 'Android'}, {'label': 'Linux'}]}
      ]
    });

void main() {
  group('The question asked now', () {
    String? asked(List<String> log) => activeQuestionIn(parseTranscript(log))?.command.id;

    test('is the last command, unanswered', () {
      expect(asked([user('u1', 'Go'), question('q1')]), 'q1');
      expect(asked([tool('c1', 'Bash', {'command': 'ls'}), result('c1'), question('q1')]), 'q1');
      expect(asked([question('q1'), result('q1')]), isNull);
    });

    test('is not an older one left without an answer', () {
      expect(asked([question('q1'), user('u1', 'Never mind')]), isNull);
      expect(asked([question('q1'), user('u1', 'Never mind'), tool('c1', 'Bash', {'command': 'rm x'})]), isNull);
      expect(asked([question('q1'), tool('c1', 'Bash', {'command': 'rm x'})]), isNull);
    });

    test('is unknown while another command waits beside it', () {
      expect(asked([tool('c1', 'Bash', {'command': 'rm x'}), question('q1')]), isNull);
      expect(asked([question('q1'), question('q2')]), isNull);
    });
  });

  group('In the chat of an agent that asks something', () {
    late FakeCore core;
    late List<String> log;

    Future<HerdrClientService> open(WidgetTester tester, List<String> lines) async {
      TerminalScreen.clearDraftsForTesting();
      SharedPreferences.setMockInitialValues({'last_seen_changelog': changelog.first.$1});
      log = lines;
      core = FakeCore();
      final client = HerdrClientService()..setMachines([m], []);
      await client.connectForTesting(m, core);
      client
        ..chatExec = ((argv) async {
          final have = argv[5] == 's1' ? int.parse(argv[6]) : 0;
          return (
            code: 0,
            out: 'chat s1 ${have + 1} ${log.length} x ${have > 0 ? 'more' : 'reset'}\n${log.skip(have).map((l) => '$l\n').join()}',
            err: '',
            truncated: false,
          );
        })
        ..resetForTesting(m, [
          {
            'address': 't1', 'state': 'live', 'cwd': '/x', 'title': 'Agent', 'turn': 1, 'status_ms': 1000,
            'labels': const {}, 'status': {'app': 'claude-code', 'state': 'blocked'},
            'foreground': {'pid': 7, 'name': 'claude', 'cwd': '/x'},
          }
        ])
        ..selectPane('t1');
      await tester.pumpWidget(MaterialApp(home: TerminalScreen(client: client)));
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      core.keys.clear();
      return client;
    }

    Future<void> close(WidgetTester tester) async {
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 20));
    }

    testWidgets('a slash command is not sent, nor its Enter', (tester) async {
      await open(tester, [user('u1', 'Go'), tool('c1', 'Bash', {'command': 'rm x'})]);
      await tester.enterText(find.byType(TextField).last, '/compact');
      await tester.pump();
      await tester.tap(find.descendant(of: find.byType(CommandSuggestions), matching: find.textContaining('/compact')).first);
      await tester.pump(const Duration(seconds: 1));
      expect(core.keys, isEmpty);
      expect(find.text('Answer what the agent is asking first'), findsOneWidget);
      await close(tester);
    });

    Future<void> answer(WidgetTester tester) async {
      await tester.ensureVisible(find.text('Linux'));
      await tester.tap(find.text('Linux'));
      await tester.pump();
      await tester.ensureVisible(find.text('Submit'));
      await tester.tap(find.text('Submit'));
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    testWidgets('its question is answered once', (tester) async {
      await open(tester, [user('u1', 'Go'), question('q1')]);
      await answer(tester);
      expect(core.keys, ['\x1b[B', '\r']);
      expect(find.text('Submit'), findsNothing);
      await tester.tap(find.text('Sent'));
      await tester.pump(const Duration(seconds: 1));
      expect(core.keys, hasLength(2));
      await close(tester);
    });

    testWidgets('a question answered on the computer meanwhile gets no keys', (tester) async {
      await open(tester, [user('u1', 'Go'), question('q1')]);
      log = [...log, result('q1'), tool('c1', 'Bash', {'command': 'rm x'})];
      await answer(tester);
      expect(core.keys, isEmpty);
      await close(tester);
    });

    void setStatus(HerdrClientService client, String status) {
      client.resetForTesting(m, [
        {
          'address': 't1', 'state': 'live', 'cwd': '/x', 'title': 'Agent', 'turn': 1, 'status_ms': 2000,
          'labels': const {}, 'status': {'app': 'claude-code', 'state': status},
          'foreground': {'pid': 7, 'name': 'claude', 'cwd': '/x'},
        }
      ]);
    }

    testWidgets('sending a message while a question is active sends Esc and delivers once idle', (tester) async {
      final client = await open(tester, [user('u1', 'Go'), question('q1')]);
      final sent = <String>[];
      client.chatSend = (text) async => sent.add(text);

      await tester.enterText(find.byType(TextField).last, 'Use something else');
      await tester.pump();
      await tester.tap(find.byTooltip('Send'));
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(core.keys, ['\x1b']);
      expect(sent, isEmpty);

      setStatus(client, 'idle');
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(sent, ['Use something else']);
      await close(tester);
    });

    testWidgets('sending a message when the question was already answered on desktop sends no Esc', (tester) async {
      final client = await open(tester, [user('u1', 'Go'), question('q1')]);
      final sent = <String>[];
      client.chatSend = (text) async => sent.add(text);

      await tester.enterText(find.byType(TextField).last, 'Actually wait');
      await tester.pump();
      log = [...log, result('q1')];
      await tester.tap(find.byTooltip('Send'));
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(core.keys, isEmpty);
      expect(sent, isEmpty);

      setStatus(client, 'idle');
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(sent, ['Actually wait']);
      await close(tester);
    });

    testWidgets('send button stays disabled when blocked on a non-question tool', (tester) async {
      final client = await open(tester, [user('u1', 'Go'), tool('c1', 'Bash', {'command': 'rm x'})]);
      final sent = <String>[];
      client.chatSend = (text) async => sent.add(text);

      await tester.enterText(find.byType(TextField).last, 'hello');
      await tester.pump();
      final btn = tester.widget<IconButton>(find.byWidgetPredicate((w) => w is IconButton && w.tooltip == 'Send'));
      expect(btn.onPressed, isNull);
      expect(core.keys, isEmpty);
      expect(sent, isEmpty);
      await close(tester);
    });

    testWidgets('if the TUI stays blocked after Esc retries, sends at most two Esc and keeps message queued',
        (tester) async {
      final client = await open(tester, [user('u1', 'Go'), question('q1')]);
      final sent = <String>[];
      client.chatSend = (text) async => sent.add(text);

      await tester.enterText(find.byType(TextField).last, 'Still here');
      await tester.pump();
      await tester.tap(find.byTooltip('Send'));
      for (var i = 0; i < 40; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(core.keys, ['\x1b', '\x1b']);
      expect(sent, isEmpty);
      expect(find.text("Couldn't close the question — queued until you answer or cancel it in the terminal"),
          findsOneWidget);
      await close(tester);
    });
  });

  group('Keys typed while the terminal is away', () {
    tearDown(() => PtyChannel.pendingLimit = const Duration(seconds: 10));

    Future<List<String>> typedAway() async {
      final core = FakeCore();
      final pty = PtyChannel(machine: m, paneId: 't1', terminal: Terminal(), link: () => core, address: 't1');
      pty.sendInput('y');
      pty.sendInput('\r');
      await pty.connect();
      pty.sendInput('z');
      pty.dispose();
      return core.keys;
    }

    test('go once it is back', () async => expect(await typedAway(), ['y\r', 'z']));

    test('are dropped when it took too long', () async {
      PtyChannel.pendingLimit = Duration.zero;
      expect(await typedAway(), ['z']);
    });
  });

  GitInfo git(String top) =>
      (top: top, repo: '/p/app/.git', name: 'app', branch: 'fix', ahead: 0, behind: 0, linked: true, changed: 0);
  WorkspaceModel space(String top) =>
      WorkspaceModel(id: 'space:1', number: 1, label: 'fix', agentStatus: 'idle', git: git(top));

  test('Worktrees are made, asked about and removed on their machine, whichever is on screen', () async {
    SharedPreferences.setMockInitialValues({});
    final home = FakeCore((method, params) => method == 'machine.exec' && (params['argv'] as List).contains('feat')
        ? {'code': 0, 'stdout': base64.encode(utf8.encode('/w/feat')), 'stderr': ''}
        : method == 'machine.exec' && (params['argv'] as List).first == 'herdr-app'
            ? throw HcError('spawn_failed', 'none')
            : null);
    final work = FakeCore();
    final client = HerdrClientService()..setMachines([m, other], []);
    await client.connectForTesting(m, home);
    await client.connectForTesting(other, work);
    client.switchMachine(other);
    home.calls.clear();
    work.calls.clear();
    await client.hasChanges(space('/w/fix'), on: m);
    await client.changesOf(space('/w/fix'), on: m);
    await client.removeWorktree(space('/w/fix'), on: m);
    expect(await client.createWorktree(space('/w/fix'), 'feat', on: m), isTrue);
    expect(work.calls, isEmpty);
    expect([for (final (_, p) in home.calls) if (p['argv'] case final List a when a.contains('remove')) a.last], ['/w/fix']);
    expect([for (final (_, p) in home.calls) if (p['argv'] case final List a when a.contains('-D')) a], isEmpty);
    expect([for (final (method, p) in home.calls) if (method == 'terminal.run') p['cwd']], ['/w/feat']);
    expect(client.machine, other);
  });

  test('createWorktree reads settings.json on a reached machine and removeWorktree deletes branch when asked', () async {
    SharedPreferences.setMockInitialValues({});
    const vps = '$m/m/vps';
    String? readOn;
    String? createDir;
    final deletedBranches = <List>[];
    final home = FakeCore((method, params) {
      if (method == 'machine.list') {
        return {'machines': [{'name': 'vps', 'target': 'vps', 'state': 'connected'}]};
      }
      if (method == 'file.read' && params['path'] == '.config/herdr-app/settings.json') {
        readOn = params['on'] as String?;
        return {'text': jsonEncode({'worktrees': {'directory': '/custom/wt'}}), 'lines': 1};
      }
      if (method == 'machine.exec') {
        final argv = (params['argv'] as List).cast<String>();
        if (argv.first == 'herdr-app') throw HcError('spawn_failed', 'none');
        if (argv.contains('feat')) {
          createDir = argv[4];
          return {'code': 0, 'stdout': base64.encode(utf8.encode('/custom/wt/app/feat')), 'stderr': ''};
        }
        if (argv.contains('branch') && argv.contains('-D')) {
          deletedBranches.add(argv);
          return {'code': 0, 'stdout': '', 'stderr': ''};
        }
      }
      return null;
    });
    final client = HerdrClientService()..setMachines([m], []);
    await client.connectForTesting(m, home);
    expect(await client.createWorktree(space('/w/fix'), 'feat', on: vps), isTrue);
    expect(readOn, 'vps');
    expect(createDir, '/custom/wt');
    await client.removeWorktree(space('/w/fix'), on: m, deleteBranch: true);
    expect(deletedBranches, [['git', '-C', '/p/app', 'branch', '-D', 'fix']]);
  });

  test('A bare repo has no main checkout, and commits only on a branch are counted', () async {
    SharedPreferences.setMockInitialValues({});
    final home = FakeCore((method, params) {
      if (method != 'machine.exec') return null;
      final argv = params['argv'] as List;
      final out = argv.contains('list')
          ? 'worktree /p/app.git\nbare\n\nworktree /w/fix\nHEAD 1\nbranch refs/heads/fix\n'
          : argv.contains('rev-list') ? '2\n' : '';
      return {'code': 0, 'stdout': base64.encode(utf8.encode(out)), 'stderr': ''};
    });
    final client = HerdrClientService()..setMachines([m], []);
    await client.connectForTesting(m, home);
    expect(await client.worktreesOf(space('/w/fix'), on: m), [(path: '/w/fix', branch: 'fix', main: false)]);
    expect(await client.unmergedCommits(space('/w/fix'), on: m), 2);
  });

  testWidgets('What is under way takes the place of the SnackBar on show, and goes when it ends', (tester) async {
    final key = GlobalKey<ScaffoldMessengerState>();
    await tester.pumpWidget(MaterialApp(scaffoldMessengerKey: key, home: const Scaffold()));
    key.currentState!.showSnackBar(const SnackBar(content: Text('Copied')));
    await tester.pump(const Duration(milliseconds: 300));
    final work = Completer<int>();
    final result = withProgress(key.currentState, 'Creating', () => work.future);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Copied'), findsNothing);
    expect(find.text('Creating'), findsOneWidget);
    // Its error waits behind it.
    key.currentState!.showSnackBar(const SnackBar(content: Text('It failed')));
    work.complete(1);
    expect(await result, 1);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Creating'), findsNothing);
    expect(find.text('It failed'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  group('Changing the target of a machine a core reaches', () {
    const vps = '$m/m/vps';

    /// A core that reaches [reached] (name: target), and can dial only [up].
    Future<(HerdrClientService, Map<String, String>, List<String>)> core(Set<String> up, {String? sameAs}) async {
      SharedPreferences.setMockInitialValues({});
      final reached = {'vps': 'old'};
      final errors = <String>[];
      final link = FakeCore((method, p) {
        switch (method) {
          case 'machine.list':
            return {'machines': [for (final e in reached.entries) {'name': e.key, 'target': e.value, 'state': 'connected'}]};
          case 'machine.add':
            if (!up.contains(p['target'])) throw HcError('unreachable', 'no answer');
            if (p['target'] == sameAs && reached.containsValue('old')) throw HcError('already_added', 'already added');
            if (reached.containsKey(p['name'])) throw HcError('name_taken', 'taken');
            reached[p['name']] = p['target'];
            return {};
          case 'machine.rm':
            reached.remove(p['machine']);
            return {};
          case 'machine.rename':
            reached[p['new_name']] = reached.remove(p['machine'])!;
            return {};
        }
        return null;
      });
      final client = HerdrClientService()
        ..setMachines([m], [])
        ..onError = errors.add;
      await client.connectForTesting(m, link);
      expect(client.machines, [m, vps]);
      return (client, reached, errors);
    }

    test('keeps the old one when the new one does not answer, though the old one does not either', () async {
      final (client, reached, errors) = await core({});
      expect(await client.editSshMachine(vps, 'typo', 'vps'), isFalse);
      expect(reached, {'vps': 'old'});
      expect(client.machines, [m, vps]);
      expect(errors, hasLength(1));
    });

    test('replaces it under its name', () async {
      final (client, reached, _) = await core({'new'});
      expect(await client.editSshMachine(vps, 'new', ''), isTrue);
      expect(reached, {'vps': 'new'});
      expect(client.machines, [m, vps]);
    });

    test('works for another address of the same computer', () async {
      final (client, reached, _) = await core({'new'}, sameAs: 'new');
      expect(await client.editSshMachine(vps, 'new', 'vps'), isTrue);
      expect(reached, {'vps': 'new'});
    });
  });

  test("Reading a repo's git never writes its index, whose lock would fail an agent's commit", () async {
    SharedPreferences.setMockInitialValues({});
    final dir = Directory.systemTemp.createTempSync('git_lock');
    addTearDown(() => dir.deleteSync(recursive: true));
    void run(List<String> args) {
      final r = Process.runSync('git', ['-c', 'user.name=t', '-c', 'user.email=t@t', ...args], workingDirectory: dir.path);
      expect(r.exitCode, 0, reason: '${r.stderr}');
    }

    final file = File('${dir.path}/a')..writeAsStringSync('a\n');
    run(['init', '-q']);
    run(['add', 'a']);
    run(['commit', '-qm', 'a']);
    final index = File('${dir.path}/.git/index');
    var ran = 0;
    final link = FakeCore((method, p) {
      if (method != 'machine.exec') return null;
      final argv = (p['argv'] as List).cast<String>();
      if (argv.first != 'git' && argv.first != 'sh') return null;
      final r = Process.runSync(argv.first, argv.sublist(1), stdoutEncoding: null); // it may come packed
      ran++;
      return {
        'code': r.exitCode,
        'stdout': base64.encode(r.stdout as List<int>),
        'stderr': base64.encode(utf8.encode('${r.stderr}')),
      };
    });
    final client = HerdrClientService()..setMachines([m], []);
    await client.connectForTesting(m, link);
    client.resetForTesting(m, [
      {'address': 't1', 'state': 'live', 'cwd': dir.path, 'labels': const {}, 'status': null}
    ]);
    Future<void> check(String what, Future<void> Function() read) async {
      // Touched but the same: what makes git refresh its index.
      file.setLastModifiedSync(DateTime.now().subtract(Duration(minutes: ++ran)));
      final before = index.readAsBytesSync();
      final was = ran;
      await read();
      expect(ran, greaterThan(was), reason: what);
      expect(index.readAsBytesSync(), before, reason: what);
    }

    await check('hasChanges', () => client.hasChanges(space(dir.path), on: m));
    await check('changesOf', () => client.changesOf(space(dir.path), on: m));
    await check('the git beside each space', () async {
      client.refreshGit();
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
  });

  group('Reordering workspaces without the Herdr desktop app', () {
    Map<String, dynamic> layoutOf(List<String> ids) => {
          'spaces': [
            for (final id in ids)
              {
                'id': id,
                'name': id,
                'tabs': [
                  {
                    'id': 'tb:$id',
                    'name': '',
                    'root': {'content': {'terminal': 't_$id'}},
                  },
                ],
              },
          ],
        };

    List<Map<String, dynamic>> termsOf(List<String> ids) => [
          for (final id in ids)
            {'address': 't_$id', 'state': 'live', 'cwd': '/p/$id', 'labels': const {}, 'status': null},
        ];

    List<String> idsOf(HerdrClientService client) =>
        [for (final w in client.snapshotOf(m)?.workspaces ?? const <WorkspaceModel>[]) w.id];

    test('falls back to saved phone order on spawn_failed and survives rebuild and restart', () async {
      SharedPreferences.setMockInitialValues({});
      final errors = <String>[];
      FakeCore makeCore() => FakeCore((method, p) {
            if (method == 'doc.get') return {'version': 1, 'value': layoutOf(['sp1', 'sp2', 'sp3'])};
            if (method == 'machine.exec' && (p['argv'] as List).first == 'herdr-app') {
              throw HcError('spawn_failed', 'no such file');
            }
            return null;
          });

      final client = HerdrClientService()
        ..setMachines([m], [])
        ..onError = errors.add;
      await client.connectForTesting(m, makeCore());
      client.resetForTesting(m, termsOf(['sp1', 'sp2', 'sp3']), layoutOf(['sp1', 'sp2', 'sp3']));
      expect(idsOf(client), ['sp1', 'sp2', 'sp3']);

      await client.moveWorkspaces(['sp3'], 'sp1', on: m);
      expect(errors, isEmpty);
      expect(idsOf(client), ['sp3', 'sp1', 'sp2']);

      // A subsequent rebuild from a terminal event keeps the phone order.
      client.handleNotificationForTesting(m, {
        'method': 'event',
        'params': {'type': 'title', 'terminal': 't_sp1', 'data': {'title': 'renamed'}},
      });
      expect(idsOf(client), ['sp3', 'sp1', 'sp2']);

      // Persists across a fresh HerdrClientService loading SharedPreferences.
      await Future<void>.delayed(Duration.zero);
      final restarted = HerdrClientService()..load(await SharedPreferences.getInstance());
      restarted.setMachines([m], []);
      await restarted.connectForTesting(m, makeCore());
      restarted.resetForTesting(m, termsOf(['sp1', 'sp2', 'sp3']), layoutOf(['sp1', 'sp2', 'sp3']));
      expect(idsOf(restarted), ['sp3', 'sp1', 'sp2']);
    });

    test('falls back when herdr-app exits with no Herdr window', () async {
      SharedPreferences.setMockInitialValues({});
      final errors = <String>[];
      final core = FakeCore((method, p) {
        if (method == 'doc.get') return {'version': 1, 'value': layoutOf(['sp1', 'sp2'])};
        if (method == 'machine.exec' && (p['argv'] as List).first == 'herdr-app') {
          return {'code': 2, 'stdout': '', 'stderr': base64.encode(utf8.encode('no Herdr window'))};
        }
        return null;
      });
      final client = HerdrClientService()
        ..setMachines([m], [])
        ..onError = errors.add;
      await client.connectForTesting(m, core);
      client.resetForTesting(m, termsOf(['sp1', 'sp2']), layoutOf(['sp1', 'sp2']));

      await client.moveWorkspaces(['sp2'], 'sp1', on: m);
      expect(errors, isEmpty);
      expect(idsOf(client), ['sp2', 'sp1']);
    });

    test('reordering phone-owned/loose spaces persists across rebuild', () async {
      SharedPreferences.setMockInitialValues({});
      final errors = <String>[];
      final core = FakeCore((method, p) => method == 'doc.get' ? {'version': 0, 'value': null} : null);
      final client = HerdrClientService()
        ..setMachines([m], [])
        ..onError = errors.add;
      await client.connectForTesting(m, core);
      client.resetForTesting(m, [
        {'address': 't1', 'state': 'live', 'cwd': '/a', 'labels': {'herdr.space': 'space:1'}, 'status': null},
        {'address': 't2', 'state': 'live', 'cwd': '/b', 'labels': {'herdr.space': 'space:2'}, 'status': null},
      ]);
      expect(idsOf(client), ['space:1', 'space:2']);

      await client.moveWorkspaces(['space:2'], 'space:1', on: m);
      expect(errors, isEmpty);
      expect(idsOf(client), ['space:2', 'space:1']);

      client.handleNotificationForTesting(m, {
        'method': 'event',
        'params': {'type': 'title', 'terminal': 't1', 'data': {'title': 'hi'}},
      });
      expect(idsOf(client), ['space:2', 'space:1']);
    });

    test('successful space.move clears saved phone order', () async {
      SharedPreferences.setMockInitialValues({
        'space_order': jsonEncode({m: ['sp3', 'sp1', 'sp2']}),
      });
      final calls = <Map>[];
      final core = FakeCore((method, p) {
        if (method == 'doc.get') return {'version': 1, 'value': layoutOf(['sp1', 'sp2', 'sp3'])};
        if (method == 'machine.exec' && (p['argv'] as List).first == 'herdr-app') {
          calls.add(p);
          return {'code': 0, 'stdout': '', 'stderr': ''};
        }
        return null;
      });
      final client = HerdrClientService()..load(await SharedPreferences.getInstance());
      client.setMachines([m], []);
      await client.connectForTesting(m, core);
      client.resetForTesting(m, termsOf(['sp1', 'sp2', 'sp3']), layoutOf(['sp1', 'sp2', 'sp3']));
      expect(idsOf(client), ['sp3', 'sp1', 'sp2']);

      await client.moveWorkspaces(['sp2'], 'sp3', on: m);
      expect(calls, hasLength(1));
      final prefs = await SharedPreferences.getInstance();
      expect(jsonDecode(prefs.getString('space_order') ?? '{}'), isEmpty);
    });

    test('live doc event changing desktop order clears saved phone order', () async {
      SharedPreferences.setMockInitialValues({
        'space_order': jsonEncode({m: ['sp3', 'sp1', 'sp2']}),
      });
      var currentLayout = layoutOf(['sp1', 'sp2', 'sp3']);
      final core = FakeCore((method, p) => method == 'doc.get' ? {'version': 2, 'value': currentLayout} : null);
      final client = HerdrClientService()..load(await SharedPreferences.getInstance());
      client.setMachines([m], []);
      await client.connectForTesting(m, core);
      client.resetForTesting(m, termsOf(['sp1', 'sp2', 'sp3']), currentLayout);
      expect(idsOf(client), ['sp3', 'sp1', 'sp2']);

      // Desktop reorders spaces and emits a doc event.
      currentLayout = layoutOf(['sp2', 'sp3', 'sp1']);
      client.handleNotificationForTesting(m, {
        'method': 'event',
        'params': {'type': 'doc', 'data': {'name': 'herdr-app'}},
      });
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(idsOf(client), ['sp2', 'sp3', 'sp1']);
      final prefs = await SharedPreferences.getInstance();
      expect(jsonDecode(prefs.getString('space_order') ?? '{}'), isEmpty);
    });
  });
}
