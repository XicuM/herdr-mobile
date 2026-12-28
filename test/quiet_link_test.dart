// What a link becomes out of sight (`QuietLink`): its filter in a real sh, and the change to it and back.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState;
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
  int checks = 0;
  @override
  Future<void> check({Duration timeout = Duration.zero}) async => checks++;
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

  group('no signal out of sight', () {
    const m = 'me@box';
    late List<String> native;
    late HerdrClientService client;
    var dials = 0;
    bool reachable = false;

    Future<void> begin(WidgetTester tester) async {
      SharedPreferences.setMockInitialValues({'hc_machines': [m], 'background_alerts': true});
      native = [];
      dials = 0;
      reachable = false;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('herdr/android'), (call) async {
        native.add(call.method);
        return null;
      });
      client = HerdrClientService()..quietOutOfSight = true;
      client.dial = (_) async {
        dials++;
        if (!reachable) throw const SocketException('Network is unreachable');
        return _Fake(terminals: [terminal('idle', 0)], next: () => _Fake(quiet: true, terminals: [terminal('idle', 0)])) as HcLink;
      };
      for (final s in [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]) {
        tester.binding.handleAppLifecycleStateChanged(s);
      }
      client
        ..setMachines([m], [])
        ..setAlerts(true);
      client.start();
      // Three tries, 3, 6 and 12 s apart, then none for a while.
      for (var i = 0; i < 60; i++) {
        await tester.pump(const Duration(seconds: 1));
      }
      expect(dials, 3);
      expect(native, contains('retryIn'));
    }

    Future<void> end(WidgetTester tester) async {
      client.dispose();
      expect(tester.takeException(), isNull);
      for (final s in [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]) {
        tester.binding.handleAppLifecycleStateChanged(s);
      }
      await tester.pump(const Duration(minutes: 1));
    }

    Future<void> say(WidgetTester tester, String method) => tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        'herdr/android', const StandardMethodCodec().encodeMethodCall(MethodCall(method)), (_) {});

    testWidgets('a network coming back connects at once, and quietly', (tester) async {
      await begin(tester);
      reachable = true;
      await say(tester, 'network');
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(dials, 4);
      expect(client.isConnected(m), isTrue);
      expect(client.linkOf(m)!.quiet, isTrue);
      // Another one only has the link asked whether it stands.
      await say(tester, 'network');
      await tester.pump();
      expect((client.linkOf(m)! as _Fake).checks, 1);
      expect(dials, 4);
      await end(tester);
    });

    testWidgets('a network without the computer gets three tries again, then waits', (tester) async {
      await begin(tester);
      await say(tester, 'network');
      for (var i = 0; i < 60; i++) {
        await tester.pump(const Duration(seconds: 1));
      }
      expect(dials, 6);
      await end(tester);
    });

    testWidgets('with no word of a network, it tries once every 15 min, or at the alarm', (tester) async {
      await begin(tester);
      await tester.pump(const Duration(minutes: 15));
      await tester.pump(const Duration(seconds: 13));
      expect(dials, 4);
      expect(native.where((c) => c == 'retryIn'), hasLength(2));
      reachable = true;
      await say(tester, 'retry');
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(client.isConnected(m), isTrue);
      expect(dials, 5);
      await end(tester);
    });

    testWidgets('an off machine stays off', (tester) async {
      await begin(tester);
      client.disconnect(m);
      reachable = true;
      await say(tester, 'network');
      await tester.pump(const Duration(minutes: 20));
      expect(dials, 3);
      await end(tester);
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

    // And as the client does it, out of sight and back.
    SharedPreferences.setMockInitialValues({});
    const m = 'me@box';
    final client = HerdrClientService()..setMachines([m], []);
    addTearDown(client.dispose);
    await client.connectForTesting(m, await HcLink.open('${Platform.environment['USER']}@127.0.0.1:$port', key, (_) => true));
    Future<void> until(bool Function() done) async {
      for (var i = 0; i < 100 && !done(); i++) {
        await Future.delayed(const Duration(milliseconds: 100));
      }
      expect(done(), isTrue);
    }

    client.setQuiet(true);
    await until(() => client.linkOf(m)?.quiet == true);
    await client.linkOf(m)!.check(); // still there
    expect(client.linkOf(m)?.quiet, isTrue);
    client.setQuiet(false);
    await until(() => client.terminalLinkOf(m) != null);
    expect(client.isConnected(m), isTrue);
    expect('Accepted publickey'.allMatches('$log').length, 2, reason: 'no login of its own to change');
  }, skip: !live, timeout: const Timeout(Duration(seconds: 60)));
}
