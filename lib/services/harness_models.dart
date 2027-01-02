import 'dart:convert';

import '../models/transcript.dart' show ansiPattern;
import 'chat_feed.dart';

/// A selectable model for a coding agent harness.
class ModelChoice {
  const ModelChoice({
    required this.id,
    required this.label,
    this.detail,
    this.resolved,
    this.efforts = const [],
    this.recommended = false,
    this.extra = false,
  });

  final String id;
  final String label;
  final String? detail;

  /// The full id of the model this one stands for now (`opus` → `claude-opus-5-6`), when the harness says.
  final String? resolved;

  /// The reasoning efforts it can be used with, as the harness lists them, from the least. None when it has none,
  /// or the harness hasn't said.
  final List<EffortChoice> efforts;

  /// The one the harness's default stands for now.
  final bool recommended;

  /// The harness keeps it out of its short list, as an older one.
  final bool extra;

  /// Each of its efforts is a model of its own.
  bool get effortIsModel => efforts.any((e) => e.id != null);

  /// [level], or the nearest thing to it when it hasn't that one: medium, else its first. Null when it has none.
  EffortChoice? nearest(String? level) =>
      efforts.where((e) => e.level == level).firstOrNull ??
      efforts.where((e) => e.level == 'medium').firstOrNull ??
      efforts.firstOrNull;

  /// This model at the [nearest] to [level], for a harness where each level is a model of its own.
  ModelChoice at(String? level) {
    if (!effortIsModel) return this;
    final effort = nearest(level)!;
    return ModelChoice(id: effort.id!, label: '$label (${HarnessModels.effortLabel(effort.level)})');
  }
}

/// A reasoning effort: its [level] (`medium`) and, where each is a model of its own, that model's [id].
typedef EffortChoice = ({String level, String? id});

/// A slash command offered for a coding agent harness.
class HarnessCommand {
  const HarnessCommand(this.command, this.description, {this.aliases = const [], this.needsArgument = false});

  final String command;
  final String description;

  /// Its other names, with their slash.
  final List<String> aliases;

  /// It does nothing alone, so picking it leaves it in the box to finish.
  final bool needsArgument;

  bool answersTo(String name) => command == name || aliases.contains(name);
}

/// What a harness says it has in a folder. Null for what it doesn't say.
typedef HarnessListing = ({List<ModelChoice>? models, List<HarnessCommand>? commands});

/// How a harness lists and switches models.
class HarnessModelConfig {
  const HarnessModelConfig({
    required this.harness,
    required this.pickerCommand,
    required this.supportsDirectSwitch,
    required this.supportsDynamicList,
    this.stopKeys = const ['esc'],
  });

  final String harness;
  final String pickerCommand;
  final bool supportsDirectSwitch;
  final bool supportsDynamicList;
  final List<String> stopKeys;

  String switchCommand(String id) => supportsDirectSwitch ? '/model $id' : pickerCommand;
}

/// Registry, parser, and formatter for active models across coding agent harnesses.
class HarnessModels {
  static final _agyLine = RegExp(r'^([A-Za-z0-9][A-Za-z0-9._:/-]+)(?:\t|\s{2,})\s*(.+?)\s*$');
  static final _dateSuffix = RegExp(r'-\d{8}$');
  static final _claudeFamilyFirst = RegExp(r'^claude-(opus|sonnet|haiku|fable)-(\d+)(?:-(\d+))?$');
  static final _claudeVersionFirst = RegExp(r'^claude-(\d+)(?:-(\d+))?-(opus|sonnet|haiku)$');
  static final _claudeAlias = RegExp(r'^(default|opus|sonnet|haiku|fable)$');
  static final _agyGemini = RegExp(r'^gemini-(?:\d+-)?(neon|carbon|helium|hydrogen|argon)-(low|medium|high|xhigh)$');
  static final _agyClaude = RegExp(r'^claude-(opus|sonnet|haiku)-(\d+)-(\d+)-(low|medium|high|xhigh)$');

  /// Shown until Claude Code has said which it has, in its order.
  static const _claudeChoices = [
    ModelChoice(id: 'default', label: 'Default'),
    ModelChoice(id: 'opus', label: 'Opus'),
    ModelChoice(id: 'sonnet', label: 'Sonnet'),
    ModelChoice(id: 'fable', label: 'Fable'),
    ModelChoice(id: 'haiku', label: 'Haiku'),
  ];

  static String normalize(String harness) {
    final lower = harness.trim().toLowerCase();
    return switch (lower) {
      'agy' => 'antigravity',
      'claude-code' => 'claude',
      _ => lower,
    };
  }

  static HarnessModelConfig configFor(String harness) {
    final norm = normalize(harness);
    return switch (norm) {
      'claude' => HarnessModelConfig(
          harness: norm,
          pickerCommand: '/model',
          supportsDirectSwitch: true,
          supportsDynamicList: true,
        ),
      'antigravity' => HarnessModelConfig(
          harness: norm,
          pickerCommand: '/model',
          supportsDirectSwitch: true,
          supportsDynamicList: true,
        ),
      'codex' || 'hermes' => HarnessModelConfig(
          harness: norm,
          pickerCommand: '/model',
          supportsDirectSwitch: true,
          supportsDynamicList: false,
        ),
      'opencode' => HarnessModelConfig(
          harness: norm,
          pickerCommand: '/models',
          supportsDirectSwitch: true,
          supportsDynamicList: true,
        ),
      'copilot' => HarnessModelConfig(
          harness: norm,
          pickerCommand: '/model',
          supportsDirectSwitch: false,
          supportsDynamicList: false,
        ),
      _ => HarnessModelConfig(
          harness: norm,
          pickerCommand: '/model',
          supportsDirectSwitch: false,
          supportsDynamicList: false,
        ),
    };
  }

  static List<ModelChoice> staticChoices(String harness) {
    return switch (normalize(harness)) {
      'claude' => _claudeChoices,
      _ => const [],
    };
  }

  static const _claudeCommands = [
    HarnessCommand('/compact', 'Compact conversation'),
    HarnessCommand('/clear', 'Clear conversation'),
    HarnessCommand('/plan', 'Plan mode'),
    HarnessCommand('/resume', 'Resume a session'),
    HarnessCommand('/cost', 'Show session cost'),
    HarnessCommand('/help', 'Show help'),
  ];

  static const _antigravityCommands = [
    HarnessCommand('/compact', 'Compact conversation'),
    HarnessCommand('/plan', 'Plan mode'),
    HarnessCommand('/usage', 'Show quota usage'),
    HarnessCommand('/clear', 'Clear conversation'),
    HarnessCommand('/help', 'Show help'),
  ];

  static const _codexCommands = [
    HarnessCommand('/compact', 'Compact conversation'),
    HarnessCommand('/new', 'Start a new session'),
    HarnessCommand('/diff', 'Show git diff'),
    HarnessCommand('/status', 'Show session status'),
    HarnessCommand('/help', 'Show help'),
  ];

  static const _opencodeCommands = [
    HarnessCommand('/compact', 'Compact conversation'),
    HarnessCommand('/new', 'New session'),
    HarnessCommand('/undo', 'Undo last turn'),
    HarnessCommand('/sessions', 'Switch session'),
    HarnessCommand('/help', 'Show help'),
  ];

  static const _defaultCommands = [
    HarnessCommand('/compact', 'Compact conversation'),
    HarnessCommand('/clear', 'Clear conversation'),
    HarnessCommand('/help', 'Show help'),
  ];

  static List<HarnessCommand> commandsFor(String harness) {
    return switch (normalize(harness)) {
      'claude' => _claudeCommands,
      'antigravity' => _antigravityCommands,
      'codex' => _codexCommands,
      'opencode' => _opencodeCommands,
      _ => _defaultCommands,
    };
  }

  /// The slash commands [typed] may become, [recent] ones first: none once it has a space, or isn't one.
  /// [discovered] are the harness's own ([discover]); the built-in ones it left out, which work only in its
  /// terminal, come after them.
  static List<HarnessCommand> suggest(String harness, String typed, List<String> recent,
      {List<HarnessCommand>? discovered}) {
    if (!typed.startsWith('/') || typed.contains(RegExp(r'\s'))) return const [];
    final picker = HarnessCommand(configFor(harness).pickerCommand, 'Choose a model');
    final known = [
      for (final c in discovered ?? const <HarnessCommand>[])
        if (c.command != picker.command) c,
      for (final c in commandsFor(harness))
        if (discovered == null || !discovered.any((d) => d.answersTo(c.command))) c,
      picker,
    ];
    final lower = typed.toLowerCase();
    final seen = <String>{};
    return [
      for (final c in recent)
        if (c.startsWith('/')) known.where((k) => k.answersTo(c)).firstOrNull ?? HarnessCommand(c, ''),
      ...known,
    ]
        .where((c) => [c.command, ...c.aliases].any((n) => n.toLowerCase().startsWith(lower)) && seen.add(c.command))
        .toList();
  }

  /// Whether [discover] can ask [harness] for its commands.
  static bool listsCommands(String harness) => const {'claude', 'opencode'}.contains(normalize(harness));

  /// Claude Code answers the SDK's `initialize` with its commands and models, and with no prompt it ends
  /// there, with no turn. Without the person's hooks or MCP servers, which it would start each time.
  static const _claudeScript = r"""
cd "$1" || exit
PATH="$PATH:$HOME/.local/bin"
printf '%s\n' '{"type":"control_request","request_id":"1","request":{"subtype":"initialize"}}' |
  claude -p --input-format stream-json --output-format stream-json --verbose --no-session-persistence \
    --strict-mcp-config --settings '{"disableAllHooks":true}'
""";

  /// OpenCode's server loads a folder's commands after its first answers, so this asks until two agree.
  /// Models and the default are asked too, each left empty if an older server doesn't have the route.
  static const _openCodeScript = r"""
PATH="$PATH:$HOME/.opencode/bin"
last= i=0 now=
while [ $i -lt 6 ]; do
  now=$(opencode api GET "/api/command?location%5Bdirectory%5D=$1") || exit
  case "$now" in
    ''|*'"data":[]'*) last= ;;
    *)
      [ "$now" = "$last" ] && break
      last=$now
      ;;
  esac
  i=$((i + 1))
  sleep 0.5
done
m=$(opencode api GET "/api/model?location%5Bdirectory%5D=$1" 2>/dev/null) || m=
d=$(opencode api GET "/api/model/default?location%5Bdirectory%5D=$1" 2>/dev/null) || d=
printf '%s\n%s\n%s\n' "$now" "$m" "$d"
""";

  /// Asks [harness] what it has in [cwd]. Throws when it can't say.
  static Future<HarnessListing> discover(
    String harness,
    String cwd,
    Future<ExecResult> Function(List<String> argv) exec,
  ) async {
    switch (normalize(harness)) {
      case 'antigravity':
        final r = await exec(['sh', '-c', 'PATH="\$PATH:\$HOME/.local/bin" exec agy models']);
        final models = r.truncated ? const <ModelChoice>[] : parseAgyModels(r.out);
        if (models.isEmpty) throw 'Could not list Antigravity models: ${_why(r)}';
        return (models: groupEfforts(models), commands: null);
      case 'claude':
        final r = await exec(['sh', '-c', _claudeScript, 'sh', cwd]);
        final listing = r.truncated ? null : parseClaudeListing(r.out);
        if (listing == null) throw 'Could not list Claude\'s models: ${_why(r)}';
        return listing;
      case 'opencode':
        final r = await exec(['sh', '-c', _openCodeScript, 'sh', Uri.encodeComponent(cwd)]);
        final listing = r.truncated ? null : parseOpenCodeListing(r.out);
        if (listing == null) throw 'Could not list OpenCode\'s models or commands: ${_why(r)}';
        return listing;
      default:
        return (models: null, commands: null);
    }
  }

  static String _why(ExecResult r) {
    if (r.truncated) return 'its answer was cut short';
    final err = r.err.trim();
    if (err.isNotEmpty) return err;
    return r.code == 0 ? 'its answer was not understood' : 'exit ${r.code}';
  }

  /// Claude Code's answer to `initialize`, among whatever else it printed; null when it isn't there.
  static HarnessListing? parseClaudeListing(String stdout) {
    for (final line in const LineSplitter().convert(stdout)) {
      if (!line.contains('"control_response"')) continue;
      try {
        final d = jsonDecode(line);
        if (d case {'type': 'control_response', 'response': {'response': final Map r}}) {
          final listed = [for (final m in r['models'] as List? ?? const []) if (m is Map) m];
          final byDefault = listed.where((m) => m['value'] == 'default').firstOrNull?['resolvedModel'];
          final standsFor = byDefault == null
              ? null
              : listed
                  .where((m) => m['value'] is String && m['displayName'] is String)
                  .where((m) => m['value'] != 'default' && m['resolvedModel'] == byDefault)
                  .firstOrNull?['value'];
          final models = [
            for (final m in r['models'] as List? ?? const [])
              if (m case {'value': final String id, 'displayName': final String name})
                id == 'default'
                    ? ModelChoice(id: id, label: 'Default', detail: m['description'] as String?, efforts: _levels(m))
                    : ModelChoice(
                        id: id,
                        label: name,
                        detail: m['description'] as String?,
                        resolved: m['resolvedModel'] as String? ?? id,
                        efforts: _levels(m),
                        recommended: id == standsFor,
                        extra: m['overflow'] == true),
          ];
          // Its default is one of the others: said on that one, not listed twice.
          if (standsFor != null) models.removeWhere((c) => c.id == 'default');
          final commands = _commands(r['commands']);
          if (models.isEmpty && commands.isEmpty) return null;
          return (models: models.isEmpty ? null : models, commands: commands.isEmpty ? null : commands);
        }
      } catch (_) {} // not the line, or not a form known here
    }
    return null;
  }

  static List<EffortChoice> _levels(Map m) => [
        if (m['supportedEffortLevels'] case final List levels)
          for (final l in levels)
            if (l is String && l.isNotEmpty) (level: l, id: null),
      ];

  static const _effortOrder = ['none', 'minimal', 'low', 'medium', 'high', 'xhigh', 'max'];
  static final _inName = RegExp(r'^(.+?) \((low|medium|high|xhigh|max)\)$', caseSensitive: false);

  /// Antigravity's [name] of a model, `Gemini Neon (High)`, as the model and its effort; the effort is null
  /// when it names none.
  static ({String model, String? effort}) splitEffort(String name) {
    final m = _inName.firstMatch(name.trim());
    return m == null ? (model: name.trim(), effort: null) : (model: m.group(1)!, effort: m.group(2)!.toLowerCase());
  }

  /// Antigravity lists a model once per effort: each as one, with its efforts, where its first was.
  static List<ModelChoice> groupEfforts(List<ModelChoice> models) {
    final efforts = <String, List<EffortChoice>>{};
    for (final m in models) {
      final (:model, :effort) = splitEffort(m.label);
      if (effort != null) (efforts[model] ??= []).add((level: effort, id: m.id));
    }
    final seen = <String>{};
    return [
      for (final m in models)
        if (splitEffort(m.label) case (:final model, effort: _?))
          if (seen.add(model))
            ModelChoice(
              id: m.id,
              label: model,
              detail: m.detail,
              efforts: efforts[model]!
                ..sort((a, b) => _effortOrder.indexOf(a.level).compareTo(_effortOrder.indexOf(b.level))),
            )
          else
            ...const <ModelChoice>[]
        else
          m,
    ];
  }

  /// Splits OpenCode's model reference (`providerID/modelID`) into its parts; null when it has none.
  static ({String providerID, String id})? splitOpenCodeModelRef(String ref) {
    final slash = ref.indexOf('/');
    if (slash <= 0 || slash == ref.length - 1) return null;
    return (providerID: ref.substring(0, slash), id: ref.substring(slash + 1));
  }

  /// OpenCode's `GET /api/command`; null when it isn't one, or it has loaded none yet.
  static List<HarnessCommand>? parseOpenCodeCommands(String stdout) {
    try {
      final commands = _commands((jsonDecode(stdout) as Map)['data']);
      return commands.isEmpty ? null : commands;
    } catch (_) {
      return null;
    }
  }

  /// OpenCode's `GET /api/model` models, as `providerID/modelID` ids with their variants as efforts.
  /// [defaultModel] is its `GET /api/model/default` answer, when known. Null when it lists none.
  static List<ModelChoice>? parseOpenCodeModels(String stdout, {String? defaultModel}) {
    String? recommended;
    if (defaultModel != null && defaultModel.trim().isNotEmpty) {
      try {
        final data = (jsonDecode(defaultModel) as Map)['data'];
        if (data is Map && data['providerID'] is String && data['id'] is String) {
          recommended = '${data['providerID']}/${data['id']}';
        }
      } catch (_) {}
    }
    try {
      final data = (jsonDecode(stdout) as Map)['data'];
      if (data is! List) return null;
      final out = <ModelChoice>[];
      final seen = <String>{};
      for (final m in data) {
        if (m is! Map) continue;
        final provider = m['providerID'] ?? m['provider'], id = m['id'] ?? m['modelID'], name = m['name'];
        if (provider is! String || provider.isEmpty || id is! String || id.isEmpty) continue;
        if (m['enabled'] == false) continue;
        if (m['type'] != null && m['type'] != 'chat') continue;
        final ref = '$provider/$id';
        if (!seen.add(ref)) continue;
        final efforts = <EffortChoice>[];
        final variantIds = <String>{};
        if (m['variants'] case final List variants) {
          for (final v in variants) {
            if (v is! Map) continue;
            final variant = v['id'];
            if (variant is! String || variant.trim().isEmpty || variant == 'default') continue;
            if (variantIds.add(variant)) efforts.add((level: variant, id: null));
          }
        }
        efforts.sort((a, b) {
          final ai = _effortOrder.indexOf(a.level), bi = _effortOrder.indexOf(b.level);
          if (ai < 0 && bi < 0) return a.level.compareTo(b.level);
          if (ai < 0) return 1;
          if (bi < 0) return -1;
          return ai.compareTo(bi);
        });
        out.add(ModelChoice(
          id: ref,
          label: name is String && name.trim().isNotEmpty ? name.trim() : id,
          efforts: efforts,
          recommended: ref == recommended,
        ));
      }
      return out.isEmpty ? null : out;
    } catch (_) {
      return null;
    }
  }

  /// What [_openCodeScript] prints: commands, models, and the default model, one a line; null when none.
  static HarnessListing? parseOpenCodeListing(String stdout) {
    final lines = stdout.split('\n');
    String at(int i) => i < lines.length ? lines[i].trim() : '';
    final commands = parseOpenCodeCommands(at(0));
    final models = parseOpenCodeModels(at(1), defaultModel: at(2));
    if (commands == null && models == null) return null;
    return (models: models, commands: commands);
  }

  static List<HarnessCommand> _commands(Object? list) => [
        for (final c in list as List? ?? const [])
          if (c case {'name': final String name})
            // Claude Code lists its internal and retired ones too.
            if (!name.startsWith('__') && !RegExp(r'^(\(removed\)|Renamed to )').hasMatch('${c['description']}'))
              HarnessCommand(
                '/$name',
                '${c['menuDescription'] ?? c['description'] ?? ''}'.replaceAll(RegExp(r'\s+'), ' ').trim(),
                aliases: [for (final a in c['aliases'] as List? ?? const []) '/$a'],
                needsArgument: RegExp(r'^<(?!optional)|^\w+=').hasMatch('${c['argumentHint'] ?? ''}'),
              ),
      ];

  /// Parses `agy models` stdout, stripping ANSI codes and spinner carriage returns.
  static List<ModelChoice> parseAgyModels(String stdout) {
    final clean = stdout.replaceAll(ansiPattern, '');
    final out = <ModelChoice>[];
    final seen = <String>{};
    for (final rawLine in clean.split('\n')) {
      final cr = rawLine.lastIndexOf('\r');
      final line = (cr >= 0 ? rawLine.substring(cr + 1) : rawLine).trim();
      if (line.isEmpty) continue;
      final m = _agyLine.firstMatch(line);
      if (m == null) continue;
      final id = m.group(1)!;
      final label = m.group(2)!.trim();
      if (seen.add(id)) {
        out.add(ModelChoice(id: id, label: label, detail: id));
      }
    }
    return out;
  }

  static String _cap(String s) => s.isEmpty ? s : s[0].toUpperCase() + s.substring(1);

  static String effortLabel(String s) => s == 'xhigh' ? 'XHigh' : _cap(s);

  static String formatModelName(String raw, {List<ModelChoice> known = const []}) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    final lower = trimmed.toLowerCase();
    String? bareMatch;
    for (final choice in known) {
      // Its efforts first: a model listed as one has the id of one of them.
      for (final e in choice.efforts) {
        if (e.id?.toLowerCase() == lower) return choice.at(e.level).label;
      }
      final id = choice.id.toLowerCase();
      if (id == lower || choice.label.toLowerCase() == lower) return choice.label;
      if (id.contains('/') && id.substring(id.lastIndexOf('/') + 1) == lower) bareMatch ??= choice.label;
    }
    if (bareMatch != null) return bareMatch;

    final slash = trimmed.lastIndexOf('/');
    final bareTrimmed = slash >= 0 && slash < trimmed.length - 1 ? trimmed.substring(slash + 1) : trimmed;
    final bare = slash >= 0 && slash < trimmed.length - 1 ? lower.substring(slash + 1) : lower;
    if (bare == 'gemini-pro-orchestrator-neon') return 'Orchestrator (Neon)';
    if (bare == 'gemini-pro-orchestrator') return 'Orchestrator (Carbon)';

    if (_agyGemini.firstMatch(bare) case final m?) {
      return 'Gemini ${_cap(m.group(1)!)} (${effortLabel(m.group(2)!)})';
    }
    if (_agyClaude.firstMatch(bare) case final m?) {
      return 'Claude ${_cap(m.group(1)!)} ${m.group(2)}.${m.group(3)} (${effortLabel(m.group(4)!)})';
    }

    final noDate = bare.replaceFirst(_dateSuffix, '');
    if (_claudeFamilyFirst.firstMatch(noDate) case final m?) {
      final minor = m.group(3);
      final ver = minor == null ? m.group(2)! : '${m.group(2)}.$minor';
      return '${_cap(m.group(1)!)} $ver';
    }
    if (_claudeVersionFirst.firstMatch(noDate) case final m?) {
      final minor = m.group(2);
      final ver = minor == null ? m.group(1)! : '${m.group(1)}.$minor';
      return '${_cap(m.group(3)!)} $ver';
    }
    if (_claudeAlias.firstMatch(noDate) case final m?) {
      return _cap(m.group(1)!);
    }

    return bareTrimmed;
  }

  static final _claudeBanner = RegExp(r'Claude Code v\d');
  static final _claudeOnBanner = RegExp(r'((?:Opus|Sonnet|Haiku|Fable) \d+(?:\.\d+)?|claude-[a-z0-9.-]+)[^·]* · ');
  static final _claudeSet = RegExp(r'(?:Set model to|Kept model as) `?(?:Default \()?((?:Opus|Sonnet|Haiku|Fable)(?: \d+(?:\.\d+)?)?|claude-[a-z0-9.-]+)');
  static final _claudeEffortSet = RegExp(r'(?:Set effort level to|Effort level set to) (\w+)');
  static final _claudeEffortFoot = RegExp(r'\s\S (\w+) · /effort\s*$');
  static final _claudeEffortBanner = RegExp(r' with (\w+) effort · ');
  static final _agyFoot = RegExp(r' · ((?:Gemini|Claude|GPT)[^·]*?) · (low|medium|high|xhigh)\s*$');
  static final _agyBanner = RegExp(r'Antigravity CLI \d');
  static final _agyOnBanner = RegExp(r'^\s*((?:Orchestrator|Gemini|Claude|GPT)\b.+?)\s*$');
  static final _agyOrchFoot = RegExp(r' · (Orchestrator(?:\s*\([^)]+\))?)\s*$');

  /// Whether [modelOnScreen] can read [harness]'s screen.
  static bool showsModel(String harness) => const {'claude', 'antigravity'}.contains(normalize(harness));

  /// The model [harness]'s [screen] names, for a conversation whose transcript names none yet: Claude Code's
  /// start screen, or what it said of a `/model` since; Antigravity's last row or start banner. Null when it isn't there.
  static String? modelOnScreen(String harness, String screen) {
    final rows = screen.split('\n');
    switch (normalize(harness)) {
      case 'claude':
        final top = rows.lastIndexWhere(_claudeBanner.hasMatch);
        for (final row in rows.skip(top + 1).toList().reversed) {
          if (_claudeSet.firstMatch(row) case final m?) return m.group(1);
        }
        if (top < 0) return null;
        // Under its title, a few rows down in the boxed one.
        for (final row in rows.skip(top + 1).take(12)) {
          if (_claudeOnBanner.firstMatch(row) case final m?) return m.group(1);
        }
        return null;
      case 'antigravity':
        final top = rows.lastIndexWhere(_agyBanner.hasMatch);
        String? bannerModel;
        if (top >= 0) {
          for (final row in rows.skip(top + 1).take(6)) {
            if (_agyOnBanner.firstMatch(row) case final bm?) {
              bannerModel = bm.group(1);
              break;
            }
          }
        }
        for (final row in rows.reversed) {
          if (_agyFoot.firstMatch(row) case final m?) {
            return '${m.group(1)} (${effortLabel(m.group(2)!)})';
          }
          if (_agyOrchFoot.firstMatch(row) case final orch?) {
            return (bannerModel != null && bannerModel.startsWith('Orchestrator')) ? bannerModel : orch.group(1);
          }
        }
        return bannerModel;
      default:
        return null;
    }
  }

  /// The effort Claude Code's [screen] names, for a conversation whose transcript names none yet: what it said of
  /// an `/effort` since it started, its hint by the box, or its start screen. Null when it isn't there.
  static String? effortOnScreen(String harness, String screen) {
    if (normalize(harness) != 'claude') return null;
    final rows = screen.split('\n');
    final top = rows.lastIndexWhere(_claudeBanner.hasMatch);
    final since = rows.skip(top + 1).toList();
    for (final pattern in [_claudeEffortFoot, _claudeEffortSet, _claudeEffortBanner]) {
      final level = since.reversed.map(pattern.firstMatch).nonNulls.firstOrNull?.group(1);
      if (level != null) return level == 'auto' ? null : level;
    }
    return null;
  }

  static bool matchesChoice(String? currentRaw, ModelChoice choice) {
    if (currentRaw == null || currentRaw.trim().isEmpty) return false;
    final cur = currentRaw.trim().toLowerCase();
    final id = choice.id.toLowerCase();
    final label = choice.label.toLowerCase();
    if (cur == id || cur == label) return true;
    // Known exactly, so Opus 5.5 isn't taken for the Opus of now.
    if (choice.resolved case final resolved?) {
      String bare(String s) => s.replaceFirst(RegExp(r'\[[^\]]*\]$'), '').replaceFirst(_dateSuffix, '');
      return bare(cur) == bare(resolved.toLowerCase()) || cur.startsWith('$label ');
    }
    if (id == 'opus' || id == 'sonnet' || id == 'haiku' || id == 'fable') {
      return RegExp('(?:^|[^a-z])$id(?:[^a-z]|\$)').hasMatch(cur);
    }
    return false;
  }
}
