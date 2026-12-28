import 'chat_feed.dart';

/// A selectable model for a coding agent harness.
class ModelChoice {
  const ModelChoice({
    required this.id,
    required this.label,
    this.detail,
  });

  final String id;
  final String label;
  final String? detail;
}

/// A built-in slash command offered for a coding agent harness.
class HarnessCommand {
  const HarnessCommand(this.command, this.description);

  final String command;
  final String description;
}

/// How a harness lists and switches models.
class HarnessModelConfig {
  const HarnessModelConfig({
    required this.harness,
    required this.pickerCommand,
    required this.supportsDirectSwitch,
    required this.supportsDynamicList,
  });

  final String harness;
  final String pickerCommand;
  final bool supportsDirectSwitch;
  final bool supportsDynamicList;

  String switchCommand(String id) => supportsDirectSwitch ? '/model $id' : pickerCommand;
}

/// Registry, parser, and formatter for active models across coding agent harnesses.
class HarnessModels {
  static final _ansi = RegExp(r'\x1b\[[0-9;:?]*[ -/]*[@-~]|\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)');
  static final _agyLine = RegExp(r'^([A-Za-z0-9][A-Za-z0-9._:/-]+)\s{2,}(.+?)\s*$');
  static final _dateSuffix = RegExp(r'-\d{8}$');
  static final _claudeFamilyFirst = RegExp(r'^claude-(opus|sonnet|haiku|fable)-(\d+)(?:-(\d+))?$');
  static final _claudeVersionFirst = RegExp(r'^claude-(\d+)(?:-(\d+))?-(opus|sonnet|haiku)$');
  static final _claudeAlias = RegExp(r'^(default|opus|sonnet|haiku|fable)$');
  static final _agyGemini = RegExp(r'^gemini-(?:\d+-)?(neon|carbon|helium|hydrogen|argon)-(low|medium|high|xhigh)$');
  static final _agyClaude = RegExp(r'^claude-(opus|sonnet|haiku)-(\d+)-(\d+)-(low|medium|high|xhigh)$');

  static const _claudeChoices = [
    ModelChoice(id: 'default', label: 'Default'),
    ModelChoice(id: 'opus', label: 'Opus'),
    ModelChoice(id: 'sonnet', label: 'Sonnet'),
    ModelChoice(id: 'haiku', label: 'Haiku'),
    ModelChoice(id: 'fable', label: 'Fable'),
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
          supportsDynamicList: false,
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
          supportsDirectSwitch: false,
          supportsDynamicList: false,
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
  static List<HarnessCommand> suggest(String harness, String typed, List<String> recent) {
    if (!typed.startsWith('/') || typed.contains(RegExp(r'\s'))) return const [];
    final known = [...commandsFor(harness), HarnessCommand(configFor(harness).pickerCommand, 'Choose a model')];
    final lower = typed.toLowerCase();
    final seen = <String>{};
    return [
      for (final c in recent)
        if (c.startsWith('/')) known.where((k) => k.command == c).firstOrNull ?? HarnessCommand(c, ''),
      ...known,
    ].where((c) => c.command.toLowerCase().startsWith(lower) && seen.add(c.command)).toList();
  }

  static Future<List<ModelChoice>> fetch(
    String harness,
    Future<ExecResult> Function(List<String> argv) exec,
  ) async {
    final norm = normalize(harness);
    if (norm == 'antigravity') {
      final r = await exec(['agy', 'models']);
      final models = parseAgyModels(r.out);
      if (r.code != 0 && models.isEmpty) {
        final msg = r.err.trim().isNotEmpty ? r.err.trim() : 'exit ${r.code}';
        throw 'Could not list Antigravity models: $msg';
      }
      return models;
    }
    if (norm == 'claude') return staticChoices('claude');
    return const [];
  }

  /// Parses `agy models` stdout, stripping ANSI codes and spinner carriage returns.
  static List<ModelChoice> parseAgyModels(String stdout) {
    final clean = stdout.replaceAll(_ansi, '');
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

  static String _effort(String s) => s == 'xhigh' ? 'XHigh' : _cap(s);

  static String formatModelName(String raw, {List<ModelChoice> known = const []}) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    final lower = trimmed.toLowerCase();
    for (final choice in known) {
      if (choice.id.toLowerCase() == lower || choice.label.toLowerCase() == lower) {
        return choice.label;
      }
    }

    if (lower == 'gemini-pro-orchestrator-neon') return 'Orchestrator (Neon)';
    if (lower == 'gemini-pro-orchestrator') return 'Orchestrator (Carbon)';

    if (_agyGemini.firstMatch(lower) case final m?) {
      return 'Gemini ${_cap(m.group(1)!)} (${_effort(m.group(2)!)})';
    }
    if (_agyClaude.firstMatch(lower) case final m?) {
      return 'Claude ${_cap(m.group(1)!)} ${m.group(2)}.${m.group(3)} (${_effort(m.group(4)!)})';
    }

    final noDate = lower.replaceFirst(_dateSuffix, '');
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

    return trimmed;
  }

  static bool matchesChoice(String? currentRaw, ModelChoice choice) {
    if (currentRaw == null || currentRaw.trim().isEmpty) return false;
    final cur = currentRaw.trim().toLowerCase();
    final id = choice.id.toLowerCase();
    final label = choice.label.toLowerCase();
    if (cur == id || cur == label) return true;
    if (id == 'opus' || id == 'sonnet' || id == 'haiku' || id == 'fable') {
      return RegExp('(?:^|[^a-z])$id(?:[^a-z]|\$)').hasMatch(cur);
    }
    return false;
  }
}
