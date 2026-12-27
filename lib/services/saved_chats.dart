import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import '../models/transcript.dart';

/// The end of a transcript as [ChatFeed] read it: whose it is, its session, the lines from [first] to [last], and the last
/// one's checksum, which is what a later read goes on from.
typedef SavedChat = ({TranscriptFormat format, String session, int first, int last, String sum, List<String> lines});

/// What the phone keeps to be read without a connection: each chat's latest part, and each machine's agents.
///
/// A folder per machine in the app's private storage (never in a backup), with `agents.json` and a `.chat`
/// per terminal: a line of JSON saying what it is, then the transcript's lines. Written one at a time, to a
/// file beside it that then takes its place, so one cut short leaves the one before.
class SavedChats {
  SavedChats(this.dir);
  final Directory dir;

  static const maxChats = 30;
  static const maxChars = 1000000;
  static const _agents = 'agents.json';

  /// Null where there's nowhere to keep them, and then nothing is kept.
  static Future<SavedChats?> open() async {
    try {
      String? path;
      if (Platform.isAndroid) {
        path = await const MethodChannel('herdr/android').invokeMethod<String>('privateDir');
      } else if (Platform.isLinux) {
        final state = Platform.environment['XDG_STATE_HOME'] ?? '';
        path = '${state.isNotEmpty ? state : '${Platform.environment['HOME']}/.local/state'}/herdr-mobile';
      }
      if (path == null) return null;
      final dir = Directory('$path/chats')..createSync(recursive: true);
      // Others on a computer may be able to read its home folder.
      if (Platform.isLinux && (await Process.run('chmod', ['700', dir.path])).exitCode != 0) return null;
      return SavedChats(dir);
    } catch (e) {
      debugPrint('Chats are not kept: $e');
      return null;
    }
  }

  /// What's still being written, by file, so that it's read as it will be.
  final _writing = <String, String>{};
  Future<void> _io = Future.value();

  /// Once everything asked for so far is on disk.
  Future<void> get done => _io;

  String _machineDir(String m) => '${dir.path}/${Uri.encodeComponent(m)}';
  String _chat(String m, String pane) => '${_machineDir(m)}/${Uri.encodeComponent(pane)}.chat';

  void _run(Future<void> Function() what) {
    _io = _io.then((_) => what()).catchError((Object e) => debugPrint('Keeping chats failed: $e'));
  }

  void _write(String path, String text) {
    _writing[path] = text;
    _run(() async {
      if (!identical(_writing[path], text)) return; // replaced or deleted meanwhile
      try {
        await Directory(path.substring(0, path.lastIndexOf('/'))).create(recursive: true);
        final part = await File('$path.part').writeAsString(text, flush: true);
        await part.rename(path);
      } finally {
        if (identical(_writing[path], text)) _writing.remove(path);
      }
    });
  }

  String? _read(String path) {
    if (_writing[path] case final text?) return text;
    try {
      final f = File(path);
      return f.existsSync() ? f.readAsStringSync() : null;
    } catch (e) {
      debugPrint('Reading $path failed: $e');
      return null;
    }
  }

  void _delete(String path) {
    _writing.remove(path);
    _run(() async {
      if (_writing.containsKey(path)) return; // written anew since
      final f = File(path);
      if (await f.exists()) await f.delete();
    });
  }

  SavedChat? chat(String m, String pane) {
    final text = _read(_chat(m, pane));
    if (text == null) return null;
    try {
      final lines = text.split('\n');
      final head = jsonDecode(lines.removeAt(0)) as Map;
      final int first = head['first'], last = head['last'];
      if (head['v'] != 1 || lines.isEmpty || lines.length != last - first + 1) return null;
      return (
        format: TranscriptFormat.values.byName(head['format'] as String),
        session: head['session'] as String,
        first: first,
        last: last,
        sum: head['sum'] as String,
        lines: lines,
      );
    } catch (_) {
      return null; // damaged: it's read again from the machine
    }
  }

  /// Keeps the end of [c], up to [maxChars].
  void saveChat(String m, String pane, SavedChat c) {
    if (c.lines.isEmpty) return;
    var from = c.lines.length - 1, size = c.lines.last.length;
    while (from > 0 && size + c.lines[from - 1].length <= maxChars) {
      size += c.lines[--from].length;
    }
    final head = jsonEncode({'v': 1, 'format': c.format.name, 'session': c.session, 'first': c.first + from, 'last': c.last, 'sum': c.sum});
    _write(_chat(m, pane), [head, ...c.lines.skip(from)].join('\n'));
    _run(_trim);
  }

  /// Lets go of the chats read longest ago, past [maxChats].
  Future<void> _trim() async {
    final chats = [
      await for (final f in dir.list(recursive: true))
        if (f is File && f.path.endsWith('.chat')) (f, (await f.stat()).modified)
    ];
    if (chats.length <= maxChats) return;
    chats.sort((a, b) => b.$2.compareTo(a.$2));
    for (final (f, _) in chats.skip(maxChats)) {
      await f.delete();
    }
  }

  void deleteChat(String m, String pane) => _delete(_chat(m, pane));

  /// Lets go of [m]'s chats whose terminals aren't in [panes] any more.
  void keepOnly(String m, Set<String> panes) {
    final keep = {for (final p in panes) _chat(m, p)};
    _writing.removeWhere((path, _) => path.startsWith('${_machineDir(m)}/') && path.endsWith('.chat') && !keep.contains(path));
    _run(() async {
      final d = Directory(_machineDir(m));
      if (!await d.exists()) return;
      await for (final f in d.list()) {
        if (f.path.endsWith('.chat') && !keep.contains(f.path) && !_writing.containsKey(f.path)) await f.delete();
      }
    });
  }

  /// [m]'s terminals and layout as herdr-core gave them, to show its agents before it's connected.
  Map? agents(String m) {
    final text = _read('${_machineDir(m)}/$_agents');
    try {
      return text == null ? null : jsonDecode(text) as Map;
    } catch (_) {
      return null;
    }
  }

  void saveAgents(String m, Map agents) => _write('${_machineDir(m)}/$_agents', jsonEncode(agents));

  /// Forgets everything of [m]'s.
  void deleteMachine(String m) => _deleteAll(Directory(_machineDir(m)));

  /// Forgets everything.
  Future<void> clear() {
    _deleteAll(dir);
    return _io;
  }

  void _deleteAll(Directory d) {
    _writing.removeWhere((path, _) => path.startsWith('${d.path}/'));
    _run(() async {
      if (!await d.exists()) return;
      await for (final f in d.list(recursive: true)) {
        if (f is File && !_writing.containsKey(f.path)) await f.delete();
      }
    });
  }

  /// How much is kept, in bytes.
  Future<int> size() async {
    await _io;
    var n = 0;
    await for (final f in dir.list(recursive: true)) {
      if (f is File) n += (await f.stat()).size.clamp(0, 1 << 40); // -1 when it's just gone
    }
    return n;
  }
}
