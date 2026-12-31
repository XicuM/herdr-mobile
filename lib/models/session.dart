import 'dart:typed_data';

class SessionSnapshot {
  final String? focusedPaneId;
  final List<WorkspaceModel> workspaces;
  final List<TabModel> tabs;
  final List<PaneModel> panes;
  final List<AgentModel> agents;
  final List<HibernatedAgent> hibernated;

  SessionSnapshot({
    this.focusedPaneId,
    required this.workspaces,
    required this.tabs,
    required this.panes,
    required this.agents,
    this.hibernated = const [],
  });

  factory SessionSnapshot.fromJson(Map<String, dynamic> json) {
    var rawSnap = json['snapshot'] ?? json;
    return SessionSnapshot(
      focusedPaneId: rawSnap['focused_pane_id'],
      workspaces: (rawSnap['workspaces'] as List<dynamic>? ?? [])
          .map((e) => WorkspaceModel.fromJson(e as Map<String, dynamic>))
          .toList(),
      tabs: (rawSnap['tabs'] as List<dynamic>? ?? []).map((e) => TabModel.fromJson(e as Map<String, dynamic>)).toList(),
      panes:
          (rawSnap['panes'] as List<dynamic>? ?? []).map((e) => PaneModel.fromJson(e as Map<String, dynamic>)).toList(),
      agents: (rawSnap['agents'] as List<dynamic>? ?? [])
          .map((e) => AgentModel.fromJson(e as Map<String, dynamic>))
          .toList(),
    );
  }

  /// The tab's focused pane, or its first.
  String? paneOfTab(String? tabId) {
    final inTab = panes.where((p) => p.tabId == tabId);
    return (inTab.where((p) => p.focused).firstOrNull ?? inTab.firstOrNull)?.id;
  }

  AgentModel? agentOf(String paneId) => agents.where((a) => a.paneId == paneId).firstOrNull;

  HibernatedAgent? hibernatedOf(String paneId) => hibernated.where((h) => h.paneId == paneId).firstOrNull;

  /// Where a pane is: its workspace's name.
  String placeOf(PaneModel pane) => workspaces.where((w) => w.id == pane.workspaceId).firstOrNull?.displayName ?? '';

  /// Herdr's resolved workspace label, including any user rename.
  String titleOf(WorkspaceModel ws) => ws.displayName;
}

/// A space's checkout, as git says in its [WorkspaceModel.folder]: its top folder, its repo (the
/// common git folder, the same for every worktree of it) and the repo's name, the branch (null when
/// detached), the commits ahead of and behind its
/// upstream, whether it's a linked worktree, and the number of files changed since its last commit.
typedef GitInfo = ({
  String top,
  String repo,
  String name,
  String? branch,
  int ahead,
  int behind,
  bool linked,
  int changed,
});

class WorkspaceModel {
  final String id;
  final int number;
  final String label;

  /// Its own name in Herdr, empty when it's named after its folder ([label] then holds that).
  final String name;
  final String? activeTabId;
  final String agentStatus;

  /// Where it is now: its first terminal's folder, else where it was made (empty: its machine's home).
  final String folder;

  /// Its checkout, null outside git or before git has been asked.
  final GitInfo? git;

  /// Its project's logo, found as GitLab does (`logo.png`, `.jpg` or `.gif` in the root of its default branch); null
  /// when there is none or before it has been asked.
  final Uint8List? icon;

  WorkspaceModel({
    required this.id,
    required this.number,
    required this.label,
    this.name = '',
    this.activeTabId,
    required this.agentStatus,
    this.folder = '',
    this.git,
    this.icon,
  });

  String get displayName => label.isNotEmpty ? label : 'workspace $number';

  factory WorkspaceModel.fromJson(Map<String, dynamic> json) => WorkspaceModel(
        id: json['workspace_id'] ?? '',
        number: json['number'] ?? 0,
        label: json['label'] ?? '',
        activeTabId: json['active_tab_id'],
        agentStatus: json['agent_status'] ?? 'unknown',
      );
}

class TabModel {
  final String id;
  final String workspaceId;
  final int number;

  /// The name a person gave the tab: the Herdr app's name, or a phone tab's `herdr-mobile.tab_name`.
  final String label;
  final String agentStatus;

  TabModel({
    required this.id,
    required this.workspaceId,
    required this.number,
    required this.label,
    required this.agentStatus,
  });

  String get displayName => label.isNotEmpty ? label : 'Tab $number';

  factory TabModel.fromJson(Map<String, dynamic> json) {
    return TabModel(
      id: json['tab_id'] ?? '',
      workspaceId: json['workspace_id'] ?? '',
      number: json['number'] ?? 0,
      label: json['label'] ?? '',
      agentStatus: json['agent_status'] ?? 'unknown',
    );
  }
}

class PaneModel {
  final String id;
  final String workspaceId;
  final String tabId;
  final bool focused;
  final String terminalTitle;
  final String agentStatus;

  /// The name a person gave its pane (`pane.rename`), else empty.
  final String name;

  PaneModel({
    required this.id,
    required this.workspaceId,
    required this.tabId,
    required this.focused,
    required this.terminalTitle,
    required this.agentStatus,
    this.name = '',
  });

  factory PaneModel.fromJson(Map<String, dynamic> json) {
    // Agents tag their titles their own way: OpenCode's "OC | " in front, Grok's " - grok" after. Claude
    // Code's title before its first summary, and Codex's (the folder it runs in), say nothing.
    final String raw = json['title'] ?? json['terminal_title_stripped'] ?? json['terminal_title'] ?? '';
    final title = raw.replaceFirst(RegExp(r'^OC \| '), '').replaceFirst(RegExp(r' - grok$'), '');
    final String cwd = json['cwd'] ?? '';
    return PaneModel(
      id: json['pane_id'] ?? '',
      workspaceId: json['workspace_id'] ?? '',
      tabId: json['tab_id'] ?? '',
      focused: json['focused'] ?? false,
      terminalTitle: title == 'Claude Code' || cwd.isNotEmpty && title == cwd.split('/').last ? '' : title,
      agentStatus: json['agent_status'] ?? 'unknown',
      name: json['name'] ?? '',
    );
  }
}

class AgentModel {
  final String name;
  final String paneId;
  final String status;

  /// While idle after completing work (not after an interrupt), the `state_change_seq` of that change, so it
  /// rises with each completion whether or not the pane was viewed; null otherwise.
  final int? completionSeq;

  /// Bumped by herdr each time the agent's status changes.
  final int? stateChangeSeq;

  /// Its account's usage, from herdr-usage on its machine, if it's there.
  final AgentUsage? usage;

  /// Pinned to the top of the list, on every Herdr client (`herdr.pinned`).
  final bool pinned;

  /// The terminal (its local address) of the agent that started this one, for a sub-agent.
  final String? parent;

  AgentModel({
    required this.name,
    required this.paneId,
    required this.status,
    this.completionSeq,
    this.stateChangeSeq,
    this.usage,
    this.pinned = false,
    this.parent,
  });

  factory AgentModel.fromJson(Map<String, dynamic> json) {
    return AgentModel(
      // `name` is a name the user gave the pane, when there is one.
      name: json['agent'] ?? json['name'] ?? '',
      paneId: json['pane_id'] ?? '',
      status: json['status'] ?? json['agent_status'] ?? 'unknown',
      completionSeq: json['completion_seq'],
      stateChangeSeq: json['state_change_seq'],
      usage: json['usage'] is Map ? AgentUsage.fromJson(json['usage']) : null,
      pinned: json['pinned'] == true,
      parent: json['parent'] as String?,
    );
  }
}

/// An agent hibernated (or ended by a restart with its session recorded) in a live terminal, matching
/// herdr-agents-plus's `hibernate.*` and `resume.*` labels.
class HibernatedAgent {
  final String paneId;
  final String agentKey;
  final String agentName;
  final String command;
  final String? title;

  /// Epoch milliseconds when hibernated; 0 when ended by a restart.
  final int sleepAt;
  final String workspaceId;
  final String tabId;
  final String placeName;

  const HibernatedAgent({
    required this.paneId,
    required this.agentKey,
    required this.agentName,
    required this.command,
    this.title,
    this.sleepAt = 0,
    this.workspaceId = '',
    this.tabId = '',
    this.placeName = '',
  });
}

/// An account's usage as herdr-usage gives it (its mod keeps the same in `shared.json`, `herdr-usage.v1`).
class AgentUsage {
  final String? tierLabel;
  final List<UsageLimit> limits;
  final int? todayTokens;
  final int? todayPrompts;
  final double? todayCost;
  final int? weekTokens;
  final int? weekPrompts;
  final double? weekCost;
  final double? monthCost;

  /// "1 limit reset available · expires 22 Oct", when Claude or Codex offers one.
  final String? resetNote;

  /// When its numbers were read (its limits', when a read lost them), in ms since the epoch.
  final int? readAt;

  /// The last read failed, so these are the last good numbers.
  final bool failed;

  AgentUsage({
    this.tierLabel,
    this.limits = const [],
    this.todayTokens,
    this.todayPrompts,
    this.todayCost,
    this.weekTokens,
    this.weekPrompts,
    this.weekCost,
    this.monthCost,
    this.resetNote,
    this.readAt,
    this.failed = false,
  });

  /// Dimmed, as the mod's: a failed read, or one over 15 minutes old.
  bool get stale =>
      failed || (readAt != null && DateTime.now().millisecondsSinceEpoch - readAt! >= 15 * 60000);

  /// The highest share used among the headline limits, or null. Antigravity's Claude/GPT tiers, extra usage,
  /// credits and balances aren't the headline, and a window whose reset has passed isn't a reading.
  double? get highestPercent {
    final counted = limits.where((l) => l.isPrimary && l.onBar && l.title == null && !l.expired);
    return counted.isEmpty ? null : counted.map((l) => l.percent).reduce((a, b) => a > b ? a : b);
  }

  /// A `herdr-usage.v1` entry: `{at, usage, limitsAt, failed}`.
  factory AgentUsage.fromJson(Map json) {
    final u = json['usage'] as Map? ?? const {};
    double? money(Object? v) => v is num && v > 0 ? v.toDouble() : null;
    return AgentUsage(
      tierLabel: u['tier_label'],
      limits: [for (final l in u['limits'] as List? ?? const []) if (l is Map && l['percent'] is num) UsageLimit.fromJson(l)],
      todayTokens: u['today_tokens'],
      todayPrompts: u['today_prompts'],
      todayCost: money(u['today_cost']),
      weekTokens: u['week_tokens'],
      weekPrompts: u['week_prompts'],
      weekCost: money(u['week_cost']),
      monthCost: money(u['month_cost']),
      resetNote: u['reset_note'],
      readAt: (json['limitsAt'] ?? json['at']) as int?,
      failed: json['failed'] == true,
    );
  }
}

class UsageLimit {
  final String label;
  final double percent;
  final String? resetsAt;

  /// False for Antigravity's Claude/GPT tiers: shown, but not the headline.
  final bool isPrimary;

  /// False for extra usage and credits: shown in the sheet, but not the headline.
  final bool onBar;

  /// What it shows in place of a share, for a balance (`$12.34`).
  final String? title;

  /// "$3.10 of $50", "120 of 300".
  final String? detail;

  /// The window's length, when known.
  final Duration? window;

  UsageLimit({
    required this.label,
    required this.percent,
    this.resetsAt,
    this.isPrimary = true,
    this.onBar = true,
    this.title,
    this.detail,
    this.window,
  });

  DateTime? get _resets => resetsAt == null ? null : DateTime.tryParse(resetsAt!);

  /// Its reset has passed: unknown until the next reading, never a guessed 0%.
  bool get expired => _resets?.isBefore(DateTime.now()) ?? false;

  /// How much of the window has passed, from its length and reset, or null.
  double? get elapsed {
    final end = _resets;
    final length = window ?? _windowOf(label);
    if (end == null || length == null) return null;
    return (1 - end.difference(DateTime.now()).inSeconds / length.inSeconds).clamp(0.0, 1.0);
  }

  static Duration? _windowOf(String label) {
    if (RegExp(r'5[- ]?h(our)?\b|session', caseSensitive: false).hasMatch(label)) return const Duration(hours: 5);
    if (RegExp(r'weekly|7-day', caseSensitive: false).hasMatch(label)) return const Duration(days: 7);
    return null;
  }

  factory UsageLimit.fromJson(Map json) => UsageLimit(
        label: json['label'] ?? 'Quota',
        percent: (json['percent'] as num).toDouble().clamp(0.0, 1.0),
        resetsAt: json['resets_at'],
        isPrimary: json['primary'] != false,
        onBar: json['bar'] != false,
        title: json['title'],
        detail: json['detail'],
        window: json['duration_s'] is num ? Duration(seconds: (json['duration_s'] as num).toInt()) : null,
      );
}

