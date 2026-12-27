// Where usage and the new-tab agents come from: the herdr-usage program, else what the Herdr app's mods keep.
import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_mobile/services/hc.dart';
import 'package:herdr_mobile/services/herdr_client.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A herdr-core with one Claude Code running: [shared] is the Herdr app's file, null without the app, and
/// [answer] what the herdr-usage program prints for its arguments, null when it isn't installed.
class _Core extends HcLink {
  _Core({this.shared, this.answer}) : super(const Stream.empty(), (_) {}, () {});
  final Map? shared;
  final FutureOr<Object?> Function(List<String> args)? answer;
  final asked = <String>[];

  @override
  Future<Map> subscribe(void Function(Map notification) onNotification) async => {
        'seq': 1,
        'terminals': [
          {'address': 't1', 'state': 'live', 'cwd': '/p', 'status': {'app': 'claude-code', 'state': 'working'}},
        ],
      };

  @override
  Future<dynamic> call(String method, [Map<String, dynamic> params = const {}]) async {
    switch (method) {
      case 'file.read' when '${params['path']}'.endsWith('shared.json') && shared != null:
        return {'text': jsonEncode(shared)};
      case 'machine.exec' when (params['argv'] as List).contains('herdr-usage'):
        final args = (params['argv'] as List).cast<String>().sublist(4);
        asked.add(args.join(' '));
        if (answer == null) return {'code': 127, 'stdout': '', 'stderr': ''};
        return {'code': 0, 'stdout': base64.encode(utf8.encode(jsonEncode(await answer!(args)))), 'stderr': ''};
      case 'machine.list':
        return {'machines': []};
      case 'doc.get':
        return {'version': 0, 'value': null};
    }
    throw HcError('not_found', method);
  }
}

Map _entry(double percent, {int at = 1}) => {
      'at': at,
      'limitsAt': DateTime.now().millisecondsSinceEpoch,
      'failed': false,
      'usage': {
        'tier_label': 'Max',
        'limits': [
          {'label': 'Weekly (7-day)', 'percent': percent}
        ],
        'today_tokens': 5,
      },
    };
Map _agent(String key) => {'key': key, 'name': key, 'installed': true, 'run': [key]};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  Future<HerdrClientService> connect(_Core core) async {
    final client = HerdrClientService();
    addTearDown(client.dispose);
    await client.connectForTesting('box', core);
    await pumpEventQueue();
    return client;
  }

  double? used(HerdrClientService c) => c.snapshotOf('box')!.agents.single.usage?.highestPercent;
  List keys(HerdrClientService c) => [for (final a in c.agentsOn('box')) a['key']];

  test('without the Herdr app, the program gives both', () async {
    final core = _Core(answer: (args) => args.first == 'agents' ? [_agent('claude'), _agent('codex')] : {'claude': _entry(0.3)});
    final client = await connect(core);
    expect(used(client), 0.3);
    expect(keys(client), ['claude', 'codex']);
    expect(core.asked, ['agents --json', 'read claude --json']);
  });

  test("with the app, its agents' order wins and the program's usage does", () async {
    final core = _Core(
      shared: {
        'new-menu.agents': {'': [_agent('pi'), _agent('claude')]},
        'herdr-usage.v1': {'claude': _entry(0.9)},
      },
      answer: (_) => {'claude': _entry(0.3)},
    );
    final client = await connect(core);
    expect(used(client), 0.3);
    expect(keys(client), ['pi', 'claude']);
    expect(core.asked, ['read claude --json']);
  });

  test("the mod's older copy never replaces a newer reading", () async {
    var answers = true;
    final core = _Core(
      shared: {'herdr-usage.v1': {'claude': _entry(0.9)}},
      answer: (args) => args.first == 'read' && answers ? {'claude': _entry(0.3, at: 2)} : null,
    );
    final client = await connect(core);
    expect(used(client), 0.3);
    answers = false;
    await client.connectForTesting('box', core);
    expect(used(client), 0.3);
  });

  test("without the program, the mod's numbers show", () async {
    final client = await connect(_Core(shared: {'herdr-usage.v1': {'claude': _entry(0.9)}}));
    expect(used(client), 0.9);
    expect(keys(client), isEmpty);
  });

  test('with neither there is none, and connecting still works', () async {
    final client = await connect(_Core());
    expect(used(client), isNull);
    expect(client.isConnected('box'), isTrue);
  });

  test('a slow account holds up nothing', () async {
    final slow = Completer<Object?>();
    final client = await connect(_Core(answer: (args) => args.first == 'agents' ? [_agent('claude')] : slow.future));
    expect(keys(client), ['claude']);
    expect(used(client), isNull);
    slow.complete({'claude': _entry(0.3)});
    await pumpEventQueue();
    expect(used(client), 0.3);
  });
}
