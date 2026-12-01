import 'dart:async';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:material_color_utilities/material_color_utilities.dart';
import '../../models/session.dart';
import '../../services/herdr_client.dart';

/// The hue of each colour the Herdr app's spaces sidebar gives a space, as it draws them. The phone takes
/// only the hue, in the theme's tones ([WorkspaceList]), so the initial on it stays readable.
/// The machines whose spaces are hidden in the drawer, and the main checkouts (`machine/workspace`) whose
/// worktrees are; static so it outlives the drawer.
final _folded = <String>{};

const _mark = {
  'ansi6': Color(0xFF22A99A),
  'ansi3': Color(0xFFE3814F),
  'ansi4': Color(0xFF5B8DEF),
  'ansi5': Color(0xFF8B7CF6),
  'ansi2': Color(0xFF3FAE6A),
  'ansi1': Color(0xFFD9649A),
};

/// The home screen's drawer, modelled on Herdr's spaces sidebar in M3's navigation drawer: each machine that
/// isn't off under a section header (its icon, name, a dot, green while connected, and a + for a new space
/// while connected), and the connected ones' spaces in the Herdr app's order, each with its coloured initial
/// and under its name its branch ([_gitTail]); a linked worktree is nested under its repo's
/// main checkout. Tap one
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

    final dark = theme.brightness == Brightness.dark;

    // A worktree's row ([tree]) is nested under its repo's: a branch where the initial goes. [drag] is its
    // block's index to long-press and drag it by.
    Widget row(String m, WorkspaceModel ws, {bool tree = false, int? drag, Widget? trailing}) {
      void menu(Offset p) => at(m, () => showWorkspaceContextMenu(context, client, ws, p, onShow: open));
      final isCurrent = showCurrent && m == currentMachine && ws.id == currentWsId;
      final color = client.spaceColorOf(m, ws.id) ?? 'ansi6';
      final hex = color.startsWith('#') ? int.tryParse(color.substring(1), radix: 16) : null;
      // Its hue in the theme's tones, as M3 makes a colour: tone 40 under white in light, 80 under 20 in dark.
      final hue = Hct.fromInt((hex != null ? Color(0xFF000000 | hex) : _mark[color] ?? _mark['ansi6']!).value);
      final palette = TonalPalette.of(hue.hue, hue.chroma.clamp(36, 200).toDouble());
      final git = _gitTail(ws, tree, scheme, selected: isCurrent);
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
            leading: tree
                ? const SizedBox(width: 24, child: Icon(Icons.call_split, size: 18))
                : Container(
                    width: 24,
                    height: 24,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(color: Color(palette.get(dark ? 80 : 40)), shape: BoxShape.circle),
                    child: Text(ws.displayName.characters.firstOrNull?.toUpperCase() ?? '?',
                        style: theme.textTheme.labelMedium?.copyWith(color: Color(palette.get(dark ? 20 : 100)))),
                  ),
            title: Text(ws.displayName, maxLines: 1, overflow: TextOverflow.ellipsis),
            subtitle: git,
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

    // A hide/show arrow (^ shown, v hidden) for what [key] names: a machine's spaces or a repo's worktrees.
    Widget fold(String key, String what, void Function(VoidCallback) setState) => Focus(
          skipTraversal: true,
          child: IconButton(
            tooltip: '${_folded.contains(key) ? 'Show' : 'Hide'} $what',
            visualDensity: VisualDensity.compact,
            color: scheme.outline,
            icon: Icon(_folded.contains(key) ? Icons.expand_more : Icons.expand_less),
            onPressed: () => setState(() {
              if (!_folded.remove(key)) _folded.add(key);
            }),
          ),
        );

    return StatefulBuilder(
        builder: (context, setState) => ListView(
              padding: const EdgeInsets.only(bottom: 16),
              children: [
                for (final m in client.machines)
                  if (!client.isOff(m)) ...[
                    // The machine as a section title, as Flutter's drawer example draws one (title small, 28dp in), with a
                    // dot, green while connected, and while it is a + for a new space and the arrow that hides its spaces,
                    // 36dp from the drawer's edge, over its rows' arrows. A gap above it from the one before.
                    Padding(
                      padding: EdgeInsets.fromLTRB(
                          28, m == client.machines.firstWhere((x) => !client.isOff(x)) ? 4 : 12, 16, 0),
                      child: SizedBox(
                        height: 40,
                        child: Row(
                          children: [
                            Expanded(
                              child: Row(children: [
                                Flexible(
                                  child: Text(client.nameOf(m),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: theme.textTheme.titleSmall?.copyWith(color: scheme.outline)),
                                ),
                                const SizedBox(width: 8),
                                Container(
                                  width: 8,
                                  height: 8,
                                  decoration: BoxDecoration(
                                      shape: BoxShape.circle, color: ready(m) ? Colors.green : scheme.outlineVariant),
                                ),
                              ]),
                            ),
                            if (ready(m))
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
                            if (ready(m)) fold(m, 'spaces', setState),
                          ],
                        ),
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
Widget? _gitTail(WorkspaceModel ws, bool tree, ColorScheme scheme, {bool selected = false}) {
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

/// The workspaces panel, as the home screen's ☰ and the terminal's header open it: the workspaces above,
/// Settings at the foot. [open] runs once one is picked, to show it; [onSettings] opens Settings.
class WorkspacesDrawer extends StatefulWidget {
  final HerdrClientService client;
  final VoidCallback open;
  final VoidCallback onSettings;

  final bool showCurrent;

  const WorkspacesDrawer(
      {super.key, required this.client, required this.open, required this.onSettings, this.showCurrent = true});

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
    final scheme = theme.colorScheme;
    return Drawer(
      child: SafeArea(
        // Its items as M3's navigation drawer draws them, but 48dp (the touch minimum) rather than 56 to fit
        // more spaces, with a second line in it: 12dp in from its sides, a pill when selected, the icon 16dp
        // into it and the label 12dp after, in label large.
        child: ListTileTheme(
          data: ListTileThemeData(
            minTileHeight: 48,
            minVerticalPadding: 4,
            shape: const StadiumBorder(),
            contentPadding: const EdgeInsets.only(left: 16, right: 24),
            horizontalTitleGap: 12,
            minLeadingWidth: 24,
            iconColor: scheme.onSurfaceVariant,
            textColor: scheme.onSurfaceVariant,
            selectedColor: scheme.onSecondaryContainer,
            selectedTileColor: scheme.secondaryContainer,
            titleTextStyle: theme.textTheme.labelLarge,
            subtitleTextStyle: theme.textTheme.bodyMedium,
          ),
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
                  Padding(
                    padding: const EdgeInsets.fromLTRB(28, 16, 16, 10),
                    child: Text('Spaces', style: theme.textTheme.titleLarge),
                  ),
                  Expanded(
                      child: WorkspaceList(client: widget.client, open: widget.open, showCurrent: widget.showCurrent)),
                  Padding(
                    padding: const EdgeInsets.all(12),
                    child: ListTile(
                      leading: const Icon(Icons.settings_outlined),
                      title: const Text('Settings'),
                      onTap: widget.onSettings,
                    ),
                  ),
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
  PopupMenuItem<String> item(String value, IconData icon, String text) =>
      PopupMenuItem(value: value, child: ListTile(leading: Icon(icon), title: Text(text)));
  final picked = await showMenu<String>(
    context: context,
    position: RelativeRect.fromLTRB(at.dx, at.dy, at.dx, at.dy),
    items: [
      item('rename', Icons.edit_outlined, 'Rename'),
      item('close', Icons.close, 'Close'),
      if (ws.git != null) ...[
        item('new', Icons.add, 'New worktree'),
        item('open', Icons.call_split, 'Open worktree'),
      ],
      if (ws.git?.linked == true) item('remove', Icons.delete_outline, 'Remove worktree'),
    ],
  );
  if (picked == null || !context.mounted) return;
  switch (picked) {
    case 'rename':
      // Empty goes back to naming it after its folder.
      final name = await prompt(context, 'Rename workspace', 'Workspace name', initial: ws.name, hint: ws.label);
      if (name != null) await client.renameWorkspace(ws.id, name, on: m);
    case 'close':
      closeWithUndo(context, client, 'Workspace closed', ['$m/${ws.id}'], () => client.deleteWorkspace(ws.id, on: m));
    case 'new':
      final branch = await prompt(context, 'New worktree', 'Branch', hint: 'e.g. feat/my-feature');
      if (branch != null && branch.isNotEmpty && await client.createWorktree(ws, branch)) onShow?.call();
    case 'open':
      final path = await showDialog<String>(
        context: context,
        builder: (dialogContext) => FutureBuilder(
          future: client.worktreesOf(ws),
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
        await client.openWorktree(path);
        onShow?.call();
      }
    case 'remove':
      // A checkout gone is gone: asked first, with no Undo.
      final changed = await client.hasChanges(ws);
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
      if (sure == true) await client.removeWorktree(ws);
  }
}

OverlayEntry? _activeUndoEntry;
Completer<bool>? _activeUndoCompleter;

/// Shows [message] and an Undo action in a snackbar just above the bar whose key is [above] (the message bar),
/// or at the bottom of the screen when there is none, as Gmail's undo bars do, for four seconds or until
/// another replaces it.
Future<bool> _showUndoSnackBar(
    BuildContext context, String message, GlobalKey? above) {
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
      final bar = above?.currentContext?.findRenderObject() as RenderBox?;
      final overlayBox = overlay.context.findRenderObject() as RenderBox?;
      // Without a message bar, keep clear of the keyboard and the system's own bar.
      final systemInset = MediaQuery.paddingOf(ctx).bottom;
      final keyboard = MediaQuery.viewInsetsOf(ctx).bottom;
      var bottom = 16.0 + (keyboard > systemInset ? keyboard : systemInset);
      if (bar != null &&
          bar.attached &&
          overlayBox != null &&
          overlayBox.attached) {
        bottom = overlayBox.size.height -
            bar.localToGlobal(Offset.zero, ancestor: overlayBox).dy +
            8;
      }
      return Align(
        alignment: Alignment.bottomCenter,
        child: Padding(
          padding: EdgeInsets.only(left: 12, right: 12, bottom: bottom),
          // M3's widest snackbar, centred on a tablet.
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640),
            child: TweenAnimationBuilder<double>(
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
            ),
          ),
        ),
      );
    },
  );

  _activeUndoEntry = entry;
  overlay.insert(entry);
  timer = Timer(const Duration(seconds: 4), () => dismiss(false));

  return completer.future;
}

/// Hides what [keys] name (`machine/id` of panes, tabs or workspaces) at once and runs [close] once the
/// snackbar saying [message] goes without Undo, or another replaces it. [above] is the bar it sits over,
/// when the screen has one.
void closeWithUndo(BuildContext context, HerdrClientService client,
    String message, List<String> keys, Future<void> Function() close,
    {GlobalKey? above}) {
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

