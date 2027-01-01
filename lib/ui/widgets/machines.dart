import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../l10n/l10n.dart';
import '../../services/herdr_client.dart';

/// Some machines ([only]: all on the Machines page, a search's results), each with its icon (a
/// computer the phone dials, a server one reaches), how it's doing under its name (a dot and words), and a
/// switch. Tap one to edit or remove it ([showMachinePage]). When [reorderable] is true, long-press and drag
/// any machine to reorder it among its siblings (root machines move together with their child machines).
class MachineList extends StatelessWidget {
  final HerdrClientService client;
  final List<String> only;
  final bool reorderable;

  const MachineList({super.key, required this.client, required this.only, this.reorderable = false});

  Widget _tile(BuildContext context, String m, {EdgeInsetsGeometry? contentPadding}) {
    final scheme = Theme.of(context).colorScheme;
    return ListTile(
      key: ValueKey(m),
      contentPadding: contentPadding ?? const EdgeInsets.only(left: 16, right: 12),
      onTap: () => showMachinePage(context, client, m),
      // In the 40dp an agent's logo has, so names line up across the home screen's pages.
      leading: SizedBox.square(
        dimension: 40,
        child: Icon(
          HerdrClientService.parentOf(m) == null ? Icons.desktop_windows_outlined : Icons.dns_outlined,
          size: 28,
        ),
      ),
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
            child: Text(machineStatus(client, m, context.l10n),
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
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: client,
      builder: (context, _) {
        if (!reorderable) {
          return ListView(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            padding: EdgeInsets.zero,
            children: [
              for (final m in only) _tile(context, m),
            ],
          );
        }

        final roots = [
          for (final x in only)
            if (HerdrClientService.parentOf(x) == null) x
        ];
        List<String> childrenOf(String parent) => [
              for (final x in only)
                if (HerdrClientService.parentOf(x) == parent) x
            ];

        void reorder(List<String> siblings, int oldIndex, int newIndex) {
          if (newIndex > oldIndex) newIndex -= 1;
          if (oldIndex == newIndex) return;
          client.moveMachine(siblings[oldIndex], newIndex);
        }

        return ReorderableListView(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          buildDefaultDragHandles: false,
          padding: EdgeInsets.zero,
          onReorder: (oldIndex, newIndex) => reorder(roots, oldIndex, newIndex),
          children: [
            for (var i = 0; i < roots.length; i++)
              Builder(
                key: ValueKey(roots[i]),
                builder: (context) {
                  final parent = roots[i];
                  final children = childrenOf(parent);
                  final parentTile = _tile(context, parent);
                  return Material(
                    color: Colors.transparent,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (roots.length > 1)
                          ReorderableDelayedDragStartListener(index: i, child: parentTile)
                        else
                          parentTile,
                        if (children.length == 1)
                          _tile(context, children.first, contentPadding: const EdgeInsets.only(left: 32, right: 12))
                        else if (children.length > 1)
                          ReorderableListView(
                            shrinkWrap: true,
                            physics: const NeverScrollableScrollPhysics(),
                            buildDefaultDragHandles: false,
                            padding: EdgeInsets.zero,
                            onReorder: (oldIndex, newIndex) => reorder(children, oldIndex, newIndex),
                            children: [
                              for (var j = 0; j < children.length; j++)
                                ReorderableDelayedDragStartListener(
                                  key: ValueKey(children[j]),
                                  index: j,
                                  child: Material(
                                    color: Colors.transparent,
                                    child: _tile(
                                      context,
                                      children[j],
                                      contentPadding: const EdgeInsets.only(left: 32, right: 12),
                                    ),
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
        );
      },
    );
  }
}

/// How [m] is doing, in a word or two, or why it isn't showing its agents.
String machineStatus(HerdrClientService client, String m, [AppLocalizations? l10n]) {
  final t = l10n ?? client.l10n;
  final parent = HerdrClientService.parentOf(m);
  if (client.isOff(m)) return t.machineOff;
  if (client.errorOf(m) case final error?) return error;
  if (client.isConnected(m)) return t.machineConnected;
  if (parent != null && !client.isConnected(parent)) return t.machineWaitingFor(client.nameOf(parent));
  return t.commonConnecting;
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

/// A machine in a dialog. A saved one: its status dot by its name, why it fails (with Copy)
/// when it does, while its switch is the Machines page's; its SSH target and name, the command that lets this phone log in there, Forget
/// its host key when that's why it fails, and Remove. A new one (no [machine]): where it's dialed from (this
/// phone, or a connected machine whose herdr-core adds it with `hc machine add`), its target, name and the
/// key. Remote machines are the Machines page's own rows.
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
  var installFileSkill = true;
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
    if (!client.systemShowsCopies) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(context.l10n.commonCopied)));
  }

  List<String> get _bridges => [
        for (final x in client.machines)
          if (HerdrClientService.parentOf(x) == null && client.isConnected(x)) x
      ];

  String? _effectiveVia(List<String> bridges) => (via != null && bridges.contains(via)) ? via : null;

  Future<void> _save() async {
    final effectiveVia = _effectiveVia(_bridges);
    final to = target.text.trim().replaceFirst(RegExp(r'^ssh://'), '');
    // Through another machine's herdr-core: it adds it, or adds it again under its new target.
    if (reached || effectiveVia != null) {
      if (to.isEmpty) return setState(() => targetError = context.l10n.machineGiveSshTarget);
      setState(() => busy = true);
      final done = reached
          ? await client.editSshMachine(m!, to, name.text.trim())
          : await client.addSshMachine(effectiveVia!, to, name.text.trim(), installFileSkill: installFileSkill);
      if (!mounted) return;
      if (done) return _close();
      return setState(() => busy = false);
    }
    if (!(Platform.isLinux && to == 'local') && !RegExp(r'^[^@\s/]+@[^@\s/]+$').hasMatch(to)) {
      return setState(() => targetError = context.l10n.machineGiveUserHost);
    }
    if (m == null) {
      // Stays to show how connecting goes, with the login command at hand; it closes once connected.
      setState(() => added = to);
      return client.configure(to, name: name.text.trim(), installFileSkill: installFileSkill);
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
        title: Text(confirmContext.l10n.machineRemoveTitle),
        content: Text(parent != null
            ? confirmContext.l10n.machineRemoveParentBody(client.nameOf(m!), client.nameOf(parent))
            : confirmContext.l10n.machineRemoveLocalBody(client.nameOf(m!), m!)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(confirmContext, false), child: Text(confirmContext.l10n.commonCancel)),
          TextButton(
            style: TextButton.styleFrom(foregroundColor: Theme.of(confirmContext).colorScheme.error),
            onPressed: () => Navigator.pop(confirmContext, true),
            child: Text(confirmContext.l10n.commonRemove),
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
          final bridges = _bridges;
          final effectiveVia = _effectiveVia(bridges);
          final parent = m == null ? effectiveVia : HerdrClientService.parentOf(m);
          return AlertDialog(
            title: Row(
              children: [
                if (m != null)
                  if (machineStatusIcon(client, m, theme.colorScheme) case final icon?) ...[
                    SizedBox(width: 24, height: 24, child: icon),
                    const SizedBox(width: 12),
                  ],
                Expanded(
                    child: Text(m == null ? context.l10n.homeAddMachine : client.nameOf(m),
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
                          tooltip: context.l10n.machineCopyError,
                          icon: const Icon(Icons.copy),
                          onPressed: () => _copy(error),
                        ),
                      ],
                    ),
                    if (!client.isHidden(m)) ...[
                      const SizedBox(height: 8),
                      FilledButton.tonal(onPressed: () => client.redial(m), child: Text(context.l10n.commonRetry)),
                    ],
                    const SizedBox(height: 16),
                  ] else if (added != null) ...[
                    Text(machineStatus(client, m, context.l10n)),
                    const SizedBox(height: 8),
                    const LinearProgressIndicator(),
                    const SizedBox(height: 16),
                  ],
                if (m != null)
                  if (client.approvalOf(m) case final url?) ...[
                    FilledButton(onPressed: () => client.openUrl(url), child: Text(context.l10n.commonApprove)),
                    const SizedBox(height: 16),
                  ],
                if (m == null && bridges.isNotEmpty) ...[
                  DropdownButtonFormField<String?>(
                    value: effectiveVia,
                    decoration: InputDecoration(labelText: context.l10n.machineConnectFrom, border: const OutlineInputBorder()),
                    items: [
                      for (final b in [null, ...bridges])
                        DropdownMenuItem(value: b, child: Text(b == null ? context.l10n.machineThisPhone : client.nameOf(b))),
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
                    labelText: context.l10n.machineSshTarget,
                    hintText: 'user@host',
                    errorText: targetError,
                    helperText: parent != null
                        ? context.l10n.machineHelperParent(client.nameOf(parent))
                        : Platform.isLinux
                            ? context.l10n.machineHelperPhoneLinux
                            : context.l10n.machineHelperPhone,
                    helperMaxLines: 2,
                    border: const OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 16),
                TextField(
                  controller: name,
                  enabled: !busy,
                  decoration: InputDecoration(
                    labelText: context.l10n.commonName,
                    hintText: target.text,
                    border: const OutlineInputBorder(),
                  ),
                  onSubmitted: (_) => _save(),
                ),
                // Dialed from this phone, show the command that adds this phone's key to ~/.ssh/authorized_keys.
                if (parent == null && m != 'local' && target.text.trim() != 'local') ...[
                  const SizedBox(height: 16),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.45),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: theme.colorScheme.outlineVariant.withValues(alpha: 0.5)),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Row(
                          children: [
                            Icon(Icons.key_outlined, size: 16, color: theme.colorScheme.onSurfaceVariant),
                            const SizedBox(width: 6),
                            Text(context.l10n.machineSshKeyTitle, style: theme.textTheme.labelLarge),
                          ],
                        ),
                        const SizedBox(height: 4),
                        Text(
                          context.l10n.machineLoginHint,
                          style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                        ),
                        const SizedBox(height: 10),
                        Wrap(
                          spacing: 8,
                          runSpacing: 4,
                          children: [
                            FilledButton.tonalIcon(
                              style: FilledButton.styleFrom(visualDensity: VisualDensity.compact),
                              icon: const Icon(Icons.copy, size: 18),
                              label: Text(context.l10n.machineCopyLoginCommand),
                              onPressed: () => _copy(client.loginCommand),
                            ),
                            if (Platform.isAndroid)
                              OutlinedButton.icon(
                                style: OutlinedButton.styleFrom(visualDensity: VisualDensity.compact),
                                icon: const Icon(Icons.share_outlined, size: 18),
                                label: Text(context.l10n.commonShare),
                                onPressed: () => client.shareText(client.loginCommand),
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
                if (m == null) ...[
                  const SizedBox(height: 8),
                  SwitchListTile(
                    contentPadding: const EdgeInsets.symmetric(horizontal: 12),
                    title: Text(context.l10n.machineFileSkillToggle),
                    subtitle: Text(context.l10n.machineFileSkillToggleSubtitle),
                    value: installFileSkill,
                    onChanged: busy ? null : (v) => setState(() => installFileSkill = v),
                  ),
                ] else if (client.fileSkillOn(m) case final on?) ...[
                  const SizedBox(height: 8),
                  SwitchListTile(
                    contentPadding: const EdgeInsets.symmetric(horizontal: 12),
                    title: Text(context.l10n.machineFileSkillToggle),
                    subtitle: Text(context.l10n.machineFileSkillToggleSubtitle),
                    value: on,
                    onChanged: busy ? null : _setFileSkill,
                  ),
                ],
                if (m != null && client.isHostKeyError(m))
                  TextButton.icon(
                    onPressed: () => client.forgetHostKey(m),
                    icon: const Icon(Icons.key_off_outlined),
                    label: Text(context.l10n.machineForgetHostKey),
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
                      child: Text(context.l10n.commonRemove),
                    ),
                  const Spacer(),
                  TextButton(onPressed: _close, child: Text(added == null ? context.l10n.commonCancel : context.l10n.commonClose)),
                  TextButton(onPressed: busy ? null : _save, child: Text(m == null ? context.l10n.commonAdd : context.l10n.commonSave)),
                ],
              ),
            ],
          );
        },
      );
}
