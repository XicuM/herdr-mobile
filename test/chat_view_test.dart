import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_mobile/changelog.dart';
import 'package:herdr_mobile/models/agent_status.dart';
import 'package:herdr_mobile/models/session.dart';
import 'package:herdr_mobile/models/transcript.dart';
import 'package:herdr_mobile/services/attached_image.dart';
import 'package:herdr_mobile/services/chat_feed.dart';
import 'package:herdr_mobile/services/harness_models.dart';
import 'package:herdr_mobile/services/hc.dart';
import 'package:herdr_mobile/services/herdr_client.dart';
import 'package:herdr_mobile/services/question_answer.dart';
import 'package:herdr_mobile/ui/screens/settings_screen.dart';
import 'package:herdr_mobile/ui/screens/terminal_screen.dart';
import 'package:herdr_mobile/ui/widgets/agent_avatar.dart';
import 'package:herdr_mobile/ui/widgets/attachment_preview.dart';
import 'package:herdr_mobile/ui/widgets/chat_view.dart';
import 'package:herdr_mobile/ui/widgets/composer_panel.dart';
import 'package:herdr_mobile/ui/widgets/keyboard_accessory_bar.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xterm/xterm.dart';

const m = '100.1.2.3:7788';

SessionSnapshot snap({String agent = 'claude', String status = 'idle'}) => SessionSnapshot.fromJson({
      'workspaces': [
        {'workspace_id': 'w1', 'label': 'app', 'active_tab_id': 't1'}
      ],
      'tabs': [
        {'tab_id': 't1', 'workspace_id': 'w1', 'label': 'one'}
      ],
      'panes': [
        {'pane_id': 'p1', 'workspace_id': 'w1', 'tab_id': 't1', 'agent_status': status}
      ],
      'agents': [
        {'agent': agent, 'pane_id': 'p1', 'workspace_id': 'w1', 'tab_id': 't1', 'status': status}
      ],
    });

String user(String id, String text) => jsonEncode({'type': 'user', 'uuid': id, 'message': {'content': text}});
String said(String id, String text) => jsonEncode({
      'type': 'assistant', 'uuid': id, 'message': {'id': id, 'content': [{'type': 'text', 'text': text}]}
    });

/// Uploads end when the test says so.
class UploadClient extends HerdrClientService {
  Completer<String?> last = Completer();
  final Map<String, Completer<String?>> uploads = {};
  final List<String> startedUploads = [];

  @override
  Future<String?> uploadFile(AttachedFile file, String m, String pane) {
    startedUploads.add(file.name);
    return uploads[file.name]?.future ?? last.future;
  }

  Completer<String?> share(String name, List<int> bytes) {
    final c = Completer<String?>();
    uploads[name] = c;
    last = c;
    sharedFile = (name: name, bytes: Uint8List.fromList(bytes));
    notifyListeners();
    return c;
  }
}

final png = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==');

/// Counts the tries to attach a terminal, each of which asks for the link first.
class AttachClient extends HerdrClientService {
  int attaches = 0;

  @override
  HcLink? terminalLinkOf(String m) {
    if (StackTrace.current.toString().contains('PtyChannel.connect')) attaches++;
    return null;
  }
}

void main() {
  late List<String> log;
  late List<String> sent;
  late HerdrClientService client;
  String? listing; // what the agent says it has, when asked

  Future<void> open(
    WidgetTester tester, {
    String agent = 'claude',
    String status = 'idle',
    bool chat = true,
    HerdrClientService? on,
    Map<String, dynamic>? terminal,
  }) async {
    TerminalScreen.clearDraftsForTesting();
    SharedPreferences.setMockInitialValues({'last_seen_changelog': changelog.first.$1});
    log = [
      user('u1', 'Run the tests'),
      jsonEncode({
        'type': 'assistant', 'uuid': 'a1', 'message': {
          'id': 'a1',
          'content': [{'type': 'tool_use', 'id': 'c1', 'name': 'Bash', 'input': {'command': 'flutter test', 'description': 'Tests'}}]
        }
      }),
      jsonEncode({
        'type': 'user', 'uuid': 'r1', 'message': {'content': [{'type': 'tool_result', 'tool_use_id': 'c1', 'content': 'All 127 passed'}]}
      }),
      said('a2', 'They **pass**. See [docs](https://herdr.dev) and <Widget>.\n\n<div>\nraw\n</div>'),
    ];
    sent = [];
    client = (on ?? HerdrClientService())
      ..setMachines([m], [])
      ..setSnapshotForTesting(snap(agent: agent, status: status))
      ..selectPane('p1')
      ..setConnectedForTesting(m, true)
      // The process isn't known without herdr-core's records: give it one.
      ..resetForTesting(m, [
        {
          'address': 'p1',
          'state': 'live',
          'status': {'app': agent, 'state': status},
          'foreground': {'pid': 7, 'name': agent, 'cwd': '/x'},
          'cwd': '/x',
          ...?terminal,
        }
      ])
      ..setSnapshotForTesting(snap(agent: agent, status: status))
      ..selectPane('p1')
      ..chatSend = ((text) async => sent.add(text))
      ..chatExec = (argv) async {
        if (argv.length < 7) return (code: listing == null ? 1 : 0, out: listing ?? '', err: '', truncated: false);
        final have = int.parse(argv[6]);
        final more = argv[5] == 's1' ? log.sublist(have) : log;
        final first = argv[5] == 's1' ? have + 1 : 1;
        return (
          code: 0,
          out: 'chat s1 $first ${log.length} x ${argv[5] == 's1' ? 'more' : 'reset'}\n${more.map((l) => '$l\n').join()}',
          err: '',
          truncated: false
        );
      };
    if (!chat) client.setChatByDefault(false);
    await tester.pumpWidget(MaterialApp(home: TerminalScreen(client: client)));
    await tester.pump();
    await tester.pump();
  }

  /// The levels the model list offers.
  List<String> efforts(WidgetTester tester) => [
        for (final s in tester.widget<SegmentedButton<String>>(find.byType(SegmentedButton<String>)).segments) s.value,
      ];

  /// Opens the top bar's ⋮ menu and taps [label].
  Future<void> tapMoreItem(WidgetTester tester, String label) async {
    await tester.tap(find.byTooltip('More'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text(label));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
  }

  /// Ends the feed's and the terminal's timers.
  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 2));
  }

  String shown(WidgetTester tester) =>
      tester.widgetList<RichText>(find.byType(RichText)).map((t) => t.text.toPlainText()).join('\n');

  testWidgets('With the terminal as the default, the button switches both ways', (tester) async {
    await open(tester, chat: false);
    expect(find.byType(ChatView), findsNothing);
    await tapMoreItem(tester, 'Show as chat');
    await tester.pump();
    expect(find.byType(ChatView), findsOneWidget);
    expect(find.byTooltip('Control keys'), findsNothing); // they type into the terminal
    expect(find.byType(TerminalView), findsOneWidget); // under it, though not attached
    expect(find.text('Run the tests'), findsOneWidget);
    await tapMoreItem(tester, 'Show terminal');
    expect(find.byType(ChatView), findsNothing);
    await close(tester);
  });

  testWidgets('A reply is read aloud and stopped from under it, by writing too', (tester) async {
    final spoke = <MethodCall>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('herdr/android'), (call) async {
      if (call.method == 'speak' || call.method == 'stopSpeaking') spoke.add(call);
      return null;
    });
    await open(tester, on: HerdrClientService()..canSpeak = true);
    expect(tester.getCenter(find.byTooltip('Read aloud')).dx,
        greaterThan(tester.getCenter(find.byType(ChatView)).dx));
    await tester.tap(find.byTooltip('Read aloud'));
    await tester.pump();
    expect(spoke.single.arguments['text'], startsWith('They pass. See docs and'));
    await tester.tap(find.byTooltip('Stop reading'));
    await tester.pump();
    expect(spoke.last.method, 'stopSpeaking');
    await tester.tap(find.byTooltip('Read aloud'));
    await tester.pump();
    await tester.tap(find.byType(TextField).last);
    await tester.pump();
    expect(client.speaking.value, isNull);
    await tester.tap(find.byTooltip('More'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Read replies aloud'));
    await tester.pumpAndSettle();
    expect(client.isReadAloud(m, 'p1'), isTrue);
    expect(find.byTooltip('Stop reading replies aloud'), findsOneWidget);
    await tester.tap(find.byTooltip('Read aloud'));
    await close(tester); // leaving the chat stops it
    expect(client.speaking.value, isNull);
  });

  testWidgets('Nothing is offered to read aloud while it works', (tester) async {
    await open(tester, status: 'working', on: HerdrClientService()..canSpeak = true);
    expect(find.byTooltip('Read aloud'), findsNothing);
    await close(tester);
  });

  testWidgets('Unsupported agents have no chat', (tester) async {
    await open(tester, agent: 'aider');
    expect(find.byType(ChatView), findsNothing);
    await tester.tap(find.byTooltip('More'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Show as chat'), findsNothing);
    await tester.tapAt(Offset.zero);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await close(tester);
  });

  for (final agent in ['antigravity', 'agy']) {
    testWidgets('$agent opens as a chat and shows Antigravity labels', (tester) async {
      final agyLog = [
        jsonEncode({
          'step_index': 0,
          'type': 'USER_INPUT',
          'status': 'DONE',
          'content': '<USER_REQUEST>\nRun agy check\n</USER_REQUEST>',
        }),
        jsonEncode({
          'step_index': 1,
          'type': 'PLANNER_RESPONSE',
          'status': 'DONE',
          'content': 'All **good**.',
          'tool_calls': [
            {
              'name': 'run_command',
              'args': {'CommandLine': '"echo ok"', 'toolSummary': '"Echo check"'},
            },
          ],
        }),
        jsonEncode({
          'step_index': 2,
          'type': 'GENERIC',
          'status': 'DONE',
          'exit_code': 0,
          'content': 'Created At: t\nCompleted At: t\nok',
        }),
      ];
      await open(tester, agent: agent, status: 'blocked');
      client.chatExec = (argv) async => (
            code: 0,
            out: 'chat c1 1 ${agyLog.length} x reset\n${agyLog.map((l) => '$l\n').join()}',
            err: '',
            truncated: false,
          );
      // Recreate the feed with the Antigravity exec mock by toggling view.
      await tapMoreItem(tester, 'Show terminal');
      await tapMoreItem(tester, 'Show as chat');
      await tester.pump();

      expect(find.byType(ChatView), findsOneWidget);
      expect(find.text('Run agy check'), findsOneWidget);
      expect(find.text(r'$ echo ok'), findsOneWidget);
      expect(find.text('Echo check'), findsOneWidget);
      expect(shown(tester), contains('All good.'));
      expect(find.text('Antigravity needs you'), findsOneWidget);
      await close(tester);
    });
  }

  testWidgets('My words are in a bubble; replies are on the background, with their tags', (tester) async {
    String? url;
    await open(tester);
    client.onOpenUrl = (u) async => url = u;
    final scheme = Theme.of(tester.element(find.byType(ChatView))).colorScheme;
    Iterable<Object?> decorations(Finder f) => tester
        .widgetList<Container>(find.ancestor(of: f, matching: find.byType(Container)))
        .map((c) => (c.decoration as BoxDecoration?)?.color);
    expect(decorations(find.text('Run the tests')), contains(scheme.primaryContainer));
    expect(decorations(find.byType(ChatMarkdown)), isNot(contains(scheme.primaryContainer)));
    final text = shown(tester);
    expect(text, contains('They pass. See docs and <Widget>.'));
    expect(text, contains('<div>'));
    expect(text, contains('</div>'));
    await tester.tapOnText(find.textRange.ofSubstring('docs'));
    expect(url, 'https://herdr.dev');
    await close(tester);
  });

  testWidgets('A command opens to all of it and its output, copies either, and collapses below', (tester) async {
    await open(tester);
    expect(find.text(r'$ flutter test'), findsOneWidget);
    expect(find.text('All 127 passed'), findsNothing);
    await tester.tap(find.text(r'$ flutter test'));
    await tester.pump();
    expect(find.text('All 127 passed'), findsOneWidget);
    expect(find.text('Command'), findsOneWidget);
    expect(find.text('Output'), findsOneWidget);
    var copied = '';
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String;
      return null;
    });
    await tester.tap(find.byTooltip('Copy command'));
    await tester.pump();
    expect(copied, 'flutter test');
    await tester.tap(find.byTooltip('Copy output'));
    await tester.pump();
    expect(copied, 'All 127 passed');
    await tester.tap(find.text('Collapse'));
    await tester.pump();
    expect(find.text('All 127 passed'), findsNothing);
    expect(find.text(r'$ flutter test'), findsOneWidget);
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null);
    await close(tester);
  });

  testWidgets('Thoughts and system messages collapse from both the header and the bottom button', (tester) async {
    final agyLog = [
      jsonEncode({
        'step_index': 0,
        'type': 'USER_INPUT',
        'status': 'DONE',
        'content': '<USER_REQUEST>\nCheck notes\n</USER_REQUEST>',
      }),
      jsonEncode({
        'step_index': 1,
        'type': 'PLANNER_RESPONSE',
        'status': 'DONE',
        'thinking': 'Considering the options carefully.',
        'content': 'Done.',
      }),
      jsonEncode({
        'step_index': 2,
        'type': 'SYSTEM_MESSAGE',
        'status': 'DONE',
        'content': '<SYSTEM_MESSAGE>\nBackground update finished.\n</SYSTEM_MESSAGE>',
      }),
    ];
    await open(tester, agent: 'antigravity');
    client.chatExec = (argv) async => (
          code: 0,
          out: 'chat c1 1 ${agyLog.length} x reset\n${agyLog.map((l) => '$l\n').join()}',
          err: '',
          truncated: false,
        );
    await tapMoreItem(tester, 'Show terminal');
    await tapMoreItem(tester, 'Show as chat');
    await tester.pump();

    expect(find.text('Thought'), findsOneWidget);
    expect(find.text('System message'), findsOneWidget);
    expect(find.text('Considering the options carefully.'), findsNothing);
    expect(find.text('Background update finished.'), findsNothing);
    expect(find.text('Collapse'), findsNothing);

    await tester.tap(find.text('Thought'));
    await tester.pump();
    expect(find.text('Considering the options carefully.'), findsOneWidget);
    expect(find.text('Collapse'), findsOneWidget);
    await tester.tap(find.text('Collapse'));
    await tester.pump();
    expect(find.text('Considering the options carefully.'), findsNothing);
    expect(find.text('Collapse'), findsNothing);

    await tester.tap(find.text('Thought'));
    await tester.pump();
    expect(find.text('Considering the options carefully.'), findsOneWidget);
    await tester.tap(find.text('Thought'));
    await tester.pump();
    expect(find.text('Considering the options carefully.'), findsNothing);

    await tester.tap(find.text('System message'));
    await tester.pump();
    expect(find.text('Background update finished.'), findsOneWidget);
    expect(find.text('Collapse'), findsOneWidget);
    await tester.tap(find.text('Collapse'));
    await tester.pump();
    expect(find.text('Background update finished.'), findsNothing);
    expect(find.text('Collapse'), findsNothing);

    await close(tester);
  });

  testWidgets('A sent message is on its way until the transcript has it', (tester) async {
    await open(tester);
    await tester.enterText(find.byType(TextField), 'Now lint');
    await tester.pump();
    await tester.tap(find.byTooltip('Send'));
    await tester.pump();
    expect(sent, ['Now lint']);
    expect(find.text('Sent'), findsOneWidget);
    log.add(user('u2', 'Now lint'));
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();
    expect(find.text('Sent'), findsNothing);
    expect(find.text('Now lint'), findsOneWidget);
    await close(tester);
  });

  testWidgets('Attached files show above the box, and go after its text', (tester) async {
    final c = UploadClient();
    await open(tester, on: c);
    c.share('shot.png', png);
    await tester.pump();
    await tester.pump();
    expect(find.byType(AttachmentPreviews), findsOneWidget);
    expect(find.byTooltip('Remove shot.png'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'Look');
    await tester.pump();
    c.last.complete('/f/shot.png');
    await tester.pump();
    await tester.pump();
    c.share('notes.txt', utf8.encode('first\nsecond'));
    c.last.complete('/f/notes.txt');
    await tester.pump();
    await tester.pump();
    expect(find.text('notes.txt'), findsOneWidget);
    expect(find.text('12 B'), findsOneWidget);
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, 'Look'); // no paths in the box
    expect(TerminalScreen.hasDraft('p1', m), isTrue);
    await tester.tap(find.byTooltip('Send'));
    await tester.pump();
    expect(sent, ['Look @/f/shot.png @/f/notes.txt ']);
    expect(find.byType(AttachmentPreviews), findsNothing);
    expect(TerminalScreen.hasDraft('p1', m), isFalse);
    await close(tester);
  });

  testWidgets('An attached file opens, goes alone, and can be taken out', (tester) async {
    final c = UploadClient();
    await open(tester, on: c);
    c.share('notes.txt', utf8.encode('first\nsecond'));
    c.last.complete('/f/notes.txt');
    await tester.pump();
    await tester.pump();
    await tester.tap(find.text('notes.txt'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('second'), findsOneWidget);
    Navigator.of(tester.element(find.text('second'))).pop();
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.tap(find.byTooltip('Remove notes.txt'));
    await tester.pump();
    expect(find.byType(AttachmentPreviews), findsNothing);
    c.share('shot.png', png);
    c.last.complete('/f/shot.png');
    await tester.pump();
    await tester.pump();
    await tester.tap(find.byTooltip('Send'));
    await tester.pump();
    expect(sent, ['@/f/shot.png ']);
    await close(tester);
  });

  testWidgets('A file that fails to upload leaves the box', (tester) async {
    final c = UploadClient();
    await open(tester, on: c);
    c.share('shot.png', png);
    await tester.pump();
    c.last.complete(null);
    await tester.pump();
    await tester.pump();
    expect(find.byType(AttachmentPreviews), findsNothing);
    expect(TerminalScreen.hasDraft('p1', m), isFalse);
    await close(tester);
  });

  testWidgets('Multiple files upload in parallel and send in order', (tester) async {
    final c = UploadClient();
    await open(tester, on: c);
    final first = c.share('first.png', png);
    await tester.pump();
    final second = c.share('second.txt', utf8.encode('hello'));
    await tester.pump();

    expect(find.byType(AttachmentPreviews), findsOneWidget);
    expect(find.byTooltip('Remove first.png'), findsOneWidget);
    expect(find.byTooltip('Remove second.txt'), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'Check both');
    await tester.pump();
    // Both still uploading: the message leaves the box and waits for them, with their names.
    await tester.tap(find.byTooltip('Send'));
    await tester.pump();
    expect(sent, isEmpty);
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, isEmpty);
    expect(find.text('Sending…'), findsOneWidget);
    expect(find.text('second.txt'), findsOneWidget);
    expect(find.textContaining('outbox'), findsNothing);

    second.complete('/f/second.txt');
    await tester.pump();
    await tester.pump();
    expect(sent, isEmpty);

    first.complete('/f/first.png');
    for (var i = 0; i < 4; i++) {
      await tester.pump();
    }
    expect(sent, ['Check both @/f/first.png @/f/second.txt ']);
    expect(find.byType(AttachmentPreviews), findsNothing);
    await close(tester);
  });

  testWidgets('A message written without a connection waits for it, in order, and can be taken back', (tester) async {
    await open(tester);
    Future<void> write(String text) async {
      await tester.enterText(find.byType(TextField), text);
      await tester.pump();
      await tester.tap(find.byTooltip('Send'));
      await tester.pump();
    }

    client.setConnectedForTesting(m, false);
    await tester.pump();
    for (final t in ['One', 'Two', 'Three']) {
      await write(t);
    }
    expect(sent, isEmpty);
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, isEmpty);
    expect(find.text('Waiting for a connection'), findsNWidgets(3));
    await tester.tap(find.text('Dismiss').at(1));
    await tester.pump();
    await write('/compact'); // its menu is the terminal's
    expect(find.text('Commands need a connection'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '');

    client.setConnectedForTesting(m, true);
    client.setSnapshotForTesting(snap());
    for (var i = 0; i < 4; i++) {
      await tester.pump();
    }
    expect(sent, ['One', 'Three']);
    expect(find.text('Sent'), findsNWidgets(2));
    await close(tester);
  });

  testWidgets('A message lost on the way is tried again by itself, with no error', (tester) async {
    await open(tester);
    var tries = 0;
    client.chatSend = (text) async {
      if (++tries < 3) throw HcError('unavailable', 'Connection lost');
      sent.add(text);
    };
    await tester.enterText(find.byType(TextField), 'Again');
    await tester.pump();
    await tester.tap(find.byTooltip('Send'));
    await tester.pump();
    await tester.pump();
    expect(find.text('Sending…'), findsOneWidget);
    expect(find.text('Send again'), findsNothing);
    await tester.pump(const Duration(seconds: 4));
    await tester.pump(const Duration(seconds: 4));
    expect(sent, ['Again']);
    expect(tries, 3);
    await close(tester);
  });

  testWidgets('Multiple file uploads run sequentially and a pending upload can be dismissed', (tester) async {
    final c = UploadClient();
    await open(tester, on: c);
    final first = c.share('first.png', png);
    await tester.pump();
    final second = c.share('second.txt', utf8.encode('hello'));
    await tester.pump();

    expect(c.startedUploads, ['first.png']);

    await tester.enterText(find.byType(TextField), 'Two files');
    await tester.pump();
    await tester.tap(find.byTooltip('Send'));
    await tester.pump();

    expect(find.text('Sending…'), findsOneWidget);
    expect(find.text('Dismiss'), findsOneWidget);

    await tester.tap(find.text('Dismiss'));
    await tester.pump();
    expect(find.text('Two files'), findsNothing);
    expect(find.text('Sending…'), findsNothing);

    first.complete('/f/first.png');
    await tester.pump();
    await tester.pump();
    // Second was dropped when the pending message was dismissed, so it never starts uploading.
    expect(c.startedUploads, ['first.png']);
    expect(sent, isEmpty);
    second.complete('/f/second.txt');
    await tester.pump();
    await close(tester);
  });

  testWidgets('Repeated unavailable hand-over errors stop retrying after 6 tries', (tester) async {
    await open(tester);
    var tries = 0;
    client.chatSend = (text) async {
      tries++;
      throw HcError('unavailable', 'Connection lost');
    };
    await tester.enterText(find.byType(TextField), 'Stuck');
    await tester.pump();
    await tester.tap(find.byTooltip('Send'));
    await tester.pump();
    await tester.pump();
    expect(tries, 1);
    expect(find.text('Sending…'), findsOneWidget);
    expect(find.text('Send again'), findsNothing);

    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(seconds: 4));
    }
    expect(tries, 6);
    expect(find.textContaining('Not sent: no answer from'), findsOneWidget);
    expect(find.text('Send again'), findsOneWidget);
    expect(find.text('Dismiss'), findsOneWidget);
    await close(tester);
  });

  testWidgets('Partial failure during parallel upload keeps the succeeded file', (tester) async {
    final c = UploadClient();
    await open(tester, on: c);
    final bad = c.share('bad.png', png);
    await tester.pump();
    final good = c.share('good.txt', utf8.encode('ok'));
    await tester.pump();

    bad.complete(null);
    await tester.pump();
    await tester.pump();
    expect(find.byTooltip('Remove bad.png'), findsNothing);
    expect(find.byTooltip('Remove good.txt'), findsOneWidget);

    good.complete('/f/good.txt');
    await tester.pump();
    await tester.pump();
    await tester.tap(find.byTooltip('Send'));
    await tester.pump();
    expect(sent, ['@/f/good.txt ']);
    expect(find.byType(AttachmentPreviews), findsNothing);
    await close(tester);
  });

  testWidgets('One that was refused says so, and keeps its words', (tester) async {
    await open(tester);
    client.chatSend = (_) async => throw HcError('blocked', 'blocked');
    await tester.enterText(find.byType(TextField), 'yes');
    await tester.pump();
    await tester.tap(find.byTooltip('Send'));
    await tester.pump();
    await tester.pump();
    expect(find.textContaining('Not sent: the agent is waiting'), findsOneWidget);
    expect(find.text('Send again'), findsOneWidget);
    expect(find.text('yes'), findsOneWidget);
    await close(tester);
  });

  testWidgets('While it needs me nothing can be sent from the chat', (tester) async {
    await open(tester, status: 'blocked');
    expect(find.text('Claude needs you'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'y');
    await tester.pump();
    await tester.tap(find.byTooltip('Send'), warnIfMissed: false);
    await tester.pump();
    expect(sent, isEmpty);
    await tester.tap(find.text('Answer'));
    await tester.pump();
    expect(find.byType(ChatView), findsNothing);
    await close(tester);
  });

  testWidgets('A slash command goes to the terminal', (tester) async {
    await open(tester);
    await tester.enterText(find.byType(TextField), '/model');
    await tester.pump();
    await tester.tap(find.byTooltip('Send'));
    await tester.pump(const Duration(milliseconds: 200));
    expect(sent, ['/model']); // by herdr-core, as the terminal is only now attaching
    expect(find.byType(ChatView), findsNothing);
    await close(tester);
  });

  testWidgets('A chat attaches its terminal only for its own view or a question', (tester) async {
    final on = AttachClient();
    await open(tester, on: on);
    await tester.pump(const Duration(seconds: 3));
    expect(find.byType(ChatView), findsOneWidget);
    expect(on.attaches, 0);
    expect(find.text('Reconnecting…'), findsNothing);

    await tapMoreItem(tester, 'Show terminal');
    await tester.pump(const Duration(milliseconds: 100));
    expect(on.attaches, greaterThan(0));
    await tapMoreItem(tester, 'Show as chat');
    await tester.pump(const Duration(seconds: 2));
    final before = on.attaches;
    await tester.pump(const Duration(seconds: 20));
    expect(on.attaches, before, reason: 'let go with its view');
    expect(find.text('Reconnecting…'), findsNothing);

    log.add(jsonEncode({
      'type': 'assistant', 'uuid': 'a9', 'message': {
        'id': 'a9',
        'content': [
          {
            'type': 'tool_use', 'id': 'q9', 'name': 'AskUserQuestion',
            'input': {
              'questions': [
                {'header': 'Target', 'question': 'Which target?', 'options': [{'label': 'Android'}, {'label': 'Linux'}]}
              ]
            }
          }
        ]
      }
    }));
    client.setSnapshotForTesting(snap(status: 'blocked'));
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();
    expect(find.text('Which target?'), findsOneWidget);
    expect(find.byType(ChatView), findsOneWidget);
    expect(on.attaches, greaterThan(before));
    await close(tester);
  });

  testWidgets('Without a transcript it says why and offers the terminal', (tester) async {
    await open(tester, chat: false);
    client.chatExec = (_) async => (code: 0, out: 'none session\n', err: '', truncated: false);
    await tapMoreItem(tester, 'Show as chat');
    await tester.pump();
    expect(find.text("Can't show this chat"), findsOneWidget);
    await tester.tap(find.text('Open terminal'));
    await tester.pump();
    expect(find.byType(ChatView), findsNothing);
    await close(tester);
  });

  testWidgets('An empty transcript shows New conversation', (tester) async {
    await open(tester, chat: false);
    client.chatExec = (_) async => (code: 0, out: 'none transcript\n', err: '', truncated: false);
    await tapMoreItem(tester, 'Show as chat');
    await tester.pump();
    expect(find.text('New conversation'), findsOneWidget);
    final agentIconFinder = find.descendant(of: find.byType(ChatView), matching: find.byType(AgentIcon));
    expect(agentIconFinder, findsOneWidget);
    final agentIcon = tester.widget<AgentIcon>(agentIconFinder);
    expect(agentIcon.name, 'Claude');
    expect(agentIcon.size, 48);
    expect(find.text('Open terminal'), findsNothing);
    expect(find.descendant(of: find.byType(ChatView), matching: find.byIcon(Icons.forum_outlined)), findsNothing);
    await close(tester);
  });

  testWidgets('Scrolled back, what is being read stays put when more arrives', (tester) async {
    await open(tester);
    log.addAll([for (var i = 0; i < 40; i++) said('b$i', 'Line $i')]);
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();
    await tester.drag(find.descendant(of: find.byType(ChatView), matching: find.byType(CustomScrollView)), const Offset(0, 500));
    await tester.pump();
    final line = find.textContaining('Line 2', findRichText: true).first;
    final at = tester.getTopLeft(line);
    log.addAll([for (var i = 40; i < 45; i++) said('b$i', 'Line $i')]);
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();
    expect(tester.getTopLeft(line), at);
    expect(find.text('5 new'), findsOneWidget);
    await tester.tap(find.text('5 new'));
    await tester.pump();
    expect(find.textContaining('Line 44', findRichText: true), findsWidgets);
    await close(tester);
  });

  testWidgets('A lost connection shows over the chat', (tester) async {
    await open(tester);
    client.setConnectedForTesting(m, false);
    await tester.pump(const Duration(seconds: 2));
    expect(find.text('Reconnecting…'), findsWidgets);
    expect(find.descendant(of: find.byType(ChatView), matching: find.text('Reconnecting…')), findsOneWidget);
    expect(find.text('Run the tests'), findsOneWidget); // what was read stays
    await close(tester);
  });

  testWidgets('A message that failed is still there after a look at the terminal', (tester) async {
    await open(tester);
    client.chatSend = (_) async => throw HcError('blocked', 'blocked');
    await tester.enterText(find.byType(TextField), 'keep me');
    await tester.pump();
    await tester.tap(find.byTooltip('Send'));
    await tester.pump();
    await tapMoreItem(tester, 'Show terminal');
    expect(find.text('keep me'), findsNothing);
    await tapMoreItem(tester, 'Show as chat');
    await tester.pump();
    expect(find.text('keep me'), findsOneWidget);
    expect(find.text('Send again'), findsOneWidget);
    await close(tester);
  });

  testWidgets('My words are as large as the replies', (tester) async {
    await open(tester);
    double size(String text) => tester
        .widgetList<RichText>(find.byType(RichText))
        .firstWhere((t) => t.text.toPlainText().contains(text))
        .text
        .style!
        .fontSize!;
    expect(size('Run the tests'), Theme.of(tester.element(find.byType(ChatView))).textTheme.bodyLarge!.fontSize);
    await close(tester);
  });

  testWidgets('Answering visits the terminal; the chat is back with the agent', (tester) async {
    await open(tester, status: 'blocked');
    await tester.tap(find.text('Answer'));
    await tester.pump();
    expect(find.byType(ChatView), findsNothing);
    expect(client.isChat(m, 'p1'), isTrue); // still its view
    await tapMoreItem(tester, 'Show as chat');
    expect(find.byType(ChatView), findsOneWidget);
    await close(tester);
  });

  testWidgets('Settings picks the default view, over those switched by hand', (tester) async {
    await open(tester);
    expect(client.isChat(m, 'p1'), isTrue);
    client.setChat(m, 'p1', false);
    expect(client.isChat(m, 'p1'), isFalse);
    await close(tester);
    await tester.pumpWidget(MaterialApp(home: SettingsScreen(client: client)));
    expect(find.text('Default view'), findsNothing); // it's a page of the menu
    await tester.tap(find.text('Chat'));
    await tester.pumpAndSettle();
    await tester.tap(find.descendant(of: find.byType(SegmentedButton<bool>), matching: find.text('Terminal')));
    await tester.pump();
    expect(client.chatByDefault, isFalse);
    await tester.tap(find.descendant(of: find.byType(SegmentedButton<bool>), matching: find.text('Chat')));
    await tester.pump();
    expect(client.isChat(m, 'p1'), isTrue);
    final p = await SharedPreferences.getInstance();
    expect(p.getBool('chat_by_default'), isTrue);
  });

  testWidgets('Back leaves a settings page for the menu', (tester) async {
    await tester.binding.setSurfaceSize(const Size(800, 1000)); // tall enough for the whole menu
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(MaterialApp(home: SettingsScreen(client: HerdrClientService())));
    for (final page in ['Appearance', 'Notifications', 'Chat', 'Terminal', 'Message bar']) {
      await tester.tap(find.text(page));
      await tester.pumpAndSettle();
      expect(find.text("What's new"), findsNothing, reason: page);
      page.length.isEven ? await tester.tap(find.byType(BackButton)) : await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text("What's new"), findsOneWidget, reason: page);
    }
  });

  testWidgets('The chat shows what its settings say, and folded commands are all there', (tester) async {
    await open(tester);
    log.addAll([
      jsonEncode({'type': 'assistant', 'uuid': 't1', 'message': {'id': 't1', 'content': [{'type': 'thinking', 'thinking': 'hm'}]}}),
      for (final n in [1, 2, 3])
        jsonEncode({'type': 'assistant', 'uuid': 'k$n', 'message': {
          'id': 'k$n', 'content': [{'type': 'tool_use', 'id': 'k$n', 'name': 'Bash', 'input': {'command': 'step $n'}}]
        }}),
      jsonEncode({'type': 'user', 'uuid': 'kr', 'message': {'content': [{'type': 'tool_result', 'tool_use_id': 'k2', 'content': 'no', 'is_error': true}]}}),
    ]);
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();
    expect(find.text('Thought'), findsOneWidget);
    expect(find.text(r'$ step 2'), findsNothing);
    expect(find.text('3 commands'), findsOneWidget);
    expect(find.text('1 failed'), findsOneWidget);
    client.setChatOptions(thinking: false);
    await tester.pump();
    expect(find.text('Thought'), findsNothing);
    await tester.tap(find.text('3 commands'));
    await tester.pump();
    for (final n in [1, 2, 3]) {
      expect(find.text('\$ step $n'), findsOneWidget);
    }
    // Show terminal is always available inside the ⋮ menu.
    await tapMoreItem(tester, 'Show terminal');
    expect(find.byType(ChatView), findsNothing);
    await tapMoreItem(tester, 'Show as chat');
    expect(find.byType(ChatView), findsOneWidget);
    await close(tester);
  });

  testWidgets('Shells still running show, whether or not its turn is over', (tester) async {
    await open(tester);
    Map terminal(Map status, Map? records) => {
          'address': 'p1', 'state': 'live', 'status': {'app': 'claude', ...status}, 'records': records,
          'foreground': {'pid': 7, 'name': 'claude', 'cwd': '/x'}, 'cwd': '/x'
        };
    Future<void> become(Map status, Map? records) async {
      client.resetForTesting(m, [terminal(status, records)]);
      client.selectPane('p1');
      await tester.pump();
      await tester.pump();
    }

    await become({'state': 'idle'}, {'b1': {'state': 'working', 'title': 'Wait for the build'}});
    expect(find.text('Running in the background'), findsOneWidget);
    expect(find.text('Wait for the build'), findsOneWidget);
    expect(find.descendant(of: find.byType(StatusGlyph), matching: find.byType(CircularProgressIndicator)),
        findsOneWidget);
    expect(find.text('Working…'), findsNothing);
    await become({'state': 'working', 'msg': '2 shells still running'}, null);
    expect(find.text('2 shells still running'), findsOneWidget);
    await become({'state': 'idle'}, {'b1': {'state': 'done', 'title': 'Wait for the build'}});
    expect(find.text('Running in the background'), findsNothing);
    await close(tester);
  });

  /// Twelve questions, each with an answer of its own length and a command.
  Future<void> talk(WidgetTester tester) async {
    await open(tester);
    for (var i = 0; i < 12; i++) {
      log.addAll([user('q$i', 'Question $i.'), said('s$i', List.filled(3 + i * 7 % 40, 'Answer to $i').join('\n\n'))]);
    }
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();
    await tester.pump();
  }

  final rail = find.byKey(const ValueKey('message marks'));
  double top(WidgetTester tester) => tester.getTopLeft(find.byType(ChatView)).dy;

  testWidgets('A mark jumps exactly to my message, far or near, and back', (tester) async {
    await talk(tester);
    final area = tester.getRect(rail);
    Offset mark(int i) => Offset(area.center.dx, area.top + 16 + (area.height - 32) * (i + 0.5) / 13);
    // The first conversation read has one more message of mine.
    for (final i in [0, 7, 2, 9, 1]) {
      await tester.tapAt(mark(i));
      await tester.pump();
      await tester.pump();
      await tester.pump();
      final text = i == 0 ? find.text('Run the tests') : find.text('Question ${i - 1}.');
      expect(text, findsOneWidget, reason: '$i');
      expect(tester.getTopLeft(text).dy - top(tester), inInclusiveRange(0, 80), reason: '$i');
    }
    // On to the end by hand, where it's the latest again.
    for (var i = 0; i < 60 && find.byTooltip('To the latest').evaluate().isNotEmpty; i++) {
      await tester.drag(find.descendant(of: find.byType(ChatView), matching: find.byType(CustomScrollView)), const Offset(0, -500));
      await tester.pump();
      await tester.pump();
    }
    expect(find.byTooltip('To the latest'), findsNothing);
    expect(find.textContaining('Answer to 11', findRichText: true), findsWidgets);
    await close(tester);
  });

  testWidgets('Sliding along the marks shows each message, and lets go on one', (tester) async {
    await talk(tester);
    final area = tester.getRect(rail);
    Offset mark(int i) => Offset(area.center.dx, area.top + 16 + (area.height - 32) * (i + 0.5) / 13);
    final finger = await tester.startGesture(mark(10));
    await finger.moveTo(mark(7));
    await tester.pump();
    await finger.moveTo(mark(4));
    await tester.pump();
    expect(find.text('Question 3.'), findsOneWidget); // its preview
    await finger.up();
    await tester.pump();
    await tester.pump();
    await tester.pump();
    expect(find.text('Question 3.'), findsOneWidget);
    expect(tester.getTopLeft(find.text('Question 3.')).dy - top(tester), inInclusiveRange(0, 80));
    // What arrives meanwhile doesn't move it.
    final at = tester.getTopLeft(find.text('Question 3.'));
    log.add(said('late', 'More'));
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();
    expect(tester.getTopLeft(find.text('Question 3.')), at);
    expect(find.text('1 new'), findsOneWidget);
    await tester.tap(find.text('1 new'));
    await tester.pump();
    await tester.pump();
    expect(find.textContaining('More', findRichText: true), findsWidgets);
    await close(tester);
  });

  testWidgets('At the end of the chat the last mark is the current one', (tester) async {
    await talk(tester);
    // Short enough that the answer before it still fills the top of the screen.
    log.addAll([user('ok', 'Ok'), said('okay', 'Checking.')]);
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();
    await tester.pump();
    String? current() => tester
        .widgetList<Semantics>(find.descendant(of: find.byType(ChatView), matching: find.byType(Semantics)))
        .firstWhere((s) => s.properties.label == 'Your messages')
        .properties
        .value;
    expect(tester.getTopLeft(find.text('Ok')).dy - top(tester), greaterThan(80));
    expect(current(), '14 of 14');
    // Scrolled back, it's again the one the top of the screen belongs to.
    await tester.drag(find.descendant(of: find.byType(ChatView), matching: find.byType(CustomScrollView)), const Offset(0, 100));
    await tester.pump();
    await tester.pump();
    expect(current(), '13 of 14');
    await close(tester);
  });

  testWidgets('A chat that opens on several of my messages has its marks read out properly', (tester) async {
    await open(tester);
    log.add(user('u2', 'And again'));
    await tapMoreItem(tester, 'Show terminal');
    await tapMoreItem(tester, 'Show as chat'); // the first frame, before which one is on screen is known
    await tester.pump();
    await tester.pump();
    expect(rail, findsOneWidget);
    expect(tester.takeException(), isNull);
    await close(tester);
  });

  testWidgets('Only files read in a row are one row naming them; with others, they are counted', (tester) async {
    await open(tester);
    String use(String id, String name, Map input) => jsonEncode({
          'type': 'assistant', 'uuid': 'm$id', 'message': {'id': 'm$id', 'content': [{'type': 'tool_use', 'id': id, 'name': name, 'input': input}]}
        });
    log.addAll([
      use('f1', 'Read', {'file_path': '/x/one.dart'}),
      use('f2', 'Read', {'file_path': '/x/two.dart'}),
      use('f3', 'Read', {'file_path': '/x/two.dart', 'offset': 90}),
      said('then', 'Now the edit'),
      use('e1', 'Edit', {'file_path': '/x/one.dart'}),
      use('f4', 'Read', {'file_path': '/x/three.dart'}),
    ]);
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();
    expect(find.text('Read 2 files'), findsOneWidget);
    expect(find.text('one.dart, two.dart'), findsOneWidget);
    expect(find.text('2 commands'), findsOneWidget);
    await tester.ensureVisible(find.text('Read 2 files'));
    await tester.tap(find.text('Read 2 files'));
    await tester.pump();
    expect(find.text('/x/two.dart'), findsNWidgets(2));
    await close(tester);
  });

  testWidgets('A read that becomes one of several while scrolled back does not move the chat', (tester) async {
    await open(tester);
    String read(String id) => jsonEncode({
          'type': 'assistant', 'uuid': 'm$id', 'message': {'id': 'm$id', 'content': [{'type': 'tool_use', 'id': id, 'name': 'Read', 'input': {'file_path': '/x/$id.dart'}}]}
        });
    log.addAll([for (var i = 0; i < 30; i++) said('s$i', 'Line $i'), read('f1')]);
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();
    await tester.drag(find.descendant(of: find.byType(ChatView), matching: find.byType(CustomScrollView)), const Offset(0, 300));
    await tester.pump();
    await tester.pump();
    final line = find.textContaining('Line 20', findRichText: true).first;
    final at = tester.getTopLeft(line);
    log.addAll([read('f2'), said('end', 'Read them')]);
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();
    expect(tester.getTopLeft(line), at);
    expect(find.text('1 new'), findsOneWidget);
    await close(tester);
  });

  testWidgets('Hiding the message bar hides the terminal\'s only: the chat has nowhere else to type', (tester) async {
    await open(tester);
    client.setHideMessageTerminal(true);
    await tester.pump();
    await tester.enterText(find.byType(TextField), 'Still here');
    await tester.pump();
    await tester.tap(find.byTooltip('Send'));
    await tester.pump();
    expect(sent, ['Still here']);
    await tapMoreItem(tester, 'Show terminal');
    expect(find.byType(TextField), findsNothing);
    await tapMoreItem(tester, 'Show as chat');
    expect(find.byType(TextField), findsOneWidget);
    await close(tester);
  });

  testWidgets('Without a connection, what is written for a working agent waits its turn', (tester) async {
    await open(tester, status: 'working');
    expect(find.descendant(of: find.byType(AppBar), matching: find.byType(CircularProgressIndicator)), findsOneWidget);
    client.setConnectedForTesting(m, false);
    await tester.pump();
    expect(find.text("Not connected: it sends when it's back"), findsOneWidget);
    expect(find.descendant(of: find.byType(AppBar), matching: find.byType(CircularProgressIndicator)), findsNothing);
    await tester.enterText(find.byType(TextField), 'Later');
    await tester.pump();
    await tester.tap(find.byTooltip('Send'));
    await tester.pump();
    expect(sent, isEmpty);
    expect(find.text('Queued'), findsOneWidget);
    client.setConnectedForTesting(m, true);
    client.setSnapshotForTesting(snap(status: 'working'));
    await tester.pump();
    expect(sent, isEmpty);
    client.setSnapshotForTesting(snap());
    await tester.pump();
    await tester.pump();
    expect(sent, ['Later']);
    await close(tester);
  });

  testWidgets('No marks for one message, nor when switched off', (tester) async {
    await open(tester);
    expect(rail, findsNothing);
    log.add(user('u2', 'Again'));
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();
    expect(rail, findsOneWidget);
    client.setChatOptions(rail: false);
    await tester.pump();
    expect(rail, findsNothing);
    await close(tester);
  });

  testWidgets('With chat as the default, the top bar toggles chat and unified terminal bar', (tester) async {
    await open(tester);
    expect(find.byType(ChatView), findsOneWidget);
    expect(find.byTooltip('Control keys'), findsNothing);
    await tapMoreItem(tester, 'Show terminal');
    expect(find.byType(ChatView), findsNothing);
    expect(find.byType(KeyboardAccessoryBar), findsOneWidget);
    expect(find.byType(TextField), findsOneWidget);
    expect(find.byTooltip('Model'), findsNothing);
    expect(find.byTooltip('Usage and quotas'), findsNothing);
    expect(find.byTooltip('Message box'), findsNothing);
    await tapMoreItem(tester, 'Show as chat');
    await tester.pump();
    expect(find.byType(ChatView), findsOneWidget);
    expect(find.byType(KeyboardAccessoryBar), findsNothing);
    await close(tester);
  });

  testWidgets('Switching between chat and terminal keeps keyboard focus', (tester) async {
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    addTearDown(tester.view.resetViewInsets);
    await open(tester);
    final field = tester.widget<TextField>(find.byType(TextField));
    field.focusNode!.requestFocus();
    await tester.pump();
    expect(field.focusNode!.hasFocus, isTrue);

    await tapMoreItem(tester, 'Show terminal');
    expect(find.byType(ChatView), findsNothing);
    expect(find.byType(KeyboardAccessoryBar), findsOneWidget);
    expect(tester.widget<TextField>(find.byType(TextField)).focusNode!.hasFocus, isTrue);

    await tapMoreItem(tester, 'Show as chat');
    await tester.pump();
    expect(find.byType(ChatView), findsOneWidget);
    expect(tester.widget<TextField>(find.byType(TextField)).focusNode!.hasFocus, isTrue);
    await close(tester);
  });

  testWidgets('With the message bar hidden, the chat/terminal switch stays in the AppBar', (tester) async {
    await open(tester);
    client.setHideMessageTerminal(true);
    await tester.pump();
    await tapMoreItem(tester, 'Show terminal');
    expect(find.byType(ChatView), findsNothing);
    await tapMoreItem(tester, 'Show as chat');
    expect(find.byType(ChatView), findsOneWidget);
    await close(tester);
  });

  testWidgets('Sending while working queues with Send now and Dismiss; Dismiss removes it', (tester) async {
    await open(tester, status: 'working');
    await tester.enterText(find.byType(TextField), 'Follow up');
    await tester.pump();
    await tester.tap(find.byTooltip('Send'));
    await tester.pump();
    expect(sent, isEmpty);
    expect(find.text('Follow up'), findsOneWidget);
    expect(find.text('Queued'), findsOneWidget);
    expect(find.text('Send now'), findsNothing);
    expect(find.text('Edit'), findsNothing);
    expect(find.text('Dismiss'), findsNothing);
    await tester.tap(find.text('Queued'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text('Send now'), findsOneWidget);
    expect(find.text('Edit'), findsOneWidget);
    expect(find.text('Dismiss'), findsOneWidget);
    await tester.tap(find.text('Dismiss'));
    await tester.pump();
    expect(sent, isEmpty);
    expect(find.text('Follow up'), findsNothing);
    expect(find.text('Queued'), findsNothing);
    await close(tester);
  });

  testWidgets('Send now sends a queued message immediately and settles once in transcript', (tester) async {
    await open(tester, status: 'working');
    await tester.enterText(find.byType(TextField), 'Urgent');
    await tester.pump();
    await tester.tap(find.byTooltip('Send'));
    await tester.pump();
    expect(sent, isEmpty);
    await tester.tap(find.text('Queued'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    await tester.tap(find.text('Send now'));
    await tester.pump();
    await tester.pump();
    expect(sent, ['Urgent']);
    expect(find.text('Sent'), findsOneWidget);
    expect(find.text('Queued'), findsNothing);
    log.add(user('u2', 'Urgent'));
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();
    expect(find.text('Sent'), findsNothing);
    expect(find.text('Urgent'), findsOneWidget);
    await close(tester);
  });

  testWidgets('Queued messages auto-send FIFO when the agent finishes each turn', (tester) async {
    await open(tester, status: 'working');
    await tester.enterText(find.byType(TextField), 'First');
    await tester.pump();
    await tester.tap(find.byTooltip('Send'));
    await tester.pump();
    await tester.enterText(find.byType(TextField), 'Second');
    await tester.pump();
    await tester.tap(find.byTooltip('Send'));
    await tester.pump();
    expect(sent, isEmpty);
    expect(find.text('Queued · 2'), findsOneWidget);

    client.setSnapshotForTesting(snap(status: 'idle'));
    await tester.pump();
    await tester.pump();
    expect(sent, ['First']);
    expect(find.text('Sent'), findsOneWidget);
    expect(find.text('Queued'), findsOneWidget);

    client.setSnapshotForTesting(snap(status: 'working'));
    await tester.pump();
    expect(sent, ['First']);

    client.setSnapshotForTesting(snap(status: 'idle'));
    await tester.pump();
    await tester.pump();
    expect(sent, ['First', 'Second']);
    expect(find.text('Queued'), findsNothing);
    await close(tester);
  });

  testWidgets('A message of mine held has a menu to copy it or put it back in the box', (tester) async {
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String;
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    await open(tester);
    log.add(user('u2', 'Look @/f/notes.txt'));
    await tester.pump(const Duration(seconds: 2));
    await tester.pump();
    Future<void> hold(String text) async {
      await tester.longPress(find.text(text));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
    }

    await hold('Run the tests');
    expect(find.byType(AdaptiveTextSelectionToolbar), findsNothing); // its text isn't selected
    expect(tester.getTopLeft(find.text('Copy')).dy, greaterThan(tester.getBottomLeft(find.text('Run the tests')).dy));
    await tester.tap(find.text('Copy'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(copied, 'Run the tests');
    expect(find.text('Edit'), findsNothing);

    // After the draft, and with its files.
    await tester.enterText(find.byType(TextField), 'Draft');
    await hold('Look');
    await tester.tap(find.text('Edit'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    final box = tester.widget<TextField>(find.byType(TextField));
    expect(box.controller!.text, 'Draft\nLook @/f/notes.txt');
    expect(box.focusNode!.hasFocus, isTrue);
    expect(sent, isEmpty);
    await close(tester);
  });

  testWidgets('The menu of a message opens clear of the keyboard', (tester) async {
    await open(tester);
    log.add(user('u2', 'The last one'));
    await tester.pump(const Duration(seconds: 2));
    tester.view.viewInsets = FakeViewPadding(bottom: 250 * tester.view.devicePixelRatio);
    addTearDown(tester.view.resetViewInsets);
    await tester.pump();
    await tester.pump();
    await tester.longPress(find.text('The last one'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    final bottom = tester.view.physicalSize.height / tester.view.devicePixelRatio - 250;
    expect(tester.getBottomLeft(find.text('Edit')).dy, lessThan(bottom));
    await close(tester);
  });

  testWidgets('Queued message shows Edit in docked tray and Edit moves it back into composer', (tester) async {
    await open(tester, status: 'working');
    await tester.enterText(find.byType(TextField), 'Check the edge case');
    await tester.pump();
    await tester.tap(find.byTooltip('Send'));
    await tester.pump();
    expect(find.text('Queued'), findsOneWidget);
    expect(find.text('Edit'), findsNothing);
    expect(find.descendant(of: find.byType(ChatView), matching: find.text('Check the edge case')), findsNothing);
    await tester.tap(find.text('Queued'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text('Edit'), findsOneWidget);
    await tester.tap(find.text('Edit'));
    await tester.pump();
    expect(find.text('Queued'), findsNothing);
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, 'Check the edge case');
    await close(tester);
  });

  testWidgets('Transitioning from working to blocked does not auto-send and disables Send now', (tester) async {
    await open(tester, status: 'working');
    await tester.enterText(find.byType(TextField), 'Later');
    await tester.pump();
    await tester.tap(find.byTooltip('Send'));
    await tester.pump();
    expect(sent, isEmpty);

    client.setSnapshotForTesting(snap(status: 'blocked'));
    await tester.pump();
    await tester.pump();
    expect(sent, isEmpty);
    expect(find.text('Queued'), findsOneWidget);
    await tester.tap(find.text('Queued'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    final sendNow = tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Send now'));
    expect(sendNow.onPressed, isNull);
    await close(tester);
  });

  testWidgets('/new and /clear stay in chat, show progress, and transition to New conversation', (tester) async {
    for (final cmd in ['/new', '/clear']) {
      await open(tester, chat: false);
      var empty = false;
      client.chatExec = (argv) async => empty
          ? (code: 0, out: 'none transcript\n', err: '', truncated: false)
          : (code: 0, out: 'chat s1 1 ${log.length} x reset\n${log.map((l) => '$l\n').join()}', err: '', truncated: false);
      await tapMoreItem(tester, 'Show as chat');
      await tester.pump();
      final hold = Completer<void>();
      client.chatSend = (text) async {
        sent.add(text);
        await hold.future;
      };
      await tester.enterText(find.byType(TextField), cmd);
      await tester.pump();
      await tester.tap(find.byTooltip('Send'));
      await tester.pump();
      expect(find.byType(ChatView), findsOneWidget);
      expect(find.text('Starting new conversation…'), findsOneWidget);
      expect(find.text('Sending…'), findsNothing);
      expect(sent, [cmd]);

      empty = true;
      hold.complete();
      await tester.pump();
      await tester.pump();
      expect(find.text('New conversation'), findsOneWidget);
      expect(find.text('Starting new conversation…'), findsNothing);
      await close(tester);
    }
  });

  testWidgets('/new <prompt> stays in chat, shows prompt as Sending, and settles in new session', (tester) async {
    await open(tester, chat: false);
    final newLog = [user('n1', 'fix tests')];
    var switched = false;
    client.chatSend = (text) async {
      sent.add(text);
      switched = true;
    };
    client.chatExec = (argv) async {
      if (!switched) {
        return (code: 0, out: 'chat s1 1 ${log.length} x reset\n${log.map((l) => '$l\n').join()}', err: '', truncated: false);
      }
      return (code: 0, out: 'chat s2 1 ${newLog.length} y reset\n${newLog.map((l) => '$l\n').join()}', err: '', truncated: false);
    };
    await tapMoreItem(tester, 'Show as chat');
    await tester.pump();
    await tester.enterText(find.byType(TextField), '/new fix tests');
    await tester.pump();
    await tester.tap(find.byTooltip('Send'));
    await tester.pump();
    expect(find.byType(ChatView), findsOneWidget);
    expect(sent, ['/new fix tests']);
    expect(find.text('fix tests'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump();
    expect(find.text('Sending…'), findsNothing);
    expect(find.text('fix tests'), findsOneWidget);
    await close(tester);
  });

  testWidgets('/new waits for queued messages to be sent or dismissed', (tester) async {
    await open(tester, status: 'working');
    await tester.enterText(find.byType(TextField), 'Later');
    await tester.pump();
    await tester.tap(find.byTooltip('Send'));
    await tester.pump();
    for (final cmd in ['/new', '/clear', '/new fix it']) {
      await tester.enterText(find.byType(TextField), cmd);
      await tester.pump();
      await tester.tap(find.byTooltip('Send'));
      await tester.pump();
      expect(sent, isEmpty);
      expect(find.text('Later'), findsOneWidget);
      expect(find.text('Send or dismiss the messages still waiting first'), findsWidgets);
      expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, cmd); // left to send after
    }
    await tester.tap(find.text('Queued'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    await tester.tap(find.text('Dismiss'));
    await tester.pump();
    ScaffoldMessenger.of(tester.element(find.byType(Scaffold))).clearSnackBars();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.tap(find.byTooltip('Send'));
    await tester.pump();
    expect(sent, ['/new fix it']);
    await close(tester);
  });

  testWidgets('A failed /new <prompt> is sent again whole', (tester) async {
    await open(tester);
    client.chatSend = (_) async => throw HcError('blocked', 'blocked');
    await tester.enterText(find.byType(TextField), '/new fix it');
    await tester.pump();
    await tester.tap(find.byTooltip('Send'));
    await tester.pump();
    await tester.pump();
    client.chatSend = (text) async => sent.add(text);
    await tester.tap(find.text('Send again'));
    await tester.pump();
    expect(sent, ['/new fix it']);
    await close(tester);
  });

  testWidgets('If /new fails, resetting clears and onError is called', (tester) async {
    await open(tester);
    String? reported;
    client.onError = (e) => reported = e;
    client.chatSend = (_) async => throw HcError('blocked', 'blocked');
    await tester.enterText(find.byType(TextField), '/new');
    await tester.pump();
    await tester.tap(find.byTooltip('Send'));
    await tester.pump();
    await tester.pump();
    expect(find.byType(ChatView), findsOneWidget);
    expect(find.text('Starting new conversation…'), findsNothing);
    expect(reported, contains('Not sent: the agent is waiting'));
    await close(tester);
  });

  testWidgets('Scrolled-back hold state clears when transcript resets to empty', (tester) async {
    await open(tester, chat: false);
    var empty = false;
    client.chatExec = (argv) async {
      if (empty) return (code: 0, out: 'none transcript\n', err: '', truncated: false);
      final have = int.parse(argv[6]);
      final more = argv[5] == 's1' ? log.sublist(have) : log;
      final first = argv[5] == 's1' ? have + 1 : 1;
      return (
        code: 0,
        out: 'chat s1 $first ${log.length} x ${argv[5] == 's1' ? 'more' : 'reset'}\n${more.map((l) => '$l\n').join()}',
        err: '',
        truncated: false
      );
    };
    await tapMoreItem(tester, 'Show as chat');
    await tester.pump();
    log.addAll([for (var i = 0; i < 40; i++) said('b$i', 'Line $i')]);
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();
    await tester.drag(find.descendant(of: find.byType(ChatView), matching: find.byType(CustomScrollView)), const Offset(0, 500));
    await tester.pump();
    log.add(said('b40', 'Line 40'));
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();
    expect(find.text('1 new'), findsOneWidget);

    empty = true;
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();
    expect(find.text('New conversation'), findsOneWidget);
    expect(find.text('1 new'), findsNothing);
    await close(tester);
  });

  testWidgets('Codex agent opens in ChatView and renders its transcript', (tester) async {
    await open(tester, agent: 'codex');
    final codexLog = [
      jsonEncode({
        'type': 'response_item',
        'payload': {
          'type': 'message',
          'role': 'user',
          'content': [{'type': 'input_text', 'text': 'Hello Codex'}]
        }
      }),
      jsonEncode({
        'type': 'response_item',
        'payload': {
          'type': 'message',
          'role': 'assistant',
          'content': [{'type': 'output_text', 'text': 'Hi from Codex!'}]
        }
      }),
    ];
    client.chatExec = (argv) async {
      final more = argv[5] == 'codex1' ? <String>[] : codexLog;
      final first = argv[5] == 'codex1' ? codexLog.length + 1 : 1;
      return (
        code: 0,
        out: 'chat codex1 $first ${codexLog.length} x ${argv[5] == 'codex1' ? 'more' : 'reset'}\n${more.map((l) => '$l\n').join()}',
        err: '',
        truncated: false,
      );
    };
    expect(client.canChat(m, 'p1'), isTrue);
    await tapMoreItem(tester, 'Show terminal');
    await tapMoreItem(tester, 'Show as chat');
    await tester.pump();
    expect(find.byType(ChatView), findsOneWidget);
    expect(shown(tester), contains('Hello Codex'));
    expect(shown(tester), contains('Hi from Codex!'));
    await close(tester);
  });

  group('Question cards in ChatView', () {
    Future<ChatFeed> pumpQuestionChat(
      WidgetTester tester, {
      required TranscriptFormat format,
      required List<String> lines,
      String status = 'blocked',
      Future<bool> Function(QuestionPrompt, List<QuestionAnswer>)? onAnswer,
      Future<ExecResult> Function(List<String>)? exec,
    }) async {
      final feed = ChatFeed(
        pid: () => 1,
        format: format,
        exec: exec ??
            (_) async => (
                  code: 0,
                  out: 'chat s1 1 ${lines.length} sum reset\n${lines.map((l) => '$l\n').join()}',
                  err: '',
                  truncated: false,
                ),
      );
      await feed.poll();
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: ChatView(
            feed: feed,
            status: status,
            background: const Color(0xFF1E1E2E),
            onOpenUrl: (_) {},
            onTerminal: () {},
            onRetry: (_) {},
            onSendNow: (_) {},
            onAnswerQuestion: onAnswer,
          ),
        ),
      ));
      await tester.pump();
      return feed;
    }

    testWidgets('shows interactive card for blocked ask_question and submits selected option', (tester) async {
      List<QuestionAnswer>? submitted;
      final feed = await pumpQuestionChat(
        tester,
        format: TranscriptFormat.antigravity,
        lines: [
          jsonEncode({
            'step_index': 1,
            'type': 'PLANNER_RESPONSE',
            'tool_calls': [
              {
                'name': 'ask_question',
                'args': {
                  'questions': jsonEncode([
                    {
                      'question': 'Which target?',
                      'is_multi_select': false,
                      'options': ['Android', 'Linux'],
                    }
                  ])
                }
              }
            ]
          })
        ],
        onAnswer: (_, answers) async {
          submitted = answers;
          return true;
        },
      );

      expect(find.text('Antigravity is asking'), findsOneWidget);
      expect(find.text('It is asking something in its terminal.'), findsNothing);
      expect(find.text('Which target?'), findsOneWidget);
      expect(find.text('Android'), findsOneWidget);
      expect(find.text('Linux'), findsOneWidget);

      await tester.tap(find.text('Linux'));
      await tester.pump();
      await tester.tap(find.text('Submit'));
      await tester.pump();

      expect(submitted, isNotNull);
      expect(submitted!.single.selected, {1});
      expect(submitted!.single.other, '');
      feed.dispose();
    });

    testWidgets('supports Other text input and multi-select questions', (tester) async {
      List<QuestionAnswer>? submitted;
      final feed = await pumpQuestionChat(
        tester,
        format: TranscriptFormat.claude,
        lines: [
          jsonEncode({
            'type': 'assistant',
            'uuid': 'a1',
            'message': {
              'id': 'a1',
              'content': [
                {
                  'type': 'tool_use',
                  'id': 'q1',
                  'name': 'AskUserQuestion',
                  'input': {
                    'questions': [
                      {
                        'header': 'Checks',
                        'question': 'Which checks?',
                        'multiSelect': true,
                        'options': [
                          {'label': 'Analyze', 'description': 'Run linter'},
                          {'label': 'Test', 'description': 'Run tests'},
                        ]
                      }
                    ]
                  }
                }
              ]
            }
          })
        ],
        onAnswer: (_, answers) async {
          submitted = answers;
          return true;
        },
      );

      await tester.tap(find.text('Analyze'));
      await tester.pump();
      await tester.tap(find.text('Other'));
      await tester.pump();
      await tester.enterText(find.byType(TextField), 'Build APK');
      await tester.pump();
      await tester.tap(find.text('Submit'));
      await tester.pump();

      expect(submitted!.single.selected, {0});
      expect(submitted!.single.other, 'Build APK');
      feed.dispose();
    });

    testWidgets('falls back to generic blocked card when there is no unanswered question', (tester) async {
      final feed = await pumpQuestionChat(
        tester,
        format: TranscriptFormat.claude,
        lines: [user('u1', 'Run rm')],
      );
      expect(find.text('Claude needs you'), findsOneWidget);
      expect(find.text('It is asking something in its terminal.'), findsOneWidget);
      feed.dispose();
    });

    testWidgets('renders answered question cleanly without raw JSON', (tester) async {
      final feed = await pumpQuestionChat(
        tester,
        format: TranscriptFormat.codex,
        status: 'idle',
        lines: [
          jsonEncode({
            'type': 'response_item',
            'payload': {
              'type': 'function_call',
              'call_id': 'q1',
              'name': 'request_user_input',
              'arguments': jsonEncode({
                'questions': [
                  {
                    'id': 'fw',
                    'question': 'Which framework?',
                    'options': [{'label': 'Flutter'}, {'label': 'React'}],
                  }
                ]
              })
            }
          }),
          jsonEncode({
            'type': 'response_item',
            'payload': {
              'type': 'function_call_output',
              'call_id': 'q1',
              'output': jsonEncode({'answers': {'fw': {'answers': ['Flutter']}}}),
            }
          }),
        ],
      );
      expect(find.text('Which framework?'), findsOneWidget);
      expect(find.text('Flutter'), findsOneWidget);
      expect(shown(tester), isNot(contains('"questions":')));
      feed.dispose();
    });

    testWidgets('polls immediately when status transitions to blocked', (tester) async {
      var polls = 0;
      final feed = ChatFeed(
        pid: () => 1,
        format: TranscriptFormat.claude,
        exec: (_) async {
          polls++;
          return (code: 0, out: 'chat s1 1 0 sum reset\n', err: '', truncated: false);
        },
      );
      Widget build(String status) => MaterialApp(
            home: Scaffold(
              body: ChatView(
                feed: feed,
                status: status,
                background: const Color(0xFF1E1E2E),
                onOpenUrl: (_) {},
                onTerminal: () {},
                onRetry: (_) {},
                onSendNow: (_) {},
              ),
            ),
          );
      await tester.pumpWidget(build('working'));
      await tester.pump();
      final before = polls;
      await tester.pumpWidget(build('blocked'));
      await tester.pump();
      expect(polls, greaterThan(before));
      feed.dispose();
    });
  });

  group('ChatView bubble attachments', () {
    testWidgets('abstracts @-paths and shows cached image thumbnail and file chip in bubbles', (tester) async {
      final pngBytes = Uint8List.fromList(png);
      final feed = ChatFeed(
        pid: () => 1,
        format: TranscriptFormat.claude,
        exec: (_) async {
          final line = jsonEncode({
            'type': 'user',
            'uuid': 'u1',
            'message': {'content': 'Look @/f/shot.png @/f/notes.txt'},
          });
          return (code: 0, out: 'chat s1 1 1 sum reset\n$line\n', err: '', truncated: false);
        },
      );
      await feed.poll();
      ChatAttachment? opened;
      Uint8List? openedBytes;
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
            cachedAttachment: (path) => path == '/f/shot.png' ? pngBytes : null,
            onOpenAttachment: (a, b) {
              opened = a;
              openedBytes = b;
            },
          ),
        ),
      ));
      await tester.pump();
      expect(find.text('Look'), findsOneWidget);
      expect(find.textContaining('@/f/shot.png'), findsNothing);
      expect(find.textContaining('@/f/notes.txt'), findsNothing);
      expect(find.bySemanticsLabel('shot.png'), findsOneWidget);
      expect(find.text('notes.txt'), findsOneWidget);

      await tester.tap(find.bySemanticsLabel('shot.png'));
      await tester.pump();
      expect(opened?.path, '/f/shot.png');
      expect(openedBytes, pngBytes);
      feed.dispose();
    });

    testWidgets("pictures on the agent's computer show in its replies and under the commands that read them", (tester) async {
      Map<String, Object?> said(String id, List<Object?> content) =>
          {'type': 'assistant', 'uuid': id, 'message': {'id': id, 'content': content}};
      Map<String, Object?> read(String id, String path) =>
          said('m$id', [{'type': 'tool_use', 'id': id, 'name': 'Read', 'input': {'file_path': path}}]);
      Map<String, Object?> result(String id) => {
            'type': 'user',
            'uuid': 'r$id',
            'message': {
              'content': [
                {'type': 'tool_result', 'tool_use_id': id, 'content': [{'type': 'image', 'source': {'type': 'base64', 'data': ''}}]}
              ]
            }
          };
      final lines = [
        read('c1', '/p/seen.png'), result('c1'),
        read('c2', '/h/herdr-core/default/files/t1/mine.png'), result('c2'),
        said('a1', [
          {'type': 'text', 'text': 'Here:\n\n![Plot](out/my%20plot.png)\n\n![Web](https://example.com/web.png)\n\n![Gone](/p/gone.png) ![Gone again](/p/gone.png)'}
        ]),
      ].map(jsonEncode).toList();
      final feed = ChatFeed(
        pid: () => 1,
        exec: (_) async => (code: 0, out: 'chat s1 1 ${lines.length} sum reset\n${lines.join('\n')}\n', err: '', truncated: false),
      );
      await feed.poll();
      final asked = <String>[];
      ChatAttachment? opened;
      Uint8List? openedBytes;
      Widget chat() => MaterialApp(
            home: Scaffold(
              body: ChatView(
                feed: feed,
                status: 'idle',
                background: const Color(0xFF1E1E2E),
                onOpenUrl: (_) {},
                onTerminal: () {},
                onRetry: (_) {},
                onSendNow: (_) {},
                onOpenAttachment: (a, b) {
                  opened = a;
                  openedBytes = b;
                },
                pictures: ChatPictures(
                  cached: (_, __) => null,
                  load: (path, of) async {
                    asked.add(path);
                    expect(of, isNotEmpty);
                    return path.contains('gone') ? null : png;
                  },
                ),
              ),
            ),
          );
      await tester.pumpWidget(chat());
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(asked, unorderedEquals(['/p/seen.png', 'out/my plot.png', '/p/gone.png', '/p/gone.png']));
      expect(find.bySemanticsLabel('seen.png'), findsOneWidget);
      expect(find.bySemanticsLabel('mine.png'), findsNothing);
      expect(find.text('[Web: https://example.com/web.png]'), findsOneWidget);
      expect(find.text('gone.png'), findsNWidgets(2));

      // Rebuilding asks for none again, the missing one included.
      await tester.pumpWidget(chat());
      await tester.pumpAndSettle();
      expect(asked, hasLength(4));

      await tester.tap(find.bySemanticsLabel('my plot.png'));
      expect(opened?.path, 'out/my plot.png');
      expect(openedBytes, png);
      feed.dispose();
    });

    testWidgets('pictures tile the bubble edge to edge, and tell when one is missing', (tester) async {
      var text = '';
      Future<List<Rect>> tiles(int n, {bool missing = false}) async {
        final names = [for (var i = 1; i <= n; i++) 's$i.png'];
        text = 'Look ${names.map((f) => '@/f/$f').join(' ')}';
        final feed = ChatFeed(
          pid: () => 1,
          exec: (_) async => (code: 0, out: 'chat s1 1 1 sum reset\n${user('u1', text)}\n', err: '', truncated: false),
        );
        await feed.poll();
        await tester.pumpWidget(const SizedBox());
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
              cachedAttachment: (_) => missing ? null : png,
            ),
          ),
        ));
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(find.text('Look'), findsOneWidget);
        feed.dispose();
        return [for (final f in names) tester.getRect(find.bySemanticsLabel(f))];
      }

      const full = 312.0, half = 154.0; // of a 320 bubble, less its border and the gap
      expect((await tiles(1)).single.width, full);
      expect([for (final r in await tiles(2)) r.size], [const Size(half, half), const Size(half, half)]);
      final three = await tiles(3);
      expect([for (final r in three) r.width], [full, half, half]);
      expect(three[1].top, three[0].bottom + 4);
      expect(three[2].topLeft, three[1].topRight + const Offset(4, 0));
      expect(three[2].right, three[0].right);
      expect([for (final r in await tiles(4)) r.width], everyElement(half));
      expect([for (final r in await tiles(2, missing: true)) r.width], [half, half]);
      expect(find.text('s1.png'), findsOneWidget);
    });

    testWidgets('offline chat bubble renders cached image without calling loadAttachment', (tester) async {
      final pngBytes = Uint8List.fromList(png);
      var loaded = 0;
      final feed = ChatFeed(
        pid: () => 1,
        format: TranscriptFormat.antigravity,
        exec: (_) async {
          final line = jsonEncode({
            'step_index': 0,
            'type': 'USER_INPUT',
            'content': '<USER_REQUEST>\nCheck @[shot.png]\n</USER_REQUEST>\n'
                '<ADDITIONAL_METADATA>\n@[shot.png] is a [File]:\n/remote/shot.png\n</ADDITIONAL_METADATA>',
          });
          return (code: 0, out: 'chat s1 1 1 sum reset\n$line\n', err: '', truncated: false);
        },
      );
      await feed.poll();
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: ChatView(
            feed: feed,
            status: 'idle',
            offline: 'Offline',
            background: const Color(0xFF1E1E2E),
            onOpenUrl: (_) {},
            onTerminal: () {},
            onRetry: (_) {},
            onSendNow: (_) {},
            cachedAttachment: (path) => path == '/remote/shot.png' ? pngBytes : null,
            loadAttachment: (_) async {
              loaded++;
              return null;
            },
          ),
        ),
      ));
      await tester.pump();
      expect(find.text('Check'), findsOneWidget);
      expect(find.bySemanticsLabel('shot.png'), findsOneWidget);
      expect(loaded, 0);
      feed.dispose();
    });
  });

  group('Models and commands above the box', () {
    testWidgets('Claude chat shows model in composer chip and switches without leaving chat', (tester) async {
      await open(tester, agent: 'claude');
      log.add(jsonEncode({
        'type': 'assistant',
        'uuid': 'am1',
        'message': {
          'id': 'am1',
          'model': 'claude-opus-5-6',
          'content': [
            {'type': 'text', 'text': 'Hello'}
          ],
        },
      }));
      await tester.pump(const Duration(seconds: 3));
      await tester.pump();

      expect(find.text('Opus 5.6'), findsOneWidget);

      await tester.tap(find.byTooltip('Model'));
      await tester.pumpAndSettle();

      expect(find.byType(BottomSheet), findsNothing);
      expect(find.text('Sonnet'), findsOneWidget);
      expect(find.text('Fable'), findsOneWidget);
      // The one in use is ticked, and a tap on another only marks it: back on it there's nothing to apply.
      expect(find.descendant(of: find.byType(ModelList), matching: find.byIcon(Icons.check)), findsOneWidget);
      await tester.tap(find.text('Sonnet'));
      await tester.pumpAndSettle();
      expect(find.text('Use Sonnet'), findsOneWidget);
      await tester.tap(find.text('Opus'));
      await tester.pumpAndSettle();
      expect(find.byType(FilledButton), findsNothing);
      expect(sent, isEmpty);
      await tester.tap(find.byTooltip('Model'));
      await tester.pumpAndSettle();
      expect(find.byType(ModelList), findsNothing);

      var screen = '';
      client.screenText = () async => screen;
      await tester.tap(find.byTooltip('Model'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Sonnet'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Use Sonnet'));
      await tester.pump();
      expect(find.byType(ModelList), findsNothing);
      expect(sent, ['/model sonnet']);
      expect(find.byType(ChatView), findsOneWidget);
      expect(find.text('Opus 5.6'), findsOneWidget); // until Claude says so
      screen = '❯ /model sonnet\n  ⎿  Set model to Sonnet 5.6 and saved as your default for\n     new sessions\n';
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      expect(find.text('Sonnet 5.6'), findsOneWidget);
      await close(tester);
    });

    testWidgets('A new conversation shows the model on Claude\'s screen, then its transcript\'s', (tester) async {
      await open(tester, chat: false);
      final read = client.chatExec!;
      var started = false;
      var screen = ' ▐▛███▛█   Claude Code v2.1.358\n▝▜██████▀  Opus 5.6 · Claude Team\n';
      client
        ..screenText = (() async => screen)
        ..chatExec = (argv) async =>
            started || argv.length < 7 ? read(argv) : (code: 0, out: 'none transcript\n', err: '', truncated: false);
      await tapMoreItem(tester, 'Show as chat');
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('Opus 5.6'), findsOneWidget);
      // Switched on the computer, before any message.
      screen += '  ⎿  Set model to Sonnet 5.6 and saved as your default\n';
      await tester.pump(const Duration(seconds: 3));
      await tester.pump();
      expect(find.text('Sonnet 5.6'), findsOneWidget);
      log.add(jsonEncode({
        'type': 'assistant',
        'uuid': 'n1',
        'message': {'id': 'n1', 'model': 'claude-haiku-5-5', 'content': [{'type': 'text', 'text': 'Hi'}]},
      }));
      started = true;
      await tester.pump(const Duration(seconds: 3));
      await tester.pump();
      expect(find.text('Haiku 5.5'), findsOneWidget);
      await close(tester);
    });

    testWidgets('The box holds the text and, in a row under it, everything else', (tester) async {
      await open(tester);
      final field = tester.getRect(find.byType(TextField));
      final box = tester.getRect(find
          .ancestor(
              of: find.byType(TextField),
              matching: find.byWidgetPredicate((w) => w is Material && w.borderRadius == BorderRadius.circular(24)))
          .first);
      final row = [
        for (final b in ['Model', 'Attach file', 'Send']) tester.getRect(find.byTooltip(b)),
      ];
      for (final (i, r) in row.indexed) {
        expect(r.top, greaterThanOrEqualTo(field.bottom), reason: '$i');
        expect(r.center.dy, closeTo(row.first.center.dy, 1), reason: '$i');
        expect(box.contains(r.topLeft) && box.contains(r.bottomRight), isTrue, reason: '$i');
        if (i > 0) expect(r.left, greaterThanOrEqualTo(row[i - 1].right), reason: '$i');
      }
      await close(tester);
    });

    testWidgets('Antigravity chat shows prettified model in chip, fetches agy models, and switches', (tester) async {
      TerminalScreen.clearDraftsForTesting();
      SharedPreferences.setMockInitialValues({'last_seen_changelog': changelog.first.$1});
      sent = [];
      final agyLog = [
        jsonEncode({
          'type': 'PLANNER_RESPONSE',
          'step_index': 1,
          'model': 'gemini-4-neon-medium',
          'content': 'Ready',
        }),
      ];
      client = HerdrClientService()
        ..setMachines([m], [])
        ..setSnapshotForTesting(snap(agent: 'antigravity'))
        ..selectPane('p1')
        ..setConnectedForTesting(m, true)
        ..resetForTesting(m, [
          {
            'address': 'p1',
            'state': 'live',
            'status': {'app': 'antigravity', 'state': 'idle'},
            'foreground': {'pid': 7, 'name': 'agy', 'cwd': '/x'},
            'cwd': '/x',
          }
        ])
        ..setSnapshotForTesting(snap(agent: 'antigravity'))
        ..selectPane('p1')
        ..chatSend = ((text) async => sent.add(text))
        ..chatExec = (argv) async {
          if (argv.any((a) => a.contains('agy models'))) {
            return (
              code: 0,
              out: 'Fetching available models...\ngemini-4-neon-medium\tGemini Neon (Medium)\n'
                  'gemini-4-neon-low\tGemini Neon (Low)\ngemini-4-carbon-high\tGemini Carbon (High)\n',
              err: '',
              truncated: false,
            );
          }
          return (
            code: 0,
            out: 'chat s2 1 ${agyLog.length} x reset\n${agyLog.map((l) => '$l\n').join()}',
            err: '',
            truncated: false,
          );
        };
      await tester.pumpWidget(MaterialApp(home: TerminalScreen(client: client)));
      await tester.pump();
      await tester.pump();

      expect(find.text('Gemini Neon Medium', findRichText: true), findsOneWidget);

      // Each model once, with the efforts of the one in use.
      await tester.tap(find.byTooltip('Model and effort'));
      await tester.pumpAndSettle();
      expect(find.text('Gemini Neon'), findsOneWidget);
      expect(efforts(tester), ['low', 'medium']);
      await tester.tap(find.text('Low'));
      await tester.pumpAndSettle();
      expect(sent, isEmpty);
      await tester.tap(find.text('Use Gemini Neon · Low'));
      await tester.pumpAndSettle();
      expect(sent, ['/model gemini-4-neon-low']);
      expect(find.text('Gemini Neon Low', findRichText: true), findsOneWidget);

      // Another that hasn't that effort goes at one it has.
      await tester.tap(find.byTooltip('Model and effort'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Gemini Carbon'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Use Gemini Carbon · High'));
      await tester.pumpAndSettle();

      expect(sent.last, '/model gemini-4-carbon-high');
      expect(find.byType(ChatView), findsOneWidget);
      expect(find.text('Gemini Carbon High', findRichText: true), findsOneWidget);
      await close(tester);
    });

    testWidgets('OpenCode lists its models, shows its model and variant, and switches through its API', (tester) async {
      final commands = jsonEncode({
        'data': [
          {'name': 'init', 'description': 'Setup'}
        ]
      });
      final models = jsonEncode({
        'data': [
          {
            'id': 'deepseek-v4.1-flash-free',
            'modelID': 'deepseek-v4.1-flash-free',
            'providerID': 'opencode',
            'name': 'DeepSeek V4.1 Flash 1214 Free',
            'type': 'chat',
            'enabled': true,
            'variants': [
              {'id': 'low'},
              {'id': 'high'},
              {'id': 'max'},
            ],
          },
          {
            'id': 'crux-alpha-free',
            'modelID': 'crux-alpha-free',
            'providerID': 'opencode',
            'name': 'Crux-Alpha Free',
            'type': 'chat',
            'enabled': true,
            'variants': [
              {'id': 'none'},
              {'id': 'medium'},
            ],
          },
        ],
      });
      final def = jsonEncode({
        'data': {'id': 'deepseek-v4.1-flash-free', 'providerID': 'opencode'}
      });
      final listing = '$commands\n$models\n$def\n';
      final rows = [
        jsonEncode({
          'id': 'm1',
          'seq': 1,
          'type': 'user',
          'time_created': 1,
          'data': {'text': 'Hello', 'files': [], 'agents': []},
          'parts': [],
        }),
        jsonEncode({
          'id': 'm2',
          'seq': 2,
          'type': 'assistant',
          'time_created': 2,
          'data': {
            'model': {'id': 'deepseek-v4.1-flash-free', 'providerID': 'opencode', 'variant': 'high'},
            'content': [],
          },
          'parts': [
            {
              'ordinal': 0,
              'type': 'text',
              'data': {'type': 'text', 'text': 'Hi'},
            }
          ],
        }),
      ];
      final apiCalls = <List<String>>[];
      await open(
        tester,
        agent: 'opencode',
        chat: false,
        terminal: {
          'records': {'ses_test': {'app': 'opencode'}}
        },
      );
      client.chatExec = (argv) async {
        if (argv.length > 5 && argv[5].startsWith('/api/session/')) {
          apiCalls.add(argv);
          return (code: 0, out: '', err: '', truncated: false);
        }
        if (argv[2].contains('/api/model')) {
          return (code: 0, out: listing, err: '', truncated: false);
        }
        final have = int.parse(argv[6]);
        final more = argv[5] == 's1' ? rows.sublist(have) : rows;
        final first = argv[5] == 's1' ? have + 1 : 1;
        return (
          code: 0,
          out: 'chat s1 $first ${rows.length} x ${argv[5] == 's1' ? 'more' : 'reset'}\n${more.map((l) => '$l\n').join()}',
          err: '',
          truncated: false,
        );
      };
      await tapMoreItem(tester, 'Show as chat');
      await tester.pump(const Duration(seconds: 3));
      await tester.pump();

      expect(find.text('deepseek-v4.1-flash-free High', findRichText: true), findsOneWidget);
      await tester.tap(find.byTooltip('Model and effort'));
      await tester.pumpAndSettle();
      expect(find.text('DeepSeek V4.1 Flash 1214 Free'), findsOneWidget);
      expect(find.text('Crux-Alpha Free'), findsOneWidget);
      expect(find.text('Recommended'), findsOneWidget);
      expect(find.descendant(of: find.byType(ModelList), matching: find.byIcon(Icons.check)), findsOneWidget);
      expect(efforts(tester), ['low', 'high', 'max']);
      expect(tester.widget<SegmentedButton<String>>(find.byType(SegmentedButton<String>)).selected, {'high'});

      await tester.tap(find.text('Crux-Alpha Free'));
      await tester.pumpAndSettle();
      expect(efforts(tester), ['none', 'medium']);
      await tester.tap(find.text('Medium'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Use Crux-Alpha Free · Medium'));
      await tester.pump();
      await tester.pump();
      expect(apiCalls, hasLength(1));
      expect(apiCalls.single[4], 'POST');
      expect(apiCalls.single[5], '/api/session/ses_test/model');
      expect(jsonDecode(apiCalls.single[6]), {
        'model': {'id': 'crux-alpha-free', 'providerID': 'opencode', 'variant': 'medium'}
      });
      expect(find.text('Crux-Alpha Free Medium', findRichText: true), findsOneWidget);
      await close(tester);
    });

    testWidgets('Claude\'s effort shows beside its model, and changes once Claude says so', (tester) async {
      await open(tester, agent: 'claude');
      final read = client.chatExec!;
      client.chatExec = (argv) async => argv.any((a) => a.contains('"subtype":"initialize"'))
          ? (
              code: 0,
              out: '${jsonEncode({
                    'type': 'control_response',
                    'response': {
                      'response': {
                        'models': [
                          {
                            'value': 'opus',
                            'resolvedModel': 'claude-opus-5-6',
                            'displayName': 'Opus 5.6',
                            'supportedEffortLevels': ['low', 'medium', 'high'],
                          },
                          {'value': 'haiku', 'resolvedModel': 'claude-haiku-4-5', 'displayName': 'Haiku 4.5'},
                        ],
                      },
                    },
                  })}\n',
              err: '',
              truncated: false,
            )
          : read(argv);
      log.add(jsonEncode({
        'type': 'assistant',
        'uuid': 'ef1',
        'effort': 'medium',
        'message': {'id': 'ef1', 'model': 'claude-opus-5-6', 'content': [{'type': 'text', 'text': 'Hello'}]},
      }));
      await tester.pump(const Duration(seconds: 3));
      await tester.pump();
      expect(find.text('Opus 5.6 Medium', findRichText: true), findsOneWidget);

      var screen = '';
      client.screenText = () async => screen;
      await tester.tap(find.byTooltip('Model and effort'));
      await tester.pumpAndSettle();
      expect(efforts(tester), ['low', 'medium', 'high']);
      expect(tester.widget<SegmentedButton<String>>(find.byType(SegmentedButton<String>)).selected, {'medium'});
      await tester.tap(find.text('High'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Use Opus 5.6 · High'));
      await tester.pump();
      expect(sent, ['/effort high']);
      expect(client.modelSwitch(m, 'p1'), isNotNull); // messages wait
      expect(find.text('Opus 5.6 Medium', findRichText: true), findsOneWidget);
      screen = '❯ /effort high\n  ⎿  Set effort level to high (saved as your default for new sessions): Comprehensive\n';
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      expect(client.modelSwitch(m, 'p1'), isNull);
      expect(find.text('Opus 5.6 High', findRichText: true), findsOneWidget);
      await close(tester);
    });

    testWidgets('A plan is read as Markdown, on its own between commands, and opens whole', (tester) async {
      await open(tester, agent: 'claude');
      Map call(String id, String name, Map input) => {'type': 'tool_use', 'id': id, 'name': name, 'input': input};
      log.add(jsonEncode({
        'type': 'assistant',
        'uuid': 'pl1',
        'message': {
          'id': 'pl1',
          'model': 'claude-opus-5-6',
          'content': [
            call('c1', 'Bash', {'command': 'ls'}),
            call('c2', 'ExitPlanMode', {'plan': '## Steps\n\n${List.generate(40, (i) => '- step $i').join('\n')}'}),
            call('c3', 'Bash', {'command': 'pwd'}),
          ],
        },
      }));
      await tester.pump(const Duration(seconds: 3));
      await tester.pump();
      expect(find.text('3 commands'), findsNothing);
      expect(find.text('Plan'), findsOneWidget);
      expect(find.text('Steps'), findsOneWidget); // no ##
      await tester.ensureVisible(find.text('Show whole plan'));
      await tester.pump();
      await tester.tap(find.text('Show whole plan'));
      await tester.pump();
      expect(find.text('Collapse'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await close(tester);
    });

    testWidgets('What Claude asks about a switch shows above the box, and messages wait for it', (tester) async {
      await open(tester, agent: 'claude');
      var selected = 0;
      String asks() => """
❯ /model opus
▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔
  Switch model?
  Your next response will be slower and use
  more tokens
  ${selected == 0 ? '❯' : ' '} 1. Yes, switch to Opus 5.6
  ${selected == 1 ? '❯' : ' '} 2. No, go back
  enter to confirm · esc to cancel
""";
      var screen = '';
      final pressed = <String>[];
      client
        ..screenText = (() async => screen)
        ..pressKeys = (keys) async {
          pressed.addAll(keys);
          if (keys.first == 'down') {
            selected = 1;
            screen = asks();
          } else {
            screen = '❯ /model opus\n  ⎿  Kept model as Haiku 5.5\n';
          }
        };
      await tester.tap(find.byTooltip('Model'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Opus'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Use Opus'));
      screen = asks();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump();
      expect(find.text('Switch model?'), findsOneWidget);
      expect(find.text('Your next response will be slower and use more tokens'), findsOneWidget);

      await tester.enterText(find.byType(TextField), 'hello');
      await tester.pump();
      await tester.tap(find.byTooltip('Send'));
      await tester.pump();
      expect(sent, ['/model opus']); // its Enter would have answered

      await tester.tap(find.text('No, go back'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(pressed, ['down', 'enter']);
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(seconds: 1));
      }
      expect(find.text('Switch model?'), findsNothing);
      expect(sent, ['/model opus', 'hello']);
      await close(tester);
    });

    testWidgets('More in terminal leaves the chat for the agent\'s own picker', (tester) async {
      await open(tester, agent: 'claude');
      await tester.tap(find.byTooltip('Model'));
      await tester.pumpAndSettle();
      await tester.drag(find.byType(ModelList), const Offset(0, -300));
      await tester.pump();
      await tester.tap(find.text('More in terminal…'));
      await tester.pump(const Duration(milliseconds: 250));
      await tester.pumpAndSettle();
      expect(find.byType(ChatView), findsNothing);
      await close(tester);
    });

    testWidgets('Typing / suggests commands, and tapping one sends it', (tester) async {
      await open(tester, agent: 'claude');
      expect(find.byType(CommandSuggestions), findsNothing);
      await tester.enterText(find.byType(TextField), '/');
      await tester.pump();
      expect(find.text('/compact'), findsOneWidget);
      await tester.enterText(find.byType(TextField), '/comp');
      await tester.pump();
      expect(find.text('/plan'), findsNothing);
      await tester.enterText(find.byType(TextField), '/compact now');
      await tester.pump();
      expect(find.byType(CommandSuggestions), findsNothing);
      await tester.enterText(find.byType(TextField), '/comp');
      await tester.pump();
      await tester.tap(find.text('/compact'));
      await tester.pump(const Duration(milliseconds: 250));
      await tester.pumpAndSettle();
      expect(find.byType(ChatView), findsNothing); // its menu shows only in the terminal
      expect(TerminalScreen.hasDraft('p1', m), isFalse);
      await close(tester);
    });

    testWidgets('Commands and models are those Claude Code says it has', (tester) async {
      listing = jsonEncode({
        'type': 'control_response',
        'response': {
          'response': {
            'commands': [
              {'name': 'my-skill', 'description': 'Of this project'},
              {'name': 'batch', 'description': 'A large change', 'argumentHint': '<instruction>'},
            ],
            'models': [
              {'value': 'opus', 'resolvedModel': 'claude-opus-5-6', 'displayName': 'Opus 5.6'},
              {'value': 'claude-opus-5-5', 'resolvedModel': 'claude-opus-5-5', 'displayName': 'Opus 5.5'},
            ],
          },
        },
      });
      addTearDown(() => listing = null);
      await open(tester, agent: 'claude');
      await tester.enterText(find.byType(TextField), '/');
      await tester.pump();
      await tester.pump();
      expect(find.text('/my-skill'), findsOneWidget);
      expect(find.text('Of this project'), findsOneWidget);
      // One that needs more waits in the box for it.
      await tester.tap(find.text('/batch'));
      await tester.pump();
      expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, '/batch ');
      expect(find.byType(CommandSuggestions), findsNothing);
      expect(find.byType(ChatView), findsOneWidget);
      await tester.enterText(find.byType(TextField), '');
      await tester.tap(find.byTooltip('Model'));
      await tester.pumpAndSettle();
      expect(find.text('Sonnet'), findsNothing);
      client.screenText = () async => '';
      await tester.tap(find.text('Opus 5.5'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Use Opus 5.5'));
      await tester.pump();
      expect(sent, ['/model claude-opus-5-5']);
      client.screenText = () async => '  ⎿  Set model to Opus 5.5\n';
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      expect(client.modelSwitch(m, 'p1'), isNull);
      await close(tester);
    });

    /// Opus 5.6 in use at Medium, among what Claude Code lists.
    Future<void> openList(WidgetTester tester) async {
      Map model(String id, String resolved, String name, String description, {bool effort = true, bool old = false}) => {
            'value': id,
            'resolvedModel': resolved,
            'displayName': name,
            'description': description,
            if (effort) 'supportedEffortLevels': ['low', 'medium', 'high', 'xhigh', 'max'],
            if (old) 'overflow': true,
          };
      listing = jsonEncode({
        'type': 'control_response',
        'response': {
          'response': {
            'models': [
              model('default', 'claude-opus-5-6', 'Default (recommended)', 'Opus 5.6 · For complex work'),
              model('opus', 'claude-opus-5-6', 'Opus 5.6', 'For complex work and everyday tasks'),
              model('sonnet', 'claude-sonnet-5-6', 'Sonnet 5.6', 'Most efficient for simpler tasks'),
              model('fable', 'claude-fable-5-2', 'Fable 5.2', 'For your toughest challenges'),
              model('haiku', 'claude-haiku-5-5', 'Haiku 5.5', 'Fastest for quick answers'),
              model('claude-haiku-4-5', 'claude-haiku-4-5', 'Haiku 4.5', 'Fastest', effort: false, old: true),
            ],
          },
        },
      });
      addTearDown(() => listing = null);
      await open(tester);
      log.add(jsonEncode({
        'type': 'assistant',
        'uuid': 'ml1',
        'effort': 'medium',
        'message': {'id': 'ml1', 'model': 'claude-opus-5-6', 'content': [{'type': 'text', 'text': 'Hello'}]},
      }));
      await tester.pump(const Duration(seconds: 3));
      await tester.pump();
      await tester.tap(find.byTooltip('Model and effort'));
      await tester.pumpAndSettle();
    }

    testWidgets('A model and its effort are picked together, the effort sent once the model is set', (tester) async {
      await openList(tester);
      var screen = '';
      client.screenText = () async => screen;
      expect(find.text('Default'), findsNothing);
      expect(find.text('Recommended · For complex work and everyday tasks'), findsOneWidget);
      await tester.tap(find.text('Sonnet 5.6'));
      await tester.pumpAndSettle();
      // Its own effort isn't known, so none is claimed.
      expect(tester.widget<SegmentedButton<String>>(find.byType(SegmentedButton<String>)).selected, isEmpty);
      expect(find.text('Use Sonnet 5.6'), findsOneWidget);
      await tester.tap(find.text('Low'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Use Sonnet 5.6 · Low'));
      await tester.pump();
      expect(sent, ['/model sonnet']);
      await tester.enterText(find.byType(TextField), 'hello');
      await tester.pump();
      await tester.tap(find.byTooltip('Send'));
      await tester.pump();
      screen = '  ⎿  Set model to Sonnet 5.6\n';
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 500));
      }
      expect(sent, ['/model sonnet', '/effort low']); // the message still waits
      screen += '  ⎿  Set effort level to low\n';
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 500));
      }
      expect(sent, ['/model sonnet', '/effort low', 'hello']);
      expect(find.text('Sonnet 5.6 Low', findRichText: true), findsOneWidget);
      await close(tester);
    });

    testWidgets('A model declined, or never confirmed, leaves the effort alone', (tester) async {
      for (final declined in [true, false]) {
        await openList(tester);
        final errors = <String>[];
        client.onError = errors.add;
        var screen = declined
            ? '  Switch model?\n  Slower\n  ❯ 1. Yes, switch\n    2. No, go back\n  enter to confirm · esc to cancel\n'
            : '';
        client.screenText = () async => screen;
        await tester.tap(find.text('Sonnet 5.6'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Low'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Use Sonnet 5.6 · Low'));
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        if (declined) screen = '  ⎿  Kept model as Opus 5.6\n';
        for (var i = 0; i < 24; i++) {
          await tester.pump(const Duration(milliseconds: 500));
        }
        expect(client.modelSwitch(m, 'p1'), isNull);
        expect(sent, ['/model sonnet']);
        expect(errors, declined ? isEmpty : [contains('Its effort was left as it was')]);
        await close(tester);
      }
    });

    testWidgets('Older models are under More models, and one without efforts shows none', (tester) async {
      await openList(tester);
      expect(find.text('Haiku 4.5'), findsNothing);
      expect(find.text('More in terminal…'), findsNothing);
      await tester.ensureVisible(find.text('More models'));
      await tester.tap(find.text('More models'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Haiku 4.5'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Haiku 4.5'));
      await tester.pumpAndSettle();
      expect(find.byType(SegmentedButton<String>), findsNothing);
      expect(find.text('Use Haiku 4.5'), findsOneWidget);
      await close(tester);
    });

    testWidgets('The list fits a small phone with the keyboard up, and large text', (tester) async {
      tester.view
        ..physicalSize = const Size(360, 720)
        ..devicePixelRatio = 1
        ..viewInsets = const FakeViewPadding(bottom: 260);
      tester.platformDispatcher.textScaleFactorTestValue = 1.3;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await openList(tester);
      await tester.tap(find.text('Sonnet 5.6'));
      await tester.pumpAndSettle();
      await tester.dragUntilVisible(find.text('Max'), find.byType(ModelList), const Offset(0, -40));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Max'));
      await tester.pumpAndSettle();
      await tester.dragUntilVisible(find.text('Use Sonnet 5.6 · Max'), find.byType(ModelList), const Offset(0, -40));
      expect(find.textContaining('Max is for this session only'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await close(tester);
    });

    testWidgets('An agent in terminal mode has no model selector', (tester) async {
      await open(tester, agent: 'copilot', chat: false);
      expect(find.byTooltip('Model'), findsNothing);
      expect(find.byType(ModelList), findsNothing);
      await close(tester);
    });
  });

  group('Anchored task tracker', () {
    testWidgets('Antigravity update_steps anchors beside model selector and toggles panel', (tester) async {
      final agyLog = [
        jsonEncode({
          'step_index': 0,
          'type': 'USER_INPUT',
          'status': 'DONE',
          'content': '<USER_REQUEST>\nDo it\n</USER_REQUEST>',
        }),
        jsonEncode({
          'step_index': 1,
          'type': 'PLANNER_RESPONSE',
          'status': 'DONE',
          'tool_calls': [
            {
              'name': 'update_steps',
              'args': {
                'steps': [
                  {'status': 'done', 'title': 'Add attachment model'},
                  {'status': 'done', 'title': 'Add tests and verify'},
                ],
              },
            },
          ],
        }),
        jsonEncode({
          'step_index': 2,
          'type': 'GENERIC',
          'status': 'DONE',
          'content': 'OK',
        }),
      ];
      await open(tester, agent: 'antigravity');
      client.chatExec = (argv) async => (
            code: 0,
            out: 'chat c1 1 ${agyLog.length} x reset\n${agyLog.map((l) => '$l\n').join()}',
            err: '',
            truncated: false,
          );
      await tapMoreItem(tester, 'Show terminal');
      await tapMoreItem(tester, 'Show as chat');
      await tester.pump();

      // Anchored collapsible tray sits directly above the message box and shows Tasks + count.
      expect(find.byTooltip('Tasks'), findsOneWidget);
      expect(find.text('2/2'), findsOneWidget);
      expect(find.text('Tasks'), findsOneWidget);
      expect(find.text('Add attachment model'), findsNothing);
      expect(find.textContaining('{"steps"'), findsNothing);

      // Tray sits above the model selector.
      final modelBox = tester.getCenter(find.byTooltip('Model'));
      final taskBox = tester.getCenter(find.byTooltip('Tasks'));
      expect(taskBox.dy, lessThan(modelBox.dy));

      // Tapping expands the checklist in place above the message box.
      await tester.tap(find.byTooltip('Tasks'));
      await tester.pump();
      expect(find.text('Tasks'), findsOneWidget);
      expect(find.text('Add attachment model'), findsOneWidget);
      expect(find.text('Add tests and verify'), findsOneWidget);

      // Tapping again collapses it.
      await tester.tap(find.byTooltip('Tasks'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Add attachment model'), findsNothing);
      await close(tester);
    });

    testWidgets('Multiple update_steps show only the latest count and steps', (tester) async {
      final agyLog = [
        jsonEncode({
          'step_index': 0,
          'type': 'USER_INPUT',
          'status': 'DONE',
          'content': '<USER_REQUEST>\nRun plan\n</USER_REQUEST>',
        }),
        jsonEncode({
          'step_index': 1,
          'type': 'PLANNER_RESPONSE',
          'status': 'DONE',
          'tool_calls': [
            {
              'name': 'update_steps',
              'args': {
                'steps': [
                  {'status': 'done', 'title': 'Old step'},
                  {'status': 'in_progress', 'title': 'Mid step'},
                ],
              },
            },
          ],
        }),
        jsonEncode({'step_index': 2, 'type': 'GENERIC', 'status': 'DONE', 'content': 'OK'}),
        jsonEncode({
          'step_index': 3,
          'type': 'PLANNER_RESPONSE',
          'status': 'DONE',
          'tool_calls': [
            {
              'name': 'update_steps',
              'args': {
                'steps': [
                  {'status': 'done', 'title': 'Step one'},
                  {'status': 'done', 'title': 'Step two'},
                ],
              },
            },
          ],
        }),
        jsonEncode({'step_index': 4, 'type': 'GENERIC', 'status': 'DONE', 'content': 'OK'}),
      ];
      await open(tester, agent: 'antigravity');
      client.chatExec = (argv) async => (
            code: 0,
            out: 'chat c2 1 ${agyLog.length} x reset\n${agyLog.map((l) => '$l\n').join()}',
            err: '',
            truncated: false,
          );
      await tapMoreItem(tester, 'Show terminal');
      await tapMoreItem(tester, 'Show as chat');
      await tester.pump();

      expect(find.byTooltip('Tasks'), findsOneWidget);
      expect(find.text('1/2'), findsNothing);
      expect(find.text('2/2'), findsOneWidget);

      await tester.tap(find.byTooltip('Tasks'));
      await tester.pump();
      expect(find.text('Step one'), findsOneWidget);
      expect(find.text('Step two'), findsOneWidget);
      expect(find.text('Old step'), findsNothing);
      await close(tester);
    });

    testWidgets('Claude TodoWrite shows activeForm and spinner only while working', (tester) async {
      final todoLog = [
        user('u1', 'Ship it'),
        jsonEncode({
          'type': 'assistant',
          'uuid': 'a1',
          'message': {
            'id': 'a1',
            'content': [
              {
                'type': 'tool_use',
                'id': 't1',
                'name': 'TodoWrite',
                'input': {
                  'todos': [
                    {'content': 'Inspect', 'status': 'completed', 'activeForm': 'Inspecting'},
                    {'content': 'Build', 'status': 'in_progress', 'activeForm': 'Building feature'},
                  ],
                },
              },
            ],
          },
        }),
        jsonEncode({
          'type': 'user',
          'uuid': 'r1',
          'message': {
            'content': [
              {'type': 'tool_result', 'tool_use_id': 't1', 'content': 'Updated'},
            ],
          },
        }),
      ];
      await open(tester, agent: 'claude', status: 'working');
      client.chatExec = (argv) async => (
            code: 0,
            out: 'chat s2 1 ${todoLog.length} x reset\n${todoLog.map((l) => '$l\n').join()}',
            err: '',
            truncated: false,
          );
      await tapMoreItem(tester, 'Show terminal');
      await tapMoreItem(tester, 'Show as chat');
      await tester.pump();

      await tester.tap(find.byTooltip('Tasks'));
      await tester.pump();

      expect(find.text('Building feature'), findsOneWidget);
      expect(find.text('Inspect'), findsOneWidget);
      // One StatusGlyph in the task panel + one in the "Working…" footer.
      expect(find.byType(StatusGlyph), findsNWidgets(2));

      client.setSnapshotForTesting(snap(agent: 'claude', status: 'idle'));
      client.notifyListeners();
      await tester.pump();
      expect(find.byType(StatusGlyph), findsNothing);
      await close(tester);
    });

    testWidgets('Codex update_plan shows explanation and steps', (tester) async {
      final codexLog = [
        jsonEncode({
          'type': 'response_item',
          'payload': {
            'type': 'message',
            'role': 'user',
            'content': [{'type': 'input_text', 'text': 'Fix bug'}],
          },
        }),
        jsonEncode({
          'type': 'response_item',
          'payload': {
            'type': 'function_call',
            'call_id': 'call_1',
            'name': 'update_plan',
            'arguments': jsonEncode({
              'explanation': 'Minimal fix plan',
              'plan': [
                {'step': 'Reproduce bug', 'status': 'completed'},
                {'step': 'Patch handler', 'status': 'pending'},
              ],
            }),
          },
        }),
        jsonEncode({
          'type': 'response_item',
          'payload': {
            'type': 'function_call_output',
            'call_id': 'call_1',
            'output': 'Plan updated',
          },
        }),
      ];
      await open(tester, agent: 'codex');
      client.chatExec = (argv) async => (
            code: 0,
            out: 'chat x1 1 ${codexLog.length} x reset\n${codexLog.map((l) => '$l\n').join()}',
            err: '',
            truncated: false,
          );
      await tapMoreItem(tester, 'Show terminal');
      await tapMoreItem(tester, 'Show as chat');
      await tester.pump();

      await tester.tap(find.byTooltip('Tasks'));
      await tester.pump();

      expect(find.text('Tasks'), findsOneWidget);
      expect(find.text('Minimal fix plan'), findsOneWidget);
      expect(find.text('Reproduce bug'), findsOneWidget);
      expect(find.text('Patch handler'), findsOneWidget);
      await close(tester);
    });

    testWidgets('Opening model selector closes task panel and vice versa', (tester) async {
      final todoLog = [
        user('u1', 'Ship it'),
        jsonEncode({
          'type': 'assistant',
          'uuid': 'a1',
          'message': {
            'id': 'a1',
            'content': [
              {
                'type': 'tool_use',
                'id': 't1',
                'name': 'TodoWrite',
                'input': {
                  'todos': [
                    {'content': 'Inspect', 'status': 'completed', 'activeForm': 'Inspecting'},
                    {'content': 'Build', 'status': 'in_progress', 'activeForm': 'Building feature'},
                  ],
                },
              },
            ],
          },
        }),
        jsonEncode({
          'type': 'user',
          'uuid': 'r1',
          'message': {
            'content': [
              {'type': 'tool_result', 'tool_use_id': 't1', 'content': 'Updated'},
            ],
          },
        }),
      ];
      await open(tester, agent: 'claude');
      client.chatExec = (argv) async => (
            code: 0,
            out: 'chat s3 1 ${todoLog.length} x reset\n${todoLog.map((l) => '$l\n').join()}',
            err: '',
            truncated: false,
          );
      await tapMoreItem(tester, 'Show terminal');
      await tapMoreItem(tester, 'Show as chat');
      await tester.pump();

      await tester.tap(find.byTooltip('Tasks'));
      await tester.pump();
      expect(find.text('Inspect'), findsOneWidget);
      expect(find.text('Building feature'), findsOneWidget);

      await tester.tap(find.byTooltip('Model'));
      await tester.pump();
      expect(find.text('Inspect'), findsNothing);
      expect(find.byType(ModelList), findsOneWidget);

      await tester.tap(find.byTooltip('Tasks'));
      await tester.pump();
      expect(find.byType(ModelList), findsNothing);
      expect(find.text('Inspect'), findsOneWidget);
      expect(find.text('Building feature'), findsOneWidget);
      await close(tester);
    });
  });

  testWidgets('A compaction is one line, with its summary behind a tap', (tester) async {
    await open(tester);
    log.addAll([
      jsonEncode({'type': 'system', 'uuid': 's1', 'subtype': 'compact_boundary', 'compactMetadata': {'preTokens': 366315, 'postTokens': 41623}}),
      jsonEncode({'type': 'user', 'uuid': 'u8', 'isCompactSummary': true, 'message': {'content': 'What went before'}}),
    ]);
    await tester.pump(const Duration(seconds: 2));
    await tester.pump(const Duration(seconds: 1));
    expect(find.textContaining('ompacted'), findsOneWidget);
    expect(find.textContaining('What went before'), findsNothing);
    await tester.tap(find.text('Compacted 366k → 42k'));
    await tester.pump(const Duration(seconds: 1));
    expect(find.textContaining('What went before'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Horizontal swipe drag preserves ChatView state across zero offset', (tester) async {
    await open(tester);
    final before = tester.state(find.byType(ChatView));
    final g = await tester.startGesture(tester.getCenter(find.byType(ChatView)));
    await g.moveBy(const Offset(-24, 0));
    await tester.pump();
    expect(identical(tester.state(find.byType(ChatView)), before), isTrue);
    await g.moveBy(const Offset(24, 0));
    await tester.pump();
    expect(identical(tester.state(find.byType(ChatView)), before), isTrue);
    await g.up();
    await tester.pumpAndSettle();
    expect(identical(tester.state(find.byType(ChatView)), before), isTrue);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('ModelList lets the user clear an OpenCode effort/variant', (tester) async {
    (ModelChoice?, String?)? applied;
    const model = ModelChoice(
      id: 'openai/gpt-5',
      label: 'GPT-5',
      efforts: [
        (level: 'low', id: null),
        (level: 'high', id: null),
      ],
    );
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SizedBox(
          height: 360,
          child: ModelList(
            harness: 'opencode',
            current: 'openai/gpt-5',
            effort: 'high',
            initial: [model],
            fetch: ({bool force = false}) async => [model],
            onApply: (choice, effort) => applied = (choice, effort),
            onTerminal: () {},
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.byType(FilledButton), findsNothing);

    await tester.tap(find.text('High'));
    await tester.pump();
    expect(find.byType(FilledButton), findsOneWidget);

    await tester.tap(find.byType(FilledButton));
    expect(applied, (null, ''));
  });

  testWidgets('Peer message cards show sender, hide boilerplate, expand on tap, and mirror SendMessage', (tester) async {
    const longBody = 'Line 1: update applied\nLine 2: check scripts/sim.gd\nLine 3: tests updated\nLine 4: final note here';
    final feed = ChatFeed(
      pid: () => 1,
      format: TranscriptFormat.claude,
      exec: (_) async {
        final lines = [
          jsonEncode({
            'type': 'user',
            'uuid': 'u1',
            'origin': {'kind': 'peer'},
            'message': {
              'content': 'Another Claude session sent a message:\n'
                  '<cross-session-message from="uds:/run/user/1000/cc-socks/9.sock" from-name="Branch Fix">\n'
                  '$longBody\n'
                  '</cross-session-message>\n'
                  'This came from another Claude session — permission laundering.',
            },
          }),
          jsonEncode({
            'type': 'assistant',
            'uuid': 'a1',
            'parentUuid': 'u1',
            'message': {
              'id': 'm1',
              'content': [
                {
                  'type': 'tool_use',
                  'id': 't1',
                  'name': 'SendMessage',
                  'input': {'to': 'Branch Fix', 'message': 'Got it, thanks.'},
                },
              ],
            },
          }),
        ].join('\n');
        return (code: 0, out: 'chat s1 1 2 sum reset\n$lines\n', err: '', truncated: false);
      },
    );
    await feed.poll();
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
        ),
      ),
    ));
    await tester.pump();

    expect(find.text('From Branch Fix'), findsOneWidget);
    expect(find.text('To Branch Fix'), findsOneWidget);
    expect(find.text('Got it, thanks.'), findsOneWidget);
    expect(find.textContaining('cross-session-message'), findsNothing);
    expect(find.textContaining('permission laundering'), findsNothing);
    expect(find.text('Collapse'), findsNothing);

    await tester.tap(find.text('From Branch Fix'));
    await tester.pump();
    expect(find.text('Collapse'), findsOneWidget);
    expect(find.textContaining('Line 4: final note here'), findsOneWidget);

    await tester.tap(find.text('Collapse'));
    await tester.pump();
    expect(find.text('Collapse'), findsNothing);
  });
}
