import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../changelog.dart';
import '../../models/agent_status.dart';
import '../../models/session.dart';
import '../../services/herdr_client.dart';
import '../widgets/agent_avatar.dart';
import '../widgets/assistant_panel.dart';
import '../widgets/machines.dart';
import '../widgets/workspaces.dart';
import 'settings_screen.dart';
import 'terminal_screen.dart';

/// The home screen, like a chat list: every agent on every connected machine, grouped by how urgent it is or by
/// its space ([InboxGroup], the switch on top), and within that most recently changed first. Each row shows, as its terminal's top bar does, the summary
/// the agent's terminal title gives, and under it its workspace, tab and status.
/// Tap one for its terminal; swipe either way to reveal the action Settings gives that side (by default
/// right marks it read or unread, left closes it). Long-press one, or tap its avatar, to select it, as in
/// Gmail: then taps select more and the top bar pins, mutes or closes them all, and under ⋮ marks them
/// read or unread. Pinned agents (`herdr.pinned`, shared with Herdr) come first, under Pinned.
/// The top bar is Gmail's: Settings is on the right, the search finds agents, workspaces, tabs and machines,
/// a section each, and the bottom-right Workspaces button opens the drawer from the right with machines and spaces.
/// In assistant mode ([HerdrClientService.assistant]) it has only the chats of one space: the computer's icon
/// is in the top-left slot, with its panel ([AssistantPanel]), and a button starts a chat.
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

enum _HomeTab { inbox, spaces }

class _AgentsHomeScreenState extends State<AgentsHomeScreen> {
  HerdrClientService get client => widget.client;

  /// Active bottom-navigation tab in coder mode.
  _HomeTab _tab = _HomeTab.inbox;

  /// The selected agents, as (machine, pane id).
  final _selected = <(String, String)>{};

  /// The key (`machine/pane_id`) of the agent row currently slid open, if any.
  String? _openKey;

  /// The agents (`machine/pane_id`) whose helpers are folded away, for the session.
  static final _folded = <String>{};

  final _scaffold = GlobalKey<ScaffoldState>();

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
    if (_scaffold.currentState?.isEndDrawerOpen == true) {
      if (key == LogicalKeyboardKey.arrowUp || key == LogicalKeyboardKey.arrowDown) {
        return false;
      }
    }
    if (client.assistant) {
      // No drawer nor tabs there: its panel in their place, and a new chat for a new tab.
      final digit = RegExp(r'^[0-9]$').hasMatch(key.keyLabel);
      if (key == LogicalKeyboardKey.keyB || key == LogicalKeyboardKey.keyM) {
        if (event is KeyDownEvent) _openMachines();
        return true;
      }
      if (key == LogicalKeyboardKey.keyT || key == LogicalKeyboardKey.keyN) {
        if (event is KeyDownEvent) _newChat();
        return true;
      }
      if (digit || key == LogicalKeyboardKey.arrowLeft || key == LogicalKeyboardKey.arrowRight) return true;
    }
    if (key == LogicalKeyboardKey.keyB) {
      if (event is! KeyUpEvent) {
        setState(() => _tab = _tab == _HomeTab.inbox ? _HomeTab.spaces : _HomeTab.inbox);
        if (_tab == _HomeTab.spaces) client.refreshGit();
      }
      return true;
    }
    if (key == LogicalKeyboardKey.keyM) {
      if (event is! KeyUpEvent) {
        _openMachines();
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
          closeWithUndo(context, client, client.assistant
                  ? 'Chat closed'
                  : client.snapshot?.agentOf(pane.id) != null
                      ? 'Agent closed'
                      : 'Pane closed',
              ['$m/${pane.id}'], () => client.closePane(pane.id, m));
        }
      }
      return true;
    }
    if (key == LogicalKeyboardKey.keyH) {
      if (event is! KeyUpEvent) {
        if (_query != null) _closeSearch();
        if (_detail != null) setState(() => _detail = null);
        if (_scaffold.currentState?.isEndDrawerOpen == true) _scaffold.currentState?.closeEndDrawer();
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
        client.assistant
            ? const PopupMenuItem(value: 'open', child: ListTile(leading: Icon(Icons.forum_outlined), title: Text('Open')))
            : const PopupMenuItem(
                value: 'open', child: ListTile(leading: Icon(Icons.terminal), title: Text('Open terminal'))),
        if (client.assistant)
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
        renameChatDialog(context, client, machine, agent.paneId);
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
    setState(() {
      _selected.clear();
      _openKey = null;
    });
    closeWithUndo(context, client, client.assistant
            ? (agents.length == 1 ? 'Chat closed' : 'Chats closed')
            : (agents.length == 1 ? 'Agent closed' : 'Agents closed'),
        [for (final (m, id) in agents) '$m/$id'], () async {
      for (final (m, id) in agents) {
        await client.closePane(id, m);
      }
    });
  }

  /// Starts a chat in assistant mode, with [agent] or else its default, and opens it.
  Future<void> _newChat([Map? agent]) async {
    if (_startingChat) return;
    setState(() => _startingChat = true);
    final started = await client.newChat(agent);
    if (!mounted) return;
    setState(() => _startingChat = false);
    if (started) _openTerminal(context);
  }

  bool _startingChat = false;

  /// New chat held (or right-clicked), or its chevron tapped: with which agent.
  Future<void> _newChatWith() async {
    if (_startingChat) return;
    final defaultKey = client.assistantSetup(client.assistantMachine)?.agent;
    final theme = Theme.of(context);
    final agent = await showDialog<Map>(
      context: context,
      builder: (dialogContext) => SimpleDialog(
        title: const Text('New chat with'),
        children: [
          for (final a in client.assistantAgents(client.assistantMachine))
            ListTile(
              leading: AgentIcon(name: '${a['key']}', size: 24),
              title: Text('${a['name']}'),
              trailing: a['key'] == defaultKey
                  ? Text('Default',
                      style: theme.textTheme.labelSmall?.copyWith(color: theme.colorScheme.onSurfaceVariant))
                  : null,
              onTap: () => Navigator.pop(dialogContext, a),
            ),
        ],
      ),
    );
    if (agent != null && mounted) _newChat(agent);
  }

  Widget _newChatButton(BuildContext context) {
    final agents = client.assistantAgents(client.assistantMachine);
    if (agents.length <= 1) {
      return GestureDetector(
        onLongPress: _newChatWith,
        onSecondaryTap: _newChatWith,
        child: FloatingActionButton.extended(
          onPressed: _startingChat ? null : _newChat,
          icon: _startingChat
              ? const SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2))
              : const Icon(Icons.add_comment_outlined),
          label: const Text('New chat'),
        ),
      );
    }
    final theme = Theme.of(context), scheme = theme.colorScheme;
    final fabTheme = theme.floatingActionButtonTheme;
    final bg = fabTheme.backgroundColor ?? scheme.primaryContainer;
    final fg = fabTheme.foregroundColor ?? scheme.onPrimaryContainer;
    final icon = _startingChat
        ? SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2, color: fg))
        : Icon(Icons.add_comment_outlined, color: fg);
    return Material(
      color: bg,
      elevation: fabTheme.elevation ?? 6,
      shadowColor: scheme.shadow,
      surfaceTintColor: scheme.surfaceTint,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.all(Radius.circular(16))),
      clipBehavior: Clip.antiAlias,
      child: SizedBox(
        height: 56,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            GestureDetector(
              onLongPress: _startingChat ? null : _newChatWith,
              onSecondaryTap: _startingChat ? null : _newChatWith,
              child: InkWell(
                onTap: _startingChat ? null : _newChat,
                child: SizedBox(
                  height: 56,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 14, 0),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        icon,
                        const SizedBox(width: 8),
                        Text('New chat', style: theme.textTheme.labelLarge?.copyWith(color: fg)),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            Container(width: 1, height: 24, color: fg.withValues(alpha: 0.24)),
            Tooltip(
              message: 'Choose agent',
              child: InkWell(
                onTap: _startingChat ? null : _newChatWith,
                child: SizedBox(
                  width: 44,
                  height: 56,
                  child: Center(child: Icon(Icons.expand_more, color: fg)),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Under assistant mode's top bar, only when there's something to say: why its computer can't be reached,
  /// and how many agents it leaves out need the person.
  Widget _assistantLines(BuildContext context) {
    final theme = Theme.of(context), scheme = theme.colorScheme;
    final m = client.assistantMachine, waiting = client.waitingInCoder;
    final error = m.isEmpty || client.isOff(m) ? null : client.errorOf(m);
    Widget line(Color color, Color on, String text, String action, VoidCallback run) => Material(
          color: color,
          child: Padding(
            padding: const EdgeInsets.only(left: 16, right: 8),
            child: Row(children: [
              Expanded(
                child: Text(text,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyMedium?.copyWith(color: on)),
              ),
              TextButton(onPressed: run, child: Text(action)),
            ]),
          ),
        );
    return Column(mainAxisSize: MainAxisSize.min, children: [
      if (error != null && client.assistantSetup(m) != null)
        line(scheme.errorContainer, scheme.onErrorContainer, error, 'Retry', () => client.redial(m)),
      if (waiting > 0 && client.assistantSetup(m) != null)
        line(scheme.surfaceContainerHigh, scheme.onSurfaceVariant,
            '$waiting ${waiting == 1 ? 'agent needs' : 'agents need'} you in coder mode', 'Open',
            () => client.setAssistant(false)),
    ]);
  }

  /// Opens the Machines bottom sheet in coder mode; in assistant mode, its computer's panel.
  void _openMachines() {
    if (client.assistant) return showAssistantPanel(context, client);
    showMachinesSheet(context, client);
  }

  void _selectTab(_HomeTab next) {
    setState(() => _tab = next);
    if (next == _HomeTab.spaces) client.refreshGit();
  }

  /// Creates a new workspace on the only connected machine, or asks which one when multiple are connected.
  Future<void> _newSpace() async {
    final connected = client.machines.where((m) => !client.isHidden(m) && client.isConnected(m)).toList();
    if (connected.isEmpty) return;
    final String? target = connected.length == 1
        ? connected.first
        : await showDialog<String>(
            context: context,
            builder: (dialogContext) => SimpleDialog(
              title: const Text('New space on'),
              children: [
                for (final m in connected)
                  ListTile(
                    leading: Icon(
                        HerdrClientService.parentOf(m) == null ? Icons.desktop_windows_outlined : Icons.dns_outlined),
                    title: Text(client.nameOf(m)),
                    onTap: () => Navigator.pop(dialogContext, m),
                  ),
              ],
            ),
          );
    if (target == null || !mounted) return;
    await client.createWorkspace(on: target);
  }

  /// Bottom sheet to start a new agent or terminal in a workspace on a connected machine.
  Future<void> _showNewSheet() async {
    final connected = client.machines.where((m) => !client.isHidden(m) && client.isConnected(m)).toList();
    if (connected.isEmpty) return;
    final allSpaces = <(String, WorkspaceModel)>[
      for (final m in connected)
        for (final ws in client.snapshotOf(m)?.workspaces ?? const <WorkspaceModel>[]) (m, ws),
    ];
    if (allSpaces.isEmpty) {
      final create = await showModalBottomSheet<bool>(
        context: context,
        useSafeArea: true,
        showDragHandle: true,
        builder: (sheetContext) => Padding(
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('New', style: Theme.of(sheetContext).textTheme.titleLarge),
              const SizedBox(height: 8),
              Text(
                'No workspaces yet. Create a workspace first to start an agent or terminal.',
                style: Theme.of(sheetContext)
                    .textTheme
                    .bodyMedium
                    ?.copyWith(color: Theme.of(sheetContext).colorScheme.onSurfaceVariant),
              ),
              const SizedBox(height: 16),
              FilledButton.icon(
                onPressed: () => Navigator.pop(sheetContext, true),
                icon: const Icon(Icons.add),
                label: const Text('New space'),
              ),
            ],
          ),
        ),
      );
      if (create == true && mounted) {
        await client.createWorkspace(on: connected.first);
      }
      return;
    }

    final defaultWsId = client.selectedPane?.workspaceId;
    var selected = allSpaces.indexWhere((e) => e.$1 == client.machine && e.$2.id == defaultWsId);
    if (selected < 0) selected = 0;

    final result = await showModalBottomSheet<(String, String, Map?)>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (sheetContext) {
        var idx = selected;
        var pickingSpace = false;
        return StatefulBuilder(
          builder: (sheetContext, setSheet) {
            final theme = Theme.of(sheetContext);
            final (m, ws) = allSpaces[idx];
            final agents = client.agentsOn(m);
            final multiMachine = connected.length > 1;
            return ConstrainedBox(
              constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.75),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
                    child: Text(
                      pickingSpace ? 'Choose workspace' : 'New',
                      style: theme.textTheme.titleLarge,
                    ),
                  ),
                  if (pickingSpace)
                    Flexible(
                      child: ListView(
                        shrinkWrap: true,
                        padding: const EdgeInsets.only(bottom: 16),
                        children: [
                          for (final (i, (sm, sws)) in allSpaces.indexed)
                            ListTile(
                              leading: ProjectIcon(name: sws.git?.name ?? sws.displayName, icon: sws.icon, size: 24),
                              title: Text(sws.displayName, maxLines: 1, overflow: TextOverflow.ellipsis),
                              subtitle: multiMachine ? Text(client.nameOf(sm)) : null,
                              trailing: i == idx ? Icon(Icons.check, color: theme.colorScheme.primary) : null,
                              onTap: () => setSheet(() {
                                idx = i;
                                pickingSpace = false;
                              }),
                            ),
                        ],
                      ),
                    )
                  else ...[
                    ListTile(
                      leading: ProjectIcon(name: ws.git?.name ?? ws.displayName, icon: ws.icon, size: 24),
                      title: Text(ws.displayName, maxLines: 1, overflow: TextOverflow.ellipsis),
                      subtitle: multiMachine ? Text(client.nameOf(m)) : null,
                      trailing: allSpaces.length > 1 ? const Icon(Icons.unfold_more) : null,
                      onTap: allSpaces.length > 1 ? () => setSheet(() => pickingSpace = true) : null,
                    ),
                    const Divider(height: 1),
                    Flexible(
                      child: ListView(
                        shrinkWrap: true,
                        padding: const EdgeInsets.only(bottom: 16),
                        children: [
                          ListTile(
                            leading: const SizedBox.square(
                              dimension: 24,
                              child: Center(child: Icon(Icons.terminal, size: 20)),
                            ),
                            title: const Text('Terminal'),
                            onTap: () => Navigator.pop(sheetContext, (m, ws.id, null)),
                          ),
                          for (final a in agents)
                            ListTile(
                              leading: AgentIcon(name: '${a['key']}', size: 24),
                              title: Text('${a['name']}'),
                              onTap: () => Navigator.pop(sheetContext, (m, ws.id, a)),
                            ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            );
          },
        );
      },
    );
    if (result == null || !mounted) return;
    final (m, wsId, agent) = result;
    if (client.machine != m) client.switchMachine(m);
    final paneId = await client.createTab(wsId, agent);
    if (paneId != null && mounted) _openTerminal(context);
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
        _openMachines();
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
        final assistant = client.assistant;
        final home = client.assistantMachine;
        // Where assistant mode has yet to be set up, the list is the way to.
        final settingUp = assistant && client.assistantSetup(home) == null;
        final on = machines.where((m) => !client.isHidden(m) && (!assistant || m == home)).toList();
        final connected = on.where(client.isConnected).toList();
        final tree = client.agentTree();
        final rows = [for (final n in tree) n.row];
        // The tree's rows on show, by index: a folded agent's helpers (the rows deeper than it, up to the
        // next that isn't) are left out, its fold row standing for them.
        final visible = <int>[];
        int? hideBelow;
        for (final (i, n) in tree.indexed) {
          if (hideBelow != null && n.depth > hideBelow) continue;
          hideBelow = !assistant && _folded.contains('${n.row.$1}/${n.row.$3.paneId}') ? n.depth : null;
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
              if (assistant) client.chatTitle(r.$1, r.$3.paneId),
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
        if (words.isNotEmpty && !assistant) {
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
            (client.snapshot == null || client.selectedPane != null || client.isStarting(client.machine, paneId)) &&
            (!assistant || client.selectedPane == null || client.inAssistant(client.machine, paneId));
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
                  if (assistant && _selected.length == 1)
                    IconButton(
                      tooltip: 'Rename',
                      icon: const Icon(Icons.edit_outlined),
                      onPressed: () {
                        final (m, id) = _selected.first;
                        setState(_selected.clear);
                        renameChatDialog(context, client, m, id);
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
            // The search bar spans the top bar, with Back while searching, the computer icon in assistant
            // mode, or the assistant mode switch in coder mode.
            : AppBar(
                // The same, so the bar keeps the agents' background however far the list is scrolled.
                notificationPredicate: (_) => false,
                automaticallyImplyLeading: false,
                leadingWidth: 56,
                leading: searching
                    ? BackButton(onPressed: _closeSearch)
                    : assistant
                        ? IconButton(
                            tooltip: home.isEmpty ? 'Computer' : 'Computer: ${machineStatus(client, home)}',
                            // Its dot: green connected, the error colour on error, grey while connecting or off.
                            icon: Badge(
                              smallSize: 10,
                              isLabelVisible: home.isNotEmpty,
                              backgroundColor: client.isOff(home)
                                  ? Theme.of(context).colorScheme.outline
                                  : client.errorOf(home) != null
                                      ? Theme.of(context).colorScheme.error
                                      : client.isConnected(home)
                                          ? Colors.green
                                          : Theme.of(context).colorScheme.outline,
                              child: const Icon(Icons.desktop_windows_outlined),
                            ),
                            onPressed: _openMachines,
                          )
                        : IconButton(
                            tooltip: 'Assistant mode',
                            icon: const Icon(Icons.forum_outlined),
                            onPressed: () => client.setAssistant(true),
                          ),
                titleSpacing: 0,
                actions: [
                  if (!assistant && !searching)
                    IconButton(
                      tooltip: 'Machines',
                      icon: Badge(
                        smallSize: 10,
                        isLabelVisible: machines.isNotEmpty,
                        backgroundColor: on.isEmpty
                            ? Theme.of(context).colorScheme.outline
                            : on.any((m) => client.errorOf(m) != null)
                                ? Theme.of(context).colorScheme.error
                                : connected.length == on.length
                                    ? Colors.green
                                    : Theme.of(context).colorScheme.outline,
                        child: const Icon(Icons.desktop_windows_outlined),
                      ),
                      onPressed: _openMachines,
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
                                : assistant
                                    ? 'Search chats'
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
        final showMachine = machines.length > 1 && !assistant;
        final Widget rowsOrWhy = settingUp
            // Its panel is the one place for its computer: this only leads there.
            ? _empty(
                context,
                Icons.desktop_windows_outlined,
                home.isEmpty ? 'Connect your computer' : 'Set up your computer',
                'Your chats run on it.',
                FilledButton(onPressed: _openMachines, child: const Text('Set up')),
              )
            : searching
            ? _results(context, words.isEmpty, agentHits, workspaceHits, tabHits, machineHits, showMachine)
            : machines.isEmpty
                ? _empty(
                    context,
                    Icons.desktop_windows_outlined,
                    'No machines',
                    'Add a computer running Herdr, by its SSH target, to see its agents.',
                    FilledButton.icon(
                      onPressed: () => showMachinePage(context, client),
                      icon: const Icon(Icons.add),
                      label: const Text('Add a machine'),
                    ),
                  )
                : on.isEmpty
                    ? _empty(
                        context,
                        Icons.link_off,
                        assistant ? '${client.nameOf(home)} is off' : 'All machines are off',
                        assistant
                            ? 'Turn it on from the computer button above to see its chats.'
                            : 'Switch one on to see its agents.',
                        assistant
                            ? null
                            : FilledButton.tonal(onPressed: _openMachines, child: const Text('Machines')),
                      )
                    : rows.isEmpty && connected.isEmpty
                        ? switch ([for (final m in on) if (client.errorOf(m) case final e?) '${client.nameOf(m)}: $e']) {
                            [] => const Center(child: CircularProgressIndicator()),
                            final errors => assistant
                                // The line above says why, with Retry.
                                ? _empty(context, Icons.cloud_off, "Can't reach ${client.nameOf(home)}", '', null)
                                : _empty(
                                    context,
                                    Icons.cloud_off,
                                    "Can't reach your machines",
                                    errors.join('\n'),
                                    Wrap(spacing: 8, children: [
                                      FilledButton(
                                        onPressed: () => on.where((m) => !client.isConnected(m)).forEach(client.redial),
                                        child: const Text('Retry'),
                                      ),
                                      FilledButton.tonal(onPressed: _openMachines, child: const Text('Machines')),
                                    ])),
                          }
                        : rows.isEmpty
                            ? _empty(
                                context,
                                assistant ? Icons.forum_outlined : Icons.smart_toy_outlined,
                                assistant ? 'No chats yet' : 'No agents',
                                assistant ? 'Start one with New chat.' : 'Agents started in herdr show up here.',
                                null)
                            : NotificationListener<ScrollNotification>(
                                onNotification: (notification) {
                                  if (notification is ScrollStartNotification ||
                                      notification is ScrollUpdateNotification) {
                                    if (_openKey != null) setState(() => _openKey = null);
                                  }
                                  return false;
                                },
                                // Herdr's sections: each status a title in its colour with its count, no lines; or
                                // each space, under its name and git.
                                child: ListView(
                                  // Clear of the bottom-right button, over its foot.
                                  padding: const EdgeInsets.only(bottom: 88),
                                  children: [
                                    if (client.fileSkillOffer case final m? when !selecting && (!assistant || m == home))
                                      _fileSkillCard(context, m),
                                    if (!assistant) _groupSwitch(context),
                                    for (final (j, i) in visible.indexed) ...[
                                      if (j == 0 || tree[visible[j - 1]].section != tree[i].section)
                                        if (tree.where((x) => x.section == tree[i].section).length case final count)
                                          tree[i].section.startsWith('space:')
                                              ? _spaceTitle(context, tree[i].row, showMachine, count)
                                              : _sectionTitle(context, _section(tree[i].section), count),
                                      _tile(context, tree[i].row, showMachine,
                                          depth: tree[i].depth, underSpace: tree[i].section.startsWith('space:')),
                                      if (assistant) ...[] else if (tree.skip(i + 1).takeWhile((x) => x.depth > tree[i].depth).toList()
                                          case final helpers when helpers.isNotEmpty)
                                        _foldRow(context, '${tree[i].row.$1}/${tree[i].row.$3.paneId}', helpers,
                                            tree[i].depth + 1),
                                    ],
                                  ],
                                ),
                              );

        final blockedCount =
            rows.where((r) => AgentStatus.fromString(r.$3.status) == AgentStatus.blocked).length;
        final showNav = !assistant && !selecting && !searching;
        final spacesView = machines.isEmpty
            ? _empty(
                context,
                Icons.desktop_windows_outlined,
                'No machines',
                'Add a computer running Herdr, by its SSH target, to see its agents.',
                FilledButton.icon(
                  onPressed: () => showMachinePage(context, client),
                  icon: const Icon(Icons.add),
                  label: const Text('Add a machine'),
                ),
              )
            : ListTileTheme(
                data: drawerTiles(Theme.of(context)),
                child: WorkspaceList(
                  client: client,
                  showCurrent: wide && _detail == null && showing,
                  hideSingleMachineHeader: true,
                  open: () => _openTerminal(context),
                ),
              );
        final list = assistant
            ? Column(children: [_assistantLines(context), Expanded(child: rowsOrWhy)])
            : !searching && _tab == _HomeTab.spaces
                ? spacesView
                : rowsOrWhy;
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
                ],
              )
            : null;
        final fab = assistant
            ? (!settingUp && !searching && !selecting && client.isConnected(home) ? _newChatButton(context) : null)
            : (!searching && !selecting && connected.isNotEmpty
                ? (_tab == _HomeTab.inbox
                    ? FloatingActionButton.extended(
                        heroTag: null,
                        tooltip: 'New',
                        onPressed: _showNewSheet,
                        icon: const Icon(Icons.add),
                        label: const Text('New'),
                      )
                    : FloatingActionButton.extended(
                        heroTag: null,
                        tooltip: 'New space',
                        onPressed: _newSpace,
                        icon: const Icon(Icons.add),
                        label: const Text('New space'),
                      ))
                : null);

        final Widget scaffold = PopScope(
          // Back leaves the selection first, then the search, then the detail view, then Spaces.
          canPop: !selecting && !searching && _detail == null && (assistant || _tab == _HomeTab.inbox),
          onPopInvokedWithResult: (didPop, _) {
            if (didPop) return;
            if (selecting) return setState(_selected.clear);
            if (searching) return _closeSearch();
            if (_detail != null) return setState(() => _detail = null);
            if (!assistant && _tab == _HomeTab.spaces) return _selectTab(_HomeTab.inbox);
          },
          child: Scaffold(
              key: _scaffold,
              endDrawerEnableOpenDragGesture: false,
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
                                    onOpenDrawer: () {
                                      if (client.assistant) return;
                                      _selectTab(_HomeTab.spaces);
                                    },
                                    onOpenMachines: _openMachines,
                                    onOpenSearch: () {
                                      _searchFocus.requestFocus();
                                      setState(() => _query = _query ?? '');
                                    },
                                  )
                                : assistant
                                    ? _empty(context, Icons.forum_outlined, 'No chat open', 'Pick one, or start a new one.', null)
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
    return NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        if (notification is ScrollStartNotification || notification is ScrollUpdateNotification) {
          if (_openKey != null) setState(() => _openKey = null);
        }
        return false;
      },
      child: ListView(
        padding: const EdgeInsets.only(bottom: 16),
        children: [
        if (agents.isNotEmpty) ...[
          header(client.assistant ? 'Chats' : 'Agents'),
          for (final r in agents) _tile(context, r, showMachine),
        ],
        if (workspaces.isNotEmpty) ...[
          header('Workspaces'),
          for (final (m, s, ws) in workspaces)
            // Held and lifted (or right-clicked), its menu, as in the drawer.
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
    ),
  );
  }

  /// An agent's row; a sub-agent's ([depth] > 0) is a dense one under its agent's, indented a step each
  /// level, with only its summary (its place is its agent's) and its status mark on its one line.
  /// [underSpace], its section's title already says where it is, so its second line says how it is and its tab's
  /// name, if a person gave one.
  Widget _tile(BuildContext context, (String, SessionSnapshot, AgentModel, PaneModel?) row, bool showMachine,
      {int depth = 0, bool underSpace = false}) {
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
    // In assistant mode they're all in one place: the chat's name, and how it is until there's a summary to add.
    final chat = client.assistant;
    final named = chat && client.chatName(machine, agent.paneId).isNotEmpty;
    final place = chat ? client.chatTitle(machine, agent.paneId) : pane != null ? snapshot.placeOf(pane) : '';
    // Its project's icon goes before the space's name, as in the terminal's top bar.
    final space = chat || pane == null ? null : snapshot.workspaces.where((w) => w.id == pane.workspaceId).firstOrNull;
    final title = pane?.terminalTitle ?? '';
    final who = agent.name.isEmpty ? 'The agent' : agent.name[0].toUpperCase() + agent.name.substring(1);
    final summary = !chat || depth > 0 || (named && title.isNotEmpty && status != AgentStatus.blocked)
        ? title
        : switch (status) {
            AgentStatus.blocked => '$who needs you',
            AgentStatus.working => '$who is working',
            AgentStatus.done => '$who finished',
            _ => who,
          };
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
            if (showMachine) TextSpan(text: ' · ${client.nameOf(machine)}', style: dim),
          ]),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: dimmed ? scheme.onSurfaceVariant : null,
            fontWeight: !dimmed && unread ? FontWeight.bold : null,
          ),
        );

    Widget stateText() {
      final tab = pane == null ? null : snapshot.tabs.where((t) => t.id == pane.tabId).firstOrNull;
      final name = pane != null && pane.name.isNotEmpty ? pane.name : tab?.label ?? '';
      final known = status == AgentStatus.unknown ? AgentStatus.idle : status;
      return Text.rich(
        TextSpan(children: [
          // Out of reach, how it is isn't known.
          offline
              ? const TextSpan(text: 'Offline')
              : TextSpan(
                  text: known.label.replaceAll('…', ''),
                  style: known == AgentStatus.idle ? null : TextStyle(color: known.on(context))),
          if (name.isNotEmpty) TextSpan(text: ' · $name', style: dim),
        ]),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      );
    }

    final rowKeyStr = '$machine/${agent.paneId}';

    // Slide right, or left, to reveal the action Settings gives that side. Pressing it performs it.
    Widget? swipe(SwipeAction action) {
      final (icon, label, run) = _actionFor(action, machine, agent) ?? (null, null, null);
      if (run == null) return null;
      final bg = action == SwipeAction.close ? scheme.error : scheme.secondaryContainer;
      final fg = action == SwipeAction.close ? scheme.onError : scheme.onSecondaryContainer;
      return Material(
        color: bg,
        child: InkWell(
          onTap: () {
            setState(() => _openKey = null);
            run();
          },
          child: SizedBox(
            width: 84,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(icon, color: fg, size: 22),
                const SizedBox(height: 4),
                Text(label!, style: theme.textTheme.labelMedium?.copyWith(color: fg, fontWeight: FontWeight.bold)),
              ],
            ),
          ),
        ),
      );
    }

    return _SlideActionRow(
      key: ValueKey(rowKeyStr),
      isOpen: _openKey == rowKeyStr,
      enabled: _selected.isEmpty,
      onOpen: () {
        if (_openKey != rowKeyStr) setState(() => _openKey = rowKeyStr);
      },
      onClose: () {
        if (_openKey == rowKeyStr) setState(() => _openKey = null);
      },
      onDragStart: () {
        if (_openKey != null && _openKey != rowKeyStr) setState(() => _openKey = rowKeyStr);
      },
      tileColor: tileColor,
      leftAction: swipe(client.swipeRight),
      rightAction: swipe(client.swipeLeft),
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
                      child: Text(summary.isEmpty ? agent.name : summary,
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
                onTap: () {
                  if (_openKey != null) {
                    setState(() => _openKey = null);
                    return;
                  }
                  _selected.isEmpty ? _openAgent(context, machine, agent.paneId) : _toggle(key);
                },
                onLongPress: () => _toggle(key),
              )
            : ListTile(
        // On a wide screen, the agent whose terminal is beside the list is marked, as the drawer marks its space.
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
            // Normal mode: description on line 1, dimmed space/machine (with icon) on line 2, or its status and
            // tab under its space's title.
            // Assistant mode: chat name on line 1, dimmed summary on line 2.
            Row(
              children: [
                Expanded(child: chat ? placeText(false) : descText(false)),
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
                  if (!chat && !underSpace && space != null) ...[
                    ExcludeSemantics(child: ProjectIcon(name: space.git?.name ?? place, icon: space.icon, size: 14)),
                    const SizedBox(width: 6),
                  ],
                  Expanded(child: chat ? descText(true) : underSpace ? stateText() : placeText(true)),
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
        onTap: () {
          if (_openKey != null) {
            setState(() => _openKey = null);
            return;
          }
          _selected.isEmpty ? _openAgent(context, machine, agent.paneId) : _toggle(key);
        },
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
                    'small skill to the agents there; its page in the drawer turns it off.'),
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

  /// What the inbox is grouped by, scrolling away with the list.
  Widget _groupSwitch(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
        child: SegmentedButton<InboxGroup>(
          showSelectedIcon: false,
          style: const ButtonStyle(visualDensity: VisualDensity.compact),
          segments: const [
            ButtonSegment(value: InboxGroup.priority, label: Text('Priority'), tooltip: 'Group by priority'),
            ButtonSegment(value: InboxGroup.space, label: Text('Space'), tooltip: 'Group by space'),
          ],
          selected: {client.inboxGroup},
          onSelectionChanged: (picked) => client.setInboxGroup(picked.single),
        ),
      );

  /// A space's title over its agents, [row] its first: its project's icon, its name and machine, its git as the
  /// drawer shows it, then how many agents.
  Widget _spaceTitle(BuildContext context, (String, SessionSnapshot, AgentModel, PaneModel?) row, bool showMachine,
      int count) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final (machine, snapshot, _, pane) = row;
    final ws = snapshot.workspaces.where((w) => w.id == pane?.workspaceId).firstOrNull;
    final git = ws == null ? null : gitTail(ws, false, scheme);
    final dim = TextStyle(color: scheme.outline);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 24, 4),
      child: Row(
        children: [
          if (ws != null) ...[
            ExcludeSemantics(child: ProjectIcon(name: ws.git?.name ?? ws.displayName, icon: ws.icon, size: 18)),
            const SizedBox(width: 8),
          ],
          Expanded(
            child: Row(
              children: [
                Flexible(
                  child: Text.rich(
                    TextSpan(children: [
                      TextSpan(text: ws?.displayName ?? 'No space'),
                      if (showMachine) TextSpan(text: ' · ${client.nameOf(machine)}', style: dim),
                    ]),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleSmall,
                  ),
                ),
                if (git != null) ...[
                  const SizedBox(width: 8),
                  Flexible(child: DefaultTextStyle.merge(style: theme.textTheme.bodySmall, child: git)),
                ],
              ],
            ),
          ),
          const SizedBox(width: 8),
          Text('$count', style: theme.textTheme.titleSmall?.merge(dim)),
        ],
      ),
    );
  }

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

/// A row that slides left or right to reveal an action button that must be pressed to execute.
class _SlideActionRow extends StatefulWidget {
  static const actionWidth = 84.0;

  final bool isOpen;
  final bool enabled;
  final VoidCallback onOpen;
  final VoidCallback onClose;
  final VoidCallback? onDragStart;
  final Widget? leftAction;
  final Widget? rightAction;
  final Color tileColor;
  final Widget child;

  const _SlideActionRow({
    super.key,
    required this.isOpen,
    required this.enabled,
    required this.onOpen,
    required this.onClose,
    this.onDragStart,
    required this.leftAction,
    required this.rightAction,
    required this.tileColor,
    required this.child,
  });

  @override
  State<_SlideActionRow> createState() => _SlideActionRowState();
}

class _SlideActionRowState extends State<_SlideActionRow> with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  double _dragExtent = 0.0;
  bool _isDragging = false;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 150),
      value: 0.0,
      lowerBound: -1.0,
      upperBound: 1.0,
    );
  }

  @override
  void didUpdateWidget(_SlideActionRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.enabled && _controller.value != 0) {
      _controller.animateTo(0.0, curve: Curves.easeOut);
    } else if (!widget.isOpen && oldWidget.isOpen && _controller.value != 0 && !_isDragging) {
      _controller.animateTo(0.0, curve: Curves.easeOut);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _closeDrawer() {
    _controller.animateTo(0.0, curve: Curves.easeOut);
    widget.onClose();
  }

  void _onDragStart(DragStartDetails details) {
    if (!widget.enabled) return;
    _isDragging = true;
    _dragExtent = _controller.value * _SlideActionRow.actionWidth;
    widget.onDragStart?.call();
  }

  void _onDragUpdate(DragUpdateDetails details) {
    if (!widget.enabled) return;
    final delta = details.primaryDelta ?? 0.0;
    _dragExtent = (_dragExtent + delta).clamp(
        widget.rightAction == null ? 0.0 : -_SlideActionRow.actionWidth,
        widget.leftAction == null ? 0.0 : _SlideActionRow.actionWidth);
    _controller.value = _dragExtent / _SlideActionRow.actionWidth;
  }

  void _onDragEnd(DragEndDetails details) {
    if (!widget.enabled) return;
    _isDragging = false;
    final velocity = details.primaryVelocity ?? 0.0;
    if (velocity < -300 || (velocity.abs() <= 300 && _controller.value < -0.3)) {
      _controller.animateTo(-1.0, curve: Curves.easeOut);
      widget.onOpen();
    } else if (velocity > 300 || (velocity.abs() <= 300 && _controller.value > 0.3)) {
      _controller.animateTo(1.0, curve: Curves.easeOut);
      widget.onOpen();
    } else {
      _controller.animateTo(0.0, curve: Curves.easeOut);
      widget.onClose();
    }
  }

  void _onDragCancel() {
    if (!widget.enabled) return;
    _isDragging = false;
    _controller.animateTo(0.0, curve: Curves.easeOut);
    widget.onClose();
  }

  @override
  Widget build(BuildContext context) {
    return ClipRect(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onHorizontalDragStart: _onDragStart,
        onHorizontalDragUpdate: _onDragUpdate,
        onHorizontalDragEnd: _onDragEnd,
        onHorizontalDragCancel: _onDragCancel,
        child: Stack(
          children: [
            // Background action button: revealed behind the shifting tile
            Positioned.fill(
              child: AnimatedBuilder(
                animation: _controller,
                builder: (context, _) {
                  if (_controller.value == 0) return const SizedBox.shrink();
                  if (_controller.value < 0) {
                    final revealWidth = (-_controller.value * _SlideActionRow.actionWidth).clamp(0.0, _SlideActionRow.actionWidth);
                    return Align(
                      alignment: Alignment.centerRight,
                      child: SizedBox(
                        width: revealWidth,
                        height: double.infinity,
                        child: ClipRect(
                          child: OverflowBox(
                            alignment: Alignment.center,
                            minWidth: _SlideActionRow.actionWidth,
                            maxWidth: _SlideActionRow.actionWidth,
                            child: widget.rightAction ?? const SizedBox.shrink(),
                          ),
                        ),
                      ),
                    );
                  } else {
                    final revealWidth = (_controller.value * _SlideActionRow.actionWidth).clamp(0.0, _SlideActionRow.actionWidth);
                    return Align(
                      alignment: Alignment.centerLeft,
                      child: SizedBox(
                        width: revealWidth,
                        height: double.infinity,
                        child: ClipRect(
                          child: OverflowBox(
                            alignment: Alignment.center,
                            minWidth: _SlideActionRow.actionWidth,
                            maxWidth: _SlideActionRow.actionWidth,
                            child: widget.leftAction ?? const SizedBox.shrink(),
                          ),
                        ),
                      ),
                    );
                  }
                },
              ),
            ),
            // Foreground row
            AnimatedBuilder(
              animation: _controller,
              builder: (context, child) {
                return Transform.translate(
                  offset: Offset(_controller.value * _SlideActionRow.actionWidth, 0),
                  child: child,
                );
              },
              child: Material(
                color: widget.tileColor,
                child: widget.child,
              ),
            ),
            // When open, tapping the shifted tile (not the action button) closes the drawer
            AnimatedBuilder(
              animation: _controller,
              builder: (context, _) {
                if (_controller.value == 0) return const SizedBox.shrink();
                return Positioned(
                  left: _controller.value > 0 ? _SlideActionRow.actionWidth : 0,
                  right: _controller.value < 0 ? _SlideActionRow.actionWidth : 0,
                  top: 0,
                  bottom: 0,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: _closeDrawer,
                  ),
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}
