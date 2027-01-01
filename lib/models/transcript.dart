import 'dart:convert';
import 'package:markdown/markdown.dart' as md;
import 'delivery.dart';

/// The transcript format an agent writes on its computer.
enum TranscriptFormat {
  claude('Claude', "Claude Code's"),
  antigravity('Antigravity', "Antigravity's"),
  codex('Codex', "Codex's"),
  opencode('OpenCode', "OpenCode's");

  const TranscriptFormat(this.displayName, this.possessive);
  final String displayName;
  final String possessive;
}

/// One thing the chat shows, in the order it happened.
sealed class ChatItem {
  ChatItem(this.id, this.time);

  /// Unique and stable across rebuilds: the entry's uuid and the block's place in it, or a tool call's id.
  final String id;
  final DateTime? time;
}

/// A file attached to a user's message, resolved from its `@`-reference or transcript metadata.
class ChatAttachment {
  const ChatAttachment({required this.name, this.path});

  /// Display filename, e.g. `image.png`.
  final String name;

  /// Full remote or local path when known.
  final String? path;

  bool get isImage => isImageName(name);

  @override
  bool operator ==(Object other) =>
      identical(this, other) || (other is ChatAttachment && other.name == name && other.path == path);

  @override
  int get hashCode => Object.hash(name, path);
}

final _imageExtension = RegExp(r'\.(?:png|jpe?g|gif|webp)$', caseSensitive: false);

/// Whether [name] ends in an image extension the app can render inline.
bool isImageName(String name) => _imageExtension.hasMatch(name.trim());

String _basename(String path) {
  final clean = path.endsWith('/') ? path.substring(0, path.length - 1) : path;
  final slash = clean.lastIndexOf('/');
  return slash >= 0 ? clean.substring(slash + 1) : clean;
}

final _attachmentRefPattern = RegExp(
  r'(?<=^|\s)(?:'
  r'@"((?:/|~/)[^"]+)"' // 1: quoted @-path
  r'|@((?:/|~/)[^\s<]*[^\s<.,;:!?)])' // 2: unquoted @-path, less a tag or punctuation right after it
  r'|@\[([^\]]+)\]' // 3: Antigravity @[label]
  r'|"((?:/|~/)[^"]+/herdr-core/[^"]+/files/[^"]+)"' // 4: quoted Codex herdr-core path
  r'|((?:/|~/)[^\s]+/herdr-core/[^\s]+/files/[^\s]+)' // 5: unquoted Codex herdr-core path
  r')',
);

final _hcMessage = RegExp(r'^\s*<hc(?: from="([^"]*)")?>(.*)</hc>\s*$', dotAll: true);
final _pastedTag = RegExp(r'^</?pasted_content(?: id="[^"]*")?>[ \t]*\n?', multiLine: true);

/// A message of the person's without the tags it was wrapped in on its way: `hc send`'s, which say what terminal
/// it's from, and Claude Code's around what was pasted.
String _unwrapped(String raw) {
  var text = raw;
  if (_hcMessage.firstMatch(raw) case final m?) {
    final from = m.group(1) ?? '';
    text = from.isEmpty ? m.group(2)! : 'From $from: ${m.group(2)!.trimLeft()}';
  }
  return text.contains('pasted_content') ? text.replaceAll(_pastedTag, '') : text;
}

/// Extracts attachment references from [raw], returning the cleaned text and deduplicated attachments.
///
/// Matches only at the start of the string or after whitespace, so emails (`user@example.com`) and URLs
/// are left untouched. [extra] supplies attachments whose paths are stored out of band (e.g. Antigravity's
/// `<ADDITIONAL_METADATA>` block).
({String text, List<ChatAttachment> attachments}) extractMessageAttachments(
  String raw, {
  List<ChatAttachment> extra = const [],
}) {
  final extraByName = <String, ChatAttachment>{
    for (final a in extra)
      if (a.path != null) a.name: a,
  };
  final found = <ChatAttachment>[];

  void add(ChatAttachment a) {
    final idx = found.indexWhere((e) =>
        (a.path != null && e.path == a.path) || (e.name == a.name && (e.path == null || a.path == null)));
    if (idx >= 0) {
      if (found[idx].path == null && a.path != null) found[idx] = a;
    } else {
      found.add(a);
    }
  }

  final stripped = _unwrapped(raw).replaceAllMapped(_attachmentRefPattern, (m) {
    if (m.group(1) case final p?) {
      add(ChatAttachment(name: _basename(p), path: p));
    } else if (m.group(2) case final p?) {
      add(ChatAttachment(name: _basename(p), path: p));
    } else if (m.group(3) case final label?) {
      add(extraByName[label] ?? ChatAttachment(name: label));
    } else if (m.group(4) case final p?) {
      add(ChatAttachment(name: _basename(p), path: p));
    } else if (m.group(5) case final p?) {
      add(ChatAttachment(name: _basename(p), path: p));
    }
    return '';
  });

  for (final a in extra) {
    add(a);
  }

  final cleaned = stripped
      .split('\n')
      .map((line) => line.replaceAll(RegExp(r'[ \t]{2,}'), ' ').replaceFirst(RegExp(r'[ \t]+$'), ''))
      .join('\n')
      .trim();

  return (text: cleaned, attachments: found);
}

/// Something said: by the person ([mine], in a bubble) or by the agent (Markdown on the background).
class ChatMessage extends ChatItem {
  ChatMessage(
    super.id,
    super.time,
    this.text, {
    required this.mine,
    this.images = 0,
    this.queued = false,
    this.attachments = const [],
  });
  final String text;
  final bool mine;

  /// Pictures sent with it, which aren't downloaded.
  final int images;

  /// Typed while the agent worked, and not read by it yet.
  final bool queued;

  /// Files resolved from transcript metadata (e.g. Antigravity's `<ADDITIONAL_METADATA>` or OpenCode files).
  final List<ChatAttachment> attachments;
}

/// A message sent to this agent by another session, sub-agent, or teammate.
class ChatPeerMessage extends ChatItem {
  ChatPeerMessage(
    super.id,
    super.time,
    this.text, {
    this.from = '',
    this.queued = false,
  });
  final String from;
  final String text;
  final bool queued;
}

/// What the agent said last, after the person's last message, for a notification: its Markdown as plain text,
/// cut at [max] characters. Null when it said nothing since.
String? lastSaid(List<ChatItem> items, {int max = 300}) {
  for (final i in items.reversed) {
    if (i is! ChatMessage || i.queued) continue;
    if (i.mine) return null;
    final text = i.text
        .replaceAll(RegExp(r'^\s*(```|~~~).*$', multiLine: true), '')
        .replaceAllMapped(RegExp(r'!?\[([^\]]*)\]\([^)]*\)'), (m) => m[1]!)
        .replaceAll(RegExp(r'^\s*(#{1,6}|>)\s+', multiLine: true), '')
        .replaceAll(RegExp(r'^\s*[-*+]\s+', multiLine: true), '• ')
        .replaceAll(RegExp(r'\*\*|`'), '')
        .replaceAll(RegExp(r'\s*\n\s*'), '\n')
        .trim();
    if (text.isEmpty) continue;
    if (text.runes.length <= max) return text;
    final cut = String.fromCharCodes(text.runes.take(max));
    final space = cut.lastIndexOf(RegExp(r'\s'));
    return '${space > max ~/ 2 ? cut.substring(0, space) : cut}…';
  }
  return null;
}

/// What to read aloud of [items]: the question [asking] stands for, else the agent's last message since the
/// person's. Null when there's nothing to say, as in a reply that's only code.
String? toSpeak(List<ChatItem> items, {bool asking = false}) {
  if (asking) {
    final questions = activeQuestionIn(items)?.questions;
    if (questions == null) return null;
    return [
      for (final q in questions) ...[
        q.question,
        for (final (i, o) in q.options.indexed) '${i + 1}. ${o.label}',
      ]
    ].join('\n');
  }
  for (final i in items.reversed) {
    if (i is! ChatMessage || i.queued) continue;
    return i.mine ? null : spoken(i.text);
  }
  return null;
}

/// [markdown] as it's said, a line for each paragraph or list item: no code blocks nor tables, a link by its
/// text, an address by its site and a file by its name. Null when that leaves nothing.
String? spoken(String markdown) {
  final lines = <String>[];
  String inline(md.Node n) => switch (n) {
        md.Element(tag: 'code') => n.textContent.replaceFirstMapped(
            RegExp(r'^[\w.~@-]*(?:/[\w.@-]+)*/([\w@-]*\.[\w.@-]+)(?::\d+)*$'), (m) => m[1]!),
        md.Element(tag: 'br') => '\n',
        md.Element(tag: 'img') => n.attributes['alt'] ?? '',
        md.Element(:final children) => (children ?? const []).map(inline).join(),
        _ => n.textContent,
      };
  const blocks = {'p', 'ul', 'ol', 'li', 'blockquote', 'h1', 'h2', 'h3', 'h4', 'h5', 'h6', 'pre', 'table', 'hr'};
  void walk(List<md.Node> nodes, [String mark = '']) {
    var text = StringBuffer(mark);
    var said = false;
    void flush() {
      if (said) lines.add('$text');
      text = StringBuffer();
      said = false;
    }

    for (final n in nodes) {
      if (n is! md.Element || !blocks.contains(n.tag)) {
        final s = inline(n);
        text.write(s);
        said = said || s.trim().isNotEmpty;
        continue;
      }
      if (n.tag == 'p' && !said) {
        // A list item's own paragraph keeps its number.
        text.write(n.children!.map(inline).join());
        said = true;
        flush();
        continue;
      }
      flush();
      if (const {'pre', 'table', 'hr'}.contains(n.tag)) continue;
      if (n.tag == 'ol') {
        final start = int.tryParse(n.attributes['start'] ?? '') ?? 1;
        for (final (i, li) in n.children!.indexed) {
          walk((li as md.Element).children ?? const [], '${start + i}. ');
        }
      } else {
        walk(n.children ?? const []);
      }
    }
    flush();
  }

  walk(md.Document(extensionSet: md.ExtensionSet.gitHubFlavored, encodeHtml: false).parse(markdown));
  final text = lines
      .join('\n')
      .replaceAll(RegExp(r'</?[a-zA-Z][^>\n]*>'), '')
      .replaceAllMapped(RegExp(r'https?://(?:www\.)?([^\s/:?#]+)[^\s)]*'), (m) => m[1]!)
      .split('\n')
      .map((l) => l.trim())
      .where((l) => l.contains(RegExp(r'[\p{L}\p{N}]', unicode: true)))
      .join('\n');
  return text.isEmpty ? null : text;
}

/// A tool call and, once it's in, its result.
class ChatCommand extends ChatItem {
  ChatCommand(super.id, super.time, this.name, this.input, {this.byUser = false});
  final String name;
  final Map input;

  /// Run by the person with `!`, not by the agent.
  final bool byUser;
  String? output;
  bool failed = false;
  int images = 0;
  bool get done => output != null;

  /// Its background task, when it went on after its result, and how that ended (`completed`, `failed`…).
  String? task;
  String? taskEnd;

  /// The picture it read, by its path, when that's what its result was. Not one the person sent (herdr-core keeps
  /// those in its own folder), which their message shows already.
  String? get picture {
    if (images == 0 || !done || failed) return null;
    if (const ['command', 'cmd', 'CommandLine'].any(input.containsKey)) return null;
    final path = summary;
    return isImageName(path) && !_sentFile.hasMatch(path) ? path : null;
  }

  static final _sentFile = RegExp(r'/herdr-core/.+/files/');

  /// What it does, in a line: the command, the file, the query…
  String get summary {
    for (final key in const [
      'command',
      'cmd',
      'CommandLine',
      'file_path',
      'Path',
      'AbsolutePath',
      'TargetFile',
      'notebook_path',
      'DirectoryPath',
      'pattern',
      'Pattern',
      'query',
      'Query',
      'url',
      'Url',
      'skill',
      'description',
      'subject',
      'toolSummary',
      'path',
      'Role',
      'prompt',
      'Prompt',
      'message',
      'Message',
    ]) {
      if (input[key] case final String s when s.trim().isNotEmpty) return s.trim();
    }
    return input.isEmpty ? '' : jsonEncode(input);
  }
}

/// Commands run one after another, as one line until it's opened.
class ChatCommands extends ChatItem {
  ChatCommands(this.commands) : super(commands.first.id, commands.first.time);
  final List<ChatCommand> commands;

  /// Only files read, by the name each agent gives that, so they can say which.
  bool get reads => commands.every((c) => const {'Read', 'read', 'read_file', 'view_file'}.contains(c.name));
}

/// A file the agent sent, which no transcript has: [placeFiles] puts it among what does.
class ChatFile extends ChatItem {
  ChatFile(this.file) : super('file:${file.id}', file.sentAt);
  final Delivery file;
}

/// [files] (oldest first) in [items] by when they were sent, each at the end of the turn it was sent in:
/// before the next user message, or after the last item. Left out are those sent before the first item, by an
/// earlier conversation in the same terminal or further back than what's loaded; with no times to go by, none can be.
({List<ChatItem> items, List<Delivery> out}) placeFiles(List<ChatItem> items, List<Delivery> files) {
  if (files.isEmpty) return (items: items, out: const []);
  final timed = items.any((i) => i.time != null);
  final after = <int, List<Delivery>>{};
  final out = <Delivery>[];
  for (final f in files) {
    final at = !timed || f.sentAt == null
        ? items.length - 1
        : items.lastIndexWhere((i) => i.time != null && !i.time!.isAfter(f.sentAt!));
    if (at < 0) {
      out.add(f);
      continue;
    }
    final nextUser = items.indexWhere((i) => i is ChatMessage && i.mine && !i.queued, at + 1);
    final end = nextUser < 0 ? items.length - 1 : nextUser - 1;
    (after[end] ??= []).add(f);
  }
  return (
    items: [
      for (final (i, item) in items.indexed) ...[item, for (final f in after[i] ?? const <Delivery>[]) ChatFile(f)]
    ],
    out: out,
  );
}

/// What of the agent's work its chat shows. Commands in a row are always folded into [ChatCommands].
class ChatOptions {
  const ChatOptions({this.thinking = true, this.events = true, this.rail = true, this.textScale = 1});
  final bool thinking, events;

  /// Marks on the right to jump between the person's messages.
  final bool rail;
  final double textScale;

  List<ChatItem> apply(List<ChatItem> items) {
    final out = <ChatItem>[];
    var run = <ChatCommand>[];
    void flush() {
      out.addAll(run.length > 1 ? [ChatCommands(run)] : run);
      run = [];
    }

    for (final i in items) {
      if (i is ChatNote && ((!thinking && i.kind == NoteKind.thinking) || (!events && i.kind == NoteKind.event))) continue;
      if (i is ChatCommand && isTaskCommand(i)) continue;
      if (i is ChatCommand && (isQuestionCommand(i) || planOf(i) != null || peerMessageOf(i) != null)) {
        flush();
        out.add(i);
      } else if (i is ChatCommand) {
        run.add(i);
      } else {
        flush();
        out.add(i);
      }
    }
    flush();
    return out;
  }
}

enum NoteKind { info, error, compacted, thinking, event, rewound, unsupported }

/// Anything else: a divider or a small line, with [body] behind a tap.
class ChatNote extends ChatItem {
  ChatNote(super.id, super.time, this.kind, this.title, [this.body = '', this.items = const []]);
  final NoteKind kind;
  final String title;
  final String body;

  /// The conversation a rewind left behind.
  final List<ChatItem> items;
}

/// Reads Claude Code's transcript (`~/.claude/projects/*/<session>.jsonl`) into [ChatItem]s.
///
/// The format is Claude Code's own and undocumented, so the rule is that nothing said or run is ever dropped
/// silently: an entry or block with content this doesn't know becomes a [NoteKind.unsupported] note.
///
/// [first] is the number of the first of [lines] in the whole transcript: what has no id of its own goes by its
/// line, which stays the same when earlier ones are loaded.
///
/// Entries form a tree by `parentUuid`. Parallel tool calls fork it, each result hanging from its own call, so
/// the branch the last entry is on isn't the whole conversation: what's off it was rewound only where another
/// prompt, or another reply, took its place.
List<ChatItem> parseTranscript(Iterable<String> lines, {int first = 1}) {
  final entries = <Map>[];
  final byId = <String, Map>{};
  final out = <ChatItem>[];
  var n = first - 1;
  for (final line in lines) {
    n++;
    if (line.trim().isEmpty) continue;
    Object? e;
    try {
      e = jsonDecode(line);
    } on FormatException {
      e = null;
    }
    if (e is! Map) {
      e = {'type': 'unreadable', 'line': line};
    }
    final id = e['uuid'];
    if (id is String) {
      if (byId.containsKey(id)) continue; // repeated by a resume
      byId[id] = e;
    }
    e['#'] = (id is String) ? id : 'line$n';
    entries.add(e);
  }

  Object? parentOf(Map e) => e['parentUuid'] ?? e['logicalParentUuid'];
  Object? messageId(Map e) {
    final message = e['message'];
    return e['type'] == 'assistant' && message is Map ? message['id'] : null;
  }

  final live = <String>{};
  final liveMessages = <Object>{};
  Map? at = entries.where((e) => e['uuid'] is String && e['isSidechain'] != true).lastOrNull;
  while (at != null && live.add(at['uuid'])) {
    if (messageId(at) case final id?) liveMessages.add(id);
    at = byId[parentOf(at)];
  }

  // Whether an entry was rewound, worked out from its parent's so each is looked at once.
  final gone = <String, bool>{};
  bool rewound(Map e) {
    final path = <Map>[];
    Map? x = e;
    var result = false;
    while (x != null) {
      final id = x['uuid'];
      if (id is! String || live.contains(id)) break;
      if (gone[id] case final known?) {
        result = known;
        break;
      }
      if (path.contains(x)) break;
      path.add(x);
      x = byId[parentOf(x)];
    }
    // From the fork down. One whose parent isn't loaded can't be judged: it shows.
    for (final p in path.reversed) {
      final parent = byId[parentOf(p)];
      if (!result && parent != null && live.contains(parent['uuid'])) {
        result = switch (p['type']) {
          'assistant' => !liveMessages.contains(messageId(p)),
          'user' => p['isMeta'] != true && !_isResult(p),
          _ => false,
        };
      }
      gone[p['uuid']] = result;
    }
    return result;
  }

  final calls = <String, ChatCommand>{};
  final ended = <String, String>{}; // background tasks that are over, and how
  final shells = <String, ChatCommand>{};
  final queue = <(String, DateTime?, String)>[];
  List<ChatItem>? branch;

  for (final e in entries) {
    if (e['isSidechain'] == true) continue; // a sub-agent's own talk; its call shows what it answered
    if (e['type'] == 'queue-operation') {
      _queue(queue, e);
      continue;
    }
    final items = _read(e, calls, shells);
    for (final i in items) {
      if (i is! ChatNote || i.kind != NoteKind.event) continue;
      if (_tag(i.body, 'task-id') case final id?) ended[id] = _tag(i.body, 'status') ?? 'completed';
    }
    // A compaction is written twice, as a boundary and then its summary, and shows once: the boundary, with
    // the summary behind it.
    if (items.lastOrNull case ChatNote(kind: NoteKind.compacted, body: != '') && final summary) {
      final list = branch ?? out;
      final at = list.lastIndexWhere((i) => i is ChatMessage || i is ChatNote && i.kind == NoteKind.compacted);
      if (at >= 0) {
        if (list[at] case ChatNote(kind: NoteKind.compacted, body: '') && final boundary) {
          list[at] = ChatNote(boundary.id, boundary.time, boundary.kind, boundary.title, summary.body);
          items.removeLast();
        }
      }
    }
    // A manual /compact is written after its boundary and summary, though it asked for them.
    if (items.length == 1 && items.first is ChatMessage) {
      final message = items.first as ChatMessage;
      final list = branch ?? out;
      if (message.mine && (message.text == '/compact' || message.text.startsWith('/compact ')) && list.isNotEmpty) {
        if (list.last case ChatNote(kind: NoteKind.compacted) && final compacted) {
          final after = message.time != null && compacted.time != null && message.time!.isAfter(compacted.time!);
          if (!after) {
            list.insert(list.length - 1, message);
            continue;
          }
        }
      }
    }
    if (items.isEmpty) continue;
    if (e['uuid'] is String && rewound(e)) {
      if (branch == null) {
        branch = [];
        out.add(ChatNote('rewound:${e['#']}', _time(e), NoteKind.rewound, 'Rewound', '', branch));
      }
      branch.addAll(items);
    } else {
      branch = null;
      out.addAll(items);
    }
  }
  for (final c in calls.values) {
    if (c.name == 'TaskStop' && c.done && !c.failed) ended.putIfAbsent('${c.input['task_id']}', () => 'stopped');
  }
  for (final c in calls.values) {
    c.taskEnd = ended[c.task];
  }
  for (final (id, time, text) in queue) {
    out.add(_automatic.hasMatch(text) ? _event(id, time, text, queued: true) : ChatMessage(id, time, text, mine: true, queued: true));
  }
  return out;
}

/// What's queued without the person typing it: the queue's entries have no origin, only these tags.
final _automatic = RegExp(r'^\s*(?:<(?:task-notification|cross-session-message|agent-message|teammate-message)[\s>]|\[Cross-session idle notice\])');

/// Another session's message is queued with this in its tag, and removed without it.
final _hopChain = RegExp(r'(?<=^<cross-session-message[^>]*) hop-chain="[^"]*"');

/// Messages waiting for the agent: each leaves when it's read, and is then an entry of its own.
void _queue(List<(String, DateTime?, String)> queue, Map e) {
  final content = e['content'];
  final text = content is String ? content.replaceFirst(_hopChain, '') : null;
  switch (e['operation']) {
    case 'enqueue':
      // One without words holds its place, so a dequeue takes the right one.
      queue.add(('queued:${e['#']}:${e['timestamp']}', _time(e), text ?? ''));
    case 'dequeue':
      if (queue.isNotEmpty) queue.removeAt(0);
    case 'remove':
      final i = queue.indexWhere((q) => q.$3 == text);
      if (i >= 0) {
        queue.removeAt(i);
      } else if (text == null && queue.isNotEmpty) {
        queue.removeAt(0);
      }
    default: // popAll: back in the prompt to edit
      queue.clear();
  }
}

DateTime? _time(Map e) => DateTime.tryParse('${e['timestamp']}')?.toLocal();

bool _isResult(Map e) {
  final message = e['message'];
  final c = message is Map ? message['content'] : null;
  return c is List && c.any((b) => b is Map && b['type'] == 'tool_result');
}

final ansiPattern = RegExp(r'\x1b\[[0-9;:?]*[ -/]*[@-~]|\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)');

/// What a command wrote, as a terminal would leave it: no escape codes, and of a line drawn over with carriage
/// returns, as progress is, its last state.
String _cleanOutput(String s) {
  final text = s.replaceAll(ansiPattern, '');
  if (!text.contains('\r')) return text;
  return text.split('\n').map((line) {
    var end = line.length;
    while (end > 0 && line.codeUnitAt(end - 1) == 13) {
      end--;
    }
    return end == 0 ? '' : line.substring(line.lastIndexOf('\r', end - 1) + 1, end);
  }).join('\n');
}

String? _tag(String text, String name) =>
    RegExp('<$name>(.*)</$name>', dotAll: true).firstMatch(text)?.group(1)?.replaceAll(ansiPattern, '').trim();

ChatNote _unsupported(String id, DateTime? time, String what, Object? body) => ChatNote(id, time,
    NoteKind.unsupported, "Can't show this here: $what", body is String ? body : const JsonEncoder.withIndent('  ').convert(body));

/// How far a compaction brought the conversation down, when Claude Code says.
String _compacted(Object? metadata) {
  if (metadata case {'preTokens': final int before, 'postTokens': final int after}) {
    String k(int n) => n < 1000 ? '$n' : '${(n / 1000).round()}k';
    return 'Compacted ${k(before)} → ${k(after)}';
  }
  return 'Conversation compacted';
}

List<ChatItem> _read(Map e, Map<String, ChatCommand> calls, Map<String, ChatCommand> shells) {
  final id = e['#'] as String, time = _time(e);
  try {
    switch (e['type']) {
      case 'assistant':
        return _assistant(e, id, time, calls);
      case 'user':
        return _user(e, id, time, calls, shells);
      case 'system':
        final content = e['content'];
        if (e['subtype'] == 'compact_boundary') return [ChatNote(id, time, NoteKind.compacted, _compacted(e['compactMetadata']))];
        if (content is! String || content.trim().isEmpty) {
          return [if (e['error'] != null) ChatNote(id, time, NoteKind.error, 'Error', '${e['error']}')];
        }
        if (_command(id, time, content) case final item?) return [item];
        return [ChatNote(id, time, e['level'] == 'error' ? NoteKind.error : NoteKind.info, content.replaceAll(ansiPattern, '').trim())];
      case 'attachment':
        final a = e['attachment'];
        if (a is! Map || a['type'] != 'queued_command') return const []; // context for the model
        final human = a['isMeta'] != true &&
            a['commandMode'] != 'task-notification' &&
            ((a['origin'] as Map?)?['kind'] ?? 'human') == 'human';
        final (text, images, rest) = _content(a['prompt'], id, time);
        return [
          if (!human)
            _event(id, time, text)
          else if (text.isNotEmpty || images > 0)
            _command(id, time, text) ?? ChatMessage(id, time, text, mine: true, images: images),
          ...rest,
        ];
      case 'unreadable':
        return [_unsupported(id, time, 'a line that could not be read', '${e['line']}')];
      default:
        // Bookkeeping (modes, titles, copies of the API's requests) has no message or no place in the
        // conversation's tree; anything with both is shown.
        return [if (e['message'] != null && e['uuid'] != null) _unsupported(id, time, 'a "${e['type']}" entry', e['message'])];
    }
  } catch (error) {
    // Not shaped as expected: a field changed type.
    return [_unsupported(id, time, 'a "${e['type']}" entry', {...e}..remove('#'))];
  }
}

List<ChatItem> _assistant(Map e, String id, DateTime? time, Map<String, ChatCommand> calls) {
  final content = (e['message'] as Map)['content'];
  final blocks = content is String ? [{'type': 'text', 'text': content}] : content as List;
  final out = <ChatItem>[];
  for (final (i, b) in blocks.indexed) {
    final at = '$id:$i';
    switch (b['type']) {
      case 'text':
        final text = b['text'] as String;
        if (text.trim().isEmpty) break;
        out.add(e['isApiErrorMessage'] == true
            ? ChatNote(at, time, NoteKind.error, text)
            : ChatMessage(at, time, text, mine: false));
      case 'thinking':
        final text = b['thinking'];
        if (text is String && text.trim().isNotEmpty) out.add(ChatNote(at, time, NoteKind.thinking, 'Thought', text));
      case 'redacted_thinking':
        break; // encrypted: there's nothing to show
      case 'tool_use' || 'server_tool_use' || 'mcp_tool_use':
        final call = ChatCommand(b['id'] as String, time, b['name'] as String, b['input'] as Map? ?? const {});
        // Its result may be in already, when it's from before what's loaded.
        if (calls.containsKey(call.id)) break;
        calls[call.id] = call;
        out.add(call);
      case final String type when type.endsWith('_tool_result') && calls[b['tool_use_id']] != null:
        _result(calls[b['tool_use_id']]!, b);
      default:
        out.add(_unsupported(at, time, 'a "${b['type']}" block', b));
    }
  }
  return out;
}

List<ChatItem> _user(Map e, String id, DateTime? time, Map<String, ChatCommand> calls, Map<String, ChatCommand> shells) {
  final content = (e['message'] as Map)['content'];
  final out = <ChatItem>[];
  if (content is List) {
    for (final b in content) {
      if (b is! Map || b['type'] != 'tool_result') continue;
      final callId = b['tool_use_id'] as String;
      var call = calls[callId];
      if (call == null) {
        // Its call is further back than what's loaded.
        call = calls[callId] = ChatCommand(callId, time, 'Result of an earlier command', const {});
        out.add(call);
      }
      _result(call, b);
      final more = e['toolUseResult'];
      if (more is Map && more['backgroundTaskId'] is String) call.task = more['backgroundTaskId'];
    }
  }
  final (text, images, rest) = _content(content, id, time);
  out.addAll(rest);
  if (text.trim().isEmpty && images == 0) return out;
  if (e['isCompactSummary'] == true) return out..add(ChatNote(id, time, NoteKind.compacted, 'Conversation compacted', text));
  if (text.startsWith('<local-command-caveat>')) return out; // a note to the model about the next entry
  if (text.startsWith('<bash-input>')) {
    final call = ChatCommand(id, time, 'Bash', {'command': _tag(text, 'bash-input') ?? text}, byUser: true);
    shells[id] = call;
    return out..add(call);
  }
  if (text.startsWith('<bash-stdout>') || text.startsWith('<bash-stderr>')) {
    final output = [_tag(text, 'bash-stdout'), _tag(text, 'bash-stderr')].nonNulls.where((s) => s.isNotEmpty).join('\n');
    if (shells[e['parentUuid']] case final call?) {
      call.output = output;
      return out;
    }
    return out..add(ChatNote(id, time, NoteKind.info, 'Command output', output));
  }
  if (_command(id, time, text) case final item?) return out..add(item);
  if (RegExp(r'^\[Request interrupted by user[^\]]*\]$').hasMatch(text.trim())) {
    return out..add(ChatNote(id, time, NoteKind.info, 'Interrupted'));
  }
  final kind = (e['origin'] as Map?)?['kind'];
  if (e['isMeta'] == true || (kind != null && kind != 'human') || text.startsWith('<task-notification>')) {
    if (e['isMeta'] == true && e['sourceToolUseID'] is String) {
      final sourceId = e['sourceToolUseID'] as String;
      final clean = _cleanOutput(text);
      if (calls[sourceId] case final call?) {
        if (clean.trim().isNotEmpty) {
          call.output = call.output == null || call.output!.trim().isEmpty
              ? clean
              : '${call.output!.trimRight()}\n\n$clean';
        }
        call.images += images;
        return out;
      }
      if (e['invokedSkill'] case {'name': final String name}) {
        final call = calls[sourceId] = ChatCommand(sourceId, time, 'Skill', {'skill': name})
          ..output = clean
          ..images = images;
        return out..add(call);
      }
    }
    return out..add(_event(id, time, text));
  }
  return out..add(ChatMessage(id, time, text, mine: true, images: images));
}

/// A slash command, or what one answered.
ChatItem? _command(String id, DateTime? time, String text) {
  if (text.startsWith('<command-name>') || text.startsWith('<command-message>')) {
    final name = _tag(text, 'command-name');
    if (name == null) return null;
    return ChatMessage(id, time, '$name ${_tag(text, 'command-args') ?? ''}'.trim(), mine: true);
  }
  for (final tag in const ['local-command-stdout', 'local-command-stderr']) {
    if (!text.startsWith('<$tag>')) continue;
    final output = _tag(text, tag) ?? text;
    return ChatNote(id, time, tag.endsWith('err') ? NoteKind.error : NoteKind.info, output.isEmpty ? 'Done' : output);
  }
  return null;
}

/// What reached the agent without the person typing it: another agent's message, or a background task's end.
ChatItem _event(String id, DateTime? time, String text, {bool queued = false}) =>
    _peerMessage(id, time, text, queued: queued) ??
    ChatNote(id, time, NoteKind.event, _tag(text, 'summary') ?? 'Sent to the agent automatically', text);

final _peerTag = RegExp(
  r'<(cross-session-message|agent-message|teammate-message)(\s[^>]*)?>(.*?)</\1>',
  dotAll: true,
);
final _xmlAttr = RegExp(r'([\w-]+)="([^"]*)"');

String _xmlUnescape(String s) => s
    .replaceAll('&quot;', '"')
    .replaceAll('&apos;', "'")
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&amp;', '&');

/// Another session's, sub-agent's or teammate's message, stripped of its XML wrapper and boilerplate.
ChatPeerMessage? _peerMessage(String id, DateTime? time, String text, {bool queued = false}) {
  final match = _peerTag.firstMatch(text);
  if (match == null) return null;
  final body = match.group(3)!.trim();
  if (body.isEmpty) return null;
  final attrs = <String, String>{
    if (match.group(2) case final raw?)
      for (final a in _xmlAttr.allMatches(raw)) a.group(1)!: _xmlUnescape(a.group(2)!).trim(),
  };
  String from = '';
  if (attrs['from-name'] case final name? when name.isNotEmpty) {
    from = name;
  } else if (attrs['teammate_id'] case final teammate? when teammate.isNotEmpty) {
    from = teammate;
  } else if (attrs['from'] case final raw? when raw.isNotEmpty && !raw.startsWith('uds:') && !raw.endsWith('.sock')) {
    from = raw;
  }
  return ChatPeerMessage(id, time, body, from: from, queued: queued);
}

/// The words and pictures of a message's content, and a note for each block that's neither.
(String, int, List<ChatItem>) _content(Object? content, String id, DateTime? time) {
  if (content is String) return (content, 0, const []);
  final text = <String>[], rest = <ChatItem>[];
  var images = 0;
  for (final (i, b) in (content as List).indexed) {
    switch (b['type']) {
      case 'text':
        text.add(b['text'] as String);
      case 'image':
        images++;
      case 'tool_result':
        break;
      default:
        rest.add(_unsupported('$id:$i', time, 'a "${b['type']}" block', b));
    }
  }
  return (text.join('\n'), images, rest);
}

void _result(ChatCommand call, Map b) {
  final content = b['content'];
  call.failed = b['is_error'] == true;
  final text = <String>[];
  if (content is List) {
    for (final part in content) {
      if (part is Map && part['type'] == 'text') {
        text.add('${part['text']}');
      } else if (part is Map && part['type'] == 'image') {
        call.images++;
      } else {
        text.add(part is Map && part['type'] == 'tool_reference' ? '${part['tool_name']}' : jsonEncode(part));
      }
    }
  } else if (content != null) {
    text.add(content is String ? content : jsonEncode(content));
  }
  call.output = _cleanOutput(text.join('\n'));
}

const _agyToolResultTypes = {
  'GENERIC',
  'RUN_COMMAND',
  'VIEW_FILE',
  'LIST_DIRECTORY',
  'CODE_ACTION',
  'GREP_SEARCH',
  'SEARCH_WEB',
  'READ_URL_CONTENT',
  'ASK_QUESTION',
};

DateTime? _agyTime(Map e) => DateTime.tryParse('${e['created_at']}')?.toLocal();

Map<String, Object?> _decodeAgyArgs(Object? raw) {
  if (raw is! Map) return const {};
  final out = <String, Object?>{};
  for (final entry in raw.entries) {
    final k = '${entry.key}';
    final v = entry.value;
    if (v is String) {
      try {
        out[k] = jsonDecode(v);
      } on FormatException {
        out[k] = v;
      }
    } else {
      out[k] = v;
    }
  }
  return out;
}

final _agyHeaderLine = RegExp(r'^(?:Created At|Completed At): [^\n]*\n');

String _stripAgyOutputHeader(String s) {
  var out = s;
  while (true) {
    final m = _agyHeaderLine.matchAsPrefix(out);
    if (m == null) break;
    out = out.substring(m.end);
  }
  return _cleanOutput(out);
}

final _userRequestTag = RegExp(r'<USER_REQUEST>\s*(.*?)\s*</USER_REQUEST>', dotAll: true);
final _additionalMetadataTag = RegExp(r'<ADDITIONAL_METADATA>\s*(.*?)\s*</ADDITIONAL_METADATA>', dotAll: true);
final _agyFileMention = RegExp(r'@\[([^\]]+)\]\s+is a \[File\]:\s*\n([^\n]+)');
// On a line of its own: the words before it name the tag too.
final _systemMessageTag = RegExp(r'<SYSTEM_MESSAGE>[ \t]*\n\s*(.*?)\s*(?:</SYSTEM_MESSAGE>|$)', dotAll: true);
final _agyTaskStart = RegExp(r'^\s*Tool is running as a background task with task id: (\S+)');
final _agyTaskEnd = RegExp(r'Task id "([^"]+)" (finished|was canceled|failed) with result:');
final _agyExit = RegExp(r'(?:Command exited with code|The command failed with exit code:) (-?\d+)');
final _agyFailed = RegExp(r'^\s*The command failed with exit code: ');

/// The background tasks a system message says are over, and how, in Claude Code's words for it.
Map<String, String> _agyTaskEnds(String text) {
  final ends = _agyTaskEnd.allMatches(text).toList();
  return {
    for (final (i, m) in ends.indexed)
      m.group(1)!: switch (m.group(2)) {
        'failed' => 'failed',
        'was canceled' => 'stopped',
        _ => switch (_agyExit
              .firstMatch(text.substring(m.end, i + 1 < ends.length ? ends[i + 1].start : text.length))
              ?.group(1)) {
            null || '0' => 'completed',
            _ => 'failed',
          },
      },
  };
}

/// Reads Antigravity's (`agy`) transcript (`~/.gemini/antigravity-cli/brain/<id>/.system_generated/logs/transcript.jsonl`)
/// into [ChatItem]s.
///
/// Steps are written in completion order, so a tool result can appear on disk before the `PLANNER_RESPONSE` that
/// called it. Entries are sorted by `step_index` before pairing tool calls with their results.
List<ChatItem> parseAgyTranscript(Iterable<String> lines, {int first = 1}) {
  final parsed = <Map>[];
  final byStep = <int, int>{}; // step_index -> index in parsed
  var n = first - 1;
  for (final line in lines) {
    n++;
    if (line.trim().isEmpty) continue;
    Object? e;
    try {
      e = jsonDecode(line);
    } on FormatException {
      e = null;
    }
    if (e is! Map) {
      parsed.add({'type': 'unreadable', 'line': line, '#': 'line$n', '_order': n});
      continue;
    }
    final step = e['step_index'];
    final copy = Map<Object?, Object?>.from(e);
    copy['#'] = step is int ? 'step:$step' : 'line$n';
    copy['_order'] = n;
    if (step is int) {
      final existing = byStep[step];
      if (existing != null) {
        parsed[existing] = copy;
        continue;
      }
      byStep[step] = parsed.length;
    }
    parsed.add(copy);
  }

  parsed.sort((a, b) {
    final sa = a['step_index'] is int ? (a['step_index'] as int).toDouble() : double.infinity;
    final sb = b['step_index'] is int ? (b['step_index'] as int).toDouble() : double.infinity;
    final c = sa.compareTo(sb);
    if (c != 0) return c;
    return (a['_order'] as int).compareTo(b['_order'] as int);
  });

  final out = <ChatItem>[];
  // Each call's result is the step as far after its own as its place among the calls. One that was interrupted has
  // none, so the results can't just be handed out in order.
  final calls = <int, ChatCommand>{};
  final tasks = <ChatCommand>[];
  final ended = <String, String>{};

  for (final e in parsed) {
    final id = e['#'] as String;
    final time = _agyTime(e);
    try {
      final type = e['type'];
      final step = e['step_index'];
      if (type == 'USER_INPUT') {
        final raw = e['content'] is String ? e['content'] as String : '';
        final match = _userRequestTag.firstMatch(raw);
        final text = (match != null ? match.group(1)! : raw).trim();
        final meta = _additionalMetadataTag.firstMatch(raw)?.group(1) ?? '';
        final attachments = [
          for (final m in _agyFileMention.allMatches(meta))
            ChatAttachment(name: m.group(1)!.trim(), path: m.group(2)!.trim()),
        ];
        final images = e['media'] is List ? (e['media'] as List).length : 0;
        if (text.isNotEmpty || images > 0 || attachments.isNotEmpty) {
          out.add(ChatMessage(id, time, text, mine: true, images: images, attachments: attachments));
        }
      } else if (type == 'PLANNER_RESPONSE') {
        final thinking = e['thinking'];
        if (thinking is String && thinking.trim().isNotEmpty) {
          out.add(ChatNote('$id:thinking', time, NoteKind.thinking, 'Thought', thinking.trim()));
        }
        final content = e['content'];
        if (content is String && content.trim().isNotEmpty) {
          out.add(ChatMessage('$id:text', time, content.trim(), mine: false));
        }
        final toolCalls = e['tool_calls'];
        if (toolCalls is List) {
          for (final (i, tc) in toolCalls.indexed) {
            if (tc is! Map) continue;
            final call = ChatCommand('$id:call:$i', time, '${tc['name'] ?? 'tool'}', _decodeAgyArgs(tc['args']));
            out.add(call);
            if (step is int) calls[step + 1 + i] = call;
          }
        }
      } else if (type is String && _agyToolResultTypes.contains(type)) {
        var call = calls.remove(step);
        if (call == null) out.add(call = ChatCommand(id, time, type, const {})); // called before what's loaded
        var rawOut = e['content'] is String ? _stripAgyOutputHeader(e['content'] as String) : '';
        if (rawOut.isEmpty && e['error'] is String) rawOut = e['error'] as String;
        call.output = rawOut;
        if (_agyTaskStart.firstMatch(rawOut)?.group(1) case final task?) {
          call.task = task;
          tasks.add(call);
        }
        if (call.name == 'manage_task' && call.input['Action'] == 'kill' && e['status'] == 'DONE') {
          ended.putIfAbsent('${call.input['TaskId']}', () => 'stopped');
        }
        call.failed = const {'ERROR', 'CANCELED', 'INVALID'}.contains(e['status']) ||
            _agyFailed.hasMatch(rawOut) ||
            (e['exit_code'] is num && e['exit_code'] != 0) ||
            (e['error'] is String && (e['error'] as String).isNotEmpty);
        if (e['media'] is List) call.images += (e['media'] as List).length;
      } else if (type == 'CHECKPOINT') {
        out.add(ChatNote(id, time, NoteKind.compacted, 'Conversation compacted', '${e['content'] ?? ''}'.trim()));
      } else if (type == 'ERROR_MESSAGE' && calls.containsKey(step)) {
        // A call that couldn't be run.
        calls.remove(step)!
          ..output = _stripAgyOutputHeader('${e['content'] ?? e['error'] ?? 'Error'}').trim()
          ..failed = true;
      } else if (type == 'ERROR_MESSAGE') {
        final raw = '${e['error'] ?? e['content'] ?? 'Error'}'.trim();
        final firstLine = raw.split('\n').first.trim();
        final body = '${e['content'] ?? e['error'] ?? ''}'.trim();
        out.add(ChatNote(id, time, NoteKind.error, firstLine.isEmpty ? 'Error' : firstLine, body));
      } else if (type == 'SYSTEM_MESSAGE') {
        final raw = '${e['content'] ?? ''}'.trim();
        final match = _systemMessageTag.firstMatch(raw);
        final inner = (match != null ? match.group(1)! : raw).trim();
        ended.addAll(_agyTaskEnds(inner));
        out.add(ChatNote(id, time, NoteKind.event, 'System message', inner));
      } else if (type == 'EPHEMERAL_MESSAGE' || type == 'CONVERSATION_HISTORY') {
        // Internal system reminders / history bookkeeping.
        continue;
      } else if (type == 'unreadable') {
        out.add(_unsupported(id, time, 'a line that could not be read', '${e['line']}'));
      } else {
        out.add(_unsupported(id, time, 'a "$type" entry', {...e}..remove('#')..remove('_order')));
      }
    } catch (_) {
      out.add(_unsupported(id, time, 'a "${e['type']}" entry', {...e}..remove('#')..remove('_order')));
    }
  }
  for (final c in tasks) {
    c.taskEnd = ended[c.task];
  }
  return out;
}

DateTime? _ocTime(Object? ms) => ms is num ? DateTime.fromMillisecondsSinceEpoch(ms.toInt()) : null;

DateTime? _ocDataTime(Map data, DateTime? fallback) {
  final time = data['time'];
  return time is Map ? (_ocTime(time['created']) ?? fallback) : fallback;
}

String _ocError(Object? error) {
  if (error is Map) {
    final message = error['message'];
    if (message is String && message.trim().isNotEmpty) {
      final response = error['response'];
      final body = response is Map ? response['body'] : null;
      if (body is String && body.trim().isNotEmpty && !message.contains(body.trim())) {
        return '${message.trim()}\n${body.trim()}';
      }
      return message.trim();
    }
    return const JsonEncoder.withIndent('  ').convert(error);
  }
  return '${error ?? ''}'.trim();
}

Map _ocBody(Object? data, List<Map> parts) {
  final body = <String, Object?>{};
  if (data is Map) {
    for (final e in data.entries) {
      body['${e.key}'] = e.value;
    }
  } else {
    body['data'] = data;
  }
  if (parts.isNotEmpty) body['parts'] = [for (final p in parts) p['data']];
  return body;
}

String? _ocText(Object? value) => value is String && value.trim().isNotEmpty ? value.trim() : null;

String _ocFileLine(Map part) {
  final label = _ocText(part['name']) ?? _ocText(part['filename']) ?? _ocText(part['path']) ?? _ocText(part['filePath']);
  final rawUri = _ocText(part['uri']) ?? _ocText(part['url']);
  final uri = rawUri != null && rawUri.startsWith('data:') ? '[inline]' : rawUri;
  final mime = _ocText(part['mime']);
  if (label == null && uri == null && mime == null) {
    final safe = {...part};
    for (final key in const ['data', 'base64', 'signature']) {
      if (safe[key] is String && '${safe[key]}'.length > 200) safe[key] = '';
    }
    return '[file ${jsonEncode(safe)}]';
  }
  return '[file ${[
    if (label != null) label,
    if (mime != null) '($mime)',
    if (uri != null) uri,
  ].join(' ')}]';
}

(String, int) _ocToolContent(Object? content) {
  if (content is! List) {
    if (content == null) return ('', 0);
    return (content is String ? content : jsonEncode(content), 0);
  }
  final lines = <String>[];
  var images = 0;
  for (final part in content) {
    if (part is Map && part['type'] == 'text' && part['text'] is String) {
      lines.add('${part['text']}');
    } else if (part is Map && part['type'] == 'file') {
      if ('${part['mime'] ?? ''}'.startsWith('image/')) images++;
      lines.add(_ocFileLine(part));
    } else {
      lines.add(part is String ? part : jsonEncode(part));
    }
  }
  return (lines.join('\n'), images);
}

ChatCommand _ocTool(
  Map data,
  Map? row,
  String msgId,
  int index,
  DateTime? time,
  String Function(String) uid,
  List<ChatItem> extra,
) {
  final rawName = data['name'];
  final name = rawName is String && rawName.trim().isNotEmpty ? rawName.trim() : 'tool';
  final rawId = data['id'] ?? row?['call_id'];
  final id = uid(rawId is String && rawId.isNotEmpty ? rawId : '$msgId:tool:$index');
  final state = data['state'];
  final rawInput = state is Map ? state['input'] : null;
  var input = const <String, Object?>{};
  if (rawInput is Map) {
    input = {for (final e in rawInput.entries) '${e.key}': e.value};
  } else if (rawInput is String) {
    if (rawInput.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(rawInput);
        input = decoded is Map ? {for (final e in decoded.entries) '${e.key}': e.value} : {'input': rawInput};
      } on FormatException {
        input = {'input': rawInput};
      }
    }
  } else if (rawInput != null) {
    input = {'input': rawInput};
  }
  final call = ChatCommand(id, time, name, input);
  if (state is! Map) {
    extra.add(_unsupported(uid('$msgId:toolstate:$index'), time, 'the state of tool "$name"', state ?? data));
    return call;
  }
  final content = state['content'];
  switch (state['status']) {
    case 'streaming' || 'running':
      break;
    case 'completed':
      final (out, images) = _ocToolContent(content);
      call.output = _cleanOutput(out);
      call.images = images;
    case 'error':
      call.failed = true;
      final (out, images) = _ocToolContent(content);
      final error = _ocError(state['error']);
      call.output = _cleanOutput([
        if (out.trim().isNotEmpty) out,
        if (error.isNotEmpty) error,
      ].join('\n'));
      call.images = images;
    default:
      extra.add(_unsupported(uid('$msgId:toolstate:$index'), time, 'a "${state['status']}" tool state', state));
  }
  return call;
}

List<ChatItem> _ocUser(Map data, String id, DateTime? time, String Function(String) uid) {
  final out = <ChatItem>[];
  final notes = <ChatItem>[];
  final files = data['files'];
  final attachments = <ChatAttachment>[];
  var images = 0;
  if (files is List) {
    for (final (i, raw) in files.indexed) {
      if (raw is! Map) {
        notes.add(_unsupported(uid('$id:file:$i'), time, 'an attached file', raw));
        continue;
      }
      final mime = '${raw['mime'] ?? ''}';
      final name = _ocText(raw['name']) ?? _ocText(raw['filename']) ?? _ocText(raw['path']);
      final source = raw['source'];
      final rawUri = raw['uri'] ?? raw['url'] ?? (source is Map ? source['uri'] ?? source['url'] : null);
      final localSource = _ocText(raw['path']) ?? (rawUri is String ? rawUri.trim() : null);
      if (localSource != null && !localSource.startsWith('data:')) {
        String? localPath;
        if (localSource.startsWith('file://')) {
          localPath = Uri.decodeFull(localSource.substring('file://'.length));
        } else if (localSource.startsWith('/') || localSource.startsWith('~/')) {
          localPath = localSource;
        }
        if (localPath != null) {
          attachments.add(ChatAttachment(name: name ?? _basename(localPath), path: localPath));
        }
      }
      if (mime.startsWith('image/')) {
        images++;
        continue;
      }
      final uri = rawUri is String && rawUri.trim().isNotEmpty
          ? (rawUri.trim().startsWith('data:') ? '[inline]' : rawUri.trim())
          : null;
      final description = _ocText(raw['description']);
      final title = [
        name ?? 'Attached file',
        if (mime.isNotEmpty) mime,
      ].join(' · ');
      final body = [
        if (uri != null) uri,
        if (description != null) description,
      ].join('\n');
      notes.add(ChatNote(uid('$id:file:$i'), time, NoteKind.event, title, body));
    }
  } else if (files != null) {
    notes.add(_unsupported(uid('$id:files'), time, 'the attached files', files));
  }
  final text = data['text'];
  if (text != null && text is! String) {
    notes.add(_unsupported(uid('$id:text'), time, 'the message text', text));
  }
  final said = text is String ? text : '';
  if (said.isNotEmpty || images > 0 || attachments.isNotEmpty) {
    out.add(ChatMessage(uid(id), time, said, mine: true, images: images, attachments: attachments));
  }
  out.addAll(notes);
  return out;
}

List<ChatItem> _ocAssistant(Map data, List<Map> parts, String id, DateTime? time, String Function(String) uid) {
  final out = <ChatItem>[];
  final blocks = <(Object?, Map?)>[
    for (final p in parts) (p['data'], p),
  ];
  final inline = data['content'];
  if (inline is List) {
    for (final b in inline) {
      blocks.add((b, null));
    }
  } else if (inline != null) {
    out.add(_unsupported(uid('$id:content'), time, 'assistant content', inline));
  }
  for (final (i, (raw, row)) in blocks.indexed) {
    if (raw is! Map) {
      out.add(_unsupported(uid('$id:block:$i'), time, 'an assistant block', raw));
      continue;
    }
    final type = raw['type'] ?? row?['type'];
    final blockTime = _ocTime(row?['time_created']) ?? time;
    switch (type) {
      case 'text':
        final text = raw['text'];
        if (text is! String) {
          out.add(_unsupported(uid('$id:text:$i'), time, 'an assistant text block', raw));
        } else if (text.trim().isNotEmpty) {
          out.add(ChatMessage(uid('$id:text:$i'), time, text, mine: false));
        }
      case 'reasoning':
        final text = raw['text'];
        if (text is! String) {
          out.add(_unsupported(uid('$id:thought:$i'), time, 'an assistant reasoning block', raw));
        } else if (text.trim().isNotEmpty) {
          out.add(ChatNote(uid('$id:thought:$i'), time, NoteKind.thinking, 'Thought', text));
        }
      case 'tool':
        final extra = <ChatItem>[];
        final command = _ocTool(raw, row, id, i, blockTime, uid, extra);
        out.add(command);
        out.addAll(extra);
      default:
        out.add(_unsupported(uid('$id:block:$i'), time, 'a "$type" block', raw));
    }
  }
  if (data['error'] != null) {
    final message = _ocError(data['error']);
    final first = message.isEmpty ? 'Error' : message.split('\n').first.trim();
    out.add(ChatNote(uid('$id:error'), time, NoteKind.error, first.isEmpty ? 'Error' : first, message));
  }
  if (data['retry'] case final Map retry) {
    final message = _ocError(retry['error']);
    final first = message.isEmpty ? 'Error' : message.split('\n').first.trim();
    final body = [
      if (retry['attempt'] != null) 'Attempt ${retry['attempt']}',
      if (message.isNotEmpty) message,
    ].join('\n');
    out.add(ChatNote(uid('$id:retry'), time, NoteKind.error, first.isEmpty ? 'Retrying' : 'Retrying: $first', body));
  }
  return out;
}

List<ChatItem> _ocCompaction(Map data, String id, DateTime? time, String Function(String) uid) {
  final summary = data['summary'];
  final body = summary is String ? summary : (summary == null ? '' : jsonEncode(summary));
  switch (data['status']) {
    case 'completed':
      return [ChatNote(uid(id), time, NoteKind.compacted, 'Conversation compacted', body)];
    case 'running':
      return [ChatNote(uid(id), time, NoteKind.info, 'Compacting conversation', body)];
    case 'failed':
      final error = _ocError(data['error']);
      return [
        ChatNote(uid(id), time, NoteKind.error, 'Compaction failed',
            [if (error.isNotEmpty) error, if (body.isNotEmpty) body].join('\n'))
      ];
    default:
      return [_unsupported(uid(id), time, 'a "${data['status']}" compaction', data)];
  }
}

List<ChatItem> _ocSynthetic(Map data, String id, DateTime? time, String Function(String) uid) {
  final text = data['text'];
  final body = text is String ? text : (text == null ? '' : jsonEncode(text));
  final description = data['description'];
  final metadata = data['metadata'];
  final source = metadata is Map ? metadata['source'] : null;
  final title = description is String && description.trim().isNotEmpty
      ? description.trim()
      : source == 'shell'
          ? 'Background shell'
          : 'Background result';
  return [ChatNote(uid(id), time, NoteKind.event, title, body)];
}

List<ChatItem> _ocSystem(Map data, String id, DateTime? time, String Function(String) uid) {
  final text = data['text'];
  final body = text is String ? text : (text == null ? '' : jsonEncode(text));
  final description = data['description'];
  final title = description is String && description.trim().isNotEmpty ? description.trim() : 'System message';
  return [ChatNote(uid(id), time, NoteKind.event, title, body)];
}

List<ChatItem> _ocSkill(Map data, String id, DateTime? time, String Function(String) uid) {
  final text = data['text'];
  final body = text is String ? text : (text == null ? '' : jsonEncode(text));
  final name = data['name'] ?? data['skill'];
  return [ChatNote(uid(id), time, NoteKind.event, 'Skill${name == null ? '' : ': $name'}', body)];
}

List<ChatItem> _ocShell(Map data, String id, DateTime? time, String Function(String) uid) {
  final rawCommand = data['command'];
  final command = rawCommand is String ? rawCommand : '${rawCommand ?? ''}';
  final call = ChatCommand(uid(id), time, 'shell', {'command': command}, byUser: true);
  final rawOutput = data['output'];
  String? output;
  if (rawOutput is Map) {
    output = rawOutput['output'] is String ? rawOutput['output'] as String : jsonEncode(rawOutput);
  } else if (rawOutput is String) {
    output = rawOutput;
  } else if (rawOutput != null) {
    output = jsonEncode(rawOutput);
  }
  final status = data['status'];
  final exit = data['exit'];
  switch (status) {
    case 'running':
      break;
    case 'exited' || 'timeout' || 'killed':
      call.output = _cleanOutput(output ?? '');
      call.failed = status == 'timeout' || status == 'killed' || (exit is num && exit != 0);
    default:
      if (output != null) {
        call.output = _cleanOutput(output);
        call.failed = exit is num && exit != 0;
      }
      return [
        call,
        _unsupported(uid('$id:status'), time, 'a "$status" shell message', data),
      ];
  }
  return [call];
}

List<ChatItem> _ocIdle(Map data, String id, DateTime? time, String Function(String) uid) {
  switch (data['outcome']) {
    case 'succeeded':
      return const [];
    case 'interrupted':
      return [ChatNote(uid(id), time, NoteKind.info, 'Interrupted')];
    case 'failed':
      final error = _ocError(data['error']);
      return [ChatNote(uid(id), time, NoteKind.error, 'Error', error.isEmpty ? jsonEncode(data) : error)];
    default:
      return [_unsupported(uid(id), time, 'an idle message', data)];
  }
}

List<ChatItem> _ocSwitch(Map data, String id, DateTime? time, String Function(String) uid, String label, String key) {
  final value = data[key];
  final previous = data['previous'];
  String line;
  if (key == 'model' && value is Map) {
    final provider = value['providerID'] ?? value['provider'];
    final model = value['id'] ?? value['model'];
    line = provider != null && model != null ? '$provider/$model' : jsonEncode(value);
  } else if (key == 'location' && value is Map) {
    line = jsonEncode(value);
  } else {
    line = '${value ?? ''}';
  }
  final title = key == 'location' ? 'Location changed' : '$label: ${line.isEmpty ? 'changed' : line}';
  final body = [
    if (line.isNotEmpty) line,
    if (previous != null) 'Previously: ${previous is Map ? jsonEncode(previous) : previous}',
  ].join('\n');
  return [ChatNote(uid(id), time, NoteKind.event, title, body)];
}

/// Reads OpenCode's transcript: one JSON object per `session_message` row, with its `session_part` rows in
/// `parts`, as the chat script normalizes its SQLite database.
///
/// As with [parseTranscript], anything with content this doesn't know becomes a [NoteKind.unsupported] note.
List<ChatItem> parseOpenCodeTranscript(Iterable<String> lines, {int first = 1}) {
  final out = <ChatItem>[];
  final used = <String>{};
  String uid(String id) {
    if (used.add(id)) return id;
    var n = 2;
    while (!used.add('$id#$n')) {
      n++;
    }
    return '$id#$n';
  }

  var n = first - 1;
  for (final line in lines) {
    n++;
    if (line.trim().isEmpty) continue;
    Object? raw;
    try {
      raw = jsonDecode(line);
    } on FormatException {
      raw = null;
    }
    if (raw is! Map) {
      out.add(_unsupported(uid('line$n'), null, 'a line that could not be read', line));
      continue;
    }
    final mid = switch (raw['id']) {
      final String s when s.isNotEmpty => s,
      _ => 'line$n',
    };
    final type = raw['type'];
    final data = raw['data'];
    final time = _ocTime(raw['time_created']) ?? (data is Map ? _ocDataTime(data, null) : null);
    final parts = <Map>[];
    try {
      if (data is! Map) {
        out.add(_unsupported(uid(mid), time, 'a "$type" message', data ?? raw));
        continue;
      }
      final rawParts = raw['parts'];
      if (rawParts is List) {
        for (final (i, p) in rawParts.indexed) {
          if (p is Map && p['data'] is Map) {
            parts.add(p);
          } else {
            out.add(_unsupported(uid('$mid:part:$i'), time, 'a part that could not be read', p));
          }
        }
      } else if (rawParts != null) {
        out.add(_unsupported(uid('$mid:parts'), time, 'the parts of a message', rawParts));
      }
      final items = switch (type) {
        'user' => _ocUser(data, mid, time, uid),
        'assistant' => _ocAssistant(data, parts, mid, time, uid),
        'compaction' => _ocCompaction(data, mid, time, uid),
        'synthetic' => _ocSynthetic(data, mid, time, uid),
        'system' => _ocSystem(data, mid, time, uid),
        'skill' => _ocSkill(data, mid, time, uid),
        'shell' => _ocShell(data, mid, time, uid),
        'idle' => _ocIdle(data, mid, time, uid),
        'agent-switched' => _ocSwitch(data, mid, time, uid, 'Agent', 'agent'),
        'model-switched' => _ocSwitch(data, mid, time, uid, 'Model', 'model'),
        'location-switched' => _ocSwitch(data, mid, time, uid, 'Location', 'location'),
        _ => [_unsupported(uid(mid), time, 'a "$type" message', _ocBody(data, parts))],
      };
      out.addAll(items);
    } catch (_) {
      out.add(_unsupported(uid(mid), time, 'a "$type" message', _ocBody(data, parts)));
    }
  }
  return out;
}

/// One selectable choice on an agent's question prompt.
class QuestionOption {
  const QuestionOption({required this.label, this.description = ''});
  final String label;
  final String description;
}

/// A single question inside a [QuestionPrompt].
class AgentQuestion {
  const AgentQuestion({
    required this.question,
    required this.options,
    this.header = '',
    this.id = '',
    this.multiSelect = false,
    this.allowOther = true,
  });
  final String question;
  final List<QuestionOption> options;
  final String header;
  final String id;
  final bool multiSelect;
  final bool allowOther;
}

/// A structured question tool call from Claude Code (`AskUserQuestion`), Antigravity (`ask_question`),
/// Codex (`request_user_input` / `request_user_input_async`), or OpenCode (`question`).
class QuestionPrompt {
  const QuestionPrompt({
    required this.command,
    required this.questions,
    this.answers = const {},
  });
  final ChatCommand command;
  final List<AgentQuestion> questions;

  /// Parsed answers when [done], keyed by question `id` (if matched), question text, or `''` for raw output.
  final Map<String, String> answers;

  bool get done => command.done;
}

const _questionToolNames = {
  'AskUserQuestion',
  'ask_question',
  'request_user_input',
  'request_user_input_async',
  'question',
};

/// Whether [c] is a structured question tool call with at least one parseable question.
bool isQuestionCommand(ChatCommand c) => parseQuestionPrompt(c) != null;

/// The question the agent is asking now, going by [items]: its last command, unanswered, with nothing said
/// since. An older one without an answer was interrupted (Antigravity's never get one), and with another command
/// still waiting beside it, that one may be what's asked: answering either would press keys in the wrong prompt.
QuestionPrompt? activeQuestionIn(List<ChatItem> items) {
  QuestionPrompt? question;
  for (final item in items.reversed) {
    if (item is ChatMessage) {
      if (item.queued) continue; // typed meanwhile, not read yet
      break;
    }
    if (item is! ChatCommand) continue;
    if (question == null) {
      if (item.done) return null;
      question = parseQuestionPrompt(item);
      if (question == null) return null;
    } else if (!item.done) {
      return null;
    }
  }
  return question;
}

/// Parses a question tool call into a [QuestionPrompt], or returns null if [c] is not a supported question prompt.
QuestionPrompt? parseQuestionPrompt(ChatCommand c) {
  if (!_questionToolNames.contains(c.name)) return null;
  final rawQuestions = c.input['questions'];
  if (rawQuestions is! List || rawQuestions.isEmpty) return null;
  final questions = <AgentQuestion>[];
  for (final raw in rawQuestions) {
    if (raw is! Map) continue;
    final text = '${raw['question'] ?? raw['prompt'] ?? ''}'.trim();
    if (text.isEmpty) continue;
    final header = '${raw['header'] ?? ''}'.trim();
    final id = '${raw['id'] ?? ''}'.trim();
    final multiSelect = raw['multiSelect'] == true || raw['is_multi_select'] == true || raw['multiple'] == true;
    final allowOther = raw['custom'] != false && raw['isOther'] != false;
    final options = <QuestionOption>[];
    if (raw['options'] case final List rawOpts) {
      for (final opt in rawOpts) {
        if (opt is String) {
          final label = opt.trim();
          if (label.isNotEmpty) options.add(QuestionOption(label: label));
        } else if (opt is Map) {
          final label = '${opt['label'] ?? opt['value'] ?? ''}'.trim();
          if (label.isEmpty) continue;
          final desc = '${opt['description'] ?? ''}'.trim();
          options.add(QuestionOption(label: label, description: desc));
        }
      }
    }
    questions.add(AgentQuestion(
      question: text,
      options: options,
      header: header,
      id: id,
      multiSelect: multiSelect,
      allowOther: allowOther,
    ));
  }
  if (questions.isEmpty) return null;
  final answers = c.done && c.output != null ? _parseQuestionAnswers(c.output!, questions) : const <String, String>{};
  return QuestionPrompt(command: c, questions: questions, answers: answers);
}

// Either may have quotes in it, so an answer ends at one with what Claude Code writes after it.
final _claudeAnswerPair =
    RegExp(r'"((?:(?!"=").)+)"="(.*?)"(?=, "|\.(?:\s|$)|\s*$| user notes:| selected preview:)', dotAll: true);
final _agyAnswer = RegExp(r'^A(\d+):[ \t]*', multiLine: true);

Map<String, String> _parseQuestionAnswers(String raw, List<AgentQuestion> questions) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return const {};
  final out = <String, String>{};

  // JSON format (e.g. Codex {"answers": {"id": {"answers": [...]}}} or {"answers": {"id": "..."}} or flat map).
  if (trimmed.startsWith('{')) {
    try {
      final decoded = jsonDecode(trimmed);
      if (decoded is Map) {
        final inner = decoded['answers'];
        final map = inner is Map ? inner : decoded;
        for (final e in map.entries) {
          final k = '${e.key}';
          if (k == 'accepted') continue;
          final v = e.value;
          final formatted = _formatAnswerValue(v);
          if (formatted.isNotEmpty) out[k] = formatted;
        }
        if (out.isNotEmpty) return out;
      }
    } on FormatException {
      // Fall through to text patterns.
    }
  }

  // Claude Code format: User has answered your questions: "Q1"="A1", "Q2"="A2".
  final pairs = _claudeAnswerPair.allMatches(trimmed).toList();
  if (pairs.isNotEmpty) {
    for (final m in pairs) {
      out[m.group(1)!] = m.group(2)!;
    }
    return out;
  }

  // Antigravity's: "A1: …", by the question's place, each up to the next.
  final numbered = _agyAnswer.allMatches(trimmed).toList();
  for (final (i, m) in numbered.indexed) {
    final q = int.parse(m.group(1)!) - 1;
    if (q < 0 || q >= questions.length) continue;
    out[questions[q].question] =
        trimmed.substring(m.end, i + 1 < numbered.length ? numbered[i + 1].start : trimmed.length).trim();
  }
  if (out.isNotEmpty) return out;

  // Plain-text Question / Answer lines (e.g. OpenCode).
  String? currentQ;
  for (final line in trimmed.split('\n')) {
    final l = line.trim();
    if (l.startsWith('Question:')) {
      currentQ = l.substring('Question:'.length).trim();
    } else if (l.startsWith('Answer:') && currentQ != null && currentQ.isNotEmpty) {
      out[currentQ] = l.substring('Answer:'.length).trim();
      currentQ = null;
    }
  }
  if (out.isNotEmpty) return out;

  // Fallback: keep raw output under '' so the card can still display the user's answer.
  return {'': trimmed};
}

String _formatAnswerValue(Object? v) {
  if (v is String) return v.trim();
  if (v is List) return v.map(_formatAnswerValue).where((s) => s.isNotEmpty).join(', ');
  if (v is Map) {
    if (v.containsKey('answers')) return _formatAnswerValue(v['answers']);
    if (v.containsKey('answer')) return _formatAnswerValue(v['answer']);
    return jsonEncode(v);
  }
  return v == null ? '' : '$v';
}

/// The plan [c] puts to the person, in Markdown: Claude Code's `ExitPlanMode`, Antigravity's `exit_plan_mode`.
/// Null when it's no plan, or came without its text.
String? planOf(ChatCommand c) {
  if (!const {'ExitPlanMode', 'exit_plan_mode'}.contains(c.name)) return null;
  return switch (c.input['plan']) {
    final String s when s.trim().isNotEmpty => s.trim(),
    _ => null,
  };
}

/// The recipient and message body of an outgoing `SendMessage` / `send_message` tool call.
/// Null when it's another command or has no non-empty string body.
({String to, String text})? peerMessageOf(ChatCommand c) {
  if (!const {'SendMessage', 'send_message'}.contains(c.name)) return null;
  final raw = c.input['message'] ?? c.input['Message'] ?? c.input['content'];
  if (raw is! String || raw.trim().isEmpty) return null;
  final recipient = c.input['to'] ?? c.input['recipient'] ?? c.input['Recipient'];
  final to = recipient is String ? recipient.trim() : '';
  return (to: to, text: raw.trim());
}

/// One replacement of an edit.
typedef EditPair = ({String before, String after});

/// The replacements in [value], an edit's list of them (`edits`, Antigravity's `Edits` and `ReplacementChunks`).
/// Null when it's no such list, or any of it isn't understood, so it shows as it is.
List<EditPair>? editPairs(Object? value) {
  if (value is! List || value.isEmpty) return null;
  final out = <EditPair>[];
  for (final e in value) {
    if (e is! Map) return null;
    final before = e['old_string'] ?? e['oldString'] ?? e['Target'] ?? e['TargetContent'];
    final after = e['new_string'] ?? e['newString'] ?? e['Replacement'] ?? e['ReplacementContent'];
    if (before is! String || after is! String) return null;
    out.add((before: before, after: after));
  }
  return out;
}

enum TaskStatus { pending, inProgress, done, skipped, failed }

/// One step inside a [TaskList].
class TaskEntry {
  const TaskEntry({required this.title, required this.status, this.activeTitle = ''});
  final String title;
  final TaskStatus status;
  final String activeTitle;
}

/// A structured task checklist tool call from Antigravity (`update_steps`), Claude Code (`TodoWrite`),
/// OpenCode (`todowrite`), or Codex (`update_plan`).
class TaskList {
  const TaskList({required this.command, required this.tasks, this.explanation = ''});
  final ChatCommand command;
  final List<TaskEntry> tasks;
  final String explanation;

  int get completedCount => tasks.where((t) => t.status == TaskStatus.done).length;
  bool get allDone => tasks.isNotEmpty && tasks.every((t) => t.status == TaskStatus.done || t.status == TaskStatus.skipped);
  TaskEntry? get current => tasks.where((t) => t.status == TaskStatus.inProgress).firstOrNull;
}

const _taskToolNames = {'update_steps', 'TodoWrite', 'todowrite', 'update_plan'};

/// Whether [c] is a structured task checklist tool call with at least one parseable task.
bool isTaskCommand(ChatCommand c) => parseTaskList(c) != null;

/// Parses a task checklist tool call into a [TaskList], or returns null if [c] is not a supported task list.
TaskList? parseTaskList(ChatCommand c) {
  if (!_taskToolNames.contains(c.name)) return null;
  Object? rawList = c.input['steps'] ?? c.input['todos'] ?? c.input['plan'];
  if (rawList is String) {
    try {
      rawList = jsonDecode(rawList);
    } on FormatException {
      return null;
    }
  }
  if (rawList is! List || rawList.isEmpty) return null;
  final tasks = <TaskEntry>[];
  for (final raw in rawList) {
    if (raw is! Map) continue;
    final title = '${raw['title'] ?? raw['content'] ?? raw['step'] ?? ''}'.trim();
    if (title.isEmpty) continue;
    final activeTitle = '${raw['activeForm'] ?? raw['active_form'] ?? ''}'.trim();
    final status = _parseTaskStatus(raw['status']);
    tasks.add(TaskEntry(title: title, status: status, activeTitle: activeTitle));
  }
  if (tasks.isEmpty) return null;
  final explanation = '${c.input['explanation'] ?? ''}'.trim();
  return TaskList(command: c, tasks: tasks, explanation: explanation);
}

TaskStatus _parseTaskStatus(Object? raw) {
  final normalized = '${raw ?? ''}'.trim().toLowerCase().replaceAll(RegExp(r'[-\s]+'), '_');
  return switch (normalized) {
    'done' || 'completed' || 'complete' => TaskStatus.done,
    'in_progress' || 'inprogress' || 'active' || 'running' => TaskStatus.inProgress,
    'skipped' || 'cancelled' || 'canceled' => TaskStatus.skipped,
    'failed' || 'error' => TaskStatus.failed,
    _ => TaskStatus.pending,
  };
}

const _codexContextPrefixes = [
  '<environment_context>',
  '<user_instructions>',
  '<permissions instructions>',
  '<collaboration_mode>',
  '<INSTRUCTIONS>',
  '# AGENTS.md instructions for ',
  '<turn_aborted>',
];

const _codexSkippedEvents = {
  'user_message',
  'agent_message',
  'agent_reasoning',
  'agent_reasoning_raw_content',
  'token_count',
  'task_started',
  'task_complete',
  'item_completed',
  'thread_settings_applied',
  'exec_command_begin',
  'exec_command_end',
  'patch_apply_begin',
  'patch_apply_end',
  'mcp_tool_call_begin',
  'mcp_tool_call_end',
  'web_search_begin',
  'web_search_end',
  'session_configured',
  'agent_reasoning_section_break',
  'turn_started',
  'turn_complete',
};

Map<String, Object?> _decodeCodexArgs(Object? raw) {
  Map<String, Object?> joined(Map raw) => {
        for (final e in raw.entries)
          '${e.key}': e.key == 'command' && e.value is List ? (e.value as List).join(' ') : e.value,
      };
  if (raw is Map) return joined(raw);
  if (raw is String && raw.trim().isNotEmpty) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) return joined(decoded);
    } on FormatException {
      // Free-form text tool input (e.g. apply_patch).
    }
    return {'input': raw};
  }
  if (raw != null) return {'input': raw};
  return const {};
}

(String, int) _codexContent(Object? content) {
  if (content is String) return (content, 0);
  if (content is! List) return ('', 0);
  final texts = <String>[];
  var images = 0;
  for (final block in content) {
    if (block is! Map) {
      texts.add(block is String ? block : jsonEncode(block));
      continue;
    }
    switch (block['type']) {
      case 'input_text' || 'output_text' || 'text' || 'summary_text' || 'reasoning_text':
        if (block['text'] is String) texts.add(block['text'] as String);
      case 'input_image' || 'image':
        images++;
      default:
        texts.add(jsonEncode(block));
    }
  }
  return (texts.join('\n'), images);
}

final _codexExit = RegExp(r'^(?:Process exited with code|Exit code:) (-?\d+)\s*$', multiLine: true);

/// What the command itself wrote, out of the JSON a shell call's result comes in.
String _codexOutputText(String raw) {
  if (!raw.trimLeft().startsWith('{')) return raw;
  try {
    if (jsonDecode(raw) case {'output': final String text, 'metadata': Map _}) return text;
  } on FormatException {
    // Not JSON after all.
  }
  return raw;
}

bool _codexOutputFailed(Map payload, String outText) {
  if (payload['is_error'] == true || payload['status'] == 'failed') return true;
  // Said over the output, where there's one, not in it.
  final head = outText.split(RegExp(r'^Output:', multiLine: true)).first;
  if (_codexExit.firstMatch(head)?.group(1) case final code? when code != '0') return true;
  final trimmed = outText.trim();
  if (trimmed.startsWith('{')) {
    try {
      final decoded = jsonDecode(trimmed);
      if (decoded is Map) {
        final exit = decoded['exit_code'];
        if (exit is num && exit != 0) return true;
        final meta = decoded['metadata'];
        if (meta is Map && meta['exit_code'] is num && meta['exit_code'] != 0) return true;
      }
    } on FormatException {
      // Ignore non-JSON output.
    }
  }
  return false;
}

/// Reads OpenAI Codex CLI's rollout transcript (`~/.codex/sessions/YYYY/MM/DD/rollout-*.jsonl`) into [ChatItem]s.
///
/// As with [parseTranscript], nothing unknown is dropped silently: unknown entries or response items become
/// [NoteKind.unsupported] notes.
List<ChatItem> parseCodexTranscript(Iterable<String> lines, {int first = 1}) {
  final out = <ChatItem>[];
  final calls = <String, ChatCommand>{};
  var n = first - 1;

  void handleCall(Map payload, String id, DateTime? time, String fallbackName) {
    final callId = '${payload['call_id'] ?? payload['id'] ?? id}';
    final rawName = payload['name'];
    final name = rawName is String && rawName.trim().isNotEmpty ? rawName.trim() : fallbackName;
    final args = _decodeCodexArgs(payload['arguments'] ?? payload['input'] ?? payload['action']);
    final call = ChatCommand(callId, time, name, args);
    if (calls.containsKey(callId)) return;
    calls[callId] = call;
    out.add(call);
  }

  void handleCallOutput(Map payload, String id, DateTime? time) {
    final callId = '${payload['call_id'] ?? payload['id'] ?? id}';
    var call = calls[callId];
    if (call == null) {
      call = calls[callId] = ChatCommand(callId, time, 'Result of an earlier command', const {});
      out.add(call);
    }
    final rawOut = payload['output'];
    String text;
    var images = 0;
    if (rawOut is String) {
      text = rawOut;
    } else if (rawOut is List) {
      (text, images) = _codexContent(rawOut);
    } else if (rawOut != null) {
      text = jsonEncode(rawOut);
    } else {
      text = '';
    }
    call.output = _cleanOutput(_codexOutputText(text));
    call.images += images;
    call.failed = _codexOutputFailed(payload, text);
  }

  for (final line in lines) {
    n++;
    if (line.trim().isEmpty) continue;
    final id = 'line$n';
    Object? raw;
    try {
      raw = jsonDecode(line);
    } on FormatException {
      out.add(_unsupported(id, null, 'a line that could not be read', line));
      continue;
    }
    if (raw is! Map) {
      out.add(_unsupported(id, null, 'a line that could not be read', line));
      continue;
    }
    final time = _time(raw);
    final type = raw['type'];
    final payload = raw['payload'];
    try {
      switch (type) {
        case 'session_meta' || 'turn_context' || 'token_count':
          break;
        case 'compacted':
          final msg = payload is Map ? '${payload['message'] ?? ''}'.trim() : '';
          out.add(ChatNote(id, time, NoteKind.compacted, 'Conversation compacted', msg));
        case 'response_item':
          if (payload is! Map) {
            out.add(_unsupported(id, time, 'a "response_item" entry', payload ?? raw));
            break;
          }
          final itemType = payload['type'];
          switch (itemType) {
            case 'message':
              final role = payload['role'];
              if (role == 'developer' || role == 'system') break;
              final (text, images) = _codexContent(payload['content']);
              if (text.trim().isEmpty && images == 0) break;
              if (role == 'user') {
                final trimmed = text.trim();
                if (_codexContextPrefixes.any(trimmed.startsWith)) {
                  out.add(ChatNote(id, time, NoteKind.event, 'Context', trimmed));
                } else {
                  out.add(ChatMessage(id, time, text, mine: true, images: images));
                }
              } else if (role == 'assistant') {
                out.add(ChatMessage(id, time, text, mine: false));
              } else {
                out.add(_unsupported(id, time, 'a "$role" message', payload));
              }
            case 'reasoning':
              final (summary, _) = _codexContent(payload['summary']);
              final (content, _) = _codexContent(payload['content']);
              final text = [summary, content].where((s) => s.trim().isNotEmpty).join('\n').trim();
              if (text.isNotEmpty) {
                out.add(ChatNote(id, time, NoteKind.thinking, 'Thought', text));
              }
            case 'function_call' || 'custom_tool_call':
              handleCall(payload, id, time, 'tool');
            case 'local_shell_call':
              handleCall(payload, id, time, 'shell');
            case 'function_call_output' || 'custom_tool_call_output':
              handleCallOutput(payload, id, time);
            case 'web_search_call':
              final callId = '${payload['call_id'] ?? payload['id'] ?? id}';
              final action = payload['action'];
              final query = action is Map ? '${action['query'] ?? ''}' : '';
              final call = ChatCommand(callId, time, 'web_search', {'query': query});
              if (payload['status'] == 'completed') call.output = '';
              calls[callId] = call;
              out.add(call);
            case 'compaction' || 'compaction_summary':
              out.add(ChatNote(id, time, NoteKind.compacted, 'Conversation compacted', '${payload['summary'] ?? ''}'.trim()));
            default:
              out.add(_unsupported(id, time, 'a "$itemType" response item', payload));
          }
        case 'event_msg':
          if (payload is! Map) {
            out.add(_unsupported(id, time, 'an "event_msg" entry', payload ?? raw));
            break;
          }
          final eventType = payload['type'];
          if (_codexSkippedEvents.contains(eventType)) break;
          switch (eventType) {
            case 'turn_aborted':
              out.add(ChatNote(id, time, NoteKind.info, 'Interrupted', '${payload['reason'] ?? ''}'.trim()));
            case 'context_compacted':
              out.add(ChatNote(id, time, NoteKind.compacted, 'Conversation compacted'));
            case 'error' || 'stream_error':
              final msg = '${payload['message'] ?? 'Error'}'.trim();
              final first = msg.split('\n').first.trim();
              out.add(ChatNote(id, time, NoteKind.error, first.isEmpty ? 'Error' : first, msg));
            default:
              out.add(_unsupported(id, time, 'a "$eventType" event', payload));
          }
        case 'function_call' || 'custom_tool_call':
          if (payload is Map) {
            handleCall(payload, id, time, 'tool');
          } else {
            out.add(_unsupported(id, time, 'a "$type" entry', raw));
          }
        case 'function_call_output' || 'custom_tool_call_output':
          if (payload is Map) {
            handleCallOutput(payload, id, time);
          } else {
            out.add(_unsupported(id, time, 'a "$type" entry', raw));
          }
        default:
          out.add(_unsupported(id, time, 'a "$type" entry', raw));
      }
    } catch (_) {
      out.add(_unsupported(id, time, 'a "$type" entry', raw));
    }
  }
  return out;
}

final _claudeSetModel = RegExp(r'Set model to (?:`([^`\n]+)`|([^(\n]+?))(?:\s+and\s+|\s*\(|\.\s*$|\s*$)');
final _agyModelChange = RegExp(r'changed setting `Model Selection` from .*? to ([^.\n]+)\.');

/// Returns the latest active model reported in [lines] for [format], if any.
String? extractModel(TranscriptFormat format, Iterable<String> lines) => switch (format) {
      TranscriptFormat.claude => _extractClaudeModel(lines),
      TranscriptFormat.antigravity => _extractAgyModel(lines),
      TranscriptFormat.codex => _extractCodexModel(lines),
      TranscriptFormat.opencode => _extractOpenCodeModel(lines),
    };

final _claudeSetEffort = RegExp(r'^\s*(?:Set effort level to|Effort level set to) (\w+)');
final _claudeModelEffort = RegExp(r'^\s*Set model to .*? with (\w+) effort');

/// The reasoning effort last in use in [lines]: null when they never say, '' when it changed to one they don't
/// name (`/effort auto`, or another model's own). Antigravity's is part of its model's name; OpenCode's is its
/// model variant ('' for its default).
String? extractEffort(TranscriptFormat format, Iterable<String> lines) => switch (format) {
      TranscriptFormat.claude => _extractClaudeEffort(lines),
      TranscriptFormat.opencode => _extractOpenCodeEffort(lines),
      _ => null,
    };

String? _extractClaudeEffort(Iterable<String> lines) {
  String? effort;
  for (final line in lines) {
    if (!line.contains('"effort"') && !line.contains('<local-command-stdout>')) continue;
    final e = _decodeJsonMap(line);
    if (e == null || e['isSidechain'] == true) continue;
    final message = e['message'];
    if (e['type'] == 'assistant') {
      if (e['effort'] case final String s when s.isNotEmpty) effort = s;
    } else if (e['type'] == 'user' && message is Map && message['content'] is String) {
      final said = _tag(message['content'] as String, 'local-command-stdout');
      if (said == null) continue;
      if (_claudeSetEffort.firstMatch(said) case final m?) {
        effort = m.group(1) == 'auto' ? '' : m.group(1);
      } else if (_claudeSetModel.hasMatch(said)) {
        effort = _claudeModelEffort.firstMatch(said)?.group(1) ?? ''; // each model has its own
      }
    }
  }
  return effort;
}

Map<String, dynamic>? _decodeJsonMap(String line) {
  if (line.trim().isEmpty) return null;
  try {
    final decoded = jsonDecode(line);
    return decoded is Map ? decoded.cast<String, dynamic>() : null;
  } on FormatException {
    return null;
  }
}

String? _extractClaudeModel(Iterable<String> lines) {
  String? model;
  for (final line in lines) {
    final e = _decodeJsonMap(line);
    if (e == null || e['isSidechain'] == true) continue;
    final type = e['type'];
    final message = e['message'];
    if (type == 'assistant' && message is Map) {
      final m = message['model'];
      if (m is String && m.trim().isNotEmpty && m.trim() != '<synthetic>') {
        model = m.trim();
      }
    } else if (type == 'user' && message is Map) {
      final content = message['content'];
      if (content is String && content.contains('<local-command-stdout>')) {
        final body = _tag(content, 'local-command-stdout');
        if (body != null) {
          final match = _claudeSetModel.firstMatch(body);
          if (match != null) {
            final m = (match.group(1) ?? match.group(2) ?? '').trim();
            if (m.isNotEmpty) model = m;
          }
        }
      }
    }
  }
  return model;
}

String? _extractAgyModel(Iterable<String> lines) {
  String? bestModel;
  int bestStep = -1;
  var seq = 0;
  for (final line in lines) {
    seq++;
    final e = _decodeJsonMap(line);
    if (e == null) continue;
    final step = e['step_index'] is int ? e['step_index'] as int : seq;
    final type = e['type'];
    String? candidate;
    if (type == 'PLANNER_RESPONSE') {
      final m = e['model'];
      if (m is String && m.trim().isNotEmpty) candidate = m.trim();
    } else if (type == 'USER_INPUT') {
      final content = e['content'];
      if (content is String && content.contains('<USER_SETTINGS_CHANGE>')) {
        final match = _agyModelChange.firstMatch(content);
        if (match != null) {
          final m = match.group(1)!.trim();
          if (m.isNotEmpty) candidate = m;
        }
      }
    }
    if (candidate != null && step >= bestStep) {
      bestStep = step;
      bestModel = candidate;
    }
  }
  return bestModel;
}

String? _extractCodexModel(Iterable<String> lines) {
  String? model;
  for (final line in lines) {
    final e = _decodeJsonMap(line);
    if (e == null) continue;
    if (e['type'] == 'turn_context' && e['payload'] is Map) {
      final m = (e['payload'] as Map)['model'];
      if (m is String && m.trim().isNotEmpty) model = m.trim();
    }
  }
  return model;
}

String? _openCodeModel(Object? m) {
  if (m is String) {
    var t = m.trim();
    final hash = t.indexOf('#');
    if (hash >= 0) t = t.substring(0, hash).trim();
    return t.isEmpty ? null : t;
  }
  if (m is Map) {
    final id = m['id'] ?? m['modelID'] ?? m['model'];
    if (id is String && id.trim().isNotEmpty) {
      final model = id.trim();
      final provider = m['providerID'] ?? m['provider'];
      if (provider is String && provider.trim().isNotEmpty) {
        final p = provider.trim();
        return model.startsWith('$p/') ? model : '$p/$model';
      }
      return model;
    }
  }
  return null;
}

String? _extractOpenCodeEffort(Iterable<String> lines) {
  String? effort;
  for (final line in lines) {
    final e = _decodeJsonMap(line);
    if (e == null) continue;
    final data = e['data'];
    if (data is! Map) continue;
    final type = e['type'];
    final Object? m;
    if (type == 'model-switched') {
      m = data['model'] ?? data['modelID'];
    } else if (type == 'assistant' || type == 'compaction') {
      m = data['model'] ?? data['modelID'];
    } else {
      continue;
    }
    if (m == null) continue;
    String? variant;
    if (m is Map) {
      if (m['variant'] is String) variant = (m['variant'] as String).trim();
    } else if (m is String) {
      final hash = m.indexOf('#');
      if (hash >= 0) variant = m.substring(hash + 1).trim();
    }
    effort = (variant == null || variant.isEmpty || variant == 'default') ? '' : variant;
  }
  return effort;
}

String? _extractOpenCodeModel(Iterable<String> lines) {
  String? model;
  for (final line in lines) {
    final e = _decodeJsonMap(line);
    if (e == null) continue;
    final data = e['data'];
    if (data is! Map) continue;
    final type = e['type'];
    final m = type == 'model-switched' || type == 'assistant' || type == 'compaction'
        ? (_openCodeModel(data['model']) ?? _openCodeModel(data['modelID']))
        : null;
    if (m != null) model = m;
  }
  return model;
}
