// Files an agent sent, as cards in its chat where they were sent.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_mobile/changelog.dart';
import 'package:herdr_mobile/models/transcript.dart';
import 'package:herdr_mobile/services/hc.dart';
import 'package:herdr_mobile/services/herdr_client.dart';
import 'package:herdr_mobile/ui/screens/terminal_screen.dart';
import 'package:herdr_mobile/ui/widgets/attachment_preview.dart';
import 'package:herdr_mobile/ui/widgets/chat_view.dart';
import 'package:herdr_mobile/ui/widgets/file_card.dart';
import 'package:shared_preferences/shared_preferences.dart';

const m = 'me@box';
final t0 = DateTime.fromMillisecondsSinceEpoch(1798400000 * 1000);
DateTime at(int s) => t0.add(Duration(seconds: s));
String idAt(int s) => '${1798400000 + s}';

Delivery file(String id, [String name = 'a.pdf']) =>
    Delivery(machine: m, id: id, labelKey: '${Delivery.label}.$id', remotePath: '/p/$name', name: name, mime: '', paneId: 't1');

String line(String type, String id, int s, Object content) => jsonEncode({
      'type': type,
      'uuid': id,
      'timestamp': at(s).toUtc().toIso8601String(),
      'message': {'id': id, 'content': content},
    });
String said(String id, int s, String text) => line('assistant', id, s, [{'type': 'text', 'text': text}]);

/// A herdr-core whose every file is 2 KB.
class _Sized extends HcLink {
  _Sized() : super(const Stream.empty(), (_) {}, () {});

  @override
  Future<int?> statSftp(String remotePath) async => 2048;

  @override
  Future<Map> subscribe(void Function(Map notification) onNotification) async => {'seq': 1, 'terminals': []};

  @override
  Future<dynamic> call(String method, [Map<String, dynamic> params = const {}]) async {
    if (method == 'machine.list') return {'machines': []};
    if (method == 'doc.get') return {'version': 0, 'value': null};
    throw HcError('not_found', method);
  }
}

void main() {
  test('an id says when it was sent, whatever follows the seconds', () {
    for (final id in [idAt(5), '${idAt(5)}-1', '${idAt(5)}_4242']) {
      expect(file(id).sentAt, at(5).add(const Duration(milliseconds: 999)), reason: id);
    }
    expect(file('d1').sentAt, isNull);
    expect(file('17984000001').sentAt, isNull);
  });

  group('placed by time', () {
    final items = <ChatItem>[
      ChatMessage('u', at(10), 'send it', mine: true),
      ChatCommands([ChatCommand('c1', at(20), 'Bash', {}), ChatCommand('c2', at(40), 'Bash', {})]),
      ChatNote('n', null, NoteKind.info, 'no time'),
      ChatMessage('a', at(50), 'sent', mine: false),
    ];
    List<String> ids(({List<ChatItem> items, List<Delivery> out}) p) => [for (final i in p.items) i.id];

    test('at the end of the turn it was sent in, before the next user message', () {
      expect(ids(placeFiles(items, [file(idAt(20))])), ['u', 'c1', 'n', 'a', 'file:${idAt(20)}']);
      expect(ids(placeFiles(items, [file(idAt(60)), file('${idAt(60)}-2')])).skip(4), ['file:${idAt(60)}', 'file:${idAt(60)}-2']);
      final withNext = [...items, ChatMessage('u2', at(60), 'thanks', mine: true), ChatMessage('a2', at(70), 'np', mine: false)];
      expect(ids(placeFiles(withNext, [file(idAt(20))])), ['u', 'c1', 'n', 'a', 'file:${idAt(20)}', 'u2', 'a2']);
      expect(ids(placeFiles(withNext, [file(idAt(65))])), ['u', 'c1', 'n', 'a', 'u2', 'a2', 'file:${idAt(65)}']);
    });

    test("one of an earlier conversation isn't in this one", () {
      final p = placeFiles(items, [file(idAt(5))]);
      expect(p.items, hasLength(4));
      expect(p.out.single.id, idAt(5));
    });

    test('with no times to go by it is last, and with nothing said it has no place', () {
      expect(ids(placeFiles([items[2]], [file(idAt(5))])), ['n', 'file:${idAt(5)}']);
      expect(placeFiles(const [], [file(idAt(5))]).out, hasLength(1));
    });
  });

  late List<String> log;
  late HerdrClientService client;
  late Map<String, String> labels;

  void label(String id, String path) {
    labels = {...labels, '${Delivery.label}.$id': path};
    client.handleNotificationForTesting(m, {
      'method': 'event',
      'params': {'type': 'labels', 'terminal': 't1', 'data': {'labels': labels}},
    });
  }

  Future<void> open(WidgetTester tester, {Map<String, String> sent = const {}}) async {
    TerminalScreen.clearDraftsForTesting();
    labels = sent;
    client = HerdrClientService()
      ..load(await SharedPreferences.getInstance())
      ..setMachines([m], [])
      ..configure(m, connect: false)
      ..resetForTesting(m, [
        {
          'address': 't1', 'state': 'live', 'cwd': '/x', 'turn': 0, 'labels': sent,
          'status': {'app': 'claude-code', 'state': 'idle'}, 'foreground': {'pid': 7, 'name': 'claude', 'cwd': '/x'},
        }
      ])
      ..selectPane('t1')
      ..setConnectedForTesting(m, true)
      ..chatExec = (argv) async {
        final have = argv[5] == 's1' ? int.parse(argv[6]) : 0;
        return (
          code: 0,
          out: 'chat s1 ${have + 1} ${log.length} x ${have > 0 ? 'more' : 'reset'}\n${log.skip(have).map((l) => '$l\n').join()}',
          err: '',
          truncated: false
        );
      };
    await tester.pumpWidget(MaterialApp(home: TerminalScreen(client: client)));
    for (var i = 0; i < 4; i++) {
      await tester.pump();
    }
  }

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 2));
  }

  setUp(() {
    SharedPreferences.setMockInitialValues({'last_seen_changelog': changelog.first.$1});
    log = [line('user', 'u1', 10, 'Send me the report'), said('a1', 30, 'Here it is')];
  });

  testWidgets('a card shows at the end of its turn and counts as seen; one from before has the banner', (tester) async {
    await open(tester, sent: {'${Delivery.label}.${idAt(20)}-1': '/p/report.pdf', '${Delivery.label}.${idAt(1)}-1': '/p/old.pdf'});
    expect(find.byType(ChatFileCard), findsOneWidget);
    final card = tester.getTopLeft(find.text('report.pdf')).dy;
    expect(card, greaterThan(tester.getTopLeft(find.textContaining('Here it is')).dy));
    final byName = {for (final d in client.deliveriesOf(m, 't1')) d.name: d};
    expect(client.isFileSeen(byName['report.pdf']!), isTrue);
    expect(client.isFileSeen(byName['old.pdf']!), isFalse);
    expect(find.descendant(of: find.byType(ChatView), matching: find.text('old.pdf')), findsNothing);
    expect(find.text('old.pdf'), findsOneWidget);
    await tester.tap(find.byTooltip('Dismiss'));
    await tester.pump();
    expect(find.text('old.pdf'), findsNothing);
    expect(find.text('report.pdf'), findsOneWidget);
    await close(tester);

    // Seen stays seen in another run of the app, and goes with its label.
    final again = HerdrClientService()..load(await SharedPreferences.getInstance());
    expect(again.isFileSeen(byName['old.pdf']!), isTrue);
    client.resetForTesting(m, [{'address': 't1', 'state': 'live', 'labels': {}}]);
    expect(client.isFileSeen(byName['old.pdf']!), isFalse);
  });

  testWidgets('one that comes while scrolled back is said, and jumped to', (tester) async {
    log = [line('user', 'u1', 10, 'Go'), for (var i = 0; i < 40; i++) said('a$i', 20 + i, 'Reply $i')];
    await open(tester);
    await tester.drag(find.byType(ChatView), const Offset(0, 500));
    await tester.pump(const Duration(seconds: 1));
    label('${idAt(100)}-1', '/p/new.apk');
    await tester.pump();
    expect(find.text('new.apk'), findsNothing);
    expect(client.isFileSeen(client.deliveriesOf(m, 't1').single), isFalse);
    await tester.tap(find.text('New file'));
    await tester.pump();
    await tester.pump();
    expect(find.text('new.apk'), findsOneWidget);
    await close(tester);
  });

  testWidgets('one that is gone says so instead of offering to open', (tester) async {
    await open(tester, sent: {'${Delivery.label}.${idAt(20)}-1': '/p/report.pdf'});
    final errors = <String>[];
    client.onError = errors.add;
    client.onDownload = (d, sink) async => throw const FileSystemException('No such file');
    await tester.runAsync(() => client.openDelivery(client.deliveriesOf(m, 't1').single));
    await tester.pump();
    expect(find.text('No longer there'), findsOneWidget);
    expect(find.text('Open'), findsNothing);
    expect(errors.single, contains('no longer on'));
    await close(tester);
  });

  testWidgets('one labelled with only its path is asked its size', (tester) async {
    await open(tester);
    await client.connectForTesting(m, _Sized());
    final d = file(idAt(20));
    await client.measure(d);
    expect(d.sizeLabel, '2 KB');
    await close(tester);
  });

  testWidgets('a picture shows, kept apart from the next one at its path', (tester) async {
    const png = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==';
    await open(tester);
    final (a, b) = (file(idAt(20), 'shot.png'), file(idAt(25), 'shot.png'));
    client.cacheAttachment(m, '${a.remotePath}#${a.id}', Uint8List.fromList(base64Decode(png)));
    expect(client.cachedPreview(b), isNull);
    label(idAt(20), a.remotePath);
    await tester.pump();
    await tester.pump();
    final card = find.byType(ChatFileCard);
    expect(find.descendant(of: card, matching: find.byType(Image)), findsOneWidget);
    expect(find.descendant(of: card, matching: find.byTooltip('Download')), findsNothing);
    expect(find.descendant(of: card, matching: find.text('Open')), findsNothing);
    final inkWell = tester.widget<InkWell>(find.descendant(of: card, matching: find.byType(InkWell)));
    inkWell.onTap!();
    await tester.pumpAndSettle();
    expect(find.byType(AttachedImageView), findsOneWidget);
    await close(tester);
  });

  testWidgets('document starts with Download, shows cancelable progress wheel, and switches to Open', (tester) async {
    await open(tester, sent: {'${Delivery.label}.${idAt(20)}-1': '/p/report.pdf'});
    final d = client.deliveriesOf(m, 't1').single;
    final errors = <String>[];
    client.onError = errors.add;

    expect(find.byTooltip('Download'), findsOneWidget);
    expect(find.text('Open'), findsNothing);

    final gate = Completer<void>();
    client.onDownload = (delivery, sink) async {
      delivery.progress.value = 0.4;
      sink.add([1, 2, 3]);
      await gate.future;
    };

    // Start download via button and cancel mid-flight.
    await tester.tap(find.byTooltip('Download'));
    await tester.pump();
    expect(d.progress.value, isNotNull);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.byTooltip('Stop download'), findsOneWidget);

    await tester.tap(find.byTooltip('Stop download'));
    await tester.pump();
    expect(d.progress.value, isNull);
    expect(find.byTooltip('Download'), findsOneWidget);
    expect(errors, isEmpty);
    gate.complete();
    await tester.pump();

    // Now download to completion and confirm button becomes Open.
    String? savedPath;
    client.onDownload = (delivery, sink) async {
      delivery.progress.value = 0.8;
      sink.add([1, 2, 3, 4]);
    };
    await tester.runAsync(() async {
      savedPath = await client.downloadDelivery(d);
    });
    await tester.pump();
    expect(savedPath, isNotNull);
    expect(File(savedPath!).existsSync(), isTrue);
    expect(find.text('Open'), findsOneWidget);
    expect(find.byTooltip('Download'), findsNothing);
    File(savedPath!).deleteSync();
    await close(tester);
  });
}
