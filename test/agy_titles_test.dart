import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_mobile/services/hc.dart';
import 'package:herdr_mobile/services/herdr_client.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _m = 'me@home';

class _FakeCore extends HcLink {
  _FakeCore(this.answer) : super(const Stream.empty(), (_) {}, () {});
  final Object? Function(String method, Map params) answer;
  void Function(int kind, Uint8List payload)? _events;

  @override
  final Future<String?> done = Completer<String?>().future;

  @override
  Future<dynamic> call(String method, [Map<String, dynamic> params = const {}]) async {
    if (answer(method, params) case final Object res) return res;
    return switch (method) {
      'events.subscribe' => {'channel': 1, 'terminals': const []},
      'machine.list' => {'machines': const []},
      'machine.exec' => {'code': 0, 'stdout': '', 'stderr': ''},
      _ => {},
    };
  }

  @override
  void listen(int channel, void Function(int kind, Uint8List payload) onFrame) {
    if (channel == 1) _events = onFrame;
  }

  void emit(Map event) {
    _events?.call(HcLink.data, Uint8List.fromList(utf8.encode('${jsonEncode(event)}\n')));
  }

  @override
  void send(int channel, int kind, List<int> payload) {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('HerdrClientService.agyTitlesScript', () {
    test('reads title, falls back to collapsed preview, and returns empty for non-agy PIDs', () async {
      final hasProc = Directory('/proc/self/fd').existsSync();
      final hasPython = Process.runSync('sh', ['-c', 'command -v python3 >/dev/null 2>&1']).exitCode == 0;
      if (!hasProc || !hasPython) return;

      final dir = Directory.systemTemp.createTempSync('agy_titles_test');
      addTearDown(() => dir.deleteSync(recursive: true));
      final presenceDir = Directory('${dir.path}/presence')..createSync(recursive: true);
      final convDir = Directory('${dir.path}/conversations')..createSync(recursive: true);
      final lockFile = File('${presenceDir.path}/conv-1.lock')..writeAsStringSync('');
      final dbFile = File('${convDir.path}/conv-2.db')..writeAsStringSync('');
      final summaryDb = '${dir.path}/conversation_summaries.db';

      final init = Process.runSync('python3', [
        '-c',
        '''
import sqlite3, sys
con = sqlite3.connect(sys.argv[1])
con.execute("CREATE TABLE conversation_summaries (conversation_id TEXT PRIMARY KEY, title TEXT NOT NULL DEFAULT '', preview TEXT NOT NULL DEFAULT '')")
con.execute("INSERT INTO conversation_summaries VALUES (?, ?, ?)", ("conv-1", "Explain missing antigravity tab description", "old preview"))
con.execute("INSERT INTO conversation_summaries VALUES (?, ?, ?)", ("conv-2", "", "Legacy summary\\nwith   newline"))
con.commit()
con.close()
''',
        summaryDb,
      ]);
      expect(init.exitCode, 0, reason: '${init.stderr}');

      // Spawn two background processes holding open fds on presence/conv-1.lock and conversations/conv-2.db.
      final p1 = await Process.start('sh', ['-c', 'exec 3<"\$1"; sleep 30', 'sh', lockFile.path]);
      final p2 = await Process.start('sh', ['-c', 'exec 3<"\$1"; sleep 30', 'sh', dbFile.path]);
      addTearDown(() {
        p1.kill();
        p2.kill();
      });
      await Future<void>.delayed(const Duration(milliseconds: 100));

      final res = Process.runSync(
        'sh',
        ['-c', HerdrClientService.agyTitlesScript, 'sh', '${p1.pid}', '${p2.pid}', '999999999'],
      );
      expect(res.exitCode, 0, reason: '${res.stderr}');
      final lines = '${res.stdout}'.split('\n');
      expect(lines.take(3).toList(), [
        'Explain missing antigravity tab description',
        'Legacy summary with newline',
        '',
      ]);
    });
  });

  group('HerdrClientService Antigravity title caching', () {
    test('fetches title, caches per (pid, turn), refreshes on turn change, and clears on exit', () async {
      SharedPreferences.setMockInitialValues({});
      var currentTitle = 'Fix tab titles';
      final agyCalls = <List<String>>[];
      final link = _FakeCore((method, p) {
        if (method != 'machine.exec') return null;
        final argv = (p['argv'] as List).cast<String>();
        if (argv.length >= 3 && argv[0] == 'sh' && argv[1] == '-c' && argv[2] == HerdrClientService.agyTitlesScript) {
          agyCalls.add(argv.sublist(4));
          return {
            'code': 0,
            'stdout': base64.encode(utf8.encode('$currentTitle\n')),
            'stderr': '',
          };
        }
        return {'code': 0, 'stdout': '', 'stderr': ''};
      });

      final client = HerdrClientService()..setMachines([_m], []);
      await client.connectForTesting(_m, link);

      final agyTerm = <String, dynamic>{
        'address': 't1',
        'state': 'live',
        'title': '',
        'cwd': '/src/app',
        'turn': 0,
        'labels': const {},
        'status': {'app': 'antigravity', 'state': 'idle'},
        'foreground': {'pid': 4242, 'name': 'agy', 'cwd': '/src/app'},
      };
      client.resetForTesting(_m, [agyTerm]);
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(agyCalls, [
        ['4242']
      ]);
      expect(client.snapshot!.panes.single.terminalTitle, 'Fix tab titles');

      // Rebuilding with the same (pid, turn) does not re-query.
      client.resetForTesting(_m, [agyTerm]);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(agyCalls, hasLength(1));

      // Turn change triggers a re-query and updates terminalTitle.
      currentTitle = 'Updated summary';
      link.emit({
        'method': 'event',
        'params': {
          'type': 'turn',
          'terminal': 't1',
          'data': {'turn': 1},
        },
      });
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(agyCalls, [
        ['4242'],
        ['4242'],
      ]);
      expect(client.snapshot!.panes.single.terminalTitle, 'Updated summary');

      // Leaving Antigravity drops the cached title immediately.
      link.emit({
        'method': 'event',
        'params': {
          'type': 'status',
          'terminal': 't1',
          'data': {'status': null},
        },
      });
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(client.snapshot!.panes.single.terminalTitle, '');
    });
  });
}
