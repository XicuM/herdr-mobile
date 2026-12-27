import 'package:flutter/material.dart';
import '../../services/harness_models.dart';
import 'agent_avatar.dart';

/// Result returned by [showCommandSheet].
sealed class ModelSelectorResult {
  const ModelSelectorResult();
}

class SelectedModel extends ModelSelectorResult {
  const SelectedModel(this.choice);
  final ModelChoice choice;
}

class OpenTerminalPicker extends ModelSelectorResult {
  const OpenTerminalPicker();
}

class RunSlashCommand extends ModelSelectorResult {
  const RunSlashCommand(this.command);
  final String command;
}

/// Opens the unified commands and model selector bottom sheet for [harness].
Future<ModelSelectorResult?> showCommandSheet(
  BuildContext context, {
  required String harness,
  String? currentRaw,
  String? activeModelLabel,
  required List<ModelChoice>? initialModels,
  required Future<List<ModelChoice>> Function({bool force}) fetchModels,
  List<String> recentCommands = const [],
}) {
  return showModalBottomSheet<ModelSelectorResult>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (context) => CommandSheet(
      harness: harness,
      currentRaw: currentRaw,
      activeModelLabel: activeModelLabel,
      initialModels: initialModels,
      fetchModels: fetchModels,
      recentCommands: recentCommands,
    ),
  );
}

class CommandSheet extends StatefulWidget {
  const CommandSheet({
    super.key,
    required this.harness,
    this.currentRaw,
    this.activeModelLabel,
    required this.initialModels,
    required this.fetchModels,
    this.recentCommands = const [],
  });

  final String harness;
  final String? currentRaw;
  final String? activeModelLabel;
  final List<ModelChoice>? initialModels;
  final Future<List<ModelChoice>> Function({bool force}) fetchModels;
  final List<String> recentCommands;

  @override
  State<CommandSheet> createState() => _CommandSheetState();
}

class _CommandSheetState extends State<CommandSheet> {
  late final HarnessModelConfig _config = HarnessModels.configFor(widget.harness);
  late final List<HarnessCommand> _commands = HarnessModels.commandsFor(widget.harness);
  late final bool _hasInSheetModels =
      HarnessModels.staticChoices(widget.harness).isNotEmpty || _config.supportsDynamicList;
  late List<ModelChoice> _models = widget.initialModels ?? const [];
  bool _showingModels = false;
  bool _loading = false;
  String? _error;

  void _openModelsView() {
    setState(() => _showingModels = true);
    if (_config.supportsDynamicList && _models.isEmpty && !_loading) {
      _load(force: false);
    }
  }

  Future<void> _load({required bool force}) async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final fetched = await widget.fetchModels(force: force);
      if (!mounted) return;
      setState(() {
        _models = fetched;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '$e';
        _loading = false;
      });
    }
  }

  List<ModelChoice> get _displayModels {
    final out = List<ModelChoice>.from(_models);
    final raw = widget.currentRaw?.trim();
    if (raw != null && raw.isNotEmpty && !out.any((c) => HarnessModels.matchesChoice(raw, c))) {
      final formatted = HarnessModels.formatModelName(raw, known: out);
      out.insert(
        0,
        ModelChoice(
          id: raw,
          label: formatted,
          detail: raw != formatted ? raw : null,
        ),
      );
    }
    return out;
  }

  List<String> get _extraRecentCommands {
    final builtIn = _commands.map((c) => c.command).toSet();
    return widget.recentCommands.where((c) => c.startsWith('/') && !builtIn.contains(c)).toList();
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: _showingModels ? _buildModelsView(context) : _buildCommandsView(context),
      ),
    );
  }

  Widget _buildCommandsView(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final extras = _extraRecentCommands;
    final maxHeight = MediaQuery.sizeOf(context).height * 0.5;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ListTile(
          leading: AgentIcon(name: widget.harness, size: 22),
          title: const Text('Model'),
          subtitle: Text(
            widget.activeModelLabel ?? 'Select model',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          trailing: _hasInSheetModels
              ? const Icon(Icons.chevron_right)
              : Text(
                  _config.pickerCommand,
                  style: theme.textTheme.bodySmall?.copyWith(
                    fontFamily: 'MesloLGS Nerd Font Mono',
                    color: scheme.onSurfaceVariant,
                  ),
                ),
          onTap: _hasInSheetModels
              ? _openModelsView
              : () => Navigator.of(context).pop(const OpenTerminalPicker()),
        ),
        const Divider(height: 1),
        ConstrainedBox(
          constraints: BoxConstraints(maxHeight: maxHeight),
          child: ListView(
            shrinkWrap: true,
            children: [
              for (final cmd in _commands)
                ListTile(
                  dense: true,
                  title: Text(
                    cmd.command,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontFamily: 'MesloLGS Nerd Font Mono',
                    ),
                  ),
                  subtitle: Text(
                    cmd.description,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  onTap: () => Navigator.of(context).pop(RunSlashCommand(cmd.command)),
                ),
            ],
          ),
        ),
        if (extras.isNotEmpty) ...[
          const Divider(height: 1),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
            child: Row(
              children: [
                for (final cmd in extras) ...[
                  ActionChip(
                    label: Text(
                      cmd,
                      style: const TextStyle(fontFamily: 'MesloLGS Nerd Font Mono'),
                    ),
                    onPressed: () => Navigator.of(context).pop(RunSlashCommand(cmd)),
                  ),
                  const SizedBox(width: 8),
                ],
              ],
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildModelsView(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final items = _displayModels;
    final maxHeight = MediaQuery.sizeOf(context).height * 0.5;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 0, 8, 8),
          child: Row(
            children: [
              IconButton(
                tooltip: 'Back to commands',
                icon: const Icon(Icons.arrow_back),
                onPressed: () => setState(() => _showingModels = false),
              ),
              AgentIcon(name: widget.harness, size: 20),
              const SizedBox(width: 10),
              Expanded(
                child: Text('Model', style: theme.textTheme.titleMedium),
              ),
              if (_config.supportsDynamicList)
                IconButton(
                  tooltip: 'Refresh models',
                  icon: _loading
                      ? const SizedBox.square(
                          dimension: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.refresh),
                  onPressed: _loading ? null : () => _load(force: true),
                ),
            ],
          ),
        ),
        if (_loading && items.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 20),
            child: Center(
              child: SizedBox.square(
                dimension: 24,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
          )
        else if (_error != null && items.isEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
            child: Row(
              children: [
                Icon(Icons.error_outline, size: 18, color: scheme.error),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _error!,
                    style: theme.textTheme.bodySmall?.copyWith(color: scheme.error),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                TextButton(
                  onPressed: () => _load(force: true),
                  child: const Text('Retry'),
                ),
              ],
            ),
          )
        else if (items.isNotEmpty)
          ConstrainedBox(
            constraints: BoxConstraints(maxHeight: maxHeight),
            child: ListView.builder(
              shrinkWrap: true,
              itemCount: items.length,
              itemBuilder: (context, i) {
                final choice = items[i];
                final selected = HarnessModels.matchesChoice(widget.currentRaw, choice);
                return ListTile(
                  selected: selected,
                  title: Text(choice.label, maxLines: 1, overflow: TextOverflow.ellipsis),
                  subtitle: choice.detail != null && choice.detail != choice.label
                      ? Text(
                          choice.detail!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            fontFamily: 'MesloLGS Nerd Font Mono',
                            color: scheme.onSurfaceVariant,
                          ),
                        )
                      : null,
                  trailing: selected ? Icon(Icons.check, color: scheme.primary) : null,
                  onTap: () => Navigator.of(context).pop(SelectedModel(choice)),
                );
              },
            ),
          ),
        const Divider(height: 1),
        ListTile(
          leading: const Icon(Icons.terminal),
          title: const Text('Open picker in terminal'),
          trailing: Text(
            _config.pickerCommand,
            style: theme.textTheme.bodySmall?.copyWith(
              fontFamily: 'MesloLGS Nerd Font Mono',
              color: scheme.onSurfaceVariant,
            ),
          ),
          onTap: () => Navigator.of(context).pop(const OpenTerminalPicker()),
        ),
      ],
    );
  }
}
