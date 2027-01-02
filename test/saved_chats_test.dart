import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_mobile/changelog.dart';
import 'package:herdr_mobile/models/transcript.dart';
import 'package:herdr_mobile/services/chat_feed.dart';
import 'package:herdr_mobile/services/hc.dart';
import 'package:herdr_mobile/services/herdr_client.dart';
import 'package:herdr_mobile/services/saved_chats.dart';
import 'package:herdr_mobile/ui/screens/agents_home_screen.dart';
import 'package:herdr_mobile/ui/screens/settings_screen.dart';
import 'package:herdr_mobile/ui/screens/terminal_screen.dart';
import 'package:herdr_mobile/ui/widgets/chat_view.dart';
import 'package:shared_preferences/shared_preferences.dart';

const m = 'me@host:22';
String user(String id, String text) => jsonEncode({'type': 'user', 'uuid': id, 'message': {'content': text}});
String said(String id, String text) => jsonEncode({
      'type': 'assistant', 'uuid': id, 'message': {'id': id, 'content': [{'type': 'text', 'text': text}]}
    });

SavedChat chat(List<String> lines, {int first = 1, String session = 's1'}) =>
    (format: TranscriptFormat.claude, session: session, first: first, last: first + lines.length - 1, sum: 'x', lines: lines);

Map<String, dynamic> terminal(String address, {String state = 'idle', int turn = 1}) => {
      'address': address, 'state': 'live', 'turn': turn, 'title': 'Fix the build', 'cwd': '/home/me/app',
      'status': {'app': 'claude-code', 'state': state}, 'foreground': {'pid': 7, 'name': 'claude', 'cwd': '/home/me/app'},
    };

void main() {
  late Directory dir;
  late SavedChats saved;
  setUp(() => saved = SavedChats(dir = Directory.systemTemp.createTempSync('saved_chats')));
  // Each test waits for its own writes: a widget test's can't be waited for from here, off its fake clock.
  tearDown(() => dir.deleteSync(recursive: true));

  /// Lets the files a widget test's fake clock holds up be written.
  Future<void> written(WidgetTester tester) async {
    var done = false;
    saved.done.then((_) => done = true);
    for (var i = 0; i < 200 && !done; i++) {
      await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 5)));
      await tester.pump();
    }
    expect(done, isTrue);
  }

  /// As after the app was closed: only what's on disk.
  SavedChats reopened() => SavedChats(dir);

  test('A chat comes back as it was, before and after it is on disk', () async {
    final c = chat([user('u1', 'Hé 👋'), said('a1', 'Hi')], first: 40);
    saved.saveChat(m, 't1', c);
    expect(saved.chat(m, 't1')!.lines, c.lines);
    await saved.done;
    final back = reopened().chat(m, 't1')!;
    expect((back.session, back.first, back.last, back.sum), ('s1', 40, 41, 'x'));
    expect(back.lines, c.lines);
    expect(reopened().chat(m, 't2'), isNull);
    expect(reopened().chat('$m/m/vps', 't1'), isNull);
  });

  test('A long chat keeps its end, and its line numbers', () async {
    saved.saveChat(m, 't1', chat([for (var i = 0; i < 5; i++) '$i${'x' * 300000}']));
    await saved.done;
    final back = reopened().chat(m, 't1')!;
    expect((back.first, back.last, back.lines.first[0]), (3, 5, '2'));
  });

  test('A damaged file is no chat', () async {
    saved.saveChat(m, 't1', chat(['{}', '{}']));
    await saved.done;
    final f = dir.listSync(recursive: true).whereType<File>().single;
    f.writeAsStringSync(f.readAsStringSync().split('\n').take(2).join('\n'));
    expect(reopened().chat(m, 't1'), isNull);
    f.writeAsStringSync('');
    expect(reopened().chat(m, 't1'), isNull);
  });

  test('Closed terminals, removed machines and the oldest chats are let go of', () async {
    for (final p in ['t1', 't2', 't3']) {
      saved.saveChat(m, p, chat(['{}']));
    }
    saved.saveChat('other', 't1', chat(['{}']));
    saved.saveAgents(m, {'terminals': {}});
    saved.deleteChat(m, 't1');
    saved.keepOnly(m, {'t1', 't2'});
    await saved.done;
    expect([for (final p in ['t1', 't2', 't3']) reopened().chat(m, p) != null], [false, true, false]);
    expect(reopened().agents(m), isNotNull);
    saved.deleteMachine(m);
    await saved.done;
    expect(reopened().chat(m, 't2') ?? reopened().agents(m), isNull);
    expect(reopened().chat('other', 't1'), isNotNull);
    for (var i = 0; i < SavedChats.maxChats + 3; i++) {
      saved.saveChat(m, 'n$i', chat(['{}']));
    }
    await saved.done;
    expect(dir.listSync(recursive: true).where((f) => f.path.endsWith('.chat')).length, SavedChats.maxChats);
    await saved.clear();
    expect(await saved.size(), 0);
  });

  test('A feed starts from the saved chat, asks only for what is new and saves it', () async {
    final asked = <List<String>>[];
    SavedChat? kept;
    var pid = 0;
    final feed = ChatFeed(
      pid: () => pid == 0 ? null : pid,
      saved: chat([user('u1', 'Hello')], first: 9),
      save: (c) => kept = c,
      exec: (argv) async {
        asked.add(argv.sublist(4));
        return (code: 0, out: 'chat s1 10 10 y more\n${said('a1', 'Hi')}\n', err: '', truncated: false);
      },
    );
    expect((feed.state, feed.items.length), (ChatState.ready, 1));
    await feed.poll(); // its process isn't known at first: what's here stays
    expect((feed.state, feed.items.length), (ChatState.ready, 1));
    pid = 7;
    await feed.poll();
    expect(asked.single.take(4), ['7', 's1', '9', 'x']);
    expect(feed.items.length, 2);
    feed.dispose();
    expect((kept!.first, kept!.last, kept!.sum, kept!.lines.length), (9, 10, 'y', 2));
  });

  test("Another agent's saved chat isn't shown as this one's", () async {
    saved.saveChat(m, 't1', chat([user('u1', 'Hello')]));
    await saved.done;
    final feed = ChatFeed(
      pid: () => null,
      format: TranscriptFormat.antigravity,
      saved: reopened().chat(m, 't1'),
      exec: (_) async => throw StateError('no process to read'),
    );
    expect((feed.state, feed.items.length), (ChatState.loading, 0));
    feed.dispose();
  });

  test('A new session takes the place of the saved one', () async {
    final feed = ChatFeed(
      pid: () => 7,
      saved: chat([user('u1', 'Old')]),
      exec: (_) async => (code: 0, out: 'chat s2 1 1 z reset\n${user('u9', 'New')}\n', err: '', truncated: false),
    );
    await feed.poll();
    expect(feed.items.single.id, contains('u9'));
    feed.dispose();
  });

  Future<HerdrClientService> client([SavedChats? s]) async {
    SharedPreferences.setMockInitialValues({
      'last_seen_changelog': changelog.first.$1, 'hc_machines': [m], 'background_alerts': false,
    });
    return HerdrClientService()
      ..saved = s ?? saved
      ..load(await SharedPreferences.getInstance());
  }

  test('The agents are kept while connected and shown before connecting, without alerts for what they missed', () async {
    final before = await client();
    before.setConnectedForTesting(m, true);
    before.resetForTesting(m, [terminal('t1')], {'spaces': []});
    // Until the machine's own layout is in, nothing says it's all there, but a machine never kept has nothing older.
    await saved.done;
    expect(saved.agents(m)!['terminals'].keys, ['t1']);

    final after = await client(reopened());
    expect(after.isConnected(m), isFalse);
    expect(after.agentRows().single.$3.name, 'claude');
    // The machine's own take their place, and only its live terminals' chats stay.
    after.saved!.saveChat(m, 't1', chat(['{}']));
    after.setConnectedForTesting(m, true);
    after.resetForTesting(m, [terminal('t2')], {'spaces': []});
    await after.saved!.done;
    expect(after.agentRows().single.$3.paneId, 't2');
    expect(after.saved!.chat(m, 't1'), isNull);
  });

  testWidgets('Without a connection, the list and the chat are there to read', (tester) async {
    saved.saveAgents(m, {'terminals': {'t1': terminal('t1', state: 'working'), 't2': terminal('t2')}, 'layout': null});
    saved.saveChat(m, 't1', chat([user('u1', 'Fix it'), said('a1', 'It is **fixed**')], first: 30));
    final c = await client();
    await tester.pumpWidget(MaterialApp(home: AgentsHomeScreen(client: c)));
    await tester.pump();
    expect(find.byIcon(Icons.cloud_off), findsNWidgets(2)); // how they are now isn't known: nothing spins
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.text('Fix the build'), findsNWidgets(2));

    c.selectPane('t1');
    await tester.pumpWidget(MaterialApp(home: TerminalScreen(client: c)));
    await tester.pump();
    expect(find.byType(ChatView), findsOneWidget);
    expect(find.text('Fix it'), findsOneWidget);
    expect(find.textContaining('fixed', findRichText: true), findsWidgets);
    expect(find.text('Reconnecting…'), findsWidgets);
    expect(find.text('Working…'), findsNothing);
    expect(find.text('Connect to load earlier messages'), findsOneWidget);

    c.selectPane('t2'); // never opened: says so, no wheel
    await tester.pump();
    await tester.pump();
    expect(find.text('Not on this phone yet'), findsOneWidget);
    expect(find.descendant(of: find.byType(ChatView), matching: find.byType(CircularProgressIndicator)), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 2));
    await written(tester);
  });

  testWidgets('An agent that finishes out of sight has its chat kept', (tester) async {
    final c = (await client())..setAlerts(true);
    c.chatExec = (_) async => (code: 0, out: 'chat s1 1 1 x reset\n${said('a1', 'Done')}\n', err: '', truncated: false);
    c.setConnectedForTesting(m, true);
    c.resetForTesting(m, [terminal('t1', state: 'working')], {'spaces': []});
    expect(saved.chat(m, 't1'), isNull);
    c.handleNotificationForTesting(m, {'method': 'event', 'params': {'terminal': 't1', 'type': 'turn', 'data': {'turn': 2}}});
    await tester.pump(const Duration(seconds: 2));
    await tester.pump();
    expect(saved.chat(m, 't1')!.lines.single, contains('Done'));
    await written(tester);
  });

  Map<String, dynamic> event(String type, Map data) =>
      {'method': 'event', 'params': {'terminal': 't1', 'type': type, 'data': data}};
  Map<String, dynamic> status(String state) => event('status', {'status': {'app': 'claude-code', 'state': state}});

  group('alerts', () {
    late List<MethodCall> native;
    const android = MethodChannel('herdr/android');

    Future<HerdrClientService> finished(WidgetTester tester) async {
      native = [];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(android, (call) async {
        if (call.method == 'alert' || call.method == 'cancel') native.add(call);
        return null;
      });
      final c = (await client())..setAlerts(true);
      c.chatExec = (_) async =>
          (code: 0, out: 'chat s1 1 1 x reset\n${said('a1', '**Done**, all `green`')}\n', err: '', truncated: false);
      c.setConnectedForTesting(m, true);
      c.resetForTesting(m, [terminal('t1', state: 'working')], {'spaces': []});
      c.handleNotificationForTesting(m, status('idle'));
      c.handleNotificationForTesting(m, event('turn', {'turn': 2}));
      return c;
    }

    Future<void> reply(WidgetTester tester, String text) async {
      native.clear();
      tester.binding.defaultBinaryMessenger.handlePlatformMessage('herdr/android',
          const StandardMethodCodec().encodeMethodCall(MethodCall('reply', {'machine': m, 'pane': 't1', 'text': text})), (_) {});
      await tester.pump();
      await tester.pump();
    }

    testWidgets('A finished one can be answered, and sends one alert with what the agent said', (tester) async {
      await finished(tester);
      expect(native, isEmpty);
      await tester.pump(const Duration(seconds: 2));
      await tester.pump();
      expect(native, hasLength(1));
      expect(native.single.arguments['reply'], isTrue);
      expect(native.single.arguments['text'], 'Done, all green');
      expect(native.single.arguments['update'], isNull);
      await written(tester);
    });

    testWidgets('A finished alert carries speak text when canSpeak is on, unless only code', (tester) async {
      native = [];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(android, (call) async {
        if (call.method == 'alert' || call.method == 'cancel') native.add(call);
        return null;
      });
      final c = (await client())
        ..setAlerts(true)
        ..canSpeak = true;
      var line = said('a1', '**Done**, all `green`');
      c.chatExec = (_) async => (code: 0, out: 'chat s1 1 1 x reset\n$line\n', err: '', truncated: false);
      c.setConnectedForTesting(m, true);
      c.resetForTesting(m, [terminal('t1', state: 'working')], {'spaces': []});
      c.handleNotificationForTesting(m, status('idle'));
      c.handleNotificationForTesting(m, event('turn', {'turn': 2}));
      await tester.pump(const Duration(seconds: 2));
      await tester.pump();
      expect(native, hasLength(1));
      expect(native.single.arguments['update'], isNull);
      expect(native.single.arguments['text'], 'Done, all green');
      expect(native.single.arguments['speak'], 'Done, all green');

      native.clear();
      line = said('a2', '```\nrm -rf\n```');
      c.handleNotificationForTesting(m, status('working'));
      c.handleNotificationForTesting(m, status('idle'));
      c.handleNotificationForTesting(m, event('turn', {'turn': 3}));
      await tester.pump(const Duration(seconds: 2));
      await tester.pump();
      expect(native, hasLength(1));
      expect(native.single.arguments['update'], isNull);
      expect(native.single.arguments['speak'], isNull);
      await written(tester);
    });

    testWidgets('A finished pane in terminal view still gets what the agent said', (tester) async {
      native = [];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(android, (call) async {
        if (call.method == 'alert' || call.method == 'cancel') native.add(call);
        return null;
      });
      final c = (await client())..setAlerts(true);
      c.chatExec = (_) async =>
          (code: 0, out: 'chat s1 1 1 x reset\n${said('a1', '**Done**, all `green`')}\n', err: '', truncated: false);
      c.setConnectedForTesting(m, true);
      c.resetForTesting(m, [terminal('t1', state: 'working')], {'spaces': []});
      c.setChat(m, 't1', false);
      c.handleNotificationForTesting(m, status('idle'));
      c.handleNotificationForTesting(m, event('turn', {'turn': 2}));
      expect(native, isEmpty);
      await tester.pump(const Duration(seconds: 2));
      await tester.pump();
      expect(native, hasLength(1));
      expect(native.single.arguments['text'], 'Done, all green');
      expect(native.single.arguments['update'], isNull);
      await written(tester);
    });

    testWidgets('A finished alert falls back to the terminal title if reading what it said times out', (tester) async {
      native = [];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(android, (call) async {
        if (call.method == 'alert' || call.method == 'cancel') native.add(call);
        return null;
      });
      final c = (await client())..setAlerts(true);
      final hang = Completer<({int code, String out, String err, bool truncated})>();
      c.chatExec = (_) => hang.future;
      c.setConnectedForTesting(m, true);
      c.resetForTesting(m, [{...terminal('t1', state: 'working'), 'title': 'Check bugs'}], {'spaces': []});
      c.handleNotificationForTesting(m, status('idle'));
      c.handleNotificationForTesting(m, event('turn', {'turn': 2}));
      expect(native, isEmpty);
      await tester.pump(const Duration(seconds: 8));
      await tester.pump();
      expect(native, hasLength(1));
      expect(native.single.arguments['text'], 'Check bugs');
      expect(native.single.arguments['update'], isNull);
      await written(tester);
    });

    testWidgets('A blocked alert updates with speak text for an AskUserQuestion when canSpeak is on', (tester) async {
      native = [];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(android, (call) async {
        if (call.method == 'alert' || call.method == 'cancel') native.add(call);
        return null;
      });
      final c = (await client())
        ..setAlerts(true)
        ..canSpeak = true;
      final q = jsonEncode({
        'type': 'assistant',
        'uuid': 'q1',
        'message': {
          'id': 'q1',
          'content': [
            {
              'type': 'tool_use',
              'id': 'c1',
              'name': 'AskUserQuestion',
              'input': {
                'questions': [
                  {
                    'question': 'Which one?',
                    'header': 'Pick',
                    'multiSelect': false,
                    'options': [
                      {'label': 'Red', 'description': ''},
                      {'label': 'Blue', 'description': ''},
                    ]
                  }
                ]
              }
            }
          ]
        }
      });
      c.chatExec = (_) async => (code: 0, out: 'chat s1 1 1 x reset\n$q\n', err: '', truncated: false);
      c.setConnectedForTesting(m, true);
      c.resetForTesting(m, [terminal('t1', state: 'working')], {'spaces': []});
      c.handleNotificationForTesting(m, status('blocked'));
      expect(native, hasLength(1));
      expect(native.single.arguments['title'], 'Claude needs you');
      await tester.pump(const Duration(seconds: 2));
      await tester.pump();
      expect(native, hasLength(2));
      expect(native.last.arguments['update'], isTrue);
      expect(native.last.arguments['speak'], 'Which one?\n1. Red\n2. Blue');
      await written(tester);
    });

    testWidgets('Receiving speaking sets speaking.value and clears queued speech until spoken', (tester) async {
      final spoke = <MethodCall>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(android, (call) async {
        if (call.method == 'speak' || call.method == 'stopSpeaking') spoke.add(call);
        return null;
      });
      final c = (await client())
        ..setAlerts(true)
        ..canSpeak = true;
      c.chatExec = (_) async =>
          (code: 0, out: 'chat s1 1 1 x reset\n${said('a1', 'Queued reply')}\n', err: '', truncated: false);
      c.setConnectedForTesting(m, true);
      c.resetForTesting(m, [terminal('t1', state: 'working')], {'spaces': []});
      c.setReadAloud(m, 't1', true);
      c.speak(m, 't2', 'First');
      c.handleNotificationForTesting(m, status('idle'));
      c.handleNotificationForTesting(m, event('turn', {'turn': 2}));
      await tester.pump(const Duration(seconds: 2));
      await tester.pump();
      expect(spoke, hasLength(1));

      tester.binding.defaultBinaryMessenger.handlePlatformMessage(
          'herdr/android',
          const StandardMethodCodec().encodeMethodCall(MethodCall('speaking', {'key': '$m/t1'})),
          (_) {});
      await tester.pump();
      expect(c.speaking.value, '$m/t1');

      tester.binding.defaultBinaryMessenger.handlePlatformMessage(
          'herdr/android',
          const StandardMethodCodec().encodeMethodCall(MethodCall('spoken', {'key': '$m/t1', 'error': null})),
          (_) {});
      await tester.pump();
      expect(c.speaking.value, isNull);
      expect(spoke, hasLength(1));
      await written(tester);
    });

    group('read aloud', () {
      late List<MethodCall> spoke;
      late String text;

      /// Its agent works on, in front of no one, with alerts as [alerts].
      Future<HerdrClientService> working(WidgetTester tester, {bool alerts = false, bool aloud = true}) async {
        spoke = [];
        text = said('a1', '**Done**, see `lib/ui/a.dart:4`:\n```\nrm -rf\n```');
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(android, (call) async {
          if (call.method == 'speak' || call.method == 'stopSpeaking') spoke.add(call);
          return null;
        });
        final c = (await client())
          ..setAlerts(alerts)
          ..canSpeak = true;
        c.chatExec = (_) async => (code: 0, out: 'chat s1 1 1 x reset\n$text\n', err: '', truncated: false);
        c.setConnectedForTesting(m, true);
        c.resetForTesting(m, [terminal('t1', state: 'working'), terminal('t2', state: 'working')], {'spaces': []});
        if (aloud) c.setReadAloud(m, 't1', true);
        return c;
      }

      void finish(HerdrClientService c, [String t = 't1']) {
        for (final e in [status('idle'), event('turn', {'turn': 2})]) {
          c.handleNotificationForTesting(m, {...e, 'params': {...e['params'] as Map, 'terminal': t}});
        }
      }

      Future<void> read(WidgetTester tester) async {
        await tester.pump(const Duration(seconds: 2));
        await tester.pump();
        await tester.pump();
      }

      Future<void> ended(WidgetTester tester, String key) async {
        tester.binding.defaultBinaryMessenger.handlePlatformMessage('herdr/android',
            const StandardMethodCodec().encodeMethodCall(MethodCall('spoken', {'key': key, 'error': null})), (_) {});
        await tester.pump();
      }

      for (final alerts in [true, false]) {
        testWidgets('A finished reply is, with alerts ${alerts ? 'on' : 'off'}', (tester) async {
          final c = await working(tester, alerts: alerts);
          finish(c);
          await read(tester);
          expect(spoke.single.method, 'speak');
          expect(spoke.single.arguments, {'key': '$m/t1', 'text': 'Done, see a.dart:'});
          expect(c.speaking.value, '$m/t1');
          await ended(tester, '$m/t1');
          expect(c.speaking.value, isNull);
          await written(tester);
        });
      }

      testWidgets('Not of a chat it is off for, muted, or while a message is written', (tester) async {
        final c = await working(tester, alerts: true);
        finish(c, 't2');
        await read(tester);
        c.setMuted('t1', true, m);
        finish(c);
        await read(tester);
        c.setMuted('t1', false, m);
        c.isWriting = () => true;
        c.handleNotificationForTesting(m, event('turn', {'turn': 3}));
        await read(tester);
        expect(spoke, isEmpty);
        await written(tester);
      });

      testWidgets('A question is, with its options, and anything else it waits for by name', (tester) async {
        final c = await working(tester);
        c.handleNotificationForTesting(m, status('blocked'));
        c.handleNotificationForTesting(m, event('turn', {'turn': 2})); // the turn's end can come after
        await read(tester);
        expect(spoke.single.arguments['text'], 'Claude needs you');
        await ended(tester, '$m/t1');
        c.handleNotificationForTesting(m, status('working'));
        text = jsonEncode({
          'type': 'assistant', 'uuid': 'q', 'message': {
            'id': 'q',
            'content': [
              {'type': 'tool_use', 'id': 'c1', 'name': 'AskUserQuestion', 'input': {
                'questions': [
                  {'question': 'Which one?', 'header': 'Pick', 'multiSelect': false,
                   'options': [{'label': 'Red', 'description': ''}, {'label': 'Blue', 'description': ''}]}
                ]
              }}
            ]
          }
        });
        c.handleNotificationForTesting(m, status('blocked'));
        await read(tester);
        expect(spoke.last.arguments['text'], 'Which one?\n1. Red\n2. Blue');
        await written(tester);
      });

      testWidgets('A second reply waits for the first, and stopping drops both', (tester) async {
        final c = await working(tester);
        c.setReadAloud(m, 't2', true);
        finish(c);
        finish(c, 't2');
        await read(tester);
        expect(spoke, hasLength(1));
        await ended(tester, 'another/t9'); // one already replaced
        expect(spoke, hasLength(1));
        await ended(tester, '$m/t1');
        expect(spoke.last.arguments['key'], '$m/t2');
        c.speak(m, 't1', 'Again');
        c.stopSpeaking();
        expect(spoke.last.method, 'stopSpeaking');
        expect(c.speaking.value, isNull);
        await written(tester);
      });
    });

    testWidgets('One that asks something first keeps its own alert, with no Reply', (tester) async {
      final c = await finished(tester);
      c.handleNotificationForTesting(m, status('blocked'));
      expect(native.last.arguments['title'], 'Claude needs you');
      expect(native.last.arguments['reply'], isFalse);
      final count = native.length;
      await tester.pump(const Duration(seconds: 2));
      await tester.pump();
      expect(native, hasLength(count));
      await written(tester);
    });

    testWidgets('A reply is sent and its alert goes', (tester) async {
      final c = await finished(tester);
      await tester.pump(const Duration(seconds: 2));
      final sent = <String>[];
      c.chatSend = (text) async => sent.add(text);
      await reply(tester, 'Ship it');
      expect(sent, ['Ship it']);
      expect(native.single.method, 'cancel');
      await written(tester);
    });

    testWidgets('A reply that fails says why, and the chat keeps it', (tester) async {
      final c = await finished(tester);
      await tester.pump(const Duration(seconds: 2));
      c.chatSend = (_) async => throw HcError('blocked', 'blocked');
      await reply(tester, 'Ship it');
      expect(native.single.arguments['text'], allOf(contains('waiting for an answer'), contains('Ship it')));
      final feed = c.chatFeed(m, 't1');
      expect(feed.pending.single.text, 'Ship it');
      expect(feed.pending.single.error, isNotNull);
      feed.dispose();
      await written(tester);
    });

    testWidgets('A reply to an agent working again waits its turn', (tester) async {
      final c = await finished(tester);
      await tester.pump(const Duration(seconds: 2));
      final sent = <String>[];
      c.chatSend = (text) async => sent.add(text);
      c.handleNotificationForTesting(m, status('working'));
      await reply(tester, 'Then this');
      expect(sent, isEmpty);
      expect(native.single.method, 'cancel');
      c.handleNotificationForTesting(m, status('idle'));
      await tester.pump();
      expect(sent, ['Then this']);
      await written(tester);
    });

    testWidgets('A reply never goes to the shell an agent left', (tester) async {
      final c = await finished(tester);
      await tester.pump(const Duration(seconds: 2));
      final sent = <String>[];
      c.chatSend = (text) async => sent.add(text);
      c.resetForTesting(m, [{...terminal('t1'), 'status': null}], {'spaces': []});
      await reply(tester, 'rm it all');
      for (var i = 0; i < 16; i++) {
        await tester.pump(const Duration(seconds: 1));
      }
      expect(sent, isEmpty);
      expect(native.last.arguments['text'], contains('the agent is gone'));
      await written(tester);
    });
  });

  test('What the agent said last is plain and short', () {
    ChatMessage msg(String text, {bool mine = false}) => ChatMessage(text, null, text, mine: mine);
    expect(lastSaid([msg('Do it', mine: true), msg('## Fixed\n\n- **One** in [a.dart](/a.dart)\n```\ncode\n```')]),
        'Fixed\n• One in a.dart\ncode');
    expect(lastSaid([msg('Old'), msg('And now?', mine: true)]), isNull);
    final long = lastSaid([msg('word ' * 200)])!;
    expect(long.length, lessThanOrEqualTo(301));
    expect(long, endsWith('word…'));
  });

  test('What is read aloud leaves out what only reads well', () {
    expect(spoken('## Fixed\n\nIt **works** in `lib/ui/a.dart:12`, not `and/or`; see [the docs](https://x.dev/y) or https://www.herdr.dev/a?b=1.\n\n'
        '```dart\nvoid main() {}\n```\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\n---\n\n- One\n  - Two\n\n3. Three\n\n4. Four\n\n> Quoted 5 < 6 & more'),
        'Fixed\nIt works in a.dart, not and/or; see the docs or herdr.dev\nOne\nTwo\n3. Three\n4. Four\nQuoted 5 < 6 & more');
    expect(spoken('```\nonly code\n```'), isNull);
    ChatMessage msg(String text, {bool mine = false}) => ChatMessage(text, null, text, mine: mine);
    expect(toSpeak([msg('Old'), msg('And now?', mine: true)]), isNull);
    expect(toSpeak([msg('First'), msg('word ' * 400)])!.length, greaterThan(1900));
  });

  test('Messages not sent yet outlive the app, and go once the agent is ready', () async {
    List<(String, bool)> kept(SavedChats s) => [for (final p in s.pending(m)['t1'] ?? const []) (p.text, p.queued)];
    final before = await client();
    before.setConnectedForTesting(m, true);
    before.resetForTesting(m, [terminal('t1', state: 'working')], {'spaces': []});
    final feed = before.chatFeed(m, 't1')..queue('First')..queue('Second');
    final halfway = feed.sending('Halfway')..tried = true;
    feed.sending('By hand').byHand = true;
    final taken = feed.sending('Taken');
    feed.accepted(taken);
    feed.dispose();
    await before.clearSaved(); // the chats, not these
    await saved.done;
    expect(kept(reopened()), [('First', true), ('Second', true), ('Halfway', false), ('By hand', false)]);

    final after = await client(reopened());
    final sent = <String>[];
    after.chatSend = (text) async => sent.add(text);
    final again = after.chatFeed(m, 't1');
    expect([for (final p in again.pending) (p.text, p.queued, p.error != null)],
        [('First', true, false), ('Second', true, false), ('Halfway', false, false), ('By hand', false, true)]);
    expect(again.pending[2].id, halfway.id); // what its computer knows it by, so it isn't typed twice
    again.discard(again.pending.last);
    after.setConnectedForTesting(m, true);
    after.resetForTesting(m, [terminal('t1', state: 'working')], {'spaces': []});
    await pumpEventQueue();
    expect(sent, ['Halfway']); // it may have arrived: settled at once
    after.handleNotificationForTesting(m, status('idle'));
    await pumpEventQueue();
    expect(sent, ['Halfway', 'First']);
    await after.saved!.done;
    expect(kept(reopened()), [('Second', true)]);
    again.dispose();
    after.handleNotificationForTesting(m, event('removed', {}));
    await after.saved!.done;
    expect(reopened().pending(m), isEmpty);
  });

  test('A file still to be uploaded is kept with its message, and goes once it is dismissed', () async {
    final c = await client();
    final bytes = Uint8List.fromList([1, 2, 3]);
    final ref = c.holdFile((name: 'a b.txt', bytes: bytes), m);
    final feed = c.chatFeed(m, 't1')..queue('Look @$ref');
    await c.clearSaved();
    await saved.done;
    expect(reopened().attachment(m, ref), bytes);
    final after = await client(reopened()); // starting again lets go only of what no message needs
    await after.saved!.done;
    expect(reopened().attachment(m, ref), bytes);
    expect(after.takeBack(m, 't1', 'Look @$ref').$1, 'Look');
    feed.discard(feed.pending.single);
    await saved.done;
    expect(reopened().attachment(m, ref), isNull);
    feed.dispose();
  });

  test("A queued message isn't typed into the shell an agent leaves", () async {
    final c = await client();
    final sent = <String>[];
    c.chatSend = (text) async => sent.add(text);
    c.setConnectedForTesting(m, true);
    c.resetForTesting(m, [terminal('t1', state: 'working')], {'spaces': []});
    c.chatFeed(m, 't1')..queue('rm everything')..dispose();
    c.handleNotificationForTesting(m, event('status', {'status': null}));
    await pumpEventQueue();
    expect(c.canChat(m, 't1'), isFalse);
    expect(sent, isEmpty);
    await saved.done;
    expect(reopened().pending(m)['t1'], hasLength(1));
  });

  testWidgets('Settings clears what is kept', (tester) async {
    saved.saveChat(m, 't1', chat(['{}']));
    final c = await client();
    await tester.pumpWidget(MaterialApp(home: SettingsScreen(client: c)));
    await tester.tap(find.text('Chat').first);
    await tester.pump();
    await tester.scrollUntilVisible(find.text('Clear saved chats'), 200, scrollable: find.byType(Scrollable).first);
    await tester.tap(find.text('Clear saved chats'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(saved.chat(m, 't1'), isNotNull);
    await tester.tap(find.text('Clear saved chats'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Clear'));
    await written(tester);
    await tester.pump();
    expect(find.text('Saved chats cleared'), findsOneWidget);
    expect(saved.chat(m, 't1'), isNull);
  });

  test('Cached attachments round-trip before and after flush and are removed on delete/clear', () async {
    final a = Uint8List.fromList([1, 2, 3, 4]);
    saved.saveAttachment(m, '/f/a.png', a);
    expect(saved.attachment(m, '/f/a.png'), a);
    await saved.done;
    expect(reopened().attachment(m, '/f/a.png'), a);
    expect(reopened().attachment('other', '/f/a.png'), isNull);
    saved.deleteMachine(m);
    await saved.done;
    expect(reopened().attachment(m, '/f/a.png'), isNull);
    saved.saveAttachment(m, '/f/b.png', a);
    await saved.done;
    await saved.clear();
    expect(reopened().attachment(m, '/f/b.png'), isNull);
  });

  test('Cached attachments evict oldest files past maxAttachmentBytes', () async {
    final big = Uint8List(20 * 1024 * 1024);
    saved.saveAttachment(m, '/f/1.bin', big);
    await saved.done;
    await Future.delayed(const Duration(milliseconds: 20));
    saved.saveAttachment(m, '/f/2.bin', big);
    await saved.done;
    await Future.delayed(const Duration(milliseconds: 20));
    saved.saveAttachment(m, '/f/3.bin', big);
    await saved.done;
    expect(reopened().attachment(m, '/f/1.bin'), isNull);
    expect(reopened().attachment(m, '/f/2.bin'), isNotNull);
    expect(reopened().attachment(m, '/f/3.bin'), isNotNull);
  });
}
