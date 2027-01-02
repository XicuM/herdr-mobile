import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:markdown/markdown.dart' as md;
import '../../l10n/l10n.dart';
import '../../models/agent_status.dart';
import '../../models/transcript.dart';
import '../../services/attached_image.dart';
import '../../services/chat_feed.dart';
import '../../services/outbox.dart';
import '../../services/question_answer.dart';
import 'agent_avatar.dart';
import 'file_card.dart';

const _mono = 'MesloLGS Nerd Font Mono';

/// The pictures on the agent's computer that its chat shows: by path, and by the item (`of`) showing them.
class ChatPictures {
  const ChatPictures({required this.cached, required this.load});
  final Uint8List? Function(String path, String of) cached;
  final Future<Uint8List?> Function(String path, String of) load;
}

/// Scrolls the chat on screen from outside it.
class ChatScroller {
  _ChatViewState? _chat;

  /// By [n] screens, back when positive.
  void pages(double n) {
    final scroll = _chat?._scroll;
    if (scroll == null || !scroll.hasClients) return;
    final p = scroll.position;
    scroll.jumpTo((p.pixels + n * p.viewportDimension).clamp(p.minScrollExtent, p.maxScrollExtent));
  }

  /// To the earliest loaded.
  void toOldest() {
    final scroll = _chat?._scroll;
    if (scroll != null && scroll.hasClients) scroll.jumpTo(scroll.position.maxScrollExtent);
  }

  void toLatest() => _chat?._toLatest();
}

/// An agent's conversation, as chat apps for models lay it out: what the person said in bubbles on the right,
/// and the agent's replies and commands straight on the terminal's own [background].
class ChatView extends StatefulWidget {
  final ChatFeed feed;
  final String? status;
  final ChatOptions options;

  /// The background shells it has running, by task id.
  final Map<String, String> shells;

  /// Why what's shown may be old, while the agent's terminal is out of reach.
  final String? offline;
  final Color background;

  /// A link was tapped: an address, or a file's path on the agent's machine.
  final void Function(String url) onOpenUrl;
  final VoidCallback onTerminal;
  final void Function(String text) onRetry;
  final void Function(PendingMessage pending) onSendNow;

  /// Sends the stop key to the running agent.
  final VoidCallback? onStop;

  /// Whether a stop request is currently in flight for this agent.
  final bool stopping;

  /// Puts a message of the person's back in the message box, from its menu.
  final void Function(String text, List<ChatAttachment> attachments)? onEdit;

  /// A message was copied from its menu.
  final VoidCallback? onCopied;
  final Future<bool> Function(QuestionPrompt prompt, List<QuestionAnswer> answers)? onAnswerQuestion;
  final Uint8List? Function(String path)? cachedAttachment;
  final Future<Uint8List?> Function(String path)? loadAttachment;
  final void Function(ChatAttachment attachment, Uint8List? bytes)? onOpenAttachment;

  /// How to get the pictures in its replies and the ones it looked at.
  final ChatPictures? pictures;

  /// What the agent sent, shown where it did.
  final ChatFiles? files;

  /// The buttons under its last reply that read it aloud, given what they'd read.
  final Widget Function(String text)? readAloud;

  /// Scrolls it from the keyboard's shortcuts.
  final ChatScroller? scroller;

  const ChatView({
    super.key,
    required this.feed,
    required this.status,
    this.options = const ChatOptions(),
    this.shells = const {},
    this.offline,
    required this.background,
    required this.onOpenUrl,
    required this.onTerminal,
    required this.onRetry,
    required this.onSendNow,
    this.onStop,
    this.stopping = false,
    this.onEdit,
    this.onCopied,
    this.onAnswerQuestion,
    this.cachedAttachment,
    this.loadAttachment,
    this.onOpenAttachment,
    this.pictures,
    this.files,
    this.readAloud,
    this.scroller,
  });

  @override
  State<ChatView> createState() => _ChatViewState();
}

class _ChatViewState extends State<ChatView> {
  final _scroll = ScrollController();

  /// While scrolled back, the last item that was there: later ones wait, so what's being read stays put.
  String? _heldAt;

  /// The message jumped to, which the list is laid out from, at its top: heights further off aren't known, so
  /// scrolling to one would be a guess. Null at the latest, laid out from its foot.
  String? _anchor;
  final _older = GlobalKey();

  /// The items built now, to tell which of the person's messages is on screen.
  final _built = <String, BuildContext>{};
  final _area = GlobalKey();
  final _current = ValueNotifier<String?>(null);
  String _lastSession = '';

  @override
  void initState() {
    super.initState();
    _lastSession = widget.feed.session;
    _scroll.addListener(_onScroll);
    widget.scroller?._chat = this;
  }

  @override
  void didUpdateWidget(ChatView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.scroller != widget.scroller) {
      if (oldWidget.scroller?._chat == this) oldWidget.scroller!._chat = null;
      widget.scroller?._chat = this;
    }
    if (oldWidget.feed != widget.feed) {
      _lastSession = widget.feed.session;
      _heldAt = null;
      _anchor = null;
      _current.value = null;
    }
    if (oldWidget.status != 'blocked' && widget.status == 'blocked' && widget.offline == null) {
      widget.feed.poll();
    }
  }

  @override
  void dispose() {
    if (widget.scroller?._chat == this) widget.scroller!._chat = null;
    _scroll.dispose();
    _current.dispose();
    super.dispose();
  }

  void _onScroll() {
    final p = _scroll.position;
    if (_moving || !p.hasContentDimensions) return;
    _findCurrent();
    final back = p.pixels - p.minScrollExtent > 80;
    if (back && _heldAt == null && _items.isNotEmpty) setState(() => _heldAt = _items.last.id);
    if (!back && _heldAt != null) setState(() => _heldAt = null);
    if (_scroll.position.extentAfter < 400 && widget.offline == null) widget.feed.loadEarlier();
  }

  /// What the options leave of the conversation, and the files sent in it.
  List<ChatItem> get _items =>
      placeFiles(widget.options.apply(widget.feed.items), widget.files?.list ?? const []).items;

  /// Laid out from elsewhere in this frame: until it's done, the position is measured by the old layout.
  bool _moving = false;

  void _toLatest() => _layOutFrom(null);

  void _layOutFrom(String? id) {
    setState(() {
      _anchor = id;
      if (id == null) _heldAt = null;
      _moving = true;
    });
    if (_scroll.hasClients) _scroll.jumpTo(0);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _moving = false;
      if (!mounted || !_scroll.hasClients) return;
      // Too near the end to reach the top: the latest is where it shows.
      if (_anchor != null && _scroll.position.minScrollExtent >= 0) return _toLatest();
      _onScroll();
    });
  }

  /// Puts the message [id] at the top.
  void _jumpTo(String id) => _layOutFrom(id);

  /// Back at the foot of a list laid out from a message: from the foot again, which looks the same. Once the
  /// scroll is over, since it can't be moved under a finger.
  bool _onScrollEnd(ScrollEndNotification n) {
    if (n.depth == 0 && _anchor != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _anchor == null || !_scroll.hasClients) return;
        final p = _scroll.position;
        if (!p.isScrollingNotifier.value && p.pixels - p.minScrollExtent < 1) _toLatest();
      });
      WidgetsBinding.instance.ensureVisualUpdate();
    }
    return false;
  }

  bool _finding = false;

  /// Works out, once laid out, whose message the top of the screen belongs to; at the end of the chat, the
  /// latest, which may be too near it to ever reach the top.
  void _findCurrent() {
    if (_finding || !widget.options.rail) return;
    _finding = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _finding = false;
      final area = mounted ? _area.currentContext?.findRenderObject() : null;
      if (area is! RenderBox || !area.hasSize) return;
      final p = _scroll.hasClients ? _scroll.position : null;
      final atEnd = p != null && p.hasContentDimensions && p.pixels - p.minScrollExtent < 1;
      final top = area.localToGlobal(Offset.zero).dy;
      final showing = <String>{
        for (final e in _built.entries)
          if (e.value.findRenderObject() case final RenderBox b when b.attached && b.hasSize)
            if (b.localToGlobal(Offset.zero).dy < top + area.size.height && b.localToGlobal(Offset(0, b.size.height)).dy > top + 24) e.key,
      };
      String? mine;
      for (final i in _items) {
        if (i is ChatMessage && i.mine && !i.queued) mine = i.id;
        if (!atEnd && showing.contains(i.id)) break;
      }
      _current.value = mine;
    });
  }

  @override
  Widget build(BuildContext context) {
    final base = Theme.of(context);
    // The terminal's background may be dark in a light theme, or light in a dark one: text follows it.
    final brightness = ThemeData.estimateBrightnessForColor(widget.background);
    final theme = brightness == base.brightness
        ? base
        : base.copyWith(
            brightness: brightness,
            colorScheme: ColorScheme.fromSeed(seedColor: base.colorScheme.primary, brightness: brightness),
            textTheme: base.textTheme.apply(
              bodyColor: brightness == Brightness.dark ? Colors.white : Colors.black,
              displayColor: brightness == Brightness.dark ? Colors.white : Colors.black,
            ),
          );
    final media = MediaQuery.of(context);
    final scale = widget.options.textScale;
    return Theme(
      data: theme,
      child: MediaQuery(
        // On top of the system's own text size.
        data: scale == 1 ? media : media.copyWith(textScaler: TextScaler.linear(media.textScaler.scale(16) / 16 * scale)),
        child: Material(
          color: widget.background,
          child: ListenableBuilder(listenable: widget.feed, builder: (context, _) => _body(context)),
        ),
      ),
    );
  }

  Widget _body(BuildContext context) {
    final feed = widget.feed;
    if (feed.session != _lastSession || feed.state == ChatState.empty) {
      _lastSession = feed.session;
      _heldAt = null;
      _anchor = null;
      if (_current.value != null) _current.value = null;
    }
    final sending = [for (final p in feed.pending) if (!p.queued) _pending(context, p)];
    switch (feed.state) {
      case ChatState.loading when widget.offline != null:
        return _notice(context, const Icon(Icons.wifi_off), context.l10n.chatNotOnPhone,
            context.l10n.chatNotOnPhoneBody);
      case ChatState.loading:
        return const Center(child: CircularProgressIndicator());
      case ChatState.unavailable:
        return _notice(context, const Icon(Icons.speaker_notes_off_outlined), context.l10n.chatCantShow, feed.reason);
      case ChatState.empty when sending.isEmpty && !feed.resetting && widget.status != 'blocked':
        return _notice(context, AgentIcon(name: feed.format.displayName, size: 48), context.l10n.chatNew,
            context.l10n.chatNewBody(feed.format.displayName), terminal: false);
      case ChatState.empty || ChatState.ready:
        break;
    }
    final activeQuestion =
        widget.status == 'blocked' && widget.offline == null ? activeQuestionIn(feed.items) : null;
    var items = activeQuestion == null
        ? _items
        : [for (final i in _items) if (i.id != activeQuestion.command.id) i];
    var waiting = 0, newFile = false;
    if (_heldAt case final id?) {
      final i = items.lastIndexWhere((x) => x.id == id);
      if (i >= 0) {
        waiting = items.length - i - 1;
        newFile = items.skip(i + 1).any((x) => x is ChatFile);
        items = items.sublist(0, i + 1);
      }
    }
    // What it says while it works isn't its reply yet.
    final aloud = widget.readAloud == null || sending.isNotEmpty || feed.resetting || widget.status == 'working'
        ? null
        : toSpeak(feed.items, asking: activeQuestion != null);
    final foot = <Widget>[
      if (aloud != null && activeQuestion == null)
        Align(alignment: Alignment.centerRight, child: widget.readAloud!(aloud)),
      ...sending,
      if (feed.resetting && widget.offline == null) _working(context, 'working', context.l10n.chatStartingNew),
      if (activeQuestion != null)
        _QuestionCard(
          key: ValueKey('question:${activeQuestion.command.id}'),
          prompt: activeQuestion,
          agentName: feed.format.displayName,
          onSubmit: widget.onAnswerQuestion,
          onTerminal: widget.onTerminal,
        )
      else if (widget.status == 'blocked')
        _needsYou(context),
      if (aloud != null && activeQuestion != null)
        Align(alignment: Alignment.centerRight, child: widget.readAloud!(aloud)),
      if (widget.shells.isNotEmpty) _shells(context),
      // Out of reach, whether it still runs isn't known.
      if (widget.status == 'working' && !feed.resetting && widget.offline == null)
        _working(context, 'working', context.l10n.statusWorking, allowStop: true),
      if (widget.status == 'monitoring' && widget.shells.isEmpty && widget.offline == null) _working(context, 'monitoring', context.l10n.statusMonitoring),
    ];
    // Whole conversation, what waits below included; one message is nowhere to jump.
    final mine = [
      if (widget.options.rail)
        for (final i in _items)
          if (i is ChatMessage && i.mine && !i.queued) i
    ];
    final marks = mine.length > 1 ? mine : const <ChatMessage>[];
    _findCurrent();
    return Column(
      children: [
        if (widget.offline case final why?)
          _Banner(icon: Icons.wifi_off, text: why, onTerminal: widget.onTerminal)
        else if (feed.stale)
          _Banner(icon: Icons.sync_problem, text: context.l10n.chatNotUpdating, onTerminal: widget.onTerminal),
        Expanded(
          child: Stack(
            children: [
              LayoutBuilder(
                key: _area,
                builder: (context, box) =>
                    _list(context, box.maxWidth, items, foot, marks.isNotEmpty),
              ),
              if (marks.isNotEmpty)
                Positioned.fill(child: _Rail(marks: marks, current: _current, onJump: _jumpTo)),
              if (_heldAt != null)
                Positioned(
                  bottom: 12,
                  left: 0,
                  right: 0,
                  child: Center(
                    child: waiting > 0
                        ? FloatingActionButton.extended(
                            onPressed: _toLatest, icon: const Icon(Icons.arrow_downward), label: Text(newFile ? context.l10n.chatNewFile : context.l10n.chatNewCount(waiting)))
                        : FloatingActionButton.small(
                            tooltip: context.l10n.chatToLatest, onPressed: _toLatest, child: const Icon(Icons.arrow_downward)),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _list(
    BuildContext context,
    double width,
    List<ChatItem> items,
    List<Widget> foot,
    bool rail,
  ) {
    final feed = widget.feed;
    final found = _anchor == null ? -1 : items.indexWhere((i) => i.id == _anchor);
    // Items from [split] on are below the point the list is laid out from.
    final split = found < 0 ? items.length : found;
    // No wider than reads well, on a tablet.
    final side = math.max(16.0, (width - 760) / 2);
    final padding = EdgeInsets.only(left: side, right: rail ? math.max(side, _Rail.width + 4) : side);

    Widget itemAt(int at) {
      final item = items[at];
      return _Built(
        key: ValueKey(item.id),
        id: item.id,
        built: _built,
        child: _PictureScope(
          pictures: widget.pictures,
          of: item.id,
          offline: widget.offline != null,
          onOpen: widget.onOpenAttachment,
          child: _Item(
            item,
            agentName: feed.format.displayName,
            onOpenUrl: widget.onOpenUrl,
            cachedAttachment: widget.cachedAttachment,
            loadAttachment: widget.loadAttachment,
            onOpenAttachment: widget.onOpenAttachment,
            onEdit: widget.onEdit,
            onCopied: widget.onCopied,
            offline: widget.offline != null,
            files: widget.files,
          ),
        ),
      );
    }

    int? indexOf(Key key) {
      if (key is! ValueKey<String>) return null;
      final i = items.lastIndexWhere((x) => x.id == key.value);
      return i < 0 ? null : i;
    }

    final anchored = found >= 0;
    final above = anchored ? 0 : foot.length; // at the latest, the foot is part of what's laid out upwards
    return SelectionArea(
      // From the bottom up, so it opens on the latest and earlier pages don't move it.
      child: NotificationListener<ScrollEndNotification>(
        onNotification: _onScrollEnd,
        child: CustomScrollView(
        controller: _scroll,
        reverse: true,
        center: _older,
        anchor: anchored ? 1 : 0,
        slivers: [
          SliverPadding(
            padding: padding.copyWith(bottom: anchored ? 12 : 0),
            sliver: SliverList(
              delegate: SliverChildBuilderDelegate(
                (context, i) => split + i < items.length ? itemAt(split + i) : foot[split + i - items.length],
                childCount: anchored ? items.length - split + foot.length : 0,
                findChildIndexCallback: (key) => switch (indexOf(key)) { final i? when i >= split => i - split, _ => null },
              ),
            ),
          ),
          SliverPadding(
            key: _older,
            padding: padding.copyWith(top: 12, bottom: anchored ? 0 : 12),
            sliver: SliverList(
              delegate: SliverChildBuilderDelegate(
                (context, i) {
                  if (i < above) return foot[above - 1 - i];
                  final at = split - 1 - (i - above);
                  if (at >= 0) return itemAt(at);
                  if (!feed.hasEarlier) return const SizedBox.shrink();
                  return Center(
                    child: TextButton(
                      onPressed: feed.loadingEarlier || widget.offline != null ? null : feed.loadEarlier,
                      child: Text(feed.loadingEarlier
                          ? context.l10n.commonLoading
                          : widget.offline != null
                              ? context.l10n.chatConnectForEarlier
                              : context.l10n.chatLoadEarlier),
                    ),
                  );
                },
                childCount: above + split + 1,
                findChildIndexCallback: (key) => switch (indexOf(key)) { final i? when i < split => above + split - 1 - i, _ => null },
              ),
            ),
          ),
        ],
      ),
      ),
    );
  }

  Widget _notice(BuildContext context, Widget icon, String title, String text, {bool terminal = true}) => Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              IconTheme(
                data: IconThemeData(size: 48, color: Theme.of(context).colorScheme.onSurfaceVariant),
                child: icon,
              ),
              const SizedBox(height: 12),
              Text(title, style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: 8),
              Text(text, textAlign: TextAlign.center),
              if (terminal) ...[
                const SizedBox(height: 16),
                FilledButton.tonalIcon(
                    onPressed: widget.onTerminal, icon: const Icon(Icons.terminal), label: Text(context.l10n.homeOpenTerminal)),
              ],
            ],
          ),
        ),
      );

  /// What runs on in the background, where its turn may be over.
  Widget _shells(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Card.filled(
      color: scheme.surfaceContainer,
      margin: const EdgeInsets.symmetric(vertical: 8),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(context.l10n.chatRunningInBackground, style: theme.textTheme.labelLarge?.copyWith(color: scheme.onSurfaceVariant)),
            for (final title in widget.shells.values)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Row(children: [
                  const StatusGlyph('monitoring', size: 20),
                  const SizedBox(width: 16),
                  Expanded(child: Text(title, style: theme.textTheme.bodyLarge)),
                ]),
              ),
          ],
        ),
      ),
    );
  }

  Widget _working(BuildContext context, String status, String text, {bool allowStop = false}) {
    final canStop = allowStop && status == 'working' && widget.onStop != null;
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 12),
      child: Row(children: [
        StatusGlyph(status, size: 20),
        const SizedBox(width: 12),
        Text(
          canStop && widget.stopping ? context.l10n.chatStopping : text,
          style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
        ),
        if (canStop) ...[
          const Spacer(),
          TextButton.icon(
            style: TextButton.styleFrom(
              visualDensity: VisualDensity.compact,
              foregroundColor: scheme.error,
            ),
            onPressed: widget.stopping ? null : widget.onStop,
            icon: const Icon(Icons.stop_rounded, size: 18),
            label: Text(context.l10n.commonStop),
          ),
        ],
      ]),
    );
  }

  Widget _needsYou(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Card.filled(
      color: scheme.errorContainer,
      margin: const EdgeInsets.symmetric(vertical: 8),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(children: [
              Icon(Icons.front_hand_outlined, color: scheme.onErrorContainer),
              const SizedBox(width: 16),
              Expanded(
                child: Text(context.l10n.chatAgentNeedsYou(widget.feed.format.displayName),
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(color: scheme.onErrorContainer)),
              ),
            ]),
            const SizedBox(height: 8),
            Text(context.l10n.chatAskingInTerminal,
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: scheme.onErrorContainer)),
            const SizedBox(height: 16),
            Align(
              alignment: Alignment.centerRight,
              child: FilledButton(
                style: FilledButton.styleFrom(backgroundColor: scheme.error, foregroundColor: scheme.onError),
                onPressed: widget.onTerminal,
                child: Text(context.l10n.commonAnswer),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _pending(BuildContext context, PendingMessage p) {
    Widget bubble() => Opacity(
          opacity: 0.6,
          child: _Bubble(
            p.text,
            cachedAttachment: widget.cachedAttachment,
            loadAttachment: widget.loadAttachment,
            onOpenAttachment: widget.onOpenAttachment,
            // One that failed leaves the chat for the box; one on its way may still arrive.
            onEdit: p.error == null || widget.onEdit == null
                ? null
                : (text, attachments) {
                    widget.feed.discard(p, keepFiles: true);
                    widget.onEdit!(text, attachments);
                  },
            onCopied: widget.onCopied,
            offline: widget.offline != null,
          ),
        );
    if (p.queued) {
      final disabled = widget.offline != null || widget.status == 'blocked';
      return Column(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          bubble(),
          Text(context.l10n.commonQueued, style: Theme.of(context).textTheme.bodySmall),
          Wrap(children: [
            TextButton(onPressed: disabled ? null : () => widget.onSendNow(p), child: Text(context.l10n.commonSendNow)),
            TextButton(onPressed: () => widget.feed.discard(p), child: Text(context.l10n.commonDismiss)),
          ]),
        ],
      );
    }
    final scheme = Theme.of(context).colorScheme;
    final trouble = p.error ?? (widget.feed.isLate(p) ? context.l10n.chatNotConfirmed : null);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        bubble(),
        if (trouble == null)
          Row(mainAxisSize: MainAxisSize.min, children: [
            // One waiting for a connection or still uploading its files can still be taken back.
            if (!p.sent && (widget.offline != null || (!p.tried && Outbox.refsIn(p.text).isNotEmpty)))
              TextButton(onPressed: () => widget.feed.discard(p), child: Text(context.l10n.commonDismiss)),
            Text(
                p.sent
                    ? context.l10n.chatSent
                    : widget.offline != null
                        ? context.l10n.chatWaitingForConnection
                        : context.l10n.commonSending,
                style: Theme.of(context).textTheme.bodySmall),
            const SizedBox(width: 4),
            Icon(p.sent ? Icons.check : Icons.schedule, size: 14, color: scheme.onSurfaceVariant),
          ])
        else ...[
          Text(trouble,
              textAlign: TextAlign.end, style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: scheme.error)),
          Wrap(children: [
            TextButton(onPressed: widget.onTerminal, child: Text(context.l10n.commonTerminal)),
            TextButton(
              onPressed: () {
                widget.feed.discard(p, keepFiles: true);
                widget.onRetry(p.text);
              },
              child: Text(context.l10n.commonSendAgain),
            ),
            TextButton(onPressed: () => widget.feed.discard(p), child: Text(context.l10n.commonDismiss)),
          ]),
        ],
      ],
    );
  }
}

/// Notes in [built] that [id] is laid out, while it is.
class _Built extends StatefulWidget {
  const _Built({super.key, required this.id, required this.built, required this.child});
  final String id;
  final Map<String, BuildContext> built;
  final Widget child;

  @override
  State<_Built> createState() => _BuiltState();
}

class _BuiltState extends State<_Built> {
  @override
  void initState() {
    super.initState();
    widget.built[widget.id] = context;
  }

  @override
  void dispose() {
    if (widget.built[widget.id] == context) widget.built.remove(widget.id);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// A mark on the right for each of the person's messages, the one being read longer: a tap jumps to the
/// nearest, and sliding along them shows each until it's let go.
class _Rail extends StatefulWidget {
  const _Rail({required this.marks, required this.current, required this.onJump});
  final List<ChatMessage> marks;
  final ValueNotifier<String?> current;
  final void Function(String id) onJump;

  static const width = 28.0;

  @override
  State<_Rail> createState() => _RailState();
}

class _RailState extends State<_Rail> {
  static const _pad = 16.0; // around the marks, for a finger
  int? _at; // the mark under the finger

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, box) {
        final marks = widget.marks;
        final n = marks.length;
        final theme = Theme.of(context);
        final scheme = theme.colorScheme;
        final room = math.max(0.0, box.maxHeight - 2 * _pad - 32);
        final gap = math.min(16.0, room / n);
        if (gap <= 0) return const SizedBox.shrink();
        final height = gap * n + 2 * _pad;
        final top = (box.maxHeight - height) / 2;
        final right = math.max(0.0, (box.maxWidth - 760) / 2 - _Rail.width);
        int nearest(double y) => ((y - _pad) / gap).floor().clamp(0, n - 1);
        void slide(double y) {
          final at = nearest(y);
          if (at == _at) return;
          HapticFeedback.selectionClick();
          setState(() => _at = at);
        }

        void jump(int at) {
          setState(() => _at = null);
          widget.onJump(marks[at].id);
        }

        return Stack(
          children: [
            Positioned(
              right: right,
              top: top,
              width: _Rail.width,
              height: height,
              child: ValueListenableBuilder(
                valueListenable: widget.current,
                builder: (context, id, _) {
                  final now = marks.indexWhere((m) => m.id == id);
                  return Semantics(
                    label: context.l10n.chatYourMessages,
                    value: now < 0 ? null : context.l10n.chatRailPosition(now + 1, n),
                    // None until the current one is known: a step needs somewhere to start.
                    increasedValue: now < 0 ? null : context.l10n.chatRailPosition(math.min(now + 2, n), n),
                    decreasedValue: now < 0 ? null : context.l10n.chatRailPosition(math.max(now, 1), n),
                    onIncrease: now >= 0 && now < n - 1 ? () => jump(now + 1) : null,
                    onDecrease: now > 0 ? () => jump(now - 1) : null,
                    child: GestureDetector(
                      key: const ValueKey('message marks'),
                      behavior: HitTestBehavior.opaque,
                      onTapUp: (d) => jump(nearest(d.localPosition.dy)),
                      onVerticalDragStart: (d) => slide(d.localPosition.dy),
                      onVerticalDragUpdate: (d) => slide(d.localPosition.dy),
                      onVerticalDragEnd: (_) => _at == null ? null : jump(_at!),
                      onVerticalDragCancel: () => setState(() => _at = null),
                      child: CustomPaint(
                        painter: _Marks(n, gap, _pad, now, _at, scheme.outline, scheme.primary),
                      ),
                    ),
                  );
                },
              ),
            ),
            if (_at case final at? when at < n)
              Positioned(
                left: 48,
                right: right + _Rail.width + 8,
                top: (top + _pad + gap * (at + 0.5) - 36).clamp(8.0, math.max(8.0, box.maxHeight - 80)),
                child: IgnorePointer(
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: Material(
                      color: scheme.inverseSurface,
                      elevation: 3,
                      borderRadius: BorderRadius.circular(12),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                        child: Text(
                          () {
                            final parsed = extractMessageAttachments(marks[at].text, extra: marks[at].attachments);
                            if (parsed.text.isNotEmpty) return parsed.text;
                            if (parsed.attachments.isNotEmpty) return parsed.attachments.map((a) => a.name).join(', ');
                            return context.l10n.chatImage;
                          }(),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onInverseSurface),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        );
      });
}

class _Marks extends CustomPainter {
  _Marks(this.n, this.gap, this.pad, this.now, this.at, this.color, this.active);
  final int n;
  final double gap, pad;
  final int now;
  final int? at;
  final Color color, active;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..strokeCap = StrokeCap.round
      ..strokeWidth = 2;
    // So many that they'd touch: only some are drawn, though each can still be reached.
    final step = math.max(1, (5 / gap).ceil());
    void mark(int i, double length, Color c) {
      final y = pad + gap * (i + 0.5);
      canvas.drawLine(Offset(size.width - 8, y), Offset(size.width - 8 - length, y), paint..color = c);
    }

    for (var i = 0; i < n; i += step) {
      if (i != now && i != at) mark(i, 8, color);
    }
    if (now >= 0) mark(now, 14, active);
    if (at case final i? when i != now) mark(i, 14, active);
  }

  @override
  bool shouldRepaint(_Marks o) =>
      o.n != n || o.gap != gap || o.now != now || o.at != at || o.color != color || o.active != active;
}

class _Banner extends StatelessWidget {
  const _Banner({required this.icon, required this.text, required this.onTerminal});
  final IconData icon;
  final String text;
  final VoidCallback onTerminal;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ColoredBox(
      color: scheme.errorContainer,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Row(children: [
          Icon(icon, size: 18, color: scheme.onErrorContainer),
          const SizedBox(width: 8),
          Expanded(child: Text(text, style: TextStyle(color: scheme.onErrorContainer))),
          TextButton(onPressed: onTerminal, child: Text(context.l10n.commonTerminal)),
        ]),
      ),
    );
  }
}

/// What the person said.
class _Bubble extends StatelessWidget {
  const _Bubble(
    this.text, {
    this.images = 0,
    this.attachments = const [],
    this.cachedAttachment,
    this.loadAttachment,
    this.onOpenAttachment,
    this.onEdit,
    this.onCopied,
    this.offline = false,
  });
  final String text;
  final int images;
  final List<ChatAttachment> attachments;
  final Uint8List? Function(String path)? cachedAttachment;
  final Future<Uint8List?> Function(String path)? loadAttachment;
  final void Function(ChatAttachment attachment, Uint8List? bytes)? onOpenAttachment;
  final void Function(String text, List<ChatAttachment> attachments)? onEdit;
  final VoidCallback? onCopied;
  final bool offline;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final parsed = extractMessageAttachments(text, extra: attachments);
    final pictures = parsed.attachments.where((a) => a.isImage).toList();
    final others = parsed.attachments.where((a) => !a.isImage).toList();
    final cleanText = parsed.text;
    final extraImages = math.max(0, images - pictures.length);
    final maxWidth = (MediaQuery.sizeOf(context).width * 0.8).clamp(0.0, 560.0);
    // M3's extra-large shape, with the corner it's said from squared.
    const shape = BorderRadius.only(
        topLeft: Radius.circular(24), topRight: Radius.circular(24), bottomLeft: Radius.circular(24), bottomRight: Radius.circular(4));
    final hasMore = others.isNotEmpty || extraImages > 0 || cleanText.isNotEmpty;
    // Pictures make the bubble as wide as they are, and what's said with them wraps under them.
    final picturesWidth = math.min(maxWidth, 320.0);
    Widget attachment(ChatAttachment a, {double? width, double? height}) => _BubbleAttachment(
          key: ValueKey('${a.name}:${a.path ?? ''}'),
          attachment: a,
          width: width,
          height: height,
          cachedAttachment: cachedAttachment,
          loadAttachment: loadAttachment,
          onOpen: onOpenAttachment,
          offline: offline,
        );
    return Align(
      alignment: Alignment.centerRight,
      child: Padding(
        padding: const EdgeInsets.only(top: 16, bottom: 8),
        child: _BubbleMenu(
          text: cleanText,
          onEdit: onEdit == null ? null : () => onEdit!(cleanText, parsed.attachments),
          onCopied: onCopied,
          child: Container(
            constraints: BoxConstraints(maxWidth: pictures.isEmpty ? maxWidth : picturesWidth),
            decoration: BoxDecoration(color: scheme.primaryContainer, borderRadius: shape),
            child: DefaultTextStyle.merge(
              // As large as the replies.
              style: Theme.of(context).textTheme.bodyLarge?.copyWith(color: scheme.onPrimaryContainer),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (pictures.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.all(_pictureGap),
                      child: ClipRRect(
                        // The bubble's own corners, less the border.
                        borderRadius: BorderRadius.vertical(
                          top: const Radius.circular(24 - _pictureGap),
                          bottom: Radius.circular(hasMore ? 4 : 24 - _pictureGap),
                        ).copyWith(bottomRight: const Radius.circular(4)),
                        child: _tiles(pictures, picturesWidth - 2 * _pictureGap, attachment),
                      ),
                    ),
                  if (hasMore)
                    Padding(
                      padding: EdgeInsets.fromLTRB(16, pictures.isEmpty ? 12 : 4, 16, 12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (others.isNotEmpty)
                            Padding(
                              padding: EdgeInsets.only(bottom: cleanText.isNotEmpty || extraImages > 0 ? 8 : 0),
                              child: Wrap(spacing: 8, runSpacing: 8, children: [for (final a in others) attachment(a)]),
                            ),
                          if (extraImages > 0)
                            Text(context.l10n.chatImageCount(extraImages),
                                style: const TextStyle(fontStyle: FontStyle.italic)),
                          if (cleanText.isNotEmpty) _Long(cleanText),
                        ],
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

  static const _pictureGap = 4.0;

  /// [pictures] cropped to fill [width], as WhatsApp's: one alone keeps its shape within limits, more go in
  /// pairs of squares, the first on its own across the top when they're odd.
  Widget _tiles(List<ChatAttachment> pictures, double width,
      Widget Function(ChatAttachment a, {double? width, double? height}) attachment) {
    if (pictures.length == 1) return attachment(pictures.single, width: width);
    final side = (width - _pictureGap) / 2;
    final odd = pictures.length.isOdd;
    return Wrap(
      spacing: _pictureGap,
      runSpacing: _pictureGap,
      children: [
        for (final (i, a) in pictures.indexed) attachment(a, width: odd && i == 0 ? width : side, height: side),
      ],
    );
  }
}

/// A bubble's menu, under it when it's held (or right-clicked), in place of selecting its text.
class _BubbleMenu extends StatefulWidget {
  const _BubbleMenu({required this.text, required this.onEdit, required this.onCopied, required this.child});
  final String text;
  final VoidCallback? onEdit;
  final VoidCallback? onCopied;
  final Widget child;

  @override
  State<_BubbleMenu> createState() => _BubbleMenuState();
}

class _BubbleMenuState extends State<_BubbleMenu> {
  final _menu = MenuController();

  /// The keyboard's, which the Scaffold keeps from what's in it: the menu would open under it.
  EdgeInsets _insets = EdgeInsets.zero;

  void _open() {
    if (widget.text.isEmpty && widget.onEdit == null) return;
    setState(() => _insets = MediaQueryData.fromView(View.of(context)).viewInsets);
    _menu.open();
  }

  void _copy() {
    Clipboard.setData(ClipboardData(text: widget.text));
    widget.onCopied?.call();
  }

  @override
  Widget build(BuildContext context) => SelectionContainer.disabled(
        child: MediaQuery(
          data: MediaQuery.of(context).copyWith(viewInsets: _insets),
          child: MenuAnchor(
            controller: _menu,
            menuChildren: [
              if (widget.text.isNotEmpty)
                MenuItemButton(
                    leadingIcon: const Icon(Icons.content_copy), onPressed: _copy, child: Text(context.l10n.commonCopy)),
              if (widget.onEdit case final edit?)
                MenuItemButton(leadingIcon: const Icon(Icons.edit_outlined), onPressed: edit, child: Text(context.l10n.commonEdit)),
            ],
            child: GestureDetector(
              onLongPress: () {
                Feedback.forLongPress(context);
                _open();
              },
              onSecondaryTap: _open,
              child: widget.child,
            ),
          ),
        ),
      );
}

/// An attachment inside a user message bubble: a picture cropped to its tile, or a file's chip.
class _BubbleAttachment extends StatefulWidget {
  const _BubbleAttachment({
    super.key,
    required this.attachment,
    this.width,
    this.height,
    required this.cachedAttachment,
    required this.loadAttachment,
    required this.onOpen,
    required this.offline,
    this.agents = false,
  });

  final ChatAttachment attachment;

  /// The agent's picture, not in a bubble: without a [height] it's shown whole, no wider than [width].
  final bool agents;

  /// Its tile's, for a picture. Without a [height] it takes the picture's shape, neither too tall nor too flat.
  final double? width, height;
  final Uint8List? Function(String path)? cachedAttachment;
  final Future<Uint8List?> Function(String path)? loadAttachment;
  final void Function(ChatAttachment attachment, Uint8List? bytes)? onOpen;
  final bool offline;

  @override
  State<_BubbleAttachment> createState() => _BubbleAttachmentState();
}

class _BubbleAttachmentState extends State<_BubbleAttachment> {
  Uint8List? _bytes;
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    _resolve();
  }

  @override
  void didUpdateWidget(_BubbleAttachment oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.attachment != widget.attachment ||
        (oldWidget.offline && !widget.offline && _bytes == null) ||
        (!widget.agents && oldWidget.loadAttachment != widget.loadAttachment)) {
      _resolve();
    }
  }

  void _resolve() {
    final a = widget.attachment;
    if (!a.isImage || a.path == null) {
      _bytes = null;
      _loading = false;
      return;
    }
    final cached = widget.cachedAttachment?.call(a.path!);
    if (cached != null) {
      _bytes = AttachedImage.mimeOf(cached) != null ? cached : null;
      _loading = false;
      return;
    }
    _bytes = null;
    if (widget.offline || widget.loadAttachment == null) {
      _loading = false;
      return;
    }
    final path = a.path!;
    _loading = true;
    widget.loadAttachment!(path).then((bytes) {
      if (!mounted || widget.attachment.path != path) return;
      setState(() {
        _loading = false;
        _bytes = bytes != null && AttachedImage.mimeOf(bytes) != null ? bytes : null;
      });
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final a = widget.attachment;
    final bytes = _bytes;
    final canTap = widget.onOpen != null && (bytes != null || a.path != null);
    final width = widget.width;
    if (width == null) return _chip(theme, scheme, canTap);
    final height = widget.height;
    return Material(
      color: widget.agents ? scheme.surfaceContainerHigh : scheme.surface.withValues(alpha: 0.35),
      borderRadius: widget.agents ? BorderRadius.circular(12) : null,
      clipBehavior: widget.agents ? Clip.antiAlias : Clip.none,
      child: InkWell(
        onTap: canTap ? () => widget.onOpen!(a, bytes) : null,
        child: Semantics(
          container: true,
          label: a.name,
          image: true,
          excludeSemantics: true,
          child: bytes == null
              ? _blank(theme, scheme)
              : ConstrainedBox(
                  constraints: widget.agents && height == null
                      ? BoxConstraints(minWidth: 48, maxWidth: width, minHeight: 48, maxHeight: width * 1.25) // a small one can still be tapped
                      : BoxConstraints(
                          minWidth: width,
                          maxWidth: width,
                          minHeight: height ?? width * 0.5,
                          maxHeight: height ?? width * 1.25,
                        ),
                  child: Image(
                    // As wide as the whole bubble even in half of it, so a wide one cropped there stays sharp.
                    image: ResizeImage(MemoryImage(bytes), width: (320 * MediaQuery.devicePixelRatioOf(context)).round()),
                    fit: widget.agents && height == null ? BoxFit.contain : BoxFit.cover,
                    gaplessPlayback: true,
                    errorBuilder: (_, __, ___) => _blank(theme, scheme),
                  ),
                ),
        ),
      ),
    );
  }

  /// A picture's tile while it loads, or when it can't be had.
  Widget _blank(ThemeData theme, ColorScheme scheme) => SizedBox(
        width: widget.width,
        height: widget.height ?? (_loading ? widget.width! * 0.5 : 72),
        child: Padding(
          padding: const EdgeInsets.all(8),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (_loading)
                const SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2))
              else
                Icon(Icons.image_outlined, size: 20, color: widget.agents ? scheme.onSurfaceVariant : scheme.onPrimaryContainer),
              const SizedBox(height: 4),
              Flexible(
                child: Text(
                  widget.attachment.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(color: widget.agents ? scheme.onSurfaceVariant : scheme.onPrimaryContainer),
                ),
              ),
            ],
          ),
        ),
      );

  Widget _chip(ThemeData theme, ColorScheme scheme, bool canTap) {
    final a = widget.attachment;
    final lower = a.name.toLowerCase();
    final isText = RegExp(r'\.(txt|md|json|yaml|yml|toml|dart|py|js|ts|sh|log|csv|xml|html|css|sql)$').hasMatch(lower);
    final icon = isText ? Icons.description_outlined : Icons.insert_drive_file_outlined;
    return Material(
      color: scheme.surface.withValues(alpha: 0.35),
      borderRadius: BorderRadius.circular(12),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: canTap ? () => widget.onOpen!(a, _bytes) : null,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 16, color: scheme.onPrimaryContainer),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  a.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(color: scheme.onPrimaryContainer),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Text cut where laying it all out would stall the screen, with the rest a tap away.
class _Long extends StatefulWidget {
  const _Long(this.text, {this.style});
  final String text;
  final TextStyle? style;

  @override
  State<_Long> createState() => _LongState();
}

class _LongState extends State<_Long> {
  static const _limit = 4000;
  bool _all = false;

  @override
  Widget build(BuildContext context) {
    final text = widget.text;
    if (_all || text.length <= _limit) return Text(text, style: widget.style);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // By characters, so no emoji is cut in two.
        Text('${text.substring(0, _limit).characters.skipLast(1)}…', style: widget.style),
        TextButton(onPressed: () => setState(() => _all = true), child: Text(context.l10n.chatShowAllChars(text.length))),
      ],
    );
  }
}

class _Item extends StatelessWidget {
  const _Item(
    this.item, {
    this.agentName = 'Claude',
    required this.onOpenUrl,
    this.follows = false,
    this.followed = false,
    this.cachedAttachment,
    this.loadAttachment,
    this.onOpenAttachment,
    this.onEdit,
    this.onCopied,
    this.offline = false,
    this.files,
  });
  final ChatItem item;
  final String agentName;

  /// Whether a command is right before it, and right after.
  final bool follows, followed;
  final void Function(String url) onOpenUrl;
  final Uint8List? Function(String path)? cachedAttachment;
  final Future<Uint8List?> Function(String path)? loadAttachment;
  final void Function(ChatAttachment attachment, Uint8List? bytes)? onOpenAttachment;
  final void Function(String text, List<ChatAttachment> attachments)? onEdit;
  final VoidCallback? onCopied;
  final bool offline;
  final ChatFiles? files;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    switch (item) {
      case ChatMessage(mine: true, :final text, :final images, :final queued, :final attachments):
        return Column(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            _Bubble(
              text,
              images: images,
              attachments: attachments,
              cachedAttachment: cachedAttachment,
              loadAttachment: loadAttachment,
              onOpenAttachment: onOpenAttachment,
              onEdit: onEdit,
              onCopied: onCopied,
              offline: offline,
            ),
            if (queued) Text(context.l10n.chatWaitingToRead(agentName), style: theme.textTheme.bodySmall),
          ],
        );
      case ChatMessage(:final text):
        return Padding(padding: const EdgeInsets.symmetric(vertical: 8), child: ChatMarkdown(text, onOpenUrl: onOpenUrl));
      case final ChatPeerMessage peer:
        return _PeerMessageCard(
          peer: peer.from,
          text: peer.text,
          incoming: true,
          queued: peer.queued,
          agentName: agentName,
          onOpenUrl: onOpenUrl,
        );
      case final ChatCommand command:
        if (parseQuestionPrompt(command) case final prompt?) {
          return _AnsweredQuestionCard(prompt: prompt);
        }
        if (planOf(command) case final plan?) return _PlanCard(command, plan, onOpenUrl: onOpenUrl);
        if (peerMessageOf(command) case final sent?) {
          return _PeerMessageCard(
            peer: sent.to,
            text: sent.text,
            incoming: false,
            failed: command.failed,
            error: command.failed ? command.output?.trim() : null,
            agentName: agentName,
            onOpenUrl: onOpenUrl,
          );
        }
        return _Command(command, follows: follows, followed: followed);
      case final ChatCommands group:
        return _Group(group);
      case ChatFile(:final file):
        return ChatFileCard(file, files: files!, offline: offline);
      case final ChatNote note:
        return _Note(note, agentName: agentName, onOpenUrl: onOpenUrl);
    }
  }
}

/// What the pictures of a chat's item ([of]) are shown with, for its Markdown and commands to find.
class _PictureScope extends InheritedWidget {
  const _PictureScope({required this.pictures, required this.of, required this.offline, this.onOpen, required super.child});
  final ChatPictures? pictures;
  final String of;
  final bool offline;
  final void Function(ChatAttachment attachment, Uint8List? bytes)? onOpen;

  /// The picture at [path] on the agent's computer: whole, or cropped to a square of [side]. Null where
  /// pictures can't be had.
  static Widget? picture(BuildContext context, String path, {double? side}) {
    final scope = context.dependOnInheritedWidgetOfExactType<_PictureScope>();
    final pictures = scope?.pictures;
    if (pictures == null) return null;
    final of = scope!.of;
    return _BubbleAttachment(
      // A reply may show the same one twice; thumbnails are each once.
      key: side == null ? null : ValueKey(path),
      attachment: ChatAttachment(name: path.split('/').last, path: path),
      agents: true,
      width: side ?? 320,
      height: side,
      cachedAttachment: (p) => pictures.cached(p, of),
      loadAttachment: (p) => pictures.load(p, of),
      onOpen: scope.onOpen,
      offline: scope.offline,
    );
  }

  /// The ones [commands] looked at, as a row of thumbnails, each once. Null when there are none.
  static Widget? thumbnails(BuildContext context, Iterable<ChatCommand> commands) {
    final shown = [
      for (final path in {for (final c in commands) c.picture}.nonNulls)
        if (picture(context, path, side: 96) case final shown?) shown,
    ];
    if (shown.isEmpty) return null;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
      child: Wrap(spacing: 8, runSpacing: 8, children: shown),
    );
  }

  @override
  bool updateShouldNotify(_PictureScope old) =>
      old.of != of || old.offline != offline || (old.pictures == null) != (pictures == null);
}

/// The file on the agent's computer that a picture's address in its Markdown names; null for one on the web.
String? _pictureFile(Uri uri) {
  if (uri.hasScheme && !uri.isScheme('file') || uri.host.isNotEmpty) return null;
  try {
    final path = Uri.decodeComponent(uri.path);
    return isImageName(path) ? path : null;
  } on ArgumentError {
    return null;
  }
}

/// A reply's Markdown. Pictures on the agent's computer show in it; one on the web shows as its link, since
/// loading it would tell its server that this was read.
class ChatMarkdown extends StatelessWidget {
  const ChatMarkdown(this.text, {super.key, required this.onOpenUrl});
  final String text;
  final void Function(String url) onOpenUrl;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return MarkdownBody(
      data: text,
      extensionSet: md.ExtensionSet(
        const [_HtmlAsText(), md.FencedCodeBlockSyntax(), md.TableSyntax(), md.UnorderedListWithCheckboxSyntax(), md.OrderedListWithCheckboxSyntax()],
        [md.StrikethroughSyntax(), md.AutolinkExtensionSyntax()],
      ),
      softLineBreak: true,
      builders: {'pre': _CodeBlock()},
      onTapLink: (_, href, __) {
        if (href != null && href.isNotEmpty) onOpenUrl(href);
      },
      imageBuilder: (uri, _, alt) {
        final file = _pictureFile(uri);
        return (file == null ? null : _PictureScope.picture(context, file)) ??
            Text('[${alt == null || alt.isEmpty ? context.l10n.chatImageAlt : alt}: $uri]');
      },
      styleSheet: MarkdownStyleSheet.fromTheme(theme).copyWith(
        p: theme.textTheme.bodyLarge,
        listBullet: theme.textTheme.bodyLarge,
        h1: theme.textTheme.headlineSmall,
        h2: theme.textTheme.titleLarge,
        h3: theme.textTheme.titleMedium,
        h4: theme.textTheme.titleSmall,
        a: TextStyle(color: scheme.primary, decoration: TextDecoration.underline, decorationColor: scheme.primary),
        blockSpacing: 12,
        tableHead: theme.textTheme.titleSmall,
        tableBody: theme.textTheme.bodyMedium,
        tableBorder: TableBorder.all(color: scheme.outlineVariant, borderRadius: BorderRadius.circular(12)),
        tableCellsPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        code: TextStyle(fontFamily: _mono, fontSize: 13, color: scheme.onSurface, backgroundColor: scheme.surfaceContainerHighest),
        codeblockDecoration: BoxDecoration(color: scheme.surfaceContainer, borderRadius: BorderRadius.circular(12)),
        codeblockPadding: EdgeInsets.zero,
        blockquoteDecoration: BoxDecoration(border: Border(left: BorderSide(color: scheme.outlineVariant, width: 3))),
        horizontalRuleDecoration: BoxDecoration(border: Border(top: BorderSide(color: scheme.outlineVariant, width: 1))),
        tableColumnWidth: const IntrinsicColumnWidth(),
      ),
    );
  }
}

/// A block of code: its language and a Copy over it, and long lines slide sideways.
class _CodeBlock extends MarkdownElementBuilder {
  @override
  Widget? visitElementAfterWithContext(
      BuildContext context, md.Element element, TextStyle? preferredStyle, TextStyle? parentStyle) {
    final code = element.textContent.trimRight();
    final inner = element.children?.firstOrNull;
    final language = inner is md.Element ? (inner.attributes['class'] ?? '').replaceFirst('language-', '') : '';
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.only(left: 16, right: 4),
          child: Row(children: [
            Expanded(
              child: Text(language.isEmpty ? context.l10n.chatCode : language,
                  style: theme.textTheme.labelMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
            ),
            _Copy(code),
          ]),
        ),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: Text(code, style: TextStyle(fontFamily: _mono, fontSize: 13, height: 1.4, color: theme.colorScheme.onSurface)),
        ),
      ],
    );
  }
}

/// Copies [text], turning into a tick for a moment.
class _Copy extends StatefulWidget {
  const _Copy(this.text, {this.tooltip, this.label});
  final String text;
  final String? tooltip; // else Copy
  final String? label;

  @override
  State<_Copy> createState() => _CopyState();
}

class _CopyState extends State<_Copy> {
  Timer? _done;

  @override
  void dispose() {
    _done?.cancel();
    super.dispose();
  }

  void _copy() {
    Clipboard.setData(ClipboardData(text: widget.text));
    _done?.cancel();
    setState(() => _done = Timer(const Duration(seconds: 2), () => setState(() => _done = null)));
  }

  @override
  Widget build(BuildContext context) {
    final icon = _done == null ? Icons.content_copy : Icons.check;
    if (widget.label case final label?) {
      return Tooltip(
        message: widget.tooltip ?? context.l10n.commonCopy,
        child: TextButton.icon(
          onPressed: _copy,
          icon: Icon(icon, size: 18),
          label: Text(label),
        ),
      );
    }
    return IconButton(
      tooltip: widget.tooltip ?? context.l10n.commonCopy,
      iconSize: 20,
      icon: Icon(icon),
      onPressed: _copy,
    );
  }
}

/// HTML at the start of a line, as written: the widget leaves out whole blocks of it otherwise.
class _HtmlAsText extends md.BlockSyntax {
  const _HtmlAsText();

  @override
  RegExp get pattern => RegExp(r'^ {0,3}<[a-zA-Z/!?]');

  @override
  bool canEndBlock(md.BlockParser parser) => false;

  @override
  md.Node parse(md.BlockParser parser) {
    final lines = <String>[];
    do {
      lines.add(parser.current.content);
      parser.advance();
    } while (!parser.isDone && !md.BlockSyntax.isAtBlockEnd(parser));
    return md.Element('p', [md.UnparsedContent(lines.join('\n'))]);
  }
}

/// A command the agent ran: a line, and all of it and what it wrote once tapped.
class _Command extends StatefulWidget {
  const _Command(this.command, {super.key, required this.follows, required this.followed});
  final ChatCommand command;
  final bool follows, followed;

  @override
  State<_Command> createState() => _CommandState();
}

class _CommandState extends State<_Command> with AutomaticKeepAliveClientMixin {
  bool _open = false;

  @override
  bool get wantKeepAlive => _open;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final c = widget.command;
    final scheme = Theme.of(context).colorScheme;
    final shell = c.name == 'Bash' ||
        c.name == 'run_command' ||
        c.name == 'shell' ||
        c.name == 'shell_command' ||
        c.name == 'exec_command';
    const mono = TextStyle(fontFamily: _mono, fontSize: 13);
    final theme = Theme.of(context);
    // Commands in a row are one group: rounded outside, nearly square where they meet.
    const outer = Radius.circular(16), inner = Radius.circular(4);
    // What it's for, when the agent said, over the command itself.
    final title = switch (c.input['description'] ?? c.input['toolSummary']) {
      final String s when shell && s.trim().isNotEmpty => s.trim(),
      _ => c.byUser ? context.l10n.chatYouRan : shell ? context.l10n.chatCommand : _toolNames[c.name] ?? c.name,
    };
    // Its result came when it went to the background: how it's going is its task's.
    final (status, color, label) = c.task != null && c.taskEnd == null
        ? (Icons.schedule, scheme.onSurfaceVariant, context.l10n.chatInBackground)
        : c.taskEnd == 'failed'
        ? (Icons.error_outline, scheme.error, context.l10n.chatFailedInBackground)
        : c.taskEnd != null && c.taskEnd != 'completed'
        ? (Icons.stop_circle_outlined, scheme.onSurfaceVariant, context.l10n.chatStopped)
        : !c.done
        ? (Icons.more_horiz, scheme.onSurfaceVariant, context.l10n.chatNoResultYet)
        : c.failed
            ? (Icons.error_outline, scheme.error, context.l10n.commonFailed)
            : (Icons.check, scheme.onSurfaceVariant, context.l10n.commonDone);
    return Padding(
      padding: EdgeInsets.only(top: widget.follows ? 1 : 8, bottom: widget.followed ? 1 : 8),
      child: Material(
        color: scheme.surfaceContainer,
        borderRadius: BorderRadius.vertical(top: widget.follows ? inner : outer, bottom: widget.followed ? inner : outer),
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            InkWell(
              onTap: () => setState(() {
                _open = !_open;
                updateKeepAlive();
              }),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 12, 12),
                child: Row(children: [
                  Icon(
                    switch (c.name) {
                      'Bash' || 'run_command' || 'shell' || 'shell_command' || 'exec_command' => Icons.terminal,
                      'Edit' ||
                      'MultiEdit' ||
                      'Write' ||
                      'NotebookEdit' ||
                      'edit' ||
                      'write' ||
                      'edit_file' ||
                      'write_file' ||
                      'write_to_file' ||
                      'replace_file_content' ||
                      'multi_replace_file_content' ||
                      'apply_patch' =>
                        Icons.edit_outlined,
                      'Read' || 'read' || 'read_file' || 'view_file' || 'list_dir' => Icons.description_outlined,
                      'Grep' ||
                      'Glob' ||
                      'grep' ||
                      'glob' ||
                      'WebSearch' ||
                      'ToolSearch' ||
                      'grep_search' ||
                      'find_by_name' ||
                      'search_web' ||
                      'web_search' =>
                        Icons.search,
                      'WebFetch' || 'webfetch' || 'read_url_content' => Icons.public,
                      'Agent' || 'Task' || 'invoke_subagent' => Icons.smart_toy_outlined,
                      'TaskCreate' ||
                      'TaskUpdate' ||
                      'TaskList' ||
                      'TaskGet' ||
                      'TodoWrite' ||
                      'todowrite' ||
                      'update_steps' ||
                      'update_plan' =>
                        Icons.checklist,
                      _ => Icons.build_outlined,
                    },
                    color: scheme.onSurfaceVariant,
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: theme.textTheme.bodyLarge),
                        if (c.summary.isNotEmpty)
                          Text(
                            shell ? '${c.byUser ? '!' : r'$'} ${c.summary}' : c.summary,
                            maxLines: _open ? 1 : 2,
                            overflow: TextOverflow.ellipsis,
                            style: mono.copyWith(color: scheme.onSurfaceVariant),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  Icon(status, size: 20, color: color, semanticLabel: label),
                  Icon(_open ? Icons.expand_less : Icons.expand_more, color: scheme.onSurfaceVariant),
                ]),
              ),
            ),
            if (_PictureScope.thumbnails(context, [c]) case final pictures?) pictures,
            if (_open)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (final e in c.input.entries) ..._field(context, '${e.key}', e.value, mono),
                    const Divider(),
                    if (c.task != null)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: Text(
                          c.taskEnd == null ? context.l10n.chatWentToBackground : context.l10n.chatInBackgroundHow('${c.taskEnd}'),
                          style: theme.textTheme.labelLarge?.copyWith(color: c.taskEnd == 'failed' ? scheme.error : null),
                        ),
                      ),
                    if (c.images > 0 && c.picture == null) Text(context.l10n.chatImageCount(c.images)),
                    if (!c.done)
                      Text(context.l10n.chatNoResultYet)
                    else if (c.output!.trim().isEmpty)
                      Text(context.l10n.chatNoOutput)
                    else
                      _Long(c.output!.trimRight(), style: mono.copyWith(color: c.failed ? scheme.error : null)),
                    const SizedBox(height: 4),
                    SizedBox(
                      width: double.infinity,
                      child: Wrap(
                        alignment: WrapAlignment.spaceBetween,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          TextButton.icon(
                            onPressed: () => setState(() {
                              _open = false;
                              updateKeepAlive();
                            }),
                            icon: const Icon(Icons.expand_less, size: 20),
                            label: Text(context.l10n.commonCollapse),
                          ),
                          Wrap(
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              _Copy(shell ? c.summary : '${c.name} ${c.summary}'.trim(),
                                  tooltip: context.l10n.chatCopyCommand, label: context.l10n.chatCommand),
                              if (c.done && c.output!.trim().isNotEmpty)
                                _Copy(c.output!.trimRight(), tooltip: context.l10n.chatCopyOutput, label: context.l10n.chatOutput),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// One of its arguments; an edit's old and new text as a diff's removed and added lines.
  List<Widget> _field(BuildContext context, String key, Object? value, TextStyle mono) {
    if (editPairs(value) case final pairs?) {
      return [
        for (final p in pairs) ...[
          ..._field(context, 'old_string', p.before, mono),
          ..._field(context, 'new_string', p.after, mono),
        ],
      ];
    }
    final text = value is String ? value : const JsonEncoder.withIndent('  ').convert(value);
    final dark = Theme.of(context).brightness == Brightness.dark;
    final (mark, color) = switch (key) {
      'old_string' || 'oldString' || 'Target' || 'TargetContent' => ('- ', dark ? const Color(0xFFF38BA8) : const Color(0xFFB3261E)),
      'new_string' || 'newString' || 'Replacement' || 'ReplacementContent' => ('+ ', dark ? const Color(0xFFA6E3A1) : const Color(0xFF2E6B2B)),
      _ => ('', null),
    };
    return [
      if (key != 'command' && key != 'cmd' && key != 'CommandLine' && mark.isEmpty)
        Text(key, style: Theme.of(context).textTheme.labelSmall?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant)),
      Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: _Long(mark.isEmpty ? text : text.split('\n').map((l) => '$mark$l').join('\n'), style: mono.copyWith(color: color)),
      ),
    ];
  }
}

/// Antigravity's tools, by the names Claude Code gives the same ones.
const _toolNames = {
  'view_file': 'Read',
  'read_file': 'Read',
  'list_dir': 'List folder',
  'write_file': 'Write',
  'write_to_file': 'Write',
  'edit_file': 'Edit',
  'replace_file_content': 'Edit',
  'multi_replace_file_content': 'Edit',
  'grep_search': 'Grep',
  'find_by_name': 'Glob',
  'search_web': 'WebSearch',
  'read_url_content': 'WebFetch',
  'invoke_subagent': 'Agent',
  'send_message': 'SendMessage',
};

/// A message from or to another agent session, sub-agent, or teammate.
class _PeerMessageCard extends StatefulWidget {
  const _PeerMessageCard({
    required this.peer,
    required this.text,
    required this.incoming,
    this.queued = false,
    this.failed = false,
    this.error,
    required this.agentName,
    required this.onOpenUrl,
  });

  final String peer;
  final String text;
  final bool incoming;
  final bool queued;
  final bool failed;
  final String? error;
  final String agentName;
  final void Function(String url) onOpenUrl;

  @override
  State<_PeerMessageCard> createState() => _PeerMessageCardState();
}

class _PeerMessageCardState extends State<_PeerMessageCard> with AutomaticKeepAliveClientMixin {
  bool _open = false;

  @override
  bool get wantKeepAlive => _open;

  void _setOpen(bool open) => setState(() {
        _open = open;
        updateKeepAlive();
      });

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final theme = Theme.of(context), scheme = theme.colorScheme;
    final l10n = context.l10n;
    final text = widget.text;
    final long = text.length > 220 || '\n'.allMatches(text).length >= 3;
    final label = widget.incoming
        ? (widget.peer.isEmpty ? l10n.chatFromAnotherAgent : l10n.chatFromPeer(widget.peer))
        : (widget.peer.isEmpty ? l10n.chatToAnotherAgent : l10n.chatToPeer(widget.peer));
    final header = Row(children: [
      Icon(widget.incoming ? Icons.call_received : Icons.call_made, size: 16, color: scheme.onSurfaceVariant),
      const SizedBox(width: 8),
      Expanded(
        child: Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.labelMedium?.copyWith(color: scheme.onSurfaceVariant),
        ),
      ),
      if (widget.failed) ...[
        const SizedBox(width: 6),
        Icon(Icons.error_outline, size: 16, color: scheme.error),
      ],
      if (long) ...[
        const SizedBox(width: 4),
        Icon(_open ? Icons.expand_less : Icons.expand_more, size: 18, color: scheme.onSurfaceVariant),
      ],
    ]);
    final error = widget.error;
    final card = Material(
      color: scheme.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.6)),
      ),
      child: long && !_open
          ? InkWell(
              borderRadius: BorderRadius.circular(14),
              onTap: () => _setOpen(true),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    header,
                    const SizedBox(height: 6),
                    Text(
                      text,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurface),
                    ),
                    if (widget.failed && error != null && error.isNotEmpty) ...[
                      const Divider(height: 16),
                      Text(error, style: theme.textTheme.bodySmall?.copyWith(color: scheme.error)),
                    ],
                  ],
                ),
              ),
            )
          : Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (long)
                    InkWell(
                      borderRadius: BorderRadius.circular(8),
                      onTap: () => _setOpen(false),
                      child: Padding(padding: const EdgeInsets.symmetric(vertical: 2), child: header),
                    )
                  else
                    header,
                  const SizedBox(height: 4),
                  ChatMarkdown(text, onOpenUrl: widget.onOpenUrl),
                  if (widget.failed && error != null && error.isNotEmpty) ...[
                    const Divider(height: 16),
                    Text(error, style: theme.textTheme.bodySmall?.copyWith(color: scheme.error)),
                  ],
                  if (long)
                    Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: TextButton.icon(
                        onPressed: () => _setOpen(false),
                        icon: const Icon(Icons.expand_less, size: 18),
                        label: Text(l10n.commonCollapse),
                      ),
                    ),
                ],
              ),
            ),
    );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: widget.queued
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                card,
                const SizedBox(height: 2),
                Text(l10n.chatWaitingToRead(widget.agentName), style: theme.textTheme.bodySmall),
              ],
            )
          : card,
    );
  }
}

/// A plan the agent put to the person: read as a reply is, cut short until opened when it's long. It's answered
/// in the terminal.
class _PlanCard extends StatefulWidget {
  const _PlanCard(this.command, this.plan, {required this.onOpenUrl});
  final ChatCommand command;
  final String plan;
  final void Function(String url) onOpenUrl;

  @override
  State<_PlanCard> createState() => _PlanCardState();
}

class _PlanCardState extends State<_PlanCard> with AutomaticKeepAliveClientMixin {
  static const _cut = 280.0;
  bool _open = false;

  @override
  bool get wantKeepAlive => _open;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final theme = Theme.of(context), scheme = theme.colorScheme;
    final c = widget.command, plan = widget.plan;
    final long = plan.length > 600 || '\n'.allMatches(plan).length > 12;
    final text = ChatMarkdown(plan, onOpenUrl: widget.onOpenUrl);
    final why = c.failed ? c.output!.trim() : '';
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Material(
        color: scheme.surfaceContainer,
        borderRadius: BorderRadius.circular(16),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(children: [
                Icon(Icons.assignment_outlined, color: scheme.onSurfaceVariant),
                const SizedBox(width: 16),
                Expanded(child: Text(context.l10n.chatPlan, style: theme.textTheme.titleMedium)),
                if (c.failed) Text(context.l10n.chatNotAccepted, style: theme.textTheme.labelLarge?.copyWith(color: scheme.error)),
                _Copy(plan, tooltip: context.l10n.chatCopyPlan),
              ]),
              if (long && !_open)
                ShaderMask(
                  shaderCallback: (box) => const LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [Colors.white, Colors.white, Colors.transparent],
                    stops: [0, 0.8, 1],
                  ).createShader(box),
                  blendMode: BlendMode.dstIn,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: _cut),
                    child: SingleChildScrollView(physics: const NeverScrollableScrollPhysics(), child: text),
                  ),
                )
              else
                text,
              if (long)
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: TextButton.icon(
                    onPressed: () => setState(() {
                      _open = !_open;
                      updateKeepAlive();
                    }),
                    icon: Icon(_open ? Icons.expand_less : Icons.expand_more, size: 20),
                    label: Text(_open ? context.l10n.commonCollapse : context.l10n.chatShowWholePlan),
                  ),
                ),
              if (why.isNotEmpty) ...[
                const Divider(),
                _Long(why, style: theme.textTheme.bodyMedium),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// Commands in a row, folded to how many there are (or, only files read, which) and whether any failed.
class _Group extends StatefulWidget {
  const _Group(this.group);
  final ChatCommands group;

  @override
  State<_Group> createState() => _GroupState();
}

class _GroupState extends State<_Group> with AutomaticKeepAliveClientMixin {
  bool _open = false;

  @override
  bool get wantKeepAlive => _open;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final all = widget.group.commands;
    final failed = all.where((c) => c.failed || c.taskEnd == 'failed').length;
    final reads = widget.group.reads;
    // Each file once, however many parts of it were read.
    final files = reads ? {for (final c in all) c.summary} : const <String>{};
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Material(
            color: scheme.surfaceContainer,
            borderRadius: BorderRadius.vertical(top: const Radius.circular(16), bottom: Radius.circular(_open ? 4 : 16)),
            clipBehavior: Clip.antiAlias,
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              InkWell(
                onTap: () => setState(() {
                  _open = !_open;
                  updateKeepAlive();
                }),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 12, 12),
                  child: Row(children: [
                    Icon(reads ? Icons.description_outlined : Icons.terminal, color: scheme.onSurfaceVariant),
                    const SizedBox(width: 16),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(reads ? context.l10n.chatReadFiles(files.length) : context.l10n.chatCommandsCount(all.length),
                              style: theme.textTheme.bodyLarge),
                          if (reads)
                            Text(
                              [for (final f in files) f.split('/').last].join(', '),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontFamily: _mono, fontSize: 13, color: scheme.onSurfaceVariant),
                            ),
                        ],
                      ),
                    ),
                    if (failed > 0)
                      Text(context.l10n.chatFailedCount(failed), style: theme.textTheme.labelLarge?.copyWith(color: scheme.error)),
                    Icon(_open ? Icons.expand_less : Icons.expand_more, color: scheme.onSurfaceVariant),
                  ]),
                ),
              ),
              // Unfolded, each is under its own command.
              if (!_open)
                if (_PictureScope.thumbnails(context, all) case final pictures?) pictures,
            ]),
          ),
          if (_open)
            for (final (i, c) in all.indexed)
              _Command(c, key: ValueKey(c.id), follows: true, followed: i < all.length - 1),
        ],
      ),
    );
  }
}

/// A break in the conversation: M3 Expressive's wavy line across it, with [label] in its middle and, when
/// there's something behind it ([open] isn't null), an arrow.
class _Break extends StatelessWidget {
  const _Break(this.label, {this.open});
  final String label;
  final bool? open;

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme.primary;
    final wave = Expanded(child: SizedBox(height: 12, child: CustomPaint(painter: _WavePainter(color))));
    return LayoutBuilder(
      builder: (context, box) => Row(children: [
        wave,
        ConstrainedBox(
          constraints: BoxConstraints(maxWidth: math.max(0, box.maxWidth - 64)), // some line on each side, however large the text
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Flexible(
                child: Text(label,
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.labelLarge?.copyWith(color: color)),
              ),
              if (open case final open?) Icon(open ? Icons.expand_less : Icons.expand_more, size: 20, color: color),
            ]),
          ),
        ),
        wave,
      ]),
    );
  }
}

class _WavePainter extends CustomPainter {
  const _WavePainter(this.color);
  final Color color;

  static const _thickness = 3.0, _amplitude = 3.0, _wavelength = 24.0;

  @override
  void paint(Canvas canvas, Size size) {
    const inset = _thickness / 2; // its round ends stay inside
    final path = Path();
    for (var x = 0.0; x <= size.width - 2 * inset; x++) {
      final y = size.height / 2 - _amplitude * math.sin(x * 2 * math.pi / _wavelength);
      x == 0 ? path.moveTo(inset, y) : path.lineTo(x + inset, y);
    }
    canvas.drawPath(
        path,
        Paint()
          ..color = color
          ..style = PaintingStyle.stroke
          ..strokeWidth = _thickness
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round);
  }

  @override
  bool shouldRepaint(_WavePainter old) => old.color != color;
}

class _Note extends StatefulWidget {
  const _Note(this.note, {this.agentName = 'Claude', required this.onOpenUrl});
  final ChatNote note;
  final String agentName;
  final void Function(String url) onOpenUrl;

  @override
  State<_Note> createState() => _NoteState();
}

class _NoteState extends State<_Note> with AutomaticKeepAliveClientMixin {
  bool _open = false;

  @override
  bool get wantKeepAlive => _open;

  void _setOpen(bool open) => setState(() {
        _open = open;
        updateKeepAlive();
      });

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final note = widget.note;
    final scheme = Theme.of(context).colorScheme;
    final more = note.body.isNotEmpty || note.items.isNotEmpty;
    final bad = note.kind == NoteKind.error || note.kind == NoteKind.unsupported;
    final color = bad ? scheme.error : scheme.onSurfaceVariant;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: more ? () => _setOpen(!_open) : null,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 12),
            child: note.kind == NoteKind.compacted ? _Break(note.title, open: more ? _open : null) : Row(children: [
              Icon(
                switch (note.kind) {
                  NoteKind.info => Icons.info_outline,
                  NoteKind.error => Icons.error_outline,
                  NoteKind.compacted => Icons.compress,
                  NoteKind.thinking => Icons.psychology_outlined,
                  NoteKind.event => Icons.bolt_outlined,
                  NoteKind.rewound => Icons.history,
                  NoteKind.unsupported => Icons.help_outline,
                },
                size: 20,
                color: color,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  note.kind == NoteKind.rewound
                      ? context.l10n.chatRewound(note.items.length)
                      : note.title,
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: color),
                ),
              ),
              if (more) Icon(_open ? Icons.expand_less : Icons.expand_more, color: color),
            ]),
          ),
        ),
        if (_open && note.body.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(left: 36, bottom: 4),
            child: _Long(note.body, style: TextStyle(color: scheme.onSurfaceVariant)),
          ),
        if (_open && note.items.isNotEmpty)
          Container(
            margin: const EdgeInsets.only(left: 7, bottom: 4),
            padding: const EdgeInsets.only(left: 12),
            decoration: BoxDecoration(border: Border(left: BorderSide(color: scheme.outlineVariant, width: 2))),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final (at, i) in note.items.indexed)
                  _Item(
                    i,
                    agentName: widget.agentName,
                    onOpenUrl: widget.onOpenUrl,
                    follows: at > 0 && note.items[at - 1] is ChatCommand,
                    followed: at < note.items.length - 1 && note.items[at + 1] is ChatCommand,
                  ),
              ],
            ),
          ),
        if (_open && more)
          Padding(
            padding: const EdgeInsets.only(left: 24, bottom: 4),
            child: Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: () => _setOpen(false),
                icon: const Icon(Icons.expand_less, size: 20),
                label: Text(context.l10n.commonCollapse),
              ),
            ),
          ),
      ],
    );
  }
}

/// Interactive Material 3 card for an unanswered question prompt while the agent is blocked.
class _QuestionCard extends StatefulWidget {
  const _QuestionCard({
    super.key,
    required this.prompt,
    required this.agentName,
    required this.onSubmit,
    required this.onTerminal,
  });

  final QuestionPrompt prompt;
  final String agentName;
  final Future<bool> Function(QuestionPrompt prompt, List<QuestionAnswer> answers)? onSubmit;
  final VoidCallback onTerminal;

  @override
  State<_QuestionCard> createState() => _QuestionCardState();
}

class _QuestionCardState extends State<_QuestionCard> with AutomaticKeepAliveClientMixin {
  late final List<Set<int>> _selected;
  late final List<bool> _otherSelected;
  late final List<TextEditingController> _otherControllers;
  bool _submitting = false;

  /// Its keys went: they're not sent twice, since the second time they would answer whatever is asked next.
  bool _sent = false;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    final n = widget.prompt.questions.length;
    _selected = List.generate(n, (_) => <int>{});
    _otherSelected = List.filled(n, false);
    _otherControllers = List.generate(n, (_) => TextEditingController());
  }

  @override
  void dispose() {
    for (final c in _otherControllers) {
      c.dispose();
    }
    super.dispose();
  }

  bool get _canSubmit {
    if (_submitting || _sent || widget.onSubmit == null) return false;
    for (var i = 0; i < widget.prompt.questions.length; i++) {
      final hasOption = _selected[i].isNotEmpty;
      final hasOther = _otherSelected[i] && _otherControllers[i].text.trim().isNotEmpty;
      if (!hasOption && !hasOther) return false;
    }
    return true;
  }

  Future<void> _submit() async {
    if (!_canSubmit) return;
    setState(() => _submitting = true);
    final answers = [
      for (var i = 0; i < widget.prompt.questions.length; i++)
        QuestionAnswer(
          selected: Set<int>.from(_selected[i]),
          other: _otherSelected[i] ? _otherControllers[i].text.trim() : '',
        ),
    ];
    try {
      _sent = await widget.onSubmit!(widget.prompt, answers);
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final questions = widget.prompt.questions;

    return Card.filled(
      color: scheme.surfaceContainerHigh,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      margin: const EdgeInsets.symmetric(vertical: 8),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(children: [
              Icon(Icons.help_outline, color: scheme.primary),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  context.l10n.chatAgentAsking(widget.agentName),
                  style: theme.textTheme.titleMedium,
                ),
              ),
            ]),
            for (final (qi, q) in questions.indexed) ...[
              if (qi > 0) const Divider(height: 24) else const SizedBox(height: 12),
              if (q.header.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                      decoration: BoxDecoration(
                        color: scheme.primaryContainer,
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        q.header,
                        style: theme.textTheme.labelSmall?.copyWith(color: scheme.onPrimaryContainer),
                      ),
                    ),
                  ),
                ),
              Text(q.question, style: theme.textTheme.titleSmall),
              const SizedBox(height: 8),
              for (final (oi, opt) in q.options.indexed)
                _OptionRow(
                  selected: _selected[qi].contains(oi),
                  multiSelect: q.multiSelect,
                  label: opt.label,
                  description: opt.description,
                  onTap: _submitting || _sent
                      ? null
                      : () => setState(() {
                            if (q.multiSelect) {
                              if (!_selected[qi].remove(oi)) _selected[qi].add(oi);
                            } else {
                              _selected[qi]
                                ..clear()
                                ..add(oi);
                              _otherSelected[qi] = false;
                            }
                          }),
                ),
              if (q.allowOther) ...[
                _OptionRow(
                  selected: _otherSelected[qi],
                  multiSelect: q.multiSelect,
                  label: context.l10n.commonOther,
                  description: '',
                  onTap: _submitting || _sent
                      ? null
                      : () => setState(() {
                            if (q.multiSelect) {
                              _otherSelected[qi] = !_otherSelected[qi];
                            } else {
                              _selected[qi].clear();
                              _otherSelected[qi] = true;
                            }
                          }),
                ),
                if (_otherSelected[qi])
                  Padding(
                    padding: const EdgeInsets.fromLTRB(36, 4, 0, 8),
                    child: TextField(
                      controller: _otherControllers[qi],
                      enabled: !_submitting && !_sent,
                      onChanged: (_) => setState(() {}),
                      minLines: 1,
                      maxLines: 3,
                      decoration: InputDecoration(
                        hintText: context.l10n.chatTypeAnswerHint,
                        isDense: true,
                        filled: true,
                        fillColor: scheme.surfaceContainerLowest,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: BorderSide(color: scheme.outlineVariant),
                        ),
                      ),
                    ),
                  ),
              ],
            ],
            const SizedBox(height: 12),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(
                  onPressed: widget.onTerminal,
                  child: Text(context.l10n.commonTerminal),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: _canSubmit ? _submit : null,
                  child: Text(_sent ? context.l10n.commonSent : _submitting ? context.l10n.commonSending : context.l10n.commonSubmit),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _OptionRow extends StatelessWidget {
  const _OptionRow({
    required this.selected,
    required this.multiSelect,
    required this.label,
    required this.description,
    required this.onTap,
  });

  final bool selected;
  final bool multiSelect;
  final String label;
  final String description;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final icon = multiSelect
        ? (selected ? Icons.check_box : Icons.check_box_outline_blank)
        : (selected ? Icons.radio_button_checked : Icons.radio_button_unchecked);
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, size: 22, color: selected ? scheme.primary : scheme.onSurfaceVariant),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(label, style: theme.textTheme.bodyLarge),
                  if (description.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Text(
                        description,
                        style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Compact card for an already-answered (or historical) question prompt in chat history.
class _AnsweredQuestionCard extends StatefulWidget {
  const _AnsweredQuestionCard({required this.prompt});
  final QuestionPrompt prompt;

  @override
  State<_AnsweredQuestionCard> createState() => _AnsweredQuestionCardState();
}

class _AnsweredQuestionCardState extends State<_AnsweredQuestionCard> with AutomaticKeepAliveClientMixin {
  bool _open = false;

  @override
  bool get wantKeepAlive => _open;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final prompt = widget.prompt;
    final answers = prompt.answers;
    final fallbackAnswer = answers[''];

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Material(
        color: scheme.surfaceContainer,
        borderRadius: BorderRadius.circular(16),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => setState(() {
            _open = !_open;
            updateKeepAlive();
          }),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 12, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.quiz_outlined, size: 20, color: scheme.onSurfaceVariant),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          for (final (i, q) in prompt.questions.indexed) ...[
                            if (i > 0) const SizedBox(height: 8),
                            Text(q.question, style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant)),
                            if (_answerFor(q, answers) case final ans?)
                              Padding(
                                padding: const EdgeInsets.only(top: 2),
                                child: Text(ans, style: theme.textTheme.bodyLarge),
                              ),
                          ],
                          if (prompt.questions.every((q) => _answerFor(q, answers) == null) &&
                              fallbackAnswer != null &&
                              fallbackAnswer.isNotEmpty)
                            Padding(
                              padding: const EdgeInsets.only(top: 4),
                              child: Text(fallbackAnswer, style: theme.textTheme.bodyLarge),
                            ),
                        ],
                      ),
                    ),
                    Icon(_open ? Icons.expand_less : Icons.expand_more, color: scheme.onSurfaceVariant),
                  ],
                ),
                if (_open) ...[
                  const Divider(height: 16),
                  for (final q in prompt.questions)
                    if (q.options.isNotEmpty) ...[
                      Text(q.header.isNotEmpty ? q.header : q.question, style: theme.textTheme.labelSmall),
                      const SizedBox(height: 4),
                      for (final opt in q.options)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 2),
                          child: Text(
                            '• ${opt.label}${opt.description.isNotEmpty ? ' — ${opt.description}' : ''}',
                            style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                          ),
                        ),
                      const SizedBox(height: 6),
                    ],
                  if (prompt.done && (prompt.command.output?.trim().isNotEmpty ?? false))
                    _Long(
                      prompt.command.output!.trim(),
                      style: const TextStyle(fontFamily: _mono, fontSize: 12),
                    ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  String? _answerFor(AgentQuestion q, Map<String, String> answers) {
    if (q.id.isNotEmpty && answers.containsKey(q.id)) return answers[q.id];
    if (answers.containsKey(q.question)) return answers[q.question];
    return null;
  }
}

