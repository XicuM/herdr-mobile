import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_mobile/models/transcript.dart';
import 'package:herdr_mobile/services/harness_models.dart';

void main() {
  group('HarnessModels.parseAgyModels', () {
    test('strips ANSI codes and spinner carriage returns', () {
      const stdout =
          '\r⠋ Fetching available models...\r⠙ Fetching available models...\r'
          'gemini-4-neon-medium          Gemini Neon (Medium)\n'
          'gemini-4-neon-xhigh           Gemini Neon (XHigh)\n'
          'gemini-pro-orchestrator-neon  Orchestrator (Neon)\n'
          '\x1b[32mclaude-opus-5-5-high\x1b[0m          Claude Opus 5.5 (High)\n'
          '\n'
          'invalid line without two spaces\n'
          'gemini-4-neon-medium          Duplicate Should Skip\n';

      final models = HarnessModels.parseAgyModels(stdout);
      expect(models.map((m) => m.id).toList(), [
        'gemini-4-neon-medium',
        'gemini-4-neon-xhigh',
        'gemini-pro-orchestrator-neon',
        'claude-opus-5-5-high',
      ]);
      expect(models[0].label, 'Gemini Neon (Medium)');
      expect(models[0].detail, 'gemini-4-neon-medium');
      expect(models[2].label, 'Orchestrator (Neon)');
      expect(models[3].label, 'Claude Opus 5.5 (High)');
    });

    test('parses tab-separated non-TTY output', () {
      const stdout =
          'Fetching available models...\n'
          'gemini-4-neon-high\tGemini Neon (High)\n'
          'gemini-4-neon-medium\tGemini Neon (Medium)\n'
          'gemini-pro-orchestrator-neon\tOrchestrator (Neon)\n'
          'claude-opus-5-5-high\tClaude Opus 5.5 (High)\n';

      final models = HarnessModels.parseAgyModels(stdout);
      expect(models.map((m) => m.id).toList(), [
        'gemini-4-neon-high',
        'gemini-4-neon-medium',
        'gemini-pro-orchestrator-neon',
        'claude-opus-5-5-high',
      ]);
      expect(models[0].label, 'Gemini Neon (High)');
      expect(models[0].detail, 'gemini-4-neon-high');
    });
  });

  group('Efforts', () {
    test('Antigravity\'s variants are one model with its efforts, each its own id', () {
      final models = HarnessModels.groupEfforts(HarnessModels.parseAgyModels(
          'n-high\tGemini Neon (High)\nn-xhigh\tGemini Neon (XHigh)\nn-low\tGemini Neon (Low)\n'
          'orch\tOrchestrator (Neon)\nc-high\tClaude Opus 5.5 (High)\nn-medium\tGemini Neon (Medium)\n'));
      expect(models.map((m) => m.label), ['Gemini Neon', 'Orchestrator (Neon)', 'Claude Opus 5.5']);
      expect(models.first.efforts.map((e) => e.id), ['n-low', 'n-medium', 'n-high', 'n-xhigh']);
      expect(models[1].efforts, isEmpty);
      expect(models.first.at('xhigh').id, 'n-xhigh');
      expect(models.first.at('xhigh').label, 'Gemini Neon (XHigh)');
      expect(models.first.at(null).id, 'n-medium');
      expect(models.last.at('low').id, 'c-high');
      expect(models[1].at('low').id, 'orch');
      expect(HarnessModels.formatModelName('n-high', known: models), 'Gemini Neon (High)');
      expect(HarnessModels.formatModelName('n-low', known: models), 'Gemini Neon (Low)');
    });

    test('Claude Code\'s are as it lists them, and none for a model without', () {
      final models = HarnessModels.parseClaudeListing(jsonEncode({
        'type': 'control_response',
        'response': {
          'response': {
            'models': [
              {'value': 'opus', 'displayName': 'Opus 5.6', 'supportedEffortLevels': ['low', 'max']},
              {'value': 'claude-haiku-4-5', 'displayName': 'Haiku 4.5'},
            ],
          },
        },
      }))!
          .models!;
      expect(models.first.efforts.map((e) => e.level), ['low', 'max']);
      expect(models.first.at('max').id, 'opus'); // set with /effort
      expect(models.last.efforts, isEmpty);
    });

    test('Claude Code\'s is read off its screen', () {
      String? on(String s) => HarnessModels.effortOnScreen('claude', s);
      const top = ' ▐▛███▛█   Claude Code v2.1.358\n▝▜██████▀  ';
      expect(on('${top}Haiku 5.5 with high effort · Claude Team\n'), 'high');
      expect(on('${top}Haiku 5.5 · Claude Team\n      ◐ medium · /effort\n───'), 'medium');
      expect(on('${top}Haiku 5.5 · Claude Team\n  ⎿  Set effort level to low (saved as'), 'low');
      expect(on('${top}Haiku 5.5 · Claude Team\n  ⎿  Effort level set to auto'), isNull);
      expect(on('${top}Haiku 5.5 · Claude Team\n'), isNull);
    });

    test('Claude Code\'s is read from its transcript, until its model changes', () {
      String? of(List<Map> entries) => extractEffort(TranscriptFormat.claude, entries.map(jsonEncode));
      Map said(String s) =>
          {'type': 'user', 'message': {'content': '<local-command-stdout>$s</local-command-stdout>'}};
      const reply = {'type': 'assistant', 'effort': 'medium', 'message': {'content': []}};
      expect(of([]), isNull);
      expect(of([reply]), 'medium');
      expect(of([reply, {...reply, 'effort': 'low', 'isSidechain': true}]), 'medium');
      expect(of([reply, said('Set effort level to high (saved as your default): Compre')]), 'high');
      expect(of([reply, said('Effort level set to auto')]), '');
      expect(of([reply, said('Set model to Sonnet 5.6 and saved')]), '');
      expect(of([reply, said('Set model to Sonnet 5.6 and saved'), reply]), 'medium');
    });

    test('OpenCode\'s is its model variant in the transcript', () {
      String? of(List<Map> entries) => extractEffort(TranscriptFormat.opencode, entries.map(jsonEncode));
      Map model(String id, String? variant) => {
            'type': 'assistant',
            'data': {
              'model': {'id': id, 'providerID': 'opencode', if (variant != null) 'variant': variant},
            },
          };
      expect(of([]), isNull);
      expect(of([model('deepseek-v4.1-flash-free', 'default')]), '');
      expect(of([model('deepseek-v4.1-flash-free', 'low')]), 'low');
      expect(
          of([
            model('deepseek-v4.1-flash-free', 'low'),
            {
              'type': 'model-switched',
              'data': {'model': {'id': 'x', 'providerID': 'opencode', 'variant': 'high'}},
            },
          ]),
          'high');
      expect(
          of([
            model('deepseek-v4.1-flash-free', 'low'),
            {
              'type': 'model-switched',
              'data': {'model': {'id': 'x', 'providerID': 'opencode'}},
            },
          ]),
          '');
      expect(
          of([
            model('deepseek-v4.1-flash-free', 'low'),
            {
              'type': 'model-switched',
              'data': {'model': 'opencode/x#max'},
            },
          ]),
          'max');
      expect(
          of([
            model('deepseek-v4.1-flash-free', 'low'),
            {
              'type': 'compaction',
              'data': {'model': {'id': 'y', 'providerID': 'openai', 'variant': 'minimal'}},
            },
          ]),
          'minimal');
    });
  });

  group('HarnessModels.discover', () {
    test('agy parses tab-separated output and uses ~/.local/bin in PATH', () async {
      List<String>? seenArgv;
      final listing = await HarnessModels.discover('agy', '/x', (argv) async {
        seenArgv = argv;
        return (
          code: 0,
          out: 'gemini-4-neon-high\tGemini Neon (High)\ngemini-4-carbon-low\tGemini Carbon (Low)\n',
          err: '',
          truncated: false,
        );
      });
      expect(seenArgv, ['sh', '-c', 'PATH="\$PATH:\$HOME/.local/bin" exec agy models']);
      expect(listing.models!.map((m) => m.id).toList(), ['gemini-4-neon-high', 'gemini-4-carbon-low']);
      expect(listing.commands, isNull);
    });

    test('agy throws when exit 0 returns empty or unparseable output', () async {
      await expectLater(
        HarnessModels.discover(
          'agy',
          '/x',
          (_) async => (code: 0, out: 'Fetching available models...\n', err: '', truncated: false),
        ),
        throwsA(contains('Could not list Antigravity models')),
      );
    });

    test('agy throws when output is truncated', () async {
      await expectLater(
        HarnessModels.discover(
          'agy',
          '/x',
          (_) async => (code: 0, out: 'gemini-4-neon-high\tGemini Neon (High)\n', err: '', truncated: true),
        ),
        throwsA(contains('cut short')),
      );
    });

    test('OpenCode asks for commands, models and the default in its folder', () async {
      List<String>? seenArgv;
      final commands = jsonEncode({
        'data': [
          {'name': 'init', 'description': 'Setup'}
        ]
      });
      final models = jsonEncode({
        'data': [
          {
            'id': 'crux-alpha-free',
            'providerID': 'opencode',
            'name': 'Crux-Alpha Free',
            'type': 'chat',
            'enabled': true,
            'variants': [
              {'id': 'high'}
            ],
          }
        ]
      });
      final def = jsonEncode({
        'data': {'id': 'crux-alpha-free', 'providerID': 'opencode'}
      });
      final listing = await HarnessModels.discover('opencode', '/x/y', (argv) async {
        seenArgv = argv;
        return (code: 0, out: '$commands\n$models\n$def\n', err: '', truncated: false);
      });
      expect(seenArgv, hasLength(5));
      expect(seenArgv![0], 'sh');
      expect(seenArgv![2], contains('/api/command?location%5Bdirectory%5D=\$1'));
      expect(seenArgv![2], contains('/api/model?location%5Bdirectory%5D=\$1'));
      expect(seenArgv![2], contains('/api/model/default?location%5Bdirectory%5D=\$1'));
      expect(seenArgv![4], Uri.encodeComponent('/x/y'));
      expect(listing.commands!.single.command, '/init');
      expect(listing.models!.single.id, 'opencode/crux-alpha-free');
      expect(listing.models!.single.recommended, isTrue);
    });

    test('OpenCode throws when neither commands nor models are known', () async {
      await expectLater(
        HarnessModels.discover(
          'opencode',
          '/x',
          (_) async => (code: 0, out: '{"data":[]}\n{"data":[]}\n{"data":null}\n', err: '', truncated: false),
        ),
        throwsA(contains('Could not list OpenCode\'s models or commands')),
      );
    });
  });

  group('HarnessModels.formatModelName', () {
    test('formats Claude IDs, aliases, and date suffixes', () {
      expect(HarnessModels.formatModelName('claude-opus-5-6'), 'Opus 5.6');
      expect(HarnessModels.formatModelName('claude-sonnet-4-5-20250929'), 'Sonnet 4.5');
      expect(HarnessModels.formatModelName('claude-3-5-sonnet-20241022'), 'Sonnet 3.5');
      expect(HarnessModels.formatModelName('opus'), 'Opus');
      expect(HarnessModels.formatModelName('default'), 'Default');
      expect(HarnessModels.formatModelName('fable'), 'Fable');
    });

    test('formats Antigravity IDs', () {
      expect(HarnessModels.formatModelName('gemini-4-neon-medium'), 'Gemini Neon (Medium)');
      expect(HarnessModels.formatModelName('gemini-4-neon-xhigh'), 'Gemini Neon (XHigh)');
      expect(HarnessModels.formatModelName('gemini-helium-low'), 'Gemini Helium (Low)');
      expect(HarnessModels.formatModelName('gemini-pro-orchestrator-neon'), 'Orchestrator (Neon)');
      expect(HarnessModels.formatModelName('gemini-pro-orchestrator'), 'Orchestrator (Carbon)');
      expect(HarnessModels.formatModelName('claude-opus-5-5-high'), 'Claude Opus 5.5 (High)');
    });

    test('prefers known choice label and falls back to raw string', () {
      const known = [ModelChoice(id: 'custom-v1', label: 'Custom V1')];
      expect(HarnessModels.formatModelName('custom-v1', known: known), 'Custom V1');
      expect(HarnessModels.formatModelName('my-local-model'), 'my-local-model');
      expect(HarnessModels.formatModelName('   '), '');
    });
  });

  group('HarnessModels.matchesChoice', () {
    test('matches exact IDs, labels, and Claude family aliases', () {
      const opus = ModelChoice(id: 'opus', label: 'Opus');
      const sonnet = ModelChoice(id: 'sonnet', label: 'Sonnet');
      const neon = ModelChoice(id: 'gemini-4-neon-medium', label: 'Gemini Neon (Medium)');

      expect(HarnessModels.matchesChoice('claude-opus-5-6', opus), isTrue);
      expect(HarnessModels.matchesChoice('Opus 5.6', opus), isTrue);
      expect(HarnessModels.matchesChoice('claude-opus-5-6', sonnet), isFalse);
      expect(HarnessModels.matchesChoice('gemini-4-neon-medium', neon), isTrue);
      expect(HarnessModels.matchesChoice('Gemini Neon (Medium)', neon), isTrue);
      expect(HarnessModels.matchesChoice('gemini-4-neon-high', neon), isFalse);
      expect(HarnessModels.matchesChoice(null, opus), isFalse);
    });
  });

  group('what a harness says it has', () {
    // As Claude Code 2.1.358 answers, cut down.
    final claude = HarnessModels.parseClaudeListing('${jsonEncode({'type': 'system'})}\n${jsonEncode({
          'type': 'control_response',
          'response': {
            'subtype': 'success',
            'request_id': '1',
            'response': {
              'commands': [
                {'name': 'compact', 'description': 'Free up context', 'argumentHint': '<optional custom instructions>'},
                {'name': 'clear', 'description': 'Start a new session', 'argumentHint': '[name]', 'aliases': ['reset', 'new']},
                {'name': 'usage', 'description': 'Show session cost', 'argumentHint': '', 'aliases': ['cost', 'stats']},
                {'name': 'loop', 'description': 'Long, for the model', 'menuDescription': 'Repeat a prompt'},
                {'name': 'batch', 'description': 'Plan a large change', 'argumentHint': '<instruction>'},
                {'name': 'config', 'description': 'Set a setting by key', 'argumentHint': 'key=value'},
                {'name': 'model', 'description': 'Set the AI model', 'argumentHint': '<model>'},
                {'name': 'agents', 'description': '(removed) Ask Claude'},
                {'name': 'extra-usage', 'description': 'Renamed to /usage-credits'},
                {'name': '__remote-workflow', 'description': 'Run the workflow'},
              ],
              'models': [
                {'value': 'default', 'resolvedModel': 'claude-opus-5-6', 'displayName': 'Default (recommended)'},
                {'value': 'opus', 'resolvedModel': 'claude-opus-5-6', 'displayName': 'Opus 5.6'},
                {'value': 'claude-opus-5-5', 'resolvedModel': 'claude-opus-5-5', 'displayName': 'Opus 5.5'},
                {'value': 'claude-haiku-4-5-20251001', 'resolvedModel': 'claude-haiku-4-5-20251001', 'displayName': 'Haiku 4.5'},
                {'value': 'claude-opus-5', 'resolvedModel': 'claude-opus-5', 'displayName': 'Opus 5'},
              ],
            },
          },
        })}\n')!;

    test('Claude Code: its commands, less its internal and retired ones', () {
      expect(claude.commands!.map((c) => c.command),
          ['/compact', '/clear', '/usage', '/loop', '/batch', '/config', '/model']);
      expect(claude.commands![3].description, 'Repeat a prompt');
      expect(claude.commands!.where((c) => c.needsArgument).map((c) => c.command), ['/batch', '/config', '/model']);
      expect(HarnessModels.parseClaudeListing('error: unknown option'), isNull);
      expect(HarnessModels.parseClaudeListing(''), isNull);
    });

    test('Claude Code: exactly one model is the one in use', () {
      List<String> inUse(String name) =>
          claude.models!.where((c) => HarnessModels.matchesChoice(name, c)).map((c) => c.id).toList();
      // The default is one of the others, said on it.
      expect(claude.models!.map((c) => c.id), isNot(contains('default')));
      expect(claude.models!.where((c) => c.recommended).map((c) => c.id), ['opus']);
      expect(inUse('claude-opus-5-6'), ['opus']);
      expect(inUse('claude-opus-5-6[1m]'), ['opus']);
      expect(inUse('Opus 5.6'), ['opus']);
      expect(inUse('Opus 5.6 with high effort'), ['opus']);
      expect(inUse('claude-opus-5-5'), ['claude-opus-5-5']);
      expect(inUse('Opus 5'), ['claude-opus-5']);
      expect(inUse('claude-haiku-4-5'), ['claude-haiku-4-5-20251001']);
      expect(HarnessModels.formatModelName('claude-opus-5-6', known: claude.models!), 'Opus 5.6');
    });

    test('are suggested with the terminal-only ones it leaves out, by any of their names', () {
      List<String> of(String typed, [List<String> recent = const []]) =>
          HarnessModels.suggest('claude', typed, recent, discovered: claude.commands).map((c) => c.command).toList();
      expect(of('/'), containsAll(['/loop', '/plan', '/resume', '/help']));
      expect(of('/'), isNot(contains('/cost'))); // /usage's other name
      expect(of('/cost'), ['/usage']);
      expect(of('/new'), ['/clear']);
      expect(of('/', ['/cost', '/mine']).take(2), ['/usage', '/mine']);
      final model = HarnessModels.suggest('claude', '/mod', [], discovered: claude.commands).single;
      expect(model.needsArgument, isFalse); // alone, it opens the picker
    });

    test('OpenCode: its commands, and none while it is still loading', () {
      expect(
          HarnessModels.parseOpenCodeCommands('{"location":{"directory":"/x"},"data":[{"name":"init","description":"setup"}]}')!
              .single
              .command,
          '/init');
      expect(HarnessModels.parseOpenCodeCommands('{"location":{"directory":"/x"},"data":[]}'), isNull);
      expect(HarnessModels.parseOpenCodeCommands('<!doctype html>'), isNull);
    });

    test('OpenCode: its models, variants and default model', () {
      final defaultOut = jsonEncode({
        'location': {'directory': '/x'},
        'data': {'id': 'deepseek-v4.1-flash-free', 'providerID': 'opencode', 'name': 'DeepSeek V4.1 Flash 1214 Free'},
      });
      final out = jsonEncode({
        'location': {'directory': '/x'},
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
              {'id': 'max'},
              {'id': 'none'},
              {'id': 'medium'},
            ],
          },
          {
            'id': 'disabled',
            'providerID': 'opencode',
            'name': 'Disabled',
            'type': 'chat',
            'enabled': false,
            'variants': [],
          },
          {
            'id': 'embed',
            'providerID': 'opencode',
            'name': 'Embed',
            'type': 'embedding',
            'enabled': true,
            'variants': [],
          },
        ],
      });
      final models = HarnessModels.parseOpenCodeModels(out, defaultModel: defaultOut)!;
      expect(models.map((m) => m.id), ['opencode/deepseek-v4.1-flash-free', 'opencode/crux-alpha-free']);
      expect(models.map((m) => m.label), ['DeepSeek V4.1 Flash 1214 Free', 'Crux-Alpha Free']);
      expect(models.map((m) => m.recommended), [true, false]);
      expect(models.first.efforts.map((e) => e.level), ['low', 'high', 'max']);
      expect(models.last.efforts.map((e) => e.level), ['none', 'medium', 'max']);
      expect(models.first.efforts.every((e) => e.id == null), isTrue);
      expect(models.first.effortIsModel, isFalse);
      expect(HarnessModels.matchesChoice('opencode/deepseek-v4.1-flash-free', models.first), isTrue);
      expect(HarnessModels.matchesChoice('DeepSeek V4.1 Flash 1214 Free', models.first), isTrue);
      expect(HarnessModels.formatModelName('opencode/crux-alpha-free', known: models), 'Crux-Alpha Free');
      expect(HarnessModels.formatModelName('crux-alpha-free', known: models), 'Crux-Alpha Free');
      expect(HarnessModels.formatModelName('anthropic/claude-sonnet-4-5'), 'Sonnet 4.5');
      expect(HarnessModels.formatModelName('opencode/deepseek-v4.1-flash-free'), 'deepseek-v4.1-flash-free');
      expect(HarnessModels.parseOpenCodeModels('{"data":[]}'), isNull);
      expect(HarnessModels.parseOpenCodeModels('<!doctype html>'), isNull);
    });

    test('OpenCode: a listing joins its commands, models and default lines', () {
      final commands = jsonEncode({
        'data': [
          {'name': 'init', 'description': 'Setup'}
        ]
      });
      final models = jsonEncode({
        'data': [
          {
            'id': 'crux-alpha-free',
            'providerID': 'opencode',
            'name': 'Crux-Alpha Free',
            'type': 'chat',
            'enabled': true,
            'variants': [
              {'id': 'high'}
            ],
          }
        ]
      });
      final def = jsonEncode({
        'data': {'id': 'crux-alpha-free', 'providerID': 'opencode'}
      });
      final listing = HarnessModels.parseOpenCodeListing('$commands\n$models\n$def\n')!;
      expect(listing.commands!.single.command, '/init');
      expect(listing.models!.single.id, 'opencode/crux-alpha-free');
      expect(listing.models!.single.recommended, isTrue);
      // Commands may still be loading while models are known, as in a folder with none.
      final onlyModels = HarnessModels.parseOpenCodeListing('{"data":[]}\n$models\n$def')!;
      expect(onlyModels.commands, isNull);
      expect(onlyModels.models!.single.id, 'opencode/crux-alpha-free');
      expect(HarnessModels.parseOpenCodeListing('<!doctype html>'), isNull);
    });

    test('splits OpenCode model references, keeping slashes in model ids', () {
      expect(HarnessModels.splitOpenCodeModelRef('opencode/deepseek-v4.1-flash-free'),
          (providerID: 'opencode', id: 'deepseek-v4.1-flash-free'));
      expect(HarnessModels.splitOpenCodeModelRef('openrouter/anthropic/claude-sonnet'),
          (providerID: 'openrouter', id: 'anthropic/claude-sonnet'));
      expect(HarnessModels.splitOpenCodeModelRef('deepseek'), isNull);
      expect(HarnessModels.splitOpenCodeModelRef('/id'), isNull);
      expect(HarnessModels.splitOpenCodeModelRef('provider/'), isNull);
    });
  });

  group('HarnessModels.configFor', () {
    test('returns expected picker and switch behavior per harness', () {
      expect(HarnessModels.configFor('claude').pickerCommand, '/model');
      expect(HarnessModels.configFor('claude').supportsDirectSwitch, isTrue);
      expect(HarnessModels.configFor('claude').supportsDynamicList, isTrue);

      expect(HarnessModels.configFor('agy').harness, 'antigravity');
      expect(HarnessModels.configFor('antigravity').supportsDirectSwitch, isTrue);
      expect(HarnessModels.configFor('antigravity').supportsDynamicList, isTrue);

      expect(HarnessModels.configFor('codex').supportsDirectSwitch, isTrue);
      expect(HarnessModels.configFor('hermes').supportsDirectSwitch, isTrue);

      expect(HarnessModels.configFor('opencode').pickerCommand, '/models');
      expect(HarnessModels.configFor('opencode').supportsDirectSwitch, isTrue);
      expect(HarnessModels.configFor('opencode').supportsDynamicList, isTrue);

      expect(HarnessModels.configFor('copilot').pickerCommand, '/model');
      expect(HarnessModels.configFor('copilot').supportsDirectSwitch, isFalse);

      expect(HarnessModels.configFor('unknown-agent').pickerCommand, '/model');
      expect(HarnessModels.configFor('unknown-agent').supportsDirectSwitch, isFalse);
    });
  });

  group('HarnessModels.commandsFor', () {
    test('returns curated slash commands per harness', () {
      expect(HarnessModels.commandsFor('claude').map((c) => c.command), containsAll(['/compact', '/clear', '/plan', '/resume', '/cost', '/help']));
      expect(HarnessModels.commandsFor('agy').map((c) => c.command), containsAll(['/compact', '/plan', '/usage', '/clear', '/help']));
      expect(HarnessModels.commandsFor('codex').map((c) => c.command), containsAll(['/compact', '/new', '/diff', '/status', '/help']));
      expect(HarnessModels.commandsFor('opencode').map((c) => c.command), containsAll(['/compact', '/new', '/undo', '/sessions', '/help']));
      expect(HarnessModels.commandsFor('other').map((c) => c.command), ['/compact', '/clear', '/help']);
    });
  });

  group('extractModel', () {
    test('extracts Claude assistant model, ignores sidechains and synthetic, reads /model stdout', () {
      final lines = [
        jsonEncode({
          'type': 'assistant',
          'uuid': 'a1',
          'message': {'model': 'claude-opus-5-6', 'content': []},
        }),
        jsonEncode({
          'type': 'assistant',
          'uuid': 'a2',
          'isSidechain': true,
          'message': {'model': 'claude-haiku-4-5', 'content': []},
        }),
        jsonEncode({
          'type': 'assistant',
          'uuid': 'a3',
          'message': {'model': '<synthetic>', 'content': []},
        }),
        jsonEncode({
          'type': 'user',
          'uuid': 'u1',
          'message': {
            'content': '<local-command-stdout>Set model to `Sonnet 5.6` and saved as your default for new sessions</local-command-stdout>',
          },
        }),
      ];
      expect(extractModel(TranscriptFormat.claude, lines), 'Sonnet 5.6');
    });

    test('extracts Antigravity model by highest step_index including settings changes', () {
      final lines = [
        jsonEncode({
          'type': 'PLANNER_RESPONSE',
          'step_index': 5,
          'model': 'gemini-4-neon-medium',
          'content': 'hi',
        }),
        jsonEncode({
          'type': 'PLANNER_RESPONSE',
          'step_index': 2,
          'model': 'gemini-4-carbon-low',
          'content': 'earlier',
        }),
        jsonEncode({
          'type': 'USER_INPUT',
          'step_index': 6,
          'content': '<USER_SETTINGS_CHANGE>\nThe user changed setting `Model Selection` from Gemini Neon (Medium) to Gemini Helium (High).\n</USER_SETTINGS_CHANGE>',
        }),
      ];
      expect(extractModel(TranscriptFormat.antigravity, lines), 'Gemini Helium (High)');
    });

    test('extracts Codex model from turn_context payload', () {
      final lines = [
        jsonEncode({
          'type': 'turn_context',
          'payload': {'model': 'gpt-5-codex'},
        }),
        jsonEncode({
          'type': 'event_msg',
          'payload': {'type': 'token_count'},
        }),
        jsonEncode({
          'type': 'turn_context',
          'payload': {'model': 'o4-mini'},
        }),
      ];
      expect(extractModel(TranscriptFormat.codex, lines), 'o4-mini');
    });

    test('extracts OpenCode model from assistant, compaction, and model-switched events', () {
      final lines = [
        jsonEncode({
          'type': 'assistant',
          'data': {'modelID': 'claude-sonnet-4'},
        }),
        jsonEncode({
          'type': 'model-switched',
          'data': {'model': 'gemini-2.5-pro'},
        }),
      ];
      expect(extractModel(TranscriptFormat.opencode, lines), 'gemini-2.5-pro');

      final dbLines = [
        jsonEncode({
          'type': 'assistant',
          'data': {
            'model': {'id': 'deepseek-v4.1-flash-free', 'providerID': 'opencode', 'variant': 'default'},
          },
        }),
      ];
      expect(extractModel(TranscriptFormat.opencode, dbLines), 'opencode/deepseek-v4.1-flash-free');

      final compactionLines = [
        ...dbLines,
        jsonEncode({
          'type': 'compaction',
          'data': {
            'model': {'id': 'claude-sonnet-4-5', 'providerID': 'anthropic'},
          },
        }),
      ];
      expect(extractModel(TranscriptFormat.opencode, compactionLines), 'anthropic/claude-sonnet-4-5');

      final switchedMapLines = [
        ...compactionLines,
        jsonEncode({
          'type': 'model-switched',
          'data': {
            'model': {'id': 'gpt-5', 'providerID': 'openai'},
          },
        }),
      ];
      expect(extractModel(TranscriptFormat.opencode, switchedMapLines), 'openai/gpt-5');

      expect(
          extractModel(TranscriptFormat.opencode, [
            jsonEncode({
              'type': 'model-switched',
              'data': {'model': 'openai/gpt-5#high'},
            }),
          ]),
          'openai/gpt-5');
    });
  });

  test('The model is read off an agent\'s screen', () {
    String? claude(String s) => HarnessModels.modelOnScreen('claude', s);
    expect(claude(' ▐▛███▛█   Claude Code v2.1.358\n▝▜██████▀  Opus 5.6 · Claude Team'), 'Opus 5.6');
    expect(claude('Claude Code v2.1\n  Opus 5.6 (1M context) with high effort · Claude Max'), 'Opus 5.6');
    expect(claude('╭─── Claude Code v2.1 ───╮\n│ Welcome back!  │\n│ Haiku 5.5 · Claude Max │'), 'Haiku 5.5');
    const top = 'Claude Code v2.1\n Opus 5.6 · Claude Max\n';
    expect(claude('$top  ⎿  Set model to `Sonnet 5.6` and saved'), 'Sonnet 5.6');
    expect(claude('$top  ⎿  Set model to Default (Fable 5.2)'), 'Fable 5.2');
    expect(claude('  ⎿  Set model to Haiku 5.5\n$top'), 'Opus 5.6'); // cleared since
    expect(claude('❯ use Opus 5.6 · please'), isNull);
    expect(HarnessModels.modelOnScreen('agy', '? for shortcuts    auto · Orchestrator · Gemini Neon · medium\n'),
        'Gemini Neon (Medium)');
    expect(HarnessModels.modelOnScreen('agy', 'Sign in'), isNull);
    expect(
      HarnessModels.modelOnScreen(
        'agy',
        '  Antigravity CLI 1.6.4\n  user@example.com (Google AI Pro)\n  Orchestrator (Neon)\n  ~/Projects/herdr-mobile\n? for shortcuts             auto · Orchestrator',
      ),
      'Orchestrator (Neon)',
    );
    expect(
      HarnessModels.modelOnScreen('agy', '? for shortcuts             auto · Orchestrator'),
      'Orchestrator',
    );
    expect(
      HarnessModels.modelOnScreen(
        'agy',
        '  Antigravity CLI 1.6.4\n  user@example.com\n  Gemini Neon (Medium)\n? for shortcuts             auto · Orchestrator',
      ),
      'Orchestrator',
    );
    expect(
      HarnessModels.modelOnScreen(
        'agy',
        '  Antigravity CLI 1.6.4\n  user@example.com\n  Orchestrator (Neon)\n? for shortcuts             auto · Gemini Helium · high',
      ),
      'Gemini Helium (High)',
    );
    expect(
      HarnessModels.modelOnScreen(
        'agy',
        '  Antigravity CLI 1.6.4\n  user@example.com\n  Gemini Neon (Medium)\n  ~/Projects/herdr-mobile\n',
      ),
      'Gemini Neon (Medium)',
    );
    expect(
      HarnessModels.modelOnScreen(
        'agy',
        'some earlier output · Gemini Neon · medium\nesc to cancel                    auto · Orchestrator\n',
      ),
      'Orchestrator',
    );
  });
}
