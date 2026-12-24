import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../services/herdr_client.dart';
import 'workspaces.dart';

/// Some machines ([only]: search results, the machines a core reaches on its page), each with its icon (a
/// computer the phone dials, a server one reaches), how it's doing under its name (a dot and words), and a
/// switch. Tap one to edit or remove it ([showMachinePage]); hold one and lift (or right-click) to move it up or
/// down ([machineMenu]). The drawer lists every machine ([WorkspaceList]).
class MachineList extends StatelessWidget {
  final HerdrClientService client;
  final List<String> only;

  const MachineList({super.key, required this.client, required this.only});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ListView(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      padding: EdgeInsets.zero,
      children: [
        for (final m in only)
          HoldMenu(
            key: ValueKey(m),
            onMenu: (p) => machineMenu(context, client, m, p),
            child: ListTile(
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
                            color: client.errorOf(m) != null && !client.isOff(m) ? scheme.error : scheme.outline)),
                  ),
                ],
              ),
              trailing: Switch(
                value: !client.isOff(m),
                onChanged: (on) => on ? client.connect(m) : client.disconnect(m),
              ),
            ),
          ),
      ],
    );
  }
}

/// [m]'s menu where it was held ([at]): move it among its siblings, or open its page.
Future<void> machineMenu(BuildContext context, HerdrClientService client, String m, Offset at) async {
  final siblings = client.machines.where((x) => HerdrClientService.parentOf(x) == HerdrClientService.parentOf(m));
  final k = siblings.toList().indexOf(m);
  final picked = await showMenu<String>(
    context: context,
    position: RelativeRect.fromLTRB(at.dx, at.dy, at.dx, at.dy),
    items: [
      if (k > 0)
        const PopupMenuItem(value: 'up', child: ListTile(leading: Icon(Icons.arrow_upward), title: Text('Move up'))),
      if (k + 1 < siblings.length)
        const PopupMenuItem(
            value: 'down', child: ListTile(leading: Icon(Icons.arrow_downward), title: Text('Move down'))),
      const PopupMenuItem(value: 'edit', child: ListTile(leading: Icon(Icons.edit_outlined), title: Text('Edit'))),
    ],
  );
  if (!context.mounted) return;
  switch (picked) {
    case 'up':
      client.moveMachine(m, k - 1);
    case 'down':
      client.moveMachine(m, k + 1);
    case 'edit':
      showMachinePage(context, client, m);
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
  String? get m => widget.machine;
  late final bool reached = m != null && HerdrClientService.parentOf(m!) != null;

  /// Where a new one is dialed from: null for this phone, else a connected machine.
  String? via;
  late final TextEditingController target =
      TextEditingController(text: m == null ? '' : reached ? client.targetOf(m!) ?? '' : m);
  late final TextEditingController name =
      TextEditingController(text: m == null || client.nameOf(m!) == m ? '' : client.nameOf(m!));
  var busy = false;

  @override
  void initState() {
    super.initState();
    if (m == null) client.discoverMachines();
  }

  @override
  void dispose() {
    target.dispose();
    name.dispose();
    super.dispose();
  }

  void _copy(String text) {
    Clipboard.setData(ClipboardData(text: text));
    if (!client.systemShowsCopies) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Copied')));
  }

  Future<void> _save() async {
    final to = target.text.trim().replaceFirst(RegExp(r'^ssh://'), '');
    // Through another machine's herdr-core: it adds it, or adds it again under its new target.
    if (reached || via != null) {
      if (to.isEmpty) return;
      setState(() => busy = true);
      final done = reached
          ? await client.editSshMachine(m!, to, name.text.trim())
          : await client.addSshMachine(via!, to, name.text.trim());
      if (!mounted) return;
      if (done) return Navigator.pop(context);
      return setState(() => busy = false);
    }
    if (!(Platform.isLinux && to == 'local') && !RegExp(r'^[^@\s/]+@[^@\s/]+$').hasMatch(to)) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('Give the SSH target as user@host, or user@host:port')));
      return;
    }
    Navigator.pop(context);
    m == null ? client.configure(to, name: name.text.trim()) : client.updateMachine(m!, to: to, name: name.text.trim());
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
    Navigator.pop(context);
    parent != null ? client.removeSshMachine(m!) : client.removeMachine(m!);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: client,
        builder: (context, _) {
          final theme = Theme.of(context);
          final m = this.m;
          // Gone meanwhile (e.g. its parent was removed): nothing left to edit.
          if (m != null && !client.machines.contains(m)) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted) Navigator.pop(context);
            });
            return const SizedBox.shrink();
          }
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
                  onChanged: (_) => setState(() {}),
                  decoration: InputDecoration(
                    labelText: 'SSH target',
                    hintText: 'user@host',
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
                  TextButton.icon(
                    icon: const Icon(Icons.copy),
                    label: const Text('Copy login command'),
                    onPressed: () =>
                        _copy("mkdir -p ~/.ssh && echo '${client.publicKey}' >> ~/.ssh/authorized_keys"),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: Text(
                        "Run it on that computer once so it lets this phone log in: it adds this phone's key "
                        'to ~/.ssh/authorized_keys. Not needed with Tailscale SSH.',
                        style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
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
                  TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
                  TextButton(onPressed: busy ? null : _save, child: Text(m == null ? 'Add' : 'Save')),
                ],
              ),
            ],
          );
        },
      );
}
