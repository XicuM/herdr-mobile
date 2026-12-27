import '../models/transcript.dart';

/// The user's answer for a single [AgentQuestion].
class QuestionAnswer {
  const QuestionAnswer({this.selected = const {}, this.other = ''});

  /// 0-based indices of chosen predefined options.
  final Set<int> selected;

  /// Free-form text entered for the "Other" / custom option.
  final String other;

  bool get hasAnswer => selected.isNotEmpty || other.trim().isNotEmpty;
}

/// One PTY input chunk and how long to wait after sending it so the TUI processes it reliably.
typedef KeyStep = ({String data, Duration delay});

const _navDelay = Duration(milliseconds: 60);
const _submitDelay = Duration(milliseconds: 120);
const _down = '\x1b[B';
const _space = ' ';
const _enter = '\r';

/// Translates [answers] for [prompt] into the sequence of PTY keystrokes expected by [format]'s TUI.
List<KeyStep> buildQuestionKeystrokes(
  TranscriptFormat format,
  QuestionPrompt prompt,
  List<QuestionAnswer> answers,
) {
  final steps = <KeyStep>[];
  void down([int count = 1]) {
    for (var i = 0; i < count; i++) {
      steps.add((data: _down, delay: _navDelay));
    }
  }

  void space() => steps.add((data: _space, delay: _navDelay));
  void enter([Duration delay = _submitDelay]) => steps.add((data: _enter, delay: delay));
  void text(String s) => steps.add((data: s, delay: _submitDelay));

  final entersOtherOnSelect = format == TranscriptFormat.antigravity || format == TranscriptFormat.opencode;

  for (var qi = 0; qi < prompt.questions.length; qi++) {
    final q = prompt.questions[qi];
    final a = qi < answers.length ? answers[qi] : const QuestionAnswer();
    final other = a.other.trim();

    if (!q.multiSelect) {
      if (other.isNotEmpty) {
        down(q.options.length);
        if (entersOtherOnSelect) enter(_navDelay);
        text(other);
        enter();
      } else if (a.selected.isNotEmpty) {
        final idx = a.selected.first;
        down(idx);
        enter();
      }
    } else {
      for (var i = 0; i < q.options.length; i++) {
        if (a.selected.contains(i)) space();
        if (i < q.options.length - 1) down();
      }
      if (other.isNotEmpty) {
        down();
        if (entersOtherOnSelect) enter(_navDelay);
        text(other);
        enter();
      } else if (format == TranscriptFormat.claude) {
        down(q.allowOther ? 2 : 1);
        enter();
      } else {
        enter();
      }
    }
  }

  if (prompt.questions.length > 1 && format != TranscriptFormat.codex) {
    enter();
  }

  return steps;
}
