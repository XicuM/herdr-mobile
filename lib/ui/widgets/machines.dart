import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../services/herdr_client.dart';

/// Some machines ([only]: search results, the machines a core reaches on its page), each with its icon (a
/// computer the phone dials, a server one reaches), how it's doing under its name (a dot and words), and a
/// switch. Tap one to edit or remove it ([showMachinePage]); reorder machines from the drawer header
/// ([showReorderMachinesDialog]). The drawer lists every machine ([WorkspaceList]).
class MachineList extends StatelessWidget {
  final HerdrClientService client;
  final List<String> only;

  const MachineList({super.key, required this.client, required this.only});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: client,
      builder: (context, _) => ListView(
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        padding: EdgeInsets.zero,
        children: [
          for (final m in only)
            ListTile(
              key: ValueKey(m),
              contentPadding: const EdgeInsets.only(left: 16, right: 12),
              onTap: () => showMachinePage(context, client, m),
              leading:
                  Icon(HerdrClientService.parentOf(m) == null ? Icons.desktop_windows_outlined : Icons.dns_outlined),
              minLeadingWidth: 24,
              title: Text(client.nameOf(m), maxLines: 1, overflow: TextOverflow.ellipsis),
              // How it is: its dot (green connected, the error colour on error, hollow otherwise) and that in
              // words, an error in the error colour; the whole error and its target are on its page.
              subtitle: Row(
                children: [
                  Container(
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: client.isOff(m)
                          ? null
                          : client.errorOf(m) != null
                              ? scheme.error
                              : client.isConnected(m)
                                  ? Colors.green
                                  : null,
                      border: Border.all(
                          color: client.errorOf(m) != null && !client.isOff(m)
                              ? scheme.error
                              : client.isConnected(m) && !client.isOff(m)
                                  ? Colors.green
                                  : scheme.outline,
                          width: 1.5),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(machineStatus(client, m),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            color: client.errorOf(m) != null && !client.isOff(m)
                                ? scheme.error
                                : scheme.onSurfaceVariant)),
                  ),
                ],
              ),
              trailing: Switch(
                value: !client.isOff(m),
                onChanged: (on) => on ? client.connect(m) : client.disconnect(m),
              ),
            ),
        ],
      ),
    );
  }
}

/// How [m] is doing, in a word or two, or why it isn't showing its agents.
String machineStatus(HerdrClientService client, String m) {
  final parent = HerdrClientService.parentOf(m);
  if (client.isOff(m)) return 'Off';
  if (client.errorOf(m) case final error?) return error;
  if (client.isConnected(m)) return 'Connected';
  if (parent != null && !client.isConnected(parent)) return 'Waiting for ${client.nameOf(parent)}';
  return 'Connecting…';
}

/// A green dot while [m] shows its agents, a warning when it can't (the why is [machineStatus]), a hollow
/// dot while it connects, and none while it's off. The one way a machine's state is drawn, everywhere.
Widget? machineStatusIcon(HerdrClientService client, String m, ColorScheme scheme) => client.isOff(m)
    ? null
    : client.errorOf(m) != null
        ? Icon(Icons.warning_amber_rounded, color: scheme.error)
        : Center(
            child: Container(
              width: 10,
              height: 10,
              decoration: client.isConnected(m)
                  ? const BoxDecoration(shape: BoxShape.circle, color: Colors.green)
                  : BoxDecoration(shape: BoxShape.circle, border: Border.all(color: scheme.onSurfaceVariant, width: 1.5)),
            ),
          );

/// A saved machine [m]'s settings, or with none Add machine: one dialog for both, on every screen.
void showMachinePage(BuildContext context, HerdrClientService client, [String? m]) =>
    showDialog<void>(context: context, builder: (_) => _MachineDialog(client: client, machine: m));

/// Bottom sheet listing all saved machines with status, switches, reorder and add controls.
void showMachinesSheet(BuildContext context, HerdrClientService client) {
  client.discoverMachines();
  showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (context) {
      final theme = Theme.of(context);
      return ListenableBuilder(
        listenable: client,
        builder: (context, _) => ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.75),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 12, 8),
                child: Row(
                  children: [
                    Expanded(child: Text('Machines', style: theme.textTheme.titleLarge)),
                    if (canReorderMachines(client))
                      IconButton(
                        tooltip: 'Reorder machines',
                        icon: const Icon(Icons.swap_vert),
                        onPressed: () => showReorderMachinesDialog(context, client),
                      ),
                    IconButton(
                      tooltip: 'Add machine',
                      icon: const Icon(Icons.add),
                      onPressed: () => showMachinePage(context, client),
                    ),
                  ],
                ),
              ),
              if (client.machines.isEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(24, 16, 24, 32),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.desktop_windows_outlined, size: 40, color: theme.colorScheme.outline),
                      const SizedBox(height: 12),
                      Text('No machines', style: theme.textTheme.titleMedium),
                      const SizedBox(height: 4),
                      Text(
                        'Add a computer running Herdr, by its SSH target, to see its agents.',
                        textAlign: TextAlign.center,
                        style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                      ),
                      const SizedBox(height: 16),
                      FilledButton.icon(
                        onPressed: () => showMachinePage(context, client),
                        icon: const Icon(Icons.add),
                        label: const Text('Add a machine'),
                      ),
                    ],
                  ),
                )
              else
                Flexible(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.only(bottom: 16),
                    child: MachineList(client: client, only: client.machines),
                  ),
                ),
            ],
          ),
        ),
      );
    },
  );
}

/// Whether any machine has a sibling to reorder with.
bool canReorderMachines(HerdrClientService client) {
  final counts = <String?, int>{};
  for (final m in client.machines) {
    final p = HerdrClientService.parentOf(m);
    if ((counts[p] = (counts[p] ?? 0) + 1) > 1) return true;
  }
  return false;
}

/// Dialog listing all machines grouped by parent with drag handles to reorder siblings.
void showReorderMachinesDialog(BuildContext context, HerdrClientService client) =>
    showDialog<void>(context: context, builder: (_) => _ReorderMachinesDialog(client: client));

class _ReorderMachinesDialog extends StatelessWidget {
  final HerdrClientService client;

  const _ReorderMachinesDialog({required this.client});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return ListenableBuilder(
      listenable: client,
      builder: (context, _) {
        final roots = [
          for (final x in client.machines)
            if (HerdrClientService.parentOf(x) == null) x
        ];
        List<String> childrenOf(String parent) => [
              for (final x in client.machines)
                if (HerdrClientService.parentOf(x) == parent) x
            ];

        Widget handle(int index) => ReorderableDragStartListener(
              index: index,
              child: Padding(
                padding: const EdgeInsets.all(8),
                child: Icon(Icons.drag_handle, color: scheme.outline),
              ),
            );

        void reorder(List<String> siblings, int oldIndex, int newIndex) {
          if (newIndex > oldIndex) newIndex -= 1;
          if (oldIndex == newIndex) return;
          client.moveMachine(siblings[oldIndex], newIndex);
        }

        return AlertDialog(
          title: const Text('Reorder machines'),
          contentPadding: const EdgeInsets.fromLTRB(12, 16, 12, 0),
          content: SizedBox(
            width: double.maxFinite,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 420),
              child: ReorderableListView(
                shrinkWrap: true,
                buildDefaultDragHandles: false,
                onReorder: (oldIndex, newIndex) => reorder(roots, oldIndex, newIndex),
                children: [
                  for (var i = 0; i < roots.length; i++)
                    Builder(
                      key: ValueKey(roots[i]),
                      builder: (_) {
                        final parent = roots[i];
                        final children = childrenOf(parent);
                        return Material(
                          color: Colors.transparent,
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              ListTile(
                                contentPadding: const EdgeInsets.only(left: 12, right: 4),
                                leading: Icon(Icons.desktop_windows_outlined, size: 20, color: scheme.outline),
                                minLeadingWidth: 24,
                                title: Text(client.nameOf(parent), maxLines: 1, overflow: TextOverflow.ellipsis),
                                trailing: roots.length > 1 ? handle(i) : null,
                              ),
                              if (children.isNotEmpty)
                                ReorderableListView(
                                  shrinkWrap: true,
                                  physics: const NeverScrollableScrollPhysics(),
                                  buildDefaultDragHandles: false,
                                  onReorder: (oldIndex, newIndex) => reorder(children, oldIndex, newIndex),
                                  children: [
                                    for (var j = 0; j < children.length; j++)
                                      Material(
                                        key: ValueKey(children[j]),
                                        color: Colors.transparent,
                                        child: ListTile(
                                          contentPadding: const EdgeInsets.only(left: 40, right: 4),
                                          leading: Icon(Icons.dns_outlined, size: 18, color: scheme.outline),
                                          minLeadingWidth: 24,
                                          title: Text(client.nameOf(children[j]),
                                              maxLines: 1, overflow: TextOverflow.ellipsis),
                                          trailing: children.length > 1 ? handle(j) : null,
                                        ),
                                      ),
                                  ],
                                ),
                            ],
                          ),
                        );
                      },
                    ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context), child: const Text('Done')),
          ],
        );
      },
    );
  }
}

/// A machine in a dialog over the drawer. A saved one: its status dot by its name, why it fails (with Copy)
/// when it does, while its switch is the drawer's; its SSH target and name, the command that lets this phone log in there, Forget
/// its host key when that's why it fails, and Remove. A new one (no [machine]): where it's dialed from (this
/// phone, or a connected machine whose herdr-core adds it with `hc machine add`), its target, name and the
/// key. Remote machines are the drawer's own sections.
class _MachineDialog extends StatefulWidget {
  final HerdrClientService client;
  final String? machine;

  const _MachineDialog({required this.client, this.machine});

  @override
  State<_MachineDialog> createState() => _MachineDialogState();
}

class _MachineDialogState extends State<_MachineDialog> {
  HerdrClientService get client => widget.client;
  /// The saved machine it shows: the one it was opened for, or the new one once added, while it connects.
  String? get m => widget.machine ?? added;
  String? added;
  var _closed = false;

  /// Once: gone meanwhile and closed by a button, a second pop would take the screen under it too.
  void _close() {
    if (_closed || !mounted) return;
    _closed = true;
    Navigator.pop(context);
  }
  late final bool reached = widget.machine != null && HerdrClientService.parentOf(m!) != null;

  /// Where a new one is dialed from: null for this phone, else a connected machine.
  String? via;
  late final TextEditingController target =
      TextEditingController(text: m == null ? '' : reached ? client.targetOf(m!) ?? '' : m);
  late final TextEditingController name =
      TextEditingController(text: m == null || client.nameOf(m!) == m ? '' : client.nameOf(m!));
  var busy = false;
  String? targetError;

  @override
  void initState() {
    super.initState();
    if (m == null) client.discoverMachines();
    if (m != null && client.isConnected(m!)) client.checkFileSkill(m!);
  }

  @override
  void dispose() {
    target.dispose();
    name.dispose();
    super.dispose();
  }

  Future<void> _setFileSkill(bool on) async {
    setState(() => busy = true);
    await client.setFileSkill(m!, on);
    if (mounted) setState(() => busy = false);
  }

  void _copy(String text) {
    Clipboard.setData(ClipboardData(text: text));
    if (!client.systemShowsCopies) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Copied')));
  }

  Future<void> _save() async {
    final to = target.text.trim().replaceFirst(RegExp(r'^ssh://'), '');
    // Through another machine's herdr-core: it adds it, or adds it again under its new target.
    if (reached || via != null) {
      if (to.isEmpty) return setState(() => targetError = 'Give its SSH target');
      setState(() => busy = true);
      final done = reached
          ? await client.editSshMachine(m!, to, name.text.trim())
          : await client.addSshMachine(via!, to, name.text.trim());
      if (!mounted) return;
      if (done) return _close();
      return setState(() => busy = false);
    }
    if (!(Platform.isLinux && to == 'local') && !RegExp(r'^[^@\s/]+@[^@\s/]+$').hasMatch(to)) {
      return setState(() => targetError = 'Give it as user@host, or user@host:port');
    }
    if (m == null) {
      // Stays to show how connecting goes, with the login command at hand; it closes once connected.
      setState(() => added = to);
      return client.configure(to, name: name.text.trim());
    }
    _close();
    client.updateMachine(m!, to: to, name: name.text.trim());
  }

  /// Asks first, then removes it: from herdr-core on its parent when that reaches it, else from this phone.
  Future<void> _remove() async {
    final parent = HerdrClientService.parentOf(m!);
    final ok = await showDialog<bool>(
      context: context,
      builder: (confirmContext) => AlertDialog(
        title: const Text('Remove machine?'),
        content: Text(parent != null
            ? '"${client.nameOf(m!)}" will be removed from herdr-core on ${client.nameOf(parent)}. Its terminals keep running there.'
            : '"${client.nameOf(m!)}" ($m) will be forgotten.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(confirmContext, false), child: const Text('Cancel')),
          TextButton(
            style: TextButton.styleFrom(foregroundColor: Theme.of(confirmContext).colorScheme.error),
            onPressed: () => Navigator.pop(confirmContext, true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final gone = m!;
    _close();
    parent != null ? client.removeSshMachine(gone) : client.removeMachine(gone);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: client,
        builder: (context, _) {
          final theme = Theme.of(context);
          final m = this.m;
          // Gone meanwhile (e.g. its parent was removed): nothing left to edit.
          final gone = m != null && !client.machines.contains(m);
          // Not from under a question it asks, or while it closes already: that would pop something else.
          if ((gone || (added != null && client.isConnected(m!) && client.errorOf(m) == null)) &&
              (ModalRoute.of(context)?.isCurrent ?? true)) {
            WidgetsBinding.instance.addPostFrameCallback((_) => _close());
          }
          if (gone) return const SizedBox.shrink();
          final parent = m == null ? via : HerdrClientService.parentOf(m);
          final bridges = [
            for (final x in client.machines)
              if (HerdrClientService.parentOf(x) == null && client.isConnected(x)) x
          ];
          return AlertDialog(
            title: Row(
              children: [
                if (m != null)
                  if (machineStatusIcon(client, m, theme.colorScheme) case final icon?) ...[
                    SizedBox(width: 24, height: 24, child: icon),
                    const SizedBox(width: 12),
                  ],
                Expanded(
                    child: Text(m == null ? 'Add machine' : client.nameOf(m),
                        maxLines: 1, overflow: TextOverflow.ellipsis)),
              ],
            ),
            scrollable: true,
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (m != null)
                  if (client.errorOf(m) case final error?) ...[
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: Padding(
                            padding: const EdgeInsets.only(top: 12),
                            child: SelectableText(error,
                                style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.error)),
                          ),
                        ),
                        IconButton(
                          tooltip: 'Copy the error',
                          icon: const Icon(Icons.copy),
                          onPressed: () => _copy(error),
                        ),
                      ],
                    ),
                    if (!client.isHidden(m)) ...[
                      const SizedBox(height: 8),
                      FilledButton.tonal(onPressed: () => client.redial(m), child: const Text('Retry')),
                    ],
                    const SizedBox(height: 16),
                  ] else if (added != null) ...[
                    Text(machineStatus(client, m)),
                    const SizedBox(height: 8),
                    const LinearProgressIndicator(),
                    const SizedBox(height: 16),
                  ],
                if (m != null)
                  if (client.approvalOf(m) case final url?) ...[
                    FilledButton(onPressed: () => client.openUrl(url), child: const Text('Approve')),
                    const SizedBox(height: 16),
                  ],
                if (m == null && bridges.isNotEmpty) ...[
                  DropdownButtonFormField<String?>(
                    value: via,
                    decoration: const InputDecoration(labelText: 'Connect from', border: OutlineInputBorder()),
                    items: [
                      for (final b in [null, ...bridges])
                        DropdownMenuItem(value: b, child: Text(b == null ? 'This phone' : client.nameOf(b))),
                    ],
                    onChanged: busy ? null : (b) => setState(() => via = b),
                  ),
                  const SizedBox(height: 16),
                ],
                TextField(
                  controller: target,
                  autofocus: m == null,
                  enabled: !busy,
                  keyboardType: TextInputType.url,
                  autocorrect: false,
                  onChanged: (_) => setState(() => targetError = null),
                  decoration: InputDecoration(
                    labelText: 'SSH target',
                    hintText: 'user@host',
                    errorText: targetError,
                    helperText: parent != null
                        ? 'As ${client.nameOf(parent)} reaches it, with its own keys'
                        : 'user@host, :port if not 22${Platform.isLinux ? '; "local" is this computer' : ''}',
                    helperMaxLines: 2,
                    border: const OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 16),
                TextField(
                  controller: name,
                  enabled: !busy,
                  decoration: InputDecoration(
                    labelText: 'Name',
                    hintText: target.text,
                    border: const OutlineInputBorder(),
                  ),
                  onSubmitted: (_) => _save(),
                ),
                // Dialed from this phone, it needs this key in its ~/.ssh/authorized_keys (unless Tailscale SSH).
                if (parent == null && m != 'local' && target.text.trim() != 'local') ...[
                  const SizedBox(height: 8),
                  Wrap(children: [
                    TextButton.icon(
                      icon: const Icon(Icons.copy),
                      label: const Text('Copy login command'),
                      onPressed: () => _copy(client.loginCommand),
                    ),
                    if (Platform.isAndroid)
                      TextButton.icon(
                        icon: const Icon(Icons.share_outlined),
                        label: const Text('Send it there'),
                        onPressed: () => client.shareText(client.loginCommand),
                      ),
                  ]),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: Text(
                        "Run it on that computer once so it lets this phone log in: it adds this phone's key "
                        'to ~/.ssh/authorized_keys. Not needed with Tailscale SSH.',
                        style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
                  ),
                ],
                if (m != null)
                  if (client.fileSkillOn(m) case final on?) ...[
                    const SizedBox(height: 8),
                    SwitchListTile(
                      contentPadding: const EdgeInsets.symmetric(horizontal: 12),
                      title: const Text('Agents can send files here'),
                      subtitle: const Text('Adds a skill to its agents that tells them how. '
                          'Those already running may need a new session.'),
                      value: on,
                      onChanged: busy ? null : _setFileSkill,
                    ),
                  ],
                if (m != null && (client.errorOf(m)?.contains('host key') ?? false))
                  TextButton.icon(
                    onPressed: () => client.forgetHostKey(m),
                    icon: const Icon(Icons.key_off_outlined),
                    label: const Text('Forget its host key'),
                  ),
                if (busy) ...[const SizedBox(height: 16), const LinearProgressIndicator()],
              ],
            ),
            actions: [
              Row(
                children: [
                  if (m != null)
                    TextButton(
                      style: TextButton.styleFrom(foregroundColor: theme.colorScheme.error),
                      onPressed: busy ? null : _remove,
                      child: const Text('Remove'),
                    ),
                  const Spacer(),
                  TextButton(onPressed: _close, child: Text(added == null ? 'Cancel' : 'Close')),
                  TextButton(onPressed: busy ? null : _save, child: Text(m == null ? 'Add' : 'Save')),
                ],
              ),
            ],
          );
        },
      );
}
