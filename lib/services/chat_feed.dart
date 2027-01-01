import 'dart:async';
import 'package:flutter/foundation.dart';
import '../models/transcript.dart';
import 'outbox.dart';
import 'saved_chats.dart';

/// What a command run on the agent's machine wrote; [truncated] when it wrote more than herdr-core keeps.
typedef ExecResult = ({int code, String out, String err, bool truncated});

enum ChatState { loading, ready, empty, unavailable }

/// A message sent from the chat, until the transcript shows the agent has it.
class PendingMessage {
  PendingMessage(this.text, this._known, {this.queued = false})
      : at = DateTime.now(),
        id = Outbox.newId(),
        _kept = false;

  /// One kept from before the app closed.
  PendingMessage.kept(this.text, {required this.id, required this.at, required this.queued, required this.tried})
      : _known = {},
        _kept = true;

  String text;
  DateTime at;

  /// Waits for its agent's turn to end.
  bool queued;

  /// What its computer knows it by, so trying it again never types it twice.
  final String id;

  /// It has been on its way once, so it may have arrived.
  bool tried = false;

  /// Something else sends it (`/new` with a prompt), and it isn't tried again by itself.
  bool byHand = false;

  /// It took its files' upload to be sent, so its agent may be at something else by then.
  bool hadFiles = false;

  /// On its way, or waiting for a connection to be.
  bool get waiting => !queued && !sent && !byHand && error == null;

  /// The agent's terminal took it: only its transcript is still to show it.
  bool get sent => sentAt != null;
  set sent(bool now) => sentAt = now ? sentAt ?? DateTime.now() : null;
  DateTime? sentAt;

  /// The person's messages already there, which can't be this one.
  final Set<String> _known;

  /// What was there when it was written isn't known: its time says which can't be it.
  final bool _kept;

  bool _canBe(ChatMessage i) =>
      !_known.contains(i.id) &&
      // The two clocks may differ some.
      (!_kept || i.time == null || i.time!.isAfter(at.subtract(const Duration(minutes: 2))));

  /// Why it wasn't sent, if it wasn't.
  String? error;
}

/// Follows the transcript of the agent running as [pid] on a machine, through [exec].
///
/// Every read names the session anew, as `/clear` and `/resume` change it, and checks itself: a count of the
/// lines sent, and a checksum of the last line already here, so a transcript that was rewritten, or a read cut
/// short, is read again whole rather than shown wrong. It starts from the chat the phone [saved], if any, which
/// shows before anything is read, and goes on from there; [save] keeps what it has.
class ChatFeed extends ChangeNotifier {
  ChatFeed({
    required this.pid,
    required this.exec,
    this.format = TranscriptFormat.claude,
    this.sessionHint,
    this.cwd,
    List<PendingMessage>? pending,
    SavedChat? saved,
    this.save,
    this.onPending,
    this.onDiscard,
    this.onDispose,
    this.screenModel,
  }) : pending = pending ?? [] {
    // One of another agent's, that ran in the same terminal before, isn't this one's.
    if (saved == null || saved.format != format) return;
    _session = saved.session;
    _first = saved.first;
    _last = saved.last;
    _sum = saved.sum;
    _lines.addAll(saved.lines);
    _parse();
  }

  final int? Function() pid;
  final Future<ExecResult> Function(List<String> argv) exec;
  final TranscriptFormat format;

  /// OpenCode's session ID and folder, when the terminal knows them; otherwise its script reads the newest
  /// session for the wanted folder from the database.
  final String? Function()? sessionHint;
  final String? Function()? cwd;
  final void Function(SavedChat? chat)? save;

  /// Called when [pending] changes, to keep what isn't sent yet.
  final VoidCallback? onPending;

  /// Called with a message let go of for good, whose files needn't be kept either.
  final void Function(PendingMessage p)? onDiscard;
  final VoidCallback? onDispose;

  /// The model the agent's screen names, asked while the transcript names none.
  final Future<({String? model, String? effort})?> Function()? screenModel;

  /// While it changes, it's kept this often, and once more when it's left.
  static const saveEvery = Duration(seconds: 15);
  DateTime? _savedAt;
  bool _unsaved = false;

  static const pageLines = 250;
  static const period = Duration(seconds: 2);

  /// While the agent rests, after [settleTicks] periods with nothing new (a turn can end before its last lines
  /// are written), only one period in [restEvery] reads: what then changes with no event, as `/clear` or a
  /// rewind on the computer, shows that much later.
  static const settleTicks = 3, restEvery = 8;

  /// Periods the read under way has taken, and those to leave free after it: on a slow connection reads leave it
  /// as much time as they take, for everything else to go through.
  int _taking = 0, _free = 0;

  /// When the last read that worked began.
  DateTime? _readAt;

  /// [p] should have shown up: the transcript, read well after the terminal took it, doesn't have it.
  bool isLate(PendingMessage p) => switch ((p.sentAt, _readAt)) {
        (final sent?, final read?) => read.difference(sent) > const Duration(seconds: 12),
        _ => false,
      };

  /// Periods since anything new, or since a read was asked for.
  int _ticks = 0;
  bool _resting = false;
  int? _turn;

  /// The agent's status and turns, as they change: a change reads at once, and often again.
  void agentIs(String? status, int? turn) {
    final resting = status == 'idle' || status == 'done';
    if (resting == _resting && turn == _turn) return;
    _resting = resting;
    _turn = turn;
    _ticks = 0;
    if (running) poll();
  }

  bool get _slow =>
      _resting && state == ChatState.ready && !_resetting && !pending.any((p) => !p.queued && p.error == null);

  void _tick() {
    _ticks++;
    if (_busy) {
      _taking++; // it brings what's new
      return;
    }
    if (_free > 0) {
      _free--;
      return;
    }
    if (_slow && _ticks > settleTicks && (_ticks - settleTicks) % restEvery != 0) return;
    _read();
  }

  ChatState state = ChatState.loading;

  /// Why there's no chat, while [state] is unavailable.
  String reason = '';
  List<ChatItem> items = const [];

  /// The most recent structured task checklist in the loaded transcript, if any.
  TaskList? latestTaskList;

  /// Whether the agent's terminal screen carries a live model indicator that overrides the transcript
  /// (Antigravity's transcript logs the underlying planner/executor model rather than Orchestrator, and
  /// doesn't log `/model` switches until the next turn).
  bool get _screenIsLive => format == TranscriptFormat.antigravity;

  /// The latest active model reported in the loaded transcript lines; while they report none, as in a new
  /// conversation, the one on the agent's screen, or the one before `/clear`. When [_screenIsLive], the
  /// screen wins over the transcript.
  String? get model => _screenIsLive ? (_onScreen ?? _said) : (_said ?? _onScreen);
  String? _said, _onScreen;

  /// The reasoning effort in use, by the transcript, else by the agent's screen; null when neither names it.
  String? get effort => switch (_saidEffort ?? _effortOnScreen) { '' => null, final e => e };
  String? _saidEffort, _effortOnScreen;
  bool _readingScreen = false;
  int _screenReads = 0;

  void _setSaid(String? now) {
    if (now == null && _said != null) {
      if (!_screenIsLive || _onScreen == null) _onScreen = _said;
      _screenReads = 0;
    }
    _said = now;
  }

  /// A new conversation's is asked for each time, since `/model` changes it there with nothing written; one
  /// with messages only a few times, until its first reply names it. When [_screenIsLive], it is read on
  /// every poll so Orchestrator and `/model` switches stay current.
  Future<void> _readScreen() async {
    final read = screenModel;
    if (read == null || !running || _readingScreen) return;
    if (_screenIsLive) {
      if (state != ChatState.empty && state != ChatState.ready) return;
    } else {
      if (_said != null) return;
      if (state != ChatState.empty && (state != ChatState.ready || _onScreen != null || _screenReads >= 5)) return;
    }
    _readingScreen = true;
    _screenReads++;
    try {
      final now = await read();
      if (_disposed || (!_screenIsLive && _said != null) || now?.model == null) return;
      if (now!.model == _onScreen && now.effort == _effortOnScreen) return;
      _onScreen = now.model;
      _effortOnScreen = now.effort;
      notifyListeners();
    } catch (e) {
      debugPrint('Reading the model off the screen failed: $e');
    } finally {
      _readingScreen = false;
    }
  }

  /// Sent and not in the transcript yet. The caller's list outlives this, so leaving the chat loses none.
  final List<PendingMessage> pending;

  /// The last reads failed: what's shown may be behind.
  bool stale = false;
  bool loadingEarlier = false;
  bool get hasEarlier => _first > 1;

  String get session => _session;
  bool get resetting => _resetting;

  String _session = '';
  final _lines = <String>[];
  int _first = 1; // the first line loaded, from 1
  int _last = 0;
  String _sum = '';
  int _page = pageLines;
  int _failures = 0;
  bool _busy = false, _disposed = false, _again = false, _resetting = false;
  Timer? _timer, _resetTimer;

  bool get running => _timer != null;

  void start() {
    if (_timer != null || _disposed) return;
    _timer = Timer.periodic(period, (_) => _tick());
    poll();
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
    _save();
  }

  void _save({bool now = true}) {
    if (!_unsaved || save == null || _lines.isEmpty) return;
    if (!now && _savedAt != null && DateTime.now().difference(_savedAt!) < saveEvery) return;
    _unsaved = false;
    _savedAt = DateTime.now();
    // Its latest page, however far back it was read.
    final from = _lines.length > pageLines ? _lines.length - pageLines : 0;
    save!((format: format, session: _session, first: _first + from, last: _last, sum: _sum, lines: _lines.sublist(from)));
  }

  void startReset() {
    _resetting = true;
    _resetTimer?.cancel();
    _resetTimer = Timer(const Duration(seconds: 6), finishReset);
    notifyListeners();
  }

  void finishReset() {
    _resetTimer?.cancel();
    _resetTimer = null;
    if (!_resetting) return;
    _resetting = false;
    if (!_disposed) notifyListeners();
  }

  /// Lets go of the messages the agent took, which a new conversation won't show; never of one it hasn't.
  void clearSent() {
    pending.removeWhere((p) => p.sent);
    _pendingChanged();
  }

  void _pendingChanged() {
    onPending?.call();
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _resetTimer?.cancel();
    _resetTimer = null;
    stop();
    onDispose?.call();
    super.dispose();
  }

  /// Reads what's new now, and often for a while.
  Future<void> poll() {
    _ticks = _free = 0;
    return _read();
  }

  /// One at a time: a read asked for meanwhile follows.
  Future<void> _read() async {
    if (_busy) {
      _again = true;
      return;
    }
    _busy = true;
    try {
      do {
        _again = false;
        await _poll();
      } while (_again && !_disposed);
    } finally {
      _busy = false;
    }
    _readScreen().ignore(); // the chat doesn't wait for it
  }

  Future<void> _poll() async {
    final p = pid();
    if (p == null) {
      const why = "This agent's process isn't known yet.";
      return _lines.isEmpty ? _unavailable(why) : _failed(why); // what's here can be read meanwhile
    }
    final began = DateTime.now();
    try {
      final r = await _fetch(_args(['$p', _session, '$_last', _sum.isEmpty ? '-' : _sum, '$_page', '0']));
      if (_disposed) return;
      if (state != ChatState.unavailable) _readAt = began;
      if (r == null) return; // said why
      final wasStale = stale;
      _failures = 0;
      stale = false;
      final changed = r.reset || r.lines.isNotEmpty || state != ChatState.ready;
      if (r.reset) {
        _lines.clear();
        _first = r.first;
        _resetting = false;
        _resetTimer?.cancel();
        _resetTimer = null;
      }
      _session = r.session;
      _lines.addAll(r.lines);
      _last = r.last;
      _sum = r.sum;
      if (r.reset || r.lines.isNotEmpty) _unsaved = true;
      _save(now: false);
      if (changed) {
        _ticks = 0;
        _parse();
      } else if (wasStale || pending.any((p) => !p.queued)) {
        notifyListeners();
      }
    } catch (e) {
      _failed(e);
    } finally {
      _free = _taking;
      _taking = 0;
    }
  }

  /// Loads the page before what's loaded.
  Future<void> loadEarlier() async {
    if (_busy || !hasEarlier || loadingEarlier) return;
    final p = pid();
    if (p == null) return;
    _busy = loadingEarlier = true;
    notifyListeners();
    try {
      final before = _first;
      final r = await _fetch(_args(['$p', _session, '$_last', _sum, '$_page', '$before']));
      if (_disposed) return;
      // The session changed meanwhile: the next poll starts it over.
      if (r != null && r.session == _session && !r.reset && r.last == before - 1) {
        _lines.insertAll(0, r.lines);
        _first = r.first;
        loadingEarlier = false;
        _parse();
      }
    } catch (e) {
      if (!_disposed) _failed(e);
    } finally {
      _busy = false;
      if (!_disposed) {
        loadingEarlier = false;
        notifyListeners();
      }
    }
  }

  void _parse() {
    items = switch (format) {
      TranscriptFormat.claude => parseTranscript(_lines, first: _first),
      TranscriptFormat.antigravity => parseAgyTranscript(_lines, first: _first),
      TranscriptFormat.codex => parseCodexTranscript(_lines, first: _first),
      TranscriptFormat.opencode => parseOpenCodeTranscript(_lines, first: _first),
    };
    TaskList? latest;
    for (final i in items.reversed) {
      if (i is ChatCommand) {
        final parsed = parseTaskList(i);
        if (parsed != null) {
          latest = parsed;
          break;
        }
      }
    }
    latestTaskList = latest;
    _setSaid(extractModel(format, _lines));
    _saidEffort = extractEffort(format, _lines);
    state = items.isEmpty && !hasEarlier ? ChatState.empty : ChatState.ready;
    _settle();
    notifyListeners();
  }

  void _failed(Object e) {
    debugPrint('Reading the transcript failed: $e');
    _failures++;
    _ticks = 0;
    if (state == ChatState.loading && _failures >= 3) return _unavailable('The transcript could not be read: $e');
    if (_failures >= 2 && !stale) {
      stale = true;
      notifyListeners();
    }
  }

  void _unavailable(String why) {
    if (state == ChatState.unavailable && reason == why) return;
    state = ChatState.unavailable;
    reason = why;
    _forget();
    _onScreen = _effortOnScreen = null;
    notifyListeners();
  }

  void _forget() {
    _session = _sum = '';
    _last = 0;
    _first = 1;
    _lines.clear();
    items = const [];
    _setSaid(null);
    _effortOnScreen = effort; // kept, as the model's is, until the screen says
    _saidEffort = null;
  }

  static String _words(String s) => s.replaceAll(RegExp(r'\s+'), ' ').trim();

  Set<String> _mine() => {for (final i in items) if (i is ChatMessage && i.mine) i.id};

  /// Shows [text] as on its way; the caller sends it and sets its error if that fails.
  PendingMessage sending(String text) {
    final p = PendingMessage(text, {..._mine()});
    pending.add(p);
    _pendingChanged();
    return p;
  }

  /// Holds [text] in [pending] until the agent is ready or the user sends it now.
  PendingMessage queue(String text) {
    final p = PendingMessage(text, {..._mine()}, queued: true);
    pending.add(p);
    _pendingChanged();
    return p;
  }

  /// Moves a queued message into sending state and resets its confirmation timer.
  void markSending(PendingMessage p) {
    p.queued = false;
    if (!p.tried) {
      p.at = DateTime.now();
      p._known.addAll(_mine());
    }
    _pendingChanged();
  }

  /// The agent's terminal took [p].
  void accepted(PendingMessage p) {
    p.sent = true;
    _pendingChanged();
  }

  void failed(PendingMessage p, String why) {
    p.error = why;
    _pendingChanged();
  }

  /// Lets go of [p], and of its files unless it goes on somewhere else ([keepFiles]).
  void discard(PendingMessage p, {bool keepFiles = false}) {
    pending.remove(p);
    if (!keepFiles) onDiscard?.call(p);
    _pendingChanged();
  }

  /// A message of [pending] changed outside of here.
  void pendingChanged() => _pendingChanged();

  /// Lets go of each pending message the transcript now has, one for one.
  void _settle() {
    final taken = <String>{}, before = pending.length;
    pending.removeWhere((p) {
      // One kept and never tried can't be there, whatever was said before in its words.
      if (p.error != null || p.queued || (p._kept && !p.tried)) return false;
      final text = _words(p.text);
      final pendingParsed = extractMessageAttachments(p.text);
      final pendingClean = _words(pendingParsed.text);
      for (final i in items) {
        if (i is! ChatMessage || !i.mine || !p._canBe(i) || taken.contains(i.id)) continue;
        var matched = _words(i.text).contains(text);
        if (!matched && pendingParsed.attachments.isNotEmpty) {
          final itemParsed = extractMessageAttachments(i.text, extra: i.attachments);
          final itemNames = {for (final a in itemParsed.attachments) a.name};
          matched = _words(itemParsed.text) == pendingClean &&
              pendingParsed.attachments.every((a) => itemNames.contains(a.name));
        }
        if (matched) {
          taken.add(i.id);
          for (final other in pending) {
            other._known.add(i.id);
          }
          return true;
        }
      }
      return false;
    });
    if (pending.length != before) onPending?.call();
  }

  List<String> _args(List<String> base) => switch (format) {
        TranscriptFormat.opencode => [...base, sessionHint?.call() ?? '', cwd?.call() ?? ''],
        TranscriptFormat.codex => [...base, cwd?.call() ?? ''],
        _ => base,
      };

  /// Runs the transcript script and checks what came; null when there's no transcript, having set [state].
  Future<({String session, int first, int last, String sum, bool reset, List<String> lines})?> _fetch(List<String> args) async {
    final src = switch (format) {
      TranscriptFormat.claude => script,
      TranscriptFormat.antigravity => agyScript,
      TranscriptFormat.codex => codexScript,
      TranscriptFormat.opencode => openCodeScript,
    };
    final r = await exec(['sh', '-c', src, 'sh', ...args]);
    if (_disposed) return null;
    if (r.truncated) {
      // Too much for one answer: smaller pages, and what was asked for is asked again.
      if (_page <= 10) throw 'its entries are too large';
      _page = _page ~/ 4 < 10 ? 10 : _page ~/ 4;
      if (args[5] == '0') _forget();
      throw 'more than fits in one read';
    }
    final nl = r.out.indexOf('\n');
    final head = (nl < 0 ? r.out : r.out.substring(0, nl)).split(' ');
    if (head.first == 'none') {
      switch (head.elementAtOrNull(1)) {
        case 'session':
          _unavailable("${format.possessive} session wasn't found on that computer.");
        case 'transcript':
          final wasResetting = _resetting;
          final wasStale = stale;
          _forget();
          _unsaved = false;
          save?.call(null);
          _resetting = false;
          _resetTimer?.cancel();
          _resetTimer = null;
          _failures = 0;
          stale = false;
          final changed = state != ChatState.empty || wasStale || wasResetting;
          state = ChatState.empty;
          if (changed) notifyListeners();
      }
      return null;
    }
    if (head.first != 'chat' || head.length != 6) {
      throw r.err.trim().isEmpty ? 'unexpected answer (exit ${r.code})' : r.err.trim();
    }
    final first = int.parse(head[2]), last = int.parse(head[3]);
    final body = nl < 0 ? '' : r.out.substring(nl + 1);
    final lines = body.isEmpty ? <String>[] : (body.endsWith('\n') ? body.substring(0, body.length - 1) : body).split('\n');
    final want = last < first ? 0 : last - first + 1;
    if (lines.length != want) throw 'got ${lines.length} lines of $want';
    return (session: head[1], first: first, last: last, sum: head[4], reset: head[5] == 'reset', lines: lines);
  }

  /// Arguments: Claude's process, the session and last line already here and that line's checksum, how many
  /// lines a page is, and the line to read the page before (0: read what's new).
  ///
  /// Answers `none session|transcript`, or `chat <session> <first> <last> <checksum> reset|more` and the lines.
  /// Only whole lines count (`wc -l`), so one being written waits. Pictures, signatures and copies of
  /// Shared pagination/checksum epilogue for the transcript scripts below.
  static const _pageScript = r'''
how=reset
if [ "$id" = "$have" ] && [ "$at" -gt 0 ] && [ "$at" -le "$total" ] && [ "$(sumof "$at")" = "$sum" ]; then how=more; fi
if [ "$how" = more ] && [ "$before" -gt 0 ]; then
  last=$((before - 1)) first=$((before - page))
elif [ "$how" = more ]; then
  last=$total first=$((at + 1))
else
  last=$total first=$((total - page + 1))
fi
[ "$first" -ge 1 ] || first=1
if [ "$how" = more ] && [ "$last" -eq "$at" ]; then check=$sum; else check=$(sumof "$last"); fi
echo "chat $id $first $last $check $how"
[ "$first" -le "$last" ] || exit 0
''';

  /// API requests are left out: they are most of the bytes, and aren't shown.
  static const script = r'''
export LC_ALL=C
pid=$1 have=$2 at=$3 sum=$4 page=$5 before=$6
d=
[ -r "/proc/$pid/environ" ] && d=$(tr '\0' '\n' <"/proc/$pid/environ" | sed -n 's/^CLAUDE_CONFIG_DIR=//p' | head -n 1)
[ -n "$d" ] || d=$HOME/.claude
s=$d/sessions/$pid.json
if [ ! -f "$s" ]; then
  s=
  for x in "$d"/sessions/*.json; do
    p=${x##*/}; p=${p%.json}
    [ "$(ps -o pgid= -p "$p" 2>/dev/null | tr -d ' ')" = "$pid" ] && s=$x && break
  done
fi
[ -n "$s" ] || { echo "none session"; exit 0; }
# The first one: after a /clear, formerNames lists the old conversations' too, on the same line.
id=$(grep -o '"sessionId" *: *"[A-Za-z0-9-]*"' "$s" | head -n 1 | sed 's/.*"\([^"]*\)"$/\1/')
[ -n "$id" ] || { echo "none session"; exit 0; }
f=
for x in "$d"/projects/*/"$id.jsonl"; do
  [ -f "$x" ] && { [ -z "$f" ] || [ "$x" -nt "$f" ]; } && f=$x
done
[ -n "$f" ] || { echo "none transcript"; exit 0; }
sumof() { sed -n "$1{p;q;}" "$f" | cksum | tr ' ' '-'; }
total=$(wc -l <"$f" | tr -d ' ')
[ "$total" -gt 0 ] || { echo "none transcript"; exit 0; }
''' +
      _pageScript +
      r'''sed -n "$first,${last}p;${last}q" "$f" | sed -E 's/^\{"type":"api-request.*/{}/; s/"(data|base64|signature)":"[A-Za-z0-9+\/=]{200,}"/"\1":""/g'
''';

  /// Same protocol as [script], for Antigravity (`agy`).
  ///
  /// Finds the conversation from the open fd on `<appDataDir>/presence/<id>.lock` (or
  /// `<appDataDir>/conversations/<id>.db`), then reads `<appDataDir>/brain/<id>/.system_generated/logs/transcript.jsonl`.
  /// A live process with no open conversation yet answers `none transcript`.
  static const agyScript = r'''
export LC_ALL=C
pid=$1 have=$2 at=$3 sum=$4 page=$5 before=$6
match=
inspected=
scan_proc() {
  for fd in "/proc/$1"/fd/*; do
    t=$(readlink "$fd" 2>/dev/null) || continue
    case "$t" in
      */presence/*.lock) match=$t; return 0 ;;
      */conversations/*.db) [ -n "$match" ] || match=$t ;;
    esac
  done
  return 1
}
if [ -d "/proc/$pid/fd" ] && [ -r "/proc/$pid/fd" ]; then
  inspected=1
  scan_proc "$pid" || {
    for p in $(ps -eo pid=,pgid= 2>/dev/null | awk -v g="$pid" '$2==g{print $1}'); do
      [ "$p" = "$pid" ] && continue
      scan_proc "$p" && break
    done
  }
elif [ ! -d /proc ] && command -v lsof >/dev/null 2>&1 && kill -0 "$pid" 2>/dev/null; then
  inspected=1
  for t in $(lsof -Fn -p "$pid" 2>/dev/null | sed -n 's/^n//p'); do
    case "$t" in
      */presence/*.lock) match=$t; break ;;
      */conversations/*.db) [ -n "$match" ] || match=$t ;;
    esac
  done
fi
if [ -z "$match" ]; then
  if [ -n "$inspected" ]; then echo "none transcript"; else echo "none session"; fi
  exit 0
fi
case "$match" in
  */presence/*.lock)
    d=${match%/presence/*}
    id=${match##*/}; id=${id%.lock}
    ;;
  */conversations/*.db)
    d=${match%/conversations/*}
    id=${match##*/}; id=${id%.db}
    ;;
  *)
    echo "none session"; exit 0
    ;;
esac
[ -n "$d" ] && [ -n "$id" ] || { echo "none session"; exit 0; }
f="$d/brain/$id/.system_generated/logs/transcript.jsonl"
full="$d/brain/$id/.system_generated/logs/transcript_full.jsonl"
[ -f "$f" ] || { echo "none transcript"; exit 0; }
sumof() { sed -n "$1{p;q;}" "$f" | cksum | tr ' ' '-'; }
total=$(wc -l <"$f" | tr -d ' ')
[ "$total" -gt 0 ] || { echo "none transcript"; exit 0; }
''' +
      _pageScript +
      r'''if [ -f "$full" ]; then
  awk -v first="$first" -v last="$last" -v full="$full" '
    NR < first { next }
    NR > last { exit }
    /"truncated_fields"[ \t]*:[ \t]*\[[ \t]*"/ && /"type"[ \t]*:[ \t]*"(PLANNER_RESPONSE|USER_INPUT|CHECKPOINT|ERROR_MESSAGE|SYSTEM_MESSAGE)"/ {
      while (fn < NR && (getline fl < full) > 0) fn++
      if (fn == NR && fl != "") { print fl; next }
    }
    { print }
  ' "$f"
else
  sed -n "$first,${last}p;${last}q" "$f"
fi
''';

  /// Same protocol as [script], for OpenAI Codex CLI.
  ///
  /// Finds the rollout JSONL file from an open fd on `*/sessions/*.jsonl`, else the newest rollout in
  /// `$CODEX_HOME/sessions` (matching `cwd` when given).
  static const codexScript = r'''
export LC_ALL=C
pid=$1 have=$2 at=$3 sum=$4 page=$5 before=$6 dir=${7:-}
d=
[ -r "/proc/$pid/environ" ] && d=$(tr '\0' '\n' <"/proc/$pid/environ" 2>/dev/null | sed -n 's/^CODEX_HOME=//p' | head -n 1)
[ -n "$d" ] || d=$HOME/.codex
f=
inspected=
scan_proc() {
  for fd in "/proc/$1"/fd/*; do
    t=$(readlink "$fd" 2>/dev/null) || continue
    case "$t" in
      */sessions/*.jsonl) f=$t; return 0 ;;
    esac
  done
  return 1
}
if [ -d "/proc/$pid/fd" ] && [ -r "/proc/$pid/fd" ]; then
  inspected=1
  scan_proc "$pid" || {
    for p in $(ps -eo pid=,pgid= 2>/dev/null | awk -v g="$pid" '$2==g{print $1}'); do
      [ "$p" = "$pid" ] && continue
      scan_proc "$p" && break
    done
  }
elif [ ! -d /proc ] && command -v lsof >/dev/null 2>&1 && kill -0 "$pid" 2>/dev/null; then
  inspected=1
  for t in $(lsof -Fn -p "$pid" 2>/dev/null | sed -n 's/^n//p'); do
    case "$t" in
      */sessions/*.jsonl) f=$t; break ;;
    esac
  done
fi
if [ -z "$f" ] && [ -d "$d/sessions" ]; then
  candidates=$(ls -1t "$d"/sessions/*/*/*/rollout-*.jsonl "$d"/sessions/*.jsonl 2>/dev/null)
  if [ -n "$dir" ] && [ -n "$candidates" ]; then
    for x in $candidates; do
      [ -f "$x" ] || continue
      if head -n 1 "$x" 2>/dev/null | grep -Fq "\"cwd\":\"$dir\""; then
        f=$x; break
      fi
    done
  fi
  if [ -z "$f" ] && [ -n "$candidates" ]; then
    for x in $candidates; do
      [ -f "$x" ] && { f=$x; break; }
    done
  fi
fi
if [ -z "$f" ] || [ ! -f "$f" ]; then
  if [ -n "$inspected" ]; then echo "none transcript"; else echo "none session"; fi
  exit 0
fi
id=${f##*/}; id=${id%.jsonl}
sumof() { sed -n "$1{p;q;}" "$f" | cksum | tr ' ' '-'; }
total=$(wc -l <"$f" | tr -d ' ')
[ "$total" -gt 0 ] || { echo "none transcript"; exit 0; }
''' +
      _pageScript +
      r'''sed -n "$first,${last}p;${last}q" "$f" | sed -E 's/"(data|base64|signature|encrypted_content)":"[A-Za-z0-9+\/=_:-]{200,}"/"\1":""/g'
''';

  /// Same protocol as [script], for OpenCode.
  ///
  /// OpenCode keeps its sessions in a SQLite database (`<data>/opencode.db`, in `$XDG_DATA_HOME` or
  /// `$HOME/.local/share`). Each message row and its parts become one JSON line, in `seq` order, with the parts
  /// ordered by `ordinal`. Parts change in place while a turn runs, so the checksum covers the whole loaded
  /// prefix up to the line already here, not only that line.
  static const openCodeScript = r'''
export LC_ALL=C
pid=$1 have=$2 at=$3 sum=$4 page=$5 before=$6 hint=${7:-} dir=${8:-}
if ! command -v sqlite3 >/dev/null 2>&1; then
  echo "sqlite3 is needed to read OpenCode's transcript" >&2
  exit 1
fi
xdg=${XDG_DATA_HOME:-}
odb=${OPENCODE_DB:-}
ph=
if [ -r "/proc/$pid/environ" ]; then
  ph=$(tr '\0' '\n' <"/proc/$pid/environ" 2>/dev/null | sed -n 's/^HOME=//p' | head -n 1)
  po=$(tr '\0' '\n' <"/proc/$pid/environ" 2>/dev/null | sed -n 's/^OPENCODE_DB=//p' | head -n 1)
  [ -n "$po" ] && odb=$po
  if [ -n "$ph" ] && [ "$ph" = "$HOME" ]; then
    px=$(tr '\0' '\n' <"/proc/$pid/environ" 2>/dev/null | sed -n 's/^XDG_DATA_HOME=//p' | head -n 1)
    [ -n "$px" ] && xdg=$px
  fi
fi
if [ -n "$odb" ]; then
  db=$odb
elif [ -n "$xdg" ]; then
  db="$xdg/opencode/opencode.db"
else
  db="$HOME/.local/share/opencode/opencode.db"
  if [ ! -f "$db" ] && [ -n "$ph" ] && [ "$ph" != "$HOME" ]; then
    db="$ph/.local/share/opencode/opencode.db"
  fi
fi
[ -f "$db" ] || { echo "none session"; exit 0; }
sq() { printf '%s' "$1" | sed "s/'/''/g"; }
dbq() { sqlite3 -readonly -batch -noheader "$db" "$1"; }
if ! r=$(dbq "SELECT name FROM sqlite_master WHERE type='table' AND name='session_v2' LIMIT 1;" 2>/dev/null); then
  echo "OpenCode's database could not be read" >&2
  exit 1
fi
[ -n "$r" ] || { echo "none session"; exit 0; }
id=
if [ -n "$hint" ]; then
  id=$(dbq "SELECT id FROM session_v2 WHERE id='$(sq "$hint")' LIMIT 1;" 2>/dev/null) || {
    echo "OpenCode's database could not be read" >&2
    exit 1
  }
fi
if [ -z "$id" ] && [ -n "$dir" ]; then
  id=$(dbq "SELECT id FROM session_v2 WHERE parent_id IS NULL AND directory='$(sq "$dir")' ORDER BY time_updated DESC, id DESC LIMIT 1;" 2>/dev/null) || {
    echo "OpenCode's database could not be read" >&2
    exit 1
  }
fi
if [ -z "$id" ]; then
  id=$(dbq "SELECT id FROM session_v2 WHERE parent_id IS NULL ORDER BY time_updated DESC, id DESC LIMIT 1;" 2>/dev/null) || {
    echo "OpenCode's database could not be read" >&2
    exit 1
  }
fi
[ -n "$id" ] || { echo "none session"; exit 0; }
idq=$(sq "$id")
total=$(dbq "SELECT count(*) FROM session_message WHERE session_id='$idq';" 2>/dev/null) || {
  echo "OpenCode's database could not be read" >&2
  exit 1
}
case "$total" in ''|*[!0-9]*) echo "OpenCode's database could not be read" >&2; exit 1 ;; esac
[ "$total" -gt 0 ] || { echo "none transcript"; exit 0; }
emit() {
  dbq "SELECT json_object(
    'id', m.id,
    'seq', m.seq,
    'type', m.type,
    'time_created', m.time_created,
    'time_updated', m.time_updated,
    'data', CASE WHEN json_valid(m.data) THEN json(m.data) ELSE m.data END,
    'parts', json(COALESCE((
      SELECT json_group_array(json_object(
        'ordinal', p.ordinal,
        'type', p.type,
        'call_id', p.call_id,
        'time_created', p.time_created,
        'time_updated', p.time_updated,
        'data', CASE WHEN json_valid(p.data) THEN json(p.data) ELSE p.data END
      ))
      FROM (SELECT * FROM session_part WHERE message_id = m.id ORDER BY ordinal) p
    ), '[]'))
  ) FROM session_message m WHERE m.session_id = '$idq' ORDER BY m.seq LIMIT $1 OFFSET $2;" |
    sed -E 's/"(data|base64|signature)":"(data:[^;"]*;base64,)?[A-Za-z0-9+\/_-]{200,}"/"\1":""/g; s/"(url|uri)":"(data:[^;"]*;base64,)[^"]*"/"\1":"\2"/g'
}
sumof() { emit "$1" 0 | cksum | tr ' ' '-'; }
''' +
      _pageScript +
      r'''emit "$((last - first + 1))" "$((first - 1))"
''';
}
