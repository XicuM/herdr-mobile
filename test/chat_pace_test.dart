import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_mobile/models/session.dart';
import 'package:herdr_mobile/services/chat_feed.dart';
import 'package:herdr_mobile/services/herdr_client.dart';

void main() {
  var reads = 0, total = 1, fails = false;

  Future<ExecResult> exec(List<String> argv) async {
    reads++;
    if (fails) throw 'no answer';
    final have = argv[5] == 's1' ? int.parse(argv[6]) : 0;
    final lines = [
      for (var i = have + 1; i <= total; i++)
        jsonEncode({'type': 'user', 'uuid': 'u$i', 'message': {'role': 'user', 'content': 'Message $i'}})
    ];
    return (
      code: 0,
      out: 'chat s1 ${have + 1} $total x ${have == 0 ? 'reset' : 'more'}\n${lines.map((l) => '$l\n').join()}',
      err: '',
      truncated: false
    );
  }

  setUp(() {
    reads = 0;
    total = 1;
    fails = false;
  });

  /// How many reads [seconds] bring.
  Future<int> during(WidgetTester tester, int seconds) async {
    final before = reads;
    for (var i = 0; i < seconds; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
    return reads - before;
  }

  Future<ChatFeed> open(WidgetTester tester, String? status) async {
    final feed = ChatFeed(pid: () => 7, exec: exec)..agentIs(status, 1);
    addTearDown(feed.dispose);
    feed.start();
    await tester.pump();
    expect(feed.state, ChatState.ready);
    return feed;
  }

  for (final status in ['working', 'blocked', null]) {
    testWidgets('A chat is read every 2 s while its agent is $status', (tester) async {
      final feed = await open(tester, status);
      await during(tester, 20);
      expect(await during(tester, 32), 16);
      feed.stop();
    });
  }

  for (final status in ['idle', 'done']) {
    testWidgets('A chat is read every 16 s once its agent is $status and nothing is new', (tester) async {
      final feed = await open(tester, status);
      expect(await during(tester, 6), 3); // the last lines can come after the turn ends
      expect(await during(tester, 48), 3);
      feed.stop();
    });
  }

  testWidgets('On a slow connection reads leave it as long as they take', (tester) async {
    var begun = 0;
    final feed = ChatFeed(pid: () => 7, exec: (argv) async {
      begun++;
      await Future.delayed(const Duration(seconds: 7));
      return exec(argv);
    })..agentIs('working', 1);
    addTearDown(feed.dispose);
    feed.start();
    await during(tester, 60);
    expect(begun, inInclusiveRange(4, 5)); // not one after another
    feed.poll();
    expect(begun, inInclusiveRange(5, 6)); // one asked for doesn't wait
    feed.stop();
    await during(tester, 20);
  });

  testWidgets('News, a turn, a status or a read asked for bring back the 2 s', (tester) async {
    final feed = await open(tester, 'idle');
    await during(tester, 6);

    total = 2; // with no event, as when it's written on the computer
    expect(await during(tester, 16), 1);
    expect(feed.items.length, 2);
    expect(await during(tester, 6), 3);
    expect(await during(tester, 14), 0);

    var before = reads;
    feed.agentIs('done', 2); // a turn too short to be seen working
    expect(reads, before + 1); // at once
    expect(await during(tester, 6), 3);
    expect(await during(tester, 14), 0);

    feed.agentIs('idle', 2); // only seen
    expect(await during(tester, 1), 0);

    before = reads;
    feed.agentIs('working', 2);
    expect(reads, before + 1);
    expect(await during(tester, 20), 10);
    feed.agentIs('idle', 3);
    await during(tester, 7);
    expect(await during(tester, 12), 0);

    await feed.poll();
    expect(await during(tester, 7), greaterThanOrEqualTo(3));
    feed.stop();
  });

  testWidgets('A message on its way, a reset or a failing read keep the 2 s', (tester) async {
    final feed = await open(tester, 'idle');
    await during(tester, 6);

    final p = feed.sending('Never shown');
    expect(await during(tester, 20), 10);
    feed.failed(p, 'refused');
    expect(await during(tester, 32), 2);

    feed.startReset();
    expect(await during(tester, 4), 2);
    feed.finishReset();
    await during(tester, 16);

    fails = true;
    await during(tester, 16);
    expect(await during(tester, 20), 10);
    feed.stop();
  });

  testWidgets("The client tells an open chat its agent's status", (tester) async {
    SessionSnapshot snap(String status) => SessionSnapshot.fromJson({
          'workspaces': [{'workspace_id': 'w1', 'label': 'api', 'number': 1}],
          'tabs': [{'tab_id': 'w1:1', 'workspace_id': 'w1', 'label': 'main', 'number': 1}],
          'panes': [{'pane_id': 'p1', 'workspace_id': 'w1', 'tab_id': 'w1:1'}],
          'agents': [{'pane_id': 'p1', 'agent': 'claude', 'agent_status': status}],
        });
    final client = HerdrClientService()..chatExec = exec;
    addTearDown(client.dispose);
    client
      ..setMachines(['me@pc'], [])
      ..resetForTesting('me@pc', [
        {'address': 'p1', 'state': 'live', 'status': {'app': 'claude', 'state': 'idle'}, 'foreground': {'pid': 7, 'name': 'claude', 'cwd': '/x'}, 'cwd': '/x'}
      ])
      ..setSnapshotForTesting(snap('idle'));
    final feed = client.chatFeed('me@pc', 'p1')..start();
    await during(tester, 7);
    expect(await during(tester, 12), 0);
    final before = reads;
    client.setSnapshotForTesting(snap('working'));
    expect(reads, before + 1);
    expect(await during(tester, 20), 10);
    feed.dispose();
  });
}
