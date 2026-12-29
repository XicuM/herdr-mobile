import 'package:flutter/material.dart';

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

/// The models [harness] can switch to, a line each, the [current] one ticked.
class ModelList extends StatefulWidget {
  const ModelList({
    super.key,
    required this.harness,
    required this.current,
    this.effort,
    required this.initial,
    required this.fetch,
    required this.onPick,
    required this.onEffort,
    required this.onTerminal,
  });

  final String harness;
  final String? current;

  /// The effort [current] is used with, when it's known.
  final String? effort;
  final List<ModelChoice>? initial;
  final Future<List<ModelChoice>> Function({bool force}) fetch;

  /// The model tapped, or null for the one already in use.
  final void Function(ModelChoice? choice) onPick;

  /// Another effort tapped, for [model], the one in use.
  final void Function(ModelChoice model, String level) onEffort;
  final VoidCallback onTerminal;

  @override
  State<ModelList> createState() => _ModelListState();
}

class _ModelListState extends State<ModelList> {
  late final _dynamic = HarnessModels.configFor(widget.harness).supportsDynamicList;
  late List<ModelChoice> _models = widget.initial ?? const [];
  bool _loading = false;
  String? _error;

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
    final current = widget.current?.trim() ?? '';
    final known = _models.any((c) => HarnessModels.matchesChoice(current, c));
    return ListView(
      shrinkWrap: true,
      padding: const EdgeInsets.symmetric(vertical: 4),
      children: [
        if (HarnessModels.normalize(widget.harness) == 'claude')
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 2),
            child: Text('Also sets the default for new sessions there',
                style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
          ),
        // In use, but not one of those offered.
        if (current.isNotEmpty && !known) _model(context, ModelChoice(id: current, label: current), true),
        for (final c in _models) ...[
          _model(context, c, HarnessModels.matchesChoice(current, c)),
          if (c.efforts.isNotEmpty && HarnessModels.matchesChoice(current, c)) _efforts(c),
        ],
        if (_loading)
          const SizedBox(
            height: 44,
            child: Center(child: SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2))),
          ),
        if (_error != null)
          _Row(
            onTap: () => setState(() => _load(force: true)),
            trailing: const Text('Retry'),
            child: Text(_error!,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(color: scheme.error)),
          ),
        _Row(
          onTap: widget.onTerminal,
          trailing: _dynamic && !_loading && _error == null
              ? IconButton(
                  tooltip: 'Refresh models',
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.refresh, size: 18),
                  onPressed: () => setState(() => _load(force: true)),
                )
              : null,
          child: Text('More in terminal…',
              style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant)),
        ),
      ],
    );
  }

  /// The efforts of [choice], the model in use, under it.
  Widget _efforts(ModelChoice choice) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
        child: ExcludeFocus(
          // The box keeps it, and with it the keyboard.
          child: Wrap(spacing: 8, children: [
            for (final e in choice.efforts)
              ChoiceChip(
                label: Text(HarnessModels.effortLabel(e.level)),
                tooltip: '${HarnessModels.effortLabel(e.level)} effort',
                showCheckmark: false,
                selected: e.level == widget.effort,
                onSelected: (_) => e.level == widget.effort ? widget.onPick(null) : widget.onEffort(choice, e.level),
              ),
          ]),
        ),
      );

  Widget _model(BuildContext context, ModelChoice choice, bool selected) {
    final scheme = Theme.of(context).colorScheme;
    return _Row(
      selected: selected,
      onTap: () => widget.onPick(selected ? null : choice),
      trailing: selected ? Icon(Icons.check, size: 18, color: scheme.primary) : null,
      child: Text(choice.label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: selected ? scheme.primary : null)),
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
  const TaskPanel({super.key, required this.taskList, required this.active});

  final TaskList taskList;
  final bool active;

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
              Expanded(child: Text('Tasks', style: theme.textTheme.titleSmall)),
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
    final indicator = switch (task.status) {
      TaskStatus.done => Icon(Icons.check_circle, size: 18, color: doneColor, semanticLabel: 'Done'),
      TaskStatus.inProgress => active
          ? const SizedBox.square(
              dimension: 18,
              child: Center(child: StatusGlyph('working', size: 16)),
            )
          : Icon(Icons.timelapse, size: 18, color: AgentStatus.working.on(context), semanticLabel: 'In progress'),
      TaskStatus.pending => Icon(Icons.radio_button_unchecked, size: 18, color: scheme.outline, semanticLabel: 'Pending'),
      TaskStatus.skipped =>
        Icon(Icons.remove_circle_outline, size: 18, color: scheme.onSurfaceVariant, semanticLabel: 'Skipped'),
      TaskStatus.failed => Icon(Icons.error_outline, size: 18, color: scheme.error, semanticLabel: 'Failed'),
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
