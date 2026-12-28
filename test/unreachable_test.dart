// Computers that don't answer, and the way to one that does: links that died, offline rows, adding and removing.
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_mobile/changelog.dart';
import 'package:herdr_mobile/models/agent_status.dart';
import 'package:herdr_mobile/services/hc.dart';
import 'package:herdr_mobile/services/herdr_client.dart';
import 'package:herdr_mobile/ui/screens/agents_home_screen.dart';
import 'package:herdr_mobile/ui/screens/terminal_screen.dart';
import 'package:herdr_mobile/ui/widgets/machines.dart';
import 'package:shared_preferences/shared_preferences.dart';

const m = 'me@home', other = 'me@work';

/// An SSH login whose computer answers pings, or has gone without a word.
class FakeSsh implements SSHClient {
  FakeSsh({required this.alive});
  final bool alive;
  bool closed = false;
  @override
  Future<void> ping() => alive ? Future.value() : Completer<void>().future;
  @override
  Future<void> close() async => closed = true;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

HcLink link(SSHClient ssh) => HcLink(StreamController<Uint8List>().stream, (_) {}, () {}, ssh: ssh);

Map terminal(String state) => {
      'address': 't1', 'state': 'live', 'cwd': '/w/app', 'title': 'Fix it', 'turn': 1, 'status_ms': 1000,
      'labels': const {'herdr.seen': '1'}, 'status': {'app': 'claude-code', 'state': state},
    };

Future<HerdrClientService> client(List<String> machines) async {
  SharedPreferences.setMockInitialValues({'last_seen_changelog': changelog.first.$1});
  return HerdrClientService()
    ..load(await SharedPreferences.getInstance())
    ..setMachines(machines, []);
}

void main() {
  testWidgets('A link whose computer stopped answering is let go', (tester) async {
    final dead = FakeSsh(alive: false), live = FakeSsh(alive: true);
    final gone = link(dead), stays = link(live);
    gone.check();
    stays.check();
    await tester.pump(const Duration(seconds: 29));
    expect(dead.closed, isFalse);
    await tester.pump(const Duration(seconds: 2));
    expect(dead.closed, isTrue);
    expect(live.closed, isFalse);
    var ended = false;
    gone.done.then((_) => ended = true).ignore();
    await tester.pump();
    expect(ended, isTrue);
  });

  Future<void> show(WidgetTester tester, HerdrClientService c) async {
    await tester.pumpWidget(MaterialApp(home: AgentsHomeScreen(client: c)));
    await tester.pump(const Duration(milliseconds: 500));
  }

  testWidgets('Agents of a computer out of reach are marked offline, not working', (tester) async {
    final c = await client([m, other]);
    c
      ..setConnectedForTesting(m, true)
      ..setConnectedForTesting(other, true)
      ..resetForTesting(m, [terminal('working')])
      ..resetForTesting(other, [terminal('working')]);
    await show(tester, c);
    expect(find.byType(StatusGlyph), findsNWidgets(2));
    c.setConnectedForTesting(other, false);
    await tester.pump();
    expect(find.byType(StatusGlyph), findsOneWidget);
    expect(find.byIcon(Icons.cloud_off), findsOneWidget);
    // Nor does the row its folded helpers leave spin.
    c.resetForTesting(other, [terminal('working'), {...terminal('working'), 'address': 't2', 'parent': 't1'}]);
    await tester.pump();
    await tester.tap(find.text('1 helper'));
    await tester.pump();
    expect(find.byType(StatusGlyph), findsOneWidget);
  });

  test('A computer switched off takes those it reaches with it', () async {
    final c = await client([m, '$m/m/vps']);
    c
      ..setConnectedForTesting('$m/m/vps', true)
      ..resetForTesting(m, [{...terminal('working'), 'address': 'vps/t1'}]);
    expect(c.agentTree(), hasLength(1));
    c.setMachines([m, '$m/m/vps'], [], [m]);
    expect(c.agentTree(), isEmpty);
  });

  testWidgets('Removing a computer found by searching leaves the screen it was on', (tester) async {
    final c = await client([m, other]);
    await show(tester, c);
    await tester.tap(find.byType(TextField).first);
    await tester.pump();
    await tester.enterText(find.byType(TextField).first, 'work');
    await tester.pump(const Duration(milliseconds: 500));
    await tester.tap(find.descendant(of: find.byType(MachineList), matching: find.text(other)));
    await tester.pump(const Duration(seconds: 1));
    await tester.tap(find.text('Remove'));
    await tester.pump(const Duration(seconds: 1));
    await tester.tap(find.text('Remove').last);
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(c.machines, [m]);
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.byType(AgentsHomeScreen), findsOneWidget);
  });

  testWidgets('Adding a computer stays to show how it goes, and closes once connected', (tester) async {
    final c = await client([]);
    await tester.pumpWidget(MaterialApp(
        home: Builder(builder: (context) => TextButton(onPressed: () => showMachinePage(context, c), child: const Text('Open')))));
    await tester.tap(find.text('Open'));
    await tester.pump(const Duration(seconds: 1));
    await tester.enterText(find.widgetWithText(TextField, 'SSH target'), 'home');
    await tester.tap(find.text('Add'));
    await tester.pump();
    expect(find.text('Give it as user@host, or user@host:port'), findsOneWidget);
    await tester.enterText(find.widgetWithText(TextField, 'SSH target'), m);
    await tester.tap(find.text('Add'));
    await tester.pump();
    expect(c.machines, [m]);
    expect(find.text('Connecting…'), findsOneWidget);
    expect(find.text('Copy login command'), findsOneWidget);
    c.setConnectedForTesting(m, true);
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text('Open'), findsOneWidget);
  });

  test("The login command keeps the keys already there, one without a line's end too", () async {
    final c = await client([]);
    final home = Directory.systemTemp.createTempSync('login');
    addTearDown(() => home.deleteSync(recursive: true));
    final keys = File('${home.path}/.ssh/authorized_keys')..createSync(recursive: true);
    keys.writeAsStringSync('ssh-ed25519 OLD laptop');
    final r = Process.runSync('sh', ['-c', c.loginCommand], environment: {'HOME': home.path});
    expect(r.exitCode, 0, reason: '${r.stderr}');
    expect(keys.readAsLinesSync(), ['ssh-ed25519 OLD laptop', c.publicKey.trim()]);
    expect(keys.statSync().mode & 0x1FF, 0x180); // 600
  });

  test("The terminal's colours can be read on a light surface", () {
    final scheme = ColorScheme.fromSeed(seedColor: Colors.lightBlue);
    final t = TerminalScreen.terminalTheme(scheme);
    double contrast(Color a, Color b) {
      final (x, y) = (a.computeLuminance() + 0.05, b.computeLuminance() + 0.05);
      return x > y ? x / y : y / x;
    }

    for (final color in [
      t.black, t.red, t.green, t.yellow, t.blue, t.magenta, t.cyan, t.white, //
      t.brightBlack, t.brightRed, t.brightGreen, t.brightYellow, t.brightBlue, t.brightMagenta, t.brightCyan, t.brightWhite,
    ]) {
      expect(contrast(color, scheme.surface), greaterThan(4.5), reason: '$color');
    }
  });
}
