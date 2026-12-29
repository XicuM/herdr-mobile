import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../services/herdr_client.dart';
import 'agent_avatar.dart';
import 'machines.dart';
import 'workspaces.dart';

/// The computer panel over the chats ([AssistantPanel]), from the icon on the left of their top bar.
void showAssistantPanel(BuildContext context, HerdrClientService client) => showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (context) => SingleChildScrollView(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
        child: SafeArea(child: AssistantPanel(client: client, onDone: () => Navigator.pop(context))),
      ),
    );

/// All of assistant mode's one computer: how it is, with its switch, its chats' folder and default agent, and
/// another in its place. Until it's set up it's the way to: its address, then, once connected, both already
/// filled in, and Start.
class AssistantPanel extends StatefulWidget {
  const AssistantPanel({super.key, required this.client, this.onDone});

  final HerdrClientService client;

  /// Started: the panel has nothing more to ask.
  final VoidCallback? onDone;

  @override
  State<AssistantPanel> createState() => _AssistantPanelState();
}

class _AssistantPanelState extends State<AssistantPanel> {
  HerdrClientService get client => widget.client;
  final _target = TextEditingController();
  bool _adding = false;

  /// What was picked before Start, and for which machine.
  (String, AssistantSetup)? _draft;

  @override
  void dispose() {
    _target.dispose();
    super.dispose();
  }

  void _copyLogin() {
    Clipboard.setData(ClipboardData(text: client.loginCommand));
    if (!client.systemShowsCopies) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Copied')));
    }
  }

  void _connect() {
    final to = _target.text.trim().replaceFirst(RegExp(r'^ssh://'), '');
    if (!(Platform.isLinux && to == 'local') && !RegExp(r'^[^@\s/]+@[^@\s/]+$').hasMatch(to)) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('Give the address as user@host, or user@host:port')));
      return;
    }
    client.configure(to);
    client.setAssistantMachine(to);
    setState(() => _adding = false);
  }

  /// Saved at once for a computer already in use; before Start, kept until then.
  void _set(String m, AssistantSetup setup) =>
      client.assistantSetup(m) != null ? client.setAssistantSetup(m, setup) : setState(() => _draft = (m, setup));

  Future<void> _pickFolder(String m, AssistantSetup now) async {
    final spaces = client.snapshotOf(m)?.workspaces ?? const [];
    final picked = await showDialog<Object>(
      context: context,
      builder: (dialogContext) => SimpleDialog(
        title: const Text('Folder'),
        children: [
          for (final w in spaces)
            ListTile(
              leading: const Icon(Icons.folder_outlined),
              title: Text(w.displayName, maxLines: 1, overflow: TextOverflow.ellipsis),
              subtitle: w.folder.isEmpty ? null : Text(w.folder, maxLines: 1, overflow: TextOverflow.ellipsis),
              trailing: w.id == now.space ? const Icon(Icons.check) : null,
              onTap: () => Navigator.pop(dialogContext, (space: w.id, folder: w.folder)),
            ),
          ListTile(
            leading: const Icon(Icons.create_new_folder_outlined),
            title: const Text('Another folder…'),
            onTap: () => Navigator.pop(dialogContext, 'other'),
          ),
        ],
      ),
    );
    if (!mounted || picked == null) return;
    ({String space, String folder})? to;
    if (picked is ({String space, String folder})) {
      to = picked;
    } else {
      final path = await prompt(context, 'Another folder', 'Folder, made if it\'s missing', hint: '~/Assistant');
      if (path == null || path.trim().isEmpty) return;
      to = await client.assistantFolder(m, path.trim());
    }
    if (to != null && mounted) _set(m, (space: to.space, folder: to.folder, agent: now.agent));
  }

  Future<void> _pickAgent(String m, AssistantSetup now) async {
    final agent = await showDialog<String>(
      context: context,
      builder: (dialogContext) => SimpleDialog(
        title: const Text('Default agent'),
        children: [
          for (final a in client.assistantAgents(m))
            ListTile(
              leading: AgentIcon(name: '${a['key']}', size: 24),
              title: Text('${a['name']}'),
              trailing: a['key'] == now.agent ? const Icon(Icons.check) : null,
              onTap: () => Navigator.pop(dialogContext, '${a['key']}'),
            ),
        ],
      ),
    );
    if (agent != null && mounted) _set(m, (space: now.space, folder: now.folder, agent: agent));
  }

  Future<void> _changeComputer(String now) async {
    final picked = await showDialog<String>(
      context: context,
      builder: (dialogContext) => SimpleDialog(
        title: const Text('Change computer'),
        children: [
          for (final m in client.machines)
            ListTile(
              leading: const Icon(Icons.desktop_windows_outlined),
              title: Text(client.nameOf(m), maxLines: 1, overflow: TextOverflow.ellipsis),
              subtitle: Text(machineStatus(client, m), maxLines: 1, overflow: TextOverflow.ellipsis),
              trailing: m == now ? const Icon(Icons.check) : null,
              onTap: () => Navigator.pop(dialogContext, m),
            ),
          ListTile(
            leading: const Icon(Icons.add),
            title: const Text('Add a computer'),
            onTap: () => Navigator.pop(dialogContext, ''),
          ),
        ],
      ),
    );
    if (!mounted || picked == null) return;
    if (picked.isEmpty) return setState(() => _adding = true);
    client.setAssistantMachine(picked);
    if (client.isOff(picked)) client.connect(picked);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: client,
        builder: (context, _) {
          final m = client.assistantMachine;
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ...m.isEmpty || _adding ? _address(context, canCancel: m.isNotEmpty) : _computer(context, m),
              const Divider(),
              ListTile(
                leading: const Icon(Icons.terminal),
                title: const Text('Coder mode'),
                subtitle: const Text('Every machine, space and terminal'),
                onTap: () {
                  client.setAssistant(false);
                  widget.onDone?.call();
                },
              ),
              const SizedBox(height: 8),
            ],
          );
        },
      );

  List<Widget> _address(BuildContext context, {required bool canCancel}) {
    final theme = Theme.of(context);
    return [
      Padding(
        padding: const EdgeInsets.fromLTRB(24, 16, 24, 0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Connect your computer', style: theme.textTheme.titleLarge),
            const SizedBox(height: 8),
            Text('It needs Herdr (or herdr-core) installed and SSH turned on.',
                style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
            const SizedBox(height: 16),
            TextField(
              controller: _target,
              keyboardType: TextInputType.url,
              autocorrect: false,
              decoration: const InputDecoration(
                  labelText: '1. Its address', hintText: 'user@host', border: OutlineInputBorder()),
              onSubmitted: (_) => _connect(),
            ),
            const SizedBox(height: 16),
            Text('2. Run this there once, so it lets this phone in. Not needed with Tailscale SSH.',
                style: theme.textTheme.bodyMedium),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: Wrap(children: [
                TextButton.icon(
                    onPressed: _copyLogin, icon: const Icon(Icons.copy), label: const Text('Copy login command')),
                if (Platform.isAndroid)
                  TextButton.icon(
                      onPressed: () => client.shareText(client.loginCommand),
                      icon: const Icon(Icons.share_outlined),
                      label: const Text('Send it there')),
              ]),
            ),
            const SizedBox(height: 8),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                if (canCancel)
                  TextButton(onPressed: () => setState(() => _adding = false), child: const Text('Cancel')),
                const SizedBox(width: 8),
                FilledButton(onPressed: _connect, child: const Text('Connect')),
              ],
            ),
          ],
        ),
      ),
    ];
  }

  List<Widget> _computer(BuildContext context, String m) {
    final scheme = Theme.of(context).colorScheme;
    final error = client.isOff(m) ? null : client.errorOf(m);
    final saved = client.assistantSetup(m);
    // Its spaces and agents are known only once it's connected and has said them.
    final ready = client.isConnected(m) && error == null && client.snapshotOf(m) != null;
    final setup = saved ?? (_draft?.$1 == m ? _draft!.$2 : ready ? client.suggestedSetup(m) : null);
    final space = client.snapshotOf(m)?.workspaces.where((w) => w.id == setup?.space).firstOrNull;
    final agent = client.assistantAgents(m).where((a) => a['key'] == setup?.agent).firstOrNull;
    return [
      ListTile(
        leading: Icon(HerdrClientService.parentOf(m) == null ? Icons.desktop_windows_outlined : Icons.dns_outlined),
        title: Text(client.nameOf(m), maxLines: 1, overflow: TextOverflow.ellipsis),
        subtitle: Text(machineStatus(client, m), style: error == null ? null : TextStyle(color: scheme.error)),
        trailing: Switch(value: !client.isOff(m), onChanged: (on) => on ? client.connect(m) : client.disconnect(m)),
        onTap: () => showMachinePage(context, client, m),
      ),
      if (error != null)
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Wrap(
            alignment: WrapAlignment.end,
            spacing: 8,
            children: [
              if (HerdrClientService.parentOf(m) == null && m != 'local')
                TextButton(onPressed: _copyLogin, child: const Text('Copy login command')),
              if (client.approvalOf(m) case final url?)
                FilledButton(onPressed: () => client.openUrl(url), child: const Text('Approve'))
              else
                FilledButton.tonal(onPressed: () => client.redial(m), child: const Text('Retry')),
            ],
          ),
        ),
      if (setup != null) ...[
        ListTile(
          leading: const Icon(Icons.folder_outlined),
          title: const Text('Folder'),
          subtitle: Text(
              space?.displayName ??
                  (setup.folder.isEmpty ? 'Home' : setup.folder.split('/').where((s) => s.isNotEmpty).lastOrNull ?? '/'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis),
          trailing: const Icon(Icons.chevron_right),
          enabled: ready,
          onTap: () => _pickFolder(m, setup),
        ),
        ListTile(
          leading: AgentIcon(name: setup.agent, size: 24),
          title: const Text('Default agent'),
          subtitle: Text('${agent?['name'] ?? setup.agent}'),
          trailing: const Icon(Icons.chevron_right),
          enabled: ready,
          onTap: () => _pickAgent(m, setup),
        ),
      ],
      ListTile(
        leading: const Icon(Icons.swap_horiz),
        title: const Text('Change computer'),
        trailing: const Icon(Icons.chevron_right),
        onTap: () => _changeComputer(m),
      ),
      if (saved == null && setup != null)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
          child: FilledButton(
            onPressed: ready
                ? () {
                    client.setAssistantSetup(m, setup);
                    widget.onDone?.call();
                  }
                : null,
            child: const Text('Start'),
          ),
        ),
    ];
  }
}
