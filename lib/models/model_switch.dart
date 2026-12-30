import '../services/harness_models.dart';

/// What Claude Code asks after `/model` in a conversation under way, read off its screen, since it
/// reports no status for it: that switching re-reads the history, or that a model needs usage credits.
class ModelPrompt {
  const ModelPrompt({required this.title, required this.body, required this.options, required this.selected});

  final String title;
  final String body;

  /// Its answers, in Claude's words, and the one Enter would pick now.
  final List<String> options;
  final int selected;

  static final _title = RegExp(r'^\s*(Switch (?:model|effort(?: level)?|to \S.*)\?|Change effort(?: level)?\?)\s*$');
  static final _foot = RegExp(r'^\s*enter to confirm\b', caseSensitive: false);
  // The box's own rows are indented by two; an answer by four, or two and the marker.
  static final _option = RegExp(r'^  (❯ |  )(?:\d+\. )?(\S.*?)\s*$');
  static final _rule = RegExp(r'─{10,}');

  /// The question on [screen], or null when there's none there, or not one that can be answered.
  static ModelPrompt? parse(String screen) {
    final rows = screen.split('\n');
    final top = rows.lastIndexWhere(_title.hasMatch);
    if (top < 0) return null;
    final foot = rows.indexWhere(_foot.hasMatch, top);
    // The input box under it means it's over, and this is what it left.
    if (foot < 0 || rows.skip(foot).any(_rule.hasMatch)) return null;
    final body = <String>[], options = <String>[];
    var selected = -1;
    for (final row in rows.sublist(top + 1, foot)) {
      if (row.trim().isEmpty) {
        if (body.isNotEmpty && options.isEmpty) body.add('\n');
        continue;
      }
      final option = _option.firstMatch(row);
      if (option == null) {
        if (options.isNotEmpty) return null;
        body.add(row.trim());
        continue;
      }
      if (option.group(1) == '❯ ') selected = options.length;
      options.add(option.group(2)!);
    }
    if (options.length < 2 || selected < 0) return null;
    return ModelPrompt(
        title: _title.firstMatch(rows[top])!.group(1)!, body: body.join(' ').trim().replaceAll(RegExp(r'\s*\n\s*'), '\n'), options: options, selected: selected);
  }

  bool sameAs(ModelPrompt? other) =>
      other != null && other.title == title && other.options.join('\n') == options.join('\n');
}

/// A switch of Claude Code's model on its way, from sending `/model` until its screen says how it went.
class ModelSwitch {
  ModelSwitch(this.choice, this.baseline, {this.effort, this.effortBaseline});

  final ModelChoice choice;

  /// The transcript's model when it began.
  final String? baseline;

  /// The effort to set once the model is, if one was picked with it, and the transcript's when it began.
  final String? effort, effortBaseline;

  /// What Claude asks, while it waits for the person.
  ModelPrompt? prompt;

  /// Its answer is being pressed.
  bool answering = false;

  bool sent = false, asked = false;

  /// Since when the screen has had nothing to say of it.
  int quiet = 0;

  /// Rises with each answer, so a read from before it is dropped.
  int turn = 0;

  static final _outcome = RegExp(r'(Set model to|Kept model as) `?(\S[^`(]*?)`?(?: and\b.*| \(.*|\.?)\s*$');

  /// How it went, by the last word of it on [screen]: the model set, '' for kept as it was, or null when it
  /// doesn't say. An older switch's words may still be there, so only what fits this one counts.
  String? outcome(String screen) {
    final m = screen.split('\n').map(_outcome.firstMatch).nonNulls.lastOrNull;
    if (m == null) return null;
    if (m.group(1) == 'Kept model as') return asked ? '' : null;
    final name = m.group(2)!;
    return choice.id == 'default' || HarnessModels.matchesChoice(name, choice) ? name : null;
  }

  /// What it changes, in a word.
  String get what => 'model';
}

/// A change of Claude Code's effort to [level]. It's watched as a model's is: Claude has words for keeping the
/// one it had, so it may ask first.
class EffortSwitch extends ModelSwitch {
  EffortSwitch(this.level, String? baseline) : super(const ModelChoice(id: '', label: ''), baseline);

  final String level;

  static final _outcome = RegExp(r'(Set effort level to|Kept effort level as) `?(\w+)');

  @override
  String? outcome(String screen) {
    final m = screen.split('\n').map(_outcome.firstMatch).nonNulls.lastOrNull;
    if (m == null) return null;
    if (m.group(1) == 'Kept effort level as') return asked ? '' : null;
    return m.group(2) == level ? level : null;
  }

  @override
  String get what => 'effort';
}
