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

/// A socket that counts what arrives on it, whichever channel it's for: a slow connection busy with a download
/// answers nothing else for a while, but it isn't a dead one.
class _CountingSocket implements SSHSocket {
  _CountingSocket(this._socket);
  final SSHSocket _socket;
  int heard = 0;

  @override
  late final Stream<Uint8List> stream = _socket.stream.map((b) {
    heard++;
    return b;
  });
  @override
  StreamSink<List<int>> get sink => _socket.sink;
  @override
  Future<void> get done => _socket.done;
  @override
  Future<void> close() => _socket.close();
  @override
  void destroy() => _socket.destroy();
  @override
  Future<void> flush() => _socket.flush();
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
  /// Shell that sets `$p` to the machine's herdr-core, which may not be on the PATH.
  static const find = "p=\$(command -v herdr-core) || p=\$HOME/.local/bin/herdr-core; "
      "[ -x \"\$p\" ] || { echo \"herdr-core is not installed here\" >&2; exit 127; }; ";
  static const _line = "sh -c '${find}exec \"\$p\" connect'";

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

  /// The API methods this core advertised in `hello`.
  Set<String> methods = const {};

  /// Completes when the link drops, with why when known.
  Future<String?> get done => _done.future;

  /// dartssh2's ciphers, the quickest in its plain Dart first: its own order starts with AES-GCM, some 15
  /// times slower than ChaCha20 (0.6 MB/s on a Raspberry Pi 5), and all of it runs on the app's main thread.
  static const _algorithms = SSHAlgorithms(cipher: [
    SSHCipherType.chacha20poly1305,
    SSHCipherType.aes128ctr,
    SSHCipherType.aes256ctr,
    SSHCipherType.aes128gcm,
    SSHCipherType.aes256gcm,
  ]);

  /// Reads asked for at once in a download, 64 KB each. They arrive together and are decrypted in one go,
  /// so dartssh2's 128 (8 MB) froze the app for seconds at a time, which Android takes for a hang.
  static const _reads = 8;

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
    final socket = _CountingSocket(await SSHSocket.connect(host, port, timeout: const Duration(seconds: 20)));
    final ssh = SSHClient(
      socket,
      username: at > 0 ? target.substring(0, at) : '',
      identities: key == null ? null : [key.pair],
      onVerifyHostKey: (_, fp) => verifyHostKey(fp.map((b) => b.toRadixString(16).padLeft(2, '0')).join(':')),
      algorithms: _algorithms,
      keepAliveInterval: null, // each link's own: [_keepAlive], or [QuietLink]'s much rarer one
      onUserauthBanner: onBanner,
    );
    _sockets[ssh] = socket;
    try {
      return await _core(ssh);
    } catch (_) {
      ssh.close();
      rethrow;
    }
  }

  /// The socket under each login, which every link over it shares.
  static final _sockets = Expando<_CountingSocket>();

  int _arrived = 0;
  int get _bytesSeen => _arrived + (_ssh == null ? 0 : _sockets[_ssh]?.heard ?? 0);

  /// [answer], given up on (with a [TimeoutException]) only once nothing at all has come for [silence]: on a slow
  /// connection an answer can take long, queued behind a large one.
  Future<T> patiently<T>(Future<T> answer, Duration silence) async {
    while (true) {
      final before = _bytesSeen;
      try {
        return await answer.timeout(silence);
      } on TimeoutException {
        if (_bytesSeen == before) rethrow;
      }
    }
  }

  /// A herdr-core session over [ssh], which can carry several.
  static Future<HcLink> _core(SSHClient ssh) async {
    final session = await ssh.execute(_line);
    final link = HcLink(session.stdout, session.write, session.close, errors: session.stderr, ssh: ssh);
    ssh.done.then((_) => link._drop(null), onError: (e) => link._drop('$e'));
    try {
      await link.hello();
    } catch (_) {
      link._end();
      rethrow;
    }
    link._keepAlive();
    return link;
  }

  Timer? _ping;

  void _keepAlive() {
    var pinging = false;
    _ping = Timer.periodic(const Duration(seconds: 20), (_) async {
      if (pinging) return;
      pinging = true;
      try {
        await check();
      } finally {
        pinging = false;
      }
    });
  }

  /// Asks whether the connection still stands, and lets go of it when nothing comes in [timeout]: a computer
  /// that lost its power, or a network that's gone, says nothing, and TCP takes many minutes to give up.
  Future<void> check({Duration timeout = const Duration(seconds: 30)}) async {
    try {
      if (_ssh case final ssh?) await patiently(ssh.ping(), timeout);
    } catch (_) {
      dispose();
    }
  }

  /// Whether this is a [QuietLink].
  bool get quiet => false;

  /// The other kind of link over the same SSH login: a [QuietLink] from a full one, a full one from a
  /// [QuietLink]. Null where there's no SSH (this computer's own core), which has no radio to spare.
  Future<HcLink?> other() async {
    final ssh = _ssh;
    if (ssh == null) return null;
    return QuietLink(() async {
      final s = await ssh.execute(QuietLink.command);
      return (s.stdout, s.close);
    }, () => _core(ssh), ssh: ssh);
  }

  var _retired = false;

  /// Lets go of this link but not of the SSH login under it, once its calls have been answered.
  void retire() {
    _retired = true;
    if (_calls.isEmpty) _end();
  }

  void _end() {
    _drop(null);
    _close();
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
    p.stdin.done.ignore(); // what's written as it ends goes nowhere, and its end is heard below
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
    final hello = await patiently(_calls[0]!.future, const Duration(seconds: 20));
    coreName = hello['core']?['name'] ?? '';
    final m = hello['methods'];
    if (m is List) methods = {for (final x in m) '$x'};
  }

  bool _framed = false;

  // Bytes the next frame needs before it's worth reading again: a big one (a first paint with its history)
  // comes in many chunks, and taking the buffer for each would copy it over and over.
  var _need = 0;

  void _read(Uint8List bytes) {
    _arrived++;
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
    if (_retired && _calls.isEmpty) scheduleMicrotask(retire);
    if (c == null) return;
    final e = msg['error'];
    e == null ? c.complete(msg['result']) : c.completeError(HcError('${e['data']?['kind'] ?? ''}', '${e['message']}'));
  }

  void _drop(String? why) {
    if (_done.isCompleted) return;
    _ping?.cancel();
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
    Future<void>? cancel,
  }) async {
    final ssh = _ssh;
    if (ssh == null) return false;
    final sftp = await ssh.sftp();
    var finished = false;
    try {
      final file = await sftp.open(remotePath, mode: SftpFileOpenMode.read);
      cancel?.then((_) {
        if (!finished) {
          file.close().ignore();
          sftp.close().ignore();
        }
      });
      try {
        final total = (await file.stat()).size;
        await file.downloadTo(
          destination,
          length: total,
          maxPendingRequests: _reads,
          onProgress: onProgress == null ? null : (n) => onProgress(n, total),
        );
      } finally {
        finished = true;
        await file.close();
      }
      return true;
    } finally {
      finished = true;
      await sftp.close();
    }
  }

  /// Reads [remotePath] over SFTP into memory, returning null when the file exceeds [maxBytes] or this link has no SSH client.
  Future<Uint8List?> readSftpBytes(String remotePath, {int maxBytes = 8 * 1024 * 1024}) async {
    final ssh = _ssh;
    if (ssh == null) return null;
    final sftp = await ssh.sftp();
    try {
      final file = await sftp.open(remotePath, mode: SftpFileOpenMode.read);
      try {
        final total = (await file.stat()).size;
        if (total != null && total > maxBytes) return null;
        final builder = BytesBuilder(copy: false);
        await for (final chunk in file.read()) {
          if (builder.length + chunk.length > maxBytes) return null;
          builder.add(chunk);
        }
        return builder.takeBytes();
      } finally {
        await file.close();
      }
    } finally {
      await sftp.close();
    }
  }

  void dispose() {
    _end();
    _ssh?.close();
  }
}

/// What a machine's link becomes out of sight with alerts on, so the phone's radio (and Tailscale's, which
/// keeps pinging a peer that was just heard from) can sleep. Instead of herdr-core's whole event stream, with
/// its heartbeat every 15 s, it hears `herdr-core events` through a filter that runs on the machine. A call
/// still works: it opens a herdr-core session for itself over the same SSH login, closed soon after.
class QuietLink extends HcLink {
  QuietLink(this._watch, this._openCore, {super.ssh}) : super(StreamController<Uint8List>().stream, (_) {}, () {}) {
    _ssh?.done.then((_) => _drop(null), onError: (e) => _drop('$e'));
    done.then((_) {
      _check?.cancel();
      _idle?.cancel();
      _stop?.call();
      _side?.then((l) => l.retire()).ignore();
    });
  }

  /// Passes on at once what an alert or a queued message waits for: the terminals, turns, labels, a status
  /// whose state changed, terminals coming and going, and whatever it doesn't know. Titles, the foreground
  /// program, the app's layout and a status that only says more of the same state wait for the next of those
  /// (or for 40 of them), in order; sizes are dropped. One heartbeat in 16 passes, every 4 minutes, which
  /// also ends this once nobody reads it. Plain sh, with no single quotes: it goes inside them.
  static const filter = r'n=0 g=0 c=0 h= last= key=; nl=$(printf "\nx"); nl=${nl%x}; while IFS= read -r l; do case $l in '
      r'*"\"method\":\"heartbeat\""*) n=$((n+1)); [ $((n%16)) = 0 ] || continue;; '
      r'*"\"method\":\"missed\""*) g=$((g+1));; '
      r'*"\"type\":\"size\"}}") continue;; '
      r'*"\"type\":\"title\"}}"|*"\"type\":\"foreground\"}}"|*"\"type\":\"doc\"}}"|*"\"type\":\"status\"}}") '
      r't=${l##*\"terminal\":\"}; t=${t%%\"*}; k=${l##*\"type\":\"}$t; hold=1; '
      r'case $l in *"\"type\":\"status\"}}") '
      r's=${l##*\"state\":\"}; s=${s%%\"*}; v=$t; '
      r'while :; do case $v in *[!a-zA-Z0-9_]*) v=${v%%[!a-zA-Z0-9_]*}_${v#*[!a-zA-Z0-9_]};; *) break;; esac; done; '
      r'eval "o=\${s${g}_$v-}"; [ "$o" = "$s" ] || { hold=; eval "s${g}_$v=\$s"; };; esac; '
      r'if [ "$hold" ]; then '
      r'if [ "$k" != "$key" ]; then h=$h$last c=$((c+1)); fi; last=$l$nl key=$k; '
      r'[ $c -ge 40 ] || continue; printf %s "$h$last"; h= last= key= c=0; continue; fi;; '
      r'esac; printf "%s\n" "$h$last$l"; h= last= key= c=0; done';

  static const command = "sh -c '${HcLink.find}\"\$p\" events --json | { $filter; }'";

  final Future<(Stream<Uint8List>, void Function())> Function() _watch;
  final Future<HcLink> Function() _openCore;
  void Function()? _stop;
  Timer? _check, _idle;
  Future<HcLink>? _side;
  var _busy = 0;

  @override
  bool get quiet => true;

  @override
  Future<HcLink?> other() => _openCore();

  @override
  Future<Map> subscribe(void Function(Map notification) onNotification) async {
    final first = Completer<Map>();
    final (out, stop) = await _watch();
    _stop = stop;
    if (_done.isCompleted) stop();
    out.cast<List<int>>().transform(const Utf8Decoder(allowMalformed: true)).transform(const LineSplitter()).listen((line) {
      _heard();
      final msg = jsonDecode(line) as Map;
      first.isCompleted ? onNotification(msg) : first.complete(msg);
    }, onDone: () => _drop(null), onError: (e) => _drop('$e'));
    done.then((why) {
      if (!first.isCompleted) first.completeError(HcError('unavailable', why ?? 'Connection lost'));
    });
    return first.future;
  }

  /// Nothing for two heartbeats: ask whether the connection still stands, and let go of it if not.
  void _heard() {
    _check?.cancel();
    if (_done.isCompleted) return;
    _check = Timer(const Duration(minutes: 9), check);
  }

  @override
  Future<void> check({Duration timeout = const Duration(seconds: 30)}) async {
    await super.check(timeout: timeout);
    _heard();
  }

  @override
  Future<dynamic> call(String method, [Map<String, dynamic> params = const {}]) async {
    if (_done.isCompleted) throw HcError('unavailable', 'Not connected');
    _idle?.cancel();
    _busy++;
    final opening = _side ??= _openCore();
    try {
      final side = await opening;
      side.done.then((_) {
        if (_side == opening) _side = null;
      });
      return await side.call(method, params);
    } catch (_) {
      // One that didn't open is no use to the next call.
      opening.then((_) {}, onError: (_) {
        if (_side == opening) _side = null;
      });
      rethrow;
    } finally {
      if (--_busy == 0 && !_done.isCompleted) {
        _idle = Timer(const Duration(seconds: 10), () {
          _side?.then((l) => l.retire()).ignore();
          _side = null;
        });
      }
    }
  }

  @override
  void retire() => _drop(null);
}
