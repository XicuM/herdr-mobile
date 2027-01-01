import 'package:flutter/material.dart';
import '../../l10n/l10n.dart';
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
    return await newSpace(context, client);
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

/// Opens a folder picker sheet to create a new space on [on] (or any connected machine when null).
/// Returns true when a new space was created; its terminal is then the selected one.
Future<bool> newSpace(BuildContext context, HerdrClientService client, {String? on}) async {
  final connected = client.machines.where((m) => !client.isHidden(m) && client.isConnected(m)).toList();
  final List<String> machines;
  final String initial;
  if (on != null) {
    if (!client.isConnected(on)) return false;
    machines = [on];
    initial = on;
  } else {
    if (connected.isEmpty) return false;
    machines = connected;
    initial = connected.contains(client.machine) ? client.machine : connected.first;
  }
  final picked = await showModalBottomSheet<({String machine, String? folder})>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (context) => _NewSpaceSheet(client: client, machines: machines, initialMachine: initial),
  );
  if (picked == null) return false;
  final made = await client.createWorkspace(folder: picked.folder, on: picked.machine);
  if (made == null) return false;
  if (client.machine != picked.machine) {
    client.switchMachine(picked.machine);
    client.selectPane(made);
  }
  return true;
}

class _NewSpaceSheet extends StatefulWidget {
  const _NewSpaceSheet({required this.client, required this.machines, required this.initialMachine});
  final HerdrClientService client;
  final List<String> machines;
  final String initialMachine;

  @override
  State<_NewSpaceSheet> createState() => _NewSpaceSheetState();
}

class _NewSpaceSheetState extends State<_NewSpaceSheet> {
  late String _machine = widget.initialMachine;
  bool _pickingMachine = false;
  String? _path;
  String? _home;
  List<String> _dirs = const [];
  bool _loading = true;
  String? _error;
  String? _asked; // the folder last asked for, to retry when it failed
  bool _showHidden = false;
  int _req = 0;
  final _filter = TextEditingController();

  @override
  void initState() {
    super.initState();
    _load(null);
  }

  @override
  void dispose() {
    _filter.dispose();
    super.dispose();
  }

  Future<void> _load(String? path) async {
    final id = ++_req;
    _asked = path;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final res = await widget.client.listFolders(_machine, path: path, showHidden: _showHidden);
      if (!mounted || id != _req) return;
      setState(() {
        _path = res.path;
        _home = res.home;
        _dirs = res.dirs;
        _filter.clear();
        _loading = false;
      });
    } catch (e) {
      if (!mounted || id != _req) return;
      setState(() {
        _error = '$e';
        _loading = false;
      });
    }
  }

  String _childPath(String name) {
    final base = _path ?? '';
    return base == '/' ? '/$name' : '$base/$name';
  }

  String? _parentPath() {
    final raw = _path;
    if (raw == null || raw == '/' || raw.isEmpty) return null;
    final p = raw.length > 1 && raw.endsWith('/') ? raw.substring(0, raw.length - 1) : raw;
    final i = p.lastIndexOf('/');
    return i <= 0 ? '/' : p.substring(0, i);
  }

  String _displayPath() {
    final p = _path;
    if (p == null || p.isEmpty) return '~';
    final home = _home;
    if (home != null && home.isNotEmpty) {
      if (p == home) return '~';
      if (p.startsWith('$home/')) return '~/${p.substring(home.length + 1)}';
    }
    return p;
  }

  String _folderLabel() {
    final p = _path;
    if (p == null || p.isEmpty || (_home != null && p == _home)) return '~';
    if (p == '/') return '/';
    return p.substring(p.lastIndexOf('/') + 1);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final client = widget.client;
    final q = _filter.text.trim();
    final isPath = q.startsWith('/') || q.startsWith('~');
    final filteredDirs = isPath || q.isEmpty
        ? _dirs
        : _dirs.where((d) => d.toLowerCase().contains(q.toLowerCase())).toList();
    final parent = _parentPath();

    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.78),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(_pickingMachine ? 8 : 20, 0, 20, 4),
              child: Row(
                children: [
                  if (_pickingMachine)
                    IconButton(
                      icon: const Icon(Icons.arrow_back),
                      tooltip: MaterialLocalizations.of(context).backButtonTooltip,
                      onPressed: () => setState(() => _pickingMachine = false),
                    ),
                  Expanded(
                    child: Text(
                      _pickingMachine ? context.l10n.newChooseMachine : context.l10n.homeNewSpace,
                      style: theme.textTheme.titleLarge,
                    ),
                  ),
                ],
              ),
            ),
            if (widget.machines.length > 1)
              if (_pickingMachine)
                Flexible(
                  child: ListView(
                    shrinkWrap: true,
                    padding: const EdgeInsets.only(bottom: 16),
                    children: [
                      for (final m in widget.machines)
                        ListTile(
                          leading: Icon(
                            HerdrClientService.parentOf(m) == null ? Icons.desktop_windows_outlined : Icons.dns_outlined,
                          ),
                          title: Text(client.nameOf(m)),
                          trailing: m == _machine ? Icon(Icons.check, color: theme.colorScheme.primary) : null,
                          onTap: () {
                            setState(() {
                              _machine = m;
                              _pickingMachine = false;
                              _path = null;
                              _home = null;
                              _dirs = const [];
                              _filter.clear();
                            });
                            _load(null);
                          },
                        ),
                    ],
                  ),
                )
              else ...[
                ListTile(
                  dense: true,
                  leading: Icon(
                    HerdrClientService.parentOf(_machine) == null ? Icons.desktop_windows_outlined : Icons.dns_outlined,
                  ),
                  title: Text(client.nameOf(_machine), maxLines: 1, overflow: TextOverflow.ellipsis),
                  trailing: const Icon(Icons.unfold_more),
                  onTap: () => setState(() => _pickingMachine = true),
                ),
                const Divider(height: 1),
              ],
            if (!_pickingMachine) ...[
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                child: Row(
                  children: [
                    IconButton(
                      icon: const Icon(Icons.arrow_upward, size: 20),
                      tooltip: context.l10n.newParentFolder,
                      onPressed: _loading || parent == null ? null : () => _load(parent),
                    ),
                    Expanded(
                      child: Text(
                        _displayPath(),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium?.copyWith(fontFamily: 'monospace'),
                      ),
                    ),
                    IconButton(
                      icon: Icon(_showHidden ? Icons.visibility : Icons.visibility_off_outlined, size: 20),
                      tooltip: _showHidden ? context.l10n.newHideHiddenFolders : context.l10n.newShowHiddenFolders,
                      onPressed: _loading
                          ? null
                          : () {
                              setState(() => _showHidden = !_showHidden);
                              _load(_path);
                            },
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: TextField(
                  controller: _filter,
                  onChanged: (_) => setState(() {}),
                  textInputAction: TextInputAction.go,
                  onSubmitted: (_) {
                    final submitted = _filter.text.trim();
                    if (submitted.startsWith('/') || submitted.startsWith('~')) {
                      _load(submitted);
                    } else if (filteredDirs.length == 1) {
                      _load(_childPath(filteredDirs.first));
                    }
                  },
                  decoration: InputDecoration(
                    isDense: true,
                    prefixIcon: const Icon(Icons.search, size: 18),
                    hintText: context.l10n.newFilterOrPath,
                    border: const OutlineInputBorder(),
                    suffixIcon: _filter.text.isEmpty
                        ? null
                        : IconButton(
                            icon: const Icon(Icons.clear, size: 18),
                            onPressed: () {
                              _filter.clear();
                              setState(() {});
                            },
                          ),
                  ),
                ),
              ),
              Flexible(
                child: _loading
                    ? const Padding(
                        padding: EdgeInsets.all(24),
                        child: Center(child: CircularProgressIndicator()),
                      )
                    : _error != null
                        ? Padding(
                            padding: const EdgeInsets.all(24),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  _error!,
                                  textAlign: TextAlign.center,
                                  style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.error),
                                ),
                                const SizedBox(height: 12),
                                Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    TextButton(onPressed: () => _load(_asked), child: Text(context.l10n.commonRetry)),
                                    if (_path != null && _path != _home)
                                      TextButton(onPressed: () => _load(null), child: Text(context.l10n.newGoToHome)),
                                  ],
                                ),
                              ],
                            ),
                          )
                        : ListView(
                            shrinkWrap: true,
                            children: [
                              if (isPath && q != _displayPath())
                                ListTile(
                                  dense: true,
                                  leading: const Icon(Icons.subdirectory_arrow_right),
                                  title: Text(context.l10n.newOpenPath(q)),
                                  onTap: () => _load(q),
                                ),
                              for (final d in filteredDirs)
                                ListTile(
                                  dense: true,
                                  leading: const Icon(Icons.folder_outlined),
                                  title: Text(d, maxLines: 1, overflow: TextOverflow.ellipsis),
                                  trailing: const Icon(Icons.chevron_right, size: 18),
                                  onTap: () => _load(_childPath(d)),
                                ),
                              if (filteredDirs.isEmpty && !isPath)
                                Padding(
                                  padding: const EdgeInsets.all(24),
                                  child: Center(
                                    child: Text(
                                      q.isEmpty ? context.l10n.newNoSubfolders : context.l10n.newNoMatchingFolders,
                                      style: theme.textTheme.bodyMedium
                                          ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                                    ),
                                  ),
                                ),
                            ],
                          ),
              ),
              const Divider(height: 1),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
                child: FilledButton.icon(
                  onPressed: _loading || _error != null || _path == null
                      ? null
                      : () => Navigator.pop(context, (machine: _machine, folder: _path)),
                  icon: const Icon(Icons.add),
                  label: Text(context.l10n.newCreateIn(_folderLabel())),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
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
          leading: ProjectIcon(
            name: s.$2.git?.name ?? s.$2.displayName,
            icon: client.spaceIconOf(s.$1, s.$2),
            emoji: client.spaceEmoji(s.$1, s.$2.id),
            cover: client.spaceImage(s.$1, s.$2.id) != null,
            size: 24,
          ),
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
              ? Text(context.l10n.commonLastUsed, style: theme.textTheme.labelMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant))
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
            padding: EdgeInsets.fromLTRB(_pickingSpace ? 8 : 20, 0, 20, 4),
            child: Row(
              children: [
                if (_pickingSpace)
                  IconButton(
                    icon: const Icon(Icons.arrow_back),
                    tooltip: MaterialLocalizations.of(context).backButtonTooltip,
                    onPressed: () => setState(() => _pickingSpace = false),
                  ),
                Expanded(
                  child: Text(
                    _pickingSpace ? context.l10n.newChooseSpace : context.l10n.homeNew,
                    style: theme.textTheme.titleLarge,
                  ),
                ),
              ],
            ),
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
                        title: Text(context.l10n.commonTerminal),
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
