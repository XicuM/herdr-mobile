// Talks to this machine's herdr-core (`herdr-core connect`), so it's skipped where there is none.
import "dart:convert";
import "dart:io";
import "dart:typed_data";
import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_mobile/models/transcript.dart';
import 'package:herdr_mobile/services/chat_feed.dart';
import 'package:herdr_mobile/services/harness_models.dart';
import 'package:herdr_mobile/models/session.dart';
import 'package:herdr_mobile/services/hc.dart';
import 'package:herdr_mobile/services/herdr_client.dart';
import 'package:herdr_mobile/services/pty_channel.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xterm/xterm.dart';

void main() {
  final local = Process.runSync('sh', ['-c', 'command -v herdr-core']).exitCode == 0;
  test('HcLink speaks herdr-core framed protocol', () async {
    final p = await Process.start('herdr-core', ['connect']);
    final link = HcLink(p.stdout.map((b) => b is Uint8List ? b : Uint8List.fromList(b)), p.stdin.add, p.kill,
        errors: p.stderr.map((b) => Uint8List.fromList(b)));
    await link.hello();
    expect(link.coreName, isNotEmpty);
    final list = await link.call('terminal.list') as Map;
    expect(list['terminals'], isA<List>());
    final snap = await link.subscribe((_) {});
    expect(snap['seq'], isA<int>());
    final doc = await link.call('doc.get', {'name': 'herdr-app'}) as Map;
    expect(doc.containsKey('version'), isTrue);
    final live = (list['terminals'] as List).firstWhere((t) => t['state'] == 'live');
    final attach = await link.call('terminal.attach', {'terminal': live['address'], 'cols': 40, 'rows': 10, 'observe': true}) as Map;
    final got = <int>[];
    link.listen(attach['channel'], (kind, payload) => got.addAll(payload));
    await Future.delayed(const Duration(milliseconds: 500));
    expect(got, isNotEmpty);
    await expectLater(link.call('terminal.get', {'terminal': 'zz9'}), throwsA(isA<HcError>().having((e) => e.kind, 'kind', 'not_found')));
    // A file a tap opens (HerdrClientService.readFile): from a folder, its first lines and how many it has.
    final file = await link.call('file.read', {'path': 'pubspec.yaml', 'cwd': Directory.current.path, 'limit': 2}) as Map;
    expect(file['text'], startsWith('name: herdr_mobile'));
    expect('\n'.allMatches(file['text']).length, 2);
    expect(file['lines'], greaterThan(2));
    await expectLater(link.call('file.read', {'path': 'no/such.dart', 'cwd': Directory.current.path}), throwsA(isA<HcError>()));
    link.dispose();
  }, skip: !local);

  test('PtyChannel streams a terminal both ways and follows its size', () async {
    final p = await Process.start('herdr-core', ['connect']);
    final link = HcLink(p.stdout.map((b) => b is Uint8List ? b : Uint8List.fromList(b)), p.stdin.add, p.kill);
    await link.hello();
    // A terminal of its own, so nobody's real one is resized or typed into.
    final run = await link.call('terminal.run', {
      'argv': ['bash', '--norc', '-i'],
      'bg': true,
      'labels': {'herdr-mobile-test': '1'},
    }) as Map;
    final address = (run['terminal'] ?? run)['address'] as String;
    final terminal = Terminal()..resize(50, 12);
    final pty = PtyChannel(machine: 'local', paneId: address, terminal: terminal, link: () => link, address: address);
    try {
      await pty.connect();
      for (var i = 0; i < 50 && !pty.attached.value; i++) {
        await Future.delayed(const Duration(milliseconds: 50));
      }
      expect(pty.attached.value, isTrue);
      pty.sendInput('echo hc-\$((40+2))\r');
      String screen() => terminal.buffer.lines.toList().map((l) => l.getText()).join('\n');
      for (var i = 0; i < 60 && !screen().contains('hc-42'); i++) {
        await Future.delayed(const Duration(milliseconds: 50));
      }
      expect(screen(), contains('hc-42'));
      final got = await link.call('terminal.get', {'terminal': address}) as Map;
      expect((got['terminal'] ?? got)['cols'], 50); // the active viewer sets the size
      pty.sendResize(60, 15);
      await Future.delayed(const Duration(milliseconds: 300));
      final resized = await link.call('terminal.get', {'terminal': address}) as Map;
      expect((resized['terminal'] ?? resized)['cols'], 60);
    } finally {
      pty.dispose();
      await link.call('terminal.kill', {'terminal': address}).catchError((_) => null);
      link.dispose();
    }
  }, skip: !local);

  final usage = local && Process.runSync('sh', ['-c', r'[ -x "$HOME/.local/bin/herdr-usage" ]']).exitCode == 0;
  test('without the Herdr app, herdr-usage gives the usage and the agents of a new tab', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    final p = await Process.start('herdr-core', ['connect']);
    final link = HcLink(p.stdout.map((b) => b is Uint8List ? b : Uint8List.fromList(b)), p.stdin.add, p.kill);
    await link.hello();
    final client = HerdrClientService();
    try {
      await client.connectForTesting('local', link);
      final agents = client.agentsOn('local');
      expect(agents, isNotEmpty);
      expect(agents.first['run'], isA<List>());
      // Only a running agent's account is read.
      final running = client.snapshotOf('local')!.agents.where((a) => a.name == 'claude');
      if (running.isEmpty) return markTestSkipped('no Claude Code is running here');
      bool read() => client.snapshotOf('local')!.agents.any((a) => a.usage?.limits.isNotEmpty ?? false);
      for (var i = 0; i < 200 && !read(); i++) {
        await Future.delayed(const Duration(milliseconds: 100));
      }
      expect(read(), isTrue);
    } finally {
      link.dispose();
      client.dispose();
    }
  }, skip: !usage);

  test('A live agent reads as a chat', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    final link = await HcLink.local();
    final client = HerdrClientService()..setMachines(['local'], [], ['local']);
    await client.connectForTesting('local', link);
    // Not one made up by these tests, run from elsewhere at the same time.
    final fake = {
      for (final t in (await link.call('terminal.list') as Map)['terminals'] as List)
        if ((t['labels'] as Map?)?['herdr-mobile-test'] != null) t['address']
    };
    final claudes = [
      for (final a in client.snapshotOf('local')!.agents)
        if (client.canChat('local', a.paneId) && !fake.contains(a.paneId)) a.paneId
    ];
    for (final pane in claudes) {
      final feed = client.chatFeed('local', pane);
      await feed.poll();
      expect(feed.state, isIn([ChatState.ready, ChatState.empty]), reason: '$pane: ${feed.reason}');
      expect(feed.items.where((i) => i is ChatNote && i.kind == NoteKind.unsupported), isEmpty, reason: pane);
      // ignore: avoid_print
      print('$pane: ${feed.items.length} items');
      feed.dispose();
    }
    client.dispose();
  }, skip: !local);

  // Only with HC_BLOCKED_TEST=1: phones connected to this computer alert that it needs you, as for any agent.
  test('A program that asks something is never sent a message', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    final link = await HcLink.local();
    final client = HerdrClientService()..setMachines(['local'], [], ['local']);
    await client.connectForTesting('local', link);
    // A terminal of its own, whose program says it's blocked, as an agent asking for permission does.
    final run = await link.call('terminal.run', {
      'argv': ['bash', '-c', r'''printf '\033]7501;state=blocked:app=chat-test\007'; read -r x; echo "got:$x"; sleep 30'''],
      'bg': true,
      'labels': {'herdr-mobile-test': '1'},
    }) as Map;
    final address = (run['terminal'] ?? run)['address'] as String;
    try {
      Map t = {};
      for (var i = 0; i < 40 && (t['status'] as Map?)?['state'] != 'blocked'; i++) {
        await Future.delayed(const Duration(milliseconds: 100));
        final got = await link.call('terminal.get', {'terminal': address}) as Map;
        t = got['terminal'] ?? got;
      }
      expect((t['status'] as Map?)?['state'], 'blocked');
      expect(await client.sendChat('local', address, 'yes'), contains('waiting for an answer'));
      final screen = await link.call('terminal.read', {'terminal': address}) as Map;
      expect('$screen', isNot(contains('got:')));
    } finally {
      await link.call('terminal.kill', {'terminal': address}).catchError((_) => null);
      client.dispose();
    }
  }, skip: !local || Platform.environment['HC_BLOCKED_TEST'] != '1');

  test('A message whose connection is cut on the way arrives once, and a file goes on from where it was', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    var link = await HcLink.local();
    final client = HerdrClientService()..setMachines(['local'], [], ['local']);
    await client.connectForTesting('local', link);
    final run = await link.call('terminal.run', {
      'argv': ['bash', '-c', r'''printf '\033]7501;state=idle:app=claude-code\007'; stty -echo; while read -r x; do echo "got:$x"; done'''],
      'bg': true,
      'labels': {'herdr-mobile-test': '1'},
    }) as Map;
    final address = (run['terminal'] ?? run)['address'] as String;
    Future<void> cut() async {
      link.dispose();
      client.setConnectedForTesting('local', false);
      await Future.delayed(const Duration(milliseconds: 300));
      link = await HcLink.local();
      await client.connectForTesting('local', link);
    }

    try {
      for (var i = 0; i < 50 && !client.canChat('local', address); i++) {
        await Future.delayed(const Duration(milliseconds: 100));
      }
      expect(client.canChat('local', address), isTrue);
      final feed = client.chatFeed('local', address);
      final cuts = [0, 8, 15, 25, 40, 70, 120, 400];
      for (final ms in cuts) {
        final p = feed.sending('cut after $ms');
        client.sendPending('local', address, p).ignore();
        await Future.delayed(Duration(milliseconds: ms));
        await cut();
        for (var i = 0; i < 300 && !p.sent && p.error == null; i++) {
          await Future.delayed(const Duration(milliseconds: 100));
        }
        expect((p.sent, p.error), (true, null), reason: '$ms');
      }
      final bytes = Uint8List.fromList([for (var i = 0; i < 1500000; i++) (i * 7 + i ~/ 999) % 256]);
      final up = client.uploadOnce((name: 'a b.bin', bytes: bytes), 'local', address);
      await Future.delayed(const Duration(milliseconds: 150));
      await cut();
      final path = (await up)!;
      expect(path, endsWith('a-b.bin'));
      expect(await File(path).readAsBytes(), bytes);

      await Future.delayed(const Duration(seconds: 1));
      final screen = '${((await link.call('terminal.read', {'terminal': address})) as Map)['text']}';
      // Never twice, whenever it was cut.
      for (final ms in cuts) {
        final times = RegExp('got:cut after $ms\$', multiLine: true).allMatches(screen).length;
        // ignore: avoid_print
        print('cut after $ms ms: arrived $times');
        expect(times, lessThanOrEqualTo(1), reason: screen);
      }
      expect(RegExp('got:').allMatches(screen).length, greaterThanOrEqualTo(cuts.length - 1), reason: screen);
      feed.dispose();
    } finally {
      await link.call('terminal.kill', {'terminal': address}).catchError((_) => null);
      client.dispose();
      link.dispose();
    }
  }, skip: !local, timeout: const Timeout(Duration(seconds: 90)));

  test('New starts an agent in its space\'s folder, and it can be named', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    final dir = await Directory.systemTemp.createTemp('herdr-new');
    final link = await HcLink.local();
    final client = HerdrClientService()..setMachines(['local'], []);
    client.switchMachine('local');
    final space = '${HerdrClientService.phoneSpace}test-${DateTime.now().microsecondsSinceEpoch}';
    final started = <String>[];
    try {
      final first = await link.call('terminal.run', {
        'argv': ['sleep', '30'],
        'cwd': dir.path,
        'labels': {HerdrClientService.spaceLabel: space},
      }) as Map;
      started.add(first['address'] as String);
      await client.connectForTesting('local', link);
      Future<void> until(bool Function() done) async {
        for (var i = 0; i < 50 && !done(); i++) {
          await Future.delayed(const Duration(milliseconds: 100));
        }
      }

      PaneModel? pane(String id) => client.snapshotOf('local')?.panes.where((p) => p.id == id).firstOrNull;
      await until(() => pane(started.first) != null);
      // Not an agent, which would cost: what runs doesn't matter here.
      final id = await client.createTab(space, {'key': 'sleep', 'name': 'Sleep', 'run': ['sleep', '30']});
      started.add(id!);
      await until(() => pane(id) != null);
      expect(pane(id)?.workspaceId, space);
      expect(client.cwdOf('local', id), dir.path);
      await client.renameAgent('local', id, 'Named');
      expect(client.agentLabel('local', id), 'Named');
    } finally {
      for (final id in started) {
        await link.call('terminal.kill', {'terminal': id}).catchError((_) => null);
      }
      client.dispose();
      await dir.delete(recursive: true);
    }
  }, skip: !local);

  // What each agent installed here answers, since those forms are its own and may change. No turn is run.
  for (final (agent, program) in const [('claude', '.local/bin/claude'), ('opencode', '.opencode/bin/opencode')]) {
    test('$agent says which commands it has', () async {
      final link = await HcLink.local();
      try {
        final listing = await HarnessModels.discover(agent, Directory.current.path, (argv) async {
          final r = await link.call('machine.exec', {'argv': argv, 'timeout': 20}) as Map;
          String text(Object? b) => utf8.decode(base64.decode('${b ?? ''}'));
          return (code: r['code'] as int, out: text(r['stdout']), err: text(r['stderr']), truncated: r['truncated'] == true);
        });
        expect(listing.commands, isNotEmpty);
        if (agent == 'claude') {
          expect(listing.commands!.map((c) => c.command), containsAll(['/compact', '/clear']));
          expect(listing.models!.map((c) => c.id), containsAll(['opus', 'sonnet', 'haiku']));
        }
      } finally {
        link.dispose();
      }
    }, skip: !local || !File('${Platform.environment['HOME']}/$program').existsSync());
  }

  // Only with HC_MODEL_TEST=1: it runs a Claude Code of its own and has it answer once. Run it after Claude
  // Code updates, since what it asks is read off its screen. It answers no, so no default changes.
  test('What Claude Code asks about a switch is read and answered', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    final link = await HcLink.local();
    final client = HerdrClientService()..setMachines(['local'], [], ['local']);
    await client.connectForTesting('local', link);
    final run = await link.call('terminal.run', {
      'argv': ['claude', '--model', 'haiku'],
      'cwd': Directory.current.path,
      'bg': true,
      'labels': {'herdr-mobile-test': '1'},
    }) as Map;
    final address = (run['terminal'] ?? run)['address'] as String;
    try {
      await Future.delayed(const Duration(seconds: 8));
      // Before any message, its model is read off its start screen.
      final start = await link.call('terminal.read', {'terminal': address}) as Map;
      expect(HarnessModels.modelOnScreen('claude', '${start['text']}'), startsWith('Haiku '));
      await link.call('terminal.send', {'terminal': address, 'text': 'Reply only: ok', 'wait': true, 'timeout': 30});
      Future<void> until(bool Function() done) async {
        for (var i = 0; i < 80 && !done(); i++) {
          await Future.delayed(const Duration(milliseconds: 100));
        }
      }

      // Its effort: max, the one it keeps for the session only.
      expect(await client.switchEffort('local', address, 'max'), isTrue);
      await until(() => client.modelSwitch('local', address) == null);
      expect(client.activeEffortFor('local', address, 'claude'), 'max');
      final max = await link.call('terminal.read', {'terminal': address}) as Map;
      expect(HarnessModels.effortOnScreen('claude', '${max['text']}'), 'max');

      expect(await client.switchModel('local', address, 'claude', const ModelChoice(id: 'opus', label: 'Opus')), isTrue);
      await until(() => client.modelSwitch('local', address)?.prompt != null);
      final prompt = client.modelSwitch('local', address)!.prompt!;
      // ignore: avoid_print
      print('${prompt.title} ${prompt.body} ${prompt.options}');
      expect(prompt.options, hasLength(2));
      final no = prompt.options.firstWhere((o) => o.startsWith('No'));
      expect(await client.answerModelPrompt('local', address, no), isNull);
      await until(() => client.modelSwitch('local', address) == null);
      expect(client.modelSwitch('local', address), isNull);
      expect('${await link.call('terminal.read', {'terminal': address})}', contains('Kept model as'));
      expect(client.activeModelFor('local', address, 'claude', null), isNull);

      // A model with its effort, saying yes: the model that's the default already and an effort that isn't
      // saved, so nothing of the person's changes.
      final settings = File('${Platform.environment['HOME']}/.claude/settings.json');
      final byDefault = settings.existsSync() ? (jsonDecode(settings.readAsStringSync()) as Map)['model'] : null;
      if (byDefault is String && !byDefault.contains('haiku')) {
        final choice = (await client.fetchModels('local', address, 'claude')).firstWhere((c) => c.id == byDefault);
        expect(await client.switchModel('local', address, 'claude', choice, effort: 'max'), isTrue);
        // Yes to each thing it asks: about the model, and it may about the effort too.
        for (var i = 0; i < 4 && client.modelSwitch('local', address) != null; i++) {
          await until(() {
            final now = client.modelSwitch('local', address);
            return now == null || now.prompt != null && !now.answering;
          });
          if (client.modelSwitch('local', address)?.prompt case final asked?) {
            // ignore: avoid_print
            print('${asked.title} ${asked.options}');
            final yes = asked.options.firstWhere((o) => o.startsWith('Yes'));
            expect(await client.answerModelPrompt('local', address, yes), isNull);
          }
        }
        expect(client.modelSwitch('local', address), isNull);
        expect(client.activeEffortFor('local', address, 'claude'), 'max');
        final now = '${(await link.call('terminal.read', {'terminal': address}) as Map)['text']}';
        expect(now, contains('Set model to'));
        expect(HarnessModels.effortOnScreen('claude', now), 'max');
      }
    } finally {
      await link.call('terminal.kill', {'terminal': address}).catchError((_) => null);
      client.dispose();
    }
  }, skip: !local || Platform.environment['HC_MODEL_TEST'] != '1', timeout: const Timeout(Duration(seconds: 150)));
}
