class SessionSnapshot {
  final String? focusedPaneId;
  final List<WorkspaceModel> workspaces;
  final List<TabModel> tabs;
  final List<PaneModel> panes;
  final List<AgentModel> agents;

  SessionSnapshot({
    this.focusedPaneId,
    required this.workspaces,
    required this.tabs,
    required this.panes,
    required this.agents,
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

  /// Where a pane is: its workspace's name.
  String placeOf(PaneModel pane) => workspaces.where((w) => w.id == pane.workspaceId).firstOrNull?.displayName ?? '';

  /// Herdr's resolved workspace label, including any user rename.
  String titleOf(WorkspaceModel ws) => ws.displayName;
}

/// A space's checkout, as git says in its [WorkspaceModel.folder]: its top folder, its repo (the
/// common git folder, the same for every worktree of it) and the repo's name, the branch (null when
/// detached), the commits ahead of and behind its upstream, and whether it's a linked worktree.
typedef GitInfo = ({String top, String repo, String name, String? branch, int ahead, int behind, bool linked});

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

  WorkspaceModel({
    required this.id,
    required this.number,
    required this.label,
    this.name = '',
    this.activeTabId,
    required this.agentStatus,
    this.folder = '',
    this.git,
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

  /// Optional subscription usage and rate limits attached by the bridge.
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
      usage: json['usage'] is Map<String, dynamic> ? AgentUsage.fromJson(json['usage'] as Map<String, dynamic>) : null,
      pinned: json['pinned'] == true,
      parent: json['parent'] as String?,
    );
  }
}

class AgentUsage {
  final String? tierLabel;
  final List<UsageLimit> limits;
  final int? todayTokens;
  final int? todayPrompts;

  AgentUsage({
    this.tierLabel,
    this.limits = const [],
    this.todayTokens,
    this.todayPrompts,
  });

  /// The highest utilization percentage among the primary (Gemini) limits, or
  /// null if no limits. Secondary tiers (Claude/GPT sharing the Antigravity
  /// plan) are still listed in the usage sheet but never drive this number;
  /// when nothing is tagged primary (older bridges), all limits count.
  double? get highestPercent {
    if (limits.isEmpty) return null;
    final primary = limits.where((l) => l.isPrimary).toList();
    final counted = primary.isNotEmpty ? primary : limits;
    return counted.map((l) => l.percent).reduce((a, b) => a > b ? a : b);
  }

  factory AgentUsage.fromJson(Map<String, dynamic> json) {
    return AgentUsage(
      tierLabel: json['tier_label'] ?? json['tierLabel'],
      limits: (json['limits'] as List<dynamic>? ?? [])
          .map((e) => UsageLimit.fromJson(e as Map<String, dynamic>))
          .toList(),
      todayTokens: json['today_tokens'] ?? json['todayTotalTokens'],
      todayPrompts: json['today_prompts'] ?? json['todayPrompts'],
    );
  }
}

class UsageLimit {
  final String label;
  final double percent;
  final String? resetsAt;

  /// False for non-Gemini Antigravity tiers (Claude/GPT): shown in the usage
  /// sheet but excluded from [AgentUsage.highestPercent].
  final bool isPrimary;

  UsageLimit({
    required this.label,
    required this.percent,
    this.resetsAt,
    this.isPrimary = true,
  });

  /// Labels of the secondary tiers sharing an Antigravity plan. Kept in sync
  /// with the bridge's `antigravity_is_secondary` for limits from old bridges
  /// that carry no `primary` flag.
  static bool isPrimaryLabel(String label) {
    final lower = label.toLowerCase();
    return !['claude', 'anthropic', 'gpt', 'openai', 'codex'].any(lower.contains);
  }

  factory UsageLimit.fromJson(Map<String, dynamic> json) {
    var p = (json['percent'] as num?)?.toDouble() ?? 0.0;
    if (p > 1.0) p = p / 100.0;
    final label = json['label'] ?? json['title'] ?? 'Quota';
    return UsageLimit(
      label: label,
      percent: p.clamp(0.0, 1.0),
      resetsAt: json['resets_at'] ?? json['resetsAt'],
      isPrimary: json['primary'] is bool ? json['primary'] as bool : isPrimaryLabel(label),
    );
  }
}

