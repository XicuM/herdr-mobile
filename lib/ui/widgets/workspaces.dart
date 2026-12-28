import 'dart:async';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:material_color_utilities/material_color_utilities.dart';
import '../../models/session.dart';
import '../../services/herdr_client.dart';
import 'machines.dart';

/// The machines whose spaces are hidden in the drawer, and the main checkouts (`machine/workspace`) whose
/// worktrees are; static so it outlives the drawer.
final _folded = <String>{};

/// The hue and name of each of a space's colours ([HerdrClientService.spacePalette]), as the Herdr app's spaces
/// sidebar draws them.
const _mark = {
  'ansi6': (Color(0xFF22A99A), 'Cyan'),
  'ansi3': (Color(0xFFE3814F), 'Yellow'),
  'ansi4': (Color(0xFF5B8DEF), 'Blue'),
  'ansi5': (Color(0xFF8B7CF6), 'Magenta'),
  'ansi2': (Color(0xFF3FAE6A), 'Green'),
  'ansi1': (Color(0xFFD9649A), 'Red'),
};

final _markCache = <(String, Brightness), Color>{};

/// [color]'s mark in the theme's tones, as M3 makes a colour: tone 40 in light, 80 in dark; only its hue is Herdr's.
Color markOf(String? color, Brightness brightness) {
  final key = _mark.containsKey(color) ? color! : 'ansi6';
  return _markCache.putIfAbsent((key, brightness), () {
    final hue = Hct.fromInt(_mark[key]!.$1.value);
    return Color(TonalPalette.of(hue.hue, hue.chroma.clamp(36, 200).toDouble()).get(brightness == Brightness.dark ? 80 : 40));
  });
}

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

/// A project's avatar as GitLab draws it: its logo ([icon]), or else the first letter of its [name] on one of
/// GitLab's seven colours. GitLab picks the colour by the project's id, which a checkout doesn't know, so here it
/// is picked by the name: the same for a project everywhere, though not always the one GitLab shows.
class ProjectIcon extends StatelessWidget {
  final String name;
  final Uint8List? icon;
  final double size;

  const ProjectIcon({super.key, required this.name, this.icon, this.size = 28});

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final trimmed = name.trim();
    final (background, light, onDark) = _identicon[trimmed.codeUnits.fold(0, (h, c) => (h * 31 + c) & 0xFFFFFF) % 7];
    final monogram = ColoredBox(
      color: background,
      child: Center(
        child: Text(
          trimmed.isEmpty ? '?' : trimmed.characters.first.toUpperCase(),
          textScaler: TextScaler.noScaling,
          style: TextStyle(color: dark ? onDark : light, fontSize: size * 0.64, fontWeight: FontWeight.w400, height: 1),
        ),
      ),
    );
    final radius = BorderRadius.circular(size < 48 ? 4 : 8);
    return Container(
      width: size,
      height: size,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(borderRadius: radius),
      foregroundDecoration: BoxDecoration(
        borderRadius: radius,
        border: Border.all(color: dark ? const Color(0x14FFFFFF) : const Color(0x14050506)),
      ),
      child: icon == null
          ? monogram
          : Image.memory(icon!, fit: BoxFit.contain, gaplessPlayback: true, errorBuilder: (_, __, ___) => monogram),
    );
  }
}

/// The home screen's drawer, modelled on Herdr's spaces sidebar in M3's navigation drawer: every machine under a
/// section header (its icon, name, a + for a new space while connected, the arrow that hides its spaces, and
/// its switch, coloured as it is, at the right; hold it to move it); and the connected ones' spaces in the Herdr
/// app's order, each a line: its coloured mark, its name and on the right its branch ([gitTail]), as Herdr's
/// sidebar; a linked worktree is nested under its repo's main checkout. Tap one
/// to open its terminal ([open]); hold it and lift for its actions (or right-click), hold it and drag to
/// reorder it, with its worktrees. The app keeps the order, so the desktop follows.
class WorkspaceList extends StatelessWidget {
  final HerdrClientService client;
  final VoidCallback open;

  /// Whether the current workspace is marked: not when no terminal is showing.
  final bool showCurrent;

  const WorkspaceList({super.key, required this.client, required this.open, this.showCurrent = true});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    bool ready(String m) => client.isConnected(m) && client.errorOf(m) == null && client.snapshotOf(m) != null;
    // Requests go to the active machine, so each acts on its row's machine first.
    void at(String m, VoidCallback action) {
      if (client.machine != m) client.switchMachine(m);
      action();
    }

    final currentWsId = client.selectedPane?.workspaceId ?? client.snapshot?.workspaces.firstOrNull?.id;
    final currentMachine = client.machine;

    // A worktree's row ([tree]) is nested under its repo's: a branch where its repo's name starts. [drag] is its
    // block's index to long-press and drag it by.
    Widget row(String m, WorkspaceModel ws, {bool tree = false, int? drag, Widget? trailing}) {
      void menu(Offset p) => at(m, () => showWorkspaceContextMenu(context, client, ws, p, onShow: open));
      final isCurrent = showCurrent && m == currentMachine && ws.id == currentWsId;
      // On the right of its name, as Herdr's, in what the name leaves: the name is what tells spaces apart.
      final git = gitTail(ws, tree, scheme, selected: isCurrent);
      final tile = HoldMenu(
        key: ValueKey('$m/${ws.id}'),
        onMenu: menu,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: ListTile(
            key: ValueKey('$m/${ws.id}-tile'),
            autofocus: isCurrent,
            selected: isCurrent,
            // A worktree's branch icon where its repo's name starts; a repo's arrow under its machine's, 36dp
            // from the drawer's edge.
            contentPadding: tree
                ? const EdgeInsets.only(left: 52, right: 24)
                : trailing != null
                    ? const EdgeInsets.only(left: 16, right: 4)
                    : null,
            // Herdr's mark: a small square in the space's colour, under the machine's icon.
            leading: SizedBox(
              width: 24,
              child: tree
                  ? const Icon(Icons.call_split, size: 18)
                  : Center(
                      child: Container(
                        width: 12,
                        height: 12,
                        decoration: BoxDecoration(
                            color: markOf(client.spaceColorOf(m, ws.id), theme.brightness),
                            borderRadius: BorderRadius.circular(3)),
                      ),
                    ),
            ),
            titleTextStyle: theme.textTheme.titleMedium?.copyWith(color: isCurrent ? scheme.onSecondaryContainer : scheme.onSurfaceVariant),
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
                        child: DefaultTextStyle.merge(style: theme.textTheme.bodyMedium, child: git),
                      ),
                    ),
                  ),
              ]),
            ),
            trailing: trailing,
            onTap: () => at(m, () {
              client.selectWorkspace(ws.id);
              open();
            }),
          ),
        ),
      );
      return drag == null ? tile : ReorderableDelayedDragStartListener(index: drag, child: tile);
    }

    // A hide/show arrow (v shown, > hidden, as Herdr's) for what [key] names: a machine's spaces or a repo's worktrees.
    Widget fold(String key, String what, void Function(VoidCallback) setState) => Focus(
          skipTraversal: true,
          child: IconButton(
            tooltip: '${_folded.contains(key) ? 'Show' : 'Hide'} $what',
            visualDensity: VisualDensity.compact,
            color: scheme.outline,
            icon: Icon(_folded.contains(key) ? Icons.chevron_right : Icons.expand_more),
            onPressed: () => setState(() {
              if (!_folded.remove(key)) _folded.add(key);
            }),
          ),
        );

    return StatefulBuilder(
        builder: (context, setState) => ListView(
              padding: const EdgeInsets.only(bottom: 16),
              children: [
                for (final m in client.machines) ...[
                  // The machine as a section title in Herdr's order: its icon (a computer the phone dials, a server
                  // one reaches) over the spaces' circles and its name over theirs, in title small; on the right
                  // while connected a + for a new space, else how it is in a word, then the arrow that hides its
                  // spaces, and last its switch, coloured as it is (green connected, the error colour on error,
                  // grey otherwise). Tap its icon, name or word for its page, with the whole error; hold it and lift (or
                  // right-click) to move it among its siblings. A hairline across the drawer between them.
                  if (m != client.machines.first)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Divider(height: 1, thickness: 1, color: scheme.outlineVariant),
                    ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 8, 16, 0),
                    child: Row(
                      children: [
                        // What it is and how: the part that opens its page, its pill stopping short of the controls.
                        Expanded(
                          child: InkWell(
                            customBorder: const StadiumBorder(),
                            onTap: () => showMachinePage(context, client, m),
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(minHeight: 40),
                              child: Padding(
                                padding: const EdgeInsets.only(left: 16, right: 8),
                                child: Row(
                                  children: [
                                    SizedBox(
                                      width: 24,
                                      child: Icon(
                                          HerdrClientService.parentOf(m) == null
                                              ? Icons.desktop_windows_outlined
                                              : Icons.dns_outlined,
                                          size: 18,
                                          color: scheme.outline),
                                    ),
                                    const SizedBox(width: 12),
                                    Expanded(
                                      child: Text(client.nameOf(m),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: theme.textTheme.titleSmall?.copyWith(color: scheme.outline)),
                                    ),
                                    if (!ready(m) && !client.isOff(m)) ...[
                                      const SizedBox(width: 8),
                                      Flexible(
                                        child: Text(
                                            client.errorOf(m) != null
                                                ? 'unreachable'
                                                : HerdrClientService.parentOf(m) != null &&
                                                        !client.isConnected(HerdrClientService.parentOf(m)!)
                                                    ? 'waiting'
                                                    : 'connecting…',
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: theme.textTheme.bodySmall?.copyWith(
                                                color: client.errorOf(m) != null ? scheme.error : scheme.outline)),
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                        if (ready(m)) ...[
                          Focus(
                            skipTraversal: true,
                            child: IconButton(
                              tooltip: 'New workspace on ${client.nameOf(m)}',
                              visualDensity: VisualDensity.compact,
                              color: scheme.outline,
                              icon: const Icon(Icons.add),
                              onPressed: () => at(m, client.createWorkspace),
                            ),
                          ),
                          fold(m, 'spaces', setState),
                        ],
                        // Smaller than M3's to sit in the header, but still a 48dp target.
                        SizedBox(
                          width: 48,
                          height: 48,
                          child: Transform.scale(
                            scale: 0.7,
                            child: Switch(
                              value: !client.isOff(m),
                              activeTrackColor: client.errorOf(m) != null
                                  ? scheme.error
                                  : ready(m)
                                      ? Colors.green
                                      : scheme.outline,
                              activeColor: Colors.white,
                              onChanged: (on) => on ? client.connect(m) : client.disconnect(m),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (ready(m) && !_folded.contains(m))
                    Builder(builder: (context) {
                      final spaces = client.snapshotOf(m)!.workspaces;
                      if (spaces.isEmpty) {
                        return Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                          child: ListTile(
                            leading: const Icon(Icons.add),
                            title: const Text('New space there'),
                            onTap: () => at(m, client.createWorkspace),
                          ),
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
                                          : fold('$m/${block.first.id}', 'worktrees', setState)),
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
Widget? gitTail(WorkspaceModel ws, bool tree, ColorScheme scheme, {bool selected = false}) {
  final g = ws.git;
  if (g == null) return null;
  final name = ws.displayName.toLowerCase();
  final branch = g.branch ?? '(detached)';
  final where = [
    if (!tree && g.name.toLowerCase() != name) g.name,
    if (branch.toLowerCase() != name) branch,
  ].join(' · ');
  if (where.isEmpty && g.ahead == 0 && g.behind == 0) return null;
  // Each count a gap after what comes before it on the line.
  final spans = <InlineSpan>[if (where.isNotEmpty) TextSpan(text: where)];
  void count(IconData icon, int n, Color color) => spans.add(TextSpan(style: TextStyle(color: color), children: [
        WidgetSpan(
            alignment: PlaceholderAlignment.middle,
            child: Padding(
                padding: EdgeInsets.only(left: spans.isEmpty ? 0 : 2), child: Icon(icon, size: 14, color: color))),
        TextSpan(text: '$n'),
      ]));
  if (g.ahead > 0) count(Icons.north, g.ahead, Colors.green);
  if (g.behind > 0) count(Icons.south, g.behind, scheme.error);
  // Dimmer than the name, as Herdr's: outline, M3's border colour (below text contrast in a light theme), but
  // the selected row's own colour on its pill.
  return Text.rich(TextSpan(children: spans),
      maxLines: 1, overflow: TextOverflow.ellipsis, style: selected ? null : TextStyle(color: scheme.outline));
}

/// A drawer's items as M3's navigation drawer draws them, but 48dp, as dense as Herdr's sidebar: 12dp in from its
/// sides (each row's own padding), a pill when selected, the icon 16dp into it and the label 12dp after, in
/// label large. The spaces' drawer and [MachineList].
ListTileThemeData drawerTiles(ThemeData theme) => ListTileThemeData(
      minTileHeight: 48,
      minVerticalPadding: 8,
      shape: const StadiumBorder(),
      contentPadding: const EdgeInsets.only(left: 16, right: 24),
      horizontalTitleGap: 12,
      minLeadingWidth: 24,
      iconColor: theme.colorScheme.onSurfaceVariant,
      textColor: theme.colorScheme.onSurfaceVariant,
      selectedColor: theme.colorScheme.onSecondaryContainer,
      selectedTileColor: theme.colorScheme.secondaryContainer,
      titleTextStyle: theme.textTheme.labelLarge,
      subtitleTextStyle: theme.textTheme.bodyMedium,
    );

/// The workspaces panel, as the home screen's button and the terminal's header open it: every machine that's on
/// with its workspaces. [open] runs once one is picked, to show it.
class WorkspacesDrawer extends StatefulWidget {
  final HerdrClientService client;
  final VoidCallback open;

  final bool showCurrent;

  const WorkspacesDrawer(
      {super.key, required this.client, required this.open, this.showCurrent = true});

  @override
  State<WorkspacesDrawer> createState() => _WorkspacesDrawerState();
}

class _WorkspacesDrawerState extends State<WorkspacesDrawer> {
  // Branches move and commits come outside the app: opened, it asks git again.
  @override
  void initState() {
    super.initState();
    widget.client.refreshGit();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Drawer(
      child: SafeArea(
        child: ListTileTheme(
          data: drawerTiles(theme),
          child: Shortcuts(
            shortcuts: const {
              SingleActivator(LogicalKeyboardKey.arrowDown): DirectionalFocusIntent(TraversalDirection.down),
              SingleActivator(LogicalKeyboardKey.arrowUp): DirectionalFocusIntent(TraversalDirection.up),
              SingleActivator(LogicalKeyboardKey.arrowDown, alt: true): DirectionalFocusIntent(TraversalDirection.down),
              SingleActivator(LogicalKeyboardKey.arrowUp, alt: true): DirectionalFocusIntent(TraversalDirection.up),
            },
            child: FocusTraversalGroup(
              policy: ReadingOrderTraversalPolicy(),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // A + adds inside what it's beside: this one a machine, a machine's a space there. At the
                  // header's right, centred over the machines' switches.
                  Padding(
                    padding: const EdgeInsets.fromLTRB(28, 20, 20, 6),
                    child: Row(
                      children: [
                        Expanded(child: Text('Machines', style: theme.textTheme.titleLarge)),
                        if (canReorderMachines(widget.client))
                          IconButton(
                            tooltip: 'Reorder machines',
                            visualDensity: VisualDensity.compact,
                            color: theme.colorScheme.onSurface,
                            icon: const Icon(Icons.swap_vert),
                            onPressed: () => showReorderMachinesDialog(context, widget.client),
                          ),
                        IconButton(
                          tooltip: 'Add machine',
                          visualDensity: VisualDensity.compact,
                          color: theme.colorScheme.onSurface,
                          icon: const Icon(Icons.add),
                          onPressed: () => showMachinePage(context, widget.client),
                        ),
                      ],
                    ),
                  ),
                  Expanded(
                      child: WorkspaceList(client: widget.client, open: widget.open, showCurrent: widget.showCurrent)),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A workspace's menu, from a hold or a right-click in the drawer or search ([HoldMenu]), as Herdr's own:
/// Rename and Close, done by the Herdr app on that machine; New worktree and Open worktree in git; Remove
/// worktree for a linked one. [onShow] runs once a new or opened worktree is selected, to show it.
Future<void> showWorkspaceContextMenu(
  BuildContext context,
  HerdrClientService client,
  WorkspaceModel ws,
  Offset at, {
  VoidCallback? onShow,
}) async {
  final m = client.machine;
  final brightness = Theme.of(context).brightness;
  final current = client.spaceColorOf(m, ws.id) ?? HerdrClientService.spacePalette.first;
  PopupMenuItem<String> item(String value, IconData icon, String text) =>
      PopupMenuItem(value: value, child: ListTile(leading: Icon(icon), title: Text(text)));
  final picked = await showMenu<String>(
    context: context,
    position: RelativeRect.fromLTRB(at.dx, at.dy, at.dx, at.dy),
    items: [
      item('rename', Icons.edit_outlined, 'Rename'),
      if (ws.git != null) ...[
        item('new', Icons.add, 'New worktree'),
        item('open', Icons.call_split, 'Open worktree'),
      ],
      if (ws.git?.linked == true) item('remove', Icons.delete_outline, 'Remove worktree'),
      // Its colour, as Herdr's menu offers it but always open: the six swatches in a row, the current one ticked.
      PopupMenuItem(
        value: '',
        child: Builder(
          builder: (context) => Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
            for (final color in HerdrClientService.spacePalette)
              IconButton(
                tooltip: _mark[color]!.$2,
                visualDensity: VisualDensity.compact,
                onPressed: () => Navigator.pop(context, 'color:$color'),
                icon: Container(
                  width: 20,
                  height: 20,
                  decoration:
                      BoxDecoration(color: markOf(color, brightness), borderRadius: BorderRadius.circular(5)),
                  child: color == current
                      ? Icon(Icons.check,
                          size: 16, color: brightness == Brightness.dark ? Colors.black : Colors.white)
                      : null,
                ),
              ),
          ]),
        ),
      ),
      const PopupMenuDivider(),
      item('close', Icons.close, 'Close'),
    ],
  );
  if (picked == null || picked.isEmpty || !context.mounted) return;
  if (picked.startsWith('color:')) return client.setSpaceColor(m, ws.id, picked.substring(6));
  switch (picked) {
    case 'rename':
      // Empty goes back to naming it after its folder.
      final name = await prompt(context, 'Rename workspace', 'Workspace name', initial: ws.name, hint: ws.label);
      if (name != null) await client.renameWorkspace(ws.id, name, on: m);
    case 'close':
      closeWithUndo(context, client, 'Workspace closed', ['$m/${ws.id}'], () => client.deleteWorkspace(ws.id, on: m));
    case 'new':
      final branch = await prompt(context, 'New worktree', 'Branch', hint: 'e.g. feat/my-feature');
      if (branch != null && branch.isNotEmpty && await client.createWorktree(ws, branch, on: m)) {
        // It can take minutes: another machine may be on screen by now.
        if (client.machine == m) onShow?.call();
      }
    case 'open':
      final path = await showDialog<String>(
        context: context,
        builder: (dialogContext) => FutureBuilder(
          future: client.worktreesOf(ws, on: m),
          builder: (context, snap) => SimpleDialog(
            title: const Text('Open worktree'),
            children: [
              if (snap.hasError)
                ListTile(title: Text('Could not list worktrees: ${snap.error}'))
              else if (!snap.hasData)
                const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator()))
              else
                for (final c in snap.data!)
                  ListTile(
                    leading: const Icon(Icons.call_split),
                    title: Text(c.branch ?? '(detached)'),
                    subtitle: Text(c.path, maxLines: 1, overflow: TextOverflow.ellipsis),
                    onTap: () => Navigator.pop(dialogContext, c.path),
                  ),
            ],
          ),
        ),
      );
      if (path != null) {
        await client.openWorktree(path, on: m);
        onShow?.call();
      }
    case 'remove':
      // A checkout gone is gone: asked first, with no Undo.
      final changed = await client.hasChanges(ws, on: m);
      if (!context.mounted) return;
      final sure = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text('Remove ${ws.displayName}?'),
          content: Text([
            'Its checkout is deleted and its space closed. Its branch is kept.',
            if (changed != false)
              changed == true
                  ? 'It has uncommitted changes, which are lost for good.'
                  : 'Anything uncommitted in it is lost for good.',
          ].join('\n\n')),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Keep')),
            TextButton(
              style: TextButton.styleFrom(foregroundColor: Theme.of(dialogContext).colorScheme.error),
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('Remove'),
            ),
          ],
        ),
      );
      if (sure == true) await client.removeWorktree(ws, on: m);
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
                  child: Text(message,
                      style: TextStyle(
                          color: scheme.onInverseSurface, fontSize: 14)),
                ),
                TextButton(
                  style: TextButton.styleFrom(
                    foregroundColor: scheme.inversePrimary,
                    visualDensity: VisualDensity.compact,
                  ),
                  onPressed: () => dismiss(true),
                  child: const Text('Undo',
                      style: TextStyle(fontWeight: FontWeight.bold)),
                ),
              ],
            ),
          ),
        ),
      );
      if (above == null) {
        return Align(
          alignment: Alignment.bottomCenter,
          child: Padding(
            padding: EdgeInsets.only(left: 12, right: 12, bottom: bottom),
            // M3's widest snackbar, centred on a tablet.
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 640),
              child: card,
            ),
          ),
        );
      }
      final screenWidth = MediaQuery.sizeOf(ctx).width;
      final maxBarWidth = above.leaderSize?.width ?? screenWidth;
      final width = (maxBarWidth - 24).clamp(0.0, 640.0);
      return Stack(
        children: [
          Positioned(
            left: (screenWidth - width) / 2,
            bottom: bottom,
            width: width,
            child: CompositedTransformFollower(
              link: above,
              targetAnchor: Alignment.topCenter,
              followerAnchor: Alignment.bottomCenter,
              offset: const Offset(0, -8),
              showWhenUnlinked: true,
              child: card,
            ),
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

/// Asks for the name of the chat in [paneId] on [m] and gives it; empty goes back to the agent's summary.
Future<void> renameChatDialog(BuildContext context, HerdrClientService client, String m, String paneId) async {
  final summary = client.snapshotOf(m)?.panes.where((p) => p.id == paneId).firstOrNull?.terminalTitle ?? '';
  final name = await prompt(context, 'Rename chat', 'Name',
      initial: client.chatName(m, paneId), hint: summary.isEmpty ? null : summary);
  if (name != null) await client.renameChat(m, paneId, name.trim());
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
            if (_held) widget.onMenu(e.position);
            _reset();
          },
          onPointerCancel: (_) => _reset(),
          child: GestureDetector(
              onSecondaryTapUp: (d) => widget.onMenu(d.globalPosition),
              child: widget.child),
        ),
      );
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
            child: const Text('Cancel')),
        TextButton(
            onPressed: () => Navigator.pop(dialogContext, controller.text),
            child: const Text('OK')),
      ],
    ),
  );
  return text?.trim();
}

