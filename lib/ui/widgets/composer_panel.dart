import 'package:flutter/material.dart';

import '../../l10n/l10n.dart';
import '../../models/agent_status.dart';
import '../../models/model_switch.dart';
import '../../models/transcript.dart';
import '../../services/harness_models.dart';

const _mono = 'MesloLGS Nerd Font Mono';

/// What shows just above the message box, in the page rather than over it, so the keyboard stays up: the
/// models, the tasks, the slash commands being typed, or what Claude asks about a switch.
class ComposerPanel extends StatelessWidget {
  const ComposerPanel({super.key, required this.maxHeight, required this.child});

  final double maxHeight;
  final Widget child;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(8, 4, 8, 0),
        child: Material(
          color: Theme.of(context).colorScheme.surfaceContainerHigh,
          borderRadius: BorderRadius.circular(16),
          clipBehavior: Clip.antiAlias,
          child: ConstrainedBox(constraints: BoxConstraints(maxHeight: maxHeight), child: child),
        ),
      );
}

/// A 44dp line of the panel.
class _Row extends StatelessWidget {
  const _Row({required this.child, this.trailing, this.selected = false, required this.onTap});

  final Widget child;
  final Widget? trailing;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => Semantics(
        button: true,
        selected: selected,
        child: InkWell(
          onTap: onTap,
          canRequestFocus: false, // the box keeps it, and with it the keyboard
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 44),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(children: [
                Expanded(child: child),
                if (trailing != null) ...[const SizedBox(width: 12), trailing!],
              ]),
            ),
          ),
        ),
      );
}

/// The models [harness] can switch to and, always in sight under them, the efforts of the one marked. Taps
/// only mark: the button, there once something differs from what's in use, says what it will be and applies it.
class ModelList extends StatefulWidget {
  const ModelList({
    super.key,
    required this.harness,
    required this.current,
    this.effort,
    required this.initial,
    required this.fetch,
    required this.onApply,
    required this.onTerminal,
  });

  final String harness;
  final String? current;

  /// The effort [current] is used with, when it's known.
  final String? effort;
  final List<ModelChoice>? initial;
  final Future<List<ModelChoice>> Function({bool force}) fetch;

  /// Another model, or null for the one in use, at an effort set on its own, or null to leave it. Where each
  /// effort is a model, it's that model.
  final void Function(ModelChoice? choice, String? effort) onApply;
  final VoidCallback onTerminal;

  @override
  State<ModelList> createState() => _ModelListState();
}

class _ModelListState extends State<ModelList> {
  late final _dynamic = HarnessModels.configFor(widget.harness).supportsDynamicList;
  late List<ModelChoice> _models = widget.initial ?? const [];
  bool _loading = false, _showExtra = false;
  String? _error;

  /// What was tapped: a model's id (the list may be read again meanwhile), and an effort.
  String? _pickedId, _pickedLevel;
  bool _levelCleared = false;

  @override
  void initState() {
    super.initState();
    if (_dynamic) _load(); // [initial] may be the built-in ones, or old
  }

  Future<void> _load({bool force = false}) async {
    _loading = true;
    _error = null;
    try {
      _models = await widget.fetch(force: force);
    } catch (e) {
      _error = '$e';
    }
    if (mounted) setState(() => _loading = false);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context), scheme = theme.colorScheme;
    final name = widget.current?.trim() ?? '';
    final known = _models.where((c) => HarnessModels.matchesChoice(name, c)).firstOrNull;
    // In use, but not one of those offered.
    final inUse = known ?? (name.isEmpty ? null : ModelChoice(id: name, label: name));
    final marked = _models.where((c) => c.id == _pickedId).firstOrNull ?? inUse;
    final other = marked != null && marked.id != inUse?.id;

    // Another model's effort is its own, which Claude Code doesn't say, so none is marked until it's picked.
    final level = marked == null || _levelCleared
        ? null
        : marked.efforts.any((e) => e.level == _pickedLevel)
            ? _pickedLevel
            : !other
                ? widget.effort
                : marked.effortIsModel
                    ? marked.nearest(widget.effort)?.level
                    : null;
    final clearingCurrent = !other && _levelCleared && (widget.effort?.isNotEmpty ?? false);
    final newLevel = clearingCurrent || (level != null && (other || level != widget.effort));

    final extras = [for (final c in _models) if (c.extra && c.id != inUse?.id) c];
    Widget row(ModelChoice c) => _model(context, c, marked: c.id == marked?.id, inUse: c.id == inUse?.id);
    final rows = [
      if (inUse != null && (known == null || known.extra)) row(inUse),
      for (final c in _models)
        if (!c.extra) row(c),
      if (_loading)
        const SizedBox(
          height: 44,
          child: Center(child: SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2))),
        ),
      if (_error != null)
        _Row(
          onTap: () => setState(() => _load(force: true)),
          trailing: Text(context.l10n.commonRetry),
          child: Text(_error!,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(color: scheme.error)),
        ),
      if (extras.isNotEmpty)
        _Row(
          onTap: () => setState(() => _showExtra = !_showExtra),
          trailing: Icon(_showExtra ? Icons.expand_less : Icons.expand_more, size: 18, color: scheme.onSurfaceVariant),
          child: Text(context.l10n.composerMoreModels,
              style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant)),
        ),
      if (_showExtra) ...extras.map(row),
      if (_showExtra || extras.isEmpty)
        _Row(
          onTap: widget.onTerminal,
          trailing: _dynamic && !_loading && _error == null
              ? IconButton(
                  tooltip: context.l10n.composerRefreshModels,
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.refresh, size: 18),
                  onPressed: () => setState(() => _load(force: true)),
                )
              : null,
          child: Text(context.l10n.composerMoreInTerminal,
              style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant)),
        ),
    ];
    final foot = [
      if (marked != null && marked.efforts.isNotEmpty) _efforts(context, marked, level),
      if (marked != null && (other || newLevel))
        _apply(context, marked, other: other, level: newLevel ? (clearingCurrent ? '' : level) : null),
    ];
    return LayoutBuilder(builder: (context, box) {
      // Too low to keep the foot in sight and still show models: it scrolls with them.
      final low = box.maxHeight < MediaQuery.textScalerOf(context).scale(200);
      return Column(mainAxisSize: MainAxisSize.min, children: [
        Flexible(
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.symmetric(vertical: 4),
            children: [...rows, if (low) ...foot],
          ),
        ),
        if (!low && foot.isNotEmpty) ...[
          Divider(height: 1, color: scheme.outlineVariant),
          ...foot,
        ],
      ]);
    });
  }

  /// The efforts of [choice], from the least, [level] marked.
  Widget _efforts(BuildContext context, ModelChoice choice, String? level) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 12, 4),
      child: Row(children: [
        Text(context.l10n.composerEffort, style: theme.textTheme.labelMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
        const SizedBox(width: 12),
        Expanded(
          child: ExcludeFocus(
            // The box keeps it, and with it the keyboard.
            child: SegmentedButton<String>(
              expandedInsets: EdgeInsets.zero,
              showSelectedIcon: false,
              emptySelectionAllowed: true,
              style: SegmentedButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 2),
                visualDensity: VisualDensity.compact,
                textStyle: theme.textTheme.labelMedium,
              ),
              segments: [
                for (final e in choice.efforts)
                  ButtonSegment(
                    value: e.level,
                    label: FittedBox(
                        fit: BoxFit.scaleDown, child: Text(HarnessModels.effortLabel(e.level), maxLines: 1)),
                  ),
              ],
              selected: {if (level != null) level},
              // Tapping the marked one takes the pick back.
              onSelectionChanged: (s) => setState(() {
                if (s.isEmpty) {
                  _pickedLevel = null;
                  _levelCleared = true;
                } else {
                  _pickedLevel = s.first;
                  _levelCleared = false;
                }
              }),
            ),
          ),
        ),
      ]),
    );
  }

  /// What applying does beyond this conversation, and the button that applies.
  Widget _apply(BuildContext context, ModelChoice choice, {required bool other, required String? level}) {
    final theme = Theme.of(context);
    final claude = HarnessModels.normalize(widget.harness) == 'claude';
    final note = !claude
        ? ''
        : level == 'max'
            ? (other ? context.l10n.composerModelAndMaxNote : context.l10n.composerMaxSessionOnly)
            : context.l10n.composerDefaultNewSessions;
    final shown = level == '' ? null : (level ?? (other ? null : widget.effort));
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 12, 4),
      child: Row(children: [
        Expanded(
          child: Text(note,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
        ),
        const SizedBox(width: 12),
        ConstrainedBox(
          constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * 0.6),
          child: ExcludeFocus(
            child: FilledButton(
              onPressed: () => choice.effortIsModel
                  ? widget.onApply(choice.at(level == '' ? null : level), null)
                  : widget.onApply(other ? choice : null, level),
              child: Text(
                context.l10n.composerUseModel([choice.label, if (shown != null) HarnessModels.effortLabel(shown)].join(' · ')),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ),
        ),
      ]),
    );
  }

  Widget _model(BuildContext context, ModelChoice choice, {required bool marked, required bool inUse}) {
    final theme = Theme.of(context), scheme = theme.colorScheme;
    final detail = [
      if (choice.recommended) context.l10n.commonRecommended,
      if (choice.detail case final d? when d.isNotEmpty && d != choice.id) d,
    ].join(' · ');
    return ColoredBox(
      color: marked ? scheme.secondaryContainer : Colors.transparent,
      child: _Row(
        selected: marked,
        onTap: () => setState(() {
          final next = inUse ? null : choice.id;
          if (next != _pickedId) {
            _pickedId = next;
            _levelCleared = false;
          }
        }),
        trailing: inUse ? Icon(Icons.check, size: 18, color: scheme.primary, semanticLabel: context.l10n.commonInUse) : null,
        child: Row(children: [
          Flexible(
            flex: 0,
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * 0.6),
              child: Text(choice.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyMedium?.copyWith(color: marked ? scheme.onSecondaryContainer : null)),
            ),
          ),
          if (detail.isNotEmpty) ...[
            const SizedBox(width: 12),
            Expanded(
              child: Text(detail,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
            ),
          ],
        ]),
      ),
    );
  }
}

/// The slash commands that what's typed may become; a tap sends one.
class CommandSuggestions extends StatelessWidget {
  const CommandSuggestions({super.key, required this.commands, required this.onPick});

  final List<HarnessCommand> commands;
  final void Function(HarnessCommand command) onPick;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListView(
      shrinkWrap: true,
      padding: const EdgeInsets.symmetric(vertical: 4),
      children: [
        for (final c in commands)
          _Row(
            onTap: () => onPick(c),
            child: Row(children: [
              Flexible(
                child: Text(c.command,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyMedium?.copyWith(fontFamily: _mono)),
              ),
              if (c.description.isNotEmpty) ...[
                const SizedBox(width: 12),
                Flexible(
                  child: Text(c.description,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
                ),
              ],
            ]),
          ),
      ],
    );
  }
}

/// What Claude asks before it switches, in its own words, with its own answers.
class ModelPromptCard extends StatelessWidget {
  const ModelPromptCard({super.key, required this.prompt, required this.answering, required this.onAnswer});

  final ModelPrompt prompt;
  final bool answering;
  final void Function(String option) onAnswer;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(prompt.title, style: theme.textTheme.titleSmall),
          if (prompt.body.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(prompt.body,
                style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
          ],
          const SizedBox(height: 4),
          Wrap(
            alignment: WrapAlignment.end,
            spacing: 8,
            children: [
              for (final o in prompt.options)
                TextButton(onPressed: answering ? null : () => onAnswer(o), child: Text(o)),
            ],
          ),
        ],
      ),
    );
  }
}

/// The agent's current task checklist, shown above the message box when toggled.
class TaskPanel extends StatelessWidget {
  const TaskPanel({super.key, required this.taskList, required this.active, this.showHeader = true});

  final TaskList taskList;
  final bool active;
  final bool showHeader;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final tasks = taskList.tasks;
    final doneColor = AgentStatus.done.on(context);
    final hasFailed = tasks.any((t) => t.status == TaskStatus.failed);
    final countColor = taskList.allDone
        ? doneColor
        : hasFailed
            ? scheme.error
            : scheme.onSurfaceVariant;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (showHeader)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
            child: Row(
              children: [
                Icon(
                  taskList.allDone ? Icons.task_alt : Icons.checklist,
                  size: 18,
                  color: taskList.allDone ? doneColor : scheme.onSurfaceVariant,
                ),
                const SizedBox(width: 8),
                Expanded(child: Text(context.l10n.composerTasks, style: theme.textTheme.titleSmall)),
                Text(
                  '${taskList.completedCount}/${tasks.length}',
                  style: theme.textTheme.labelMedium?.copyWith(color: countColor),
                ),
              ],
            ),
          ),
        LinearProgressIndicator(
          value: taskList.completedCount / tasks.length,
          minHeight: 2,
          backgroundColor: scheme.outlineVariant.withValues(alpha: 0.4),
          color: taskList.allDone
              ? doneColor
              : hasFailed
                  ? scheme.error
                  : scheme.primary,
        ),
        Flexible(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (taskList.explanation.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Text(
                      taskList.explanation,
                      style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                    ),
                  ),
                for (final task in tasks) _row(context, theme, scheme, task, doneColor),
                if (taskList.command.failed && (taskList.command.output?.trim().isNotEmpty ?? false))
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(
                      taskList.command.output!.trim(),
                      style: theme.textTheme.bodySmall?.copyWith(color: scheme.error),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _row(BuildContext context, ThemeData theme, ColorScheme scheme, TaskEntry task, Color doneColor) {
    final l10n = context.l10n;
    final indicator = switch (task.status) {
      TaskStatus.done => Icon(Icons.check_circle, size: 18, color: doneColor, semanticLabel: l10n.commonDone),
      TaskStatus.inProgress => active
          ? const SizedBox.square(
              dimension: 18,
              child: Center(child: StatusGlyph('working', size: 16)),
            )
          : Icon(Icons.timelapse, size: 18, color: AgentStatus.working.on(context), semanticLabel: l10n.commonInProgress),
      TaskStatus.pending => Icon(Icons.radio_button_unchecked, size: 18, color: scheme.outline, semanticLabel: l10n.commonPending),
      TaskStatus.skipped =>
        Icon(Icons.remove_circle_outline, size: 18, color: scheme.onSurfaceVariant, semanticLabel: l10n.commonSkipped),
      TaskStatus.failed => Icon(Icons.error_outline, size: 18, color: scheme.error, semanticLabel: l10n.commonFailed),
    };
    final label = task.status == TaskStatus.inProgress && task.activeTitle.isNotEmpty ? task.activeTitle : task.title;
    final style = switch (task.status) {
      TaskStatus.done => theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
      TaskStatus.inProgress => theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurface, fontWeight: FontWeight.w500),
      TaskStatus.pending => theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurface),
      TaskStatus.skipped => theme.textTheme.bodyMedium?.copyWith(
          color: scheme.onSurfaceVariant,
          decoration: TextDecoration.lineThrough,
          decorationColor: scheme.onSurfaceVariant,
        ),
      TaskStatus.failed => theme.textTheme.bodyMedium?.copyWith(color: scheme.error),
    };
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(padding: const EdgeInsets.only(top: 2), child: indicator),
          const SizedBox(width: 12),
          Expanded(child: Text(label, style: style)),
        ],
      ),
    );
  }
}
