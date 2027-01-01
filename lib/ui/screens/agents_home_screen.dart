import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../changelog.dart';
import '../../l10n/l10n.dart';
import '../../models/agent_status.dart';
import '../../models/session.dart';
import '../../services/herdr_client.dart';
import '../widgets/agent_avatar.dart';
import '../widgets/machines.dart';
import '../widgets/new_sheet.dart';
import '../widgets/workspaces.dart';
import 'settings_screen.dart';
import 'terminal_screen.dart';

/// Formats a hibernated agent's sleep time (`before restart`, `just now`, `5m ago`, `3h ago`, `2d ago`).
String hibernateAgoText(AppLocalizations l10n, int sleepAt) {
  if (sleepAt <= 0) return l10n.hibernateBeforeRestart;
  final mins = ((DateTime.now().millisecondsSinceEpoch - sleepAt) / 60000).floor();
  if (mins < 1) return l10n.hibernateJustNow;
  if (mins < 60) return l10n.hibernateAgoMinutes(mins);
  final hours = (mins / 60).floor();
  if (hours < 24) return l10n.hibernateAgoHours(hours);
  return l10n.hibernateAgoDays((hours / 24).floor());
}

/// The home screen, like a chat list: every agent on every connected machine, most urgent first and
/// within that most recently changed first. Each row shows, as its terminal's top bar does, the summary
/// the agent's terminal title gives, and under it its workspace, tab and status.
/// Tap one for its terminal; right-click one for its menu (rename, pin, mute, mark read/unread,
/// select, close). Long-press one (or tap its avatar) to select it: then taps select more and the top bar pins, mutes,
/// hibernates, wakes or closes them all, and under ⋮ marks them read or unread. Pinned agents (`herdr.pinned`, shared with Herdr) come first, under
/// Pinned. The top bar shows the current tab's title with group, search and settings on the right; the search finds
/// agents, workspaces, tabs and machines, a section each. Swipe sideways or use the bottom bar to switch between
/// Agents (grouped by priority or by space), Spaces ([WorkspaceList], without nested agents, showing each space's
/// folder path) and Machines ([MachineList]), each with its own button to add one.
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

enum _HomeTab { agents, spaces, machines }

class _AgentsHomeScreenState extends State<AgentsHomeScreen> {
  HerdrClientService get client => widget.client;

  _HomeTab _tab = _HomeTab.agents;
  late final _pages = PageController(initialPage: _tab.index);

  /// The selected agents, as (machine, pane id).
  final _selected = <(String, String)>{};

  /// The agents (`machine/pane_id`) whose helpers are folded away, for the session.
  static final _folded = <String>{};

  /// What's searched for; null while the search is closed.
  String? _query;
  final _search = TextEditingController();
  final _searchFocus = FocusNode();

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
    _pages.dispose();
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
        _selectTab(_tab == _HomeTab.spaces ? _HomeTab.agents : _HomeTab.spaces);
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
          closeWithUndo(context, client, client.snapshot?.agentOf(pane.id) != null ? context.l10n.homeAgentClosed : context.l10n.homePaneClosed,
              ['$m/${pane.id}'], () => client.closePane(pane.id, m));
        }
      }
      return true;
    }
    if (key == LogicalKeyboardKey.keyH) {
      if (event is! KeyUpEvent) {
        if (_query != null) _closeSearch();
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
      builder: (context) {
        final l10n = context.l10n;
        return AlertDialog(
          title: Text(firstRun ? l10n.homeWelcomeTitle : l10n.settingsWhatsNew),
          content: SingleChildScrollView(
            child: firstRun ? Text(l10n.homeWelcomeBody) : ChangelogView(entries),
          ),
          actions: [
            if (firstRun)
              TextButton(onPressed: () => Navigator.pop(context, true), child: Text(l10n.homeAddAMachine))
            else
              TextButton(onPressed: () => Navigator.pop(context), child: Text(l10n.commonOk)),
          ],
        );
      },
    );
    if (addMachine == true && mounted) showMachinePage(context, client);
  }

  void _toggle((String, String) agent) =>
      setState(() => _selected.contains(agent) ? _selected.remove(agent) : _selected.add(agent));

  /// A right-click on an agent row (a long press selects it): every action as a menu, plus open/select.
  Future<void> _agentMenu(Offset at, String machine, AgentModel agent) async {
    final id = agent.paneId;
    final key = (machine, id);
    final pinned = client.isPinned(id, machine);
    final muted = client.isMuted(id, machine);
    final read = client.isRead(id, machine);
    final l10n = context.l10n;
    final picked = await showMenu<Object>(
      context: context,
      position: RelativeRect.fromLTRB(at.dx, at.dy, at.dx, at.dy),
      items: [
        PopupMenuItem(
            value: 'open', child: ListTile(leading: const Icon(Icons.terminal), title: Text(l10n.homeOpenTerminal))),
        PopupMenuItem(
            value: 'rename', child: ListTile(leading: const Icon(Icons.edit_outlined), title: Text(l10n.commonRename))),
        PopupMenuItem(
          value: 'pin',
          child: ListTile(
            leading: Icon(pinned ? Icons.push_pin : Icons.push_pin_outlined),
            title: Text(pinned ? l10n.homeUnpin : l10n.homePin),
          ),
        ),
        PopupMenuItem(
          value: 'mute',
          child: ListTile(
            leading: Icon(muted ? Icons.notifications_outlined : Icons.notifications_off_outlined),
            title: Text(muted ? l10n.homeUnmute : l10n.homeMute),
          ),
        ),
        if (read != null)
          PopupMenuItem(
            value: 'read',
            child: ListTile(
              leading: Icon(read ? Icons.mark_chat_unread_outlined : Icons.mark_chat_read_outlined),
              title: Text(read ? l10n.homeMarkUnread : l10n.homeMarkRead),
            ),
          ),
        if (client.canHibernate(id, machine))
          PopupMenuItem(
            value: 'hibernate',
            child: ListTile(
              leading: const Icon(Icons.bedtime_outlined),
              title: Text(l10n.hibernateAction),
            ),
          ),
        PopupMenuItem(
            value: 'select',
            child: ListTile(
                leading: Icon(_selected.contains(key) ? Icons.check_box_outline_blank : Icons.check_box_outlined),
                title: Text(_selected.contains(key) ? l10n.homeDeselect : l10n.homeSelect))),
        PopupMenuItem(
          value: 'close',
          child: ListTile(
            leading: Icon(Icons.close, color: Theme.of(context).colorScheme.error),
            title: Text(l10n.commonClose, style: TextStyle(color: Theme.of(context).colorScheme.error)),
          ),
        ),
      ],
    );
    if (!mounted) return;
    switch (picked) {
      case 'open':
        _openAgent(context, machine, id);
      case 'pin':
        client.setPinned(id, !pinned, machine);
      case 'mute':
        client.setMuted(id, !muted, machine);
      case 'read':
        if (read != null) client.setRead(id, !read, machine);
      case 'hibernate':
        client.hibernateAgent(id, machine: machine);
      case 'select':
        _toggle(key);
      case 'rename':
        renameAgentDialog(context, client, machine, id);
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

  /// Hibernates those of them that can be hibernated.
  void _hibernateSelected() {
    final targets = _selected.where((a) => client.canHibernate(a.$2, a.$1)).toList();
    setState(_selected.clear);
    for (final (m, id) in targets) {
      client.hibernateAgent(id, machine: m);
    }
  }

  /// Wakes those of them that are hibernated.
  void _wakeSelected() {
    final targets = _selected.where((a) => client.hibernatedOf(a.$2, a.$1) != null).toList();
    setState(_selected.clear);
    for (final (m, id) in targets) {
      client.wakeAgent(id, m);
    }
  }

  /// Forgets those of them that are hibernated.
  void _forgetSelected() {
    final targets = _selected.where((a) => client.hibernatedOf(a.$2, a.$1) != null).toList();
    setState(_selected.clear);
    for (final (m, id) in targets) {
      client.forgetHibernated(id, m);
    }
  }

  /// Closes [agents] once a SnackBar ("Agent closed") ends without Undo, or another replaces it. One at a
  /// time, so each close sees the snapshot after the last and keeps their workspace alive.
  void _close(List<(String, String)> agents) {
    if (agents.isEmpty) return;
    setState(_selected.clear);
    closeWithUndo(context, client, agents.length == 1 ? context.l10n.homeAgentClosed : context.l10n.homeAgentsClosed,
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
    if (_pages.hasClients && _pages.page?.round() != next.index) {
      _pages.jumpToPage(next.index);
    }
  }

  void _onPageChanged(int i) {
    final next = _HomeTab.values[i];
    if (_tab == next) return;
    setState(() => _tab = next);
    if (next == _HomeTab.spaces) client.refreshGit();
    if (next == _HomeTab.machines) client.discoverMachines();
  }

  /// Starts a terminal or an agent ([startNew]) and opens it.
  Future<void> _new() async {
    if (await startNew(context, client) && mounted) _openTerminal(context);
  }

  void _openSettings(BuildContext context) {
    Navigator.push(context, MaterialPageRoute(builder: (_) => SettingsScreen(client: client)));
  }

  /// Pushes the selected pane's terminal; on a wide screen it's already beside the agents.
  Future<void> _openTerminal(BuildContext context) async {
    if (_isWide(context)) return;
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
      } else if (!wide && showing && ModalRoute.of(context)?.isCurrent == true) {
        _openTerminal(context);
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
        final hibernatedRows = client.allHibernated;
        // Agents that have gone drop out of the selection.
        _selected.retainWhere((a) =>
            rows.any((r) => r.$1 == a.$1 && r.$3.paneId == a.$2) ||
            hibernatedRows.any((h) => h.$1 == a.$1 && h.$3.paneId == a.$2));
        final selecting = _selected.isNotEmpty;
        final anyLiveSelected = _selected.any((a) => rows.any((r) => r.$1 == a.$1 && r.$3.paneId == a.$2));
        final anyCanHibernate = _selected.any((a) => client.canHibernate(a.$2, a.$1));
        final anyHibernatedSelected = _selected.any((a) => client.hibernatedOf(a.$2, a.$1) != null);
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
              AgentStatus.fromString(r.$3.status).localizedLabel(context.l10n),
              if (TerminalScreen.hasDraft(r.$3.paneId, r.$1)) ...['Draft', context.l10n.commonDraft],
            ]))
              r
        ];
        final hibernatedHits = [
          for (final r in hibernatedRows)
            if (hit([
              r.$3.title,
              r.$3.agentName,
              r.$3.placeName,
              client.agentLabel(r.$1, r.$3.paneId),
              client.nameOf(r.$1),
              context.l10n.hibernateSection,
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
                ws.folder,
                ws.git?.branch,
                client.nameOf(m),
                AgentStatus.fromString(ws.agentStatus).label,
                AgentStatus.fromString(ws.agentStatus).localizedLabel(context.l10n),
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
                  tooltip: context.l10n.commonClearSelection,
                  icon: const Icon(Icons.arrow_back),
                  onPressed: () => setState(_selected.clear),
                ),
                title: Text('${_selected.length}'),
                // The most used as icons, the rest under ⋮, as Gmail's and Messages' selection bars.
                actions: [
                  if (_selected.length == 1)
                    IconButton(
                      tooltip: context.l10n.commonRename,
                      icon: const Icon(Icons.edit_outlined),
                      onPressed: () {
                        final (m, id) = _selected.first;
                        setState(_selected.clear);
                        renameAgentDialog(context, client, m, id);
                      },
                    ),
                  if (anyLiveSelected) ...[
                    IconButton(
                      tooltip: allPinned ? context.l10n.homeUnpin : context.l10n.homePin,
                      icon: Icon(allPinned ? Icons.push_pin : Icons.push_pin_outlined),
                      onPressed: _pinSelected,
                    ),
                    IconButton(
                      tooltip: allMuted ? context.l10n.homeUnmute : context.l10n.homeMute,
                      icon: Icon(allMuted ? Icons.notifications_outlined : Icons.notifications_off_outlined),
                      onPressed: _muteSelected,
                    ),
                  ],
                  if (anyHibernatedSelected)
                    IconButton(
                      tooltip: context.l10n.hibernateWake,
                      icon: const Icon(Icons.wb_sunny_outlined),
                      onPressed: _wakeSelected,
                    ),
                  if (anyCanHibernate)
                    IconButton(
                      tooltip: context.l10n.hibernateAction,
                      icon: const Icon(Icons.bedtime_outlined),
                      onPressed: _hibernateSelected,
                    ),
                  IconButton(
                    tooltip: context.l10n.commonClose,
                    icon: const Icon(Icons.close),
                    onPressed: () => _close(_selected.toList()),
                  ),
                  PopupMenuButton<VoidCallback>(
                    tooltip: context.l10n.commonMore,
                    onSelected: (run) => run(),
                    itemBuilder: (_) => [
                      if (anyUnread) PopupMenuItem(value: () => _readSelected(true), child: Text(context.l10n.homeMarkRead)),
                      if (anyRead) PopupMenuItem(value: () => _readSelected(false), child: Text(context.l10n.homeMarkUnread)),
                      if (anyHibernatedSelected)
                        PopupMenuItem(value: _forgetSelected, child: Text(context.l10n.hibernateForget)),
                      PopupMenuItem(
                        value: () => setState(() => _selected.addAll([
                              for (final r in shown) (r.$1, r.$3.paneId),
                              for (final r in (searching ? hibernatedHits : hibernatedRows)) (r.$1, r.$3.paneId),
                            ])),
                        child: Text(context.l10n.commonSelectAll),
                      ),
                    ],
                  ),
                ],
              )
            : searching
                ? AppBar(
                    // The same, so the bar keeps the agents' background however far the list is scrolled.
                    notificationPredicate: (_) => false,
                    leading: BackButton(onPressed: _closeSearch),
                    titleSpacing: 0,
                    title: TextField(
                      controller: _search,
                      focusNode: _searchFocus,
                      autofocus: true,
                      decoration: InputDecoration(hintText: context.l10n.commonSearch, border: InputBorder.none),
                      onChanged: (q) => setState(() => _query = q),
                    ),
                    actions: [
                      if (_query?.isNotEmpty ?? false)
                        IconButton(
                          tooltip: context.l10n.commonClear,
                          icon: const Icon(Icons.close),
                          onPressed: () => setState(() {
                            _search.clear();
                            _query = '';
                          }),
                        ),
                    ],
                  )
                : AppBar(
                    // The same, so the bar keeps the agents' background however far the list is scrolled.
                    notificationPredicate: (_) => false,
                    automaticallyImplyLeading: false,
                    title: GestureDetector(
                      onLongPressStart: _tab == _HomeTab.agents ? (d) => _autoHibernateMenu(d.globalPosition) : null,
                      onSecondaryTapDown: _tab == _HomeTab.agents ? (d) => _autoHibernateMenu(d.globalPosition) : null,
                      child: Text(
                        connected.isEmpty && on.isNotEmpty
                            ? context.l10n.commonConnecting
                            : switch (_tab) {
                                _HomeTab.agents => context.l10n.homeAgents,
                                _HomeTab.spaces => context.l10n.homeSpaces,
                                _HomeTab.machines => context.l10n.homeMachines,
                              },
                        style: const TextStyle(fontSize: 26, fontWeight: FontWeight.w900),
                      ),
                    ),
                    actions: [
                      if (_tab == _HomeTab.agents)
                        IconButton(
                          tooltip: client.groupBySpace ? context.l10n.homeSortByPriority : context.l10n.homeGroupBySpace,
                          icon: Icon(client.groupBySpace ? Icons.sort : Icons.workspaces_outlined),
                          onPressed: () => client.setGroupBySpace(!client.groupBySpace),
                        ),
                      IconButton(
                        tooltip: context.l10n.commonSearch,
                        icon: const Icon(Icons.search),
                        onPressed: () => setState(() => _query = ''),
                      ),
                      IconButton(
                        tooltip: context.l10n.commonSettings,
                        icon: const Icon(Icons.settings_outlined),
                        onPressed: () => _openSettings(context),
                      ),
                    ],
                  );
        final showMachine = machines.length > 1;
        final noMachines = _empty(
          context,
          Icons.desktop_windows_outlined,
          context.l10n.homeNoMachinesTitle,
          context.l10n.homeNoMachinesBody,
          FilledButton.icon(
            onPressed: () => showMachinePage(context, client),
            icon: const Icon(Icons.add),
            label: Text(context.l10n.homeAddAMachine),
          ),
        );
        Widget toMachines() =>
            FilledButton.tonal(onPressed: () => _selectTab(_HomeTab.machines), child: Text(context.l10n.homeMachines));
        Widget allOff() =>
            _empty(context, Icons.link_off, context.l10n.homeAllMachinesOffTitle, context.l10n.homeAllMachinesOffBody, toMachines());
        // While none is connected: why, or that they're on their way.
        Widget unreached() =>
            switch ([for (final m in on) if (client.errorOf(m) case final e?) '${client.nameOf(m)}: $e']) {
              [] => const Center(child: CircularProgressIndicator()),
              final errors => _empty(
                  context,
                  Icons.cloud_off,
                  context.l10n.homeCantReachMachines,
                  errors.join('\n'),
                  Wrap(spacing: 8, children: [
                    FilledButton(
                      onPressed: () => on.where((m) => !client.isConnected(m)).forEach(client.redial),
                      child: Text(context.l10n.commonRetry),
                    ),
                    toMachines(),
                  ])),
            };
        final Widget searchResults =
            _results(context, words.isEmpty, agentHits, hibernatedHits, workspaceHits, tabHits, machineHits, showMachine);
        final Widget agentsView = machines.isEmpty
            ? noMachines
            : on.isEmpty
                ? allOff()
                : rows.isEmpty && hibernatedRows.isEmpty && connected.isEmpty
                    ? unreached()
                    : rows.isEmpty && hibernatedRows.isEmpty
                        ? _empty(
                            context,
                            Icons.smart_toy_outlined,
                            context.l10n.homeNoAgentsTitle,
                            connected.isEmpty ? context.l10n.homeNoAgentsBodyOffline : context.l10n.homeNoAgentsBodyOnline,
                            null)
                        : client.groupBySpace
                            ? _agentsBySpaceList(context, tree, visible, on, showMachine, selecting, hibernatedRows)
                            // Herdr's sections: each status a title in its colour with its count, no lines.
                            : ListView(
                                // Clear of the bottom-right button, over its foot.
                                padding: const EdgeInsets.only(bottom: 88),
                                children: [
                                  for (final (j, i) in visible.indexed) ...[
                                    if (j == 0 || tree[visible[j - 1]].section != tree[i].section)
                                      _sectionTitle(context, _section(tree[i].section),
                                          tree.where((x) => x.section == tree[i].section).length),
                                    ..._treeRow(context, tree, i, showMachine),
                                  ],
                                  if (hibernatedRows.isNotEmpty)
                                    ..._hibernatedSection(context, hibernatedRows, showMachine),
                                ],
                              );

        final blockedCount =
            rows.where((r) => AgentStatus.fromString(r.$3.status) == AgentStatus.blocked).length;
        final showNav = !selecting && !searching;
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
                  showCurrent: wide && showing,
                  open: () => _openTerminal(context),
                ),
              );
        final machinesView = machines.isEmpty
            ? noMachines
            : ListView(
                padding: const EdgeInsets.only(bottom: 88),
                children: [MachineList(client: client, only: machines, reorderable: true)],
              );
        final pageView = PageView(
          controller: _pages,
          physics: selecting ? const NeverScrollableScrollPhysics() : null,
          onPageChanged: _onPageChanged,
          children: [agentsView, spacesView, machinesView],
        );
        final list = Stack(
          fit: StackFit.expand,
          children: [
            Offstage(offstage: searching, child: pageView),
            if (searching) searchResults,
          ],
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
                      child: const Icon(Icons.smart_toy_outlined),
                    ),
                    selectedIcon: Badge.count(
                      count: blockedCount,
                      isLabelVisible: blockedCount > 0,
                      child: const Icon(Icons.smart_toy),
                    ),
                    label: context.l10n.homeAgents,
                  ),
                  NavigationDestination(
                    icon: const Icon(Icons.workspaces_outlined),
                    selectedIcon: const Icon(Icons.workspaces),
                    label: context.l10n.homeSpaces,
                  ),
                  NavigationDestination(
                    icon: const Icon(Icons.desktop_windows_outlined),
                    selectedIcon: const Icon(Icons.desktop_windows),
                    label: context.l10n.homeMachines,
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
                _HomeTab.agents => button(context.l10n.homeNew, _new),
                _HomeTab.spaces => button(context.l10n.homeNewSpace, () => newSpace(context, client)),
                _HomeTab.machines =>
                  machines.isEmpty ? null : button(context.l10n.homeAddMachine, () => showMachinePage(context, client)),
              };

        final Widget scaffold = PopScope(
          // Back leaves the selection first, then the search, then goes to Agents.
          canPop: !selecting && !searching && _tab == _HomeTab.agents,
          onPopInvokedWithResult: (didPop, _) {
            if (didPop) return;
            if (selecting) return setState(_selected.clear);
            if (searching) return _closeSearch();
            if (_tab != _HomeTab.agents) return _selectTab(_HomeTab.agents);
          },
          child: Scaffold(
              floatingActionButton: wide ? null : fab,
              bottomNavigationBar: wide || navBar == null
                  ? null
                  : CompositedTransformTarget(link: homeBottomBarLink, child: navBar),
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
                          child: showing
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
                                  context, Icons.terminal, context.l10n.homeNoAgentOpen, context.l10n.homeNoAgentOpenBody, null),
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
    List<(String, SessionSnapshot, HibernatedAgent)> hibernated,
    List<(String, SessionSnapshot, WorkspaceModel)> workspaces,
    List<(String, SessionSnapshot, TabModel)> tabs,
    List<String> machines,
    bool showMachine,
  ) {
    final theme = Theme.of(context);
    if (blank) return const SizedBox.shrink();
    if (agents.isEmpty && hibernated.isEmpty && workspaces.isEmpty && tabs.isEmpty && machines.isEmpty) {
      return _empty(context, Icons.search_off, context.l10n.homeNoResults, context.l10n.homeNothingMatches(_query!.trim()), null);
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
          header(context.l10n.homeAgents),
          for (final r in agents) _tile(context, r, showMachine),
        ],
        if (hibernated.isNotEmpty) ..._hibernatedSection(context, hibernated, showMachine),
        if (workspaces.isNotEmpty) ...[
          header(context.l10n.homeSpaces),
          for (final (m, s, ws) in workspaces)
            // Held and lifted (or right-clicked), its menu, as in Spaces.
            Builder(builder: (context) {
              final git = gitTail(ws, false, theme.colorScheme, l10n: context.l10n);
              final subtitleText = sub(m, [shortPath(ws.folder)]);
              return HoldMenu(
                onMenu: (at) {
                  if (client.machine != m) client.switchMachine(m);
                  showWorkspaceContextMenu(context, client, ws, at, onShow: () => _openTerminal(context));
                },
                child: ListTile(
                  leading: SizedBox.square(
                    dimension: 40,
                    child: Center(
                      child: ProjectIcon(
                        name: ws.git?.name ?? ws.displayName,
                        icon: ws.icon,
                        emoji: client.spaceEmoji(m, ws.id),
                        size: 28,
                      ),
                    ),
                  ),
                  title: LayoutBuilder(
                    builder: (context, line) => Row(children: [
                      ConstrainedBox(
                        constraints: BoxConstraints(maxWidth: line.maxWidth - (git == null ? 0 : 8)),
                        child: Text(s.titleOf(ws), maxLines: 1, overflow: TextOverflow.ellipsis),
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
                  subtitle: subtitleText.isEmpty ? null : Text(subtitleText, maxLines: 1, overflow: TextOverflow.ellipsis),
                  onTap: () => open(m, () => client.selectWorkspace(ws.id)),
                ),
              );
            }),
        ],
        if (tabs.isNotEmpty) ...[
          header(context.l10n.homeTabs),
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
          header(context.l10n.homeMachines),
          MachineList(client: client, only: machines),
        ],
      ],
    );
  }

  /// The row of [tree]'s agent [i], then the one that folds its helpers away.
  List<Widget> _treeRow(BuildContext context,
      List<({(String, SessionSnapshot, AgentModel, PaneModel?) row, int depth, String section})> tree, int i,
      bool showMachine, {bool bySpace = false}) {
    final (row, depth) = (tree[i].row, tree[i].depth);
    final helpers = tree.skip(i + 1).takeWhile((x) => x.depth > tree[i].depth).toList();
    return [
      _tile(context, row, showMachine, depth: depth, bySpace: bySpace),
      if (helpers.isNotEmpty) _foldRow(context, '${row.$1}/${row.$3.paneId}', helpers, depth + 1),
    ];
  }

  /// Agents grouped by space (ordered by machine and each machine's workspace order), with agents inside each
  /// group already sorted by priority.
  Widget _agentsBySpaceList(
    BuildContext context,
    List<({(String, SessionSnapshot, AgentModel, PaneModel?) row, int depth, String section})> tree,
    List<int> visible,
    List<String> on,
    bool showMachine,
    bool selecting,
    List<(String, SessionSnapshot, HibernatedAgent)> hibernatedRows,
  ) {
    final groups = <(String, String), List<int>>{};
    (String, String)? currentKey;
    for (final i in visible) {
      final n = tree[i];
      if (n.depth == 0) currentKey = (n.row.$1, n.row.$4?.workspaceId ?? '');
      if (currentKey != null) (groups[currentKey] ??= []).add(i);
    }
    final orderedKeys = <(String, String)>[];
    final seen = <(String, String)>{};
    for (final m in on) {
      final s = client.snapshotOf(m);
      if (s == null) continue;
      for (final ws in s.workspaces) {
        final key = (m, ws.id);
        if (groups.containsKey(key) && seen.add(key)) orderedKeys.add(key);
      }
    }
    for (final key in groups.keys) {
      if (seen.add(key)) orderedKeys.add(key);
    }
    return ListView(
      padding: const EdgeInsets.only(bottom: 88),
      children: [
        for (final key in orderedKeys) ...[
          Builder(builder: (context) {
            final (m, wsId) = key;
            final ws = client.snapshotOf(m)?.workspaces.where((w) => w.id == wsId).firstOrNull;
            final indices = groups[key]!;
            final count = indices.where((i) => tree[i].depth == 0).length;
            return _spaceSectionTitle(context, m, ws, count, showMachine);
          }),
          for (final i in groups[key]!) ..._treeRow(context, tree, i, showMachine, bySpace: true),
        ],
        if (hibernatedRows.isNotEmpty) ..._hibernatedSection(context, hibernatedRows, showMachine),
      ],
    );
  }

  Future<void> _autoHibernateMenu(Offset at) async {
    final l10n = context.l10n;
    final current = client.hibernateHours;
    final picked = await showMenu<int>(
      context: context,
      position: RelativeRect.fromLTRB(at.dx, at.dy, at.dx, at.dy),
      items: [
        PopupMenuItem<int>(
          enabled: false,
          height: 32,
          child: Text(
            l10n.hibernateWhenIdleFor,
            style: Theme.of(context).textTheme.labelMedium?.copyWith(color: Theme.of(context).colorScheme.outline),
          ),
        ),
        for (final h in HerdrClientService.hibernateHourSteps)
          CheckedPopupMenuItem<int>(
            value: h,
            checked: current == h,
            child: Text(h == 0 ? l10n.hibernateOff : '${h}h'),
          ),
      ],
    );
    if (picked != null) client.setHibernateHours(picked);
  }

  Future<void> _hibernatedMenu(Offset at, String machine, HibernatedAgent h) async {
    final l10n = context.l10n;
    final key = (machine, h.paneId);
    final offline = !client.isConnected(machine);
    final picked = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(at.dx, at.dy, at.dx, at.dy),
      items: [
        PopupMenuItem(
          value: 'wake',
          enabled: !offline,
          child: ListTile(leading: const Icon(Icons.wb_sunny_outlined), title: Text(l10n.hibernateWake)),
        ),
        PopupMenuItem(
          value: 'open',
          child: ListTile(leading: const Icon(Icons.terminal), title: Text(l10n.hibernateOpenWithoutWaking)),
        ),
        PopupMenuItem(
          value: 'rename',
          child: ListTile(leading: const Icon(Icons.edit_outlined), title: Text(l10n.commonRename)),
        ),
        PopupMenuItem(
          value: 'select',
          child: ListTile(
            leading: Icon(_selected.contains(key) ? Icons.check_box_outline_blank : Icons.check_box_outlined),
            title: Text(_selected.contains(key) ? l10n.homeDeselect : l10n.homeSelect),
          ),
        ),
        PopupMenuItem(
          value: 'forget',
          child: ListTile(leading: const Icon(Icons.remove_circle_outline), title: Text(l10n.hibernateForget)),
        ),
        PopupMenuItem(
          value: 'close',
          child: ListTile(
            leading: Icon(Icons.close, color: Theme.of(context).colorScheme.error),
            title: Text(l10n.commonClose, style: TextStyle(color: Theme.of(context).colorScheme.error)),
          ),
        ),
      ],
    );
    if (!mounted) return;
    switch (picked) {
      case 'wake':
        client.wakeAgent(h.paneId, machine);
      case 'open':
        _openAgent(context, machine, h.paneId);
      case 'rename':
        renameAgentDialog(context, client, machine, h.paneId);
      case 'select':
        _toggle(key);
      case 'forget':
        client.forgetHibernated(h.paneId, machine);
      case 'close':
        _close([key]);
    }
  }

  List<Widget> _hibernatedSection(
    BuildContext context,
    List<(String, SessionSnapshot, HibernatedAgent)> rows,
    bool showMachine,
  ) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final l10n = context.l10n;
    return [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
        child: Text.rich(
          TextSpan(children: [
            TextSpan(text: l10n.hibernateSection),
            TextSpan(text: '  ${rows.length}', style: TextStyle(color: scheme.outline)),
          ]),
          style: theme.textTheme.titleSmall?.copyWith(color: scheme.onSurfaceVariant),
        ),
      ),
      for (final (m, _, h) in rows)
        Builder(builder: (context) {
          final key = (m, h.paneId);
          final selected = _selected.contains(key);
          final selecting = _selected.isNotEmpty;
          final waking = client.isWaking(h.paneId, m);
          final offline = !client.isConnected(m);
          final label = client.agentLabel(m, h.paneId);
          final emoji = client.agentEmoji(m, h.paneId);
          final baseTitle = h.title?.isNotEmpty == true ? h.title! : h.agentName;
          final title = label.isNotEmpty ? label : baseTitle;
          final parts = [
            if (h.placeName.isNotEmpty) h.placeName,
            if (label.isNotEmpty && baseTitle != label) baseTitle,
            if (showMachine) client.nameOf(m),
            if (waking) l10n.hibernateWaking else hibernateAgoText(l10n, h.sleepAt),
          ];
          return GestureDetector(
            onSecondaryTapUp: (d) => _hibernatedMenu(d.globalPosition, m, h),
            onLongPressStart: (_) {
              HapticFeedback.selectionClick();
              _toggle(key);
            },
            child: Opacity(
              opacity: offline ? 0.6 : 1,
              child: ListTile(
                tileColor: selected ? scheme.secondaryContainer : null,
                leading: GestureDetector(
                  onTap: () => _toggle(key),
                  child: SizedBox.square(
                    dimension: 40,
                    child: Center(
                      child: selected
                          ? CircleAvatar(
                              radius: 20,
                              backgroundColor: scheme.primary,
                              child: Icon(Icons.check, color: scheme.onPrimary),
                            )
                          : waking
                              ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                              : Opacity(
                                  opacity: 0.55,
                                  child: AgentIcon(name: h.agentKey, emoji: emoji, size: 28),
                                ),
                    ),
                  ),
                ),
                title: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: scheme.onSurfaceVariant),
                ),
                subtitle: Text(
                  parts.join(' · '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: scheme.outline),
                ),
                trailing: waking || selecting
                    ? null
                    : IconButton(
                        icon: const Icon(Icons.wb_sunny_outlined, size: 18),
                        tooltip: l10n.hibernateWake,
                        onPressed: offline ? null : () => client.wakeAgent(h.paneId, m),
                      ),
                onTap: selecting
                    ? () => _toggle(key)
                    : () {
                        // Shown as it wakes, as a tap on any other agent does; its button wakes it from here.
                        _openAgent(context, m, h.paneId);
                        if (!waking && !offline) client.wakeAgent(h.paneId, m);
                      },
              ),
            ),
          );
        }),
    ];
  }

  /// A space group header for the Agents tab: its icon, name, optional machine name, and agent count.
  Widget _spaceSectionTitle(BuildContext context, String m, WorkspaceModel? ws, int count, bool showMachine) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final name = ws?.displayName ?? context.l10n.commonOther;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
      child: Row(
        children: [
          if (ws != null) ...[
            ExcludeSemantics(
              child: ProjectIcon(
                name: ws.git?.name ?? ws.displayName,
                icon: ws.icon,
                emoji: client.spaceEmoji(m, ws.id),
                size: 16,
              ),
            ),
            const SizedBox(width: 8),
          ],
          Flexible(
            child: Text.rich(
              TextSpan(children: [
                TextSpan(text: name),
                if (showMachine) TextSpan(text: ' · ${client.nameOf(m)}', style: TextStyle(color: scheme.outline)),
                TextSpan(text: '  $count', style: TextStyle(color: scheme.outline)),
              ]),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.titleSmall?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ),
        ],
      ),
    );
  }

  /// An agent's row; a sub-agent's ([depth] > 0) is a dense one under its agent's, indented a step each
  /// level, with only its summary (its place is its agent's) and its status mark on its one line.
  Widget _tile(BuildContext context, (String, SessionSnapshot, AgentModel, PaneModel?) row, bool showMachine,
      {int depth = 0, bool bySpace = false}) {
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

    return GestureDetector(
      key: ValueKey('$machine/${agent.paneId}'),
      onSecondaryTapUp: (d) => _agentMenu(d.globalPosition, machine, agent),
      onLongPressStart: (_) {
        HapticFeedback.selectionClick();
        _toggle(key);
      },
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
                      : SizedBox.square(
                          dimension: 24,
                          child: Center(
                            child: AgentIcon(
                              name: agent.name,
                              emoji: client.agentEmoji(machine, agent.paneId),
                              size: 18,
                            ),
                          ),
                        ),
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
              // The bare logo (or custom emoji), in the check's 40dp so selecting doesn't move the row.
              : SizedBox.square(
                  dimension: 40,
                  child: Center(
                    child: AgentIcon(
                      name: agent.name,
                      emoji: client.agentEmoji(machine, agent.paneId),
                      size: 28,
                    ),
                  ),
                ),
        ),
        // Both lines in one Column so ListTile centers the leading icon against the text block rather than
        // offsetting title/subtitle to fixed baselines.
        title: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // The description on line 1, dimmed space/machine (with icon) or status text on line 2.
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
                  if (bySpace)
                    Expanded(
                      child: Text.rich(
                        TextSpan(children: [
                          TextSpan(
                            text: status.localizedLabel(context.l10n).isEmpty
                                ? context.l10n.commonIdle
                                : status.localizedLabel(context.l10n),
                            style: TextStyle(
                              color: status == AgentStatus.idle || status == AgentStatus.unknown
                                  ? scheme.onSurfaceVariant
                                  : status.on(context),
                            ),
                          ),
                          if (label.isNotEmpty)
                            TextSpan(text: ' · $label', style: TextStyle(color: scheme.onSurfaceVariant)),
                        ]),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    )
                  else ...[
                    if (space != null) ...[
                      ExcludeSemantics(
                        child: ProjectIcon(
                          name: space.git?.name ?? place,
                          icon: space.icon,
                          emoji: client.spaceEmoji(machine, space.id),
                          size: 14,
                        ),
                      ),
                      const SizedBox(width: 6),
                    ],
                    Expanded(child: placeText(true)),
                  ],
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
                    Text(context.l10n.commonDraft,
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
        ),
      ),
    );
  }

  /// How an agent on [machine] is. Out of reach, that isn't known: its row, with what the phone had, is dimmed.
  Widget _mark(BuildContext context, String machine, String? status) => client.isConnected(machine)
      ? StatusGlyph(status)
      : Icon(Icons.cloud_off, size: 16, color: Theme.of(context).colorScheme.outline, semanticLabel: context.l10n.commonOffline);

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
              child: Text(context.l10n.homeHelpersCount(helpers.length),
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

  /// A section's title, as Herdr's: the status in its colour (Pinned in the plain one), then how many, dim.
  Widget _sectionTitle(BuildContext context, AgentStatus? status, int count) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
      child: Text.rich(
        TextSpan(children: [
          TextSpan(text: status?.localizedLabel(context.l10n).replaceAll('…', '') ?? context.l10n.commonPinned),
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
