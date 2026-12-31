// The skill that tells agents how to send files: its script in a real sh, over a home folder of its own.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_mobile/changelog.dart';
import 'package:herdr_mobile/services/file_skill.dart';
import 'package:herdr_mobile/services/hc.dart';
import 'package:herdr_mobile/services/herdr_client.dart';
import 'package:herdr_mobile/ui/screens/agents_home_screen.dart';
import 'package:herdr_mobile/ui/widgets/machines.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A herdr-core with one agent, whose skill is [on], or can't be changed when [fails].
class _Core extends HcLink {
  _Core() : super(const Stream.empty(), (_) {}, () {});
  var on = false, fails = false;

  @override
  Future<Map> subscribe(void Function(Map notification) onNotification) async => {
        'seq': 1,
        'terminals': [
          {'address': 't1', 'state': 'live', 'cwd': '/p', 'status': {'app': 'claude-code', 'state': 'idle'}},
        ],
      };

  @override
  Future<dynamic> call(String method, [Map<String, dynamic> params = const {}]) async {
    if (method == 'machine.list') return {'machines': []};
    if (method == 'doc.get') return {'version': 0, 'value': null};
    final argv = params['argv'] as List?;
    if (argv == null || !argv.contains('herdr-mobile-skill')) throw HcError('not_found', method);
    if (argv[4] != 'check' && !fails) on = argv[4] == 'on';
    return {
      'code': fails ? 1 : 0,
      'stdout': base64.encode(utf8.encode(on ? 'on\n' : 'off\n')),
      'stderr': base64.encode(utf8.encode(fails ? 'read-only' : '')),
    };
  }
}

void main() {
  group('the script', () {
    late Directory home;
    setUp(() => home = Directory.systemTemp.createTempSync('skill home'));
    tearDown(() => home.deleteSync(recursive: true));

    String run(String action, {int code = 0}) {
      final [sh, ...args] = FileSkill.argv(action);
      final r = Process.runSync(sh, args, environment: {'HOME': home.path});
      expect(r.exitCode, code, reason: '${r.stderr}');
      return '${r.stdout}'.trim();
    }

    File at(String dir) => File('${home.path}/$dir/herdr-mobile/SKILL.md');
    File bin() => File('${home.path}/.local/bin/herdr-send');

    test('installs it whole for the agents there, and removes it', () {
      Directory('${home.path}/.claude').createSync();
      expect(run('check'), 'off');
      expect(at('.agents/skills').existsSync(), isFalse, reason: 'checking installs nothing');
      expect(bin().existsSync(), isFalse);
      expect(run('on'), 'on');
      expect(at('.agents/skills').readAsStringSync(), FileSkill.text);
      expect(at('.claude/skills').readAsStringSync(), FileSkill.text);
      expect(Directory('${home.path}/.gemini').existsSync(), isFalse);
      expect(bin().existsSync(), isTrue);
      expect(bin().readAsStringSync(), FileSkill.sendScript);
      expect(bin().statSync().mode & 0x49, isNonZero, reason: 'herdr-send must be executable');
      expect(run('check'), 'on');
      expect(run('off'), 'off');
      expect(at('.claude/skills').parent.existsSync(), isFalse);
      expect(at('.claude/skills').parent.parent.existsSync(), isTrue);
      expect(bin().existsSync(), isFalse);
    });

    test('a check updates an older copy, keeps a newer one, and adds an agent installed since', () {
      run('on');
      final file = at('.agents/skills');
      file.writeAsStringSync('<!-- herdr-mobile skill v0 -->\nold');
      bin().deleteSync();
      Directory('${home.path}/.gemini').createSync();
      expect(run('check'), 'on');
      expect(file.readAsStringSync(), FileSkill.text);
      expect(at('.gemini/config/skills').existsSync(), isTrue);
      expect(bin().existsSync(), isTrue);
      expect(bin().readAsStringSync(), FileSkill.sendScript);
      const newer = '<!-- herdr-mobile skill v999 -->\nnew';
      file.writeAsStringSync(newer);
      const newerBin = '#!/bin/sh\n# herdr-mobile skill v999\nnew';
      bin().writeAsStringSync(newerBin);
      run('check');
      expect(file.readAsStringSync(), newer);
      expect(bin().readAsStringSync(), newerBin);
    });

    test("someone else's skill of that name is left alone", () {
      final file = at('.agents/skills')..createSync(recursive: true);
      file.writeAsStringSync('mine');
      expect(run('on'), 'off');
      expect(run('off'), 'off');
      expect(file.readAsStringSync(), 'mine');
    });

    test("someone else's herdr-send is left alone", () {
      bin()
        ..createSync(recursive: true)
        ..writeAsStringSync('mine');
      expect(run('on'), 'on');
      expect(run('check'), 'on');
      expect(run('off'), 'off');
      expect(bin().readAsStringSync(), 'mine');
    });

    test('embedded herdr-send matches tools/herdr-send', () {
      final stripped = FileSkill.sendScript.replaceFirst('# herdr-mobile skill v${FileSkill.version}\n', '');
      expect(stripped, File('tools/herdr-send').readAsStringSync());
    });

    test('says when it cannot write', () {
      File('${home.path}/.agents').createSync();
      expect(run('on', code: 1), 'off');
    });
  });

  testWidgets('chosen in Add machine, installed on first connect, and switched on the page of its machine', (tester) async {
    SharedPreferences.setMockInitialValues({'last_seen_changelog': changelog.first.$1});
    const m = 'me@box';
    const mOff = 'me@other';
    final core = _Core();
    final coreOff = _Core();
    final errors = <String>[];
    final client = HerdrClientService()
      ..onError = errors.add
      ..load(await SharedPreferences.getInstance());

    await tester.pumpWidget(MaterialApp(home: AgentsHomeScreen(client: client)));
    await tester.pump();
    expect(find.text('Get files from your agents'), findsNothing);

    // Add machine dialog defaults to the file skill switch enabled.
    showMachinePage(tester.element(find.byType(AgentsHomeScreen)), client);
    await tester.pumpAndSettle();
    expect(find.text('Agents can send files here'), findsOneWidget);
    expect(tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value, isTrue);

    await tester.enterText(find.byType(TextField).first, m);
    await tester.tap(find.text('Add'));
    await tester.pump();

    // First connect with install failing reports the error.
    core.fails = true;
    await client.connectForTesting(m, core);
    await client.checkFileSkill(m);
    expect(errors.single, contains('read-only'));
    expect(core.on, isFalse);

    // Toggle back on from the saved machine's page.
    core.fails = false;
    Navigator.of(tester.element(find.byType(AlertDialog))).pop();
    await tester.pumpAndSettle();
    showMachinePage(tester.element(find.byType(AgentsHomeScreen)), client, m);
    await tester.pump(const Duration(seconds: 1));
    await tester.ensureVisible(find.byType(SwitchListTile));
    await tester.tap(find.byType(SwitchListTile));
    await tester.pump(const Duration(seconds: 1));
    expect(core.on, isTrue);
    expect(tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value, isTrue);

    // Home screen never shows the old offer card.
    Navigator.of(tester.element(find.byType(AlertDialog))).pop();
    await tester.pumpAndSettle();
    expect(find.text('Get files from your agents'), findsNothing);

    // Adding a machine with the switch off does not install on first connect.
    showMachinePage(tester.element(find.byType(AgentsHomeScreen)), client);
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byType(SwitchListTile));
    await tester.tap(find.byType(SwitchListTile));
    await tester.pump();
    expect(tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value, isFalse);
    await tester.enterText(find.byType(TextField).first, mOff);
    await tester.tap(find.text('Add'));
    await tester.pump();
    await client.connectForTesting(mOff, coreOff);
    await client.checkFileSkill(mOff);
    expect(coreOff.on, isFalse);
    expect(client.fileSkillOn(mOff), isFalse);

    await tester.pumpWidget(const SizedBox());
    client.dispose();
  });
}
