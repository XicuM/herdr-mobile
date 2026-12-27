import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:markdown/markdown.dart' as md;
import '../../models/agent_status.dart';
import '../../models/transcript.dart';
import '../../services/chat_feed.dart';

const _mono = 'MesloLGS Nerd Font Mono';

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
  final void Function(String url) onOpenUrl;
  final VoidCallback onTerminal;
  final void Function(String text) onRetry;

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
  });

  @override
  State<ChatView> createState() => _ChatViewState();
}

class _ChatViewState extends State<ChatView> {
  final _scroll = ScrollController();

  /// While scrolled back, the last item that was there: later ones wait, so what's being read stays put.
  String? _heldAt;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _onScroll() {
    final back = _scroll.position.pixels > 80;
    if (back && _heldAt == null && _items.isNotEmpty) setState(() => _heldAt = _items.last.id);
    if (!back && _heldAt != null) setState(() => _heldAt = null);
    if (_scroll.position.extentAfter < 400) widget.feed.loadEarlier();
  }

  /// What the options leave of the conversation.
  List<ChatItem> get _items => widget.options.apply(widget.feed.items);

  void _toLatest() {
    setState(() => _heldAt = null);
    if (_scroll.hasClients) _scroll.jumpTo(0);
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
    final sending = [for (final p in feed.pending) _pending(context, p)];
    switch (feed.state) {
      case ChatState.loading:
        return const Center(child: CircularProgressIndicator());
      case ChatState.unavailable:
        return _notice(context, Icons.speaker_notes_off_outlined, "Can't show this chat", feed.reason);
      case ChatState.empty when sending.isEmpty && widget.status != 'blocked':
        return _notice(context, Icons.forum_outlined, 'No messages yet', 'What you and Claude say will show here.');
      case ChatState.empty || ChatState.ready:
        break;
    }
    var items = _items;
    var waiting = 0;
    if (_heldAt case final id?) {
      final i = items.lastIndexWhere((x) => x.id == id);
      if (i >= 0) {
        waiting = items.length - i - 1;
        items = items.sublist(0, i + 1);
      }
    }
    final foot = <Widget>[
      ...sending,
      if (widget.status == 'blocked') _needsYou(context),
      if (widget.shells.isNotEmpty) _shells(context),
      if (widget.status == 'working') _working(context, 'working', 'Working…'),
      if (widget.status == 'monitoring' && widget.shells.isEmpty) _working(context, 'monitoring', 'Monitoring…'),
    ];
    return Column(
      children: [
        if (widget.offline case final why?)
          _Banner(icon: Icons.wifi_off, text: why, onTerminal: widget.onTerminal)
        else if (feed.stale)
          _Banner(icon: Icons.sync_problem, text: 'Not updating: what you see may be behind.', onTerminal: widget.onTerminal),
        Expanded(
          child: Stack(
            children: [
              LayoutBuilder(builder: (context, box) => _list(context, box.maxWidth, items, foot)),
              if (_heldAt != null)
                Positioned(
                  bottom: 12,
                  left: 0,
                  right: 0,
                  child: Center(
                    child: waiting > 0
                        ? FloatingActionButton.extended(
                            onPressed: _toLatest, icon: const Icon(Icons.arrow_downward), label: Text('$waiting new'))
                        : FloatingActionButton.small(
                            tooltip: 'To the latest', onPressed: _toLatest, child: const Icon(Icons.arrow_downward)),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _list(BuildContext context, double width, List<ChatItem> items, List<Widget> foot) {
    final feed = widget.feed;
    final count = foot.length + items.length + 1;
    return SelectionArea(
                // From the bottom up, so it opens on the latest and earlier pages don't move it.
                child: ListView.builder(
                  controller: _scroll,
                  reverse: true,
                  // No wider than reads well, on a tablet.
                  padding: EdgeInsets.symmetric(horizontal: math.max(16, (width - 760) / 2), vertical: 12),
                  itemCount: count,
                  findChildIndexCallback: (key) {
                    if (key is! ValueKey<String>) return null;
                    final i = items.lastIndexWhere((x) => x.id == key.value);
                    return i < 0 ? null : foot.length + items.length - 1 - i;
                  },
                  itemBuilder: (context, i) {
                    if (i < foot.length) return foot[foot.length - 1 - i];
                    i -= foot.length;
                    if (i < items.length) {
                      final item = items[items.length - 1 - i];
                      final at = items.length - 1 - i;
                      return _Item(
                        item,
                        key: ValueKey(item.id),
                        onOpenUrl: widget.onOpenUrl,
                        follows: at > 0 && items[at - 1] is ChatCommand,
                        followed: at < items.length - 1 && items[at + 1] is ChatCommand,
                      );
                    }
                    if (!feed.hasEarlier) return const SizedBox.shrink();
                    return Center(
                      child: TextButton(
                        onPressed: feed.loadingEarlier ? null : feed.loadEarlier,
                        child: Text(feed.loadingEarlier ? 'Loading…' : 'Load earlier messages'),
                      ),
                    );
                  },
                ),
              );
  }

  Widget _notice(BuildContext context, IconData icon, String title, String text) => Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 48, color: Theme.of(context).colorScheme.onSurfaceVariant),
              const SizedBox(height: 12),
              Text(title, style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: 8),
              Text(text, textAlign: TextAlign.center),
              const SizedBox(height: 16),
              FilledButton.tonalIcon(
                  onPressed: widget.onTerminal, icon: const Icon(Icons.terminal), label: const Text('Open terminal')),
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
            Text('Running in the background', style: theme.textTheme.labelLarge?.copyWith(color: scheme.onSurfaceVariant)),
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

  Widget _working(BuildContext context, String status, String text) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 12),
        child: Row(children: [
          StatusGlyph(status, size: 20),
          const SizedBox(width: 12),
          Text(text,
              style: Theme.of(context)
                  .textTheme
                  .bodyMedium
                  ?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant)),
        ]),
      );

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
                child: Text('Claude needs you',
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(color: scheme.onErrorContainer)),
              ),
            ]),
            const SizedBox(height: 8),
            Text('It is asking something in its terminal.',
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: scheme.onErrorContainer)),
            const SizedBox(height: 16),
            Align(
              alignment: Alignment.centerRight,
              child: FilledButton(
                style: FilledButton.styleFrom(backgroundColor: scheme.error, foregroundColor: scheme.onError),
                onPressed: widget.onTerminal,
                child: const Text('Answer'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _pending(BuildContext context, PendingMessage p) {
    final scheme = Theme.of(context).colorScheme;
    final trouble = p.error ?? (p.late ? 'Not confirmed yet. Check the terminal before sending it again.' : null);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Opacity(opacity: 0.6, child: _Bubble(p.text)),
        if (trouble == null)
          Text('Sending…', style: Theme.of(context).textTheme.bodySmall)
        else ...[
          Text(trouble,
              textAlign: TextAlign.end, style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: scheme.error)),
          Wrap(children: [
            TextButton(onPressed: widget.onTerminal, child: const Text('Terminal')),
            if (p.error != null)
              TextButton(
                onPressed: () {
                  widget.feed.discard(p);
                  widget.onRetry(p.text);
                },
                child: const Text('Send again'),
              ),
            TextButton(onPressed: () => widget.feed.discard(p), child: const Text('Dismiss')),
          ]),
        ],
      ],
    );
  }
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
          TextButton(onPressed: onTerminal, child: const Text('Terminal')),
        ]),
      ),
    );
  }
}

/// What the person said.
class _Bubble extends StatelessWidget {
  const _Bubble(this.text, {this.images = 0});
  final String text;
  final int images;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Align(
      alignment: Alignment.centerRight,
      child: Container(
        constraints: BoxConstraints(maxWidth: (MediaQuery.sizeOf(context).width * 0.8).clamp(0, 560)),
        margin: const EdgeInsets.only(top: 16, bottom: 8),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        decoration: BoxDecoration(
          color: scheme.primaryContainer,
          // M3's extra-large shape, with the corner it's said from squared.
          borderRadius: const BorderRadius.all(Radius.circular(24)).copyWith(bottomRight: const Radius.circular(4)),
        ),
        child: DefaultTextStyle.merge(
          // As large as the replies.
          style: Theme.of(context).textTheme.bodyLarge?.copyWith(color: scheme.onPrimaryContainer),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (images > 0) Text(images == 1 ? '1 image' : '$images images', style: const TextStyle(fontStyle: FontStyle.italic)),
              if (text.trim().isNotEmpty) _Long(text.trim()),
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
        TextButton(onPressed: () => setState(() => _all = true), child: Text('Show all ${text.length} characters')),
      ],
    );
  }
}

class _Item extends StatelessWidget {
  const _Item(this.item, {super.key, required this.onOpenUrl, this.follows = false, this.followed = false});
  final ChatItem item;

  /// Whether a command is right before it, and right after.
  final bool follows, followed;
  final void Function(String url) onOpenUrl;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    switch (item) {
      case ChatMessage(mine: true, :final text, :final images, :final queued):
        return Column(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            _Bubble(text, images: images),
            if (queued) Text('Waiting for Claude to read it', style: theme.textTheme.bodySmall),
          ],
        );
      case ChatMessage(:final text):
        return Padding(padding: const EdgeInsets.symmetric(vertical: 8), child: ChatMarkdown(text, onOpenUrl: onOpenUrl));
      case final ChatCommand command:
        return _Command(command, follows: follows, followed: followed);
      case final ChatCommands group:
        return _Group(group);
      case final ChatNote note:
        return _Note(note, onOpenUrl: onOpenUrl);
    }
  }
}

/// A reply's Markdown. Pictures show as their link: loading one would tell its server that this was read.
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
        if (href != null && RegExp(r'^https?://', caseSensitive: false).hasMatch(href)) onOpenUrl(href);
      },
      imageBuilder: (uri, _, alt) => Text('[${alt == null || alt.isEmpty ? 'image' : alt}: $uri]'),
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
              child: Text(language.isEmpty ? 'Code' : language,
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
  const _Copy(this.text);
  final String text;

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

  @override
  Widget build(BuildContext context) => IconButton(
        tooltip: 'Copy',
        iconSize: 20,
        icon: Icon(_done == null ? Icons.content_copy : Icons.check),
        onPressed: () {
          Clipboard.setData(ClipboardData(text: widget.text));
          _done?.cancel();
          setState(() => _done = Timer(const Duration(seconds: 2), () => setState(() => _done = null)));
        },
      );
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
    final shell = c.name == 'Bash';
    const mono = TextStyle(fontFamily: _mono, fontSize: 13);
    final theme = Theme.of(context);
    // Commands in a row are one group: rounded outside, nearly square where they meet.
    const outer = Radius.circular(16), inner = Radius.circular(4);
    // What it's for, when the agent said, over the command itself.
    final title = switch (c.input['description']) {
      final String s when shell && s.trim().isNotEmpty => s.trim(),
      _ => c.byUser ? 'You ran' : shell ? 'Command' : c.name,
    };
    // Its result came when it went to the background: how it's going is its task's.
    final (status, color, label) = c.task != null && c.taskEnd == null
        ? (Icons.schedule, scheme.onSurfaceVariant, 'In the background')
        : c.taskEnd == 'failed'
        ? (Icons.error_outline, scheme.error, 'Failed in the background')
        : c.taskEnd != null && c.taskEnd != 'completed'
        ? (Icons.stop_circle_outlined, scheme.onSurfaceVariant, 'Stopped')
        : !c.done
        ? (Icons.more_horiz, scheme.onSurfaceVariant, 'No result yet')
        : c.failed
            ? (Icons.error_outline, scheme.error, 'Failed')
            : (Icons.check, scheme.onSurfaceVariant, 'Done');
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
                      'Bash' => Icons.terminal,
                      'Edit' || 'MultiEdit' || 'Write' || 'NotebookEdit' => Icons.edit_outlined,
                      'Read' => Icons.description_outlined,
                      'Grep' || 'Glob' || 'WebSearch' || 'ToolSearch' => Icons.search,
                      'WebFetch' => Icons.public,
                      'Agent' || 'Task' => Icons.smart_toy_outlined,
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
                          c.taskEnd == null ? 'Went to the background' : 'In the background: ${c.taskEnd}',
                          style: theme.textTheme.labelLarge?.copyWith(color: c.taskEnd == 'failed' ? scheme.error : null),
                        ),
                      ),
                    if (c.images > 0) Text(c.images == 1 ? '1 image' : '${c.images} images'),
                    if (!c.done)
                      const Text('No result yet')
                    else if (c.output!.trim().isEmpty)
                      const Text('No output')
                    else
                      _Long(c.output!.trimRight(), style: mono.copyWith(color: c.failed ? scheme.error : null)),
                    Align(
                      alignment: Alignment.centerRight,
                      child: _Copy([shell ? c.summary : '${c.name} ${c.summary}', c.output ?? ''].join('\n').trim()),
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
    final text = value is String ? value : const JsonEncoder.withIndent('  ').convert(value);
    final dark = Theme.of(context).brightness == Brightness.dark;
    final (mark, color) = switch (key) {
      'old_string' => ('- ', dark ? const Color(0xFFF38BA8) : const Color(0xFFB3261E)),
      'new_string' => ('+ ', dark ? const Color(0xFFA6E3A1) : const Color(0xFF2E6B2B)),
      _ => ('', null),
    };
    return [
      if (key != 'command' && mark.isEmpty)
        Text(key, style: Theme.of(context).textTheme.labelSmall?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant)),
      Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: _Long(mark.isEmpty ? text : text.split('\n').map((l) => '$mark$l').join('\n'), style: mono.copyWith(color: color)),
      ),
    ];
  }
}

/// Commands in a row, folded to how many there are and whether any failed.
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
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Material(
            color: scheme.surfaceContainer,
            borderRadius: BorderRadius.vertical(top: const Radius.circular(16), bottom: Radius.circular(_open ? 4 : 16)),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: () => setState(() {
                _open = !_open;
                updateKeepAlive();
              }),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 12, 12),
                child: Row(children: [
                  Icon(Icons.terminal, color: scheme.onSurfaceVariant),
                  const SizedBox(width: 16),
                  Expanded(child: Text('${all.length} commands', style: theme.textTheme.bodyLarge)),
                  if (failed > 0)
                    Text('$failed failed', style: theme.textTheme.labelLarge?.copyWith(color: scheme.error)),
                  Icon(_open ? Icons.expand_less : Icons.expand_more, color: scheme.onSurfaceVariant),
                ]),
              ),
            ),
          ),
          if (_open)
            for (final (i, c) in all.indexed)
              _Command(c, key: ValueKey(c.id), follows: true, followed: i < all.length - 1),
        ],
      ),
    );
  }
}

class _Note extends StatefulWidget {
  const _Note(this.note, {required this.onOpenUrl});
  final ChatNote note;
  final void Function(String url) onOpenUrl;

  @override
  State<_Note> createState() => _NoteState();
}

class _NoteState extends State<_Note> with AutomaticKeepAliveClientMixin {
  bool _open = false;

  @override
  bool get wantKeepAlive => _open;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final note = widget.note;
    final scheme = Theme.of(context).colorScheme;
    final more = note.body.isNotEmpty || note.items.isNotEmpty;
    final bad = note.kind == NoteKind.error || note.kind == NoteKind.unsupported;
    final color = bad ? scheme.error : scheme.onSurfaceVariant;
    // A break in the conversation is a labelled divider.
    final rule = note.kind == NoteKind.compacted
        ? const Expanded(child: Divider(indent: 12))
        : null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: more
              ? () => setState(() {
                    _open = !_open;
                    updateKeepAlive();
                  })
              : null,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 12),
            child: Row(children: [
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
              Flexible(
                flex: rule == null ? 1 : 0,
                fit: rule == null ? FlexFit.tight : FlexFit.loose,
                child: Text(
                  note.kind == NoteKind.rewound
                      ? 'Rewound: ${note.items.length} ${note.items.length == 1 ? 'entry' : 'entries'} left behind'
                      : note.title,
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: color),
                ),
              ),
              if (rule != null) rule,
              if (more) Icon(_open ? Icons.expand_less : Icons.expand_more, color: color),
            ]),
          ),
        ),
        if (_open && note.body.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(left: 36, bottom: 12),
            child: _Long(note.body, style: TextStyle(color: scheme.onSurfaceVariant)),
          ),
        if (_open && note.items.isNotEmpty)
          Container(
            margin: const EdgeInsets.only(left: 7, bottom: 8),
            padding: const EdgeInsets.only(left: 12),
            decoration: BoxDecoration(border: Border(left: BorderSide(color: scheme.outlineVariant, width: 2))),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final (at, i) in note.items.indexed)
                  _Item(
                    i,
                    onOpenUrl: widget.onOpenUrl,
                    follows: at > 0 && note.items[at - 1] is ChatCommand,
                    followed: at < note.items.length - 1 && note.items[at + 1] is ChatCommand,
                  ),
              ],
            ),
          ),
      ],
    );
  }
}
