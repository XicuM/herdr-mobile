import 'dart:convert';
import 'dart:io' show gzip;
import 'dart:math' as math;
import 'dart:typed_data';

import 'attached_image.dart';
import 'chat_feed.dart' show ExecResult;
import 'hc.dart';

/// How a try to hand a message over went.
enum Handed {
  /// The agent's terminal has it, or surely will.
  sent,

  /// No telling, or not now: the same message, with the same id, is to be tried again.
  again,

  /// This computer can't keep count of messages: they go without.
  unable,
}

/// What lets a message, or a file, be sent over a connection that comes and goes: each has an id, and the
/// computer keeps what it did with it (`~/.cache/herdr-mobile`), so one tried again is never typed twice, and a
/// file goes on from where it was left.
class Outbox {
  static final _random = math.Random.secure();

  static String newId() => [for (var i = 0; i < 16; i++) _random.nextInt(256).toRadixString(16).padLeft(2, '0')].join();

  // ---- Messages

  /// Argument: the message's id. Stdin: the JSON-RPC lines that send it, which so never show among the
  /// computer's processes. Answers herdr-core's reply, or `ok`, `maybe` or `again`.
  ///
  /// The folder made first is the claim: whoever finds it there waits for its owner's answer. `asked` is there from
  /// just before herdr-core gets the request, which it types even if this is cut short: an owner that ended
  /// without it typed nothing, and its claim is taken over; one that ended after it is taken as sent (`maybe`),
  /// and the transcript has the last word. One herdr-core refused was never typed: its claim goes too.
  static const _sendScript = '${HcLink.find}'
      r'''
umask 077
d=$HOME/.cache/herdr-mobile/sent
k=$d/$1
mkdir -p "$d" || exit 3
if ! mkdir "$k" 2>/dev/null; then
  [ -d "$k" ] || exit 3
  n=0
  while [ -d "$k" ] && [ ! -s "$k/answer" ] && [ "$n" -lt 20 ]; do
    if [ -s "$k/pid" ]; then kill -0 "$(cat "$k/pid")" 2>/dev/null || break; elif [ "$n" -ge 2 ]; then break; fi
    sleep 1; n=$((n + 1))
  done
  if [ -s "$k/answer" ]; then echo ok; exit 0; fi
  if [ -e "$k/asked" ]; then echo maybe; exit 0; fi
  if [ "$n" -ge 20 ]; then echo again; exit 0; fi
  rm -rf "$k"
  mkdir "$k" 2>/dev/null || { echo again; exit 0; }
fi
echo $$ >"$k/pid"
IFS= read -r hello; IFS= read -r ask
mkfifo "$k/in" "$k/out" || { rm -rf "$k"; exit 3; }
"$p" connect <"$k/in" >"$k/out" 2>/dev/null &
exec 3>"$k/in" 4<"$k/out"
printf '%s\n' "$hello" >&3
l=
if IFS= read -r l <&4; then
  l=
  : >"$k/asked"
  printf '%s\n' "$ask" >&3
  IFS= read -r l <&4
else
  rm -rf "$k"; echo again; exit 0
fi
exec 3>&-
rm -f "$k/in" "$k/out"
case $l in
  *'"error":'*'"kind":"'*)
    case $l in
      *'"kind":"unavailable"'*|*'"kind":"cancelled"'*) echo maybe ;;
      *) rm -rf "$k"; printf '%s\n' "$l" ;;
    esac ;;
  *'"result":'*) echo ok >"$k/answer"; echo ok ;;
  *) echo maybe ;;
esac
find "$d" -mindepth 1 -maxdepth 1 -type d -mtime +30 -exec rm -rf {} + 2>/dev/null
exit 0
''';

  static List<String> sendArgv(String id) => ['sh', '-c', _sendScript, 'sh', id];

  static Uint8List sendInput(String terminal, String text) => utf8.encode([
        {'jsonrpc': '2.0', 'id': 0, 'method': 'hello', 'params': {'generation': 1}},
        {'jsonrpc': '2.0', 'id': 1, 'method': 'terminal.send', 'params': {'terminal': terminal, 'text': text}},
      ].map((l) => '${jsonEncode(l)}\n').join());

  /// What [r], the answer to [sendArgv], says. Throws [HcError] when herdr-core refused the message.
  static Handed handed(ExecResult r) {
    final said = r.out.trim();
    if (said.startsWith('{')) {
      final e = (jsonDecode(said) as Map)['error'] as Map;
      throw HcError('${e['data']?['kind'] ?? ''}', '${e['message']}');
    }
    return switch (said) {
      'ok' || 'maybe' => Handed.sent,
      // It said nothing: not begun where it couldn't be, else ended before it could say.
      '' when r.code == 3 || r.code == 127 => Handed.unable,
      _ => Handed.again,
    };
  }

  // ---- Files

  /// Arguments: the file's id, its name, where these bytes start, its whole size, and the terminal to put it
  /// beside. Stdin: the bytes. Answers `more <bytes it has>`, or `done` and herdr-core's reply.
  /// Bytes that don't start where it is are dropped, so a piece that came twice counts once.
  static const _putScript = '${HcLink.find}'
      r'''
umask 077
d=$HOME/.cache/herdr-mobile/files/$1
if [ -s "$d.done" ]; then echo done; cat "$d.done"; exit 0; fi
mkdir -p "$d" || exit 3
f=$d/$2
size() { if [ -f "$f" ]; then wc -c <"$f" | tr -d ' '; else echo 0; fi; }
have=$(size)
if [ "$have" -gt "$4" ]; then rm -f "$f"; have=0; fi
if [ "$have" = "$3" ] && [ "$have" -lt "$4" ]; then cat >>"$f" || exit 3; have=$(size); fi
if [ "$have" != "$4" ]; then echo "more $have"; exit 0; fi
"$p" put --json "$5" "$f" >"$d.part" || { cat "$d.part"; rm -f "$d.part"; exit 4; }
mv "$d.part" "$d.done"
rm -rf "$d"
echo done
cat "$d.done"
find "$HOME/.cache/herdr-mobile/files" -mindepth 1 -maxdepth 1 -mtime +30 -exec rm -rf {} + 2>/dev/null
exit 0
''';

  static List<String> putArgv(String id, String name, int offset, int total, String terminal) =>
      ['sh', '-c', _putScript, 'sh', id, name, '$offset', '$total', terminal];

  /// How much of a file goes at once: small enough to let everything else through between two.
  static const firstPiece = 64 * 1024, minPiece = 32 * 1024, maxPiece = 1024 * 1024;

  /// The next piece's size, after one of [size] that took [took]: about a second's worth.
  static int nextPiece(int size, Duration took) => (took < const Duration(milliseconds: 700)
          ? size * 2
          : took > const Duration(seconds: 3)
              ? size ~/ 2
              : size)
      .clamp(minPiece, maxPiece);

  // ---- A file's reference in a message, until it's on the computer

  static final _ref = RegExp(r'/outbox/herdr-core/[0-9a-f]{32}/files/[^\s"]+');
  static final _refs = Expando<String>();

  /// Where [file] is said to be until it's uploaded: a path of no computer, that the message holds meanwhile.
  static String refOf(AttachedFile file) =>
      _refs[file.bytes] ??= '/outbox/herdr-core/${newId()}/files/${AttachedImage.safeName(file.name)}';

  /// The files [text] still waits for.
  static List<String> refsIn(String text) => [for (final m in _ref.allMatches(text)) m[0]!];

  static bool isRef(String path) => path.startsWith('/outbox/herdr-core/');

  static String idOf(String ref) => ref.split('/')[3];

  static AttachedFile fileOf(String ref, Uint8List bytes) {
    final file = (name: ref.split('/').last, bytes: bytes);
    _refs[bytes] = ref;
    return file;
  }
}

/// A command's output, packed on its computer: a transcript shrinks some tenfold, which is what a slow
/// connection waits for.
class Packed {
  static const _script = r'if command -v gzip >/dev/null 2>&1; then { "$@"; printf "\n%s" "$?"; } | gzip -c; else "$@"; fi';

  static List<String> argv(List<String> argv) => ['sh', '-c', _script, 'sh', ...argv];

  /// What the command wrote and its exit code, from what came of [argv]; as it is where there's no gzip.
  static (List<int>, int) open(List<int> out, int code) {
    if (out.length < 2 || out[0] != 0x1f || out[1] != 0x8b) return (out, code);
    final all = gzip.decode(out);
    final nl = all.lastIndexOf(10);
    return (all.sublist(0, nl), int.parse(ascii.decode(all.sublist(nl + 1))));
  }
}
