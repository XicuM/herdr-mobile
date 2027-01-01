// What makes sending safe to try again: the scripts of `Outbox` in a real sh, with a herdr-core made up here,
// and a link that's slow but not dead.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_mobile/services/chat_feed.dart' show ExecResult;
import 'package:herdr_mobile/services/hc.dart';
import 'package:herdr_mobile/services/outbox.dart';

void main() {
  late Directory home;
  setUp(() async {
    home = await Directory.systemTemp.createTemp('outbox');
    final bin = await Directory('${home.path}/bin').create();
    // Types what it's told in a file, after as long as `delay` says; `reply` is its answer, if not a good one.
    final core = File('${bin.path}/herdr-core');
    await core.writeAsString(r'''#!/bin/sh
if [ "$1" = put ]; then cp "$4" "$HOME/landed"; echo '{"path":"/f/'"${4##*/}"'"}'; exit 0; fi
IFS= read -r hello; echo '{"id":0,"result":{}}'
IFS= read -r send
[ -f "$HOME/reply" ] && { cat "$HOME/reply"; exit 0; }
printf '%s\n' "$send" >>"$HOME/typed"
[ -f "$HOME/delay" ] && sleep "$(cat "$HOME/delay")"
echo '{"id":1,"jsonrpc":"2.0","result":{"turn":0}}'
''');
    await Process.run('chmod', ['+x', core.path]);
  });
  tearDown(() => home.delete(recursive: true));

  Future<Process> start(List<String> argv, List<int> input) async {
    final p = await Process.start(argv.first, argv.sublist(1),
        environment: {'HOME': home.path, 'PATH': '${home.path}/bin:${Platform.environment['PATH']}'});
    p.stdin.add(input);
    p.stdin.close().ignore(); // one that ends without reading it breaks the pipe
    return p;
  }

  Future<ExecResult> run(List<String> argv, [List<int> input = const []]) async {
    final p = await start(argv, input);
    final out = p.stdout.transform(utf8.decoder).join(), err = p.stderr.transform(utf8.decoder).join();
    return (code: await p.exitCode, out: await out, err: await err, truncated: false);
  }

  Future<Handed> send(String id, String text) async =>
      Outbox.handed(await run(Outbox.sendArgv(id), Outbox.sendInput('t1', text)));
  List<String> typed() {
    final f = File('${home.path}/typed');
    if (!f.existsSync()) return [];
    return [for (final l in f.readAsLinesSync()) (jsonDecode(l) as Map)['params']['text'] as String];
  }

  const tricky = '-n "it\'s" \$(touch x) `y` \\n %s\nsecond ñ 🎉';

  test('a message tried again is typed once, and another with its words is its own', () async {
    final id = Outbox.newId();
    expect(await send(id, tricky), Handed.sent);
    expect(await send(id, tricky), Handed.sent);
    expect(typed(), [tricky]);
    expect(await send(Outbox.newId(), tricky), Handed.sent);
    expect(typed(), [tricky, tricky]);
  });

  test('one tried again while the first try is under way is typed once', () async {
    await File('${home.path}/delay').writeAsString('1');
    final id = Outbox.newId();
    expect(await Future.wait([send(id, 'Once'), send(id, 'Once'), send(id, 'Once')]), everyElement(Handed.sent));
    expect(typed(), ['Once']);
  });

  test('one cut short before herdr-core was asked is sent by the next try, and after it is not', () async {
    Future<Directory> claim(String id) =>
        Directory('${home.path}/.cache/herdr-mobile/sent/$id').create(recursive: true);
    final gone = await Process.start('true', const []);
    await gone.exitCode;
    final before = Outbox.newId(), atOnce = Outbox.newId(), after = Outbox.newId();
    await File('${(await claim(before)).path}/pid').writeAsString('${gone.pid}');
    await claim(atOnce); // not even its pid
    final asked = await claim(after);
    await File('${asked.path}/pid').writeAsString('${gone.pid}');
    await File('${asked.path}/asked').create();
    expect(await Future.wait([send(before, 'Before'), send(atOnce, 'At once'), send(after, 'After')]),
        everyElement(Handed.sent));
    expect(typed(), unorderedEquals(['Before', 'At once']));
  });

  test('one refused says why, and can be tried again', () async {
    final reply = File('${home.path}/reply');
    await reply.writeAsString('{"error":{"code":-32000,"data":{"kind":"blocked"},"message":"it asks"},"id":1}\n');
    final id = Outbox.newId();
    await expectLater(send(id, 'Later'), throwsA(isA<HcError>().having((e) => e.kind, 'kind', 'blocked')));
    await reply.delete();
    expect(await send(id, 'Later'), Handed.sent);
    expect(typed(), ['Later']);
  });

  test('where messages cannot be counted, it says so and types nothing', () async {
    await File('${home.path}/.cache').writeAsString('not a folder');
    expect(await send(Outbox.newId(), 'Hi'), Handed.unable);
    expect(typed(), isEmpty);
    expect(Outbox.handed((code: -1, out: '', err: '', truncated: true)), Handed.again);
  });

  test('a file goes in pieces, each once, from where it was left', () async {
    final bytes = Uint8List.fromList([for (var i = 0; i < 1000; i++) i % 256]);
    final id = Outbox.newId();
    Future<String> put(int at, int end) async =>
        (await run(Outbox.putArgv(id, 'a.bin', at, 1000, 't1'), bytes.sublist(at, end))).out.trim();
    expect(await put(0, 400), 'more 400');
    expect(await put(0, 400), 'more 400'); // its answer was lost
    expect(await put(700, 1000), 'more 400'); // not where it is
    final done = await put(400, 1000);
    expect(done, 'done\n{"path":"/f/a.bin"}');
    expect(await File('${home.path}/landed').readAsBytes(), bytes);
    await File('${home.path}/landed').delete();
    expect(await put(400, 1000), done); // put beside the terminal once
    expect(File('${home.path}/landed').existsSync(), isFalse);
  });

  test('pieces grow on a quick connection and shrink on a slow one', () {
    expect(Outbox.nextPiece(Outbox.firstPiece, const Duration(milliseconds: 100)), Outbox.firstPiece * 2);
    expect(Outbox.nextPiece(Outbox.maxPiece, Duration.zero), Outbox.maxPiece);
    expect(Outbox.nextPiece(Outbox.minPiece, const Duration(seconds: 9)), Outbox.minPiece);
  });

  test('what comes packed is what was written, with its exit code', () async {
    final p = await start(Packed.argv(['sh', '-c', r'printf "a\nb\n\n"; exit 7']), const []);
    final out = [for (final b in await p.stdout.toList()) ...b];
    expect(out.take(2), [0x1f, 0x8b]);
    final (raw, code) = Packed.open(out, await p.exitCode);
    expect((utf8.decode(raw), code), ('a\nb\n\n', 7));
    final plain = Packed.open(utf8.encode('plain'), 3); // no gzip there
    expect((utf8.decode(plain.$1), plain.$2), ('plain', 3));
  });

  test('a slow answer is waited for while anything comes, and not when nothing does', () async {
    final wire = StreamController<Uint8List>();
    final link = HcLink(wire.stream, (_) {}, () {});
    const silence = Duration(milliseconds: 200);
    final answer = Completer<int>();
    // Part of one large frame after another.
    final busy = Timer.periodic(const Duration(milliseconds: 50), (_) => wire.add(Uint8List.fromList([1])));
    Timer(const Duration(milliseconds: 900), () => answer.complete(1));
    expect(await link.patiently(answer.future, silence), 1);
    busy.cancel();
    await expectLater(link.patiently(Completer<int>().future, silence), throwsA(isA<TimeoutException>()));
  });
}
