import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';
import 'package:pinenacl/ed25519.dart' as ed25519;

/// herdr-core's API failed: its `data.kind` (`not_found`, `unavailable`…) and message.
class HcError implements Exception {
  HcError(this.kind, this.message);
  final String kind, message;
  @override
  String toString() => message;
}

/// This phone's SSH key: made once, kept in prefs as OpenSSH PEM.
class PhoneKey {
  PhoneKey._(this.pair, this.publicLine);
  final SSHKeyPair pair;

  /// For the machine's `~/.ssh/authorized_keys`.
  final String publicLine;

  static PhoneKey fromPem(String pem) {
    final pair = SSHKeyPair.fromPem(pem).single;
    return PhoneKey._(pair, 'ssh-ed25519 ${base64.encode(pair.toPublicKey().encode())} herdr-mobile');
  }

  static String generatePem() {
    final key = ed25519.SigningKey.generate();
    return OpenSSHEd25519KeyPair(key.verifyKey.asTypedList, key.asTypedList, 'herdr-mobile').toPem();
  }
}

/// One SSH connection to a machine's herdr-core (`herdr-core connect`, as herdr-core dials its own
/// machines), in framed mode: JSON-RPC on channel 0, and an event or terminal stream on each other.
/// Every frame is `[channel u32 LE][kind u8][len u32 LE][payload]` (herdr-core `schema/README.md`).
class HcLink {
  /// Speaks over [output] (what the core writes) and [write] (to it); [close] ends the transport.
  HcLink(Stream<Uint8List> output, this._write, this._close, {Stream<Uint8List>? errors, SSHClient? ssh})
      : _ssh = ssh {
    final err = StringBuffer();
    errors?.listen((b) => err.write(utf8.decode(b, allowMalformed: true)));
    output.listen(_read, onDone: () => _drop(err.toString().trim()), onError: (e) => _drop('$e'));
  }

  /// herdr-core's own line for reaching itself over SSH: it may not be on a non-login shell's PATH.
  static const _line = "sh -c 'p=\$(command -v herdr-core) || p=\$HOME/.local/bin/herdr-core; "
      "[ -x \"\$p\" ] || { echo \"herdr-core is not installed here\" >&2; exit 127; }; exec \"\$p\" connect'";

  static const data = 0, credit = 1, close = 2, resize = 3;

  final void Function(Uint8List) _write;
  final void Function() _close;
  final SSHClient? _ssh;
  final _calls = <int, Completer<dynamic>>{};
  final _streams = <int, void Function(int kind, Uint8List payload)>{};
  final _early = <int, List<(int, Uint8List)>>{};
  final _gone = <int>{};
  var _id = 0;
  final _buf = BytesBuilder(copy: false);
  final _done = Completer<String?>();

  /// The core's name for itself, from `hello`.
  late final String coreName;

  /// Completes when the link drops, with why when known.
  Future<String?> get done => _done.future;

  /// Dials [target] (`user@host` or `user@host:port`), checks its host key with [verifyHostKey] (a
  /// hex fingerprint), logs in with [key] (or none, as Tailscale SSH takes), and says hello. [onBanner] gets
  /// what the server says while logging in: Tailscale SSH's check mode holds the login there until the
  /// link it sends is approved in a browser.
  static Future<HcLink> open(String target, PhoneKey? key, FutureOr<bool> Function(String fingerprint) verifyHostKey,
      {void Function(String text)? onBanner}) async {
    final at = target.lastIndexOf('@');
    final hostPort = target.substring(at + 1);
    final colon = hostPort.lastIndexOf(':');
    final host = colon > 0 ? hostPort.substring(0, colon) : hostPort;
    final port = colon > 0 ? int.tryParse(hostPort.substring(colon + 1)) ?? 22 : 22;
    final socket = await SSHSocket.connect(host, port, timeout: const Duration(seconds: 10));
    final ssh = SSHClient(
      socket,
      username: at > 0 ? target.substring(0, at) : '',
      identities: key == null ? null : [key.pair],
      onVerifyHostKey: (_, fp) => verifyHostKey(fp.map((b) => b.toRadixString(16).padLeft(2, '0')).join(':')),
      keepAliveInterval: const Duration(seconds: 20),
      onUserauthBanner: onBanner,
    );
    final SSHSession session;
    try {
      session = await ssh.execute(_line);
    } catch (_) {
      ssh.close();
      rethrow;
    }
    final link = HcLink(session.stdout, session.write, () {
      session.close();
      ssh.close();
    }, errors: session.stderr, ssh: ssh);
    ssh.done.then((_) => link._drop(null), onError: (e) => link._drop('$e'));
    try {
      await link.hello();
    } catch (_) {
      link.dispose();
      rethrow;
    }
    return link;
  }

  /// This computer's own herdr-core (`herdr-core connect`, no SSH), for the target `local` on Linux.
  static Future<HcLink> local() async {
    final home = Platform.environment['HOME'] ?? '';
    Process? started;
    for (final exe in ['herdr-core', '$home/.local/bin/herdr-core']) {
      try {
        started = await Process.start(exe, ['connect']);
        break;
      } on ProcessException {
        continue;
      }
    }
    final p = started ?? (throw HcError('unavailable', 'herdr-core is not installed here'));
    final link = HcLink(p.stdout.map(Uint8List.fromList), p.stdin.add, p.kill, errors: p.stderr.map(Uint8List.fromList));
    p.exitCode.then((_) => link._drop(null));
    try {
      await link.hello();
    } catch (_) {
      link.dispose();
      rethrow;
    }
    return link;
  }

  /// Plain mode until hello's reply, which switches the connection to framed.
  Future<void> hello() async {
    _calls[0] = Completer();
    _write(utf8.encode('${jsonEncode({
          'jsonrpc': '2.0',
          'id': 0,
          'method': 'hello',
          'params': {'generation': 1, 'framed': true},
        })}\n'));
    final hello = await _calls[0]!.future.timeout(const Duration(seconds: 15));
    coreName = hello['core']?['name'] ?? '';
  }

  bool _framed = false;

  // Bytes the next frame needs before it's worth reading again: a big one (a first paint with its history)
  // comes in many chunks, and taking the buffer for each would copy it over and over.
  var _need = 0;

  void _read(Uint8List bytes) {
    _buf.add(bytes);
    if (_buf.length < _need) return;
    _need = 0;
    var all = _buf.takeBytes();
    var at = 0;
    if (!_framed) {
      final nl = all.indexOf(10);
      if (nl < 0) return _buf.add(all);
      _framed = true;
      _message(utf8.decode(all.sublist(0, nl)));
      at = nl + 1;
    }
    while (all.length - at >= 9) {
      final head = ByteData.sublistView(all, at, at + 9);
      final len = head.getUint32(5, Endian.little);
      if (all.length - at - 9 < len) {
        _need = 9 + len;
        break;
      }
      final channel = head.getUint32(0, Endian.little);
      final payload = Uint8List.sublistView(all, at + 9, at + 9 + len);
      at += 9 + len;
      if (channel == 0) {
        _message(utf8.decode(payload));
      } else {
        final kind = head.getUint8(4);
        final on = _streams[channel];
        // A stream's first frames can come with the reply that opens it, before anyone listens.
        // Frames still in flight for a stream already let go of are dropped.
        if (on != null) {
          on(kind, payload);
        } else if (!_gone.contains(channel)) {
          (_early[channel] ??= []).add((kind, Uint8List.fromList(payload)));
        }
      }
    }
    if (at < all.length) _buf.add(all.sublist(at));
  }

  void _message(String text) {
    final msg = jsonDecode(text);
    final c = _calls.remove(msg['id']);
    if (c == null) return;
    final e = msg['error'];
    e == null ? c.complete(msg['result']) : c.completeError(HcError('${e['data']?['kind'] ?? ''}', '${e['message']}'));
  }

  void _drop(String? why) {
    if (_done.isCompleted) return;
    _done.complete(why == null || why.isEmpty ? null : why);
    for (final c in _calls.values) {
      c.completeError(HcError('unavailable', why ?? 'Connection lost'));
    }
    _calls.clear();
    for (final s in _streams.values.toList()) {
      s(close, Uint8List(0));
    }
    _streams.clear();
  }

  void send(int channel, int kind, List<int> payload) {
    if (_done.isCompleted) return;
    final frame = Uint8List(9 + payload.length);
    ByteData.sublistView(frame, 0, 9)
      ..setUint32(0, channel, Endian.little)
      ..setUint8(4, kind)
      ..setUint32(5, payload.length, Endian.little);
    frame.setRange(9, frame.length, payload);
    _write(frame);
  }

  /// One API call ([herdr-core's methods](https://github.com/herdrdev/herdr-core/blob/master/schema/hc.openrpc.json)).
  Future<dynamic> call(String method, [Map<String, dynamic> params = const {}]) {
    if (_done.isCompleted) return Future.error(HcError('unavailable', 'Not connected'));
    final id = ++_id;
    final c = _calls[id] = Completer();
    send(0, data, utf8.encode(jsonEncode({'jsonrpc': '2.0', 'id': id, 'method': method, 'params': params})));
    return c.future;
  }

  /// Takes [channel]'s frames (its DATA, RESIZE and CLOSE) until it closes.
  void listen(int channel, void Function(int kind, Uint8List payload) onFrame) {
    _streams[channel] = onFrame;
    for (final (kind, payload) in _early.remove(channel) ?? const <(int, Uint8List)>[]) {
      onFrame(kind, payload);
    }
  }

  void forget(int channel) {
    _gone.add(channel);
    _streams.remove(channel);
    _early.remove(channel);
  }

  /// `events.subscribe`: its reply (`seq`, `terminals`), then each notification (`event`, `heartbeat`,
  /// `missed`) to [onNotification], as JSON lines on a channel of its own, with credit.
  Future<Map> subscribe(void Function(Map notification) onNotification) async {
    final res = await call('events.subscribe') as Map;
    final channel = res['channel'] as int;
    var partial = '';
    // A character can be split across frames: decode the stream, not each frame.
    final text = StringBuffer();
    final decoder = const Utf8Decoder(allowMalformed: true).startChunkedConversion(StringConversionSink.fromStringSink(text));
    listen(channel, (kind, payload) {
      if (kind != data) return;
      decoder.add(payload);
      final lines = (partial + text.toString()).split('\n');
      text.clear();
      partial = lines.removeLast();
      for (final line in lines) {
        if (line.isNotEmpty) onNotification(jsonDecode(line));
      }
      send(channel, credit, (ByteData(4)..setUint32(0, payload.length, Endian.little)).buffer.asUint8List());
    });
    return res;
  }

  /// Returns the byte size of [remotePath] over SFTP, or null when this link has no SSH client or stat fails.
  Future<int?> statSftp(String remotePath) async {
    final ssh = _ssh;
    if (ssh == null) return null;
    SftpClient? sftp;
    try {
      sftp = await ssh.sftp();
      final attrs = await sftp.stat(remotePath);
      return attrs.size ?? 0;
    } catch (_) {
      return null;
    } finally {
      await sftp?.close();
    }
  }

  /// Streams [remotePath] over SFTP into [destination] (left open for the caller to close).
  /// Returns false when this link has no SSH client (e.g. a local or unit-test link).
  Future<bool> downloadSftp(
    String remotePath,
    StreamSink<List<int>> destination, {
    void Function(int bytesRead, int? totalBytes)? onProgress,
  }) async {
    final ssh = _ssh;
    if (ssh == null) return false;
    final sftp = await ssh.sftp();
    try {
      final file = await sftp.open(remotePath, mode: SftpFileOpenMode.read);
      try {
        final total = (await file.stat()).size;
        await file.downloadTo(
          destination,
          length: total,
          onProgress: onProgress == null ? null : (n) => onProgress(n, total),
        );
      } finally {
        await file.close();
      }
      return true;
    } finally {
      await sftp.close();
    }
  }

  void dispose() {
    _drop(null);
    _close();
  }
}
