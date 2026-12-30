import 'package:flutter/material.dart';
import '../../models/session.dart';
import '../../services/herdr_client.dart';
import 'agent_avatar.dart';
import 'workspaces.dart';

/// New, the same everywhere: a terminal or one of the machine's agents, in a space that can be changed. It
/// starts at [at] (machine, space: a terminal's own), else where New was last used, with the agent it last
/// started first. From a terminal on a machine whose agents aren't known there's nothing to pick, so it's just
/// a terminal. True once started; its pane is then the selected one.
Future<bool> startNew(BuildContext context, HerdrClientService client, {(String, String)? at}) async {
  Future<bool> start(String m, String space, Map? agent) async {
    if (client.machine != m) client.switchMachine(m);
    final started = await client.createTab(space, agent) != null;
    if (started) client.setLastNew(m, space, agent);
    return started;
  }

  if (at != null && client.agentsOn(at.$1).isEmpty) return start(at.$1, at.$2, null);
  final connected = client.machines.where((m) => !client.isHidden(m) && client.isConnected(m)).toList();
  if (connected.isEmpty) return false;
  final spaces = [
    for (final m in connected)
      for (final ws in client.snapshotOf(m)?.workspaces ?? const <WorkspaceModel>[]) (m, ws),
  ];
  if (spaces.isEmpty) {
    await newSpace(context, client);
    return false;
  }
  int indexOf(String? m, String? space) => spaces.indexWhere((s) => s.$1 == m && s.$2.id == space);
  final last = client.lastNew;
  final first = [
    if (at != null) indexOf(at.$1, at.$2) else indexOf(last?.machine, last?.space),
    indexOf(client.machine, client.selectedPane?.workspaceId),
    0,
  ].firstWhere((i) => i >= 0);

  final picked = await showModalBottomSheet<(String, String, Map?)>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (context) => _NewSheet(client: client, spaces: spaces, first: first, showMachine: connected.length > 1),
  );
  return picked != null && await start(picked.$1, picked.$2, picked.$3);
}

/// Makes a space on the only connected machine, or asks on which.
Future<void> newSpace(BuildContext context, HerdrClientService client) async {
  final connected = client.machines.where((m) => !client.isHidden(m) && client.isConnected(m)).toList();
  if (connected.isEmpty) return;
  final target = connected.length == 1
      ? connected.first
      : await showDialog<String>(
          context: context,
          builder: (context) => SimpleDialog(
            title: const Text('New space on'),
            children: [
              for (final m in connected)
                ListTile(
                  leading: Icon(
                      HerdrClientService.parentOf(m) == null ? Icons.desktop_windows_outlined : Icons.dns_outlined),
                  title: Text(client.nameOf(m)),
                  onTap: () => Navigator.pop(context, m),
                ),
            ],
          ),
        );
  if (target != null) await client.createWorkspace(on: target);
}

class _NewSheet extends StatefulWidget {
  const _NewSheet({required this.client, required this.spaces, required this.first, required this.showMachine});
  final HerdrClientService client;
  final List<(String, WorkspaceModel)> spaces;
  final int first;
  final bool showMachine;

  @override
  State<_NewSheet> createState() => _NewSheetState();
}

class _NewSheetState extends State<_NewSheet> {
  late int _at = widget.first;
  bool _pickingSpace = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context), client = widget.client;
    final (m, ws) = widget.spaces[_at];
    ListTile space((String, WorkspaceModel) s, {Widget? trailing, VoidCallback? onTap}) => ListTile(
          leading: ProjectIcon(name: s.$2.git?.name ?? s.$2.displayName, icon: s.$2.icon, size: 24),
          title: Text(s.$2.displayName, maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: widget.showMachine ? Text(client.nameOf(s.$1)) : null,
          trailing: trailing,
          onTap: onTap,
        );
    final last = client.lastNew?.agent ?? '';
    final agents = client.agentsOn(m);
    final lastAgent = agents.where((a) => a['key'] == last).firstOrNull;
    ListTile agent(Map a) => ListTile(
          leading: AgentIcon(name: '${a['key']}', size: 24),
          title: Text('${a['name']}'),
          trailing: a == lastAgent
              ? Text('Last used', style: theme.textTheme.labelMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant))
              : null,
          onTap: () => Navigator.pop(context, (m, ws.id, a)),
        );
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.75),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
            child: Text(_pickingSpace ? 'Choose space' : 'New', style: theme.textTheme.titleLarge),
          ),
          if (!_pickingSpace) ...[
            space(
              widget.spaces[_at],
              trailing: widget.spaces.length > 1 ? const Icon(Icons.unfold_more) : null,
              onTap: widget.spaces.length > 1 ? () => setState(() => _pickingSpace = true) : null,
            ),
            const Divider(height: 1),
          ],
          Flexible(
            child: ListView(
              shrinkWrap: true,
              padding: const EdgeInsets.only(bottom: 16),
              children: _pickingSpace
                  ? [
                      for (final (i, s) in widget.spaces.indexed)
                        space(
                          s,
                          trailing: i == _at ? Icon(Icons.check, color: theme.colorScheme.primary) : null,
                          onTap: () => setState(() {
                            _at = i;
                            _pickingSpace = false;
                          }),
                        ),
                    ]
                  : [
                      if (lastAgent != null) agent(lastAgent),
                      ListTile(
                        leading: const SizedBox.square(dimension: 24, child: Center(child: Icon(Icons.terminal, size: 20))),
                        title: const Text('Terminal'),
                        onTap: () => Navigator.pop(context, (m, ws.id, null)),
                      ),
                      for (final a in agents)
                        if (a != lastAgent) agent(a),
                    ],
            ),
          ),
        ],
      ),
    );
  }
}
