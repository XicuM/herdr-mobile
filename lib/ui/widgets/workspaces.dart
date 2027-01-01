import 'dart:async';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../l10n/l10n.dart';
import '../../models/agent_status.dart';
import '../../models/session.dart';
import '../../services/herdr_client.dart';
import '../screens/space_info_screen.dart';
import 'machines.dart';
import 'new_sheet.dart';

/// The machines whose spaces are hidden in Spaces, and the main checkouts (`machine/workspace`) whose
/// worktrees are; static so it outlives the page.
final _folded = <String>{};

/// GitLab's seven colours for a project without a logo, in its order (`gl-avatar-identicon-bg1`…`7`; purple is there
/// twice, as in GitLab): the background, then the letter in light and in dark.
const _identicon = [
  (Color(0x3DFFAFB8), Color(0xFF891C2F), Color(0xFFFFAFB8)), // red
  (Color(0x3DC9BEEF), Color(0xFF483698), Color(0xFFC9BEEF)), // purple
  (Color(0x3DC9BEEF), Color(0xFF483698), Color(0xFFC9BEEF)),
  (Color(0x3D9DC8F2), Color(0xFF254581), Color(0xFF9DC8F2)), // blue
  (Color(0x3D84D4B6), Color(0xFF075048), Color(0xFF84D4B6)), // green
  (Color(0x3DF7B951), Color(0xFF7D2D0E), Color(0xFFF7B951)), // orange
  (Color(0x3DBFBFC3), Color(0xFF3A383D), Color(0xFFC1BFBE)), // neutral
];

/// Shortens a folder path by replacing a home directory prefix with `~`.
String shortPath(String path) {
  if (path.isEmpty) return '~';
  return path.replaceFirst(RegExp(r'^(/home/[^/]+|/Users/[^/]+|/root)(?=/|$)'), '~');
}

/// Shortens a nested worktree folder path to `…/<parent>/<leaf>` when it has 3 or more segments.
String _shortWorktreePath(String path) {
  final s = shortPath(path);
  final parts = s.split('/').where((p) => p.isNotEmpty).toList();
  if (parts.length >= 3) return '…/${parts[parts.length - 2]}/${parts.last}';
  return s;
}

/// A project's avatar as GitLab draws it: its custom [emoji], its logo ([icon]), or else the first letter of its
/// [name] on one of GitLab's seven colours. GitLab picks the colour by the project's id, which a checkout doesn't
/// know, so here it is picked by the name: the same for a project everywhere, though not always the one GitLab shows.
class ProjectIcon extends StatelessWidget {
  final String name;
  final Uint8List? icon;
  final String? emoji;
  final bool cover;
  final double size;

  const ProjectIcon({super.key, required this.name, this.icon, this.emoji, this.cover = false, this.size = 28});

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final trimmed = name.trim();
    final hasEmoji = emoji != null && emoji!.isNotEmpty;
    final (background, light, onDark) = _identicon[trimmed.codeUnits.fold(0, (h, c) => (h * 31 + c) & 0xFFFFFF) % 7];
    final monogram = ColoredBox(
      color: background,
      child: Center(
        child: Text(
          hasEmoji
              ? emoji!
              : trimmed.isEmpty
                  ? '?'
                  : trimmed.characters.first.toUpperCase(),
          textScaler: TextScaler.noScaling,
          style: TextStyle(color: dark ? onDark : light, fontSize: size * 0.64, fontWeight: FontWeight.w400, height: 1),
        ),
      ),
    );
    final radius = BorderRadius.circular(size * 0.28);
    return Container(
      width: size,
      height: size,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(borderRadius: radius),
      foregroundDecoration: BoxDecoration(
        borderRadius: radius,
        border: Border.all(color: dark ? const Color(0x14FFFFFF) : const Color(0x14050506)),
      ),
      child: hasEmoji || icon == null
          ? monogram
          : Image.memory(icon!,
              fit: cover ? BoxFit.cover : BoxFit.contain,
              gaplessPlayback: true,
              errorBuilder: (_, __, ___) => monogram),
    );
  }
}

/// The Spaces page, modelled on Herdr's spaces sidebar: each connected machine ([shows]) as a section (its icon,
/// its name and the arrow that hides its spaces; no header when there's only one), and its spaces in the Herdr app's
/// order, each showing its project's icon, its name, its folder path, and on the right its branch ([gitTail]); a
/// linked worktree is nested under its repo's main checkout. Tap a space to open its terminal ([open]); hold it and
/// lift for its actions (or right-click), hold it and drag to reorder it, with its worktrees. The app keeps the
/// order, so the desktop follows. Machines are switched, added and edited on their own page ([MachineList]).
class WorkspaceList extends StatelessWidget {
  final HerdrClientService client;
  final VoidCallback open;

  /// Whether the current workspace is marked: not when no terminal is showing.
  final bool showCurrent;

  const WorkspaceList({
    super.key,
    required this.client,
    required this.open,
    this.showCurrent = true,
  });

  /// Whether [m]'s spaces are here: it's connected and has said which it has.
  static bool shows(HerdrClientService client, String m) =>
      !client.isHidden(m) && client.isConnected(m) && client.errorOf(m) == null && client.snapshotOf(m) != null;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    // Opening one shows its machine.
    void at(String m, VoidCallback action) {
      if (client.machine != m) client.switchMachine(m);
      action();
    }

    final currentWsId = client.selectedPane?.workspaceId ?? client.snapshot?.workspaces.firstOrNull?.id;
    final currentMachine = client.machine;

    // A worktree's row ([tree]) is nested under its repo's: a branch where its repo's name starts. [drag] is its
    // block's index to long-press and drag it by.
    Widget row(String m, WorkspaceModel ws, {bool tree = false, int? drag, Widget? trailing}) {
      void menu(Offset p) => showWorkspaceContextMenu(context, client, ws, p, on: m, onShow: open);
      final isCurrent = showCurrent && m == currentMachine && ws.id == currentWsId;
      // On the right of its name, as Herdr's, in what the name leaves: the name is what tells spaces apart.
      final git = gitTail(ws, tree, scheme, selected: isCurrent, l10n: context.l10n);
      final tile = HoldMenu(
        key: ValueKey('$m/${ws.id}'),
        onMenu: menu,
        child: ListTile(
          key: ValueKey('$m/${ws.id}-tile'),
          autofocus: isCurrent,
          selected: isCurrent,
          // A worktree's as a sub-agent's in the agents' list: dense, a step in. A repo's arrow under its machine's.
          dense: tree,
          contentPadding: tree
              ? const EdgeInsets.only(left: 48, right: 24)
              : trailing != null
                  ? const EdgeInsets.only(left: 16, right: 4)
                  : null,
          minLeadingWidth: 24,
          // The project's icon, in the 40dp an agent's logo has (or a branch icon for a worktree).
          leading: SizedBox.square(
            dimension: tree ? 24 : 40,
            child: Center(
              child: tree
                  ? const Icon(Icons.call_split, size: 18)
                  : ProjectIcon(
                      name: ws.git?.name ?? ws.displayName,
                      icon: client.spaceIconOf(m, ws),
                      emoji: client.spaceEmoji(m, ws.id),
                      cover: client.spaceImage(m, ws.id) != null,
                      size: 28,
                    ),
            ),
          ),
          title: LayoutBuilder(
            builder: (context, line) => Row(children: [
              ConstrainedBox(
                constraints: BoxConstraints(maxWidth: line.maxWidth - (git == null ? 0 : 8)),
                child: Text(ws.displayName, maxLines: 1, overflow: TextOverflow.ellipsis),
              ),
              if (git != null)
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.only(left: 8),
                    child: Align(
                      alignment: Alignment.centerRight,
                      child: DefaultTextStyle.merge(
                          style: tree ? theme.textTheme.bodySmall : theme.textTheme.bodyMedium, child: git),
                    ),
                  ),
                ),
            ]),
          ),
          subtitle: () {
            final subtitleColor = isCurrent ? scheme.onSecondaryContainer : scheme.onSurfaceVariant;
            final subtitleStyle = (tree ? theme.textTheme.bodySmall : theme.textTheme.bodyMedium)
                ?.copyWith(color: subtitleColor);
            if (ws.git?.linked == true && !tree) {
              return Row(
                children: [
                  Icon(Icons.call_split, size: 13, color: subtitleColor),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Text(
                      shortPath(ws.folder),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: subtitleStyle,
                    ),
                  ),
                ],
              );
            }
            return Text(
              tree ? _shortWorktreePath(ws.folder) : shortPath(ws.folder),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: subtitleStyle,
            );
          }(),
          trailing: trailing,
          onTap: () => at(m, () {
            client.selectWorkspace(ws.id);
            open();
          }),
        ),
      );
      return drag == null ? tile : ReorderableDelayedDragStartListener(index: drag, child: tile);
    }

    // A hide/show arrow (v shown, > hidden, as Herdr's) for what [key] names: a machine's spaces or a repo's worktrees.
    Widget fold(String key, bool spaces, void Function(VoidCallback) setState, {int? count}) {
      final folded = _folded.contains(key);
      final l10n = context.l10n;
      final button = Focus(
        skipTraversal: true,
        child: IconButton(
          tooltip: spaces
              ? (folded ? l10n.wsShowSpaces : l10n.wsHideSpaces)
              : (folded ? l10n.wsShowWorktrees : l10n.wsHideWorktrees),
          visualDensity: VisualDensity.compact,
          color: scheme.outline,
          icon: Icon(folded ? Icons.chevron_right : Icons.expand_more),
          onPressed: () => setState(() {
            if (!_folded.remove(key)) _folded.add(key);
          }),
        ),
      );
      if (folded && count != null) {
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('$count', style: theme.textTheme.labelSmall?.copyWith(color: scheme.outline)),
            button,
          ],
        );
      }
      return button;
    }

    final machines = client.machines.where((m) => shows(client, m)).toList();

    return StatefulBuilder(
        builder: (context, setState) => ListView(
              padding: const EdgeInsets.only(bottom: 88),
              children: [
                for (final m in machines) ...[
                  if (machines.length > 1) ...[
                  // The machine as a section title, as the agents' list's: its icon (a computer the phone dials, a
                  // server one reaches) and its name; on the right the arrow that hides its spaces. A hairline
                  // between them.
                  if (m != machines.first)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Divider(height: 1, thickness: 1, color: scheme.outlineVariant),
                    ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 4, 0),
                    child: Row(
                      children: [
                        Expanded(
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(minHeight: 40),
                              child: Padding(
                                padding: const EdgeInsets.only(right: 8),
                                child: Row(
                                  children: [
                                    Icon(
                                        HerdrClientService.parentOf(m) == null
                                            ? Icons.desktop_windows_outlined
                                            : Icons.dns_outlined,
                                        size: 16,
                                        color: scheme.onSurfaceVariant),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: Text(client.nameOf(m),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: theme.textTheme.titleSmall?.copyWith(color: scheme.onSurfaceVariant)),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                        ),
                        fold(m, true, setState),
                      ],
                    ),
                  ),
                  ],
                  if (machines.length == 1 || !_folded.contains(m))
                    Builder(builder: (context) {
                      final spaces = client.snapshotOf(m)!.workspaces;
                      if (spaces.isEmpty) {
                        return ListTile(
                          leading: const SizedBox.square(dimension: 40, child: Icon(Icons.add)),
                          title: Text(context.l10n.wsNewSpaceThere),
                          onTap: () async {
                            if (await newSpace(context, client, on: m)) open();
                          },
                        );
                      }
                      // A block per top-level space, with the linked worktrees of its repo when it's the repo's first
                      // main checkout; a worktree whose main checkout has no space stands alone.
                      final mains = {
                        for (final w in spaces)
                          if (w.git case final g? when !g.linked) g.repo
                      };
                      final nested = <String>{};
                      final blocks = [
                        for (final w in spaces)
                          if (!(w.git?.linked == true && mains.contains(w.git!.repo)))
                            [
                              w,
                              if (w.git case final g? when !g.linked && nested.add(g.repo))
                                ...spaces.where((k) => k.git?.linked == true && k.git!.repo == g.repo),
                            ],
                      ];
                      // Indices as ReorderableListView gives them: [to] counts in the order before the move.
                      void move(int from, int to) {
                        if (to > from) to--;
                        if (to == from) return;
                        final rest = [...blocks]..removeAt(from);
                        at(
                            m,
                            () => client.moveWorkspaces(
                                [for (final w in blocks[from]) w.id], to < rest.length ? rest[to].first.id : null));
                      }

                      return ReorderableListView(
                        shrinkWrap: true,
                        physics: const NeverScrollableScrollPhysics(),
                        buildDefaultDragHandles: false,
                        onReorder: move,
                        children: [
                          for (final (i, block) in blocks.indexed)
                            Column(
                                key: ValueKey('$m/${block.first.id}-block'),
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  row(m, block.first,
                                      drag: blocks.length < 2 ? null : i,
                                      trailing: block.length < 2
                                          ? null
                                          : fold('$m/${block.first.id}', false, setState,
                                              count: block.length - 1)),
                                  if (!_folded.contains('$m/${block.first.id}'))
                                    for (final w in block.skip(1)) row(m, w, tree: true),
                                ]),
                        ],
                      );
                    }),
                ],
              ],
            ));
  }
}

/// What goes under a space's name, as Herdr's sidebar shows after it, less what the name says. Its repo, unless the name says
/// it or it's nested under it ([tree]); its branch, unless the name says it (a worktree is named after its
/// branch); then ↑ the commits to push in green and ↓ to pull in red. Null when
/// there's nothing to say.
/// The inline spans for a space's git summary: its repo and branch (skipping
/// whichever matches the space's name, and the repo on a worktree's row, which
/// sits under it); then ↑ the commits to push in green and ↓ to pull in red.
/// Empty when there's nothing to say.
List<InlineSpan> gitTailSpans(WorkspaceModel ws, bool tree, ColorScheme scheme, {AppLocalizations? l10n}) {
  final g = ws.git;
  if (g == null) return const [];
  final name = ws.displayName.toLowerCase();
  final branch = g.branch ?? (l10n?.wsDetached ?? '(detached)');
  final where = [
    if (!tree && g.name.toLowerCase() != name) g.name,
    if (branch.toLowerCase() != name) branch,
  ].join(' · ');
  if (where.isEmpty && g.ahead == 0 && g.behind == 0) return const [];
  // Each count a gap after what comes before it on the line.
  final spans = <InlineSpan>[if (where.isNotEmpty) TextSpan(text: where)];
  void count(IconData icon, int n, Color color) => spans.add(TextSpan(style: TextStyle(color: color), children: [
        WidgetSpan(
            alignment: PlaceholderAlignment.middle,
            child: Padding(
                padding: EdgeInsets.only(left: spans.isEmpty ? 0 : 2), child: Icon(icon, size: 14, color: color))),
        TextSpan(text: '$n'),
      ]));
  if (g.ahead > 0) count(Icons.north, g.ahead, AgentStatus.green(scheme.brightness));
  if (g.behind > 0) count(Icons.south, g.behind, scheme.error);
  return spans;
}

Widget? gitTail(WorkspaceModel ws, bool tree, ColorScheme scheme, {bool selected = false, AppLocalizations? l10n}) {
  final spans = gitTailSpans(ws, tree, scheme, l10n: l10n);
  if (spans.isEmpty) return null;
  // Dimmer than the name, as Herdr's: outline, M3's border colour (below text contrast in a light theme), but
  // the selected row's own colour on its pill.
  return Text.rich(TextSpan(children: spans),
      maxLines: 1, overflow: TextOverflow.ellipsis, style: selected ? null : TextStyle(color: scheme.outline));
}

/// The Spaces page's rows, as the agents' list's: M3's own list items, edge to edge, the current one filled.
ListTileThemeData spaceTiles(ThemeData theme) => ListTileThemeData(
      selectedColor: theme.colorScheme.onSecondaryContainer,
      selectedTileColor: theme.colorScheme.secondaryContainer,
    );

/// A workspace's menu, from a hold or a right-click in Spaces or search ([HoldMenu]), as Herdr's own:
/// Rename and Close, done by the Herdr app on that machine; New worktree and Open worktree in git; Remove
/// worktree for a linked one. [ws] is on the machine [on], which needn't be the one on screen, and only becomes it for
/// a new or opened worktree: [onShow] runs once that is selected, to show it.
Future<void> showWorkspaceContextMenu(
  BuildContext context,
  HerdrClientService client,
  WorkspaceModel ws,
  Offset at, {
  required String on,
  VoidCallback? onShow,
}) async {
  final l10n = context.l10n;
  final scheme = Theme.of(context).colorScheme;
  final m = on;
  PopupMenuItem<String> item(String value, IconData icon, String text, {Color? color}) => PopupMenuItem(
        value: value,
        child: ListTile(
          leading: Icon(icon, color: color),
          title: Text(text, style: color == null ? null : TextStyle(color: color)),
        ),
      );
  final picked = await showMenu<String>(
    context: context,
    position: RelativeRect.fromLTRB(at.dx, at.dy, at.dx, at.dy),
    items: [
      item('info', Icons.info_outline, l10n.spaceInfo),
      item('rename', Icons.edit_outlined, l10n.commonRename),
      if (ws.git != null) ...[
        item('new', Icons.add, l10n.wsNewWorktree),
        item('open', Icons.call_split, l10n.wsOpenWorktree),
      ],
      if (ws.git?.linked == true) item('remove', Icons.delete_outline, l10n.wsRemoveWorktree, color: scheme.error),
      const PopupMenuDivider(),
      item('close', Icons.close, l10n.commonClose, color: scheme.error),
    ],
  );
  if (picked == null || picked.isEmpty || !context.mounted) return;
  switch (picked) {
    case 'info':
      await Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (_) => SpaceInfoScreen(client: client, machine: m, workspaceId: ws.id),
      ));
    case 'rename':
      // Empty goes back to naming it after its folder.
      final res = await promptWithEmoji(
        context,
        l10n.wsRenameSpace,
        l10n.wsSpaceName,
        initial: ws.name,
        hint: ws.label,
        initialEmoji: client.spaceEmoji(m, ws.id) ?? '',
      );
      if (res != null) {
        final (name, emoji) = res;
        client.setSpaceEmoji(m, ws.id, emoji);
        if (name != ws.name) await client.renameWorkspace(ws.id, name, on: m);
      }
    case 'close':
      closeWithUndo(context, client, l10n.wsClosed, ['$m/${ws.id}'], () => client.deleteWorkspace(ws.id, on: m));
    case 'new':
      final messenger = ScaffoldMessenger.maybeOf(context);
      final branch = await prompt(context, l10n.wsNewWorktree, l10n.wsBranch, hint: l10n.wsBranchHint);
      if (branch != null && branch.isNotEmpty) {
        if (client.machine != m) client.switchMachine(m);
        final ok = await withProgress(
            messenger, l10n.wsCreatingWorktree, () => client.createWorktree(ws, branch, on: m));
        // It can take minutes: another machine may be on screen by now.
        if (ok && client.machine == m) onShow?.call();
      }
    case 'open':
      final openPaths = {
        for (final w in client.snapshotOf(m)?.workspaces ?? const <WorkspaceModel>[])
          if (w.git?.top case final p?) p,
      };
      final future = client.worktreesOf(ws, on: m);
      final path = await showDialog<String>(
        context: context,
        builder: (dialogContext) => FutureBuilder(
          future: future,
          builder: (context, snap) => SimpleDialog(
            title: Text(context.l10n.wsOpenWorktree),
            children: [
              if (snap.hasError)
                ListTile(title: Text(context.l10n.wsCouldNotListWorktrees('${snap.error}')))
              else if (!snap.hasData)
                const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator()))
              else if (snap.data!.isEmpty) ...[
                Padding(
                  padding: const EdgeInsets.fromLTRB(24, 12, 24, 16),
                  child: Text(context.l10n.wsNoWorktrees),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: TextButton(
                      onPressed: () => Navigator.pop(dialogContext),
                      child: Text(context.l10n.commonClose),
                    ),
                  ),
                ),
              ] else
                for (final c in snap.data!)
                  ListTile(
                    leading: Icon(c.main ? Icons.folder_outlined : Icons.call_split),
                    title: Text(c.branch ?? context.l10n.wsDetached),
                    subtitle: Text(
                      c.main ? '${context.l10n.wsMainCheckout} · ${shortPath(c.path)}' : shortPath(c.path),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    trailing: openPaths.contains(c.path)
                        ? Icon(Icons.check, size: 18, color: Theme.of(context).colorScheme.outline)
                        : null,
                    onTap: () => Navigator.pop(dialogContext, c.path),
                  ),
            ],
          ),
        ),
      );
      if (path != null) {
        if (client.machine != m) client.switchMachine(m);
        await client.openWorktree(path, on: m);
        if (context.mounted && client.machine == m) onShow?.call();
      }
    case 'remove':
      final messenger = ScaffoldMessenger.maybeOf(context);
      // A checkout gone is gone: asked first, with no Undo.
      final (changed, unmerged) = await withProgress(
        messenger,
        l10n.wsCheckingWorktree,
        () => (client.hasChanges(ws, on: m), client.unmergedCommits(ws, on: m)).wait,
      );
      if (!context.mounted) return;
      final branch = ws.git?.branch;
      final res = await showDialog<({bool confirm, bool deleteBranch})>(
        context: context,
        builder: (dialogContext) {
          var deleteBranch = false;
          return StatefulBuilder(
            builder: (dialogContext, setState) => AlertDialog(
              title: Text(dialogContext.l10n.wsRemoveWorktreeTitle(ws.displayName)),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text([
                    deleteBranch
                        ? dialogContext.l10n.wsRemoveWorktreeBaseDeleteBranch
                        : dialogContext.l10n.wsRemoveWorktreeBase,
                    if (changed != false)
                      changed == true
                          ? dialogContext.l10n.wsRemoveWorktreeDirty
                          : dialogContext.l10n.wsRemoveWorktreeUnknown,
                    if (deleteBranch && unmerged != 0)
                      unmerged == null
                          ? dialogContext.l10n.wsBranchCommitsUnknown
                          : dialogContext.l10n.wsBranchCommitsLost(unmerged),
                  ].join('\n\n')),
                  if (branch != null && branch.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    CheckboxListTile(
                      value: deleteBranch,
                      onChanged: (v) => setState(() => deleteBranch = v ?? false),
                      title: Text(dialogContext.l10n.wsDeleteBranch(branch)),
                      contentPadding: EdgeInsets.zero,
                      controlAffinity: ListTileControlAffinity.leading,
                      dense: true,
                    ),
                  ],
                ],
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialogContext, (confirm: false, deleteBranch: false)),
                  child: Text(dialogContext.l10n.commonKeep),
                ),
                TextButton(
                  style: TextButton.styleFrom(foregroundColor: Theme.of(dialogContext).colorScheme.error),
                  onPressed: () => Navigator.pop(dialogContext, (confirm: true, deleteBranch: deleteBranch)),
                  child: Text(dialogContext.l10n.commonRemove),
                ),
              ],
            ),
          );
        },
      );
      if (res != null && res.confirm) {
        await withProgress(messenger, l10n.wsRemovingWorktree,
            () => client.removeWorktree(ws, on: m, deleteBranch: res.deleteBranch));
      }
  }
}

/// Linked to the home screen's bottom [NavigationBar] so undo banners sit above it whenever no
/// closer bar (`above`) is on screen.
final homeBottomBarLink = LayerLink();

/// Whether the home screen's button stands over that bar, for the undo banners to clear it too.
final homeButtonShown = ValueNotifier(false);

/// Shows [text] with a spinner while [run] goes. It takes the place of any SnackBar on show: queued behind one, it
/// couldn't be closed when [run] ends first, and would come up then and stay.
Future<T> withProgress<T>(ScaffoldMessengerState? messenger, String text, Future<T> Function() run) async {
  messenger
    ?..clearSnackBars()
    ..removeCurrentSnackBar();
  final bar = messenger?.showSnackBar(SnackBar(
    duration: const Duration(minutes: 10),
    content: Row(children: [
      const SizedBox.square(dimension: 16, child: CircularProgressIndicator(strokeWidth: 2)),
      const SizedBox(width: 12),
      Expanded(child: Text(text)),
    ]),
  ));
  // Swiped away, or replaced by another's: closing it then would close that one.
  var shown = bar != null;
  bar?.closed.then((_) => shown = false);
  try {
    return await run();
  } finally {
    if (shown && messenger!.mounted) bar!.close();
  }
}

OverlayEntry? _activeUndoEntry;
Completer<bool>? _activeUndoCompleter;

/// Shows [message] and an Undo action in a snackbar just above the bar linked by [above] (the message bar),
/// or at the bottom of the screen when there is none, as Gmail's undo bars do, for four seconds or until
/// another replaces it.
Future<bool> _showUndoSnackBar(
    BuildContext context, String message, LayerLink? above) {
  _activeUndoCompleter?.complete(false);
  _activeUndoEntry?.remove();
  _activeUndoEntry = null;

  final overlay = Overlay.maybeOf(context, rootOverlay: true);
  if (overlay == null) return Future.value(false);

  final completer = Completer<bool>();
  _activeUndoCompleter = completer;

  late OverlayEntry entry;
  Timer? timer;

  void dismiss([bool undo = false]) {
    timer?.cancel();
    if (_activeUndoCompleter == completer && !completer.isCompleted) {
      completer.complete(undo);
    }
    if (_activeUndoEntry == entry) {
      entry.remove();
      _activeUndoEntry = null;
      _activeUndoCompleter = null;
    }
  }

  entry = OverlayEntry(
    builder: (ctx) {
      final scheme = Theme.of(ctx).colorScheme;
      // Without a message bar (or while unlinked), keep clear of the keyboard and the system's own bar.
      final systemInset = MediaQuery.paddingOf(ctx).bottom;
      final keyboard = MediaQuery.viewInsetsOf(ctx).bottom;
      final bottom = 16.0 + (keyboard > systemInset ? keyboard : systemInset);
      final card = TweenAnimationBuilder<double>(
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOut,
        tween: Tween(begin: 0, end: 1),
        builder: (_, t, child) => Opacity(
            opacity: t,
            child: Transform.translate(
                offset: Offset(0, (1 - t) * 16), child: child)),
        child: Material(
          // M3's snackbar roles, as Gmail's: near white in a dark theme, charcoal in a light one.
          color: scheme.inverseSurface,
          elevation: 6,
          borderRadius: BorderRadius.circular(8),
          clipBehavior: Clip.antiAlias,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 4, 4),
            child: Row(
              children: [
                Expanded(
                  child: Semantics(
                    liveRegion: true,
                    child: Text(message,
                        style: TextStyle(
                            color: scheme.onInverseSurface, fontSize: 14)),
                  ),
                ),
                TextButton(
                  style: TextButton.styleFrom(
                    foregroundColor: scheme.inversePrimary,
                    visualDensity: VisualDensity.compact,
                  ),
                  onPressed: () => dismiss(true),
                  child: Text(ctx.l10n.commonUndo,
                      style: const TextStyle(fontWeight: FontWeight.bold)),
                ),
              ],
            ),
          ),
        ),
      );
      final screenWidth = MediaQuery.sizeOf(ctx).width;
      final maxBarWidth = above?.leaderSize?.width ?? homeBottomBarLink.leaderSize?.width ?? screenWidth;
      final width = (maxBarWidth - 24).clamp(0.0, 640.0);
      // When `above` is linked (e.g. a pushed TerminalScreen's bottom bar), the inner follower
      // positions the bar directly over it. When `above` unlinks on pop, `showWhenUnlinked: true`
      // leaves the child in the outer follower's space so it smoothly moves above `homeBottomBarLink`.
      Widget follower = card;
      if (above != null) {
        follower = CompositedTransformFollower(
          link: above,
          targetAnchor: Alignment.topCenter,
          followerAnchor: Alignment.bottomCenter,
          offset: const Offset(0, -8),
          showWhenUnlinked: true,
          child: follower,
        );
      }
      final inner = follower;
      follower = ValueListenableBuilder(
        valueListenable: homeButtonShown,
        builder: (_, button, __) => CompositedTransformFollower(
        link: homeBottomBarLink,
        targetAnchor: Alignment.topCenter,
        followerAnchor: Alignment.bottomCenter,
        // Over the button too (56dp, 16dp above the bar), as M3 stacks them.
        offset: Offset(0, button ? -80 : -8),
        showWhenUnlinked: true,
        child: inner,
        ),
      );
      return Stack(
        children: [
          Positioned(
            left: (screenWidth - width) / 2,
            bottom: bottom,
            width: width,
            child: follower,
          ),
        ],
      );
    },
  );

  _activeUndoEntry = entry;
  overlay.insert(entry);
  timer = Timer(const Duration(seconds: 4), () => dismiss(false));

  return completer.future;
}

/// Asks for the name (and optional emoji icon) of the agent in [paneId] on [m] and gives it; empty goes back to its
/// summary / default logo.
Future<void> renameAgentDialog(BuildContext context, HerdrClientService client, String m, String paneId) async {
  final summary = client.snapshotOf(m)?.panes.where((p) => p.id == paneId).firstOrNull?.terminalTitle ?? '';
  final res = await promptWithEmoji(
    context,
    context.l10n.wsRenameAgent,
    context.l10n.commonName,
    initial: client.agentLabel(m, paneId),
    hint: summary.isEmpty ? null : summary,
    initialEmoji: client.agentEmoji(m, paneId) ?? '',
  );
  if (res != null) {
    final (name, emoji) = res;
    client.setAgentEmoji(m, paneId, emoji);
    await client.renameAgent(m, paneId, name);
  }
}

/// Hides what [keys] name (`machine/id` of panes, tabs or workspaces) at once and runs [close] once the
/// snackbar saying [message] goes without Undo, or another replaces it. [above] is the bar it sits over,
/// when the screen has one.
void closeWithUndo(BuildContext context, HerdrClientService client,
    String message, List<String> keys, Future<void> Function() close,
    {LayerLink? above}) {
  final undone = _showUndoSnackBar(context, message, above);
  client.closeUnlessUndone(keys, undone, close);
}

/// Calls [onMenu] at a right-click, and where a press held still past a long-press lifts: as with a launcher's
/// icons, held and lifted is the item's menu, held and moved drags it ([ReorderableDelayedDragStartListener],
/// [LongPressDraggable]), which both start on the same hold. A tick marks the hold.
class HoldMenu extends StatefulWidget {
  final void Function(Offset at) onMenu;
  final Widget child;

  const HoldMenu({super.key, required this.onMenu, required this.child});

  @override
  State<HoldMenu> createState() => _HoldMenuState();
}

class _HoldMenuState extends State<HoldMenu> {
  Offset? _down; // where the press began, until it moves away or ends
  bool _held = false;
  bool _lifted = false; // it ended as a hold, whose menu shows: not a tap too
  Timer? _hold;

  void _reset() {
    _hold?.cancel();
    _down = null;
    _held = false;
  }

  void _triggerMenu(BuildContext ctx) {
    final box = ctx.findRenderObject() as RenderBox?;
    final at = box != null
        ? box.localToGlobal(box.size.center(Offset.zero))
        : Offset.zero;
    widget.onMenu(at);
  }

  // Once a drag lifts the row, a reorderable list builds a placeholder in its place, disposing this; the
  // release still reaches the listener it pressed, so the timer is left to run rather than cancelled then.
  @override
  Widget build(BuildContext context) => Focus(
        canRequestFocus: false,
        onKeyEvent: (node, event) {
          if (event is KeyDownEvent &&
              event.logicalKey == LogicalKeyboardKey.space) {
            _triggerMenu(context);
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
        child: Listener(
          onPointerDown: (e) {
            _lifted = false;
            if (e.buttons != kPrimaryButton) return;
            _reset();
            _down = e.position;
            _hold = Timer(kLongPressTimeout, () {
              _held = true;
              HapticFeedback.selectionClick();
            });
          },
          onPointerMove: (e) {
            if (_down != null && (e.position - _down!).distance > kTouchSlop)
              _reset();
          },
          onPointerUp: (e) {
            _lifted = _held;
            if (_held && mounted) widget.onMenu(e.position);
            _reset();
          },
          onPointerCancel: (_) => _reset(),
          child: RawGestureDetector(
            gestures: {
              _HeldRecognizer: GestureRecognizerFactoryWithHandlers<_HeldRecognizer>(
                  () => _HeldRecognizer(() => _lifted), (_) {}),
            },
            child: GestureDetector(
                onSecondaryTapUp: (d) => widget.onMenu(d.globalPosition),
                child: widget.child),
          ),
        ),
      );
}

/// Wins a press that lifts after a hold ([lifted]), so the tap under it loses: where the row can be dragged the drag
/// has won already, but one that can't would open as well as show its menu. Any other press is left to the rest.
class _HeldRecognizer extends OneSequenceGestureRecognizer {
  _HeldRecognizer(this.lifted);
  final bool Function() lifted;

  @override
  void handleEvent(PointerEvent event) {
    if (event is PointerUpEvent) resolve(lifted() ? GestureDisposition.accepted : GestureDisposition.rejected);
    if (event is PointerCancelEvent) resolve(GestureDisposition.rejected);
    stopTrackingIfPointerNoLongerDown(event);
  }

  @override
  void didStopTrackingLastPointer(int pointer) {}

  @override
  String get debugDescription => 'held';
}

/// The trimmed `(name, emoji)` entered (either may be empty), or null when cancelled.
Future<(String, String)?> promptWithEmoji(
  BuildContext context,
  String title,
  String label, {
  String initial = '',
  String? hint,
  String initialEmoji = '',
}) async {
  final nameController = TextEditingController(text: initial);
  final emojiController = TextEditingController(text: initialEmoji);
  final res = await showDialog<(String, String)>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: Text(title),
      content: Row(
        children: [
          SizedBox(
            width: 60,
            child: TextField(
              controller: emojiController,
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 22),
              decoration: InputDecoration(
                labelText: dialogContext.l10n.commonIcon,
                hintText: '✨',
                border: const OutlineInputBorder(),
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: TextField(
              controller: nameController,
              autofocus: true,
              decoration: InputDecoration(
                labelText: label,
                hintText: hint,
                border: const OutlineInputBorder(),
              ),
              onSubmitted: (v) => Navigator.pop(dialogContext, (v, emojiController.text)),
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext),
          child: Text(dialogContext.l10n.commonCancel),
        ),
        TextButton(
          onPressed: () => Navigator.pop(dialogContext, (nameController.text, emojiController.text)),
          child: Text(dialogContext.l10n.commonOk),
        ),
      ],
    ),
  );
  if (res == null) return null;
  final rawEmoji = res.$2.trim();
  return (res.$1.trim(), rawEmoji.isEmpty ? '' : rawEmoji.characters.first);
}

/// The trimmed text entered (maybe empty), or null when cancelled.
Future<String?> prompt(BuildContext context, String title, String label,
    {String initial = '', String? hint}) async {
  final controller = TextEditingController(text: initial);
  final text = await showDialog<String>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: Text(title),
      content: TextField(
        controller: controller,
        autofocus: true,
        decoration: InputDecoration(
            labelText: label,
            hintText: hint,
            border: const OutlineInputBorder()),
        onSubmitted: (v) => Navigator.pop(dialogContext, v),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: Text(dialogContext.l10n.commonCancel)),
        TextButton(
            onPressed: () => Navigator.pop(dialogContext, controller.text),
            child: Text(dialogContext.l10n.commonOk)),
      ],
    ),
  );
  return text?.trim();
}

