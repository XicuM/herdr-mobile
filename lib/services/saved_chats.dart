import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import '../models/transcript.dart';
import 'outbox.dart';

/// A message not sent yet, as it's kept. One of a version that gave them no [id] has none.
typedef KeptMessage = ({String text, bool queued, String? id, bool tried, DateTime at});

/// The end of a transcript as [ChatFeed] read it: whose it is, its session, the lines from [first] to [last], and the last
/// one's checksum, which is what a later read goes on from.
typedef SavedChat = ({TranscriptFormat format, String session, int first, int last, String sum, List<String> lines});

/// What the phone keeps to be read without a connection: each chat's latest part, and each machine's agents.
///
/// A folder per machine in the app's private storage (never in a backup), with `agents.json` and a `.chat`
/// per terminal: a line of JSON saying what it is, then the transcript's lines. A terminal with messages not
/// sent yet has them in a `.queue`. Written one at a time, to a
/// file beside it that then takes its place, so one cut short leaves the one before.
class SavedChats {
  SavedChats(this.dir);
  final Directory dir;

  static const maxChats = 30;
  static const maxChars = 1000000;
  static const maxAttachmentBytes = 50 * 1024 * 1024;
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
  final _writingBytes = <String, Uint8List>{};
  Future<void> _io = Future.value();

  /// Once everything asked for so far is on disk.
  Future<void> get done => _io;

  String _machineDir(String m) => '${dir.path}/${Uri.encodeComponent(m)}';
  String _chat(String m, String pane) => '${_machineDir(m)}/${Uri.encodeComponent(pane)}.chat';

  String _queue(String m, String pane) => '${_machineDir(m)}/${Uri.encodeComponent(pane)}.queue';

  /// What's still to be uploaded is the only copy there is: it's kept apart, and no clearing nor trimming takes it.
  String _attachmentPath(String m, String remotePath) =>
      '${_machineDir(m)}/${Outbox.isRef(remotePath) ? 'outbox' : 'files'}/${hash(remotePath)}';

  /// 64-bit FNV-1a hex hash mapping any remote path to a safe filename.
  static String hash(String s) {
    var h = 0xcbf29ce484222325;
    for (final b in utf8.encode(s)) {
      h ^= b;
      h = (h * 0x100000001b3) & 0x7fffffffffffffff;
    }
    return h.toRadixString(16).padLeft(16, '0');
  }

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

  /// Keeps the messages of [pane]'s chat that aren't sent yet, queued or not known to have arrived.
  void savePending(String m, String pane, List<KeptMessage> messages) {
    final path = _queue(m, pane);
    if (messages.isEmpty) return _delete(path);
    _write(path, jsonEncode([
      for (final p in messages)
        {'text': p.text, 'queued': p.queued, 'id': p.id, 'tried': p.tried, 'at': p.at.millisecondsSinceEpoch}
    ]));
  }

  /// [m]'s messages not sent yet, by terminal.
  Map<String, List<KeptMessage>> pending(String m) {
    final out = <String, List<KeptMessage>>{};
    try {
      final d = Directory(_machineDir(m));
      if (!d.existsSync()) return out;
      for (final f in d.listSync()) {
        if (!f.path.endsWith('.queue')) continue;
        try {
          final list = jsonDecode(_read(f.path) ?? '[]') as List;
          final pane = Uri.decodeComponent(f.uri.pathSegments.last.replaceFirst(RegExp(r'\.queue$'), ''));
          out[pane] = [
            for (final p in list)
              (
                text: p['text'] as String,
                queued: p['queued'] == true,
                id: p['id'] as String?,
                tried: p['tried'] == true,
                at: DateTime.fromMillisecondsSinceEpoch(p['at'] as int? ?? 0),
              )
          ];
        } catch (e) {
          debugPrint('Reading ${f.path} failed: $e');
        }
      }
    } catch (e) {
      debugPrint('Reading the messages of $m failed: $e');
    }
    return out;
  }

  /// Lets go of [m]'s chats, and messages, whose terminals aren't in [panes] any more.
  void keepOnly(String m, Set<String> panes) {
    final keep = {for (final p in panes) ...[_chat(m, p), _queue(m, p)]};
    bool gone(String path) => (path.endsWith('.chat') || path.endsWith('.queue')) && !keep.contains(path);
    _writing.removeWhere((path, _) => path.startsWith('${_machineDir(m)}/') && gone(path));
    _run(() async {
      final d = Directory(_machineDir(m));
      if (!await d.exists()) return;
      await for (final f in d.list()) {
        if (gone(f.path) && !_writing.containsKey(f.path)) await f.delete();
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

  /// Reads a cached attachment for [remotePath] on [m], or null when not cached.
  Uint8List? attachment(String m, String remotePath) {
    final path = _attachmentPath(m, remotePath);
    if (_writingBytes[path] case final bytes?) return bytes;
    try {
      final f = File(path);
      return f.existsSync() ? f.readAsBytesSync() : null;
    } catch (e) {
      debugPrint('Reading attachment $path failed: $e');
      return null;
    }
  }

  /// Stores [bytes] for [remotePath] on [m] atomically, trimming old files past [maxAttachmentBytes].
  void saveAttachment(String m, String remotePath, Uint8List bytes) {
    final path = _attachmentPath(m, remotePath);
    _writingBytes[path] = bytes;
    _run(() async {
      if (!identical(_writingBytes[path], bytes)) return;
      try {
        await Directory(path.substring(0, path.lastIndexOf('/'))).create(recursive: true);
        final part = await File('$path.part').writeAsBytes(bytes, flush: true);
        await part.rename(path);
      } finally {
        if (identical(_writingBytes[path], bytes)) _writingBytes.remove(path);
      }
    });
    _run(_trimAttachments);
  }

  void deleteAttachment(String m, String remotePath) {
    final path = _attachmentPath(m, remotePath);
    _writingBytes.remove(path);
    _run(() async {
      final f = File(path);
      if (!_writingBytes.containsKey(path) && await f.exists()) await f.delete();
    });
  }

  /// Lets go of [m]'s files to upload that no message waits for, as of one dismissed: all but [refs].
  void keepOutbox(String m, Iterable<String> refs) {
    final keep = {for (final r in refs) _attachmentPath(m, r)};
    _run(() async {
      final d = Directory('${_machineDir(m)}/outbox');
      if (!await d.exists()) return;
      await for (final f in d.list()) {
        if (f is File && !keep.contains(f.path) && !_writingBytes.containsKey(f.path)) await f.delete();
      }
    });
  }

  /// Lets go of the cached attachments read longest ago when total size exceeds [maxAttachmentBytes].
  Future<void> _trimAttachments() async {
    if (!await dir.exists()) return;
    final files = <(File, FileStat)>[];
    var total = 0;
    await for (final mDir in dir.list()) {
      if (mDir is! Directory) continue;
      final fDir = Directory('${mDir.path}/files');
      if (!await fDir.exists()) continue;
      await for (final f in fDir.list()) {
        if (f is! File || f.path.endsWith('.part') || _writingBytes.containsKey(f.path)) continue;
        final stat = await f.stat();
        if (stat.size >= 0) {
          files.add((f, stat));
          total += stat.size;
        }
      }
    }
    if (total <= maxAttachmentBytes) return;
    files.sort((a, b) => a.$2.modified.compareTo(b.$2.modified));
    for (final (f, stat) in files) {
      if (total <= maxAttachmentBytes) break;
      await f.delete();
      total -= stat.size;
    }
  }

  /// Forgets everything of [m]'s.
  void deleteMachine(String m) => _deleteAll(Directory(_machineDir(m)));

  /// Forgets everything.
  Future<void> clear() {
    _deleteAll(dir, outbox: false);
    return _io;
  }

  void _deleteAll(Directory d, {bool outbox = true}) {
    bool spared(String path) => !outbox && path.contains('/outbox/');
    _writing.removeWhere((path, _) => path.startsWith('${d.path}/'));
    _writingBytes.removeWhere((path, _) => path.startsWith('${d.path}/') && !spared(path));
    _run(() async {
      if (!await d.exists()) return;
      await for (final f in d.list(recursive: true)) {
        if (f is File && !spared(f.path) && !_writing.containsKey(f.path) && !_writingBytes.containsKey(f.path)) await f.delete();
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
