import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../changelog.dart';
import '../../models/agent_status.dart';
import '../../models/session.dart';
import '../../services/herdr_client.dart';
import '../widgets/agent_avatar.dart';
import '../widgets/machines.dart';
import '../widgets/new_sheet.dart';
import '../widgets/workspaces.dart';
import 'settings_screen.dart';
import 'terminal_screen.dart';

/// The home screen, like a chat list: every agent on every connected machine, most urgent first and
/// within that most recently changed first. Each row shows, as its terminal's top bar does, the summary
/// the agent's terminal title gives, and under it its workspace, tab and status.
/// Tap one for its terminal; swipe either way for the action Settings gives that side, done on letting go, as
/// in Gmail (by default right marks it read or unread, left closes it). Long-press one, or tap its avatar, to select it, as in
/// Gmail: then taps select more and the top bar pins, mutes or closes them all, and under ⋮ marks them
/// read or unread. Pinned agents (`herdr.pinned`, shared with Herdr) come first, under Pinned.
/// The top bar is Gmail's: Settings is on the right, the search finds agents, workspaces, tabs and machines,
/// a section each. The bottom bar switches between this inbox, Spaces ([WorkspaceList], with each space's agents
/// under it) and Machines ([MachineList]), each with its own button to add one.
class AgentsHomeScreen extends StatefulWidget {
  final HerdrClientService client;

  const AgentsHomeScreen({super.key, required this.client});

  /// How long ago, as Herdr says it: <1m, 7m, 18h, 3d.
  static String ago(DateTime at) {
    final d = DateTime.now().difference(at);
    return d.inMinutes < 1
        ? '<1m'
        : d.inHours < 1
            ? '${d.inMinutes}m'
            : d.inDays < 1
                ? '${d.inHours}h'
                : '${d.inDays}d';
  }

  @override
  State<AgentsHomeScreen> createState() => _AgentsHomeScreenState();
}

sealed class _Detail {}

class _SettingsDetail extends _Detail {}

enum _HomeTab { inbox, spaces, machines }

class _AgentsHomeScreenState extends State<AgentsHomeScreen> {
  HerdrClientService get client => widget.client;

  _HomeTab _tab = _HomeTab.inbox;

  /// The selected agents, as (machine, pane id).
  final _selected = <(String, String)>{};

  /// The agents (`machine/pane_id`) whose helpers are folded away, for the session.
  static final _folded = <String>{};

  /// What's searched for; null while the search is closed.
  String? _query;
  final _search = TextEditingController();
  final _searchFocus = FocusNode();

  /// The detail view shown on the right side in landscape wide mode instead of the terminal.
  _Detail? _detail;

  /// The terminal's own screen, while it's pushed over the agents (on a narrow screen).
  Route<dynamic>? _terminalRoute;
  bool? _wasWide;

  /// Wide enough for the terminal beside the agents, as Material's list-detail layout: a tablet in
  /// landscape, though not a phone in landscape, whose terminal would be left too narrow.
  static bool isWide(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    return size.width >= 840 && size.shortestSide >= 600;
  }

  static bool _isWide(BuildContext context) => isWide(context);

  @override
  void dispose() {
    if (widget.client.onOpenTerminal != null) widget.client.onOpenTerminal = null;
    HardwareKeyboard.instance.removeHandler(_onHardwareKey);
    _search.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  void _closeSearch() {
    _searchFocus.unfocus();
    setState(() {
      _query = null;
      _search.clear();
    });
  }

  @override
  void initState() {
    super.initState();
    widget.client.onOpenTerminal = () {
      if (!mounted) return;
      _openTerminal(context);
    };
    if (widget.client.openTerminalRequested) {
      widget.client.openTerminalRequested = false;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _openTerminal(context);
      });
    }
    HardwareKeyboard.instance.addHandler(_onHardwareKey);
    WidgetsBinding.instance.addPostFrameCallback((_) => _showIntroOrChangelog());
  }

  @override
  void didUpdateWidget(AgentsHomeScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.client != widget.client) {
      oldWidget.client.onOpenTerminal = null;
      widget.client.onOpenTerminal = () {
        if (!mounted) return;
        _openTerminal(context);
      };
    }
  }

  bool _onHardwareKey(KeyEvent event) {
    if (!mounted || ModalRoute.of(context)?.isCurrent != true) return false;
    // On wide screens, the terminal is embedded beside the agents and handles pane/tab shortcuts.
    final wideTerminalActive = _isWide(context) &&
        _detail == null &&
        client.selectedPaneId != null &&
        !client.isDisconnected &&
        (client.snapshot == null || client.selectedPane != null);
    if (wideTerminalActive) return false;

    final isAlt = HardwareKeyboard.instance.isAltPressed;
    final isShift = HardwareKeyboard.instance.isShiftPressed;
    final isCtrl = HardwareKeyboard.instance.isControlPressed;
    if (!isAlt || isCtrl) return false;

    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.keyB) {
      if (event is! KeyUpEvent) {
        _selectTab(_tab == _HomeTab.spaces ? _HomeTab.inbox : _HomeTab.spaces);
      }
      return true;
    }
    if (key == LogicalKeyboardKey.keyM) {
      if (event is! KeyUpEvent) {
        _selectTab(_HomeTab.machines);
      }
      return true;
    }
    if (key == LogicalKeyboardKey.keyG) {
      if (event is! KeyUpEvent) {
        _searchFocus.requestFocus();
        setState(() => _query = _query ?? '');
      }
      return true;
    }
    if (key == LogicalKeyboardKey.keyO || key == LogicalKeyboardKey.keyA) {
      if (event is! KeyUpEvent) {
        client.jumpToAttention();
        if (client.selectedPaneId != null && !_isWide(context)) {
          _openTerminal(context);
        }
      }
      return true;
    }
    if (key == LogicalKeyboardKey.keyW) {
      if (event is! KeyUpEvent) {
        final pane = client.selectedPane;
        if (pane != null) {
          final m = client.machine;
          closeWithUndo(context, client, client.snapshot?.agentOf(pane.id) != null ? 'Agent closed' : 'Pane closed',
              ['$m/${pane.id}'], () => client.closePane(pane.id, m));
        }
      }
      return true;
    }
    if (key == LogicalKeyboardKey.keyH) {
      if (event is! KeyUpEvent) {
        if (_query != null) _closeSearch();
        if (_detail != null) setState(() => _detail = null);
      }
      return true;
    }
    if (key == LogicalKeyboardKey.arrowUp) {
      if (event is! KeyUpEvent) {
        client.stepAgent(-1);
        if (client.selectedPaneId != null && !_isWide(context)) _openTerminal(context);
      }
      return true;
    }
    if (key == LogicalKeyboardKey.arrowDown) {
      if (event is! KeyUpEvent) {
        client.stepAgent(1);
        if (client.selectedPaneId != null && !_isWide(context)) _openTerminal(context);
      }
      return true;
    }
    if (key == LogicalKeyboardKey.arrowLeft) {
      if (event is! KeyUpEvent) {
        if (isShift) {
          client.moveTabPrevious();
        } else {
          client.previousTab();
        }
      }
      return true;
    }
    if (key == LogicalKeyboardKey.arrowRight) {
      if (event is! KeyUpEvent) {
        if (isShift) {
          client.moveTabNext();
        } else {
          client.nextTab();
        }
      }
      return true;
    }
    if (key == LogicalKeyboardKey.keyT || key == LogicalKeyboardKey.keyN) {
      if (event is! KeyUpEvent) {
        final wsId = client.selectedPane?.workspaceId ?? client.snapshot?.workspaces.firstOrNull?.id;
        if (wsId != null) client.createTab(wsId);
      }
      return true;
    }

    final digit = switch (key) {
      LogicalKeyboardKey.digit1 || LogicalKeyboardKey.numpad1 => 1,
      LogicalKeyboardKey.digit2 || LogicalKeyboardKey.numpad2 => 2,
      LogicalKeyboardKey.digit3 || LogicalKeyboardKey.numpad3 => 3,
      LogicalKeyboardKey.digit4 || LogicalKeyboardKey.numpad4 => 4,
      LogicalKeyboardKey.digit5 || LogicalKeyboardKey.numpad5 => 5,
      LogicalKeyboardKey.digit6 || LogicalKeyboardKey.numpad6 => 6,
      LogicalKeyboardKey.digit7 || LogicalKeyboardKey.numpad7 => 7,
      LogicalKeyboardKey.digit8 || LogicalKeyboardKey.numpad8 => 8,
      LogicalKeyboardKey.digit9 || LogicalKeyboardKey.numpad9 => 9,
      _ => null,
    };
    if (digit != null && !isShift) {
      if (event is! KeyUpEvent) client.selectTabAt(digit - 1);
      return true;
    }

    return false;
  }

  /// Welcome on first launch; afterwards, the changelog entries newer than the last one seen.
  Future<void> _showIntroOrChangelog() async {
    final prefs = await SharedPreferences.getInstance();
    final seen = prefs.getString('last_seen_changelog');
    final latest = changelog.first.$1;
    if (seen == latest || !mounted) return;
    await prefs.setString('last_seen_changelog', latest);
    final firstRun = seen == null && client.machines.isEmpty;
    final entries = changelog.takeWhile((e) => e.$1 != seen).toList();
    if (!mounted) return;
    final addMachine = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(firstRun ? 'Welcome to Herdr Mobile' : "What's new"),
        content: SingleChildScrollView(
          child: firstRun
              ? const Text(
                  'Herdr Mobile is a remote control for Herdr, the app for terminals and AI coding agents.\n\n'
                  '1. Install Herdr (or herdr-core) on each computer, and turn SSH on there.\n'
                  '2. Make sure this phone reaches it, e.g. on the same Tailscale network.\n'
                  '3. Add each computer by its SSH target (me@laptop), then copy the login command shown there '
                  'and run it once on that computer (Tailscale SSH needs none).\n\n'
                  'Every agent on every machine is listed here, the ones that need you first. Tap one for its '
                  'terminal. Swipe it right to mark it read, left to close it, and long-press to pick several. '
                  'The workspaces button holds your machines and their spaces. In a terminal, its tabs sit under the top '
                  'bar; type in the box at the bottom, with autocorrect and voice, and pinch to change the font '
                  'size.',
                )
              : ChangelogView(entries),
        ),
        actions: [
          if (firstRun)
            TextButton(onPressed: () => Navigator.pop(context, true), child: const Text('Add a machine'))
          else
            TextButton(onPressed: () => Navigator.pop(context), child: const Text('OK')),
        ],
      ),
    );
    if (addMachine == true && mounted) showMachinePage(context, client);
  }

  void _toggle((String, String) agent) =>
      setState(() => _selected.contains(agent) ? _selected.remove(agent) : _selected.add(agent));

  /// What [action] does to [agent] now: its icon, its label and the deed; null when it does nothing to it
  /// (marking read an agent with no finished turn, or [SwipeAction.none]).
  (IconData, String, VoidCallback)? _actionFor(SwipeAction action, String machine, AgentModel agent) {
    final id = agent.paneId;
    switch (action) {
      case SwipeAction.read:
        return switch (client.isRead(id, machine)) {
          true => (Icons.mark_chat_unread_outlined, 'Mark unread', () => client.setRead(id, false, machine)),
          false => (Icons.mark_chat_read_outlined, 'Mark read', () => client.setRead(id, true, machine)),
          null => null,
        };
      case SwipeAction.pin:
        final on = client.isPinned(id, machine);
        return (on ? Icons.push_pin : Icons.push_pin_outlined, on ? 'Unpin' : 'Pin', () => client.setPinned(id, !on, machine));
      case SwipeAction.mute:
        final on = client.isMuted(id, machine);
        return (
          on ? Icons.notifications_outlined : Icons.notifications_off_outlined,
          on ? 'Unmute' : 'Mute',
          () => client.setMuted(id, !on, machine)
        );
      case SwipeAction.close:
        return (Icons.close, 'Close', () => _close([(machine, id)]));
      case SwipeAction.none:
        return null;
    }
  }

  /// Desktop right-click on an agent row: every action as a menu, plus open/select.
  Future<void> _agentMenu(TapUpDetails details, String machine, AgentModel agent) async {
    final key = (machine, agent.paneId);
    final at = details.globalPosition;
    final actions = [
      for (final a in [SwipeAction.pin, SwipeAction.mute, SwipeAction.read])
        if (_actionFor(a, machine, agent) case final action?) action,
    ];
    final picked = await showMenu<Object>(
      context: context,
      position: RelativeRect.fromLTRB(at.dx, at.dy, at.dx, at.dy),
      items: [
        const PopupMenuItem(
            value: 'open', child: ListTile(leading: Icon(Icons.terminal), title: Text('Open terminal'))),
        const PopupMenuItem(
            value: 'rename', child: ListTile(leading: Icon(Icons.edit_outlined), title: Text('Rename'))),
        for (final (icon, label, run) in actions)
          PopupMenuItem(value: run, child: ListTile(leading: Icon(icon), title: Text(label))),
        PopupMenuItem(
            value: 'select',
            child: ListTile(
                leading: Icon(_selected.contains(key) ? Icons.check_box_outline_blank : Icons.check_box_outlined),
                title: Text(_selected.contains(key) ? 'Deselect' : 'Select'))),
        PopupMenuItem(
          value: 'close',
          child: ListTile(
            leading: Icon(Icons.close, color: Theme.of(context).colorScheme.error),
            title: Text('Close', style: TextStyle(color: Theme.of(context).colorScheme.error)),
          ),
        ),
      ],
    );
    if (!mounted) return;
    switch (picked) {
      case 'open':
        if (_selected.isEmpty) {
          _openAgent(context, machine, agent.paneId);
        } else {
          _toggle(key);
          _openAgent(context, machine, agent.paneId);
        }
      case final VoidCallback run:
        run();
      case 'select':
        _toggle(key);
      case 'rename':
        renameAgentDialog(context, client, machine, agent.paneId);
      case 'close':
        _close([key]);
    }
  }

  /// Mutes them all, or unmutes them when all already are.
  void _muteSelected() {
    final on = _selected.any((a) => !client.isMuted(a.$2, a.$1));
    for (final (m, id) in _selected) {
      client.setMuted(id, on, m);
    }
    setState(_selected.clear);
  }

  /// Pins them all, or unpins them when all already are.
  void _pinSelected() {
    final on = _selected.any((a) => !client.isPinned(a.$2, a.$1));
    for (final (m, id) in _selected) {
      client.setPinned(id, on, m);
    }
    setState(_selected.clear);
  }

  /// Marks those of them that can be read, or unread.
  void _readSelected(bool read) {
    for (final (m, id) in _selected) {
      if (client.isRead(id, m) == !read) client.setRead(id, read, m);
    }
    setState(_selected.clear);
  }

  /// Closes [agents] once a SnackBar ("Agent closed") ends without Undo, or another replaces it. One at a
  /// time, so each close sees the snapshot after the last and keeps their workspace alive.
  void _close(List<(String, String)> agents) {
    if (agents.isEmpty) return;
    setState(_selected.clear);
    closeWithUndo(context, client, agents.length == 1 ? 'Agent closed' : 'Agents closed',
        [for (final (m, id) in agents) '$m/$id'], () async {
      for (final (m, id) in agents) {
        await client.closePane(id, m);
      }
    });
  }

  void _selectTab(_HomeTab next) {
    if (_query != null) _closeSearch();
    setState(() => _tab = next);
    // What each shows changes outside the app: opened, it asks again.
    if (next == _HomeTab.spaces) client.refreshGit();
    if (next == _HomeTab.machines) client.discoverMachines();
  }

  /// Starts a terminal or an agent ([startNew]) and opens it.
  Future<void> _new() async {
    if (await startNew(context, client) && mounted) _openTerminal(context);
  }

  void _openSettings(BuildContext context) {
    if (_isWide(context)) {
      setState(() => _detail = _SettingsDetail());
      return;
    }
    Navigator.push(context, MaterialPageRoute(builder: (_) => SettingsScreen(client: client)));
  }

  /// Pushes the selected pane's terminal; on a wide screen it's already beside the agents.
  Future<void> _openTerminal(BuildContext context) async {
    if (_isWide(context)) {
      setState(() => _detail = null);
      return;
    }
    final existingRoute = _terminalRoute;
    if (existingRoute != null && existingRoute.isActive) {
      if (!existingRoute.isCurrent) {
        Navigator.popUntil(context, (r) => r == existingRoute);
      }
      return;
    }
    if (Navigator.canPop(context)) {
      Navigator.popUntil(context, (r) => r.isFirst);
    }
    final route = _terminalRoute = MaterialPageRoute(builder: (_) => TerminalScreen(client: client));
    final action = await Navigator.push(context, route);
    if (_terminalRoute == route) _terminalRoute = null;
    if (mounted) {
      setState(() {});
      if (action == 'search') {
        _searchFocus.requestFocus();
        setState(() => _query = _query ?? '');
      } else if (action == 'machines') {
        _selectTab(_HomeTab.machines);
      } else if (action == 'spaces') {
        _selectTab(_HomeTab.spaces);
      }
    }
  }

  /// Turning wide (rotated, or the window resized), the terminal's own screen moves beside the agents;
  /// turning narrow, the terminal beside them gets its own screen back.
  void _onWidthChange(bool wide, bool showing) {
    final was = _wasWide;
    _wasWide = wide;
    if (was == null || was == wide) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final route = _terminalRoute;
      if (wide && route != null && route.isActive) {
        Navigator.popUntil(context, (r) => r == route);
        Navigator.pop(context);
      } else if (!wide) {
        if (_detail != null) {
          final d = _detail;
          _detail = null;
          if (d is _SettingsDetail) {
            Navigator.push(context, MaterialPageRoute(builder: (_) => SettingsScreen(client: client)));
          }
        } else if (showing && ModalRoute.of(context)?.isCurrent == true) {
          _openTerminal(context);
        }
      }
    });
  }

  void _openAgent(BuildContext context, String machine, String paneId) {
    if (client.machine != machine) client.switchMachine(machine);
    client.selectPane(paneId);
    _openTerminal(context);
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: client,
      builder: (context, _) {
        final machines = client.machines;
        final on = machines.where((m) => !client.isHidden(m)).toList();
        final connected = on.where(client.isConnected).toList();
        final tree = client.agentTree();
        final rows = [for (final n in tree) n.row];
        // The tree's rows on show, by index: a folded agent's helpers (the rows deeper than it, up to the
        // next that isn't) are left out, its fold row standing for them.
        final visible = <int>[];
        int? hideBelow;
        for (final (i, n) in tree.indexed) {
          if (hideBelow != null && n.depth > hideBelow) continue;
          hideBelow = _folded.contains('${n.row.$1}/${n.row.$3.paneId}') ? n.depth : null;
          visible.add(i);
        }
        // Agents that have gone drop out of the selection.
        _selected.retainWhere((a) => rows.any((r) => r.$1 == a.$1 && r.$3.paneId == a.$2));
        final selecting = _selected.isNotEmpty;
        final allMuted = _selected.every((a) => client.isMuted(a.$2, a.$1));
        final allPinned = _selected.every((a) => client.isPinned(a.$2, a.$1));
        final anyUnread = _selected.any((a) => client.isRead(a.$2, a.$1) == false);
        final anyRead = _selected.any((a) => client.isRead(a.$2, a.$1) == true);

        // Each word must be somewhere in what a result shows or is known by.
        final searching = _query != null;
        final words = (_query ?? '').toLowerCase().split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
        bool hit(Iterable<String?> fields) {
          final text = fields.whereType<String>().join(' ').toLowerCase();
          return words.every(text.contains);
        }

        final agentHits = [
          for (final r in rows)
            if (hit([
              r.$4?.terminalTitle,
              r.$3.name,
              client.agentLabel(r.$1, r.$3.paneId),
              client.nameOf(r.$1),
              if (r.$4 != null) r.$2.placeOf(r.$4!),
              AgentStatus.fromString(r.$3.status).label,
              if (TerminalScreen.hasDraft(r.$3.paneId, r.$1)) 'Draft',
            ]))
              r
        ];
        final workspaceHits = <(String, SessionSnapshot, WorkspaceModel)>[];
        final tabHits = <(String, SessionSnapshot, TabModel)>[];
        final machineHits = <String>[];
        if (words.isNotEmpty) {
          for (final m in on) {
            final s = client.snapshotOf(m);
            if (s == null) continue;
            for (final ws in s.workspaces) {
              if (hit([
                ws.displayName,
                client.nameOf(m),
                AgentStatus.fromString(ws.agentStatus).label
              ])) {
                workspaceHits.add((m, s, ws));
              }
            }
            for (final t in s.tabs) {
              if (hit([
                t.displayName,
                s.workspaces.where((w) => w.id == t.workspaceId).firstOrNull?.displayName,
                client.nameOf(m),
              ])) {
                tabHits.add((m, s, t));
              }
            }
          }
          machineHits.addAll(machines.where((m) => hit([
                client.nameOf(m),
                m,
                if (HerdrClientService.parentOf(m) case final parent?) client.nameOf(parent),
                machineStatus(client, m),
              ])));
        }
        final shown = searching ? agentHits : rows;

        // On a wide screen the selected pane's terminal is beside the list, while there's one to show.
        final wide = _isWide(context);
        final paneId = client.selectedPaneId;
        final showing = paneId != null &&
            !client.isDisconnected &&
            machines.contains(client.machine) &&
            (client.snapshot == null || client.selectedPane != null || client.isStarting(client.machine, paneId));
        _onWidthChange(wide, showing);

        final PreferredSizeWidget bar = selecting
            ? AppBar(
                // The list isn't content scrolling under the bar: keep the bar's colour, the
                // same as the agents' background, instead of M3's scrolled-under surfaceContainer.
                notificationPredicate: (_) => false,
                leading: IconButton(
                  tooltip: 'Clear selection',
                  icon: const Icon(Icons.arrow_back),
                  onPressed: () => setState(_selected.clear),
                ),
                title: Text('${_selected.length}'),
                // The most used as icons, the rest under ⋮, as Gmail's and Messages' selection bars.
                actions: [
                  if (_selected.length == 1)
                    IconButton(
                      tooltip: 'Rename',
                      icon: const Icon(Icons.edit_outlined),
                      onPressed: () {
                        final (m, id) = _selected.first;
                        setState(_selected.clear);
                        renameAgentDialog(context, client, m, id);
                      },
                    ),
                  IconButton(
                    tooltip: allPinned ? 'Unpin' : 'Pin',
                    icon: Icon(allPinned ? Icons.push_pin : Icons.push_pin_outlined),
                    onPressed: _pinSelected,
                  ),
                  IconButton(
                    tooltip: allMuted ? 'Unmute' : 'Mute',
                    icon: Icon(allMuted ? Icons.notifications_outlined : Icons.notifications_off_outlined),
                    onPressed: _muteSelected,
                  ),
                  IconButton(
                    tooltip: 'Close',
                    icon: const Icon(Icons.close),
                    onPressed: () => _close(_selected.toList()),
                  ),
                  PopupMenuButton<VoidCallback>(
                    tooltip: 'More',
                    onSelected: (run) => run(),
                    itemBuilder: (_) => [
                      if (anyUnread) PopupMenuItem(value: () => _readSelected(true), child: const Text('Mark read')),
                      if (anyRead) PopupMenuItem(value: () => _readSelected(false), child: const Text('Mark unread')),
                      PopupMenuItem(
                        value: () => setState(() => _selected.addAll([for (final r in shown) (r.$1, r.$3.paneId)])),
                        child: const Text('Select all'),
                      ),
                    ],
                  ),
                ],
              )
            // The search bar spans the top bar, with Back while searching.
            : AppBar(
                // The same, so the bar keeps the agents' background however far the list is scrolled.
                notificationPredicate: (_) => false,
                automaticallyImplyLeading: false,
                leadingWidth: 56,
                leading: searching ? BackButton(onPressed: _closeSearch) : null,
                titleSpacing: searching ? 0 : 16,
                actions: [
                  if (_tab == _HomeTab.machines && !searching && canReorderMachines(client))
                    IconButton(
                      tooltip: 'Reorder machines',
                      icon: const Icon(Icons.swap_vert),
                      onPressed: () => showReorderMachinesDialog(context, client),
                    ),
                  SizedBox(
                    width: 56,
                    child: IconButton(
                      tooltip: 'Settings',
                      icon: const Icon(Icons.settings_outlined),
                      onPressed: () => _openSettings(context),
                    ),
                  ),
                ],
                // A pill with its text centred, which M3's SearchBar can't do: the search icon on the left
                // and as wide a slot on the right, for the clear button.
                title: Container(
                  height: 48,
                  decoration: ShapeDecoration(
                    color: Theme.of(context).colorScheme.surfaceContainerHigh,
                    shape: const StadiumBorder(),
                  ),
                  child: Row(
                    children: [
                      SizedBox(
                        width: 48,
                        child: Icon(Icons.search, color: Theme.of(context).colorScheme.onSurfaceVariant),
                      ),
                      Expanded(
                        child: TextField(
                          controller: _search,
                          focusNode: _searchFocus,
                          textAlign: TextAlign.center,
                          decoration: InputDecoration.collapsed(
                            // "Connecting…", like WhatsApp's title while it has no connection.
                            hintText: connected.isEmpty && on.isNotEmpty
                                ? 'Connecting…'
                                : 'Search',
                          ),
                          onTap: () => setState(() => _query ??= ''),
                          onChanged: (q) => setState(() => _query = q),
                        ),
                      ),
                      SizedBox(
                        width: 48,
                        child: _query?.isNotEmpty ?? false
                            ? IconButton(
                                tooltip: 'Clear',
                                icon: const Icon(Icons.close),
                                onPressed: () => setState(() {
                                  _search.clear();
                                  _query = '';
                                }),
                              )
                            : null,
                      ),
                    ],
                  ),
                ),
              );
        final showMachine = machines.length > 1;
        final noMachines = _empty(
          context,
          Icons.desktop_windows_outlined,
          'No machines',
          'Add a computer running Herdr, by its SSH target, to see its agents.',
          FilledButton.icon(
            onPressed: () => showMachinePage(context, client),
            icon: const Icon(Icons.add),
            label: const Text('Add a machine'),
          ),
        );
        Widget toMachines() =>
            FilledButton.tonal(onPressed: () => _selectTab(_HomeTab.machines), child: const Text('Machines'));
        Widget allOff() =>
            _empty(context, Icons.link_off, 'All machines are off', 'Switch one on to see its agents.', toMachines());
        // While none is connected: why, or that they're on their way.
        Widget unreached() =>
            switch ([for (final m in on) if (client.errorOf(m) case final e?) '${client.nameOf(m)}: $e']) {
              [] => const Center(child: CircularProgressIndicator()),
              final errors => _empty(
                  context,
                  Icons.cloud_off,
                  "Can't reach your machines",
                  errors.join('\n'),
                  Wrap(spacing: 8, children: [
                    FilledButton(
                      onPressed: () => on.where((m) => !client.isConnected(m)).forEach(client.redial),
                      child: const Text('Retry'),
                    ),
                    toMachines(),
                  ])),
            };
        final Widget rowsOrWhy = searching
            ? _results(context, words.isEmpty, agentHits, workspaceHits, tabHits, machineHits, showMachine)
            : machines.isEmpty
                ? noMachines
                : on.isEmpty
                    ? allOff()
                    : rows.isEmpty && connected.isEmpty
                        ? unreached()
                        : rows.isEmpty
                            ? _empty(
                                context,
                                Icons.smart_toy_outlined,
                                'No agents',
                                connected.isEmpty ? 'Agents started in herdr show up here.' : 'Start one with New.',
                                null)
                            // Herdr's sections: each status a title in its colour with its count, no lines.
                            : ListView(
                                // Clear of the bottom-right button, over its foot.
                                padding: const EdgeInsets.only(bottom: 88),
                                children: [
                                  if (client.fileSkillOffer case final m? when !selecting)
                                    _fileSkillCard(context, m),
                                  for (final (j, i) in visible.indexed) ...[
                                    if (j == 0 || tree[visible[j - 1]].section != tree[i].section)
                                      _sectionTitle(context, _section(tree[i].section),
                                          tree.where((x) => x.section == tree[i].section).length),
                                    ..._treeRow(context, tree, i, showMachine),
                                  ],
                                ],
                              );

        final blockedCount =
            rows.where((r) => AgentStatus.fromString(r.$3.status) == AgentStatus.blocked).length;
        final showNav = !selecting && !searching;
        // Each space's agents under it, with their helpers.
        final bySpace = <(String, String), List<int>>{};
        (String, String)? space;
        for (final i in visible) {
          final n = tree[i];
          if (n.depth == 0) space = (n.row.$1, n.row.$4?.workspaceId ?? '');
          if (space != null) (bySpace[space] ??= []).add(i);
        }
        final spacesView = machines.isEmpty
            ? noMachines
            : on.isEmpty
            ? allOff()
            : !on.any((m) => WorkspaceList.shows(client, m))
            ? unreached()
            : ListTileTheme(
                data: spaceTiles(Theme.of(context)),
                child: WorkspaceList(
                  client: client,
                  showCurrent: wide && _detail == null && showing,
                  agentsOf: (m, id) => [
                    for (final i in bySpace[(m, id)] ?? const <int>[])
                      ..._treeRow(context, tree, i, showMachine, underSpace: true),
                  ],
                  open: () => _openTerminal(context),
                ),
              );
        final list = searching
            ? rowsOrWhy
            : switch (_tab) {
                _HomeTab.inbox => rowsOrWhy,
                _HomeTab.spaces => spacesView,
                _HomeTab.machines => machines.isEmpty
                    ? noMachines
                    : ListView(
                        padding: const EdgeInsets.only(bottom: 88),
                        children: [MachineList(client: client, only: machines)],
                      ),
              };
        // Every machine that's on at a glance: green connected, the error colour when one can't be reached,
        // grey while connecting or all off.
        final scheme = Theme.of(context).colorScheme;
        Widget machinesIcon(IconData icon) => Badge(
              smallSize: 10,
              isLabelVisible: machines.isNotEmpty,
              backgroundColor: on.isEmpty
                  ? scheme.outline
                  : on.any((m) => client.errorOf(m) != null)
                      ? scheme.error
                      : connected.length == on.length
                          ? Colors.green
                          : scheme.outline,
              child: Icon(icon),
            );
        final navBar = showNav
            ? NavigationBar(
                selectedIndex: _tab.index,
                onDestinationSelected: (i) => _selectTab(_HomeTab.values[i]),
                destinations: [
                  NavigationDestination(
                    icon: Badge.count(
                      count: blockedCount,
                      isLabelVisible: blockedCount > 0,
                      child: const Icon(Icons.inbox_outlined),
                    ),
                    selectedIcon: Badge.count(
                      count: blockedCount,
                      isLabelVisible: blockedCount > 0,
                      child: const Icon(Icons.inbox),
                    ),
                    label: 'Inbox',
                  ),
                  const NavigationDestination(
                    icon: Icon(Icons.workspaces_outlined),
                    selectedIcon: Icon(Icons.workspaces),
                    label: 'Spaces',
                  ),
                  NavigationDestination(
                    icon: machinesIcon(Icons.desktop_windows_outlined),
                    selectedIcon: machinesIcon(Icons.desktop_windows),
                    label: 'Machines',
                  ),
                ],
              )
            : null;
        Widget button(String label, VoidCallback run) => FloatingActionButton.extended(
              heroTag: null,
              tooltip: label,
              onPressed: run,
              icon: const Icon(Icons.add),
              label: Text(label),
            );
        final fab = !showNav || (_tab != _HomeTab.machines && connected.isEmpty)
            ? null
            : switch (_tab) {
                _HomeTab.inbox => button('New', _new),
                _HomeTab.spaces => button('New space', () => newSpace(context, client)),
                _HomeTab.machines =>
                  machines.isEmpty ? null : button('Add machine', () => showMachinePage(context, client)),
              };

        final Widget scaffold = PopScope(
          // Back leaves the selection first, then the search, then the detail view, then goes to the inbox.
          canPop: !selecting && !searching && _detail == null && _tab == _HomeTab.inbox,
          onPopInvokedWithResult: (didPop, _) {
            if (didPop) return;
            if (selecting) return setState(_selected.clear);
            if (searching) return _closeSearch();
            if (_detail != null) return setState(() => _detail = null);
            if (_tab != _HomeTab.inbox) return _selectTab(_HomeTab.inbox);
          },
          child: Scaffold(
              floatingActionButton: wide ? null : fab,
              bottomNavigationBar: wide ? null : navBar,
              appBar: wide ? null : bar,
              body: wide
                  ? Row(
                      children: [
                        SizedBox(
                          width: 360,
                          child: Column(children: [
                            bar,
                            Expanded(
                              child: Stack(children: [
                                Positioned.fill(child: list),
                                if (fab != null) Positioned(right: 16, bottom: 16, child: fab),
                              ]),
                            ),
                            if (navBar != null) navBar,
                          ]),
                        ),
                        const VerticalDivider(width: 1),
                        Expanded(
                          child: switch (_detail) {
                            _SettingsDetail() => SettingsScreen(
                                client: client,
                                onClose: () => setState(() => _detail = null),
                              ),
                            null => showing
                                ? TerminalScreen(
                                    client: client,
                                    embedded: true,
                                    onOpenSpaces: () => _selectTab(_HomeTab.spaces),
                                    onOpenMachines: () => _selectTab(_HomeTab.machines),
                                    onOpenSearch: () {
                                      _searchFocus.requestFocus();
                                      setState(() => _query = _query ?? '');
                                    },
                                  )
                                : _empty(
                                        context, Icons.terminal, 'No agent open', 'Pick one to see its terminal.', null),
                          },
                        ),
                      ],
                    )
                  : list,
            ),
          );

        return scaffold;
      },
    );
  }

  /// The search's results, a section each, in the order they're likeliest wanted.
  Widget _results(
    BuildContext context,
    bool blank,
    List<(String, SessionSnapshot, AgentModel, PaneModel?)> agents,
    List<(String, SessionSnapshot, WorkspaceModel)> workspaces,
    List<(String, SessionSnapshot, TabModel)> tabs,
    List<String> machines,
    bool showMachine,
  ) {
    final theme = Theme.of(context);
    if (blank) return const SizedBox.shrink();
    if (agents.isEmpty && workspaces.isEmpty && tabs.isEmpty && machines.isEmpty) {
      return _empty(context, Icons.search_off, 'No results', 'Nothing matches "${_query!.trim()}".', null);
    }
    Widget header(String text) => Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
          child: Text(text, style: theme.textTheme.titleSmall?.copyWith(color: theme.colorScheme.primary)),
        );
    // Requests and the terminal go to the active machine, so a result switches to its own first.
    void open(String m, VoidCallback select) {
      if (client.machine != m) client.switchMachine(m);
      select();
      _openTerminal(context);
    }

    String sub(String m, Iterable<String?> parts) =>
        [...parts.whereType<String>(), if (showMachine) client.nameOf(m)].where((p) => p.isNotEmpty).join(' · ');
    return ListView(
        padding: const EdgeInsets.only(bottom: 16),
        children: [
        if (agents.isNotEmpty) ...[
          header('Agents'),
          for (final r in agents) _tile(context, r, showMachine),
        ],
        if (workspaces.isNotEmpty) ...[
          header('Workspaces'),
          for (final (m, s, ws) in workspaces)
            // Held and lifted (or right-clicked), its menu, as in Spaces.
            HoldMenu(
              onMenu: (at) {
                if (client.machine != m) client.switchMachine(m);
                showWorkspaceContextMenu(context, client, ws, at, onShow: () => _openTerminal(context));
              },
              child: ListTile(
                leading: StatusDot(ws.agentStatus, size: 10),
                minLeadingWidth: 10,
                title: Text(
                  s.titleOf(ws),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: sub(m, []).isEmpty ? null : Text(sub(m, []), maxLines: 1, overflow: TextOverflow.ellipsis),
                onTap: () => open(m, () => client.selectWorkspace(ws.id)),
              ),
            ),
        ],
        if (tabs.isNotEmpty) ...[
          header('Tabs'),
          for (final (m, s, t) in tabs)
            ListTile(
              leading: StatusDot(t.agentStatus, size: 10),
              minLeadingWidth: 10,
              title: Text(t.displayName, maxLines: 1, overflow: TextOverflow.ellipsis),
              subtitle: Text(sub(m, [s.workspaces.where((w) => w.id == t.workspaceId).firstOrNull?.displayName]),
                  maxLines: 1, overflow: TextOverflow.ellipsis),
              onTap: () => open(m, () => client.selectTab(t.id)),
            ),
        ],
        if (machines.isNotEmpty) ...[
          header('Machines'),
          MachineList(client: client, only: machines),
        ],
      ],
    );
  }

  /// The row of [tree]'s agent [i], then the one that folds its helpers away; in Spaces ([underSpace]) its space's
  /// line is over it, so it's a dense one, a step in.
  List<Widget> _treeRow(BuildContext context,
      List<({(String, SessionSnapshot, AgentModel, PaneModel?) row, int depth, String section})> tree, int i,
      bool showMachine, {bool underSpace = false}) {
    final (row, depth) = (tree[i].row, tree[i].depth + (underSpace ? 1 : 0));
    final helpers = tree.skip(i + 1).takeWhile((x) => x.depth > tree[i].depth).toList();
    return [
      _tile(context, row, showMachine, depth: depth),
      if (helpers.isNotEmpty) _foldRow(context, '${row.$1}/${row.$3.paneId}', helpers, depth + 1),
    ];
  }

  /// An agent's row; a sub-agent's ([depth] > 0) is a dense one under its agent's, indented a step each
  /// level, with only its summary (its place is its agent's) and its status mark on its one line.
  Widget _tile(BuildContext context, (String, SessionSnapshot, AgentModel, PaneModel?) row, bool showMachine,
      {int depth = 0}) {
    final (machine, snapshot, agent, pane) = row;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final status = AgentStatus.fromString(agent.status);
    // Bold while it needs you or is done unseen, like an unread chat.
    final unread = status == AgentStatus.blocked || status == AgentStatus.done;
    final hasDraft = TerminalScreen.hasDraft(agent.paneId, machine);
    final muted = client.isMuted(agent.paneId, machine);
    final at = client.changedAt(agent.paneId, machine);
    final key = (machine, agent.paneId);
    final offline = !client.isConnected(machine);
    final mark = _mark(context, machine, agent.status);
    final selected = _selected.contains(key);
    // As a chat: where it is in the name's place, and the summary its terminal shows as the last message.
    final place = pane != null ? snapshot.placeOf(pane) : '';
    // The name a person gave it, after its place; on a dense row, with no place, before its summary.
    final label = client.agentLabel(machine, agent.paneId);
    // Its project's icon goes before the space's name, as in the terminal's top bar.
    final space = pane == null ? null : snapshot.workspaces.where((w) => w.id == pane.workspaceId).firstOrNull;
    final summary = pane?.terminalTitle ?? '';
    // A file it sent leads the second line until it's seen in the chat or dismissed.
    final file = client.deliveriesOf(machine, agent.paneId).where((d) => d.paneId == agent.paneId && !client.isFileSeen(d)).lastOrNull;
    final dim = TextStyle(color: scheme.outline);
    final current = _isWide(context) && client.machine == machine && client.selectedPaneId == agent.paneId;
    final tileColor = selected ? scheme.secondaryContainer : scheme.surface;

    Widget descText(bool dimmed) => file != null
        ? Text.rich(
            TextSpan(children: [
              WidgetSpan(
                alignment: PlaceholderAlignment.middle,
                child: Icon(Icons.attach_file, size: 14, color: dimmed ? scheme.onSurfaceVariant : null),
              ),
              TextSpan(
                text: file.name,
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              if (summary.isNotEmpty) TextSpan(text: ' · $summary'),
            ]),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: dimmed ? scheme.onSurfaceVariant : null,
              fontWeight: !dimmed && unread ? FontWeight.bold : null,
            ),
          )
        : Text(
            summary.isEmpty ? agent.name : summary,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: dimmed ? scheme.onSurfaceVariant : null,
              fontWeight: !dimmed && unread ? FontWeight.bold : null,
            ),
          );

    Widget placeText(bool dimmed) => Text.rich(
          TextSpan(children: [
            TextSpan(text: place.isEmpty ? agent.name : place),
            if (label.isNotEmpty) TextSpan(text: ' · $label'),
            if (showMachine) TextSpan(text: ' · ${client.nameOf(machine)}', style: dim),
          ]),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: dimmed ? scheme.onSurfaceVariant : null,
            fontWeight: !dimmed && unread ? FontWeight.bold : null,
          ),
        );

    // The action Settings gives a side, on the colour it shows once letting go would do it.
    _RowSwipe? swipe(SwipeAction action) {
      final (icon, label, run) = _actionFor(action, machine, agent) ?? (null, null, null);
      if (icon == null || label == null || run == null) return null;
      final close = action == SwipeAction.close;
      return (
        icon: icon,
        label: label,
        run: run,
        leaves: close,
        color: close ? scheme.error : scheme.primary,
        onColor: close ? scheme.onError : scheme.onPrimary,
      );
    }

    return _SwipeRow(
      key: ValueKey('$machine/${agent.paneId}'),
      enabled: _selected.isEmpty,
      tileColor: tileColor,
      right: swipe(client.swipeRight),
      left: swipe(client.swipeLeft),
      child: GestureDetector(
        onSecondaryTapUp: (d) => _agentMenu(d, machine, agent),
        child: Opacity(
          opacity: offline ? 0.6 : 1,
          child: depth > 0
            ? ListTile(
                dense: true,
                selected: current,
                selectedTileColor: scheme.secondaryContainer,
                selectedColor: scheme.onSecondaryContainer,
                tileColor: tileColor,
                contentPadding: EdgeInsetsDirectional.only(start: 16.0 + 32 * depth, end: 24),
                leading: GestureDetector(
                  onTap: () => _toggle(key),
                  child: selected
                      ? CircleAvatar(
                          radius: 12, backgroundColor: scheme.primary, child: Icon(Icons.check, size: 16, color: scheme.onPrimary))
                      : SizedBox.square(dimension: 24, child: Center(child: AgentIcon(name: agent.name, size: 18))),
                ),
                minLeadingWidth: 24,
                title: Row(
                  children: [
                    Expanded(
                      child: Text([if (label.isNotEmpty) label, if (summary.isNotEmpty) summary else if (label.isEmpty) agent.name].join(' · '),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontWeight: unread ? FontWeight.bold : null)),
                    ),
                    if (muted) ...[
                      const SizedBox(width: 4),
                      Icon(Icons.notifications_off_outlined, size: 16, color: scheme.outline),
                    ],
                    if (at != null) ...[
                      const SizedBox(width: 8),
                      Text(AgentsHomeScreen.ago(at), style: theme.textTheme.labelMedium?.copyWith(color: scheme.onSurfaceVariant)),
                    ],
                    const SizedBox(width: 8),
                    mark,
                  ],
                ),
                onTap: () => _selected.isEmpty ? _openAgent(context, machine, agent.paneId) : _toggle(key),
                onLongPress: () => _toggle(key),
              )
            : ListTile(
        // On a wide screen, the agent whose terminal is beside the list is marked, as Spaces marks its space.
        selected: current,
        selectedTileColor: scheme.secondaryContainer,
        selectedColor: scheme.onSecondaryContainer,
        tileColor: tileColor,
        minVerticalPadding: 14,
        leading: GestureDetector(
          onTap: () => _toggle(key),
          child: selected
              ? CircleAvatar(
                  radius: 20,
                  backgroundColor: scheme.primary,
                  child: Icon(Icons.check, color: scheme.onPrimary),
                )
              // The bare logo, in the check's 40dp so selecting doesn't move the row.
              : SizedBox.square(dimension: 40, child: Center(child: AgentIcon(name: agent.name, size: 28))),
        ),
        // Both lines in one Column so ListTile centers the leading icon against the text block rather than
        // offsetting title/subtitle to fixed baselines.
        title: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // The description on line 1, dimmed space/machine (with icon) on line 2.
            Row(
              children: [
                Expanded(child: descText(false)),
                if (at != null) ...[
                  const SizedBox(width: 8),
                  Text(AgentsHomeScreen.ago(at), style: theme.textTheme.labelMedium?.copyWith(color: scheme.onSurfaceVariant)),
                ],
              ],
            ),
            DefaultTextStyle.merge(
              style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
              child: Row(
                children: [
                  if (space != null) ...[
                    ExcludeSemantics(child: ProjectIcon(name: space.git?.name ?? place, icon: space.icon, size: 14)),
                    const SizedBox(width: 6),
                  ],
                  Expanded(child: placeText(true)),
                  if (muted) ...[
                    const SizedBox(width: 4),
                    Icon(Icons.notifications_off_outlined, size: 16, color: scheme.outline),
                  ],
                  if (agent.pinned) ...[
                    const SizedBox(width: 4),
                    Icon(Icons.push_pin, size: 16, color: scheme.outline),
                  ],
                  if (hasDraft) ...[
                    const SizedBox(width: 4),
                    Text('Draft',
                        style: theme.textTheme.labelMedium
                            ?.copyWith(color: AgentStatus.readable(context, AgentStatus.draftColor), fontWeight: FontWeight.w600)),
                  ],
                  const SizedBox(width: 8),
                  mark,
                ],
              ),
            ),
          ],
        ),
        onTap: () => _selected.isEmpty ? _openAgent(context, machine, agent.paneId) : _toggle(key),
        onLongPress: () => _toggle(key),
        ),
        ),
      ),
    );
  }

  /// How an agent on [machine] is. Out of reach, that isn't known: its row, with what the phone had, is dimmed.
  Widget _mark(BuildContext context, String machine, String? status) => client.isConnected(machine)
      ? StatusGlyph(status)
      : Icon(Icons.cloud_off, size: 16, color: Theme.of(context).colorScheme.outline, semanticLabel: 'Offline');

  /// The row between an agent and its [helpers], at their [depth]: how many, and a tap folds them away or
  /// back. Folded, it carries the most urgent one's status mark, so a helper that needs you still shows.
  Widget _foldRow(BuildContext context, String key, List<({(String, SessionSnapshot, AgentModel, PaneModel?) row, int depth, String section})> helpers, int depth) {
    final scheme = Theme.of(context).colorScheme;
    final folded = _folded.contains(key);
    int rank(String s) => switch (HerdrClientService.sections.indexOf(s)) { -1 => 99, final i => i };
    final urgent = helpers.map((h) => h.row.$3.status).reduce((a, b) => rank(a) <= rank(b) ? a : b);
    return InkWell(
      onTap: () => setState(() => folded ? _folded.remove(key) : _folded.add(key)),
      child: Container(
        height: 40,
        padding: EdgeInsetsDirectional.only(start: 16.0 + 32 * depth, end: 24),
        child: Row(
          children: [
            SizedBox.square(
              dimension: 24,
              child: Icon(folded ? Icons.chevron_right : Icons.expand_more, size: 20, color: scheme.outline),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Text('${helpers.length} ${helpers.length == 1 ? 'helper' : 'helpers'}',
                  style: Theme.of(context).textTheme.labelLarge?.copyWith(color: scheme.onSurfaceVariant)),
            ),
            if (folded) _mark(context, helpers.first.row.$1, urgent),
          ],
        ),
      ),
    );
  }

  /// A section ([HerdrClientService.agentTree]'s): null for the pinned, else its status, idle for none.
  static AgentStatus? _section(String section) => section == 'pinned'
      ? null
      : switch (AgentStatus.fromString(section)) { AgentStatus.unknown => AgentStatus.idle, final s => s };

  /// Offers, once per machine, to tell its agents how to send files here.
  Widget _fileSkillCard(BuildContext context, String m) => Card.filled(
        margin: const EdgeInsets.fromLTRB(16, 8, 16, 8),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 8, 4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Get files from your agents', style: Theme.of(context).textTheme.titleSmall),
              const SizedBox(height: 4),
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: Text(
                    'Ask an agent on ${client.nameOf(m)} to send you a file and it shows up here. This adds a '
                    'small skill to the agents there; its page under Machines turns it off.'),
              ),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(onPressed: () => client.dismissFileSkillOffer(m), child: const Text('Not now')),
                  TextButton(onPressed: () => client.setFileSkill(m, true), child: const Text('Turn on')),
                ],
              ),
            ],
          ),
        ),
      );

  /// A section's title, as Herdr's: the status in its colour (Pinned in the plain one), then how many, dim.
  Widget _sectionTitle(BuildContext context, AgentStatus? status, int count) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
      child: Text.rich(
        TextSpan(children: [
          TextSpan(text: status?.label.replaceAll('…', '') ?? 'Pinned'),
          TextSpan(text: '  $count', style: TextStyle(color: theme.colorScheme.outline)),
        ]),
        style: theme.textTheme.titleSmall?.copyWith(color: status?.on(context) ?? theme.colorScheme.onSurfaceVariant),
      ),
    );
  }

  Widget _empty(BuildContext context, IconData icon, String title, String body, Widget? action) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 48, color: theme.colorScheme.onSurfaceVariant),
            const SizedBox(height: 16),
            Text(title, style: theme.textTheme.titleLarge),
            const SizedBox(height: 8),
            Text(body,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
            if (action != null) ...[const SizedBox(height: 24), action],
          ],
        ),
      ),
    );
  }
}

/// What swiping a row one way does; [leaves] when it takes the row out of the list.
typedef _RowSwipe = ({IconData icon, String label, VoidCallback run, bool leaves, Color color, Color onColor});

/// A row swiped as in Gmail: it follows the finger over its action's icon, whose background takes the action's
/// colour once it's far enough, and letting go there (or a fling) does it. Let go sooner, nothing happens.
class _SwipeRow extends StatefulWidget {
  final bool enabled;

  /// What swiping to the right, and to the left, does; null when nothing, and the row doesn't move that way.
  final _RowSwipe? right, left;
  final Color tileColor;
  final Widget child;

  const _SwipeRow({
    super.key,
    required this.enabled,
    required this.right,
    required this.left,
    required this.tileColor,
    required this.child,
  });

  @override
  State<_SwipeRow> createState() => _SwipeRowState();
}

class _SwipeRowState extends State<_SwipeRow> with SingleTickerProviderStateMixin {
  /// How much of the row's width it has to go for letting go to act.
  static const _far = 0.3;
  static const _fling = 700.0; // dp/s

  /// How far the row is to the right, in its widths (left is negative).
  late final _at = AnimationController(vsync: this, lowerBound: -1, upperBound: 1, value: 0);

  bool _dragging = false;

  /// The swipe let go of, while the row settles: by then its action may already read as its opposite.
  _RowSwipe? _done;

  _RowSwipe? get _action => _done ?? (_at.value > 0 ? widget.right : widget.left);

  @override
  void didUpdateWidget(_SwipeRow old) {
    super.didUpdateWidget(old);
    if (_dragging && !widget.enabled) _settle();
  }

  @override
  void dispose() {
    _at.dispose();
    super.dispose();
  }

  TickerFuture _slide(double to) =>
      _at.animateTo(to, duration: const Duration(milliseconds: 200), curve: Curves.easeOut);

  Future<void> _settle() async {
    _dragging = false;
    await _slide(0);
    // A drag may have taken over; then it has cleared this already.
    if (mounted && !_dragging) _done = null;
  }

  void _start(DragStartDetails _) {
    // One on its way out isn't caught again.
    if (!widget.enabled || (_done?.leaves ?? false)) return;
    _at.stop();
    _done = null;
    _dragging = true;
  }

  void _update(DragUpdateDetails d) {
    if (!_dragging) return;
    final was = _at.value.abs() >= _far;
    _at.value = (_at.value + d.primaryDelta! / context.size!.width)
        .clamp(widget.left == null ? 0.0 : -1.0, widget.right == null ? 0.0 : 1.0);
    if ((_at.value.abs() >= _far) != was) HapticFeedback.selectionClick();
  }

  Future<void> _end(DragEndDetails d) async {
    if (!_dragging) return;
    final v = d.primaryVelocity ?? 0;
    final action = _at.value == 0 ? null : _action;
    // A fling acts the way the row went, and one back calls it off.
    final act = v.abs() >= _fling ? v.sign == _at.value.sign : _at.value.abs() >= _far;
    if (action == null || !act) {
      _settle();
      return;
    }
    _done = action;
    if (!action.leaves) {
      _settle();
      action.run();
      return;
    }
    _dragging = false;
    await _slide(_at.value.sign);
    if (!mounted) return;
    action.run();
    // Gone from the list by now; if it's still there, it shows again.
    _done = null;
    _at.value = 0;
  }

  Widget _background(BuildContext context) {
    final action = _action;
    if (_at.value == 0 || action == null) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    final on = _done != null || _at.value.abs() >= _far;
    return AnimatedContainer(
      duration: const Duration(milliseconds: 150),
      color: on ? action.color : scheme.surfaceContainerHighest,
      alignment: _at.value > 0 ? Alignment.centerLeft : Alignment.centerRight,
      padding: const EdgeInsets.symmetric(horizontal: 24),
      child: Icon(action.icon, color: on ? action.onColor : scheme.onSurfaceVariant, semanticLabel: action.label),
    );
  }

  @override
  Widget build(BuildContext context) => ClipRect(
        child: GestureDetector(
          onHorizontalDragStart: _start,
          onHorizontalDragUpdate: _update,
          onHorizontalDragEnd: _end,
          onHorizontalDragCancel: () {
            if (_dragging) _settle();
          },
          child: AnimatedBuilder(
            animation: _at,
            builder: (context, child) => Stack(
              children: [
                Positioned.fill(child: _background(context)),
                FractionalTranslation(translation: Offset(_at.value, 0), child: child),
              ],
            ),
            child: Material(color: widget.tileColor, child: widget.child),
          ),
        ),
      );
}
