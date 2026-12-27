// What a link becomes out of sight (`QuietLink`): its filter in a real sh, and the change to it and back.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_mobile/services/hc.dart';
import 'package:herdr_mobile/services/herdr_client.dart';
import 'package:shared_preferences/shared_preferences.dart';

Map event(String type, Object? data, [String terminal = 't1']) => {
      'jsonrpc': '2.0',
      'method': 'event',
      'params': {'data': data, 'seq': 1, 'terminal': terminal, 'type': type},
    };
Map status(String state, {String msg = '', String terminal = 't1'}) => event(
    'status', {'records': {}, 'reported': true, 'status': {'app': 'claude-code', 'msg': msg, 'state': state}}, terminal);
const heartbeat = {'jsonrpc': '2.0', 'method': 'heartbeat', 'params': {'seq': 1}};
Map terminal(String state, int turn) => {
      'address': 't1', 'state': 'live', 'cwd': '/home/me', 'turn': turn, 'labels': <String, String>{},
      'title': 'Fix it', 'status': {'app': 'claude-code', 'state': state},
    };

/// What the filter passes of [lines], in [shell].
Future<List<Map>> filtered(List<Map> lines, String shell) async {
  final p = await Process.start(shell, ['-c', QuietLink.filter]);
  final out = p.stdout.transform(utf8.decoder).transform(const LineSplitter()).map((l) => jsonDecode(l) as Map).toList();
  final err = p.stderr.transform(utf8.decoder).join();
  for (final l in lines) {
    p.stdin.writeln(jsonEncode(l));
  }
  await p.stdin.close();
  expect(await err, '');
  return out;
}

class _Fake extends HcLink {
  _Fake({this.quiet = false, required this.terminals, this.next}) : super(StreamController<Uint8List>().stream, (_) {}, () {});
  @override
  final bool quiet;
  final List<Map> terminals;
  final FutureOr<HcLink?> Function()? next;
  final calls = <String>[];
  bool retired = false;
  late void Function(Map) say;

  @override
  Future<Map> subscribe(void Function(Map notification) onNotification) async {
    say = onNotification;
    return {'terminals': [for (final t in terminals) jsonDecode(jsonEncode(t))]};
  }

  @override
  Future<HcLink?> other() async => next?.call();
  @override
  void retire() => retired = true;
  @override
  Future<dynamic> call(String method, [Map<String, dynamic> params = const {}]) async {
    calls.add(method);
    return method == 'machine.list' ? {'machines': const []} : {};
  }
}

void main() {
  for (final shell in ['sh', 'bash']) {
    test('the filter passes what alerts need and holds the rest, in order ($shell)', () async {
      final tricky = status('working', msg: r'say "type":"size"}} and "state":"done" $(touch x) `y` \n %s');
      final got = await filtered([
        {'channel': null, 'seq': 1, 'terminals': [terminal('idle', 0)]},
        tricky,
        event('size', {'cols': 1, 'rows': 1}),
        status('working', msg: 'more'),
        event('title', {'title': 'One'}),
        event('title', {'title': 'Two'}),
        heartbeat,
        event('foreground', {'name': 'bash'}),
        status('blocked'),
        status('working', terminal: 'my-vps/t1'),
        event('turn', {'state': 'done', 'turn': 1}),
        event('labels', {'labels': {'a': 'b'}}),
        {'jsonrpc': '2.0', 'method': 'missed', 'params': {'terminals': []}},
        status('blocked'),
        event('something new', {}),
      ], shell);
      expect(got.skip(1).map((e) => e['params']['type'] ?? e['method']), [
        'status', 'status', 'title', 'foreground', 'status', 'status', 'turn', 'labels', 'missed', 'status', 'something new',
      ]);
      expect(got[1], tricky);
      expect(got[3]['params']['data']['title'], 'Two');
    });
  }

  test('the filter passes one heartbeat in 16, and what it holds before it grows', () async {
    expect(await filtered(List.filled(33, heartbeat), 'sh'), hasLength(2));
    final titles = [for (var i = 0; i < 50; i++) event('title', {'title': '$i'}, 't$i')];
    expect((await filtered(titles, 'sh')).length, inInclusiveRange(40, 42));
  });

  group('client', () {
    TestWidgetsFlutterBinding.ensureInitialized();
    const m = 'me@box';
    late List<String> alerts;
    late HerdrClientService client;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      alerts = [];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(const MethodChannel('herdr/android'), (call) async {
        if (call.method == 'alert') alerts.add(call.arguments['title']);
        return null;
      });
      client = HerdrClientService()..setMachines([m], []);
      client.setAlerts(true);
    });
    Future<void> settle() => Future.delayed(const Duration(milliseconds: 50));

    test('going quiet and back misses no alert and repeats none', () async {
      final back = _Fake(terminals: [terminal('blocked', 2)]);
      // The turn ended while the link was being changed.
      final quiet = _Fake(quiet: true, terminals: [terminal('idle', 1)], next: () => back);
      final gate = Completer<HcLink>();
      final full = _Fake(terminals: [terminal('working', 0)], next: () => gate.future);
      await client.connectForTesting(m, full);
      client.setQuiet(true);
      gate.complete(quiet);
      await settle();
      expect(client.linkOf(m), quiet);
      expect(client.terminalLinkOf(m), isNull);
      expect(full.retired, isTrue);
      expect(alerts, ['Claude finished']);

      quiet.say(event('turn', {'state': 'done', 'turn': 2}));
      quiet.say(status('blocked'));
      await settle();
      expect(alerts, ['Claude finished', 'Claude finished', 'Claude needs you']);

      client.setQuiet(false);
      await settle();
      expect(client.terminalLinkOf(m), back);
      quiet.say(status('working')); // old news from the one let go
      back.say(status('blocked'));
      await settle();
      expect(alerts, hasLength(3));
    });

    test('opening the app while it goes quiet ends up full', () async {
      final back = _Fake(terminals: [terminal('idle', 0)]);
      final quiet = _Fake(quiet: true, terminals: [terminal('idle', 0)], next: () => back);
      final gate = Completer<HcLink>();
      await client.connectForTesting(m, _Fake(terminals: [terminal('idle', 0)], next: () => gate.future));
      client.setQuiet(true);
      client.setQuiet(false);
      gate.complete(quiet);
      await settle();
      expect(client.linkOf(m), back);
      expect(client.isConnected(m), isTrue);
    });

    test('a core that can\'t go quiet keeps its full link and its alerts', () async {
      final full = _Fake(terminals: [terminal('idle', 0)], next: () => throw HcError('unavailable', 'no events'));
      await client.connectForTesting(m, full);
      client.setQuiet(true);
      await settle();
      expect(client.linkOf(m), full);
      full.say(status('blocked'));
      expect(alerts, ['Claude needs you']);
    });

    test('a queued message still goes while quiet', () async {
      final sent = <String>[];
      final quiet = _Fake(quiet: true, terminals: [terminal('working', 0)]);
      await client.connectForTesting(m, _Fake(terminals: [terminal('working', 0)], next: () => quiet));
      client.chatSend = (t) async => sent.add('$t via ${client.linkOf(m) == quiet ? 'quiet' : 'full'}');
      client.chatFeed(m, 't1').queue('next');
      client.setQuiet(true);
      await settle();
      expect(sent, isEmpty);
      quiet.say(event('turn', {'state': 'done', 'turn': 1}));
      quiet.say(status('idle'));
      await settle();
      expect(sent, ['next via quiet']);
    });
  });

  final live = Process.runSync('sh', ['-c', 'command -v herdr-core && [ -x /usr/sbin/sshd ]']).exitCode == 0;
  test('over a real SSH login: full, quiet, a call, and full again', () async {
    final dir = await Directory.systemTemp.createTemp('quiet');
    final probe = await ServerSocket.bind('127.0.0.1', 0);
    final port = probe.port;
    await probe.close();
    final key = PhoneKey.fromPem(PhoneKey.generatePem());
    await File('${dir.path}/keys').writeAsString('${key.publicLine}\n');
    Process.runSync('ssh-keygen', ['-q', '-t', 'ed25519', '-N', '', '-f', '${dir.path}/host']);
    final sshd = await Process.start('/usr/sbin/sshd', [
      '-D', '-e', '-f', '/dev/null', '-p', '$port', '-h', '${dir.path}/host',
      for (final o in ['ListenAddress=127.0.0.1', 'AuthorizedKeysFile=${dir.path}/keys', 'StrictModes=no', 'PidFile=none', 'UsePAM=no'])
        ...['-o', o],
    ]);
    final log = StringBuffer();
    sshd.stderr.transform(utf8.decoder).listen(log.write);
    addTearDown(() async {
      sshd.kill();
      await dir.delete(recursive: true);
    });
    await Future.delayed(const Duration(milliseconds: 500));
    final full = await HcLink.open('${Platform.environment['USER']}@127.0.0.1:$port', key, (_) => true);
    final quiet = (await full.other())!;
    final got = <Map>[];
    final first = await quiet.subscribe(got.add).timeout(const Duration(seconds: 10));
    expect(first['terminals'], isA<List>());
    full.retire();
    await full.done;
    expect((await quiet.call('terminal.list'))['terminals'], isA<List>());
    await expectLater(quiet.call('terminal.get', {'terminal': 'zz9'}), throwsA(isA<HcError>()));
    // Past the call's own session, and past a heartbeat, which must not arrive.
    await Future.delayed(const Duration(seconds: 17));
    expect(got.where((n) => n['method'] == 'heartbeat'), isEmpty);
    expect((await quiet.call('terminal.list'))['terminals'], isA<List>());
    final back = (await quiet.other())!;
    expect((await back.subscribe((_) {}))['terminals'], isA<List>());
    quiet.retire();
    expect((await back.call('terminal.list'))['terminals'], isA<List>());
    back.dispose();
    expect('Accepted publickey'.allMatches('$log').length, 1, reason: 'one login for all of it');
  }, skip: !live, timeout: const Timeout(Duration(seconds: 60)));
}
