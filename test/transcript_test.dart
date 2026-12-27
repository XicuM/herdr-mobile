import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_mobile/models/transcript.dart';
import 'package:herdr_mobile/services/chat_feed.dart';

String entry(String type, String id, String? parent, Object? content, [Map extra = const {}]) => jsonEncode({
      'parentUuid': parent,
      'type': type,
      'uuid': id,
      if (content != null) 'message': {'role': type, if (type == 'assistant') 'id': 'm-$id', 'content': content},
      ...extra,
    });
String user(String id, String? parent, String text, [Map extra = const {}]) => entry('user', id, parent, text, extra);
String agent(String id, String? parent, String text, {String? message}) => jsonEncode({
      'parentUuid': parent,
      'type': 'assistant',
      'uuid': id,
      'message': {'id': message ?? 'm-$id', 'content': [{'type': 'text', 'text': text}]},
    });
String call(String id, String? parent, String tool, String command, {String? message}) => jsonEncode({
      'parentUuid': parent,
      'type': 'assistant',
      'uuid': id,
      'message': {
        'id': message ?? 'm-$id',
        'content': [{'type': 'tool_use', 'id': tool, 'name': 'Bash', 'input': {'command': command}}]
      },
    });
String result(String id, String? parent, String tool, Object? content, {bool error = false}) => jsonEncode({
      'parentUuid': parent,
      'type': 'user',
      'uuid': id,
      'message': {'content': [{'type': 'tool_result', 'tool_use_id': tool, 'content': content, 'is_error': error}]},
    });

/// The items as short lines, to compare whole conversations.
List<String> say(List<ChatItem> items) => [
      for (final i in items)
        switch (i) {
          ChatMessage() => '${i.mine ? 'me' : 'it'}: ${i.text}${i.queued ? ' (queued)' : ''}',
          ChatCommand() => '\$ ${i.summary} -> ${i.output}${i.failed ? ' (failed)' : ''}',
          ChatCommands() => '${i.commands.length} commands',
          ChatNote(kind: NoteKind.rewound) => 'rewound: ${say(i.items)}',
          ChatNote() => '${i.kind.name}: ${i.title}',
        }
    ];

void main() {
  test('Parallel calls each get their own result, on or off the last branch', () {
    expect(
        say(parseTranscript([
          user('u1', null, 'go'),
          call('a1', 'u1', 't1', 'one', message: 'm'),
          call('a2', 'a1', 't2', 'two', message: 'm'),
          call('a3', 'a2', 't3', 'three', message: 'm'),
          result('r2', 'a2', 't2', 'TWO'),
          result('r1', 'a1', 't1', 'ONE', error: true),
          result('r3', 'a3', 't3', [{'type': 'text', 'text': 'THREE'}]),
          agent('a4', 'r1', 'done'), // on the first call's branch
        ])),
        ['me: go', '\$ one -> ONE (failed)', '\$ two -> TWO', '\$ three -> THREE', 'it: done']);
  });

  test('A rewound branch folds where it was, and what replaced it follows', () {
    expect(
        say(parseTranscript([
          user('u1', null, 'hi'),
          agent('a1', 'u1', 'hello'),
          user('u2', 'a1', 'wrong'),
          call('a2', 'u2', 't1', 'rm x'),
          result('r1', 'a2', 't1', 'ok'),
          user('u3', 'a1', 'right'),
          agent('a3', 'u3', 'yes'),
        ])),
        ['me: hi', 'it: hello', r'rewound: [me: wrong, $ rm x -> ok]', 'me: right', 'it: yes']);
  });

  test('A branch whose fork is not loaded shows, since it cannot be judged', () {
    expect(say(parseTranscript([user('u2', 'missing', 'maybe'), user('u3', 'missing', 'last')])), ['me: maybe', 'me: last']);
  });

  test('Messages sent while it works wait, then are where it read them', () {
    final queued = [
      user('u1', null, 'go'),
      jsonEncode({'type': 'queue-operation', 'operation': 'enqueue', 'timestamp': '1', 'content': 'also this'}),
      jsonEncode({'type': 'queue-operation', 'operation': 'enqueue', 'timestamp': '2', 'content': 'and that'}),
    ];
    expect(say(parseTranscript(queued)), ['me: go', 'me: also this (queued)', 'me: and that (queued)']);
    expect(
        say(parseTranscript([
          ...queued,
          jsonEncode({'type': 'queue-operation', 'operation': 'remove', 'content': 'also this'}),
          entry('attachment', 'q1', 'u1', null, {
            'attachment': {'type': 'queued_command', 'prompt': 'also this', 'commandMode': 'prompt', 'origin': {'kind': 'human'}}
          }),
          agent('a1', 'q1', 'ok'),
          jsonEncode({'type': 'queue-operation', 'operation': 'dequeue'}),
          user('u2', 'a1', 'and that'),
        ])),
        ['me: go', 'me: also this', 'it: ok', 'me: and that']);
  });

  test('Compaction, commands, shell lines, errors and events', () {
    expect(
        say(parseTranscript([
          user('u1', null, 'old'),
          entry('system', 's1', null, null, {'subtype': 'compact_boundary', 'logicalParentUuid': 'u1', 'content': 'Conversation compacted'}),
          user('u2', 's1', 'This session is being continued', {'isCompactSummary': true}),
          user('u3', 'u2', '<local-command-caveat>x</local-command-caveat>', {'isMeta': true}),
          user('u4', 'u3', '<command-name>/model</command-name>\n<command-args>opus</command-args>'),
          user('u5', 'u4', '<local-command-stdout>Set to \x1b[1mopus\x1b[22m</local-command-stdout>'),
          user('u6', 'u5', '<bash-input>ls</bash-input>'),
          user('u7', 'u6', '<bash-stdout>a</bash-stdout><bash-stderr>b</bash-stderr>'),
          user('u8', 'u7', '<task-notification><summary>Build ended</summary></task-notification>', {'origin': {'kind': 'task-notification'}}),
          entry('assistant', 'a1', 'u8', [{'type': 'text', 'text': 'Login expired'}], {'isApiErrorMessage': true}),
          entry('assistant', 'a2', 'a1', [{'type': 'thinking', 'thinking': 'hm'}, {'type': 'thinking', 'thinking': ''}]),
          user('u9', 'a2', 'in <b>tags</b>'),
        ])),
        [
          'me: old', 'compacted: Conversation compacted', 'compacted: Summary of the conversation so far', 'me: /model opus',
          'info: Set to opus', '\$ ls -> a\nb', 'event: Build ended', 'error: Login expired', 'thinking: Thought', 'me: in <b>tags</b>',
        ]);
  });

  test('What it does not know is shown as such, never dropped', () {
    final items = parseTranscript([
      entry('assistant', 'a1', null, [{'type': 'hologram', 'x': 'secret'}]),
      entry('user', 'u1', 'a1', [{'type': 'document', 'title': 'spec'}, {'type': 'text', 'text': 'read it'}]),
      entry('narrator', 'n1', 'u1', 'meanwhile'),
      entry('assistant', 'a2', 'n1', 7),
      entry('assistant', 'a3', 'a2', [{'type': 'text', 'text': {'new': 'shape'}}]),
      '{"type":"user","mess',
      jsonEncode({'type': 'mode', 'mode': 'auto'}),
    ]);
    expect(items.map((i) => i is ChatNote ? i.kind : null),
        [NoteKind.unsupported, NoteKind.unsupported, null, NoteKind.unsupported, NoteKind.unsupported, NoteKind.unsupported, NoteKind.unsupported]);
    expect((items.first as ChatNote).body, contains('secret'));
    expect((items.last as ChatNote).body, contains('"mess'));
  });

  test('A command that went to the background says how it ended', () {
    String went(String id, String parent, String tool, String task) =>
        jsonEncode({...jsonDecode(result(id, parent, tool, 'Command running in background')), 'toolUseResult': {'backgroundTaskId': task}});
    final items = parseTranscript([
      for (final n in [1, 2, 3]) ...[call('a$n', null, 't$n', 'job $n'), went('r$n', 'a$n', 't$n', 'b$n')],
      user('e1', 'r3', '<task-notification>\n<task-id>b1</task-id>\n<status>failed</status>\n<summary>x</summary>\n</task-notification>'),
      jsonEncode({'type': 'assistant', 'uuid': 's', 'parentUuid': 'e1', 'message': {'id': 's', 'content': [
        {'type': 'tool_use', 'id': 'ts', 'name': 'TaskStop', 'input': {'task_id': 'b2'}}]}}),
      result('sr', 's', 'ts', 'stopped'),
    ]).whereType<ChatCommand>().toList();
    expect([for (final c in items.take(3)) (c.task, c.taskEnd)], [('b1', 'failed'), ('b2', 'stopped'), ('b3', null)]);
  });

  test('A result whose call is further back shows by itself', () {
    expect(say(parseTranscript([result('r1', 'gone', 't1', 'out')])), ['\$  -> out']);
  });

  // Every message and command in this computer's own transcripts, counted from the raw JSON, is shown once.
  final home = Platform.environment['HOME'] ?? '';
  final projects = Directory('$home/.claude/projects');
  final files = projects.existsSync()
      ? [for (final d in projects.listSync().whereType<Directory>()) ...d.listSync().whereType<File>().where((f) => f.path.endsWith('.jsonl'))]
      : <File>[];
  test('Real transcripts show everything exactly once', () {
    for (final f in files) {
      final lines = f.readAsLinesSync();
      final raw = [for (final l in lines) if (l.startsWith('{') && l.endsWith('}')) jsonDecode(l) as Map];
      final said = <String>[], asked = <String>[], ran = <String>[], results = <String>{};
      for (final e in raw) {
        if (e['isSidechain'] == true) continue;
        final c = (e['message'] as Map?)?['content'];
        if (e['type'] == 'assistant') {
          for (final b in c) {
            if (b['type'] == 'text' && '${b['text']}'.trim().isNotEmpty && e['isApiErrorMessage'] != true) said.add(b['text']);
            if (b['type'] == 'tool_use') ran.add(b['id']);
          }
        } else if (e['type'] == 'user') {
          if (c is List) results.addAll([for (final b in c) if (b['type'] == 'tool_result') b['tool_use_id']]);
          if (c is String && !c.startsWith('<') && e['isMeta'] != true && e['isCompactSummary'] != true &&
              (e['origin']?['kind'] ?? 'human') == 'human') {
            asked.add(c);
          }
        } else if (e['attachment']?['type'] == 'queued_command' && e['attachment']['origin']?['kind'] == 'human') {
          asked.add(e['attachment']['prompt']);
        }
      }
      final flat = <ChatItem>[];
      void walk(List<ChatItem> items) {
        for (final i in items) {
          flat.add(i);
          if (i is ChatNote) walk(i.items);
        }
      }
      walk(parseTranscript(lines));
      final name = f.path.split('/').last;
      expect(flat.map((i) => i.id).toSet().length, flat.length, reason: '$name: ids are unique');
      expect([for (final i in flat) if (i is ChatMessage && !i.mine) i.text], said, reason: '$name: replies');
      expect([for (final i in flat) if (i is ChatMessage && i.mine && !i.queued && !i.text.startsWith('/')) i.text],
          asked.where((t) => !t.startsWith('/')), reason: '$name: prompts');
      expect([for (final i in flat) if (i is ChatCommand && !i.byUser) i.id], ran, reason: '$name: commands');
      expect({for (final i in flat) if (i is ChatCommand && !i.byUser && i.done) i.id}, results, reason: '$name: results');
      expect([for (final i in flat) if (i is ChatNote && i.kind == NoteKind.unsupported) i.title], isEmpty, reason: '$name: all understood');
      // ignore: avoid_print
      print('$name: ${said.length} replies, ${asked.length} prompts, ${ran.length} commands');
    }
  }, skip: files.isEmpty);

  group('ChatFeed', () {
    late Directory dir;
    late File log;
    final p = pid;
    Future<ExecResult> run(List<String> argv) async {
      final r = await Process.run(argv.first, argv.sublist(1), environment: {'HOME': dir.path});
      return (code: r.exitCode, out: r.stdout as String, err: r.stderr as String, truncated: false);
    }

    void session(String id) {
      File('${dir.path}/.claude/sessions/$p.json')
        ..createSync(recursive: true)
        ..writeAsStringSync(jsonEncode({'pid': p, 'sessionId': id, 'cwd': '/x'}));
      log = File('${dir.path}/.claude/projects/-x/$id.jsonl')..createSync(recursive: true);
    }

    setUp(() => dir = Directory.systemTemp.createTempSync('chat_feed'));
    tearDown(() => dir.deleteSync(recursive: true));

    test('follows appended lines, a half-written one, /clear and a rewrite', () async {
      session('s-1');
      final feed = ChatFeed(pid: () => p, exec: run);
      await feed.poll();
      expect(feed.state, ChatState.empty);
      log.writeAsStringSync('${user('u1', null, 'hi')}\n');
      await feed.poll();
      expect(say(feed.items), ['me: hi']);
      final next = agent('a1', 'u1', 'héllo ☃');
      log.writeAsStringSync(next.substring(0, 20), mode: FileMode.append);
      await feed.poll();
      expect(say(feed.items), ['me: hi']);
      log.writeAsStringSync('${next.substring(20)}\n', mode: FileMode.append);
      await feed.poll();
      expect(say(feed.items), ['me: hi', 'it: héllo ☃']);
      // Rewritten in place, as long as before: the checksum tells.
      log.writeAsStringSync('${user('u1', null, 'hi')}\n${agent('a9', 'u1', 'other')}\n');
      await feed.poll();
      expect(say(feed.items), ['me: hi', 'it: other']);
      session('s-2');
      log.writeAsStringSync('${user('n1', null, 'fresh')}\n');
      await feed.poll();
      expect(say(feed.items), ['me: fresh']);
      feed.dispose();
    });

    test('pages back to the start without a gap or a repeat, leaving pictures out', () async {
      session('s-1');
      const count = 1003;
      log.writeAsStringSync([
        for (var i = 0; i < count; i++)
          '${i == 1000 ? entry('user', 'u$i', 'u${i - 1}', [{'type': 'image', 'source': {'type': 'base64', 'data': 'A' * 5000}}, {'type': 'text', 'text': '$i'}]) : user('u$i', i == 0 ? null : 'u${i - 1}', '$i')}\n'
      ].join());
      var bytes = 0;
      final feed = ChatFeed(pid: () => p, exec: (a) async {
        final r = await run(a);
        if (bytes == 0) bytes = r.out.length;
        expect(r.out, isNot(contains('AAAA')));
        return r;
      });
      await feed.poll();
      expect(feed.items.length, ChatFeed.pageLines);
      while (feed.hasEarlier) {
        await feed.loadEarlier();
      }
      expect([for (final i in feed.items) (i as ChatMessage).text], [for (var i = 0; i < count; i++) '$i']);
      expect((feed.items[1000] as ChatMessage).images, 1);
      feed.dispose();
    });

    test('says when there is no session, when a read is short, and recovers', () async {
      final feed = ChatFeed(pid: () => p, exec: run);
      await feed.poll();
      expect(feed.state, ChatState.unavailable);
      session('s-1');
      log.writeAsStringSync('${user('u1', null, 'hi')}\n');
      await feed.poll();
      expect(feed.state, ChatState.ready);
      feed.dispose();

      var cut = true;
      final short = ChatFeed(pid: () => p, exec: (a) async {
        final r = await run(a);
        return cut ? (code: 0, out: r.out.split('\n').first, err: '', truncated: false) : r;
      });
      await short.poll();
      expect(short.items, isEmpty);
      cut = false;
      await short.poll();
      expect(say(short.items), ['me: hi']);
      cut = true;
      log.writeAsStringSync('${user('u2', 'u1', 'more')}\n', mode: FileMode.append);
      await short.poll();
      await short.poll();
      expect(short.stale, isTrue);
      cut = false;
      await short.poll();
      expect(short.stale, isFalse);
      expect(say(short.items), ['me: hi', 'me: more']);
      short.dispose();
    });

    test('too much for one read takes smaller pages', () async {
      session('s-1');
      log.writeAsStringSync([for (var i = 0; i < 500; i++) '${user('u$i', i == 0 ? null : 'u${i - 1}', '$i')}\n'].join());
      final feed = ChatFeed(pid: () => p, exec: (a) async {
        final r = await run(a);
        return (code: 0, out: r.out, err: '', truncated: r.out.split('\n').length > 100);
      });
      await feed.poll();
      await feed.poll();
      expect(feed.items.length, ChatFeed.pageLines ~/ 4);
      expect((feed.items.last as ChatMessage).text, '499');
      feed.dispose();
    });

    test('a sent message waits until the transcript has it, twice when sent twice', () async {
      session('s-1');
      log.writeAsStringSync('${user('u1', null, 'yes')}\n');
      final feed = ChatFeed(pid: () => p, exec: run);
      await feed.poll();
      feed.sending('yes');
      feed.sending('yes');
      await feed.poll();
      expect(feed.pending.length, 2); // the old one isn't it
      log.writeAsStringSync('${user('u2', 'u1', 'yes\n')}\n', mode: FileMode.append);
      await feed.poll();
      expect(feed.pending.length, 1);
      log.writeAsStringSync('${user('u3', 'u2', 'yes')}\n', mode: FileMode.append);
      await feed.poll();
      expect(feed.pending, isEmpty);
      feed.dispose();
    });
  }, skip: Platform.isWindows);
}
