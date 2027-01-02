import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'package:material_color_utilities/material_color_utilities.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../l10n/l10n.dart';
import '../models/model_switch.dart';
import 'attached_image.dart';
import '../models/delivery.dart';
import '../models/session.dart';
import '../ui/widgets/agent_avatar.dart';
import '../models/transcript.dart';
import 'chat_feed.dart';
import 'file_skill.dart';
import 'harness_models.dart';
import 'hc.dart';
import 'outbox.dart';

export '../models/delivery.dart';
import 'saved_chats.dart';

/// What the volume keys do on the terminal screen; [volume] leaves them to the system.
enum VolumeKeys { fontSize, arrows, volume }

/// What Enter does in the message box; [newline] inserts a new line (Ctrl+Enter sends),
/// [send] sends the message (Shift+Enter inserts a new line).
enum EnterBehavior { newline, send }

/// What New last started: the machine, the space there and the agent's key (empty for a terminal).
typedef LastNew = ({String machine, String space, String agent});

/// One machine's state: for a machine the phone dials ([HerdrClientService.parentOf] null), its herdr-core
/// link; for one that core reaches, the root's link carries it. Its terminals and layout make [raw].
class _Conn {
  /// The SSH link to this machine's herdr-core, once connected; roots only.
  HcLink? link;
  bool dialing = false;

  /// The connect attempt in flight; any other that completes is stale and let go.
  Object? attempt;
  Timer? retry;

  /// The event stream listened to: what any other still says is old news ([HerdrClientService._listen]).
  Object? feed;

  /// Its link is being changed for the other kind ([HerdrClientService._retune]), or can't be made quiet.
  bool retuning = false, noQuiet = false;

  /// Failed attempts in a row, which space the retries out.
  int fails = 0;
  bool connected = false;

  /// What herdr-core and the layout make, and what's shown of it: the same, less anything closed but still undoable.
  SessionSnapshot? raw;
  SessionSnapshot? snapshot;
  String? selectedPaneId;

  /// Why the machine has nothing to show while its link is up (its line from the root is down).
  String? error;

  /// Why the last attempt to connect failed, in words the user can act on, until one succeeds.
  String? failure;

  /// True when [failure] is a changed SSH host key error.
  bool hostKeyError = false;

  /// The link Tailscale SSH sent to approve this phone (its check mode), while it holds the login for it.
  String? approve;

  /// The highest `turn` seen per terminal, so going back and forth never alerts twice.
  final completions = <String, int>{};

  /// When each terminal last woke from hibernation, so its startup status/turn doesn't alert.
  final wokeAt = <String, DateTime>{};

  /// When the user last tapped Stop on each terminal, so the aborted turn doesn't alert as finished.
  final stoppedAt = <String, DateTime>{};

  /// Its live terminals by local address (`t7`), as herdr-core's records, and the Herdr app's layout
  /// (its `herdr-app` document: spaces, tabs, panes), null without the app.
  final terminals = <String, Map>{};
  Map? layout;

  /// Its terminals and layout are those the phone kept, not yet replaced by the machine's own; and when what
  /// the machine says was last kept.
  bool restored = false;
  DateTime? keptAt;

  /// Subscription usage by agent (`claude`, `opencode`…) as herdr-usage reads it on this machine (its program,
  /// else its mod's entries in the Herdr app's `shared.json`); roots only, the same account everywhere.
  Map usage = const {};

  /// Cached Claude JSONL titles for hibernated sessions missing `hibernate.title`.
  final hibernateTitles = <String, String?>{};

  /// Addresses whose stale `hibernate.*` labels are currently being cleared.
  final clearingHibernate = <String>{};

  /// The accounts whose usage is being read now: `agy` can take two minutes.
  final reading = <String>{};

  /// The agents a new tab can start, by machine there (`""` for this one, else its name): those the Herdr
  /// app's `new-menu` mod last found (`shared.json`), else those herdr-usage finds; roots only.
  Map known = const {};

  /// Each space's folder's checkout, by folder (null: not in git, or git couldn't be asked), and the
  /// folders being asked about now.
  final git = <String, GitInfo?>{};
  final asking = <String>{};

  /// Each space's project icon, by root folder (null: none found), and the folders being asked now.
  final icons = <String, Uint8List?>{};
  final askingIcons = <String>{};

  /// Each Antigravity pane's conversation title from `conversation_summaries.db`, by local address,
  /// the `(pid, turn)` it was last queried for, and the addresses currently being queried.
  final agyTitles = <String, String?>{};
  final agyTitleKey = <String, (int, int)>{};
  final askingAgyTitles = <String>{};
}

/// Every saved machine keeps its own connection, so several can be connected at once; each can be
/// disconnected on its own. A machine is an SSH target (`user@host[:port]`) the phone dials, or
/// `<target>/m/<name>`, a machine that one's herdr-core has added (`hc machine ls`). The *active* machine
/// ([machine]) is just the one on screen: [snapshot], [selectedPaneId] and the requests below are its.
class HerdrClientService extends ChangeNotifier {
  String _machine = '';
  double _fontSize = defaultFontSize;
  Color? _seed;
  Color? _systemSeed;
  CorePalette? _systemPalette;
  Brightness? _brightness;
  Locale? _locale;
  List<String> _machines = [];
  Map<String, String> _names = {};

  /// The SSH target of each machine another machine's herdr-core reaches, as that core has it.
  Map<String, String> _targets = {};

  /// Each dialed host's key fingerprint, trusted on first use (pref `ssh_host_keys`, `target=fingerprint`).
  Map<String, String> _hostKeys = {};

  /// This phone's SSH key (pref `ssh_key`), made on first use.
  PhoneKey? _key;

  /// Machines the user disconnected; every other saved machine stays connected.
  Set<String> _off = {};
  bool _alerts = false;
  bool _alertBlocked = true;
  bool _alertFinished = true;
  bool _alertSound = true;
  bool _alertDesktop = true;

  /// Panes that never raise an alert, as `machine/pane_id`.
  Set<String> _muted = {};

  LastNew? _lastNew;

  /// Whether agents with a chat open in it, rather than in their terminal.
  bool _chatByDefault = true;

  ChatOptions _chatOptions = const ChatOptions();

  /// The agents switched to the other view, as `machine/pane_id`.
  Set<String> _otherView = {};


  VolumeKeys _volumeKeys = VolumeKeys.fontSize;
  bool _pinchZoom = true;
  bool _hideMessageTerminal = false;
  EnterBehavior _enterBehavior = EnterBehavior.newline;
  bool _started = false;

  /// Out of sight with alerts off for a while, the connections are closed until the app is back
  /// ([_sleepSoon]), so nothing dials in the background.
  bool _asleep = false;
  Timer? _sleep;

  /// Out of sight for a while with alerts on, every link is a [QuietLink] until the app is back.
  bool _quiet = false;

  /// Only a phone has a battery and radio to spare; a desktop window can also be seen without being resumed.
  @visibleForTesting
  bool quietOutOfSight = Platform.isAndroid;
  bool _disposed = false;
  final _conns = <String, _Conn>{};

  /// Files agents sent (via [deliverLabel]) or binary paths tapped in the terminal, oldest first.
  final _deliveries = <Delivery>[];
  final _downloads = <Delivery, Completer<void>>{};
  final _seenDeliveries = <String>{};

  /// Test hook overriding file downloads in [openDelivery].
  @visibleForTesting
  Future<void> Function(Delivery d, IOSink sink)? onDownload;

  /// HerdrApp.kt: the ongoing status notification, alerts, and taps on them.
  static const _android = MethodChannel('herdr/android');

  /// Only Android has a speech engine to hand.
  bool canSpeak = Platform.isAndroid;
  Set<String> _aloud = {};

  /// The chat (`machine/pane`) being read aloud, and those that wait for it to end.
  final speaking = ValueNotifier<String?>(null);
  final _toSay = <(String, String)>[];

  /// A message is being written, which reading aloud would talk over. Set by the terminal screen.
  bool Function()? isWriting;

  bool isReadAloud(String m, String paneId) => _aloud.contains('$m/$paneId');

  /// Reads each of [paneId]'s replies aloud as it ends its turn, or no more.
  void setReadAloud(String m, String paneId, bool on) {
    _aloud = on ? {..._aloud, '$m/$paneId'} : ({..._aloud}..remove('$m/$paneId'));
    SharedPreferences.getInstance().then((p) => p.setStringList('read_aloud_panes', _aloud.toList()));
    if (on && !_alerts) onError?.call('Replies are read only while the app is open: turn on alerts for the rest.');
    notifyListeners();
  }

  /// Reads [text] aloud now, instead of anything else.
  void speak(String m, String paneId, String text) {
    _toSay.clear();
    _speak('$m/$paneId', text);
  }

  void _speak(String key, String text) {
    speaking.value = key;
    _native('speak', {'key': key, 'text': text});
  }

  void stopSpeaking() {
    _toSay.clear();
    if (speaking.value == null) return;
    speaking.value = null;
    _native('stopSpeaking');
  }

  /// Reads aloud what the agent in [paneId] ended its turn with, or asks, once [items] are in; not if it has
  /// moved on meanwhile.
  Future<void> _readAloud(String m, String paneId, Future<List<ChatItem>?> items, int seq, {required bool asking}) async {
    _native('awake'); // the phone may sleep before there's something to say
    final read = await items;
    final agent = snapshotOf(m)?.agentOf(paneId);
    if (_disposed || agent == null || (agent.status == 'blocked') != asking) return;
    if (!asking && (agent.completionSeq ?? 0) != seq) return;
    if (!isReadAloud(m, paneId) || (isWriting?.call() ?? false)) return;
    final text = toSpeak(read ?? const [], asking: asking) ?? (asking ? '${chatAgentName(m, paneId)} needs you' : null);
    if (text == null) return;
    if (speaking.value == null) return _speak('$m/$paneId', text);
    _toSay.add(('$m/$paneId', text));
  }

  /// Called when an agent alert notification is tapped to reveal its terminal.
  void Function()? onOpenTerminal;
  bool openTerminalRequested = false;

  /// A file shared to the app from another (Android's Share), waiting for an open terminal to
  /// attach it to its message box (`TerminalScreen` takes it).
  AttachedFile? sharedFile;

  late final AppLifecycleListener _lifecycle;

  HerdrClientService() {
    _android.setMethodCallHandler((call) async {
      // The ongoing notification's Disconnect: every machine goes off, which also stops the service.
      if (call.method == 'network') return networkBack();
      if (call.method == 'retry') return _retryWaiting(tries: 1);
      if (call.method == 'disconnect') {
        _off = {..._machines};
        _machines.forEach(_close);
        _saveMachines();
        return notifyListeners();
      }
      if (call.method == 'speaking') {
        _toSay.clear();
        speaking.value = call.arguments['key'] as String?;
        return;
      }
      if (call.method == 'spoken') {
        // One already replaced or stopped says nothing here.
        if (call.arguments['key'] != speaking.value) return;
        speaking.value = null;
        if (call.arguments['error'] case final String error) {
          _toSay.clear();
          return onError?.call(error);
        }
        if (_toSay.isNotEmpty) {
          final (key, text) = _toSay.removeAt(0);
          _speak(key, text);
        }
        return;
      }
      if (call.method == 'reply') {
        return _reply(call.arguments['machine'], call.arguments['pane'], call.arguments['text']);
      }
      if (call.method == 'shared') {
        final file = _attached(call.arguments);
        if (file == null) return onError?.call('Could not read what was shared: only files can be attached.');
        sharedFile = file;
        notifyListeners(); // an open terminal takes it here
        if (sharedFile != null) onError?.call('Open an agent to attach the shared file.');
        return;
      }
      if (call.method != 'open') return;
      final String? m = call.arguments['machine'];
      final String? pane = call.arguments['pane'];
      final String? deliveryId = call.arguments['delivery'];
      if (m != null && m != machine && _machines.contains(m)) switchMachine(m);
      if (pane != null && pane.isNotEmpty) {
        if (m == machine || m == null) selectPane(pane);
        if (onOpenTerminal != null) {
          onOpenTerminal!();
        } else {
          openTerminalRequested = true;
        }
      }
      if (deliveryId != null && deliveryId.isNotEmpty) {
        final delivery = _deliveries.where((d) => d.id == deliveryId).firstOrNull;
        if (delivery != null) openDelivery(delivery);
      }
    });
    _native('ready');
    _loadSystemSeed();
    _android.invokeMethod<int>('sdk').then((v) => _sdk = v).ignore();
    // Back from sleep, a connect attempt made while the network was down may still be pending, or the
    // retry timer frozen or backed off; try again right away instead of waiting on either.
    _lifecycle = AppLifecycleListener(
      onResume: () {
        // A new activity on the engine this app keeps (HerdrApp's) starts with Flutter's dark status-bar
        // scrim, and SystemChrome never resends the style it sent last: send an empty one (Android skips
        // its nulls), so the next frame sends the app bar's again, its transparent bar and icon colours.
        SystemChrome.setSystemUIOverlayStyle(const SystemUiOverlayStyle());
        _sleep?.cancel();
        _asleep = false;
        setQuiet(false);
        _loadSystemSeed();
        _sendLabels(); // the phone's language may be another
        for (final m in _machines) {
          // One still dialing is left to finish (it times out): another would race it.
          if (!_off.contains(m) && (parentOf(m) == null || !_off.contains(parentOf(m)!)) && !isConnected(m) &&
              _conns[m]?.dialing != true) {
            _close(m);
          } else if (_conns[m]?.link case final link? when parentOf(m) == null) {
            // It may have died while nothing looked: say so soon, rather than show it as live.
            link.check(timeout: const Duration(seconds: 15)).ignore();
          }
        }
        discoverMachines();
        refreshGit(only: machine);
        _startDiscoveryTimer();
        final pane = selectedPaneId;
        if (pane != null && _watching(machine)) _markSeen(machine, pane);
        notifyListeners();
      },
      onPause: _sleepSoon,
      onHide: _sleepSoon,
    );
  }

  /// Out of sight: without alerts, nothing needs the connections, so a minute later (time to come back from
  /// a quick look elsewhere) they close, and [_sync] dials none until the app is back. With alerts, they stay,
  /// but quiet ([setQuiet]).
  void _sleepSoon() {
    _stopDiscoveryTimer();
    for (final m in _machines) {
      _keep(m, now: true);
    }
    _sleep?.cancel();
    _sleep = Timer(const Duration(minutes: 1), () {
      if (_disposed) return;
      if (_alerts) return setQuiet(quietOutOfSight);
      _asleep = true;
      for (final m in _machines) {
        if (parentOf(m) == null) _close(m);
        _conns[m]?.connected = false;
      }
      notifyListeners();
    });
  }

  @visibleForTesting
  void setQuiet(bool on) {
    _quiet = on;
    for (final m in _machines) {
      if (!on) _conns[m]?.noQuiet = false;
      _retune(m);
    }
  }

  /// Changes [m]'s link for a quiet one out of sight, or for a full one back in it, over the same SSH login.
  /// The new one starts with every terminal as it is then, so what happened during the change alerts too, and
  /// nothing the old one still says is heard, so nothing alerts twice.
  Future<void> _retune(String m) async {
    final c = _conns[m];
    if (c == null || c.retuning) return;
    c.retuning = true;
    try {
      while (!_disposed && c.connected && c.link != null && c.link!.quiet != _quiet && !(_quiet && c.noQuiet)) {
        final old = c.link!;
        HcLink? next;
        try {
          final opening = old.other();
          next = await opening.timeout(const Duration(seconds: 30), onTimeout: () {
            opening.then((l) => l?.retire()).ignore();
            throw TimeoutException('retune');
          });
          if (next == null) return;
          final link = next;
          final listening = c.link == old &&
              await _listen(m, c, link, notifyNew: true, ready: () {
                c.link = link;
                link.done.then((why) => _dropped(m, c, link, why));
              });
          if (!listening) {
            link.retire();
            continue;
          }
          old.retire();
          if (!link.quiet) {
            await _discover(m);
            await _fetchLayouts(m);
          }
        } catch (e) {
          debugPrint('Could not make $m ${_quiet ? 'quiet' : 'full'}: $e');
          if (c.link != old) continue;
          next?.retire();
          // A core whose events can't be followed so stays as it was; anything else dials again.
          try {
            if (old.quiet) rethrow;
            c.noQuiet = true;
            await _listen(m, c, old, notifyNew: true);
          } catch (_) {
            if (c.link != old) continue;
            _close(m);
            notifyListeners();
          }
          return;
        }
      }
    } finally {
      c.retuning = false;
    }
  }

  /// Follows [link]'s events in place of any other of [m]'s, from its terminals as they are now; [ready] runs
  /// just before those are shown. False when [m] was closed, or listened to elsewhere, meanwhile.
  Future<bool> _listen(String m, _Conn c, HcLink link, {bool notifyNew = false, void Function()? ready}) async {
    final feed = c.feed = Object();
    List<Map>? early = [];
    final first = await link.patiently(link.subscribe((n) {
      if (c.feed != feed) return;
      final waiting = early;
      waiting == null ? _onNotification(m, n) : waiting.add(n);
    }), const Duration(seconds: 20));
    if (c.feed != feed || _disposed) return false;
    ready?.call();
    _reset(m, first['terminals'], notifyNew: notifyNew);
    // What came with the terminals happened after them.
    final waiting = early;
    early = null;
    for (final n in waiting) {
      _onNotification(m, n);
    }
    return true;
  }

  /// Fails harmlessly off Android (e.g. in tests).
  void _native(String method, [Object? args]) => _android.invokeMethod(method, args).ignore();

  /// A QR code's text from Play services' scanner (Android only); null if cancelled. Throws when it can't scan.
  Future<String?> scanQr() => _android.invokeMethod<String>('scan');

  int? _sdk;

  /// Android 13+ confirms a copy itself, so the app shouldn't too.
  bool get systemShowsCopies => (_sdk ?? 0) >= 33;

  StreamSubscription<FileSystemEvent>? _themeSub;
  Color? _systemBackground;
  Color? _systemDarkBackground;
  Color? _systemDarkerBackground;
  Color? _systemLighterBackground;
  Color? _systemForeground;
  String? _systemMode;

  /// Reread on every resume, since the wallpaper may have changed.
  void _loadSystemSeed() {
    if (Platform.isAndroid) {
      _android.invokeMethod<List<Object?>>('systemPalette').then((l) {
        final p = l == null ? null : CorePalette.fromList(l.cast<int>());
        if (p?.primary.get(40) == _systemPalette?.primary.get(40) && p?.neutral.get(10) == _systemPalette?.neutral.get(10)) return;
        _systemPalette = p;
        notifyListeners();
      }).ignore();
      _android.invokeMethod<int>('systemColor').then((c) {
        final seed = c == null ? null : Color(c);
        if (seed == _systemSeed) return;
        _systemSeed = seed;
        notifyListeners();
      }).ignore();
    } else if (Platform.isLinux) {
      _loadLinuxSystemSeed();
    }
  }

  void _loadLinuxSystemSeed() {
    try {
      final home = Platform.environment['HOME'];
      if (home == null) return;
      final file = File('$home/.local/state/omarchy/current/theme/colors.toml');
      if (!file.existsSync()) return;
      final lines = file.readAsLinesSync();

      Color? parseColor(String key) {
        for (final line in lines) {
          final trimmed = line.trim();
          if (trimmed.startsWith(key)) {
            final match = RegExp(r'''^\s*''' + RegExp.escape(key) + r'''\s*=\s*["']#?([0-9a-fA-F]{6})["']''').firstMatch(trimmed);
            if (match != null) {
              final hex = int.tryParse(match.group(1)!, radix: 16);
              if (hex != null) return Color(0xFF000000 | hex);
            }
          }
        }
        return null;
      }

      String? parseString(String key) {
        for (final line in lines) {
          final trimmed = line.trim();
          if (trimmed.startsWith(key)) {
            final match = RegExp(r'''^\s*''' + RegExp.escape(key) + r'''\s*=\s*["']([^"']+)["']''').firstMatch(trimmed);
            if (match != null) return match.group(1);
          }
        }
        return null;
      }

      final seed = parseColor('accent');
      final bg = parseColor('background');
      final darkBg = parseColor('dark_background');
      final darkerBg = parseColor('darker_background');
      final lighterBg = parseColor('lighter_background');
      final fg = parseColor('foreground');
      final mode = parseString('mode');

      bool changed = false;
      if (seed != _systemSeed) {
        _systemSeed = seed;
        changed = true;
      }
      if (bg != _systemBackground ||
          darkBg != _systemDarkBackground ||
          darkerBg != _systemDarkerBackground ||
          lighterBg != _systemLighterBackground ||
          fg != _systemForeground ||
          mode != _systemMode) {
        _systemBackground = bg;
        _systemDarkBackground = darkBg;
        _systemDarkerBackground = darkerBg;
        _systemLighterBackground = lighterBg;
        _systemForeground = fg;
        _systemMode = mode;
        changed = true;
      }
      if (changed) notifyListeners();
    } catch (_) {}
  }

  void _watchLinuxTheme() {
    if (!Platform.isLinux) return;
    try {
      final home = Platform.environment['HOME'];
      if (home == null) return;
      final dir = Directory('$home/.local/state/omarchy/current');
      if (dir.existsSync()) {
        _themeSub?.cancel();
        _themeSub = dir.watch().listen((_) => _loadLinuxSystemSeed());
      }
    } catch (_) {}
  }

  /// The machine on screen, as stored in [machines].
  String get machine => _machine;
  bool get connected => isConnected(machine);
  bool get isDisconnected => isOff(machine);

  /// None while the machine is off: its last one is kept, for alerts and the selected pane, but is stale.
  SessionSnapshot? get snapshot => isDisconnected ? null : _conns[machine]?.snapshot;
  String? get selectedPaneId => _conns[machine]?.selectedPaneId;
  PaneModel? get selectedPane => snapshot?.panes.where((p) => p.id == selectedPaneId).firstOrNull;
  double get fontSize => _fontSize;

  /// The app's accent colour, the seed of its Material colour scheme: the one picked in Settings, else
  /// Material You's (Android 12+), else sky.
  Color get seed => _seed ?? _systemSeed ?? const Color(0xFF38BDF8);

  /// The accent picked in Settings; null follows the system's.
  Color? get pickedSeed => _seed;

  /// Material You's tonal palettes, null before Android 12 and off Android.
  CorePalette? get systemPalette => _systemPalette;

  /// Material You's accent, null before Android 12.
  Color? get systemSeed => _systemSeed;

  /// Background colors from Omarchy's colors.toml.
  Color? get systemBackground => _systemBackground;
  Color? get systemDarkBackground => _systemDarkBackground;
  Color? get systemDarkerBackground => _systemDarkerBackground;
  Color? get systemLighterBackground => _systemLighterBackground;
  Color? get systemForeground => _systemForeground;
  String? get systemMode => _systemMode;

  /// Light or dark; null follows the system.
  Brightness? get brightness => _brightness;

  /// Selected app locale; null follows the system locale.
  Locale? get locale => _locale;

  /// Localized strings for [locale] (or the platform locale when null).
  AppLocalizations get l10n => l10nFor(_locale);

  bool isConnected(String m) => _conns[m]?.connected ?? false;

  /// Why [m] can't be shown: why its connection failed (e.g. the key isn't authorized there), or, once
  /// connected, why its line from the machine that reaches it is down; null once it can.
  String? errorOf(String m) => isConnected(m) ? _conns[m]?.error : _conns[m]?.failure;

  /// Whether [m]'s current error is a changed SSH host key.
  bool isHostKeyError(String m) =>
      (_conns[m]?.hostKeyError ?? false) || (errorOf(m)?.toLowerCase().contains('host key') ?? false);

  /// The link to approve this phone in Tailscale while [m]'s Tailscale SSH holds the login for it, else null.
  String? approvalOf(String m) => _conns[m]?.approve;

  /// What to run on a computer, once, so it lets this phone log in. The key goes on a line of its own even when
  /// the file doesn't end in one, and sshd ignores a file others can write.
  String get loginCommand => "mkdir -p ~/.ssh && chmod 700 ~/.ssh && printf '\\n%s\\n' '$publicKey' >> "
      '~/.ssh/authorized_keys && chmod 600 ~/.ssh/authorized_keys';

  /// Hands [text] to another app, through Android's share sheet.
  Future<void> shareText(String text) async {
    try {
      await _android.invokeMethod('shareText', {'text': text});
    } catch (e) {
      onError?.call('Could not share it: ${e is PlatformException ? e.message : e}');
    }
  }

  /// The line for a machine's `~/.ssh/authorized_keys` that lets this phone in.
  String get publicKey => (_key ??= _loadKey()).publicLine;

  PhoneKey _loadKey() {
    final prefs = _prefs;
    var pem = prefs?.getString('ssh_key');
    if (pem == null) {
      pem = PhoneKey.generatePem();
      prefs?.setString('ssh_key', pem);
    }
    return PhoneKey.fromPem(pem);
  }

  SharedPreferences? _prefs;

  /// The machine whose herdr-core reaches [m] (`<target>/m/<name>`, from its `hc machine ls`), or null when
  /// the phone dials [m] itself.
  static String? parentOf(String m) {
    final i = m.indexOf('/m/');
    return i > 0 ? m.substring(0, i) : null;
  }

  /// Whether [m] is a valid SSH target (`user@host[:port]`) or a machine one reaches (`<target>/m/<name>`).
  static bool isValidMachine(String m) {
    final parts = m.split('/m/');
    if (parts.length == 1) return !m.contains('/');
    if (parts.length == 2) return !parts[0].contains('/') && !parts[1].contains('/') && parts[1].isNotEmpty;
    return false;
  }

  /// Disconnected by the user (as opposed to connecting, or connected).
  bool isOff(String m) => _off.contains(m);

  /// Whether [m] shows nothing for being off, or reached only through one that is.
  bool isHidden(String m) => _off.contains(m) || _off.contains(parentOf(m));
  SessionSnapshot? snapshotOf(String m) => _conns[m]?.snapshot;

  /// Saved machines: bridges as `host:port`, each followed by the machines it reaches over SSH.
  List<String> get machines => _machines;

  @visibleForTesting
  void setSnapshotForTesting(SessionSnapshot snap, [String? m]) => _apply(m ?? machine, snap);

  @visibleForTesting
  void setConnectedForTesting(String m, bool connected) {
    (_conns[m] ??= _Conn()).connected = connected;
    notifyListeners();
  }

  /// Connects [m] over [link] as a dial would once it's open: this computer's herdr-core in a live test.
  @visibleForTesting
  Future<void> connectForTesting(String m, HcLink link) async {
    final c = (_conns[m] ??= _Conn())
      ..link = link
      ..connected = true;
    _reset(m, (await link.subscribe((n) => _onNotification(m, n)))['terminals']);
    await _discover(m);
    await _fetchLayouts(m);
    await _fetchUsage(m);
    c.dialing = false;
  }

  @visibleForTesting
  void handleNotificationForTesting(String root, Map notification) => _onNotification(root, notification);

  @visibleForTesting
  void resetForTesting(String root, List terminals, [Map? layout]) {
    _conns.putIfAbsent(root, _Conn.new).layout = layout;
    _reset(root, terminals);
  }

  /// The name given to [machine] when it was added, or its address.
  String nameOf(String machine) => _names[machine] ?? machine;

  /// [m]'s SSH target (`user@host`) when a bridge reaches it, once that bridge has listed it.
  String? targetOf(String m) => _targets[m];

  Iterable<AgentModel> _agentsShown(String m) => snapshotOf(m)?.agents ?? const <AgentModel>[];

  /// What [m]'s agents are doing, e.g. "1 needs you · 2 working", in the alerts' words.
  String summaryOf(String m) {
    final t = l10n;
    final counts = <String, int>{};
    for (final a in _agentsShown(m)) {
      // `done` lasts only until the pane is viewed: it is idle all the same.
      final status = a.status == 'done' ? 'idle' : a.status;
      counts[status] = (counts[status] ?? 0) + 1;
    }
    final text = [
      if (counts['blocked'] case final n?) t.notifSummaryNeedsYou(n),
      if (counts['working'] case final n?) t.notifSummaryWorking(n),
      if (counts['monitoring'] case final n?) t.notifSummaryMonitoring(n),
      if (counts['idle'] case final n?) t.notifSummaryIdle(n),
    ].join(' · ');
    return text.isEmpty ? t.notifNoAgents : text;
  }

  /// Background alerts: a foreground service keeps the connections open, with an ongoing notification
  /// showing their state, and agents that need input or finish raise an alert.
  bool get alerts => _alerts;

  /// [ask] requests the notification permission and the battery-optimization exemption.
  void setAlerts(bool on, {bool ask = true}) {
    _alerts = on;
    if (on && ask) _native('askPermissions');
    SharedPreferences.getInstance().then((p) => p.setBool('background_alerts', on));
    notifyListeners();
  }

  bool get alertBlocked => _alertBlocked;

  void setAlertBlocked(bool on) {
    _alertBlocked = on;
    SharedPreferences.getInstance().then((p) => p.setBool('alert_blocked', on));
    notifyListeners();
  }

  bool get alertFinished => _alertFinished;

  void setAlertFinished(bool on) {
    _alertFinished = on;
    SharedPreferences.getInstance().then((p) => p.setBool('alert_finished', on));
    notifyListeners();
  }

  bool get alertSound => _alertSound;

  void setAlertSound(bool on) {
    _alertSound = on;
    SharedPreferences.getInstance().then((p) => p.setBool('alert_sound', on));
    notifyListeners();
  }

  bool get alertDesktop => _alertDesktop;

  void setAlertDesktop(bool on) {
    _alertDesktop = on;
    SharedPreferences.getInstance().then((p) => p.setBool('alert_desktop', on));
    notifyListeners();
  }

  /// When the agent in [paneId] on [machine] (or the active machine) last changed status (herdr-core's
  /// `status_ms`, or when this app heard of a change since).
  DateTime? changedAt(String paneId, [String? machine]) => switch (snapshotOf(machine ?? this.machine)?.agentOf(paneId)?.stateChangeSeq) {
        final int ms when ms > 0 => DateTime.fromMillisecondsSinceEpoch(ms),
        _ => null,
      };

  /// Whether [paneId] on [machine] (or the active machine) never raises an alert.
  bool isMuted(String paneId, [String? machine]) => _muted.contains('${machine ?? this.machine}/$paneId');

  /// Silences, or unsilences, the alerts of [paneId] on [machine] (or the active machine).
  void setMuted(String paneId, bool on, [String? machine]) {
    final key = '${machine ?? this.machine}/$paneId';
    _muted = on ? {..._muted, key} : ({..._muted}..remove(key));
    SharedPreferences.getInstance().then((p) => p.setStringList('muted_panes', _muted.toList()));
    notifyListeners();
  }

  TranscriptFormat? _chatFormat(String m, String paneId) => switch (snapshotOf(m)?.agentOf(paneId)?.name) {
        'claude' => TranscriptFormat.claude,
        'antigravity' || 'agy' => TranscriptFormat.antigravity,
        'codex' => TranscriptFormat.codex,
        'opencode' => TranscriptFormat.opencode,
        _ => null,
      };

  /// What the chat calls [paneId]'s agent.
  String chatAgentName(String m, String paneId) => (_chatFormat(m, paneId) ?? TranscriptFormat.claude).displayName;

  /// Whether [paneId] on [m] can be shown as a chat: Claude Code, Antigravity, Codex and OpenCode transcripts are understood.
  bool canChat(String m, String paneId) => _chatFormat(m, paneId) != null;

  /// Whether [paneId] on [m] is shown as a chat rather than its terminal.
  bool isChat(String m, String paneId) =>
      canChat(m, paneId) && _otherView.contains('$m/$paneId') != _chatByDefault;

  void setChat(String m, String paneId, bool on) {
    final key = '$m/$paneId';
    _otherView = on != _chatByDefault ? {..._otherView, key} : ({..._otherView}..remove(key));
    SharedPreferences.getInstance().then((p) => p.setStringList('other_view_panes', _otherView.toList()));
    notifyListeners();
  }

  /// What New last started, null when nothing yet.
  LastNew? get lastNew => _lastNew;

  void setLastNew(String m, String space, [Map? agent]) {
    final last = _lastNew = (machine: m, space: space, agent: '${agent?['key'] ?? ''}');
    SharedPreferences.getInstance().then((p) => p.setStringList('last_new', [last.machine, last.space, last.agent]));
  }

  /// The agent (`machine/pane`) just started, until it says it's there.
  String? _starting;
  bool isStarting(String m, String paneId) =>
      _starting == '$m/$paneId' && snapshotOf(m)?.agentOf(paneId) == null;

  /// The agents (keys in [agentsOn]) known to report their status once they're up, so worth waiting for.
  static const _reporting = {'claude', 'antigravity', 'agy', 'codex', 'opencode'};

  /// Whether [pane]'s tab shows other terminals too, so that its name isn't only this one's.
  bool _isSplit(SessionSnapshot s, PaneModel pane) => s.panes.where((p) => p.tabId == pane.tabId).length > 1;

  /// The name a person gave the agent in [paneId], empty for none: its pane's, or its tab's, but not the
  /// agent's, which a new tab in the Herdr app is called.
  String agentLabel(String m, String paneId) {
    final s = snapshotOf(m), pane = s?.panes.where((p) => p.id == paneId).firstOrNull;
    if (s == null || pane == null) return '';
    if (pane.name.isNotEmpty) return pane.name;
    if (pane.tabId.isEmpty) return '';
    final label = _isSplit(s, pane) ? '' : s.tabs.where((t) => t.id == pane.tabId).firstOrNull?.label ?? '';
    return label == 'Claude Code' || agentsOn(m).any((a) => a['name'] == label) ? '' : label;
  }

  /// Names the agent in [paneId]; an empty name goes back to the agent's summary.
  Future<void> renameAgent(String m, String paneId, String name) async {
    final s = snapshotOf(m), pane = s?.panes.where((p) => p.id == paneId).firstOrNull;
    if (s == null || pane == null) return;
    // A sub-agent in no tab has only its terminal to keep its name.
    if (pane.tabId.isEmpty) {
      _label(m, paneId, tabNameLabel, name);
      _rebuild(m);
      notifyListeners();
      return;
    }
    pane.name.isNotEmpty || (_isSplit(s, pane) && isAppTab(pane.tabId))
        ? await renamePane(paneId, name, on: m)
        : await renameTab(pane.tabId, name, on: m);
  }

  ChatOptions get chatOptions => _chatOptions;

  void setChatOptions({bool? thinking, bool? events, bool? rail, double? textScale}) {
    final o = _chatOptions = ChatOptions(
      thinking: thinking ?? _chatOptions.thinking,
      events: events ?? _chatOptions.events,
      rail: rail ?? _chatOptions.rail,
      textScale: textScale ?? _chatOptions.textScale,
    );
    SharedPreferences.getInstance().then((p) => p
      ..setBool('chat_thinking', o.thinking)
      ..setBool('chat_events', o.events)
      ..setBool('chat_rail', o.rail)
      ..setDouble('chat_text_scale', o.textScale));
    notifyListeners();
  }

  bool get chatByDefault => _chatByDefault;

  /// Every agent follows the new default, those switched by hand included.
  void setChatByDefault(bool on) {
    _chatByDefault = on;
    _otherView = {};
    SharedPreferences.getInstance().then((p) => p
      ..setBool('chat_by_default', on)
      ..setStringList('other_view_panes', []));
    notifyListeners();
  }

  /// The background shells the agent in [paneId] on [m] has running, by task id, with what each is for; one
  /// under an empty id when it only says how many.
  Map<String, String> shellsOf(String m, String paneId) {
    final t = _conns[m]?.terminals[paneId];
    final records = t?['records'], status = t?['status'];
    final shells = {
      if (records is Map)
        for (final e in records.entries)
          if (e.value is Map && e.value['state'] == 'working') '${e.key}': '${e.value['title'] ?? e.value['msg'] ?? 'Background shell'}',
    };
    final msg = status is Map ? '${status['msg'] ?? ''}' : '';
    return shells.isEmpty && msg.toLowerCase().contains('still running') ? {'': msg} : shells;
  }

  /// OpenCode's root session for [paneId] on [m], from the herdr agent records its plugin reported.
  String? _openCodeSession(String m, String paneId) {
    final records = _conns[m]?.terminals[paneId]?['records'];
    if (records is! Map) return null;
    for (final e in records.entries) {
      final id = '${e.key}';
      final value = e.value;
      if (id.startsWith('ses_') && (value is! Map || value['app'] == 'opencode')) return id;
    }
    for (final e in records.entries) {
      if (e.value is Map && (e.value as Map)['app'] == 'opencode' && '${e.key}'.isNotEmpty) return '${e.key}';
    }
    return null;
  }

  /// Follows the transcript of the agent in [paneId] on [m].
  ChatFeed chatFeed(String m, String paneId) {
    final key = '$m/$paneId';
    late final ChatFeed feed;
    feed = ChatFeed(
      pid: () => (_conns[m]?.terminals[paneId]?['foreground'] as Map?)?['pid'] as int?,
      exec: chatExec ?? (argv) => _exec(m, argv, timeout: 20, pack: true),
      format: _chatFormat(m, paneId) ?? TranscriptFormat.claude,
      sessionHint: () => _openCodeSession(m, paneId),
      cwd: () => cwdOf(m, paneId),
      pending: _sending.putIfAbsent(key, () => []),
      saved: saved?.chat(m, paneId),
      save: saved == null
          ? null
          // Not one whose terminal or machine went while it was open.
          : (chat) {
              if (_conns[m]?.terminals.containsKey(paneId) != true) return;
              if (chat == null) {
                saved!.deleteChat(m, paneId);
              } else {
                saved!.saveChat(m, paneId, chat);
              }
            },
      onPending: () => _keepPending(m, paneId),
      onDiscard: (p) {
        _handOverRetries.remove(p);
        for (final ref in Outbox.refsIn(p.text)) {
          _takenOut.add(ref);
          _letGo(m, ref);
        }
        notifyListeners();
      },
      screenModel: () async {
        final harness = snapshotOf(m)?.agentOf(paneId)?.name ?? '';
        if (!HarnessModels.showsModel(harness)) return null;
        final screen = await _screenOf(m, paneId);
        return (model: HarnessModels.modelOnScreen(harness, screen), effort: HarnessModels.effortOnScreen(harness, screen));
      },
      onDispose: () {
        final feeds = _feeds[key];
        feeds?.remove(feed);
        if (feeds != null && feeds.isEmpty) _feeds.remove(key);
      },
    );
    _feeds.putIfAbsent(key, () => {}).add(feed);
    _tellFeed(feed, m, paneId);
    return feed;
  }

  void _tellFeed(ChatFeed feed, String m, String paneId) {
    final agent = _conns[m]?.raw?.agentOf(paneId);
    feed.agentIs(agent?.status, agent?.completionSeq);
  }

  /// What's kept to read without a connection, if anywhere: set before [load].
  SavedChats? saved;

  /// Shows [m]'s agents as they were when last connected, until it is.
  void _restore(String m) {
    for (final e in (saved?.pending(m) ?? const {}).entries) {
      _sending.putIfAbsent('$m/${e.key}', () => [
            for (final p in e.value)
              PendingMessage.kept(p.text, id: p.id ?? Outbox.newId(), at: p.at, queued: p.queued, tried: p.tried)
                // With no id, its computer couldn't tell it from another.
                ..error = p.queued || p.id != null
                    ? null
                    : 'Not confirmed before the app closed. Check the terminal before sending it again.'
          ]);
    }
    saved?.keepOutbox(m, [
      for (final e in _sending.entries)
        if (e.key.startsWith('$m/'))
          for (final p in e.value) ...Outbox.refsIn(p.text)
    ]);
    final kept = saved?.agents(m);
    final terminals = kept?['terminals'];
    if (terminals is! Map || _conns[m]?.connected == true) return;
    final c = _conns.putIfAbsent(m, _Conn.new)..restored = true;
    try {
      c.terminals.addAll({for (final e in terminals.entries) '${e.key}': e.value as Map});
      c.layout = kept!['layout'] as Map?;
      _syncDeliveries(m, notifyNew: false);
      _rebuild(m);
    } catch (e) {
      debugPrint('The kept agents of $m could not be read: $e');
      _conns[m] = _Conn();
    }
  }

  /// Keeps [m]'s agents, at most every 10 s unless [now].
  void _keep(String m, {bool now = false}) {
    final c = _conns[m];
    if (saved == null || c == null || !c.connected || c.restored) return;
    if (!now && c.keptAt != null && DateTime.now().difference(c.keptAt!) < const Duration(seconds: 10)) return;
    c.keptAt = DateTime.now();
    saved!.saveAgents(m, {'terminals': c.terminals, 'layout': c.layout});
  }

  /// Reads what [paneId] on [m] just said, out of sight, so it's there to read without a connection. What
  /// it read comes back, for the alert. To be read [aloud], one on screen or that isn't kept is read too;
  /// [forAlert] also reads one shown as a terminal so its finished notification carries what it said.
  Future<List<ChatItem>?> _keepChat(String m, String paneId, {bool aloud = false, bool forAlert = false}) async {
    if (!canChat(m, paneId)) return null;
    if (!aloud) {
      if (saved == null) return null;
      if (!forAlert && (!isChat(m, paneId) || (_watching(m) && paneId == selectedPaneId))) return null;
    }
    // The turn can end a moment before its last lines are written.
    await Future.delayed(const Duration(seconds: 2));
    if (_disposed || !isConnected(m)) return null;
    final feed = chatFeed(m, paneId);
    try {
      // A read too large for one answer asks for less the next time.
      for (var i = 0; i < 3; i++) {
        await feed.poll();
        if (feed.state != ChatState.loading || !isConnected(m)) break;
      }
      return feed.items;
    } finally {
      feed.dispose();
    }
  }

  /// Sends [text], typed in an alert's Reply, to the agent in [paneId] on [m] as its chat would. The alert goes
  /// once it's in; else it says why it isn't, and the chat keeps the message to send again.
  Future<void> _reply(String m, String paneId, String text) async {
    // It can have started the app, or come while a dropped link is dialed again.
    for (var i = 0; i < 15 && !_disposed && !(isConnected(m) && canChat(m, paneId)); i++) {
      await Future.delayed(const Duration(seconds: 1));
    }
    if (_disposed) return;
    String? error;
    if (!canChat(m, paneId)) {
      // Never to the shell an agent leaves, which would run it.
      error = isConnected(m) ? 'Not sent: the agent is gone.' : 'Not sent: ${nameOf(m)} is not connected.';
    } else {
      final feed = chatFeed(m, paneId);
      if (snapshotOf(m)?.agentOf(paneId)?.status == 'working' ||
          modelSwitch(m, paneId) != null ||
          feed.pending.any((p) => p.queued)) {
        feed.queue(text);
      } else {
        final p = feed.sending(text);
        await sendPending(m, paneId, p);
        error = p.error;
      }
      feed.dispose();
    }
    if (_disposed) return;
    if (error != null) {
      return _native('alert', {
        'key': '$m/$paneId',
        'title': 'Check your reply',
        'text': '$error\n\n“$text”',
        'place': nameOf(m),
        'machine': m,
        'pane': paneId,
        'urgent': false,
        'reply': true,
      });
    }
    _markSeen(m, paneId);
    // One that already asks something has its own alert in this one's place.
    if (snapshotOf(m)?.agentOf(paneId)?.status != 'blocked') _native('cancel', {'key': '$m/$paneId'});
  }

  /// Forgets every chat and agent kept on the phone.
  /// Messages not sent yet stay: they're the person's, and kept nowhere else.
  Future<void> clearSaved() async {
    _attachmentCache.clear();
    _attachmentMissing.clear();
    final cleared = saved?.clear();
    for (final key in _sending.keys) {
      final slash = key.lastIndexOf('/');
      _keepPending(key.substring(0, slash), key.substring(slash + 1));
    }
    await cleared;
  }

  /// Small LRU-ish in-memory cache of decoded attachment bytes by `machine\0remotePath`.
  final _attachmentCache = <String, Uint8List>{};
  final _attachmentMissing = <String>{};
  final _attachmentLoading = <String, Future<Uint8List?>>{};
  static const _maxMemoryAttachments = 20;

  static String _attachmentKey(String m, String remotePath) => '$m\u0000$remotePath';

  /// Stores [bytes] for [remotePath] on [m] in memory and in [saved] on disk.
  void cacheAttachment(String m, String remotePath, Uint8List bytes) {
    final key = _attachmentKey(m, remotePath);
    _attachmentMissing.remove(key);
    _attachmentCache.remove(key);
    _attachmentCache[key] = bytes;
    while (_attachmentCache.length > _maxMemoryAttachments) {
      _attachmentCache.remove(_attachmentCache.keys.first);
    }
    saved?.saveAttachment(m, remotePath, bytes);
  }

  /// Returns cached bytes for [remotePath] on [m] synchronously, or null when not cached.
  /// For the local machine, reads the real file directly when it exists within [AttachedImage.maxBytes].
  Uint8List? cachedAttachment(String m, String remotePath) {
    final key = _attachmentKey(m, remotePath);
    if (_outgoing[key] case final mine?) return mine;
    if (_attachmentCache[key] case final mem?) return mem;
    if (saved?.attachment(m, remotePath) case final disk?) {
      _attachmentCache[key] = disk;
      while (_attachmentCache.length > _maxMemoryAttachments) {
        _attachmentCache.remove(_attachmentCache.keys.first);
      }
      return disk;
    }
    if (m == 'local') {
      final localPath = _resolveRemotePath(m, null, remotePath, forSftp: false);
      try {
        final f = File(localPath);
        if (f.existsSync() && f.lengthSync() <= AttachedImage.maxBytes) {
          final bytes = f.readAsBytesSync();
          _attachmentCache[key] = bytes;
          while (_attachmentCache.length > _maxMemoryAttachments) {
            _attachmentCache.remove(_attachmentCache.keys.first);
          }
          return bytes;
        }
      } catch (_) {}
    }
    return null;
  }

  /// The picture [path] that the chat item [of] shows, if it's here already. Kept by item and not only by path,
  /// as an agent may write its next plot over the last.
  Uint8List? cachedPicture(String m, String path, String of) => cachedAttachment(m, '$path#$of');

  /// Loads [remotePath] on [m] (from cache, local disk, SFTP, or `machine.exec` fallback) and caches it, for
  /// the chat item [of] alone when given ([cachedPicture]).
  Future<Uint8List?> loadAttachment(String m, String paneId, String remotePath, {String? of}) {
    final kept = of == null ? remotePath : '$remotePath#$of';
    final hit = cachedAttachment(m, kept);
    if (hit != null) return Future.value(hit);
    final key = _attachmentKey(m, kept);
    if (_attachmentMissing.contains(key) || !isConnected(m)) return Future.value(null);
    return _attachmentLoading.putIfAbsent(key, () async {
      try {
        final bytes = await _fetchAttachmentBytes(m, paneId, remotePath);
        if (bytes != null) {
          cacheAttachment(m, kept, bytes);
          return bytes;
        }
        _attachmentMissing.add(key);
        return null;
      } catch (_) {
        _attachmentMissing.add(key);
        return null;
      } finally {
        _attachmentLoading.remove(key);
      }
    });
  }

  /// Asks how large [d] is, when its label didn't say, on a machine the phone dials.
  Future<void> measure(Delivery d) async {
    if (d.size > 0 || parentOf(d.machine) != null || !isConnected(d.machine)) return;
    if (d.machine == 'local') {
      try {
        final size = await File(_resolveRemotePath(d.machine, d.paneId, d.remotePath, forSftp: false)).length();
        d.size = size;
      } catch (_) {}
      return;
    }
    final size = await linkOf(d.machine)?.statSftp(_resolveRemotePath(d.machine, d.paneId, d.remotePath, forSftp: true));
    if (size != null) d.size = size;
  }

  /// Where [d]'s picture is kept: by file sent and not only by path, as the next one may take its path.
  static String _previewPath(Delivery d) => '${d.remotePath}#${d.id}';

  /// The picture [d] is, if it's here already.
  Uint8List? cachedPreview(Delivery d) => cachedAttachment(d.machine, _previewPath(d));

  /// The picture [d] is, fetched unless it's too large to show.
  Future<Uint8List?> loadPreview(Delivery d) async {
    if (cachedPreview(d) case final hit?) return hit;
    if (d.size > AttachedImage.maxBytes || !isConnected(d.machine)) return null;
    try {
      final bytes = await _fetchAttachmentBytes(d.machine, d.paneId ?? '', d.remotePath);
      if (bytes != null) cacheAttachment(d.machine, _previewPath(d), bytes);
      return bytes;
    } catch (e) {
      debugPrint('No preview of ${d.name}: $e');
      return null;
    }
  }

  Future<Uint8List?> _fetchAttachmentBytes(String m, String paneId, String remotePath) async {
    if (m == 'local') {
      final f = File(_resolveRemotePath(m, paneId, remotePath, forSftp: false));
      if (!await f.exists()) return null;
      if (await f.length() > AttachedImage.maxBytes) return null;
      return f.readAsBytes();
    }
    if (parentOf(m) == null) {
      final link = linkOf(m);
      if (link != null) {
        final sftpPath = _resolveRemotePath(m, paneId, remotePath, forSftp: true);
        final bytes = await link.readSftpBytes(sftpPath, maxBytes: AttachedImage.maxBytes);
        if (bytes != null) return bytes;
      }
    }
    final (routeLink, prefix) = _route(m);
    if (routeLink == null) return null;
    final on = prefix.isNotEmpty ? prefix.substring(0, prefix.length - 1) : null;
    final resolved = _resolveRemotePath(m, paneId, remotePath, forSftp: false);
    final sizeRes = await routeLink.call('machine.exec', {
      'argv': ['sh', '-c', 'p="\$1"; case "\$p" in "~/"*) p="\$HOME/\${p#~/}";; esac; test -f "\$p" && wc -c < "\$p"', '_', resolved],
      if (on != null) 'on': on,
      'timeout': 15,
    }) as Map;
    if ((sizeRes['code'] as int? ?? -1) != 0) return null;
    final size = int.tryParse(utf8.decode(base64.decode('${sizeRes['stdout'] ?? ''}'), allowMalformed: true).trim());
    if (size == null || size <= 0 || size > AttachedImage.maxBytes) return null;
    final builder = BytesBuilder(copy: false);
    const chunkBytes = 512 * 1024;
    for (var i = 0; builder.length < size; i++) {
      final res = await routeLink.call('machine.exec', {
        'argv': [
          'sh',
          '-c',
          'p="\$1"; case "\$p" in "~/"*) p="\$HOME/\${p#~/}";; esac; dd if="\$p" bs=$chunkBytes skip=$i count=1 2>/dev/null',
          '_',
          resolved,
        ],
        if (on != null) 'on': on,
        'timeout': 30,
      }) as Map;
      if ((res['code'] as int? ?? -1) != 0) return null;
      final chunk = base64.decode('${res['stdout'] ?? ''}');
      if (chunk.isEmpty) break;
      if (builder.length + chunk.length > AttachedImage.maxBytes) return null;
      builder.add(chunk);
    }
    return builder.isEmpty ? null : builder.takeBytes();
  }

  /// Keeps on the phone what [paneId]'s agent hasn't taken yet, so closing the app doesn't lose it.
  void _keepPending(String m, String paneId) => saved?.savePending(m, paneId, [
        for (final p in _sending['$m/$paneId'] ?? const <PendingMessage>[])
          if (!p.sent)
            // One sent by hand isn't tried again by itself, so it's kept without its id.
            (text: p.text, queued: p.queued, id: p.byHand ? null : p.id, tried: p.tried, at: p.at)
      ]);

  /// Lets go of the messages of [m]'s terminals, but for those in [panes].
  void _dropPending(String m, [Set<String> panes = const {}]) => _sending.removeWhere((key, _) {
        final slash = key.lastIndexOf('/');
        return key.substring(0, slash) == m && !panes.contains(key.substring(slash + 1));
      });

  /// Messages sent from each chat that aren't in its transcript yet, by `machine/pane_id`.
  final _sending = <String, List<PendingMessage>>{};
  final _feeds = <String, Set<ChatFeed>>{};
  final _flushing = <String, int>{};

  void _pendingChanged(String m, String paneId) {
    _keepPending(m, paneId);
    for (final f in _feeds['$m/$paneId']?.toList() ?? const <ChatFeed>[]) {
      f.pendingChanged();
    }
    notifyListeners();
  }

  /// Sends a pending (or queued) chat message [p] to [paneId] on [m], updating any open [ChatFeed]s. Without a
  /// connection, or when it's lost on the way, it waits for the next one ([_drainQueues]).
  Future<void> sendPending(String m, String paneId, PendingMessage p) async {
    final key = '$m/$paneId';
    if (_sending[key]?.contains(p) != true || _switches.containsKey(key)) return;
    if (_onTheirWay.contains(p)) return;
    _heldQueues.remove(key);
    List<ChatFeed> feeds() => _feeds[key]?.toList() ?? const [];
    if (feeds() case final open when open.isNotEmpty) {
      for (final f in open) {
        f.markSending(p);
      }
    } else {
      p.queued = false;
      if (!p.tried) p.at = DateTime.now();
      _keepPending(m, paneId);
    }
    if (!isConnected(m)) {
      _dialNow(m);
      return notifyListeners();
    }
    _flushing[key] = (_flushing[key] ?? 0) + 1;
    _onTheirWay.add(p);
    notifyListeners();
    String? error;
    var again = false;
    try {
      error = await _uploadRefs(m, paneId, p);
      final status = snapshotOf(m)?.agentOf(paneId)?.status;
      if (_disposed || _sending[key]?.contains(p) != true) return; // dismissed meanwhile
      if (error == null && !isConnected(m)) {
        again = true;
      } else if (error == null && p.hadFiles && !p.tried && (status == 'working' || status == 'blocked')) {
        p.queued = true; // its files took until the agent was at something else
        return _pendingChanged(m, paneId);
      } else if (error == null) {
        p.tried = true;
        _keepPending(m, paneId);
        (error, again) = await _handOver(m, paneId, p);
      }
    } finally {
      _onTheirWay.remove(p);
      final left = (_flushing[key] ?? 1) - 1;
      if (left <= 0) {
        _flushing.remove(key);
      } else {
        _flushing[key] = left;
      }
    }
    if (_disposed) return;
    if (again) {
      if (!isConnected(m)) {
        _handOverRetries.remove(p);
        return _pendingChanged(m, paneId);
      }
      final tries = (_handOverRetries[p] ?? 0) + 1;
      _handOverRetries[p] = tries;
      if (tries < 6) {
        // A connection lost brings it back with the next one; one that stands is asked again.
        Timer(const Duration(seconds: 3), () {
          if (!_disposed && p.waiting && isConnected(m)) sendPending(m, paneId, p).ignore();
        });
        return _pendingChanged(m, paneId);
      }
      _handOverRetries.remove(p);
      error = 'Not sent: no answer from ${nameOf(m)}. Check the terminal before sending it again.';
    } else {
      _handOverRetries.remove(p);
    }
    final openFeeds = feeds();
    if (error != null) {
      if (openFeeds.isNotEmpty) {
        for (final f in openFeeds) {
          f.failed(p, error);
        }
      } else {
        p.error = error;
        _keepPending(m, paneId);
        onError?.call(error);
      }
    } else {
      p.sent = true;
      _keepPending(m, paneId);
      for (final f in openFeeds) {
        f.poll();
      }
    }
    notifyListeners();
    // The next one written without a connection, now rather than with the next news.
    if (snapshotOf(m) case final now? when isConnected(m)) _drainQueues(m, now, now);
  }

  final _onTheirWay = <PendingMessage>{};
  final _handOverRetries = <PendingMessage, int>{};

  /// Hands [p] to its computer: why it was refused, if it was, and whether to try again.
  Future<(String?, bool)> _handOver(String m, String paneId, PendingMessage p) async {
    final text = AttachedImage.closeReference(p.text);
    try {
      if (chatSend != null) {
        await chatSend!(text);
        return (null, false);
      }
      Handed how;
      try {
        how = Outbox.handed(
            await _exec(m, Outbox.sendArgv(p.id), input: Outbox.sendInput(paneId, text), timeout: 100));
      } on HcError catch (e) {
        if (!const {'spawn_failed', 'needs_update'}.contains(e.kind)) rethrow;
        how = Handed.unable;
      }
      if (how == Handed.unable) return (await sendChat(m, paneId, p.text), false);
      return (null, how == Handed.again);
    } on HcError catch (e) {
      if (e.kind == 'unavailable') return (null, true);
      return (_notSent(e), false);
    } catch (e) {
      debugPrint('Handing over a message to $m failed: $e');
      return (null, true);
    }
  }

  /// Dials [m] now if it waits for its next retry: the person is waiting too.
  void _dialNow(String m) {
    final root = parentOf(m) ?? m;
    final c = _conns[root];
    if (!_started || _off.contains(root) || c == null || c.retry == null || c.dialing || c.link != null) return;
    _close(root);
  }

  /// Sends the messages that waited for a connection, in order, and then the next queued one in FIFO order when its
  /// agent is no longer working or blocked. Never where the agent is gone: the shell it leaves would run the message.
  void _drainQueues(String m, SessionSnapshot? before, SessionSnapshot now) {
    for (final entry in _sending.entries.toList()) {
      final cut = entry.key.lastIndexOf('/');
      if (cut < 0 || entry.key.substring(0, cut) != m || _switches.containsKey(entry.key)) continue;
      final list = entry.value;
      if ((_flushing[entry.key] ?? 0) > 0) continue;
      final paneId = entry.key.substring(cut + 1);
      final pane = now.panes.where((p) => p.id == paneId).firstOrNull;
      if (pane == null || !canChat(m, paneId)) continue;
      final status = now.agents.where((a) => a.paneId == paneId).firstOrNull?.status ?? pane.agentStatus;
      final busy = status == 'working' || status == 'blocked';
      final waiting = list.where((p) => p.waiting).firstOrNull;
      if (waiting != null) {
        // One that may have arrived is settled first, whatever its agent does: it isn't typed twice.
        if (waiting.tried || !busy) {
          sendPending(m, paneId, waiting).ignore();
          continue;
        }
        for (final p in list) {
          if (p.waiting && !p.tried) p.queued = true;
        }
        _keepPending(m, paneId);
        for (final f in _feeds[entry.key]?.toList() ?? const <ChatFeed>[]) {
          f.pendingChanged();
        }
      }
      if (list.every((p) => !p.queued)) _heldQueues.remove(entry.key);
      if (_heldQueues.contains(entry.key)) continue;
      if (busy || list.any((p) => p.error != null)) continue;
      final next = list.where((p) => p.queued).firstOrNull;
      if (next == null) continue;
      final prevStatus = before?.agents.where((a) => a.paneId == paneId).firstOrNull?.status ??
          before?.panes.where((p) => p.id == paneId).firstOrNull?.agentStatus;
      final wasBusy = prevStatus == 'working' || prevStatus == 'blocked';
      final inFlight = list.any((p) => !p.queued && p.error == null);
      if (!wasBusy && inFlight) continue;
      sendPending(m, paneId, next).ignore();
    }
  }

  @visibleForTesting
  Future<ExecResult> Function(List<String> argv)? chatExec;

  /// Sends [text] to the agent in [paneId] on [m] through herdr-core, which pastes it and presses Enter, and
  /// refuses when the agent is asking something, so a message never answers a permission prompt. Null once
  /// it's in, else why it isn't.
  Future<String?> sendChat(String m, String paneId, String text) async {
    text = AttachedImage.closeReference(text);
    try {
      if (chatSend != null) {
        await chatSend!(text);
        _conns[m]?.wokeAt.remove(paneId);
        return null;
      }
      final link = linkOf(m);
      if (link == null) return 'Not sent: ${nameOf(m)} is not connected.';
      await link.call('terminal.send', {'terminal': addressOf(m, paneId), 'text': text}).timeout(const Duration(seconds: 90));
      _conns[m]?.wokeAt.remove(paneId);
      return null;
    } on HcError catch (e) {
      return _notSent(e);
    } on TimeoutException {
      return 'No answer. Check the terminal before sending it again.';
    }
  }

  static String _notSent(HcError e) => switch (e.kind) {
        'blocked' => 'Not sent: the agent is waiting for an answer in its terminal.',
        // The connection dropped with the request out: it may have arrived.
        'unavailable' => 'Connection lost. Check the terminal before sending it again.',
        _ => 'Not sent: ${e.message}',
      };

  @visibleForTesting
  Future<void> Function(String text)? chatSend;

  /// What each harness said it has ([HarnessModels.discover]), by machine, harness and folder.
  final _listings = <String, ({DateTime at, HarnessListing listing})>{};
  final _listing = <String, Future<HarnessListing>>{}; // on their way
  final _listingFailed = <String, DateTime>{};
  final _pickedModels = <String, ({String label, String? baseline})>{};
  final _pickedEfforts = <String, ({String level, String? baseline})>{};
  static const _listingTtl = Duration(minutes: 10);

  String _listingKey(String m, String paneId, String harness) =>
      '$m/${HarnessModels.normalize(harness)}/${cwdOf(m, paneId) ?? ''}';

  /// The models [paneId]'s [harness] said it has, else the built-in ones, if any.
  List<ModelChoice>? cachedModels(String m, String paneId, String harness) {
    final models = _listings[_listingKey(m, paneId, harness)]?.listing.models;
    if (models != null) return models;
    final statics = HarnessModels.staticChoices(harness);
    return statics.isEmpty ? null : statics;
  }

  /// Asks which models [paneId]'s [harness] has, unless it said so lately.
  Future<List<ModelChoice>> fetchModels(String m, String paneId, String harness, {bool force = false}) async =>
      (await _fetchListing(m, paneId, harness, force: force)).models ?? HarnessModels.staticChoices(harness);

  /// The slash commands [paneId]'s [harness] said it has in its folder: null until it has, when this asks,
  /// and again once they're old. One that failed is left alone for a minute, since this runs on every key.
  List<HarnessCommand>? commandsOf(String m, String paneId, String harness) {
    if (!HarnessModels.listsCommands(harness)) return null;
    final key = _listingKey(m, paneId, harness);
    final failed = _listingFailed[key];
    if (failed == null || DateTime.now().difference(failed) > const Duration(minutes: 1)) {
      _fetchListing(m, paneId, harness).then((_) {}, onError: (Object e) => debugPrint('commands of $harness on $m: $e'));
    }
    return _listings[key]?.listing.commands;
  }

  Future<HarnessListing> _fetchListing(String m, String paneId, String harness, {bool force = false}) async {
    final key = _listingKey(m, paneId, harness);
    final had = _listings[key];
    if (!force && had != null && DateTime.now().difference(had.at) < _listingTtl) return had.listing;
    return _listing[key] ??= () async {
      try {
        final listing = await HarnessModels.discover(
          harness,
          cwdOf(m, paneId) ?? '.',
          chatExec ?? (argv) => _exec(m, argv, timeout: 20, pack: true),
        );
        _listings[key] = (at: DateTime.now(), listing: listing);
        _listingFailed.remove(key);
        notifyListeners();
        return listing;
      } catch (_) {
        _listingFailed[key] = DateTime.now();
        rethrow;
      } finally {
        _listing.remove(key)?.ignore();
      }
    }();
  }

  /// Display label for the active model of [paneId] on [m], preferring an optimistic pick until
  /// [transcriptModel] changes past the baseline recorded when it was picked.
  String? activeModelFor(String m, String paneId, String harness, String? transcriptModel) {
    final key = '$m/$paneId';
    final known = cachedModels(m, paneId, harness) ?? const <ModelChoice>[];
    final picked = _pickedModels[key];
    if (picked != null) {
      final matchesShorthand =
          transcriptModel == 'Orchestrator' && picked.label.startsWith('Orchestrator (');
      if (transcriptModel == picked.baseline || matchesShorthand) {
        return HarnessModels.formatModelName(picked.label, known: known);
      }
      if (transcriptModel != null) {
        _pickedModels.remove(key);
      }
    }
    if (transcriptModel == null || transcriptModel.trim().isEmpty) return null;
    final formatted = HarnessModels.formatModelName(transcriptModel, known: known);
    return formatted.isEmpty ? null : formatted;
  }

  /// The reasoning effort of [paneId] on [m], as [activeModelFor] gives its model: the one picked until
  /// [transcriptEffort] says another. [model] is what [activeModelFor] gave, whose name has Antigravity's.
  String? activeEffortFor(String m, String paneId, String harness, {String? model, String? transcriptEffort}) {
    if (HarnessModels.normalize(harness) == 'antigravity') {
      return model == null ? null : HarnessModels.splitEffort(model).effort;
    }
    final key = '$m/$paneId';
    if (_pickedEfforts[key] case final picked?) {
      if (transcriptEffort == picked.baseline) return picked.level.isEmpty ? null : picked.level;
      _pickedEfforts.remove(key);
    }
    return transcriptEffort;
  }

  /// Sets the effort of the agent in [paneId] on [m] to [level]: watched on Claude Code's screen, as
  /// [switchModel]'s is, and set through OpenCode's API. Returns `false` when falling back to OpenCode's
  /// `/models` picker or when sending fails, `true` otherwise.
  Future<bool> switchEffort(
    String m,
    String paneId,
    String level, {
    String? transcriptEffort,
    String? harness,
  }) async {
    harness ??= snapshotOf(m)?.agentOf(paneId)?.name ?? 'claude';
    if (HarnessModels.normalize(harness) == 'opencode') {
      return _switchOpenCodeEffort(m, paneId, level, transcriptEffort: transcriptEffort);
    }
    final error = await _switch(m, paneId, EffortSwitch(level, transcriptEffort), '/effort $level');
    if (error != null) {
      onError?.call(error);
      return false;
    }
    return true;
  }

  /// Switches the model of the agent in [paneId] on [m] to [choice]. Returns `false` when falling back to
  /// OpenCode's `/models` picker or when sending fails, `true` otherwise. Claude Code may ask about it first
  /// ([modelSwitch]), and its model is what it says it set; the others' is taken to be [choice] until their
  /// transcript says more. [effort] is Claude Code's to set next, only once it has said the model is set;
  /// nothing else is sent to it in between.
  Future<bool> switchModel(
    String m,
    String paneId,
    String harness,
    ModelChoice choice, {
    String? transcriptModel,
    String? effort,
    String? transcriptEffort,
  }) async {
    final key = '$m/$paneId';
    if (_switches.containsKey(key)) return true;
    if (HarnessModels.normalize(harness) == 'opencode') {
      return _switchOpenCodeModel(m, paneId, choice,
          effort: effort, transcriptModel: transcriptModel, transcriptEffort: transcriptEffort);
    }
    final cmd = HarnessModels.configFor(harness).switchCommand(choice.id);
    if (HarnessModels.normalize(harness) != 'claude') {
      final error = await sendChat(m, paneId, cmd);
      if (error == null) {
        _pickedModels[key] = (label: choice.label, baseline: transcriptModel);
        notifyListeners();
        return true;
      }
      onError?.call(error);
      return false;
    }
    final error = await _switch(
        m, paneId, ModelSwitch(choice, transcriptModel, effort: effort, effortBaseline: transcriptEffort), cmd);
    if (error != null) {
      onError?.call(error);
      return false;
    }
    return true;
  }

  static const _openCodeApiScript = r'''
PATH="$PATH:$HOME/.opencode/bin"
if [ -n "${3:-}" ]; then
  exec opencode api "$1" "$2" -d "$3"
fi
exec opencode api "$1" "$2"
''';

  /// Runs one of OpenCode's local API calls through the machine's shell, where `opencode` lives in
  /// `~/.opencode/bin` too.
  Future<ExecResult> _openCodeApi(String m, String method, String path, [Map<String, Object?>? body]) {
    final exec = chatExec ?? (List<String> argv) => _exec(m, argv, timeout: 20);
    return exec([
      'sh',
      '-c',
      _openCodeApiScript,
      'sh',
      method,
      path,
      if (body != null) jsonEncode(body),
    ]);
  }

  static String? _openCodeWhy(ExecResult r) {
    if (r.code == 0) return null;
    final text = [r.err.trim(), r.out.trim()].where((s) => s.isNotEmpty).join(' ');
    final m = RegExp(r'"message"\s*:\s*"((?:[^"\\]|\\.)*)"').firstMatch(text);
    if (m != null) {
      try {
        final decoded = jsonDecode('"${m.group(1)}"');
        if (decoded is String && decoded.isNotEmpty) return decoded;
      } catch (_) {}
    }
    return text.isEmpty ? 'exit ${r.code}' : text;
  }

  /// Switches OpenCode's model (and variant) through its own session API, falling back to its `/models`
  /// picker when the session isn't known or the API refuses (returning `false`).
  Future<bool> _switchOpenCodeModel(
    String m,
    String paneId,
    ModelChoice choice, {
    String? effort,
    String? transcriptModel,
    String? transcriptEffort,
  }) async {
    final key = '$m/$paneId';
    final session = _openCodeSession(m, paneId);
    final ref = HarnessModels.splitOpenCodeModelRef(choice.id);
    if (session != null && ref != null) {
      final model = <String, Object?>{
        'id': ref.id,
        'providerID': ref.providerID,
        if (effort != null && effort.isNotEmpty) 'variant': effort,
      };
      try {
        final r = await _openCodeApi(m, 'POST', '/api/session/$session/model', {'model': model});
        final why = _openCodeWhy(r);
        if (why == null) {
          _pickedModels[key] = (label: choice.label, baseline: transcriptModel);
          if (effort != null && effort.isNotEmpty) {
            _pickedEfforts[key] = (level: effort, baseline: transcriptEffort);
          } else {
            _pickedEfforts[key] = (level: '', baseline: transcriptEffort);
          }
          notifyListeners();
          return true;
        }
        debugPrint('Switching OpenCode model on $key failed: $why');
      } catch (e) {
        debugPrint('Switching OpenCode model on $key failed: $e');
      }
    }
    final error = await sendChat(m, paneId, HarnessModels.configFor('opencode').pickerCommand);
    if (error != null) onError?.call(error);
    return false;
  }

  /// Changes OpenCode's reasoning variant for the session's current model, returning `false` when falling
  /// back to its `/models` picker.
  Future<bool> _switchOpenCodeEffort(
    String m,
    String paneId,
    String level, {
    String? transcriptEffort,
  }) async {
    final key = '$m/$paneId';
    final session = _openCodeSession(m, paneId);
    if (session != null) {
      try {
        final info = await _openCodeApi(m, 'GET', '/api/session/$session');
        final why = _openCodeWhy(info);
        if (why == null) {
          final data = (jsonDecode(info.out) as Map)['data'];
          final model = data is Map ? data['model'] : null;
          if (model is Map && model['id'] is String && model['providerID'] is String) {
            final r = await _openCodeApi(m, 'POST', '/api/session/$session/model', {
              'model': {
                'id': model['id'],
                'providerID': model['providerID'],
                if (level.isNotEmpty) 'variant': level,
              }
            });
            final postWhy = _openCodeWhy(r);
            if (postWhy == null) {
              _pickedEfforts[key] = (level: level, baseline: transcriptEffort);
              notifyListeners();
              return true;
            }
            debugPrint('Switching OpenCode effort on $key failed: $postWhy');
          }
        } else {
          debugPrint('Reading OpenCode session $session failed: $why');
        }
      } catch (e) {
        debugPrint('Switching OpenCode effort on $key failed: $e');
      }
    }
    final error = await sendChat(m, paneId, HarnessModels.configFor('opencode').pickerCommand);
    if (error != null) onError?.call(error);
    return false;
  }

  Future<String?> _switch(String m, String paneId, ModelSwitch sw, String cmd) async {
    final key = '$m/$paneId';
    if (_switches.containsKey(key)) return null;
    _switches[key] = sw;
    notifyListeners();
    _watchSwitch(m, paneId, sw).ignore(); // at once: sending returns only seconds after Claude asks
    final error = await sendChat(m, paneId, cmd);
    if (error != null) {
      _endSwitch(m, paneId, sw);
      return error;
    }
    sw
      ..sent = true
      ..quiet = 0;
    return null;
  }

  final _switches = <String, ModelSwitch>{};

  /// The switch of [paneId]'s model on its way. Nothing else may be sent to it meanwhile: a message's Enter
  /// would answer what Claude asks.
  ModelSwitch? modelSwitch(String m, String paneId) => _switches['$m/$paneId'];

  /// Sends the stop key to [paneId] on [m] via `terminal.interrupt`, falling back to `terminal.keys` for older cores.
  final _stopping = <String, DateTime>{};
  final _stoppingTimers = <String, Timer>{};
  final _heldQueues = <String>{};
  static const _stopGrace = Duration(seconds: 5);
  static const _stopAlertGrace = Duration(seconds: 15);

  /// Whether a stop request is currently in flight for [paneId] on [m].
  bool isStopping(String m, String paneId) => _stopping.containsKey('$m/$paneId');

  bool _justStopped(String m, String paneId) {
    final stoppedAt = _conns[m]?.stoppedAt;
    final at = stoppedAt?[paneId];
    if (at == null) return false;
    if (clock().difference(at) >= _stopAlertGrace) {
      stoppedAt!.remove(paneId);
      return false;
    }
    return true;
  }

  Future<void> stopAgent(String m, String paneId) async {
    final key = '$m/$paneId';
    if (_stopping.containsKey(key)) return;
    if (pressKeys == null && !isConnected(m)) return;
    _switches.remove(key);
    if (_sending[key]?.any((p) => p.queued) == true) _heldQueues.add(key);
    final now = clock();
    _stopping[key] = now;
    _conns[m]?.stoppedAt[paneId] = now;
    _stoppingTimers.remove(key)?.cancel();
    _stoppingTimers[key] = Timer(_stopGrace, () {
      _stoppingTimers.remove(key);
      if (!_disposed && _stopping.remove(key) != null) notifyListeners();
    });
    notifyListeners();
    final harness = snapshotOf(m)?.agentOf(paneId)?.name ?? '';
    final stopKeys = HarnessModels.configFor(harness).stopKeys;
    try {
      if (pressKeys != null) {
        await pressKeys!(stopKeys);
      } else {
        final link = linkOf(m);
        if (link == null) throw '${nameOf(m)} is not connected';
        if (link.methods.isEmpty || link.methods.contains('terminal.interrupt')) {
          try {
            await _terminalCall(m, paneId, 'terminal.interrupt', {'timeout': 5});
          } on HcError catch (e) {
            if (e.kind == 'method_not_found' || e.message.toLowerCase().contains('method not found')) {
              await _press(m, paneId, stopKeys);
            } else {
              rethrow;
            }
          }
        } else {
          await _press(m, paneId, stopKeys);
        }
      }
      if (!_disposed) {
        for (final f in _feeds[key]?.toList() ?? const <ChatFeed>[]) {
          f.poll();
        }
      }
    } catch (e) {
      _stoppingTimers.remove(key)?.cancel();
      _stopping.remove(key);
      if (!_disposed) {
        onError?.call('Could not stop agent: $e');
        notifyListeners();
      }
    } finally {
      if (!_disposed && snapshotOf(m)?.agentOf(paneId)?.status != 'working') {
        _stoppingTimers.remove(key)?.cancel();
        if (_stopping.remove(key) != null) notifyListeners();
      }
    }
  }

  /// Stands in for herdr-core in tests: the screen's text, and the keys pressed.
  @visibleForTesting
  Future<String> Function()? screenText;
  @visibleForTesting
  Future<void> Function(List<String> keys)? pressKeys;

  Future<Object?> _terminalCall(String m, String paneId, String method, [Map<String, Object?> more = const {}]) {
    final link = linkOf(m);
    if (link == null) throw '${nameOf(m)} is not connected';
    return link.call(method, {'terminal': addressOf(m, paneId), ...more}).timeout(const Duration(seconds: 15));
  }

  Future<String> _screenOf(String m, String paneId) async {
    if (screenText != null) return screenText!();
    return '${(await _terminalCall(m, paneId, 'terminal.read') as Map)['text'] ?? ''}';
  }

  Future<void> _press(String m, String paneId, List<String> keys) async {
    if (pressKeys != null) return pressKeys!(keys);
    await _terminalCall(m, paneId, 'terminal.keys', {'keys': keys});
  }

  /// Reads the screen until it says how [sw] went, keeping [ModelSwitch.prompt] as what it asks: it may be
  /// answered on the computer too.
  Future<void> _watchSwitch(String m, String paneId, ModelSwitch sw) async {
    final key = '$m/$paneId';
    while (true) {
      await Future.delayed(Duration(milliseconds: sw.prompt == null ? 500 : 2000));
      if (_disposed || _switches[key] != sw) return;
      final state = WidgetsBinding.instance.lifecycleState;
      if (sw.answering || (state != null && state != AppLifecycleState.resumed && state != AppLifecycleState.inactive)) {
        continue;
      }
      final turn = sw.turn;
      String? screen;
      try {
        screen = await _screenOf(m, paneId);
      } catch (e) {
        debugPrint('Reading the screen of $key failed: $e');
      }
      if (_disposed || _switches[key] != sw) return;
      if (sw.answering || turn != sw.turn) continue;
      if (snapshotOf(m)?.panes.any((p) => p.id == paneId) == false) return _endSwitch(m, paneId, sw);
      if (screen == null && sw.prompt != null) continue; // still there, as far as is known
      final prompt = screen == null ? null : ModelPrompt.parse(screen);
      if (prompt != null) {
        final news = !prompt.sameAs(sw.prompt);
        sw
          ..prompt = prompt
          ..asked = true
          ..quiet = 0;
        if (news) notifyListeners();
        continue;
      }
      if (sw.prompt != null) {
        sw.prompt = null;
        notifyListeners();
      }
      if (!sw.sent && !sw.asked) continue;
      if (!sw.sent && sw.effort != null) continue; // its effort can't go while `/model` is still being sent
      sw.quiet++;
      // Not on the first look: the words of a switch before this one may still be on the screen.
      final outcome = screen == null || sw.quiet < (sw.asked ? 2 : 3) ? null : sw.outcome(screen);
      if (outcome != null) {
        if (outcome.isNotEmpty) {
          if (sw is EffortSwitch) {
            _pickedEfforts[key] = (level: outcome, baseline: sw.baseline);
          } else {
            _pickedModels[key] = (label: outcome, baseline: sw.baseline);
            _pickedEfforts.remove(key); // each model has its own
          }
        }
        if (sw.effort case final level? when outcome.isNotEmpty) {
          _switches.remove(key); // the effort's takes its place at once, so what waits still does
          final ok = await switchEffort(m, paneId, level,
              transcriptEffort: sw.effortBaseline, harness: 'claude');
          if (!ok && !_disposed) onError?.call('The model changed, but not its effort.');
          return;
        }
        return _endSwitch(m, paneId, sw);
      }
      if (sw.quiet >= 16) {
        _endSwitch(m, paneId, sw);
        final unsent = sw.effort == null ? '' : ' Its effort was left as it was.';
        onError?.call("Couldn't tell whether the ${sw.what} changed.$unsent Check the terminal.");
        return;
      }
    }
  }

  void _endSwitch(String m, String paneId, ModelSwitch sw) {
    if (_switches['$m/$paneId'] != sw) return;
    _switches.remove('$m/$paneId');
    if (_disposed) return;
    if (snapshotOf(m) case final now? when isConnected(m)) _drainQueues(m, now, now); // what waited for it
    notifyListeners();
  }

  /// Answers what Claude asks about the switch in [paneId] with [option]. Enter is pressed only with that
  /// option seen marked on the screen. Null once it is, else why not.
  Future<String?> answerModelPrompt(String m, String paneId, String option) async {
    final sw = _switches['$m/$paneId'], asked = sw?.prompt;
    if (sw == null || asked == null || sw.answering) return null;
    sw.answering = true;
    notifyListeners();
    try {
      var now = ModelPrompt.parse(await _screenOf(m, paneId));
      if (now == null) return null; // answered on the computer
      final at = now.options.indexOf(option);
      if (!asked.sameAs(now) || at < 0) return 'Claude is asking something else now. Check the terminal.';
      if (at != now.selected) {
        await _press(m, paneId, List.filled((at - now.selected).abs(), at > now.selected ? 'down' : 'up'));
        for (var i = 0; i < 5 && now?.selected != at; i++) {
          await Future.delayed(const Duration(milliseconds: 200));
          now = ModelPrompt.parse(await _screenOf(m, paneId));
        }
        if (now == null || !asked.sameAs(now) || now.selected != at) return "Couldn't pick that. Answer in the terminal.";
      }
      await _press(m, paneId, ['enter']);
      sw
        ..prompt = null
        ..quiet = 0;
      return null;
    } catch (e) {
      return 'Not answered: $e';
    } finally {
      sw
        ..answering = false
        ..turn += 1;
      if (!_disposed) notifyListeners();
    }
  }

  /// Whether the agent in [paneId] on [machine] (or the active machine) is pinned: its `herdr.pinned`
  /// label, so every Herdr client shows it first.
  bool isPinned(String paneId, [String? machine]) =>
      snapshotOf(machine ?? this.machine)?.agentOf(paneId)?.pinned ?? false;

  /// Pins [paneId] on [machine] (or the active machine) to the top of the list, or unpins it (an empty
  /// label is no label).
  void setPinned(String paneId, bool on, [String? machine]) {
    final m = machine ?? this.machine;
    _label(m, paneId, 'herdr.pinned', on ? '1' : '');
    _rebuild(m);
    notifyListeners();
  }

  /// Whether the agent in [paneId] on [machine] (or the active machine) has its last turn read (true) or
  /// not (false, done); null while there's no finished turn to read or mark unread.
  bool? isRead(String paneId, [String? machine]) {
    final m = machine ?? this.machine;
    final t = _conns[m]?.terminals[paneId];
    final status = snapshotOf(m)?.agentOf(paneId)?.status;
    if (status == 'done') return false;
    if (status == 'idle' && t?['turn'] is int && t!['turn'] > 0) return true;
    return null;
  }

  /// Marks [paneId]'s last turn on [machine] (or the active machine) read, or unread: `herdr.seen` at
  /// its turn, or one below it, as Herdr's mark unread does.
  void setRead(String paneId, bool read, [String? machine]) {
    final m = machine ?? this.machine;
    final turn = _conns[m]?.terminals[paneId]?['turn'];
    if (turn is! int) return;
    _label(m, paneId, 'herdr.seen', '${read ? turn : turn - 1}');
    _rebuild(m);
    notifyListeners();
  }

  // --- Hibernation (compatible with herdr-agents-plus's `hibernate.*` / `resume.*` labels) ---

  static const hibernateCmdLabel = 'hibernate.cmd';
  static const hibernateTitleLabel = 'hibernate.title';
  static const hibernateAtLabel = 'hibernate.at';
  static const resumeAgentLabel = 'resume.agent';
  static const resumeSessionLabel = 'resume.session';
  static const resumePidLabel = 'resume.pid';
  static const resumeArgsLabel = 'resume.args';
  static const hibernateHourSteps = [0, 1, 4, 12];

  static const hibernateAgents = <String, ({String name, String app, String resume})>{
    'claude': (name: 'Claude Code', app: 'claude-code', resume: 'claude {args} --resume {id}'),
    'codex': (name: 'Codex', app: 'codex', resume: 'codex resume {args} {id}'),
    'agy': (name: 'Antigravity', app: 'antigravity', resume: 'agy {args} --conversation {id}'),
    'opencode': (name: 'OpenCode', app: 'opencode', resume: 'opencode {args} --session {id}'),
  };

  /// Reconstructs the resume command from a terminal's labels, or null if it isn't hibernated.
  static String? hibernatedCommand(Map? labels) {
    if (labels == null) return null;
    final explicit = '${labels[hibernateCmdLabel] ?? ''}'.trim();
    if (explicit.isNotEmpty) return explicit;
    final agent = hibernateAgents['${labels[resumeAgentLabel] ?? ''}'];
    if (agent == null) return null;
    final id = '${labels[resumeSessionLabel] ?? ''}';
    final args = '${labels[resumeArgsLabel] ?? ''}';
    if (!RegExp(r'^[\w-]+$').hasMatch(id) || !RegExp(r'^[\w.:/= -]*$').hasMatch(args)) return null;
    return agent.resume
        .replaceAll('{args}', args)
        .replaceAll('{id}', id)
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  static const _claudeSessionTitlesCmd =
      r'cfg="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"'
      '\n'
      r'if [ -n "${2:-}" ] && [ -r "/proc/$2/environ" ]; then'
      '\n'
      r'  v="$(tr "\0" "\n" < "/proc/$2/environ" 2>/dev/null | sed -n "s/^CLAUDE_CONFIG_DIR=//p" | head -n 1)"'
      '\n'
      r'  [ -n "$v" ] && cfg="$v"'
      '\n'
      r'fi'
      '\n'
      r'for k in customTitle aiTitle; do grep -ohE "\"$k\":\"([^\"\\]|\\.)*\"" "$cfg"/projects/*/"$1".jsonl 2>/dev/null | tail -n 1; done';

  static const _claudeProbeCmd =
      r'if ps -o stat=,comm= --ppid 1 >/dev/null 2>&1; then'
      '\n'
      r'  ps -o stat=,comm= --ppid "$1" 2>/dev/null | sed "s/^/child /"'
      '\n'
      r'else'
      '\n'
      r'''  ps -eo pid=,ppid=,stat=,comm= 2>/dev/null | awk -v p="$1" '$2 == p { print "child", $3, $4 }' '''
      '\n'
      r'fi'
      '\n'
      r'cfg="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"'
      '\n'
      r'if [ -r "/proc/$1/environ" ]; then'
      '\n'
      r'  v="$(tr "\0" "\n" < "/proc/$1/environ" 2>/dev/null | sed -n "s/^CLAUDE_CONFIG_DIR=//p" | head -n 1)"'
      '\n'
      r'  [ -n "$v" ] && cfg="$v"'
      '\n'
      r'fi'
      '\n'
      r'for f in "$cfg"/projects/*/"$2".jsonl; do'
      '\n'
      r'  [ -s "$f" ] && echo saved && grep -qE "\"type\":\"tool_use\",\"id\":\"[^\"]*\",\"name\":\"(ScheduleWakeup|CronCreate)\"" "$f" 2>/dev/null && echo timer'
      '\n'
      r'done; true';

  int _hibernateHours = 0;
  int get hibernateHours => _hibernateHours;
  Timer? _hibernateTimer;
  bool _hibernateBusy = false;
  final _waking = <String, DateTime>{};
  final Set<String> _hibernating = {};
  static const _wakeAlertGrace = Duration(seconds: 15);

  @visibleForTesting
  DateTime Function() clock = DateTime.now;

  bool _justWoke(String m, String paneId) {
    final wokeAt = _conns[m]?.wokeAt;
    final at = wokeAt?[paneId];
    if (at == null) return false;
    if (clock().difference(at) >= _wakeAlertGrace) {
      wokeAt!.remove(paneId);
      return false;
    }
    return true;
  }

  void setHibernateHours(int hours) {
    if (!hibernateHourSteps.contains(hours) || _hibernateHours == hours) return;
    _hibernateHours = hours;
    SharedPreferences.getInstance().then((p) => p.setInt('hibernate_hours', hours));
    notifyListeners();
  }

  /// All hibernated agents across connected machines: `(machine, snapshot, hibernated)`.
  List<(String, SessionSnapshot, HibernatedAgent)> get allHibernated => [
        for (final m in _machines)
          if (!_off.contains(m) && (parentOf(m) == null || !_off.contains(parentOf(m)!)))
            if (snapshotOf(m) case final s?)
              for (final h in s.hibernated) (m, s, h),
      ];

  HibernatedAgent? hibernatedOf(String paneId, [String? machine]) =>
      snapshotOf(machine ?? this.machine)?.hibernatedOf(paneId);

  bool isWaking(String paneId, [String? machine]) {
    final m = machine ?? this.machine;
    final at = _waking['$m/$paneId'];
    if (at == null) return false;
    if (DateTime.now().difference(at).inSeconds >= 15) {
      _waking.remove('$m/$paneId');
      return false;
    }
    if (snapshotOf(m)?.agentOf(paneId) != null) {
      _waking.remove('$m/$paneId');
      return false;
    }
    return true;
  }

  /// Whether [paneId] can be hibernated right now (live idle/done Claude Code).
  bool canHibernate(String paneId, [String? machine]) {
    final m = machine ?? this.machine;
    final t = _conns[m]?.terminals[paneId];
    if (t == null || t['state'] == 'finished') return false;
    final status = _statusOf(t);
    if (status != 'idle' && status != 'done') return false;
    final fg = t['foreground'] as Map?;
    final app = '${(t['status'] as Map?)?['app'] ?? ''}';
    return fg?['name'] == 'claude' || app == 'claude-code';
  }

  void _clearHibernateLabels(String m, String paneId) {
    final link = linkOf(m);
    if (link == null) {
      _conns[m]?.clearingHibernate.remove(paneId);
      return;
    }
    final t = _conns[m]?.terminals[paneId];
    final change = {hibernateCmdLabel: '', hibernateTitleLabel: '', hibernateAtLabel: ''};
    if (t != null) {
      final labels = {...?(t['labels'] as Map?)}..remove(hibernateCmdLabel)..remove(hibernateTitleLabel)..remove(hibernateAtLabel);
      t['labels'] = labels;
    }
    link
        .call('terminal.label', {'terminal': addressOf(m, paneId), 'labels': change})
        .catchError((_) {})
        .whenComplete(() => _conns[m]?.clearingHibernate.remove(paneId));
  }

  Future<void> _fetchHibernatedTitle(String m, String session) async {
    try {
      final res = await _exec(m, ['sh', '-c', _claudeSessionTitlesCmd, 'sh', session], timeout: 10);
      final line = res.out.split('\n').firstWhere((l) => l.trim().isNotEmpty, orElse: () => '');
      if (line.isEmpty || _disposed) return;
      final decoded = jsonDecode('{$line}');
      if (decoded is Map && decoded.values.isNotEmpty) {
        final title = '${decoded.values.first}';
        if (title.isNotEmpty && _conns[m] != null) {
          _conns[m]!.hibernateTitles[session] = title;
          _rebuild(m);
          notifyListeners();
        }
      }
    } catch (_) {}
  }

  /// Stops showing [paneId] as hibernated. Its conversation stays on disk.
  Future<void> forgetHibernated(String paneId, [String? machine]) async {
    final m = machine ?? this.machine;
    final keys = [
      hibernateCmdLabel,
      hibernateTitleLabel,
      hibernateAtLabel,
      resumeAgentLabel,
      resumeSessionLabel,
      resumePidLabel,
      resumeArgsLabel,
    ];
    final t = _conns[m]?.terminals[paneId];
    if (t != null) {
      final labels = {...?(t['labels'] as Map?)};
      for (final k in keys) {
        labels.remove(k);
      }
      t['labels'] = labels;
    }
    _rebuild(m);
    notifyListeners();
    try {
      await _core(
        'forget hibernated agent',
        m,
        'terminal.label',
        {'terminal': addressOf(m, paneId), 'labels': {for (final k in keys) k: ''}},
      );
    } catch (_) {}
  }

  /// Types the hibernated agent's resume command into its idle shell. Returns null on success, or why it failed.
  Future<String?> wakeAgent(String paneId, [String? machine]) async {
    final m = machine ?? this.machine;
    final h = hibernatedOf(paneId, m);
    if (h == null) return 'not hibernated';
    final key = '$m/$paneId';
    if (isWaking(paneId, m)) return null;
    final started = DateTime.now();
    _waking[key] = started;
    notifyListeners();
    String? why;
    try {
      final info = await _terminalCall(m, paneId, 'terminal.get') as Map?;
      if (info == null) {
        why = 'terminal not found';
      } else if (info['status'] is Map) {
        if (_waking[key] == started) {
          _waking.remove(key);
          notifyListeners();
        }
        return null;
      } else if ((info['foreground'] as Map?)?['pid'] != info['pid']) {
        why = 'its shell is busy';
      } else {
        final cmd = hibernatedCommand(info['labels'] as Map?) ?? h.command;
        final link = linkOf(m);
        if (link == null) {
          why = '${nameOf(m)} is not connected';
        } else {
          _conns[m]?.wokeAt[paneId] = clock();
          await link.call('terminal.send', {'terminal': addressOf(m, paneId), 'text': cmd});
        }
      }
    } catch (e) {
      why = _parseError(e);
    }
    if (why != null) {
      _conns[m]?.wokeAt.remove(paneId);
      if (_waking[key] == started) {
        _waking.remove(key);
        notifyListeners();
      }
      onError?.call('Agent not woken: $why');
    } else {
      // Clear the spinner if status hasn't arrived within 15s.
      Timer(const Duration(seconds: 15), () {
        if (_waking[key] == started) {
          _waking.remove(key);
          if (!_disposed) notifyListeners();
        }
      });
    }
    return why;
  }

  /// What the person typed on Claude Code's prompt line, stripping dim suggestions (`ESC[2m`).
  static String _claudePromptTyped(String raw) {
    final withoutDim = raw.replaceAll(RegExp(r'\x1b\[2m[^\x1b]*'), '');
    final lines = withoutDim
        .split(RegExp(r'\r?\n'))
        .map((x) => x.replaceAll(RegExp(r'\x1b\[[^A-Za-z]*[A-Za-z]'), ''));
    final prompt = lines.lastWhere((x) => x.startsWith('❯'), orElse: () => '?');
    return prompt == '?' ? '?' : prompt.substring(1);
  }

  /// Hibernates an idle Claude Code pane, keeping its shell and saving `hibernate.*` labels so it can be woken.
  /// Returns null on success, or why it was left running.
  Future<String?> hibernateAgent(
    String paneId, {
    String? machine,
    bool auto = false,
    Duration idleFor = Duration.zero,
  }) async {
    final m = machine ?? this.machine;
    final key = '$m/$paneId';
    if (!_hibernating.add(key)) return null;
    String? why;
    try {
      final info = await _terminalCall(m, paneId, 'terminal.get') as Map?;
      final fg = info?['foreground'] as Map?;
      final pid = info?['pid'];
      final fgPid = fg?['pid'];
      if (info == null || fg?['name'] != 'claude' || fgPid == null || fgPid == pid) {
        why = 'it has no shell to go back to';
      } else {
        final sRes = await _exec(
          m,
          [
            'sh',
            '-c',
            r'cfg="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"'
                '\n'
                r'if [ -r "/proc/$1/environ" ]; then'
                '\n'
                r'  v="$(tr "\0" "\n" < "/proc/$1/environ" 2>/dev/null | sed -n "s/^CLAUDE_CONFIG_DIR=//p" | head -n 1)"'
                '\n'
                r'  [ -n "$v" ] && cfg="$v"'
                '\n'
                r'fi'
                '\n'
                r'cat "$cfg/sessions/$1.json"',
            'sh',
            '$fgPid',
          ],
          timeout: 10,
        );
        if (sRes.code != 0 || sRes.out.trim().isEmpty) {
          why = 'its session is unknown';
        } else {
          final s = jsonDecode(sRes.out) as Map;
          final sessionId = '${s['sessionId'] ?? ''}';
          final updatedAt = (s['statusUpdatedAt'] as num?)?.toInt() ?? 0;
          final now = DateTime.now().millisecondsSinceEpoch;
          if (s['status'] != 'idle' || (idleFor > Duration.zero && now - updatedAt < idleFor.inMilliseconds)) {
            why = 'it isn\'t idle';
          } else {
            final probe = (await _exec(m, ['sh', '-c', _claudeProbeCmd, 'sh', '$fgPid', sessionId], timeout: 10)).out;
            if (RegExp(r'^child [^Z]\S*\s+(ba|z|fi|da)?sh$', multiLine: true).hasMatch(probe)) {
              why = 'a command it started is still running';
            } else if (!RegExp(r'^saved$', multiLine: true).hasMatch(probe)) {
              why = 'it has no conversation yet';
            } else if (auto && RegExp(r'^timer$', multiLine: true).hasMatch(probe)) {
              why = 'it uses timers';
            } else {
              final screen = '${(await _terminalCall(m, paneId, 'terminal.read') as Map?)?['text'] ?? ''}';
              final screenLines = screen.split('\n');
              final promptIdx = screenLines.lastIndexWhere((x) => x.startsWith('❯'));
              if (promptIdx == -1) {
                why = 'it\'s asking something';
              } else {
                final promptText = screenLines[promptIdx].substring(1).trim();
                var hasDraft = false;
                if (promptText.isNotEmpty) {
                  // Check with colors so Claude's dim suggestion doesn't count as a draft.
                  final paint = await _exec(
                    m,
                    // On its own machine, where its address has no machine's name before it.
                    [
                      'sh',
                      '-c',
                      '${HcLink.find}'
                          r'if command -v timeout >/dev/null 2>&1; then timeout 1 "$p" attach --observe "$1" </dev/null;'
                          r' elif command -v gtimeout >/dev/null 2>&1; then gtimeout 1 "$p" attach --observe "$1" </dev/null;'
                          r' else "$p" attach --observe "$1" </dev/null & op=$!; (sleep 1; kill "$op" 2>/dev/null) & wait "$op" 2>/dev/null; fi; true',
                      'sh',
                      paneId,
                    ],
                    timeout: 10,
                  );
                  final typed = _claudePromptTyped(paint.out);
                  // Unread, it may be a draft: quitting would lose it.
                  if (typed == '?') why = 'its prompt could not be read';
                  hasDraft = typed.trim().isNotEmpty;
                }
                if (why != null) {
                  // Left running.
                } else if (hasDraft) {
                  why = 'its prompt has unsent text';
                } else if (auto && _watching(m) && selectedPaneId == paneId) {
                  why = 'it has the focus';
                } else {
                  await _exec(m, ['kill', '-TERM', '$fgPid'], timeout: 10);
                  var exited = false;
                  for (var i = 0; i < 40; i++) {
                    final alive = await _exec(m, ['sh', '-c', r'kill -0 "$1" 2>/dev/null', 'sh', '$fgPid'], timeout: 5);
                    if (alive.code != 0) {
                      exited = true;
                      break;
                    }
                    await Future.delayed(const Duration(milliseconds: 250));
                  }
                  if (!exited) {
                    why = 'it didn\'t quit';
                  } else {
                    await Future.delayed(const Duration(milliseconds: 300));
                    final after = '${(await _terminalCall(m, paneId, 'terminal.read', {'lines': 40}) as Map?)?['text'] ?? ''}';
                    final tail = after.split('Resume this session with:').last.replaceAll('\n', '');
                    final match = RegExp(r'^\s*(claude .*?--resume [0-9a-f-]{36})').firstMatch(tail)?.group(1);
                    final cmd = (match != null && match.endsWith(sessionId)) ? match : 'claude --resume $sessionId';
                    final title = '${s['name'] ?? info['title'] ?? ''}';
                    final at = '${DateTime.now().millisecondsSinceEpoch}';
                    final labels = {
                      hibernateCmdLabel: cmd,
                      hibernateTitleLabel: title,
                      hibernateAtLabel: at,
                    };
                    final (link, prefix) = _route(m);
                    if (link == null) {
                      why = '${nameOf(parentOf(m) ?? m)} is not connected';
                    } else {
                      try {
                        await link.call('terminal.label', {'terminal': '$prefix$paneId', 'labels': labels});
                        final t = _conns[m]?.terminals[paneId];
                        if (t != null) t['labels'] = {...?(t['labels'] as Map?), ...labels};
                        _rebuild(m);
                        notifyListeners();
                      } catch (e) {
                        debugPrint('terminal.label on $m failed: $e');
                        why = _parseError(e);
                      }
                    }
                  }
                }
              }
            }
          }
        }
      }
    } catch (e) {
      why = _parseError(e);
    } finally {
      _hibernating.remove(key);
    }
    if (why != null && !auto) {
      final title = _conns[m]?.terminals[paneId]?['title'] ?? paneId;
      onError?.call('Agent left running ($title): $why.');
    }
    return why;
  }

  /// When each agent (`machine/pane`) was last left running, so it isn't asked again every minute.
  final _hibernateTried = <String, DateTime>{};
  static const _hibernateRetry = Duration(minutes: 15);

  @visibleForTesting
  void autoHibernateForTesting() => _autoHibernateTick();

  /// Asks only about agents that can be due by what's already here: each question is a call to the machine, which
  /// out of sight opens a session of its own ([QuietLink]).
  void _autoHibernateTick() {
    if (_hibernateHours <= 0 || _hibernateBusy || _disposed) return;
    final idleFor = Duration(hours: _hibernateHours);
    final targets = <(String, String)>[];
    final now = DateTime.now();
    for (final m in _machines) {
      if (_off.contains(m) || (parentOf(m) != null && _off.contains(parentOf(m)!))) continue;
      final c = _conns[m];
      if (c == null || !c.connected) continue;
      final all = c.terminals.entries.where((e) => e.value['state'] != 'finished').toList();
      for (final entry in all) {
        final address = entry.key;
        final t = entry.value;
        if (address.isEmpty || !canHibernate(address, m)) continue;
        final since = t['status_ms'];
        if (since is int && now.millisecondsSinceEpoch - since < idleFor.inMilliseconds) continue;
        final tried = _hibernateTried['$m/$address'];
        if (tried != null && now.difference(tried) < _hibernateRetry) continue;
        final labels = t['labels'] as Map?;
        if ('${labels?['herdr.pinned'] ?? ''}'.isNotEmpty) continue;
        if (_watching(m) && selectedPaneId == address) continue;
        if (all.any((child) => child.value['parent'] == address || '${child.value['parent'] ?? ''}'.endsWith('/$address'))) {
          continue;
        }
        targets.add((m, address));
      }
    }
    if (targets.isEmpty) return;
    _hibernateBusy = true;
    () async {
      try {
        for (final (m, address) in targets) {
          if (_disposed) break;
          final why = await hibernateAgent(address, machine: m, auto: true, idleFor: idleFor);
          why == null ? _hibernateTried.remove('$m/$address') : _hibernateTried['$m/$address'] = DateTime.now();
        }
      } finally {
        _hibernateBusy = false;
      }
    }();
  }

  /// Opens the system notification settings for this application on Android.
  void openNotificationSettings() => _native('openNotificationSettings');

  /// Opens battery optimization settings on Android.
  void askBattery() => _native('askBattery');

  /// Checks whether battery optimization is ignored on Android.
  Future<bool> isIgnoringBatteryOptimizations() async {
    if (!Platform.isAndroid) return true;
    try {
      final res = await _android.invokeMethod<bool>('isIgnoringBatteryOptimizations');
      return res ?? true;
    } catch (_) {
      return true;
    }
  }

  VolumeKeys get volumeKeys => _volumeKeys;

  void setVolumeKeys(VolumeKeys v) {
    _volumeKeys = v;
    SharedPreferences.getInstance().then((p) => p.setString('volume_keys', v.name));
    notifyListeners();
  }

  bool get pinchZoom => _pinchZoom;

  void setPinchZoom(bool v) {
    _pinchZoom = v;
    SharedPreferences.getInstance().then((p) => p.setBool('pinch_zoom', v));
    notifyListeners();
  }

  bool get hideMessageTerminal => _hideMessageTerminal;

  void setHideMessageTerminal(bool v) {
    _hideMessageTerminal = v;
    SharedPreferences.getInstance().then((p) => p.setBool('hide_message_terminal', v));
    notifyListeners();
  }

  EnterBehavior get enterBehavior => _enterBehavior;

  void setEnterBehavior(EnterBehavior v) {
    _enterBehavior = v;
    SharedPreferences.getInstance().then((p) => p.setString('enter_behavior', v.name));
    notifyListeners();
  }

  /// Reads the saved settings, without writing them back. The first launch turns alerts on and asks
  /// for the permissions they need. The machine on screen last time stays off if it was disconnected.
  void load(SharedPreferences p) {
    _prefs = p;
    _fontSize = p.getDouble('terminal_font_size') ?? _fontSize;
    final seed = p.getInt('theme_seed');
    if (seed != null) _seed = Color(seed);
    _brightness = Brightness.values.asNameMap()[p.getString('theme_mode')];
    final savedLocale = p.getString('app_locale');
    _locale = savedLocale != null &&
            AppLocalizations.supportedLocales.any((l) => l.languageCode == savedLocale)
        ? Locale(savedLocale)
        : null;
    _sendLabels();
    _volumeKeys = VolumeKeys.values.asNameMap()[p.getString('volume_keys')] ?? VolumeKeys.fontSize;
    _pinchZoom = p.getBool('pinch_zoom') ?? true;
    _hideMessageTerminal = p.getBool('hide_message_terminal') ?? false;
    _enterBehavior = EnterBehavior.values.asNameMap()[p.getString('enter_behavior')] ?? EnterBehavior.newline;
    _muted = (p.getStringList('muted_panes') ?? []).toSet();
    if (p.getStringList('last_new') case [final m, final space, final agent]) {
      _lastNew = (machine: m, space: space, agent: agent);
    }
    _aloud = (p.getStringList('read_aloud_panes') ?? []).toSet();
    _chatByDefault = p.getBool('chat_by_default') ?? true;
    _chatOptions = ChatOptions(
      thinking: p.getBool('chat_thinking') ?? true,
      events: p.getBool('chat_events') ?? true,
      rail: p.getBool('chat_rail') ?? true,
      textScale: p.getDouble('chat_text_scale') ?? 1,
    );
    _otherView = (p.getStringList('other_view_panes') ?? []).toSet();
    final alerts = p.getBool('background_alerts');
    alerts == null ? setAlerts(true) : _alerts = alerts;
    _alertBlocked = p.getBool('alert_blocked') ?? true;
    _alertFinished = p.getBool('alert_finished') ?? true;
    _alertSound = p.getBool('alert_sound') ?? true;
    _alertDesktop = p.getBool('alert_desktop') ?? true;
    _filesSeen
      ..clear()
      ..addAll(p.getStringList('files_seen') ?? const <String>[]);
    _fileTimes
      ..clear()
      ..addEntries([
        for (final e in p.getStringList('file_times') ?? const <String>[])
          MapEntry(e.substring(e.indexOf(' ') + 1), int.parse(e.substring(0, e.indexOf(' ')))),
      ]);
    // Machines are SSH targets now; the bridge's `herdr_machines` (host:port) are left behind.
    setMachines(p.getStringList('hc_machines') ?? [], p.getStringList('hc_machine_names') ?? [],
        p.getStringList('hc_machines_off') ?? []);
    _hostKeys = _pairs(p.getStringList('ssh_host_keys') ?? []);
    _spaceColors = _pairs(p.getStringList('space_colors') ?? []);
    _spaceOrder = {};
    final rawOrder = p.getString('space_order');
    if (rawOrder != null) {
      try {
        final decoded = jsonDecode(rawOrder);
        if (decoded is Map) {
          for (final e in decoded.entries) {
            if (e.key is String && e.value is List) {
              _spaceOrder[e.key as String] = [for (final id in e.value as List) '$id'];
            }
          }
        }
      } catch (_) {}
    }
    _groupBySpace = p.getBool('agents_group_by_space') ?? false;
    final savedHours = p.getInt('hibernate_hours') ?? 0;
    _hibernateHours = hibernateHourSteps.contains(savedHours) ? savedHours : 0;
    _spaceIcons = _decodeStringMap(p.getString('space_icons'));
    _spaceImages = {};
    for (final e in _decodeStringMap(p.getString('space_icon_images')).entries) {
      try {
        final bytes = base64.decode(e.value);
        if (bytes.isNotEmpty) _spaceImages[e.key] = bytes;
      } catch (_) {}
    }
    _agentIcons = _decodeStringMap(p.getString('agent_icons'));
    final active = p.getString('hc_active');
    _machine = active != null && _machines.contains(active) ? active : _machines.firstOrNull ?? '';
    _machines.forEach(_restore);
  }

  /// Opens the connections, once the saved state is loaded.
  void start() {
    _started = true;
    warmAgentIcons();
    warmAlertSounds();
    _watchLinuxTheme();
    _startDiscoveryTimer();
    _hibernateTimer?.cancel();
    _hibernateTimer = Timer.periodic(const Duration(minutes: 1), (_) => _autoHibernateTick());
    if (_alerts) _native('askPermissions');
    notifyListeners();
  }

  bool _statusSent = false;
  (String, String)? _lastStatus;

  /// Every state change passes here, so the connections and the ongoing notification always mirror it.
  @override
  void notifyListeners() {
    super.notifyListeners();
    _sync();
    final on = _machines
        .where((m) => !_off.contains(m) && (parentOf(m) == null || !_off.contains(parentOf(m)!)))
        .toList();
    if (!_alerts || on.isEmpty) {
      if (!_statusSent || _lastStatus != null) {
        _statusSent = true;
        _lastStatus = null;
        _native('status');
      }
      return;
    }
    // The title says what matters most across every machine; the text, a line per machine.
    final agents = [for (final m in on.where(isConnected)) ..._agentsShown(m)];
    final blocked = agents.where((a) => a.status == 'blocked').length;
    final working = agents.where((a) => a.status == 'working').length;
    final monitoring = agents.where((a) => a.status == 'monitoring').length;
    final t = l10n;
    final title = !on.any(isConnected)
        ? t.commonReconnecting
        : blocked > 0
            ? t.notifAgentsNeedYou(blocked)
            : working > 0
                ? t.notifAgentsWorking(working)
                : monitoring > 0
                    ? t.notifAgentsMonitoring(monitoring)
                    : agents.isEmpty
                        ? t.notifNoAgentsRunning
                        : t.notifAllAgentsIdle;
    final text = [
      for (final m in on) '${nameOf(m)}: ${isConnected(m) ? summaryOf(m) : errorOf(m) ?? t.notifReconnecting}'
    ].join('\n');
    final next = (title, text);
    if (!_statusSent || _lastStatus != next) {
      _statusSent = true;
      _lastStatus = next;
      _native('status', {'title': title, 'text': text});
    }
  }

  /// Dials every saved machine that isn't off and has no link (nor an attempt or a retry pending). A machine
  /// another one's core reaches comes with that one's link.
  void _sync() {
    if (!_started || _disposed || _asleep) return;
    for (final m in _machines) {
      final c = _conns.putIfAbsent(m, _Conn.new);
      if (parentOf(m) == null && !_off.contains(m) && c.link == null && !c.dialing && c.retry == null) _open(m, c);
    }
  }

  /// Trusts a host's key the first time, and only that key afterwards.
  bool _trust(String target, String fingerprint) {
    final known = _hostKeys[target];
    if (known != null) return known == fingerprint;
    _hostKeys = {..._hostKeys, target: fingerprint};
    _prefs?.setStringList('ssh_host_keys', [for (final e in _hostKeys.entries) '${e.key}=${e.value}']);
    return true;
  }

  /// Forgets [m]'s host key, so the next connection trusts the one it shows (after the machine was reinstalled).
  void forgetHostKey(String m) {
    _hostKeys = {..._hostKeys}..remove(m);
    _prefs?.setStringList('ssh_host_keys', [for (final e in _hostKeys.entries) '${e.key}=${e.value}']);
    _conns[m]?.failure = null;
    _close(m);
    notifyListeners();
  }

  Future<void> _open(String m, _Conn c) async {
    c.dialing = true;
    final attempt = c.attempt = Object();
    HcLink? link;
    try {
      // Without a timeout, an attempt made while the network is down can hang and never retry; one that
      // answers after it is closed.
      final opening = dial != null
          ? dial!(m)
          : m == 'local'
          ? HcLink.local()
          : HcLink.open(m, _key ??= _loadKey(), (fp) => _trust(m, fp), onBanner: (text) {
              final url = RegExp(r'https://\S+').firstMatch(text)?[0];
              if (url == null || c.attempt != attempt) return;
              c
                ..approve = url
                ..failure = "Tailscale wants this phone approved: tap Approve on the machine's page";
              notifyListeners();
            });
      // A login held for approval gets 10 minutes for it.
      HcLink giveUp() {
        opening.then((l) => l.dispose()).ignore();
        throw TimeoutException('connect', const Duration(seconds: 60));
      }

      link = await opening.timeout(const Duration(seconds: 60),
          onTimeout: () => c.approve == null ? giveUp() : opening.timeout(const Duration(minutes: 10), onTimeout: giveUp));
      c.approve = null;
      if (c.attempt != attempt) return link.dispose(); // closed or redialed meanwhile
      c.link = link;
      final listening = await _listen(m, c, link, ready: () => c
        ..dialing = false
        ..connected = true
        ..failure = null
        ..hostKeyError = false
        ..fails = 0);
      if (!listening) return; // closed meanwhile: _close disposed it
      final dropped = link;
      link.done.then((why) => _dropped(m, c, dropped, why));
      await _discover(m);
      await _fetchLayouts(m);
      if (_quiet) return _retune(m).ignore(); // dialed again out of sight
      checkFileSkill(m).ignore();
      await _fetchUsage(m);
    } catch (e) {
      link?.dispose();
      if (c.attempt != attempt) return;
      final held = c.approve != null;
      c.approve = null;
      final text = '$e'.toLowerCase();
      c.hostKeyError = !held && m != 'local' && (text.contains('hostkey') || text.contains('host key'));
      c.failure = held && e is TimeoutException ? "This phone wasn't approved in Tailscale in time" : _words(m, e);
      debugPrint('Could not connect to $m: $e');
      _dropped(m, c, link, null);
    }
  }

  /// [e], a failed connection to [m], in words the user can act on.
  String _words(String m, Object e) {
    final host = m.substring(m.lastIndexOf('@') + 1).split(':').first;
    if (m == 'local') return e is HcError ? e.message : "Can't run herdr-core here: $e";
    final text = '$e';
    final low = text.toLowerCase();
    if (e is TimeoutException) return 'No answer from $host: is it on, and are this device and it both on Tailscale?';
    if (low.contains('hostkey') || low.contains('host key')) {
      return "$host's host key changed. If it was reinstalled, forget its key on its page and connect again";
    }
    if (low.contains('auth')) return "$host didn't accept this phone's key: copy the login command from its page and run it there";
    if (low.contains('not installed')) return 'herdr-core is not installed on $host';
    if (e is SocketException) {
      final os = '${e.message} ${e.osError?.message}'.toLowerCase();
      if (os.contains('refused')) return 'Nothing answers on $host\'s SSH port: is SSH on there?';
      if (os.contains('lookup') || os.contains('resol') || os.contains('no address')) {
        return "Can't find $host: check the address, or that Tailscale is on";
      }
      if (os.contains('unreachable')) return "No route to $host: check this device's network and Tailscale";
      return "Can't reach $host: ${e.osError?.message ?? e.message}";
    }
    return "Can't reach $host: $text";
  }

  /// Retries in 3 s, doubling with each failure in a row up to about 3 min (24 s while the app is on screen), so a machine that's asleep or
  /// off the network doesn't keep the phone awake; unless [m] was closed or reopened meanwhile. Out of sight
  /// (alerts on), one that has failed three times in a row waits instead for a network ([networkBack]), for a
  /// try every 15 min, or for the app to be back.
  void _dropped(String m, _Conn c, HcLink? link, String? why) {
    if (c.link != link || _disposed) return;
    if (why != null && c.connected) c.failure = _words(m, why);
    c
      ..attempt = null
      ..link = null
      ..dialing = false
      ..connected = false;
    for (final x in _machines.where((x) => parentOf(x) == m)) {
      _conns[x]?.connected = false;
    }
    final seen = WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    c.retry = Timer(Duration(seconds: 3 << c.fails.clamp(0, seen ? 3 : 6)), () {
      c.fails++;
      // Left set, so [_sync] passes it by until something closes it and dials again.
      if (c.fails >= 3 && WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) return _retryLater();
      c.retry = null;
      _sync();
    });
    notifyListeners();
  }

  Timer? _later;

  /// For what no network says: a computer that woke up, a signal that came back to a network never lost. The
  /// timer stands still while the phone sleeps, so Android is asked for an alarm too.
  void _retryLater() {
    const wait = Duration(minutes: 15);
    _native('retryIn', {'ms': wait.inMilliseconds});
    _later?.cancel();
    _later = Timer(wait, () => _retryWaiting(tries: 1));
  }

  /// The phone has a network it didn't: whatever waits to be dialed is dialed now, and a link, which could
  /// take minutes to notice, is asked whether it's still there.
  @visibleForTesting
  void networkBack() {
    for (final m in _machines) {
      if (_conns[m]?.link case final link? when parentOf(m) == null) link.check().ignore();
    }
    _retryWaiting(tries: 3);
  }

  /// Dials the machines waiting for a retry, [tries] times each before they wait again out of sight.
  void _retryWaiting({required int tries}) {
    _later?.cancel();
    if (_asleep || _disposed) return;
    var any = false;
    for (final m in _machines) {
      final c = _conns[m];
      if (c == null || c.retry == null || c.dialing || c.link != null || parentOf(m) != null || _off.contains(m)) continue;
      _close(m);
      c.fails = 3 - tries;
      any = true;
    }
    if (any) notifyListeners();
  }

  /// In place of dialing a machine.
  @visibleForTesting
  Future<HcLink> Function(String m)? dial;

  /// Closes [m]'s connection; [_sync] reopens it unless [m] is off.
  void _close(String m) {
    final c = _conns[m];
    if (c == null) return;
    c.retry?.cancel();
    c.retry = null;
    c.fails = 0;
    c.dialing = false;
    c.attempt = null;
    c.feed = null;
    final link = c.link;
    c.link = null;
    link?.dispose();
    c.connected = false;
  }

  /// Tries [m] again now rather than when its retry is due.
  void redial(String m) {
    if (parentOf(m) case final p?) {
      _discover(p);
      return;
    }
    _conns[m]?.failure = null;
    _close(m);
    notifyListeners();
  }

  /// The link that reaches [m]'s terminals now, and [pane]'s address through it, for a terminal stream.
  HcLink? linkOf(String m) => _route(m).$1;

  /// [linkOf], but null while it's quiet, which carries no terminal: back in sight it's full in a moment.
  HcLink? terminalLinkOf(String m) => switch (linkOf(m)) { final l? when !l.quiet => l, _ => null };
  String addressOf(String m, String pane) => '${_route(m).$2}$pane';

  /// [m]'s root link and the address prefix of its terminals as seen through it (`rohan/` for a machine
  /// that root's core added).
  (HcLink?, String) _route(String m) {
    final root = parentOf(m);
    return root == null ? (_conns[m]?.link, '') : (_conns[root]?.link, '${m.substring(m.lastIndexOf('/') + 1)}/');
  }

  /// The machine (as in [machines]) and local address of [address], seen from [root]'s core.
  (String, String) _local(String root, String address) {
    final slash = address.indexOf('/');
    return slash < 0 ? (root, address) : ('$root/m/${address.substring(0, slash)}', address.substring(slash + 1));
  }

  /// Replaces every terminal of [root] and the machines its core reaches.
  void _reset(String root, List terminals, {bool notifyNew = false}) {
    for (final m in [root, ..._machines.where((x) => parentOf(x) == root)]) {
      _conns.putIfAbsent(m, _Conn.new).terminals.clear();
    }
    for (final Map t in terminals) {
      final (m, local) = _local(root, t['address']);
      _conns.putIfAbsent(m, _Conn.new).terminals[local] = t;
      _relabel(root, t);
    }
    for (final m in [root, ..._machines.where((x) => parentOf(x) == root)]) {
      // One its core can't reach just now has none in the list, but isn't without any.
      if (_conns[m]!.terminals.isEmpty && m != root) continue;
      final live = {for (final e in _conns[m]!.terminals.entries) if (e.value['state'] != 'finished') e.key};
      _dropPending(m, live);
      saved?.keepOnly(m, live);
    }
    for (final m in [root, ..._machines.where((x) => parentOf(x) == root)]) {
      _syncDeliveries(m, notifyNew: notifyNew);
      _rebuild(m);
    }
  }

  /// Gives [t], seen from [root], Herdr's [spaceLabel] in place of the phone's old one.
  void _relabel(String root, Map t) {
    final labels = t['labels'] as Map?;
    final old = labels?[oldSpaceLabel];
    if (old is! String || old.isEmpty || t['state'] == 'finished') return;
    final change = {if (labels![spaceLabel] == null) spaceLabel: old, oldSpaceLabel: ''};
    t['labels'] = {...labels, ...change}..remove(oldSpaceLabel);
    _conns[root]?.link?.call('terminal.label', {'terminal': t['address'], 'labels': change}).catchError((_) {});
  }

  /// One notification of [root]'s event stream, applied as herdr-core's `schema/README.md` says.
  void _onNotification(String root, Map n) {
    final p = n['params'] as Map? ?? const {};
    switch (n['method']) {
      case 'missed':
        _reset(root, p['terminals'] ?? const []);
        _fetchLayouts(root);
      case 'event':
        final data = p['data'];
        if (p['type'] == 'doc') {
          if (data?['name'] == 'herdr-app') _fetchLayout(p['machine'] == null ? root : '$root/m/${p['machine']}');
          return;
        }
        final (m, local) = _local(root, p['terminal'] ?? '');
        final c = _conns.putIfAbsent(m, _Conn.new);
        final t = c.terminals[local];
        switch (p['type']) {
          case 'created' || 'restarted':
            c.terminals[local] = Map.of(data);
            _syncDeliveries(m, notifyNew: true);
          case 'removed' || 'finished':
            c.terminals.remove(local);
            c.agyTitles.remove(local);
            c.agyTitleKey.remove(local);
            saved?.deleteChat(m, local);
            _sending.remove('$m/$local');
            _keepPending(m, local);
            _syncDeliveries(m, notifyNew: true);
          case 'status' when t != null:
            // Updates that only change the title or records keep when the state last changed.
            if ((t['status'] as Map?)?['state'] != (data['status'] as Map?)?['state']) {
              t['status_ms'] = DateTime.now().millisecondsSinceEpoch;
            }
            t['status'] = data['status'];
            t['records'] = data['records'];
            t['reported'] = data['reported'];
          case 'turn' when t != null:
            t['turn'] = data['turn'];
            if (local == c.selectedPaneId && _watching(m)) _markSeen(m, local);
          case 'title' when t != null:
            t['title'] = data['title'];
          case 'labels' when t != null || data['record'] != null:
            if (data['record'] != null) c.terminals[local] = Map.of(data['record']);
            c.terminals[local]!['labels'] = data['labels'];
            _syncDeliveries(m, notifyNew: true);
          case 'foreground' when t != null:
            t['foreground'] = data;
          default:
            return;
        }
        _rebuild(m);
    }
  }

  /// Reads the Herdr app's layout of [root] and of the machines its core reaches.
  Future<void> _fetchLayouts(String root) async {
    await Future.wait([for (final m in [root, ..._machines.where((x) => parentOf(x) == root)]) _fetchLayout(m)]);
  }

  Future<void> _fetchLayout(String m) async {
    final (link, prefix) = _route(m);
    if (link == null) return;
    final prevOrder = _layoutSpaceIds(_conns[m]?.layout);
    try {
      final res = await link.call('doc.get', {'name': 'herdr-app', if (prefix.isNotEmpty) 'on': prefix.substring(0, prefix.length - 1)});
      _conns.putIfAbsent(m, _Conn.new)
        ..layout = res['value'] as Map?
        ..error = null;
      final nextOrder = _layoutSpaceIds(_conns[m]?.layout);
      if (prevOrder != null && nextOrder != null && !listEquals(prevOrder, nextOrder)) {
        if (_spaceOrder.remove(m) != null) _saveSpaceOrder();
      }
    } on HcError catch (e) {
      _conns[m]?.error = e.kind == 'unavailable' || e.kind == 'machine_unknown' ? e.message : null;
    }
    _conns[m]?.restored = false;
    _rebuild(m);
  }

  /// The labels of a terminal the phone made without the Herdr app: its space ([createTab],
  /// [createWorkspace]), the Herdr app's own label, so that any Herdr window that reaches this core places it
  /// in its layout, making the space if it has none by that id; for a phone-made space ([phoneSpace]) the name given it by [renameWorkspace],
  /// and the name given its own tab ([termTab]) by [renameTab].
  static const spaceLabel = 'herdr.space',
      oldSpaceLabel = 'herdr-mobile.space', // the phone's own until 3.1, which Herdr doesn't know
      spaceNameLabel = 'herdr-mobile.space_name',
      tabNameLabel = 'herdr-mobile.tab_name',
      deliverLabel = Delivery.label;

  /// The prefixes of the id of a space of terminals in no tab nor space (`loose:` and the folder they started
  /// in), of a space the phone made without the Herdr app, and of a tab that is one terminal outside the app's
  /// tabs: none are the app's, so only the phone can change them.
  static const looseSpace = 'loose:', phoneSpace = 'space:', termTab = 'term:';

  /// The prefix of the id Herdr gives the tab it makes for a terminal labelled with a space ([spaceLabel]).
  static const adoptedTab = 'adopt:tb:';

  /// Whether [workspaceId] is a space owned by the phone rather than the Herdr app.
  static bool isPhoneSpace(String workspaceId) =>
      workspaceId.startsWith(looseSpace) || workspaceId.startsWith(phoneSpace);

  /// Whether [workspaceId] on [m] is the phone's alone: one it made is the Herdr app's too once a window has
  /// placed it in its layout.
  bool _isOwnSpace(String m, String workspaceId) =>
      isPhoneSpace(workspaceId) &&
      !((_conns[m]?.layout?['spaces'] as List?) ?? const []).any((s) => s['id'] == workspaceId);

  static int _spaceSeq = 0;
  static String _newPhoneSpaceId() => '$phoneSpace${DateTime.now().millisecondsSinceEpoch}_${++_spaceSeq}';

  /// The snapshot the screens show, made from [m]'s terminals and the Herdr app's layout: each space a
  /// workspace, each tab a tab, each terminal in a tab's panes a pane (by its address), and each terminal
  /// whose program reports its status an agent. Agents in no tab (sub-agents, `hc run`) are panes of none.
  void _rebuild(String m) {
    final c = _conns[m];
    if (c == null || _disposed) return; // what was asked before closing may answer after it
    final live = {for (final e in c.terminals.entries) if (e.value['state'] != 'finished') e.key: e.value};
    final workspaces = <WorkspaceModel>[], tabs = <TabModel>[], panes = <PaneModel>[], agents = <AgentModel>[];

    void add(String address, String space, String tab, [String? name]) {
      final t = live[address]!;
      final fg = t['foreground'] as Map?;
      final status = t['status'];
      final app = status is Map ? '${status['app'] ?? fg?['name'] ?? ''}' : '';
      final agentName = app.split('-').first;
      final isAgy = agentName == 'antigravity' || agentName == 'agy';
      final agyTitle = isAgy ? (c.agyTitles[address] ?? '') : '';
      panes.add(PaneModel.fromJson({
        'pane_id': address,
        'workspace_id': space,
        'tab_id': tab,
        'title': agyTitle.isNotEmpty ? agyTitle : (t['title'] ?? ''),
        'cwd': fg?['cwd'] ?? t['cwd'] ?? '',
        'agent_status': _statusOf(t),
        'name': name,
      }));
      if (status is Map) {
        agents.add(AgentModel.fromJson({
          'agent': agentName,
          'usage': _conns[parentOf(m) ?? m]?.usage[_providerOf(app) ?? _providerOf(fg?['name'])],
          'pane_id': address,
          'status': _statusOf(t),
          'completion_seq': t['turn'],
          'state_change_seq': t['status_ms'],
          'pinned': '${(t['labels'] as Map?)?['herdr.pinned'] ?? ''}'.isNotEmpty,
          // The agent that started it, on its machine: `t1`, or `vps/t1` as this core names it.
          if (t['parent'] case final String parent) 'parent': parent.substring(parent.lastIndexOf('/') + 1),
        }));
      }
    }

    String worst(Iterable<PaneModel> ps) =>
        urgency.firstWhere((s) => ps.any((p) => p.agentStatus == s), orElse: () => 'unknown');

    // A terminal in none of the app's tabs: one the phone made without the app is a tab of its own in the
    // space its label names (an app space, or a phone-made space prefixed with [phoneSpace], named from its
    // [spaceNameLabel] or else its first terminal's folder); any other with no parent (an agent run without
    // the app, an editor's shell, one whose app space was closed) is loose, in a space of the folder it started
    // in ([looseSpace]), named after it as the app names spaces; a child (a sub-agent) is a pane of none.
    final spaces = ((c.layout?['spaces'] as List?) ?? const []).cast<Map>();
    final appSpaceIds = {for (final s in spaces) s['id']};
    final inTabs = {
      for (final s in spaces)
        for (final Map t in (s['tabs'] as List?) ?? const []) for (final (a, _) in _terminalsIn(t['root'])) a
    };
    String? labelOf(String a, String key) => (live[a]!['labels'] as Map?)?[key] as String?;
    String? spaceOf(String a) => labelOf(a, spaceLabel) ?? labelOf(a, oldSpaceLabel);
    // A name the phone gave stands until the layout has one.
    String named(Object? name, Iterable<String> terminals, String key) => name is String && name.isNotEmpty
        ? name
        : terminals.where(live.containsKey).map((a) => labelOf(a, key) ?? '').firstWhere((n) => n.isNotEmpty, orElse: () => '');
    final unplaced = [for (final a in live.keys) if (!inTabs.contains(a)) a];
    final phoneSpaces = <Map<String, Object?>>[];
    final phoneSpaceIds = <String>{};
    for (final a in unplaced) {
      final sid = spaceOf(a);
      if (sid != null && sid.startsWith(phoneSpace) && !appSpaceIds.contains(sid) && phoneSpaceIds.add(sid)) {
        phoneSpaces.add({'id': sid, 'name': ''});
      }
    }
    String folderOf(String a) => '${live[a]!['cwd'] ?? (live[a]!['foreground'] as Map?)?['cwd'] ?? ''}';
    final loose = <String, List<String>>{};
    for (final a in unplaced) {
      if (live[a]!['parent'] == null && !appSpaceIds.contains(spaceOf(a)) && !phoneSpaceIds.contains(spaceOf(a))) {
        (loose['$looseSpace${folderOf(a)}'] ??= []).add(a);
      }
    }
    final placed = <String>{};
    final allSpaces = <Map>[
      ...spaces,
      ...phoneSpaces,
      for (final MapEntry(:key, :value) in loose.entries)
        {'id': key, 'name': '', 'folder': folderOf(value.first)},
    ];
    final order = _spaceOrder[m];
    if (order != null && order.isNotEmpty) {
      final rank = {for (final (i, id) in order.indexed) id: i};
      final natural = {for (final (i, s) in allSpaces.indexed) '${s['id']}': i};
      allSpaces.sort((a, b) {
        final ai = rank['${a['id']}'] ?? order.length;
        final bi = rank['${b['id']}'] ?? order.length;
        if (ai != bi) return ai.compareTo(bi);
        return (natural['${a['id']}'] ?? 0).compareTo(natural['${b['id']}'] ?? 0);
      });
    }
    for (final Map space in allSpaces) {
      final from = panes.length;
      final tabFrom = tabs.length;
      final mine = loose[space['id']] ?? unplaced.where((a) => spaceOf(a) == space['id']);
      for (final (j, Map tab) in [
        ...((space['tabs'] as List?) ?? const []),
        for (final a in mine)
          {'id': '$termTab$a', 'name': '', 'root': {'content': {'terminal': a}}},
      ].indexed) {
        final start = panes.length;
        final terminals = [..._terminalsIn(tab['root'])];
        for (final (address, name) in terminals) {
          if (!live.containsKey(address) || !placed.add(address)) continue;
          add(address, space['id'], tab['id'], name);
        }
        tabs.add(TabModel(
            id: tab['id'],
            workspaceId: space['id'],
            number: j + 1,
            label: named(tab['name'], [if (terminals.length == 1) terminals.first.$1], tabNameLabel),
            agentStatus: worst(panes.sublist(start))));
      }
      final own = panes.sublist(from);
      // A space whose tabs have no live terminals left (e.g. a stale herdr-app doc after its shells ended) can't be opened.
      if (own.isEmpty && ((space['tabs'] as List?) ?? const []).isNotEmpty) {
        tabs.length = tabFrom;
        continue;
      }
      final first = own.isEmpty ? null : live[own.first.id];
      final folder = loose.containsKey(space['id'])
          ? space['folder'] as String
          : '${(first?['foreground'] as Map?)?['cwd'] ?? first?['cwd'] ?? space['folder'] ?? ''}';
      final gitInfo = c.git[folder];
      final iconRoot = gitInfo?.top ?? folder;
      final name = named(space['name'],
          [if ('${space['id']}'.startsWith(phoneSpace)) for (final p in own) p.id], spaceNameLabel);
      workspaces.add(WorkspaceModel(
        id: space['id'],
        number: workspaces.length + 1,
        name: name,
        label: name.isNotEmpty ? name : _placeName(folder),
        agentStatus: worst(own),
        folder: folder,
        git: gitInfo,
        icon: iconRoot.isEmpty ? null : c.icons[iconRoot],
      ));
    }
    for (final address in live.keys) {
      if (!placed.contains(address) && live[address]!['status'] is Map) add(address, '', '', labelOf(address, tabNameLabel));
    }
    // Colours as the Herdr app's sidebar gives them: a new space the least used one (the palette's first of
    // those), `~` none; a gone space's is dropped, once the app's layout says which are gone.
    final had = _spaceColors.length;
    final ids = {for (final w in workspaces) '$m#${w.id}'};
    if (c.layout != null && !c.restored) _spaceColors.removeWhere((k, _) => k.startsWith('$m#') && !ids.contains(k));
    final counts = {for (final color in spacePalette) color: 0};
    var changed = _spaceColors.length != had;
    for (final e in _spaceColors.entries) {
      if (e.key.startsWith('$m#') && counts.containsKey(e.value)) counts[e.value] = counts[e.value]! + 1;
    }
    for (final w in workspaces) {
      if (_spaceColors.containsKey('$m#${w.id}') || w.displayName == '~') continue;
      final color = spacePalette.reduce((a, b) => counts[b]! < counts[a]! ? b : a);
      _spaceColors['$m#${w.id}'] = color;
      counts[color] = counts[color]! + 1;
      changed = true;
    }
    if (changed) _saveSpaceColors();
    final hibernated = <HibernatedAgent>[];
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    for (final entry in live.entries) {
      final address = entry.key;
      final t = entry.value;
      final labels = t['labels'] as Map?;
      if (t['status'] is Map) {
        final at = int.tryParse('${labels?[hibernateAtLabel] ?? ''}') ?? 0;
        if ('${labels?[hibernateCmdLabel] ?? ''}'.isNotEmpty &&
            nowMs - at > 30000 &&
            linkOf(m) != null &&
            c.clearingHibernate.add(address)) {
          _clearHibernateLabels(m, address);
        }
        continue;
      }
      final cmd = hibernatedCommand(labels);
      if (cmd == null) continue;
      final agentKey = '${labels?[hibernateCmdLabel] ?? ''}'.isNotEmpty
          ? 'claude'
          : '${labels?[resumeAgentLabel] ?? ''}';
      final spec = hibernateAgents[agentKey];
      if (spec == null) continue;
      final session = '${labels?[resumeSessionLabel] ?? ''}';
      final rawTitle = '${labels?[hibernateTitleLabel] ?? ''}';
      if (rawTitle.isEmpty &&
          agentKey == 'claude' &&
          session.isNotEmpty &&
          !c.hibernateTitles.containsKey(session) &&
          c.connected) {
        c.hibernateTitles[session] = null;
        _fetchHibernatedTitle(m, session);
      }
      final pane = panes.where((p) => p.id == address).firstOrNull;
      final placeName = pane == null
          ? ''
          : workspaces.where((w) => w.id == pane.workspaceId).firstOrNull?.displayName ?? '';
      hibernated.add(HibernatedAgent(
        paneId: address,
        agentKey: agentKey,
        agentName: spec.name,
        command: cmd,
        title: rawTitle.isNotEmpty ? rawTitle : c.hibernateTitles[session],
        sleepAt: int.tryParse('${labels?[hibernateAtLabel] ?? ''}') ?? 0,
        workspaceId: pane?.workspaceId ?? '',
        tabId: pane?.tabId ?? '',
        placeName: placeName,
      ));
    }
    _apply(
      m,
      SessionSnapshot(
        workspaces: workspaces,
        tabs: tabs,
        panes: panes,
        agents: agents,
        hibernated: hibernated,
      ),
    );
    // A space somewhere new: ask git there.
    final unknown = {for (final w in workspaces) if (!c.git.containsKey(w.folder)) w.folder};
    if (unknown.isNotEmpty && c.connected) _fetchGit(m, unknown);
    // Once git has answered for a space, look for its project's logo (skip $HOME).
    final unknownIcons = {
      for (final w in workspaces)
        if (c.git.containsKey(w.folder))
          if ((c.git[w.folder]?.top ?? w.folder) case final root when root.isNotEmpty && !c.icons.containsKey(root))
            root,
    };
    if (unknownIcons.isNotEmpty && c.connected) _fetchIcons(m, unknownIcons);
    final agyToAsk = <String, (int, int)>{};
    for (final a in agents) {
      if (a.name != 'antigravity' && a.name != 'agy') continue;
      final t = live[a.paneId];
      final pid = (t?['foreground'] as Map?)?['pid'] as int?;
      if (pid == null) continue;
      final key = (pid, (t?['turn'] as int?) ?? 0);
      if (c.agyTitleKey[a.paneId] != key) agyToAsk[a.paneId] = key;
    }
    if (agyToAsk.isNotEmpty && c.connected && terminalLinkOf(m) != null) _fetchAgyTitles(m, agyToAsk);
    _keep(m);
  }

  /// GitLab's rule for a project's own avatar: `logo.png`, `logo.jpg` or `logo.gif` (just so, in lower case) in the
  /// root of the default branch, the first in the tree if several, up to 200 KiB. For each checkout given as an
  /// argument, a line with that file's blob, empty when there is none. The default branch is the remote's, else
  /// main or master, else what's checked out.
  @visibleForTesting
  static const findIconsScript = r'''
for d; do
  found=""
  for ref in refs/remotes/origin/HEAD refs/remotes/origin/main refs/remotes/origin/master \
             refs/heads/main refs/heads/master HEAD; do
    if git -C "$d" rev-parse -q --verify "$ref^{commit}" >/dev/null 2>&1; then
      found=$(git -C "$d" ls-tree -l --full-tree "$ref" 2>/dev/null |
        awk '$2 == "blob" && $5 ~ /^logo\.(png|jpg|gif)$/ && NF == 5 { if ($4 > 0 && $4 <= 204800) print $3; exit }')
      break
    fi
  done
  printf '%s\n' "$found"
done''';

  /// Looks up and caches project icons for the checkouts [roots] on [m].
  Future<void> _fetchIcons(String m, Iterable<String> roots) async {
    final c = _conns[m];
    final ask = roots.where((r) => !(c?.askingIcons.contains(r) ?? true)).toList();
    if (c == null || ask.isEmpty || linkOf(m) == null) return;
    c.askingIcons.addAll(ask);
    try {
      final lines = (await _exec(m, ['sh', '-c', findIconsScript, 'sh', ...ask])).out.split('\n');
      for (final (i, root) in ask.indexed) {
        final blob = i < lines.length ? lines[i].trim() : '';
        c.icons[root] = null;
        if (blob.isEmpty) continue;
        try {
          final res = await _exec(
              m, ['sh', '-c', r'git -C "$1" cat-file blob "$2" | base64', 'sh', root, blob], timeout: 15);
          if (res.truncated || res.code != 0 || res.out.isEmpty) continue;
          c.icons[root] = base64.decode(res.out.replaceAll(RegExp(r'\s+'), ''));
        } catch (e) {
          debugPrint('icon read in $root on $m failed: $e');
        }
      }
    } catch (e) {
      debugPrint('icon scan on $m failed: $e');
      for (final r in ask) {
        c.icons.putIfAbsent(r, () => null);
      }
    } finally {
      c.askingIcons.removeAll(ask);
    }
    _rebuild(m);
  }

  /// Git in each folder given as an argument (home for an empty one): a line each, empty outside git, else
  /// its top folder, git folder, branch, the number of files changed since its last commit
  /// (including untracked files) and the commits ahead and behind its upstream, by tabs.
  static const _gitScript = r'''
for d; do
  if cd "${d:-$HOME}" 2>/dev/null && top=$(git rev-parse --path-format=absolute --show-toplevel 2>/dev/null); then
    changed=$(cd "$top" && git --no-optional-locks status --porcelain -uall 2>/dev/null | awk 'END {print NR}')
    printf '%s\t%s\t%s\t%s\t%s\n' "$top" "$(git rev-parse --path-format=absolute --git-common-dir)" \
      "$(git symbolic-ref -q --short HEAD)" "$changed" "$(git rev-list --left-right --count 'HEAD...@{upstream}' 2>/dev/null)"
  else echo; fi
done''';

  /// Asks git about [folders] on [m], all in one run, and shows what it says.
  Future<void> _fetchGit(String m, Iterable<String> folders) async {
    final c = _conns[m];
    final ask = folders.where((f) => !(c?.asking.contains(f) ?? true)).toList();
    if (c == null || ask.isEmpty || linkOf(m) == null) return;
    c.asking.addAll(ask);
    var changed = false;
    try {
      final lines = (await _exec(m, ['sh', '-c', _gitScript, 'sh', ...ask], pack: true)).out.split('\n');
      for (final (i, folder) in ask.indexed) {
        final f = i < lines.length ? lines[i].split('\t') : const <String>[];
        final next = f.length < 3 || f[0].isEmpty
            ? null
            : (
                top: f[0],
                repo: f[1],
                name: _repoName(f[1]),
                branch: f[2].isEmpty ? null : f[2],
                changed: int.tryParse(f.elementAtOrNull(3) ?? '') ?? 0,
                ahead: int.tryParse(f.elementAtOrNull(4) ?? '') ?? 0,
                behind: int.tryParse(f.elementAtOrNull(5) ?? '') ?? 0,
                linked: f[1] != '${f[0]}/.git',
              );
        if (!c.git.containsKey(folder) || c.git[folder] != next) {
          c.git[folder] = next;
          changed = true;
        }
      }
    } catch (e) {
      // Asked again with the next refresh.
      debugPrint('git on $m failed: $e');
      for (final f in ask) {
        if (!c.git.containsKey(f)) {
          c.git[f] = null;
          changed = true;
        }
      }
    } finally {
      c.asking.removeAll(ask);
    }
    if (changed) _rebuild(m);
  }

  /// Asks git again about every connected machine's spaces (or just [only]): branches move and commits
  /// come outside the app.
  void refreshGit({String? only}) {
    for (final m in only == null ? _machines : [only]) {
      final spaces = _conns[m]?.raw?.workspaces;
      if (spaces != null && isConnected(m)) _fetchGit(m, {for (final w in spaces) w.folder});
    }
  }

  /// Looks up the conversation title (`title`, else `preview`) for each Antigravity process PID given as an
  /// argument by matching its open fd on `*/presence/*.lock` or `*/conversations/*.db` against
  /// `<appDataDir>/conversation_summaries.db`. Prints one line per PID, empty when unavailable.
  static const agyTitlesScript = r'''
export LC_ALL=C
resolve_one() {
  pid=$1
  match=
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
    scan_proc "$pid" || {
      for p in $(ps -eo pid=,pgid= 2>/dev/null | awk -v g="$pid" '$2==g{print $1}'); do
        [ "$p" = "$pid" ] && continue
        scan_proc "$p" && break
      done
    }
  elif [ ! -d /proc ] && command -v lsof >/dev/null 2>&1 && kill -0 "$pid" 2>/dev/null; then
    for t in $(lsof -Fn -p "$pid" 2>/dev/null | sed -n 's/^n//p'); do
      case "$t" in
        */presence/*.lock) match=$t; break ;;
        */conversations/*.db) [ -n "$match" ] || match=$t ;;
      esac
    done
  fi
  case "$match" in
    */presence/*.lock)
      d=${match%/presence/*}
      id=${match##*/}; id=${id%.lock}
      printf '%s\t%s\n' "$d" "$id"
      ;;
    */conversations/*.db)
      d=${match%/conversations/*}
      id=${match##*/}; id=${id%.db}
      printf '%s\t%s\n' "$d" "$id"
      ;;
    *)
      printf '\t\n'
      ;;
  esac
}
for pid; do
  resolve_one "$pid"
done | if command -v python3 >/dev/null 2>&1; then
  python3 -c '
import os, sqlite3, sys
conns = {}
try:
    for line in sys.stdin:
        parts = line.rstrip("\n").split("\t", 1)
        if len(parts) != 2 or not parts[0] or not parts[1]:
            print()
            continue
        d, cid = parts
        db = os.path.join(d, "conversation_summaries.db")
        out = ""
        try:
            con = conns.get(db)
            if con is None:
                if os.path.isfile(db):
                    con = sqlite3.connect(f"file:{db}?mode=ro", uri=True, timeout=2)
                    conns[db] = con
            if con is not None:
                row = con.execute(
                    "SELECT COALESCE(NULLIF(title, \x27\x27), preview) FROM conversation_summaries WHERE conversation_id = ? LIMIT 1",
                    (cid,),
                ).fetchone()
                if row and row[0]:
                    out = " ".join(str(row[0]).split())
        except Exception:
            pass
        print(out)
finally:
    for con in conns.values():
        try:
            con.close()
        except Exception:
            pass
'
elif command -v sqlite3 >/dev/null 2>&1; then
  while IFS="$(printf '\t')" read -r d cid; do
    db="$d/conversation_summaries.db"
    if [ -n "$d" ] && [ -n "$cid" ] && [ -f "$db" ] && printf '%s' "$cid" | grep -Eq '^[A-Za-z0-9_-]+$'; then
      val=$(sqlite3 -readonly "$db" "SELECT COALESCE(NULLIF(title, ''), preview) FROM conversation_summaries WHERE conversation_id = '$cid' LIMIT 1;" 2>/dev/null | tr '\r\n\t' '   ' | sed 's/  */ /g; s/^ //; s/ $//')
      printf '%s\n' "$val"
    else
      echo
    fi
  done
else
  while IFS= read -r _; do echo; done
fi
''';

  /// Fetches and caches Antigravity conversation titles for [targets] (`address -> (pid, turn)`) on [m].
  Future<void> _fetchAgyTitles(String m, Map<String, (int, int)> targets) async {
    final c = _conns[m];
    final entries = targets.entries.where((e) => !(c?.askingAgyTitles.contains(e.key) ?? true)).toList();
    if (c == null || entries.isEmpty || terminalLinkOf(m) == null) return;
    c.askingAgyTitles.addAll(entries.map((e) => e.key));
    var changed = false;
    try {
      final res = await _exec(
        m,
        ['sh', '-c', agyTitlesScript, 'sh', for (final e in entries) '${e.value.$1}'],
        timeout: 15,
      );
      final lines = res.out.split('\n');
      for (final (i, entry) in entries.indexed) {
        final prevPid = c.agyTitleKey[entry.key]?.$1;
        c.agyTitleKey[entry.key] = entry.value;
        final title = i < lines.length ? lines[i].trim() : '';
        final next = title.isNotEmpty ? title : (prevPid == entry.value.$1 ? c.agyTitles[entry.key] : null);
        if (c.agyTitles[entry.key] != next) {
          c.agyTitles[entry.key] = next;
          changed = true;
        }
      }
    } catch (e) {
      debugPrint('agy titles on $m failed: $e');
      for (final entry in entries) {
        c.agyTitleKey[entry.key] = entry.value;
      }
    } finally {
      c.askingAgyTitles.removeAll(entries.map((e) => e.key));
      if (changed) _rebuild(m);
    }
  }

  /// Re-queries live Antigravity panes on connected full links to pick up generated or renamed titles.
  void refreshAgyTitles() {
    for (final m in _machines) {
      final c = _conns[m];
      if (c == null || !isConnected(m) || terminalLinkOf(m) == null) continue;
      final snap = c.raw;
      if (snap == null) continue;
      final targets = <String, (int, int)>{};
      for (final a in snap.agents) {
        if (a.name != 'antigravity' && a.name != 'agy') continue;
        final t = c.terminals[a.paneId];
        if (t == null || t['state'] == 'finished') continue;
        final pid = (t['foreground'] as Map?)?['pid'] as int?;
        if (pid == null) continue;
        targets[a.paneId] = (pid, (t['turn'] as int?) ?? 0);
      }
      if (targets.isNotEmpty) _fetchAgyTitles(m, targets);
    }
  }

  /// A repo's name from its git folder: the folder holding `.git`, or a hidden bare repo
  /// (`<project>/.bare`), else the bare repo's own name.
  static String _repoName(String gitDir) {
    final parts = gitDir.split('/').where((s) => s.isNotEmpty).toList();
    if (parts.length > 1 && (parts.last == '.git' || parts.last == '.bare')) return parts[parts.length - 2];
    return (parts.lastOrNull ?? '').replaceAll(RegExp(r'\.git$'), '');
  }

  /// The account an agent's usage is kept under in `herdr-usage.v1`, from its app or program: the mod's `providerOf`.
  static String? _providerOf(Object? name) {
    final n = '${name ?? ''}'.toLowerCase();
    if (n.contains('claude') || n.contains('anthropic')) return 'claude';
    if (n.contains('codex') || n.contains('openai') || n.contains('gpt')) return 'codex';
    if (n == 'agy' || n.contains('antigravity') || n.contains('gemini')) return 'antigravity';
    for (final p in ['grok', 'opencode', 'copilot', 'cursor', 'openrouter', 'deepseek']) {
      if (n.contains(p)) return p;
    }
    if (n.contains('github')) return 'copilot';
    if (n == 'pi' || n.startsWith('pi-')) return 'pi';
    if (n == 'amp' || n.startsWith('amp-')) return 'amp';
    return null;
  }

  final _fileSkill = <String, bool>{};

  /// Whether [m]'s agents have been told how to send files here ([FileSkill]); null while that isn't known.
  bool? fileSkillOn(String m) => isConnected(m) ? _fileSkill[m] : null;

  /// Machines added with the file-skill toggle enabled, waiting to install on first connect.
  final _pendingFileSkill = <String>{};

  /// Asks [m] whether it has it, which also updates an older one there. If [m] was added with the file-skill
  /// toggle on, installs it now instead.
  Future<void> checkFileSkill(String m) async {
    if (_pendingFileSkill.remove(m)) {
      await setFileSkill(m, true);
      return;
    }
    try {
      await _runFileSkill(m, 'check');
    } catch (e) {
      debugPrint('Checking the file skill on $m failed: $e');
    }
  }

  /// Installs or removes it on [m]; a failure goes to [onError].
  Future<void> setFileSkill(String m, bool on) async {
    _pendingFileSkill.remove(m);
    try {
      await _runFileSkill(m, on ? 'on' : 'off');
    } catch (e) {
      onError?.call("Could not ${on ? 'let agents on ${nameOf(m)} send files' : 'turn it off on ${nameOf(m)}'}: ${_parseError(e)}");
    }
  }

  Future<void> _runFileSkill(String m, String action) async {
    final r = await _exec(m, FileSkill.argv(action), timeout: 20);
    if (_disposed) return;
    final state = r.out.trim();
    if (state == 'on' || state == 'off') {
      _fileSkill[m] = state == 'on';
      notifyListeners();
    }
    if (r.code != 0 || (action != 'check' && state != action)) {
      throw r.err.trim().isEmpty ? 'its skills folders could not be changed' : r.err.trim();
    }
  }

  /// Runs the herdr-usage program on [m], where its install.sh puts it if it's not on the PATH.
  static const _herdrUsage =
      r'p=$(command -v herdr-usage) || p=$HOME/.local/bin/herdr-usage; [ -x "$p" ] || exit 127; exec "$p" "$@"';

  /// What the herdr-usage program on [m] answers to [args], or null when it isn't there or fails.
  Future<Object?> _askUsage(String m, List<String> args, {int timeout = 60}) async {
    try {
      final r = await _exec(m, ['sh', '-c', _herdrUsage, 'herdr-usage', ...args, '--json'], timeout: timeout);
      return r.code == 0 ? jsonDecode(r.out) : null;
    } catch (_) {
      return null;
    }
  }

  /// Rereads [root]'s usage, and the agents a new tab can start on it and the machines it reaches: from the
  /// herdr-usage program, which needs no Herdr app, and from what the app's mods keep in `shared.json`.
  Future<void> _fetchUsage(String root) async {
    final c = _conns[root];
    final link = c?.link;
    if (c == null || link == null) return;
    Map shared = const {};
    try {
      final res = await link.call('file.read', {'path': '.config/herdr-app/shared.json'}) as Map;
      shared = jsonDecode(res['text']) as Map;
    } catch (_) {}
    final machines = [root, ..._machines.where((x) => parentOf(x) == root)];
    String nameThere(String m) => m == root ? '' : m.substring(m.lastIndexOf('/') + 1);
    // The app's list is in the order the person picks them, so it wins where there is one.
    final apps = shared['new-menu.agents'];
    final known = {...c.known, if (apps is Map) ...apps};
    await Future.wait([
      for (final m in machines)
        if ((apps is! Map || apps[nameThere(m)] is! List) && isConnected(m))
          _askUsage(m, ['agents'], timeout: 10).then((found) {
            if (found is List) known[nameThere(m)] = found;
          }),
    ]);
    if (c.link != link || _disposed) return;
    c.known = known;
    if (shared['herdr-usage.v1'] case final Map usage) {
      // The mod's copy may be older than what the program last said here.
      num at(Object? entry) => entry is Map && entry['at'] is num ? entry['at'] : 0;
      c.usage = {...c.usage, for (final e in usage.entries) if (at(e.value) >= at(c.usage[e.key])) e.key: e.value};
    }
    machines.forEach(_rebuild);
    // Only the accounts of the agents there; each shows as it lands, so a slow one holds up nothing.
    final accounts = {
      for (final m in machines)
        for (final t in _conns[m]?.terminals.values ?? const <Map>[])
          if (t['state'] != 'finished' && t['status'] is Map)
            _providerOf((t['status'] as Map)['app']) ?? _providerOf((t['foreground'] as Map?)?['name']),
    };
    for (final account in accounts.nonNulls) {
      _readUsage(root, account).ignore();
    }
  }

  Future<void> _readUsage(String root, String account) async {
    final c = _conns[root];
    final link = c?.link;
    if (c == null || !c.reading.add(account)) return;
    try {
      final got = await _askUsage(root, ['read', account], timeout: 150);
      if (got is! Map || got[account] is! Map || c.link != link || _disposed) return;
      c.usage = {...c.usage, account: got[account]};
      for (final m in [root, ..._machines.where((x) => parentOf(x) == root)]) {
        _rebuild(m);
      }
    } finally {
      c.reading.remove(account);
    }
  }

  /// A terminal's status in the app's words: herdr-core's own, with `error` as needing you, and `idle`
  /// after a turn not yet viewed (its `herdr.seen` label, which Herdr keeps) as `done`, as Herdr shows it.
  /// A program that reports `done` itself (Claude Code does) is `idle` again once that turn is viewed.
  /// `monitoring` is Herdr's word, as its agents menu says it: an agent done with its turn while a
  /// background shell it started still runs (its own 7501 record, working), or one waiting on it
  /// mid-turn ("1 shell still running").
  static String _statusOf(Map t) {
    final state = (t['status'] as Map?)?['state'];
    final records = (t['records'] as Map?)?.values ?? const [];
    if ((state == 'idle' || state == 'done') && records.any((r) => r is Map && r['state'] == 'working')) {
      return 'monitoring';
    }
    if (state == 'working' && '${(t['status'] as Map)['msg']}'.toLowerCase().contains('still running')) {
      return 'monitoring';
    }
    if ((state == 'idle' || state == 'done') && t['turn'] is int) {
      final seen = int.tryParse('${(t['labels'] as Map?)?['herdr.seen']}');
      if (seen != null) return t['turn'] > seen ? 'done' : 'idle';
    }
    return state == null ? 'unknown' : (state == 'error' ? 'blocked' : '$state');
  }

  /// How many [TerminalScreen]s are up: the selected pane is only looked at while one is, since it stays
  /// selected on the list.
  int _viewers = 0;

  /// A terminal screen came up ([on]) or went away; one coming up has its pane seen.
  void viewing(bool on) {
    _viewers += on ? 1 : -1;
    final pane = selectedPaneId;
    if (pane != null && _watching(machine)) _markSeen(machine, pane);
  }

  /// Whether [m]'s selected pane is really in front of someone: on screen, with the app in the foreground.
  bool _watching(String m) =>
      _viewers > 0 && m == machine && WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

  /// Marks [paneId]'s last turn viewed (`herdr.seen`), as Herdr does for the terminal on screen.
  void _markSeen(String m, String paneId) {
    final t = _conns[m]?.terminals[paneId];
    if (t == null || t['turn'] is! int || (t['labels'] as Map?)?['herdr.seen'] == '${t['turn']}') return;
    _label(m, paneId, 'herdr.seen', '${t['turn']}');
  }

  /// Sets [paneId]'s label [key] on [m], here at once and in herdr-core, whose `labels` event follows.
  void _label(String m, String paneId, String key, String value) {
    final t = _conns[m]?.terminals[paneId];
    if (t == null) return;
    t['labels'] = {...?(t['labels'] as Map?), key: value};
    linkOf(m)?.call('terminal.label', {'terminal': addressOf(m, paneId), 'labels': {key: value}}).catchError((_) {});
  }

  /// The terminals of a layout node's blocks, in order, each with its block's name (its `title`).
  static Iterable<(String, String?)> _terminalsIn(Object? node) sync* {
    if (node is! Map) return;
    if (node['content']?['terminal'] case final String t) yield (t, node['title'] as String?);
    for (final child in (node['children'] as List?) ?? const []) {
      yield* _terminalsIn(child);
    }
  }

  /// What the Herdr app calls a space with no name: after where its first terminal is, `~` at home.
  static String _placeName(String path) {
    if (path.isEmpty) return '';
    if (RegExp(r'^(/home/[^/]+|/Users/[^/]+|/root)/?$').hasMatch(path)) return '~';
    return path.split('/').where((s) => s.isNotEmpty).lastOrNull ?? '/';
  }

  /// Reports failed requests; set by the app, which shows them as a SnackBar on any screen.
  void Function(String message)? onError;

  static const double defaultFontSize = 14;
  static const double minFontSize = 6;
  static const double maxFontSize = 32;

  void setFontSize(double size) {
    final clamped = size.clamp(minFontSize, maxFontSize).toDouble();
    if (clamped == _fontSize) return;
    _fontSize = clamped;
    notifyListeners();
    SharedPreferences.getInstance().then((p) => p.setDouble('terminal_font_size', clamped));
  }

  void setSeed(Color? seed) {
    _seed = seed;
    notifyListeners();
    SharedPreferences.getInstance()
        .then((p) => seed == null ? p.remove('theme_seed') : p.setInt('theme_seed', seed.value));
  }

  void setBrightness(Brightness? brightness) {
    _brightness = brightness;
    notifyListeners();
    SharedPreferences.getInstance()
        .then((p) => brightness == null ? p.remove('theme_mode') : p.setString('theme_mode', brightness.name));
  }

  /// The words Android writes itself: notification buttons and the names of their channels.
  void _sendLabels() {
    if (!Platform.isAndroid) return;
    final t = l10n;
    _native('labels', {
      'reply': t.notifReply,
      'message': t.notifMessage,
      'disconnect': t.notifDisconnect,
      'read': t.terminalReadAloud,
      'stop': t.terminalStopReading,
      'blocked': t.notifChannelBlocked,
      'finished': t.notifChannelFinished,
      'status': t.notifChannelStatus,
      'files': t.notifChannelFiles,
    });
  }

  void setLocale(Locale? locale) {
    _locale = locale;
    _sendLabels();
    notifyListeners();
    SharedPreferences.getInstance()
        .then((p) => locale == null ? p.remove('app_locale') : p.setString('app_locale', locale.languageCode));
  }

  void _setActive(String m) {
    _machine = m;
    SharedPreferences.getInstance().then((p) => p.setString('hc_active', m));
  }

  /// Shows [m] (an SSH target, or a machine another one's core reaches), remembering it in the machine list
  /// and, with [connect], connecting it if it was off.
  void configure(String m, {String? name, bool connect = true, bool installFileSkill = false}) {
    _setActive(m);
    if (!_machines.contains(machine)) _machines = [..._machines, machine];
    if (name != null && name.isNotEmpty) _names = {..._names, machine: name};
    if (connect) _off = {..._off}..remove(machine);
    if (installFileSkill) _pendingFileSkill.add(m);
    _saveMachines();
    notifyListeners();
  }

  /// [machines] are as in [machines]; [names] are `machine=name`; [off] are the disconnected ones, as
  /// stored in prefs.
  void setMachines(List<String> machines, List<String> names, [List<String> off = const []]) {
    _machines = machines.where(isValidMachine).toList();
    _names = _pairs(names)..removeWhere((k, _) => !isValidMachine(k));
    _off = off.where(isValidMachine).toSet();
    if (!_machines.contains(_machine)) _machine = _machines.firstOrNull ?? '';
    notifyListeners();
  }

  /// `key=value` entries, as stored in prefs.
  static Map<String, String> _pairs(List<String> entries) => {
        for (final n in entries)
          if (n.contains('=')) n.substring(0, n.indexOf('=')): n.substring(n.indexOf('=') + 1)
      };

  void removeMachine(String m) {
    _forget([m, ..._machines.where((x) => parentOf(x) == m)]);
    if (_machines.contains(machine)) return notifyListeners();
    if (_machines.isNotEmpty) return switchMachine(_machines.first);
    _machine = '';
    SharedPreferences.getInstance().then((p) => p.remove('hc_active'));
    notifyListeners();
  }

  void _forget(Iterable<String> gone) {
    if (gone.isEmpty) return;
    for (final m in gone) {
      _close(m);
      _conns.remove(m);
      _dropPending(m);
      _fileSkill.remove(m);
      _pendingFileSkill.remove(m);
      _deliveries.removeWhere((d) => d.machine == m);
      _dropFiles(m, const {});
      saved?.deleteMachine(m);
    }
    _machines = _machines.where((x) => !gone.contains(x)).toList();
    _names = {..._names}..removeWhere((k, _) => gone.contains(k));
    _off = _off.difference(gone.toSet());
    _saveMachines();
  }

  /// Adds [target] (`user@host`, or a host from the SSH config there) to [root]'s herdr-core, which then
  /// reaches it like its other machines. False on failure, reported to [onError].
  Future<bool> addSshMachine(String root, String target, String name, {bool installFileSkill = false}) async {
    final before = _machines.where((x) => parentOf(x) == root).toSet();
    final ok = await _core('add $target', root, 'machine.add', {'target': target, if (name.isNotEmpty) 'name': name});
    await _discover(root);
    if (ok != null && installFileSkill) {
      for (final m in _machines.where((x) => parentOf(x) == root && !before.contains(x))) {
        if (isConnected(m)) {
          setFileSkill(m, true).ignore();
        } else {
          _pendingFileSkill.add(m);
        }
      }
    }
    return ok != null;
  }

  /// The machines whose core is changing the target of one it reaches ([_retarget]): meanwhile its list lacks
  /// that one, which would forget it here, with its chats and unsent messages.
  final _retargeting = <String>{};

  /// Renames [m], a machine another one's core reaches, there, and given another [target], adds it anew
  /// under its name, since herdr-core can't change a target. False on failure, reported to [onError].
  Future<bool> editSshMachine(String m, String target, String name) async {
    final root = parentOf(m)!;
    final old = m.substring(m.lastIndexOf('/') + 1);
    final newName = name.isEmpty ? old : name;
    if (target != _targets[m]) {
      _retargeting.add(root);
      try {
        await _retarget(root, old, target, newName, was: _targets[m]);
        return true;
      } catch (e) {
        debugPrint('Changing the target of $m failed: $e');
        onError?.call('Could not change ${nameOf(m)}: $e');
        return false;
      } finally {
        _retargeting.remove(root);
        await _discover(root);
      }
    }
    if (newName != old && await _core('rename ${nameOf(m)}', root, 'machine.rename', {'machine': old, 'new_name': newName}) == null) {
      return false;
    }
    await _discover(root);
    return true;
  }

  /// Has [root]'s core reach [old] at [target], as [name]. The new one is added first, since adding dials it:
  /// one that doesn't answer leaves the old one as it was, which may not answer either to be added back.
  Future<void> _retarget(String root, String old, String target, String name, {String? was}) async {
    final link = _conns[root]?.link;
    if (link == null) throw '${nameOf(root)} is not connected';
    final added = name == old ? '$old-new' : name;
    try {
      await link.call('machine.add', {'target': target, 'name': added});
    } on HcError catch (e) {
      // The same computer by another address: its core has to let go of it first. It has just answered there.
      if (e.kind != 'already_added') rethrow;
      await link.call('machine.rm', {'machine': old});
      try {
        await link.call('machine.add', {'target': target, 'name': name});
      } catch (_) {
        if (was != null && was.isNotEmpty) await link.call('machine.add', {'target': was, 'name': old});
        rethrow;
      }
      return;
    }
    try {
      await link.call('machine.rm', {'machine': old});
    } catch (_) {
      await link.call('machine.rm', {'machine': added});
      rethrow;
    }
    if (added != name) await link.call('machine.rename', {'machine': added, 'new_name': name});
  }

  /// Removes [m], a machine another one's core reaches, from that core, which is where it comes from.
  Future<void> removeSshMachine(String m) async {
    final root = parentOf(m)!;
    await _core('remove ${nameOf(m)}', root, 'machine.rm', {'machine': m.substring(m.lastIndexOf('/') + 1)});
    await _discover(root);
  }

  /// One herdr-core call on [m]'s link; failures go to [onError] as "Could not [what]", and give null.
  Future<dynamic> _core(String what, String m, String method, Map<String, dynamic> params) async {
    final link = _route(m).$1;
    try {
      if (link == null) throw HcError('unavailable', '${nameOf(parentOf(m) ?? m)} is not connected');
      return await link.call(method, params) ?? true;
    } catch (e) {
      debugPrint('$method on $m failed: $e');
      onError?.call('Could not $what: $e');
      return null;
    }
  }

  /// Renames [m] and/or moves it to [to] (another SSH target), keeping its place in the list and its on/off
  /// state. The machines its core reaches are found again at the new address.
  void updateMachine(String m, {required String to, required String name}) {
    _machines = [
      for (final x in _machines)
        if (x == m) to else if (x != to) x
    ];
    _names = {..._names}..remove(m);
    if (name.isNotEmpty) _names[to] = name;
    if (to != m) {
      final (active, off) = (machine, _off.contains(m));
      _forget([m, ..._machines.where((x) => parentOf(x) == m)]);
      if (off) _off = {..._off, to};
      if (active == m || parentOf(active) == m) _setActive(to);
    }
    _saveMachines();
    notifyListeners();
  }

  /// Puts the machines [m]'s core reaches (`hc machine ls` there) right after it, named as there, and
  /// forgets the ones it no longer does.
  Future<void> _discover(String m) async {
    final link = _conns[m]?.link;
    if (parentOf(m) != null || link == null || _retargeting.contains(m)) return;
    try {
      final res = await link.call('machine.list') as Map;
      if (_retargeting.contains(m)) return;
      _applyDiscovered(m, res['machines'] as List);
    } catch (_) {}
  }

  void _applyDiscovered(String m, List found) {
    if (parentOf(m) != null || !_machines.contains(m)) return;
    final children = {for (final f in found) '$m/m/${f['name']}': '${f['name']}'};
    final newTargets = {for (final f in found) '$m/m/${f['name']}': '${f['target'] ?? ''}'};
    var stateChanged = false;
    for (final f in found) {
      final c = _conns.putIfAbsent('$m/m/${f['name']}', _Conn.new);
      // One switched off stays off, though its line from [m] is up.
      final up = f['state'] == 'connected' && isConnected(m) && !_off.contains('$m/m/${f['name']}');
      if (c.connected != up) {
        c.connected = up;
        stateChanged = true;
        if (up) _fetchLayout('$m/m/${f['name']}');
      }
      final failure = up || f['state'] == 'connected' ? null : (f['why'] as String?) ?? '${f['name']} is ${'${f['state']}'.replaceAll('_', ' ')}';
      if (c.failure != failure) {
        c.failure = failure;
        stateChanged = true;
      }
    }
    final removed = _machines.where((x) => parentOf(x) == m && !children.containsKey(x)).toList();
    final kept = _machines.where((x) => parentOf(x) == m && children.containsKey(x)).toList();
    final added = children.keys.where((x) => !_machines.contains(x)).toList();
    final namesChanged = children.entries.any((e) => _names[e.key] != e.value);
    final targetsChanged = newTargets.entries.any((e) => _targets[e.key] != e.value);
    if (removed.isEmpty && added.isEmpty && !namesChanged && !targetsChanged) {
      if (stateChanged) notifyListeners();
      return;
    }
    if (removed.isNotEmpty) {
      _forget(removed);
      _targets = {..._targets}..removeWhere((k, _) => removed.contains(k));
    }
    _targets = {..._targets, ...newTargets};
    if (!_machines.contains(machine)) _setActive(m);
    final i = _machines.indexOf(m);
    if (added.isNotEmpty) {
      _machines = [..._machines.sublist(0, i + 1 + kept.length), ...added, ..._machines.sublist(i + 1 + kept.length)];
    }
    _names = {..._names, for (final e in children.entries) e.key: e.value};
    _saveMachines();
    for (final x in added) {
      _rebuild(x);
    }
    notifyListeners();
  }

  /// Rereads the machines every connected core reaches.
  Future<void> discoverMachines() async {
    final roots = _machines.where((x) => parentOf(x) == null && isConnected(x)).toList();
    for (final r in roots) {
      await _discover(r);
    }
  }

  Timer? _discoveryTimer;
  int _ticks = 0;

  void _startDiscoveryTimer() {
    if (!_started || _disposed) return;
    _discoveryTimer?.cancel();
    _discoveryTimer = Timer.periodic(const Duration(seconds: 10), (_) {
      if (!_started || _disposed) return;
      if (WidgetsBinding.instance.lifecycleState != null &&
          WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
        return;
      }
      discoverMachines();
      _machines.forEach(_keep);
      // Usage moves slowly, and herdr-usage itself asks each provider every two to five minutes.
      if (++_ticks % 6 == 0) {
        for (final r in _machines.where((x) => parentOf(x) == null && isConnected(x))) {
          _fetchUsage(r);
        }
        refreshGit();
        refreshAgyTitles();
      } else {
        // Active machine refreshes every 10 s on the timer that's already awake for discovery;
        // never runs while the app is out of sight.
        refreshGit(only: machine);
      }
    });
  }

  void _stopDiscoveryTimer() {
    _discoveryTimer?.cancel();
    _discoveryTimer = null;
  }

  void _saveMachines() => SharedPreferences.getInstance().then((p) => p
    ..setStringList('hc_machines', _machines)
    ..setStringList('hc_machine_names', [for (final e in _names.entries) '${e.key}=${e.value}'])
    ..setStringList('hc_machines_off', _off.toList()));

  /// Shows [machine] (as stored in [machines]) as it is: one the user disconnected stays off. The others
  /// stay as they are.
  void switchMachine(String machine) => configure(machine, connect: false);

  void selectPane(String paneId) {
    _conns.putIfAbsent(machine, _Conn.new).selectedPaneId = paneId;
    if (_watching(machine)) _markSeen(machine, paneId);
    _native('cancel', {'key': '$machine/$paneId'});
    notifyListeners();
  }

  /// Selects the tab's focused pane (or its first).
  void selectTab(String tabId) {
    final pane = snapshot?.paneOfTab(tabId);
    if (pane != null) selectPane(pane);
  }

  /// Selects the workspace's active tab.
  void selectWorkspace(String workspaceId) {
    final ws = snapshot?.workspaces.where((w) => w.id == workspaceId).firstOrNull;
    final tab = ws?.activeTabId ?? snapshot?.tabs.where((t) => t.workspaceId == workspaceId).firstOrNull?.id;
    if (tab != null) selectTab(tab);
  }

  /// Selects the previous tab in the active workspace.
  void previousTab() {
    final pane = selectedPane;
    final s = snapshot;
    if (pane == null || s == null) return;
    final tabs = s.tabs.where((t) => t.workspaceId == pane.workspaceId).toList();
    final idx = tabs.indexWhere((t) => t.id == pane.tabId);
    if (idx > 0) selectTab(tabs[idx - 1].id);
  }

  /// Selects the next tab in the active workspace.
  void nextTab() {
    final pane = selectedPane;
    final s = snapshot;
    if (pane == null || s == null) return;
    final tabs = s.tabs.where((t) => t.workspaceId == pane.workspaceId).toList();
    final idx = tabs.indexWhere((t) => t.id == pane.tabId);
    if (idx >= 0 && idx < tabs.length - 1) selectTab(tabs[idx + 1].id);
  }

  /// Selects tab at [index] (0-based) in the active workspace.
  void selectTabAt(int index) {
    final pane = selectedPane;
    final s = snapshot;
    if (pane == null || s == null) return;
    final tabs = s.tabs.where((t) => t.workspaceId == pane.workspaceId).toList();
    if (index >= 0 && index < tabs.length) selectTab(tabs[index].id);
  }

  /// Moves the active tab one position to the left.
  void moveTabPrevious() {
    final pane = selectedPane;
    final s = snapshot;
    if (pane == null || s == null) return;
    final tabs = s.tabs.where((t) => t.workspaceId == pane.workspaceId).toList();
    final idx = tabs.indexWhere((t) => t.id == pane.tabId);
    if (idx > 0) moveTab(tabs[idx].id, tabs[idx - 1].id);
  }

  /// Moves the active tab one position to the right.
  void moveTabNext() {
    final pane = selectedPane;
    final s = snapshot;
    if (pane == null || s == null) return;
    final tabs = s.tabs.where((t) => t.workspaceId == pane.workspaceId).toList();
    final idx = tabs.indexWhere((t) => t.id == pane.tabId);
    if (idx >= 0 && idx < tabs.length - 1) moveTab(tabs[idx].id, tabs[idx + 1].id);
  }

  static const urgency = ['blocked', 'working', 'monitoring', 'done', 'idle'];

  /// The agents page's sections, in order, as Herdr's: what needs you, what's done, then what runs.
  static const sections = ['blocked', 'done', 'working', 'monitoring', 'idle'];

  /// All agents across active machines, in the agents page's order ([agentTree]).
  List<(String, SessionSnapshot, AgentModel, PaneModel?)> agentRows() => [for (final r in agentTree()) r.row];

  /// The agents page, as Herdr's agents list: each agent followed by its sub-agents (those it started,
  /// `parent`, on its machine), a level deeper each, unless they're pinned. Pinned ones come first, then by
  /// [sections] (no status counts as idle), then most recently changed first. An agent's [section] is its
  /// own status or a helper's more urgent one, where a helper's done is its own news (idle for its parent),
  /// and its helpers are in it too; pinned ones are in `pinned`.
  List<({(String, SessionSnapshot, AgentModel, PaneModel?) row, int depth, String section})> agentTree() {
    final rows = <(String, SessionSnapshot, AgentModel, PaneModel?)>[];
    for (final m in _machines) {
      if (isHidden(m)) continue;
      final s = snapshotOf(m);
      if (s == null) continue;
      final pane = {for (final p in s.panes) p.id: p};
      for (final a in s.agents) {
        rows.add((m, s, a, pane[a.paneId]));
      }
    }
    String key((String, SessionSnapshot, AgentModel, PaneModel?) r) => '${r.$1}/${r.$3.paneId}';
    final byKey = {for (final r in rows) key(r): r};
    final kids = <String, List<(String, SessionSnapshot, AgentModel, PaneModel?)>>{};
    final tops = <(String, SessionSnapshot, AgentModel, PaneModel?)>[];
    for (final r in rows) {
      final parent = r.$3.parent == null ? null : '${r.$1}/${r.$3.parent}';
      if (parent != null && parent != key(r) && byKey.containsKey(parent) && !r.$3.pinned) {
        (kids[parent] ??= []).add(r);
      } else {
        tops.add(r);
      }
    }
    int rank(String status) => switch (sections.indexOf(status.toLowerCase())) { -1 => sections.length - 1, final i => i };
    // The most urgent of its own status and its helpers', each helper's done as idle (a few levels deep at most).
    int urgency((String, SessionSnapshot, AgentModel, PaneModel?) r, {bool own = true, int depth = 0}) => [
          rank(!own && r.$3.status == 'done' ? 'idle' : r.$3.status),
          if (depth < 8)
            for (final k in kids[key(r)] ?? const <(String, SessionSnapshot, AgentModel, PaneModel?)>[])
              urgency(k, own: false, depth: depth + 1),
        ].reduce(math.min);
    DateTime at((String, SessionSnapshot, AgentModel, PaneModel?) r) => changedAt(r.$3.paneId, r.$1) ?? DateTime(0);
    int recent((String, SessionSnapshot, AgentModel, PaneModel?) x, (String, SessionSnapshot, AgentModel, PaneModel?) y) =>
        switch (at(y).compareTo(at(x))) { 0 => (y.$3.stateChangeSeq ?? 0) - (x.$3.stateChangeSeq ?? 0), final c => c };
    int order((String, SessionSnapshot, AgentModel, PaneModel?) r) => r.$3.pinned ? -1 : urgency(r);
    tops.sort((x, y) => order(x) != order(y) ? order(x) - order(y) : recent(x, y));
    final out = <({(String, SessionSnapshot, AgentModel, PaneModel?) row, int depth, String section})>[];
    void add((String, SessionSnapshot, AgentModel, PaneModel?) r, int depth, String section) {
      out.add((row: r, depth: depth, section: section));
      final mine = [...?kids[key(r)]]..sort((x, y) => rank(x.$3.status) != rank(y.$3.status)
          ? rank(x.$3.status) - rank(y.$3.status)
          : recent(x, y));
      if (depth < 8) {
        for (final k in mine) {
          add(k, depth + 1, section);
        }
      }
    }

    for (final r in tops) {
      add(
          r,
          0,
          r.$3.pinned ? 'pinned' : sections[urgency(r)]);
    }
    return out;
  }

  /// The agent (machine, pane) [step] places from the one on screen, wrapping around,
  /// in the order shown on the agents page. Null with nowhere else to go.
  (String, String)? agentAt(int step) {
    final all = [for (final r in agentRows()) (r.$1, r.$3.paneId)];
    final i = all.indexOf((machine, selectedPaneId ?? ''));
    if (all.isEmpty || (i >= 0 && all.length == 1)) return null;
    // Off the list (a plain shell), the first step forward is the first agent, and back the last.
    final next = i < 0 ? (step > 0 ? 0 : all.length - 1) : (i + step) % all.length;
    return all[(next + all.length) % all.length];
  }

  /// Shows the agent [step] places from the one on screen ([agentAt]).
  void stepAgent(int step) {
    final (m, pane) = agentAt(step) ?? (machine, selectedPaneId ?? '');
    if (m != machine) switchMachine(m);
    if (pane.isNotEmpty) selectPane(pane);
  }

  /// Cycles to the next agent needing attention (in 'blocked' / Needs you state, or 'done' if none are blocked).
  void jumpToAttention() {
    final on = _machines
        .where((m) => !_off.contains(m) && (parentOf(m) == null || !_off.contains(parentOf(m)!)) && snapshotOf(m) != null)
        .toList();
    final urgent = <(String, String)>[];
    for (final m in on) {
      final s = snapshotOf(m);
      if (s == null) continue;
      for (final a in s.agents) {
        if (a.status == 'blocked') urgent.add((m, a.paneId));
      }
    }
    if (urgent.isEmpty) {
      for (final m in on) {
        final s = snapshotOf(m);
        if (s == null) continue;
        for (final a in s.agents) {
          if (a.status == 'done') urgent.add((m, a.paneId));
        }
      }
    }
    if (urgent.isNotEmpty) {
      final currentKey = (machine, selectedPaneId ?? '');
      final currentIdx = urgent.indexWhere((x) => x.$1 == currentKey.$1 && x.$2 == currentKey.$2);
      final next = urgent[(currentIdx + 1) % urgent.length];
      if (machine != next.$1) switchMachine(next.$1);
      selectPane(next.$2);
    }
  }

  /// [m] and, for a bridge, the machines it reaches.
  List<String> _withChildren(String m) => [m, ..._machines.where((x) => parentOf(x) == m)];

  /// Puts [m] at [to] among its siblings: a bridge among the bridges, taking the machines it reaches along,
  /// or one a bridge reaches among that bridge's others, which stay right after it. The order is the app's own.
  void moveMachine(String m, int to) {
    final parent = parentOf(m);
    final siblings = _machines.where((x) => parentOf(x) == parent).toList()
      ..remove(m)
      ..insert(to, m);
    final rest = _machines.where((x) => parentOf(x) != parent).toList();
    _machines = parent == null
        ? [for (final b in siblings) ..._withChildren(b)]
        : (rest..insertAll(rest.indexOf(parent) + 1, siblings));
    _saveMachines();
    notifyListeners();
  }

  /// Disconnects [m] (the active machine by default), closing its connection (and those it reaches),
  /// and keeps it off until [connect]ed.
  void disconnect([String? m]) {
    final target = m ?? machine;
    _off = {..._off, target};
    _withChildren(target).forEach(_close);
    _saveMachines();
    notifyListeners();
  }

  void connect([String? m]) {
    final target = m ?? machine;
    _off = {..._off}..remove(target);
    _saveMachines();
    notifyListeners();
    // One its parent reaches is back with the parent's next list: ask now rather than in up to 10 s.
    if (parentOf(target) case final p?) _discover(p);
  }

  void _apply(String m, SessionSnapshot snapshot) {
    final c = _conns.putIfAbsent(m, _Conn.new);
    final before = c.raw;
    c.raw = snapshot;
    _show(m);
    for (final e in _feeds.entries) {
      final slash = e.key.lastIndexOf('/');
      if (e.key.substring(0, slash) != m) continue;
      for (final f in e.value) {
        _tellFeed(f, m, e.key.substring(slash + 1));
      }
    }
    if (before != null && !c.restored) {
      for (final h in before.hibernated) {
        if (snapshot.hibernatedOf(h.paneId) == null && snapshot.panes.any((p) => p.id == h.paneId)) {
          c.wokeAt[h.paneId] = clock();
        }
      }
    }
    // After a dropout [before] is the last snapshot seen, so what changed meanwhile still alerts.
    // Since the agents were kept, too much may have: the list says it.
    if (before != null && (_alerts || _aloud.isNotEmpty) && !c.restored) _alertChanges(m, before, snapshot);
    // A turn that ends has likely changed its checkout: ask git now rather than with the next minute's.
    if (before != null) {
      final turns = {for (final a in before.agents) a.paneId: a.completionSeq};
      final ended = {
        for (final a in snapshot.agents)
          if (turns.containsKey(a.paneId) && (a.completionSeq ?? 0) > (turns[a.paneId] ?? 0)) a.paneId
      };
      if (ended.isNotEmpty) {
        final spaces = {for (final p in snapshot.panes) if (ended.contains(p.id)) p.workspaceId};
        _fetchGit(m, {for (final w in snapshot.workspaces) if (spaces.contains(w.id)) w.folder});
      }
    }
    // A pane gone mustn't leave its completion count, nor its mute, to a later one.
    c.completions.removeWhere((id, _) => !snapshot.panes.any((p) => p.id == id));
    c.wokeAt.removeWhere((id, _) => !snapshot.panes.any((p) => p.id == id));
    c.stoppedAt.removeWhere((id, _) => !snapshot.panes.any((p) => p.id == id));
    for (final k in _stopping.keys.toList()) {
      final cut = k.lastIndexOf('/');
      if (cut < 0 || k.substring(0, cut) != m) continue;
      final id = k.substring(cut + 1);
      final alive = snapshot.panes.any((p) => p.id == id);
      final status = snapshot.agentOf(id)?.status ?? snapshot.panes.where((p) => p.id == id).firstOrNull?.agentStatus;
      if (!alive || status != 'working') {
        _stopping.remove(k);
        _stoppingTimers.remove(k)?.cancel();
      }
    }
    _heldQueues.removeWhere((k) {
      final cut = k.lastIndexOf('/');
      return cut >= 0 && k.substring(0, cut) == m && !snapshot.panes.any((p) => p.id == k.substring(cut + 1));
    });
    if (c.connected && !c.restored) _drainQueues(m, before, snapshot);
    // Until the layout is in, tabbed panes without a running agent are missing, not gone.
    if (c.layout == null || c.restored) return notifyListeners();
    // A pane id has no slash, so the key's machine is all before its last one.
    bool isGone(String k) => k.substring(0, k.lastIndexOf('/')) == m && !snapshot.panes.any((p) => '$m/${p.id}' == k);
    final gone = _muted.where(isGone);
    if (gone.isNotEmpty) {
      _muted = _muted.difference(gone.toSet());
      SharedPreferences.getInstance().then((p) => p.setStringList('muted_panes', _muted.toList()));
    }
    if (_aloud.any(isGone)) {
      _aloud = {..._aloud}..removeWhere(isGone);
      SharedPreferences.getInstance().then((p) => p.setStringList('read_aloud_panes', _aloud.toList()));
    }
    notifyListeners();
  }

  /// Panes, tabs and workspaces (`machine/id`) closed but still undoable: left out of what's shown until
  /// they're closed or the close is undone ([closeUnlessUndone]).
  final _hidden = <String>{};

  /// Shows [m]'s snapshot less what's [_hidden], moving to another pane if the selected one went.
  void _show(String m) {
    final c = _conns[m]!;
    final s = c.raw!;
    bool hidden(String id) => _hidden.contains('$m/$id');
    final before = c.snapshot;
    // What closing takes with it goes too, as the Herdr app closes it: a tab with its last pane, a space
    // with its last tab.
    bool emptied(String tab) {
      final own = s.panes.where((p) => p.tabId == tab);
      return own.isNotEmpty && own.every((p) => hidden(p.id));
    }

    final tabs = s.tabs.where((t) => !hidden(t.id) && !hidden(t.workspaceId) && !emptied(t.id)).toList();
    // Agents outside any tab (sub-agents, `hc run`) stay: only a hidden tab hides its panes.
    final panes = s.panes.where((p) => !hidden(p.id) && (p.tabId.isEmpty || tabs.any((t) => t.id == p.tabId))).toList();
    final now = c.snapshot = _hidden.isEmpty
        ? s
        : SessionSnapshot(
            focusedPaneId: s.focusedPaneId,
            workspaces: s.workspaces
                .where((w) =>
                    !hidden(w.id) &&
                    (tabs.any((t) => t.workspaceId == w.id) || !s.tabs.any((t) => t.workspaceId == w.id)))
                .toList(),
            tabs: tabs,
            panes: panes,
            agents: s.agents.where((a) => panes.any((p) => p.id == a.paneId)).toList(),
            hibernated: s.hibernated.where((h) => !hidden(h.paneId)).toList(),
          );
    final wasInBefore = before?.panes.any((p) => p.id == c.selectedPaneId) ?? false;
    if (c.selectedPaneId == null || (wasInBefore && !now.panes.any((p) => p.id == c.selectedPaneId))) {
      // Everything hidden isn't herdr left empty: no new workspace for that.
      c.selectedPaneId = now.panes.isEmpty && s.panes.isNotEmpty ? null : _fallbackPane(m, c.selectedPaneId, before, now);
    }
  }

  /// Hides [keys] (`machine/id` of panes, tabs or workspaces) at once, and once [undone] completes shows
  /// them again: after [close] has closed them, unless it was undone, which also selects again the pane that
  /// was selected if the close took it away.
  Future<void> closeUnlessUndone(List<String> keys, Future<bool> undone, Future<void> Function() close) async {
    void show() {
      for (final m in _conns.keys) {
        if (_conns[m]!.raw != null) _show(m);
      }
      notifyListeners();
    }

    final selected = {for (final e in _conns.entries) e.key: e.value.selectedPaneId};
    _hidden.addAll(keys);
    show();
    selected.removeWhere((m, id) => _conns[m]!.selectedPaneId == id);
    final wasUndone = await undone;
    if (!wasUndone) await close();
    _hidden.removeAll(keys);
    show();
    if (wasUndone) {
      for (final e in selected.entries) {
        final c = _conns[e.key]!;
        if (e.value != null && c.snapshot?.panes.any((p) => p.id == e.value) == true) c.selectedPaneId = e.value;
      }
      notifyListeners();
    }
  }

  /// The pane to show once the selected one is gone (its shell exited, or its tab or workspace closed):
  /// another pane of its tab, else the tab before it (after it, if it was first), else the workspace
  /// before it (or after). When the last pane anywhere on the active machine is gone it opens a new
  /// workspace.
  String? _fallbackPane(String m, String? selected, SessionSnapshot? before, SessionSnapshot now) {
    final gone = before?.panes.where((p) => p.id == selected).firstOrNull;
    if (gone == null) return now.focusedPaneId ?? now.panes.firstOrNull?.id;
    if (now.panes.isEmpty) return null;
    List<String> around(List<String> ids, String id) {
      final i = ids.indexOf(id);
      return [...ids.sublist(0, i).reversed, ...ids.sublist(i + 1)];
    }

    final tabs = [
      for (final t in before!.tabs)
        if (t.workspaceId == gone.workspaceId) t.id
    ];
    for (final tabId in [gone.tabId, ...around(tabs, gone.tabId)]) {
      final pane = now.paneOfTab(tabId);
      if (pane != null) return pane;
    }
    for (final wsId in around([for (final w in before.workspaces) w.id], gone.workspaceId)) {
      final ws = now.workspaces.where((w) => w.id == wsId).firstOrNull;
      final pane =
          now.paneOfTab(ws?.activeTabId) ?? now.paneOfTab(now.tabs.where((t) => t.workspaceId == wsId).firstOrNull?.id);
      if (pane != null) return pane;
    }
    return now.focusedPaneId ?? now.panes.first.id;
  }

  /// Alerts on agents that just started waiting for input or just completed work. Completion is read
  /// from `completion_seq`, which herdr bumps on every completion: `done` only lasts until the pane is
  /// viewed, so an agent whose pane is on screen goes straight from working to idle.
  void _alertChanges(String m, SessionSnapshot before, SessionSnapshot now) {
    final watching = _watching(m);
    final completions = _conns[m]!.completions;
    for (final pane in now.panes) {
      final was = before.panes.where((p) => p.id == pane.id).firstOrNull;
      final wasAgent = before.agents.where((a) => a.paneId == pane.id).firstOrNull;
      final agent = now.agents.where((a) => a.paneId == pane.id).firstOrNull;
      final seen = completions[pane.id] ?? wasAgent?.completionSeq ?? 0;
      final seq = agent?.completionSeq ?? 0;
      if (seq > seen) completions[pane.id] = seq;

      final wasBlocked = wasAgent?.status == 'blocked' || was?.agentStatus == 'blocked';
      final blocked = !wasBlocked && (agent?.status == 'blocked' || pane.agentStatus == 'blocked');
      // A turn also ends when the agent stops to ask: that's the needs-you alert, not a second one.
      final finished = wasAgent != null && seq > seen && agent?.status != 'blocked' && pane.agentStatus != 'blocked';
      if (!blocked && !finished) continue;
      if (_justWoke(m, pane.id)) continue;
      if (finished && !blocked && _justStopped(m, pane.id)) continue;
      final aloud = canSpeak && isReadAloud(m, pane.id);
      if (!_alerts && !aloud) continue;
      final willAlert = !watching || pane.id != selectedPaneId;
      final muted = _muted.contains('$m/${pane.id}');
      final said = _keepChat(
        m,
        pane.id,
        aloud: aloud,
        forAlert: finished && willAlert && _alerts && _alertFinished && !muted,
      )..ignore();
      _keep(m, now: true);
      if (muted) continue;
      if (aloud) _readAloud(m, pane.id, said, seq, asking: blocked).ignore();
      if (!_alerts) continue;
      if (blocked && !_alertBlocked) continue;
      if (finished && !_alertFinished) continue;
      final agentName = (agent?.name.isNotEmpty == true ? agent?.name : wasAgent?.name) ?? '';
      // "Claude needs you", what it's on, and where it runs.
      final who = agentName.isEmpty ? l10n.notifAnAgent : agentName[0].toUpperCase() + agentName.substring(1);
      final title = blocked ? l10n.notifWhoNeedsYou(who) : l10n.notifWhoFinished(who);
      final place = [now.placeOf(pane), nameOf(m)].where((s) => s.isNotEmpty).join(' · ');
      final iconName = agentName.isNotEmpty ? agentName : pane.terminalTitle;
      final iconBytes = agentIconBytes(iconName);

      void playLinuxSound() {
        final file = File('${Directory.systemTemp.path}/${blocked ? 'herdr_blocked.mp3' : 'herdr_done.mp3'}');
        final path = file.existsSync() ? file.path : null;
        final soundName = blocked ? 'dialog-warning' : 'complete';

        void playFallback() {
          Process.run('canberra-gtk-play', ['-i', soundName]).then((res) {
            if (res.exitCode != 0) {
              Process.run('paplay', ['/usr/share/sounds/freedesktop/stereo/$soundName.oga']).then((res2) {
                if (res2.exitCode != 0) {
                  Process.run('pw-play', ['/usr/share/sounds/freedesktop/stereo/$soundName.oga']).ignore();
                }
              }).ignore();
            }
          }).ignore();
        }

        if (path != null) {
          Process.run('pw-play', [path]).then((res) {
            if (res.exitCode != 0) {
              Process.run('paplay', [path]).then((res2) {
                if (res2.exitCode != 0) playFallback();
              }).ignore();
            }
          }).ignore();
        } else {
          playFallback();
          warmAlertSounds().ignore();
        }
      }

      if (willAlert) {
        final alert = {
          'key': '$m/${pane.id}',
          'title': title,
          'text': pane.terminalTitle,
          'place': place,
          'machine': m,
          'pane': pane.id,
          'urgent': blocked,
          // Not to one that asks something: text could answer its prompt.
          'reply': finished && canChat(m, pane.id),
          if (iconBytes != null) 'icon': iconBytes,
        };

        void postAlert({String? text, String? speech}) {
          _native('alert', {
            ...alert,
            if (text != null) 'text': text,
            if (speech != null) 'speak': speech,
          });
          if (Platform.isLinux && _alertDesktop) {
            final iconPath = agentIconPath(iconName) ?? 'utilities-terminal';
            Process.run('notify-send', [
              '-a',
              'Herdr',
              '-u',
              blocked ? 'critical' : 'normal',
              '-i',
              iconPath,
              title,
              [text ?? pane.terminalTitle, place].where((s) => s.isNotEmpty).join('\n'),
            ]).ignore();
          }
        }

        final waitForSaid = finished && canChat(m, pane.id) && isConnected(m) && (aloud || saved != null);
        if (waitForSaid) {
          _native('awake');
          said.timeout(const Duration(seconds: 8), onTimeout: () => null).then((items) {
            final current = snapshotOf(m)?.agentOf(pane.id);
            if (_disposed || current?.completionSeq != seq || current?.status == 'blocked') return;
            if (_watching(m) && pane.id == selectedPaneId) return;
            if (!_alerts || !_alertFinished || _muted.contains('$m/${pane.id}')) return;
            final text = lastSaid(items ?? const []);
            final speech = canSpeak ? toSpeak(items ?? const []) : null;
            postAlert(text: text, speech: speech);
            if (Platform.isLinux && _alertSound) playLinuxSound();
          }).ignore();
        } else {
          postAlert();
          if (Platform.isLinux && _alertSound) playLinuxSound();
          if (blocked && canSpeak) {
            said.then((items) {
              final speech = toSpeak(items ?? const [], asking: true);
              final current = snapshotOf(m)?.agentOf(pane.id);
              if (speech == null || _disposed || current?.status != 'blocked') return;
              _native('alert', {...alert, 'speak': speech, 'update': true});
            }).ignore();
          }
        }
      } else {
        if (Platform.isAndroid) _native('sound', {'urgent': blocked});
        if (Platform.isLinux && _alertSound) playLinuxSound();
      }
    }
  }

  /// Runs a Herdr app command on the machine whose window shows [on]'s spaces (the machine the phone
  /// dials: its window shows the machines its core reaches too), through herdr-core. Spaces and tabs are
  /// the app's, so changing them needs its window open there; without it (no app, or no window), [without]
  /// does what herdr-core alone can instead, when given. Failures go to [onError] as "Could not [what]";
  /// gives the command's answer, or null on failure.
  Future<dynamic> _app(String what, String command, Map<String, dynamic> args,
      {String? on, bool report = true, Future<dynamic> Function()? without}) async {
    final m = on ?? machine;
    final root = parentOf(m) ?? m;
    // The window names a reached machine's spaces, tabs and panes `<machine>/<id>`.
    if (parentOf(m) != null) {
      final prefix = '${m.substring(m.lastIndexOf('/') + 1)}/';
      args = {
        for (final e in args.entries)
          e.key: const {'id', 'space', 'pane'}.contains(e.key) && e.value is String ? '$prefix${e.value}' : e.value,
      };
    }
    try {
      final ExecResult res;
      try {
        res = await _exec(root, ['herdr-app', 'do', command, jsonEncode(args)], timeout: 20);
      } on HcError catch (e) {
        // Run without a shell, a missing program fails to start rather than exiting 127.
        // herdr-core may well be there (a headless server): it's the desktop app, which keeps the spaces, that isn't.
        if (e.kind == 'spawn_failed') {
          if (without != null) return await without();
          throw "${nameOf(root)} has no Herdr desktop app, which keeps its spaces and tabs: reach it through a "
              'computer running Herdr to change them';
        }
        rethrow;
      }
      final (out, err) = (res.out.trim(), res.err.trim());
      if (res.code != 0) {
        if (err.contains('no Herdr window')) {
          if (without != null) return await without();
          throw 'open Herdr on ${nameOf(root)} to change its spaces';
        }
        throw _parseError(out.isNotEmpty ? out : err);
      }
      try {
        return out.isEmpty ? true : jsonDecode(out);
      } on FormatException {
        return true;
      }
    } catch (e) {
      debugPrint('herdr-app do $command on $root failed: $e');
      if (report) onError?.call('Could not $what: $e');
      return null;
    }
  }

  /// Runs [argv] (no shell) on [m], through the herdr-core of the machine the phone dials: its exit code and
  /// what it wrote. Throws when it can't run. [input] is its stdin; with [pack], what it writes comes compressed.
  Future<ExecResult> _exec(String m, List<String> argv,
      {int timeout = 60, Uint8List? input, bool pack = false}) async {
    final root = parentOf(m) ?? m;
    final link = _conns[root]?.link;
    if (link == null) throw '${nameOf(root)} is not connected';
    final Map res;
    try {
      res = await link.call('machine.exec', {
        'argv': pack ? Packed.argv(argv) : argv,
        if (root != m) 'on': m.substring(m.lastIndexOf('/') + 1),
        if (input != null) 'input': base64.encode(input),
        'timeout': timeout,
      }).timeout(Duration(seconds: timeout + 30)) as Map;
    } on TimeoutException {
      throw HcError('unavailable', 'No answer');
    }
    List<int> bytes(Object? b) => base64.decode('${b ?? ''}');
    final cut = res['truncated'] == true || res['timed_out'] == true;
    var (out, code) = (bytes(res['stdout']), res['code'] as int? ?? -1);
    if (pack) {
      // Cut short, it can't be unpacked: nobody reads a truncated answer.
      if (cut) {
        out = const [];
      } else {
        (out, code) = Packed.open(out, code);
      }
    }
    return (
      code: code,
      out: utf8.decode(out, allowMalformed: true),
      err: utf8.decode(bytes(res['stderr']), allowMalformed: true),
      truncated: cut,
    );
  }

  String _parseError(dynamic e) {
    try {
      final text = e.toString();
      final data = jsonDecode(text.substring(text.indexOf('{')));
      if (data is Map && data['error'] != null) return data['error'].toString();
      if (data is Map && data['message'] != null) return data['message'].toString();
    } catch (_) {}
    return e.toString();
  }

  /// The colours a space can have, as the Herdr app's spaces sidebar names them, in its order.
  static const spacePalette = ['ansi6', 'ansi3', 'ansi4', 'ansi5', 'ansi2', 'ansi1'];

  /// Each space's colour (`m#id`: a [spacePalette] colour), the phone's own (pref `space_colors`): the desktop
  /// keeps its own in memory, where the phone can't set it.
  Map<String, String> _spaceColors = {};

  /// [m]'s space [id]'s colour, null for none (`~`'s), which is the palette's first.
  String? spaceColorOf(String m, String id) => _spaceColors['$m#$id'];

  void setSpaceColor(String m, String id, String color) {
    _spaceColors['$m#$id'] = color;
    _saveSpaceColors();
    notifyListeners();
  }

  void _saveSpaceColors() => SharedPreferences.getInstance()
      .then((p) => p.setStringList('space_colors', [for (final e in _spaceColors.entries) '${e.key}=${e.value}']));

  /// Per-machine space order kept on the phone (pref `space_order`, JSON map) when the Herdr desktop app isn't
  /// available to reorder spaces, or for phone-owned/loose spaces. Cleared when a desktop layout update changes
  /// the space order or `space.move` succeeds.
  Map<String, List<String>> _spaceOrder = {};

  void _setSpaceOrder(String m, List<WorkspaceModel> list) {
    _spaceOrder[m] = [for (final w in list) w.id];
    _saveSpaceOrder();
  }

  void _saveSpaceOrder() =>
      SharedPreferences.getInstance().then((p) => p.setString('space_order', jsonEncode(_spaceOrder)));

  bool _groupBySpace = false;

  /// Whether the Agents tab groups agents by space instead of by priority (pref `agents_group_by_space`).
  bool get groupBySpace => _groupBySpace;

  void setGroupBySpace(bool value) {
    if (_groupBySpace == value) return;
    _groupBySpace = value;
    SharedPreferences.getInstance().then((p) => p.setBool('agents_group_by_space', value));
    notifyListeners();
  }

  /// Optional custom emoji icons for spaces (`m#wsId`, pref `space_icons`).
  Map<String, String> _spaceIcons = {};

  /// Optional custom image icons for spaces (`m#wsId`, pref `space_icon_images`, base64-encoded).
  Map<String, Uint8List> _spaceImages = {};

  String? spaceEmoji(String m, String wsId) => _spaceIcons['$m#$wsId'];

  Uint8List? spaceImage(String m, String wsId) => _spaceImages['$m#$wsId'];

  Uint8List? spaceIconOf(String m, WorkspaceModel ws) => _spaceImages['$m#${ws.id}'] ?? ws.icon;

  bool hasCustomSpaceIcon(String m, String wsId) =>
      _spaceIcons.containsKey('$m#$wsId') || _spaceImages.containsKey('$m#$wsId');

  void _saveSpaceImages() {
    final encoded = jsonEncode({for (final e in _spaceImages.entries) e.key: base64.encode(e.value)});
    SharedPreferences.getInstance().then((p) => p.setString('space_icon_images', encoded));
  }

  void setSpaceEmoji(String m, String wsId, String emoji) {
    final key = '$m#$wsId';
    final trimmed = emoji.trim();
    var changedIcons = false;
    var changedImages = false;
    if (trimmed.isEmpty) {
      changedIcons = _spaceIcons.remove(key) != null;
    } else {
      final first = trimmed.characters.first;
      if (_spaceIcons[key] != first) {
        _spaceIcons[key] = first;
        changedIcons = true;
      }
      changedImages = _spaceImages.remove(key) != null;
    }
    if (!changedIcons && !changedImages) return;
    if (changedIcons) {
      SharedPreferences.getInstance().then((p) => p.setString('space_icons', jsonEncode(_spaceIcons)));
    }
    if (changedImages) _saveSpaceImages();
    notifyListeners();
  }

  void setSpaceImage(String m, String wsId, Uint8List? bytes) {
    final key = '$m#$wsId';
    if (bytes == null || bytes.isEmpty) {
      if (_spaceImages.remove(key) == null) return;
      _saveSpaceImages();
      notifyListeners();
      return;
    }
    _spaceImages[key] = bytes;
    if (_spaceIcons.remove(key) != null) {
      SharedPreferences.getInstance().then((p) => p.setString('space_icons', jsonEncode(_spaceIcons)));
    }
    _saveSpaceImages();
    notifyListeners();
  }

  void resetSpaceIcon(String m, String wsId) {
    final key = '$m#$wsId';
    final removedEmoji = _spaceIcons.remove(key) != null;
    final removedImage = _spaceImages.remove(key) != null;
    if (!removedEmoji && !removedImage) return;
    if (removedEmoji) {
      SharedPreferences.getInstance().then((p) => p.setString('space_icons', jsonEncode(_spaceIcons)));
    }
    if (removedImage) _saveSpaceImages();
    notifyListeners();
  }

  /// Optional custom emoji icons for agents (`m/paneId`, pref `agent_icons`).
  Map<String, String> _agentIcons = {};

  String? agentEmoji(String m, String paneId) => _agentIcons['$m/$paneId'];

  void setAgentEmoji(String m, String paneId, String emoji) {
    final key = '$m/$paneId';
    final trimmed = emoji.trim();
    if (trimmed.isEmpty) {
      if (_agentIcons.remove(key) == null) return;
    } else {
      final first = trimmed.characters.first;
      if (_agentIcons[key] == first) return;
      _agentIcons[key] = first;
    }
    SharedPreferences.getInstance().then((p) => p.setString('agent_icons', jsonEncode(_agentIcons)));
    notifyListeners();
  }

  static Map<String, String> _decodeStringMap(String? raw) {
    if (raw == null) return {};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return {
          for (final e in decoded.entries)
            if (e.key is String && e.value is String) e.key as String: e.value as String,
        };
      }
    } catch (_) {}
    return {};
  }

  static List<String>? _layoutSpaceIds(Map? layout) =>
      layout == null ? null : [for (final Map s in (layout['spaces'] as List?) ?? const []) '${s['id']}'];

  /// The installed agents a new tab on [m] can start, in the Herdr app's order: `{key, name, run}`.
  List<Map> agentsOn(String m) {
    final root = parentOf(m);
    final list = _conns[root ?? m]?.known[root == null ? '' : m.substring(m.lastIndexOf('/') + 1)];
    return [for (final a in (list as List?) ?? const []) if (a is Map && a['installed'] == true && a['run'] is List) a];
  }

  /// A new tab in [workspaceId], running [agent] (one of [agentsOn]) or else a shell. Without the Herdr app
  /// (and in a phone-made space or a loose folder's space) herdr-core makes it alone, a tab of its own in that space.
  /// Gives its terminal's local address, null when it failed.
  Future<String?> createTab(String workspaceId, [Map? agent]) async {
    final m = machine;
    final ws = snapshot?.workspaces.where((w) => w.id == workspaceId).firstOrNull;
    Future<Map?> alone() => _newTerminal(
          'create tab',
          m,
          cwd: ws?.folder,
          argv: agent?['run'] as List?,
          space: workspaceId.startsWith(looseSpace) ? null : workspaceId,
          spaceName: workspaceId.startsWith(phoneSpace) && ws != null && ws.name.isNotEmpty ? ws.name : null,
        );
    final id = _openCreated(
        m,
        _isOwnSpace(m, workspaceId)
            ? await alone()
            : await _app(
                'create tab',
                'tab.new',
                {
                  'space': workspaceId,
                  'focus': false,
                  if (agent != null) ...{'name': agent['name'], 'argv': agent['run']},
                },
                without: alone));
    if (id != null && _reporting.contains(agent?['key'])) {
      _starting = '$m/$id';
      notifyListeners();
    }
    return id;
  }

  /// A new terminal on [m] by herdr-core alone: [argv] (else its shell) in [cwd], a tab of its own in
  /// [space] when given (its [spaceLabel], plus [spaceNameLabel] when [spaceName] is set), else one of the
  /// loose terminals, in the space of its folder. Gives what [_openCreated] takes.
  Future<Map?> _newTerminal(String what, String m, {String? cwd, List? argv, String? space, String? spaceName}) async {
    final prefix = _route(m).$2;
    final labels = {
      if (space != null) spaceLabel: space,
      if (spaceName != null && spaceName.isNotEmpty) spaceNameLabel: spaceName,
    };
    final res = await _core(what, m, 'terminal.run', {
      if (argv != null) 'argv': argv,
      if (cwd != null && cwd.isNotEmpty) 'cwd': cwd,
      if (labels.isNotEmpty) 'labels': labels,
      if (prefix.isNotEmpty) 'on': prefix.substring(0, prefix.length - 1),
    });
    return res is Map ? {'terminal': res['address']} : null;
  }

  /// Ends [panes]' terminals on [m], as closing them in the Herdr app would.
  Future<void> _end(String what, String m, Iterable<PaneModel> panes) async {
    for (final p in [...panes]) {
      await _core(what, m, 'terminal.kill', {'terminal': '${_route(m).$2}${p.id}'});
    }
  }

  /// Shows the terminal a `tab.new` or `space.new` on [m] made, unless another machine is on screen now.
  /// Gives its local address.
  String? _openCreated(String m, Object? res) {
    final t = res is Map ? res['terminal'] : null;
    if (t is! String) return null;
    final id = t.substring(t.lastIndexOf('/') + 1);
    if (m == machine) selectPane(id);
    return id;
  }

  /// A file as Android hands it over, or null when it had none to read.
  static AttachedFile? _attached(Object? file) =>
      file is Map ? (name: file['name'] as String, bytes: file['bytes'] as Uint8List) : null;

  /// Android's file picker (multi-select); returns picked files and how many could not be read.
  /// Not file_selector's, which reads the whole file into memory whatever its size: this one stops
  /// a byte past what can be attached.
  Future<({List<AttachedFile> files, int unreadable})> pickFiles() async {
    final raw = await _android.invokeMethod<List<Object?>>('pickFiles');
    if (raw == null) return (files: const <AttachedFile>[], unreadable: 0);
    final files = <AttachedFile>[];
    var unreadable = 0;
    for (final item in raw) {
      final file = _attached(item);
      if (file != null) {
        files.add(file);
      } else {
        unreadable++;
      }
    }
    return (files: files, unreadable: unreadable);
  }

  /// Android's file picker for a single image; returns its bytes, or null if cancelled.
  Future<Uint8List?> pickImage() async {
    final raw = await _android.invokeMethod<List<Object?>>('pickFiles', {'mime': 'image/*', 'multiple': false});
    if (raw == null || raw.isEmpty) return null;
    return _attached(raw.first)?.bytes;
  }

  final _uploads = <String, Future<String?>>{};
  final _uploadQueues = <String, Future<void>>{};
  final _outgoing = <String, Uint8List>{}; // by `machine\0ref`: what a message waits for

  /// Puts [file] beside [pane] on [m], for its agent to read: once, however many ask. Returns its path for
  /// `@`-references, or null (already reported to [onError]). Without a connection it waits for one and goes on.
  Future<String?> uploadOnce(AttachedFile file, String m, String pane) =>
      _uploads.putIfAbsent(Outbox.refOf(file), () {
        final ref = Outbox.refOf(file);
        final root = parentOf(m) ?? m;
        final prev = _uploadQueues[root] ?? Future<void>.value();
        final done = Completer<void>();
        _uploadQueues[root] = done.future;
        return () async {
          String? path;
          try {
            await prev;
            if (_disposed || _takenOut.contains(ref)) return null;
            path = await uploadFile(file, m, pane);
            if (path != null) cacheAttachment(m, path, file.bytes);
            return path;
          } finally {
            if (_uploadQueues[root] == done.future) _uploadQueues.remove(root);
            done.complete();
            if (path == null) _uploads.remove(ref)?.ignore(); // it can be tried again
          }
        }();
      });

  /// What a message says in place of [file]'s path until it's uploaded; the file is kept with the message.
  String holdFile(AttachedFile file, String m) {
    final ref = Outbox.refOf(file);
    _outgoing['$m\u0000$ref'] = file.bytes;
    saved?.saveAttachment(m, ref, file.bytes);
    return ref;
  }

  void _letGo(String m, String ref) {
    _outgoing.remove('$m\u0000$ref');
    saved?.deleteAttachment(m, ref);
  }

  final _takenOut = <String>{};

  /// [file] was taken out of its message before it was sent: it needn't be uploaded any more.
  void dropFile(AttachedFile file) {
    _takenOut.add(Outbox.refOf(file));
    notifyListeners();
  }

  /// [text] without the files it still waits for, and those, to edit it again.
  (String, List<AttachedFile>) takeBack(String m, String paneId, String text) {
    final agent = snapshotOf(m)?.agentOf(paneId)?.name;
    final files = <AttachedFile>[];
    for (final ref in Outbox.refsIn(text)) {
      final bytes = _outgoing['$m\u0000$ref'] ?? saved?.attachment(m, ref);
      text = text.replaceFirst(AttachedImage.formatReference(agent, ref).trimRight(), '').replaceFirst(ref, '').trimRight();
      if (bytes != null) files.add(Outbox.fileOf(ref, bytes));
    }
    return (text, files);
  }

  /// Uploads the files [p] still waits for and puts their paths in it; why it can't be sent, if one can't.
  Future<String?> _uploadRefs(String m, String paneId, PendingMessage p) async {
    final refs = Outbox.refsIn(p.text);
    if (refs.isEmpty) return null;
    p.hadFiles = true;
    final agent = snapshotOf(m)?.agentOf(paneId)?.name;
    for (final ref in refs) {
      final bytes = _outgoing['$m\u0000$ref'] ?? saved?.attachment(m, ref);
      final name = ref.split('/').last;
      if (bytes == null) return 'Not sent: $name is no longer on this device.';
      final path = await uploadOnce(Outbox.fileOf(ref, bytes), m, paneId);
      if (path == null) return 'Not sent: $name could not be uploaded.';
      String as(String path) => AttachedImage.formatReference(agent, path).trimRight();
      p.text = p.text.contains(as(ref)) ? p.text.replaceFirst(as(ref), as(path)) : p.text.replaceFirst(ref, path);
      _keepPending(m, paneId);
      _letGo(m, ref);
    }
    return null;
  }

  /// Does [uploadOnce]'s work, in pieces that let everything else through between them, each once whatever the connection.
  @visibleForTesting
  Future<String?> uploadFile(AttachedFile file, String m, String pane) async {
    final ref = Outbox.refOf(file), id = Outbox.idOf(ref), name = AttachedImage.safeName(file.name);
    final total = file.bytes.length;
    var at = 0, size = Outbox.firstPiece, failures = 0;
    while (!_disposed) {
      if (_takenOut.contains(ref)) return null;
      if (!isConnected(m)) {
        await _reconnected(m, ref);
        continue;
      }
      try {
        final end = math.min(at + size, total);
        final clock = Stopwatch()..start();
        final r = await _exec(m, Outbox.putArgv(id, name, at, total, pane),
            input: Uint8List.sublistView(file.bytes, at, end), timeout: 60);
        size = Outbox.nextPiece(size, clock.elapsed);
        final out = r.out.trim(), nl = out.indexOf('\n');
        if (out.startsWith('more ')) {
          final has = int.parse(out.substring(5));
          if (has <= at && ++failures > 5) throw 'it stopped at $has of $total bytes';
          if (has > at) failures = 0;
          at = has;
        } else if (out.startsWith('done') && nl > 0) {
          return (jsonDecode(out.substring(nl + 1)) as Map)['path'] as String;
        } else if (r.code == 3 || r.code == 127) {
          return await _putWhole(file, m, pane);
        } else if (r.truncated || r.code < 0) {
          throw HcError('unavailable', 'No answer');
        } else {
          throw out.isEmpty ? r.err.trim() : out;
        }
      } on HcError catch (e) {
        if (const {'spawn_failed', 'needs_update'}.contains(e.kind)) return _putWhole(file, m, pane);
        if (e.kind != 'unavailable') return _uploadFailed(e);
        if (!isConnected(m)) continue;
        if (++failures > 5) return _uploadFailed(e);
        await Future.delayed(const Duration(seconds: 1));
      } catch (e) {
        if (!isConnected(m)) continue;
        return _uploadFailed(e);
      }
    }
    return null;
  }

  Null _uploadFailed(Object e) {
    debugPrint('Uploading failed: $e');
    onError?.call('Could not attach file: $e');
  }

  /// Where the computer can't take a file in pieces: herdr-core's own way, all at once.
  Future<String?> _putWhole(AttachedFile file, String m, String pane) async {
    final res = await _core('attach file', m, 'terminal.put', {
      'terminal': addressOf(m, pane),
      'name': AttachedImage.safeName(file.name),
      'data': base64Encode(file.bytes),
    });
    return res is Map ? res['path'] as String? : null;
  }

  /// Once [m] is connected, or [ref] isn't wanted any more.
  Future<void> _reconnected(String m, String ref) async {
    final back = Completer<void>();
    void look() {
      if (!back.isCompleted && (isConnected(m) || _takenOut.contains(ref))) back.complete();
    }

    addListener(look);
    try {
      look();
      await back.future;
    } finally {
      if (!_disposed) removeListener(look);
    }
  }

  /// Closes a tab and ends its terminals; one of the phone's own ([termTab]), or any without the Herdr app,
  /// by ending its terminal.
  Future<void> closeTab(String tabId, [String? m]) async {
    final on = m ?? machine;
    // Its own by its terminal: a Herdr window may have given it a tab of the app's meanwhile.
    Future<void> end() => _end('close tab', on,
        _conns[on]?.raw?.panes.where((p) => p.tabId == tabId || tabId == '$termTab${p.id}') ?? const []);
    tabId.startsWith(termTab)
        ? await end()
        : await _app('close tab', 'tab.close', {'id': tabId, 'confirmed': true}, on: on, without: end);
  }

  /// Closes [paneId] on [m] (the active machine by default): its pane in the Herdr app when it has one,
  /// which ends its terminal; else (a sub-agent, an `hc run`) just ends the terminal.
  Future<void> closePane(String paneId, [String? m]) async {
    final on = m ?? machine;
    final c = _conns[on];
    final inTab = c?.raw?.panes.any((p) => p.id == paneId && p.tabId.isNotEmpty) ?? false;
    final block = inTab ? _blockOf(c!.layout, paneId) : null;
    // Without the Herdr window open its pane can't be closed: end the terminal instead.
    if (block == null || await _app('close agent', 'pane.close', {'pane': block}, on: on, report: false) == null) {
      await _core('close agent', on, 'terminal.kill', {'terminal': '${_route(on).$2}$paneId'});
    }
    _rebuild(on);
  }

  /// The folder [paneId] on [m] is in: its foreground program's, else its own.
  String? cwdOf(String m, String paneId) {
    final t = _conns[m]?.terminals[paneId];
    return (t?['foreground'] as Map?)?['cwd'] as String? ?? t?['cwd'] as String?;
  }

  /// The pane a terminal's [address] names, as one shown on [m] would mean it (`t7` there, `vps/t7` on a
  /// machine its core reaches): its machine and local address, while the screens show it.
  (String, String)? terminalAt(String m, String address) {
    final (on, local) = address.contains('/') ? _local(parentOf(m) ?? m, address) : (m, address);
    return snapshotOf(on)?.panes.any((p) => p.id == local) == true ? (on, local) : null;
  }

  /// Files sent to [paneId] on [m], oldest first: its agent's, and those with no pane.
  List<Delivery> deliveriesOf(String m, String? paneId) =>
      _deliveries.where((d) => d.machine == m && (d.paneId == null || d.paneId == paneId)).toList();

  /// Reconciles [_deliveries] for [m] with the `herdr-mobile.deliver*` labels on its terminals.
  void _syncDeliveries(String m, {required bool notifyNew}) {
    final terminals = _conns[m]?.terminals;
    if (terminals == null) return;
    final found = <(String paneId, String labelKey), Delivery>{};
    for (final entry in terminals.entries) {
      final local = entry.key;
      final labels = entry.value['labels'];
      if (labels is! Map) continue;
      for (final le in labels.entries) {
        final k = le.key;
        final v = le.value;
        if (k is! String || v is! String || v.isEmpty) continue;
        if (k != deliverLabel && !k.startsWith('$deliverLabel.')) continue;
        final d = Delivery.fromLabel(m, local, k, v);
        if (d != null) found[(local, k)] = d;
      }
    }
    _deliveries.removeWhere((d) {
      if (d.machine != m) return false;
      if (d.labelKey.isEmpty) {
        return d.paneId != null && !terminals.containsKey(d.paneId);
      }
      final next = found[(d.paneId, d.labelKey)];
      return next == null || next.id != d.id || next.remotePath != d.remotePath;
    });
    // What the phone kept may lack the latest ones.
    // Nor does one with no terminals, which may only be out of its core's reach.
    if (!_conns[m]!.restored && terminals.isNotEmpty) _dropFiles(m, {for (final d in found.values) _fileKey(d)});
    for (final d in found.values) {
      final exists = _deliveries.any((e) => e.machine == m && e.paneId == d.paneId && e.labelKey == d.labelKey);
      if (exists) continue;
      if (d.sentAt == null) {
        final ms = _fileTimes[_fileKey(d)] ??= DateTime.now().millisecondsSinceEpoch;
        d.sentAt = DateTime.fromMillisecondsSinceEpoch(ms);
        _saveFiles();
      }
      _deliveries.add(d);
      final seenKey = '$m/${d.paneId}/${d.id}';
      final isNew = _seenDeliveries.add(seenKey);
      if (notifyNew && isNew) _alertDelivery(d);
    }
  }

  /// The files seen on this phone, and when those whose id doesn't say when they were sent first showed.
  final Set<String> _filesSeen = {};
  final Map<String, int> _fileTimes = {};

  static String _fileKey(Delivery d) => '${d.machine}\u0000${d.paneId}\u0000${d.id}';

  void _saveFiles() {
    _prefs?.setStringList('files_seen', _filesSeen.toList());
    _prefs?.setStringList('file_times', [for (final e in _fileTimes.entries) '${e.value} ${e.key}']);
  }

  /// Forgets [m]'s files but those in [keep].
  void _dropFiles(String m, Set<String> keep) {
    bool gone(String key) => key.startsWith('$m\u0000') && !keep.contains(key);
    if (!_filesSeen.any(gone) && !_fileTimes.keys.any(gone)) return;
    _filesSeen.removeWhere(gone);
    _fileTimes.removeWhere((key, _) => gone(key));
    _saveFiles();
  }

  bool isFileSeen(Delivery d) => _filesSeen.contains(_fileKey(d));

  void _alertDelivery(Delivery d) {
    final m = d.machine;
    if (!_alerts || (_watching(m) && (d.paneId == null || d.paneId == selectedPaneId))) return;
    if (d.paneId != null && _muted.contains('$m/${d.paneId}')) return;
    final snap = snapshotOf(m);
    final pane = snap?.panes.where((p) => p.id == d.paneId).firstOrNull;
    final agentName = snap?.agents.where((a) => a.paneId == d.paneId).firstOrNull?.name ?? '';
    final who = agentName.isEmpty ? 'An agent' : agentName[0].toUpperCase() + agentName.substring(1);
    final title = '$who sent ${d.name}';
    final place = [if (pane != null) snap!.placeOf(pane), nameOf(m)].where((s) => s.isNotEmpty).join(' · ');
    if (Platform.isAndroid) {
      final iconBytes = agentIconBytes(agentName);
      _native('alert', {
        'key': '$m/delivery/${d.id}',
        'title': title,
        'text': d.detail,
        'place': place,
        'machine': m,
        'pane': d.paneId ?? '',
        'urgent': false,
        'delivery': d.id,
        'action': d.isApk ? 'Install' : 'Open',
        if (iconBytes != null) 'icon': iconBytes,
      });
    } else if (Platform.isLinux && _alertDesktop) {
      Process.run('notify-send', [
        '-a',
        'Herdr',
        '-i',
        agentIconPath(agentName) ?? 'document-save',
        title,
        [if (d.detail.isNotEmpty) d.detail, place].where((s) => s.isNotEmpty).join('\n'),
      ]).ignore();
    }
  }

  /// [d] was seen in the chat, or put away: it's no news any more, here. Its label stays, which is what keeps it
  /// in the chat, on every phone, for as long as its terminal is there. One tapped in the terminal just goes.
  void dismissDelivery(Delivery d) {
    if (d.labelKey.isEmpty) {
      _deliveries.remove(d);
    } else {
      if (!_filesSeen.add(_fileKey(d))) return;
      _saveFiles();
    }
    _native('cancel', {'key': '${d.machine}/delivery/${d.id}'});
    notifyListeners();
  }

  String _resolveRemotePath(String m, String? paneId, String rawPath, {required bool forSftp}) {
    if (rawPath.startsWith('/')) return rawPath;
    if (rawPath.startsWith('~/')) {
      if (m == 'local') return '${Platform.environment['HOME'] ?? ''}/${rawPath.substring(2)}';
      if (forSftp) return rawPath.substring(2);
      return rawPath;
    }
    final cwd = paneId == null ? null : cwdOf(m, paneId);
    if (cwd != null && cwd.isNotEmpty) {
      return cwd.endsWith('/') ? '$cwd$rawPath' : '$cwd/$rawPath';
    }
    return rawPath;
  }

  /// Downloads [d] (without opening it), returning its local path or null if cancelled/failed.
  Future<String?> downloadDelivery(Delivery d) async {
    if (d.progress.value != null) return null;
    if (d.path != null && File(d.path!).existsSync()) return d.path;
    final cancel = Completer<void>();
    _downloads[d] = cancel;
    d.progress.value = 0;
    d.gone.value = false;
    try {
      final path = await _downloadDelivery(d, cancel: cancel);
      if (cancel.isCompleted) {
        final f = File(path);
        if (f.existsSync()) f.deleteSync();
        return null;
      }
      d.path = path;
      return path;
    } on _DownloadCancelled {
      return null;
    } catch (e) {
      if (cancel.isCompleted) return null;
      if (RegExp('no such file|file not found', caseSensitive: false).hasMatch('$e')) {
        d.gone.value = true;
        onError?.call('${d.name} is no longer on ${nameOf(d.machine)}.');
        return null;
      }
      onError?.call('Could not download ${d.name}: ${e is PlatformException ? e.message : _parseError(e)}');
      return null;
    } finally {
      if (identical(_downloads[d], cancel)) {
        _downloads.remove(d);
      }
      d.progress.value = null;
    }
  }

  /// Cancels an in-flight download of [d], if any.
  void cancelDelivery(Delivery d) {
    final cancel = _downloads[d];
    if (cancel != null && !cancel.isCompleted) {
      cancel.complete();
    }
    d.progress.value = null;
  }

  /// Downloads [d] (once) and opens it (or shares it on Android when [share] is true).
  Future<void> openDelivery(Delivery d, {bool share = false}) async {
    var path = d.path;
    if (path == null || !File(path).existsSync()) {
      path = await downloadDelivery(d);
      if (path == null) return;
    }
    try {
      if (Platform.isAndroid) {
        await _android.invokeMethod(share ? 'shareFile' : 'openFile', {'path': path, 'mime': d.mime});
      } else {
        await Process.run('xdg-open', [path]);
      }
    } catch (e) {
      onError?.call('Could not open ${d.name}: ${e is PlatformException ? e.message : _parseError(e)}');
    }
  }

  static String _deliveryDir(String all, Delivery d) =>
      '$all/${SavedChats.hash(_fileKey(d))}';

  Future<String> _downloadDelivery(Delivery d, {Completer<void>? cancel}) async {
    if (cancel?.isCompleted == true) throw const _DownloadCancelled();
    final String dir;
    if (Platform.isAndroid) {
      final all = (await _android.invokeMethod<String>('deliveriesDir'))!;
      // A folder each, since two may have the same name.
      final kept = {for (final o in _deliveries) if (o.path != null || o.progress.value != null) _deliveryDir(all, o)};
      for (final f in Directory(all).listSync()) {
        if (!kept.contains(f.path)) f.deleteSync(recursive: true);
      }
      dir = _deliveryDir(all, d);
      Directory(dir).createSync();
    } else if (onDownload == null && d.machine == 'local') {
      final localPath = _resolveRemotePath(d.machine, d.paneId, d.remotePath, forSftp: false);
      if (File(localPath).existsSync()) return localPath;
      throw 'File not found: $localPath';
    } else {
      final xdg = await Process.run('xdg-user-dir', ['DOWNLOAD']).then((r) => (r.stdout as String).trim(), onError: (_) => '');
      dir = xdg.isNotEmpty ? xdg : '${Platform.environment['HOME']}/Downloads';
    }
    if (cancel?.isCompleted == true) throw const _DownloadCancelled();
    final name = d.name.replaceAll('/', '_');
    var file = File('$dir/$name');
    final dot = name.lastIndexOf('.');
    for (var i = 1; !Platform.isAndroid && file.existsSync(); i++) {
      file = File('$dir/${dot > 0 ? '${name.substring(0, dot)} ($i)${name.substring(dot)}' : '$name ($i)'}');
    }
    final sink = file.openWrite();
    try {
      if (onDownload != null) {
        final task = onDownload!(d, sink);
        if (cancel != null) {
          await Future.any([
            task,
            cancel.future.then((_) => throw const _DownloadCancelled()),
          ]);
        } else {
          await task;
        }
      } else if (d.machine == 'local') {
        final localPath = _resolveRemotePath(d.machine, d.paneId, d.remotePath, forSftp: false);
        final src = File(localPath);
        final total = await src.length();
        var got = 0;
        await for (final chunk in src.openRead()) {
          if (cancel?.isCompleted == true) throw const _DownloadCancelled();
          sink.add(chunk);
          got += chunk.length;
          d.progress.value = total > 0 ? (got / total).clamp(0.0, 1.0) : 1.0;
        }
      } else {
        var streamed = false;
        if (parentOf(d.machine) == null) {
          final link = linkOf(d.machine);
          if (link != null) {
            final sftpPath = _resolveRemotePath(d.machine, d.paneId, d.remotePath, forSftp: true);
            streamed = await link.downloadSftp(
              sftpPath,
              sink,
              onProgress: (got, total) {
                final denom = (total != null && total > 0) ? total : d.size;
                d.progress.value = denom > 0 ? (got / denom).clamp(0.0, 1.0) : 0.0;
              },
              cancel: cancel?.future,
            );
            if (cancel?.isCompleted == true) throw const _DownloadCancelled();
          }
        }
        if (!streamed) {
          await _downloadViaExec(d, sink, cancel: cancel);
        }
      }
      if (cancel?.isCompleted == true) throw const _DownloadCancelled();
      await sink.close();
    } catch (_) {
      await sink.close().catchError((_) {});
      if (file.existsSync()) file.deleteSync();
      if (cancel?.isCompleted == true) throw const _DownloadCancelled();
      rethrow;
    }
    return file.path;
  }

  /// Streams [d] in 512 KB base64 chunks through `machine.exec` (used for sub-machines without direct SSH).
  Future<void> _downloadViaExec(Delivery d, IOSink sink, {Completer<void>? cancel}) async {
    if (cancel?.isCompleted == true) throw const _DownloadCancelled();
    final (link, prefix) = _route(d.machine);
    if (link == null) throw '${nameOf(d.machine)} is not connected';
    final on = prefix.isNotEmpty ? prefix.substring(0, prefix.length - 1) : null;
    final rawPath = _resolveRemotePath(d.machine, d.paneId, d.remotePath, forSftp: false);
    final sizeRes = await link.call('machine.exec', {
      'argv': ['sh', '-c', 'p="\$1"; case "\$p" in "~/"*) p="\$HOME/\${p#~/}";; esac; wc -c < "\$p"', '_', rawPath],
      if (on != null) 'on': on,
      'timeout': 30,
    }) as Map;
    if (cancel?.isCompleted == true) throw const _DownloadCancelled();
    final sizeCode = sizeRes['code'] as int? ?? -1;
    final sizeOut = utf8.decode(base64.decode('${sizeRes['stdout'] ?? ''}'), allowMalformed: true).trim();
    final total = int.tryParse(sizeOut) ?? d.size;
    if (sizeCode != 0) throw 'File not found: $rawPath';
    const chunkBytes = 512 * 1024;
    var got = 0;
    for (var i = 0; ; i++) {
      if (cancel?.isCompleted == true) throw const _DownloadCancelled();
      final res = await link.call('machine.exec', {
        'argv': [
          'sh',
          '-c',
          'p="\$1"; case "\$p" in "~/"*) p="\$HOME/\${p#~/}";; esac; dd if="\$p" bs=$chunkBytes skip=$i count=1 2>/dev/null',
          '_',
          rawPath,
        ],
        if (on != null) 'on': on,
        'timeout': 60,
      }) as Map;
      if (cancel?.isCompleted == true) throw const _DownloadCancelled();
      final code = res['code'] as int? ?? -1;
      if (code != 0) throw 'Could not read $rawPath (exit $code)';
      final bytes = base64.decode('${res['stdout'] ?? ''}');
      if (bytes.isEmpty) break;
      sink.add(bytes);
      got += bytes.length;
      d.progress.value = total > 0 ? (got / total).clamp(0.0, 1.0) : 0.0;
      if (total > 0 && got >= total) break;
    }
  }

  /// Checks whether [rawPath] is an existing regular file on [m]; if so, offers it as a [Delivery] and opens it.
  Future<bool> downloadIfExists(String m, String rawPath, {String? paneId}) async {
    int? size;
    if (m == 'local') {
      final f = File(_resolveRemotePath(m, paneId, rawPath, forSftp: false));
      if (!f.existsSync()) return false;
      size = f.lengthSync();
    } else {
      final link = linkOf(m);
      if (link == null) return false;
      if (parentOf(m) == null) {
        size = await link.statSftp(_resolveRemotePath(m, paneId, rawPath, forSftp: true));
      }
      if (size == null) {
        final (routeLink, prefix) = _route(m);
        if (routeLink == null) return false;
        final resolved = _resolveRemotePath(m, paneId, rawPath, forSftp: false);
        try {
          final res = await routeLink.call('machine.exec', {
            'argv': ['sh', '-c', 'p="\$1"; case "\$p" in "~/"*) p="\$HOME/\${p#~/}";; esac; test -f "\$p" && wc -c < "\$p"', '_', resolved],
            if (prefix.isNotEmpty) 'on': prefix.substring(0, prefix.length - 1),
            'timeout': 15,
          }) as Map;
          if ((res['code'] as int? ?? -1) != 0) return false;
          final out = utf8.decode(base64.decode('${res['stdout'] ?? ''}'), allowMalformed: true).trim();
          size = int.tryParse(out) ?? 0;
        } catch (_) {
          return false;
        }
      }
    }
    final name = rawPath.contains('/') ? rawPath.substring(rawPath.lastIndexOf('/') + 1) : rawPath;
    final d = Delivery(
      machine: m,
      id: 'tap_${DateTime.now().millisecondsSinceEpoch}_$name',
      remotePath: rawPath,
      name: name,
      mime: Delivery.mimeForName(name),
      size: size,
      paneId: paneId,
    );
    _deliveries.add(d);
    notifyListeners();
    openDelivery(d).ignore();
    return true;
  }

  /// Reads [path] on [m], from [cwd] when it's relative: at most [limit] lines of its text, and how many it
  /// has; null when it's no text file there.
  Future<({String text, int lines})?> readFile(String m, String path, {String? cwd, int limit = 10000}) async {
    final (link, prefix) = _route(m);
    if (link == null) return null;
    try {
      final res = await link.call('file.read', {
        'path': path,
        if (cwd != null && cwd.isNotEmpty) 'cwd': cwd,
        if (prefix.isNotEmpty) 'on': prefix.substring(0, prefix.length - 1),
        'limit': limit,
      }) as Map;
      return (text: res['text'] as String, lines: res['lines'] as int);
    } catch (_) {
      return null;
    }
  }

  /// The id of the layout block showing [terminal].
  static String? _blockOf(Map? layout, String terminal) {
    String? find(Object? node) {
      if (node is! Map) return null;
      if (node['content']?['terminal'] == terminal) return node['id'];
      for (final child in (node['children'] as List?) ?? const []) {
        if (find(child) case final id?) return id;
      }
      return null;
    }

    for (final Map space in (layout?['spaces'] as List?) ?? const []) {
      for (final Map tab in (space['tabs'] as List?) ?? const []) {
        if (find(tab['root']) case final id?) return id;
      }
    }
    return null;
  }

  /// Moves a tab to [targetId]'s place in their workspace, reordering the local snapshot first so the strip
  /// doesn't jump back while the request runs.
  Future<void> moveTab(String tabId, String targetId) async {
    final all = snapshot?.tabs;
    final tab = all?.where((t) => t.id == tabId).firstOrNull;
    if (all == null || tab == null) return;
    final own = all.where((t) => t.workspaceId == tab.workspaceId).map((t) => t.id).toList();
    // The phone's own tabs aren't the app's to order: they stay after its tabs, where one dropped on them goes last.
    if (!isAppTab(tabId)) return;
    if (!isAppTab(targetId)) targetId = own.lastWhere(isAppTab);
    final from = own.indexOf(tabId), to = own.indexOf(targetId);
    if (to < 0 || to == from) return;
    all.remove(tab);
    all.insert(all.indexWhere((t) => t.id == targetId) + (from < to ? 1 : 0), tab);
    notifyListeners();
    await _app('move tab', 'tab.move', {'id': tabId, 'index': to + 1});
  }

  /// Lists the subdirectories of [path] (home when null or empty) on [m]: the resolved absolute path,
  /// the machine's `$HOME`, and sorted subdirectory names (dotfiles included only when [showHidden] is true).
  /// Throws a readable message if [path] cannot be opened.
  Future<({String path, String home, List<String> dirs})> listFolders(
    String m, {
    String? path,
    bool showHidden = false,
  }) async {
    final r = await _exec(
      m,
      [
        'sh',
        '-c',
        r'''p=$1; hidden=$2
case $p in
  ""|"~") p=$HOME ;;
  "~"/*) p=$HOME/${p#"~/"} ;;
esac
cd "$p" 2>/dev/null || { printf 'Folder not found: %s\n' "$p" >&2; exit 1; }
printf '%s\n%s\n' "$PWD" "$HOME"
if [ "$hidden" = "1" ]; then
  set -- ./* ./.[!.]* ./..?*
else
  set -- ./*
fi
for d do
  [ -d "$d" ] && printf '%s\n' "${d#./}"
done
true''',
        'sh',
        path ?? '',
        showHidden ? '1' : '0',
      ],
      timeout: 15,
    );
    if (r.code != 0) {
      final msg = r.err.trim();
      throw msg.isNotEmpty ? msg : 'Could not open folder';
    }
    final lines = const LineSplitter().convert(r.out);
    if (lines.length < 2) throw 'Unexpected folder listing';
    final resolved = lines[0];
    final home = lines[1];
    final dirs = [
      for (final line in lines.skip(2))
        if (line.isNotEmpty) line,
    ]..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    return (path: resolved, home: home, dirs: dirs);
  }

  /// A new space on [on] (else the active machine), in [folder] or else its home. Without the Herdr app herdr-core makes
  /// a phone-owned space ([phoneSpace]) with a terminal there, named after its folder as the app does.
  /// Gives its terminal's local address, null when it failed (reported).
  Future<String?> createWorkspace({String? folder, String? on}) async {
    final m = on ?? machine;
    return _openCreated(
        m,
        await _app(
            'create space',
            'space.new',
            {
              'machine': parentOf(m) == null ? '' : m.substring(m.lastIndexOf('/') + 1),
              if (folder != null) 'folder': folder,
              'focus': false,
            },
            on: m,
            without: () => _newTerminal('create space', m, cwd: folder, space: _newPhoneSpaceId())));
  }

  /// A new worktree of [ws]'s repo on the machine [on], on [branch] (made from [ws]'s HEAD when new), in
  /// the Herdr app's worktree folder (its settings' `worktrees.directory`, `<repo>/<branch>` under it),
  /// opened as a new space, as Herdr's worktree dialog does. False when it failed (reported).
  Future<bool> createWorktree(WorkspaceModel ws, String branch, {required String on}) async {
    final m = on, git = ws.git;
    if (git == null || branch.isEmpty) return false;
    var dir = '~/.herdr/worktrees';
    try {
      final res = await readFile(m, '.config/herdr-app/settings.json');
      final set = res == null ? null : (jsonDecode(res.text) as Map)['worktrees']?['directory'];
      if (set is String && set.trim().isNotEmpty) dir = set.trim();
    } catch (_) {}
    // Herdr's folder name for a branch: what isn't a letter, digit, `.`, `_` or `-` becomes `-`.
    final slug = branch.replaceAll(RegExp(r'[^\p{L}\p{M}\p{N}._-]+', unicode: true), '-').replaceAll(RegExp(r'^-+|-+$'), '');
    try {
      final r = await _exec(m, [
        'sh',
        '-c',
        r'''dir=$1; case $dir in "~") dir=$HOME;; "~/"*) dir=$HOME/${dir#"~/"};; esac
path=$dir/$4/$5
cd "$3" || exit
if git show-ref --verify --quiet "refs/heads/$2"; then git worktree add "$path" "$2"; elif git show-ref --verify --quiet "refs/remotes/origin/$2"; then git worktree add --track -b "$2" "$path" "origin/$2"; else git worktree add -b "$2" "$path" HEAD; fi >&2 && printf %s "$path"''',
        'sh', dir, branch, git.top, git.name, slug.isEmpty ? 'branch' : slug,
      ], timeout: 600);
      if (r.code != 0) throw r.err.trim();
      await createWorkspace(folder: r.out, on: m);
      return true;
    } catch (e) {
      onError?.call('Could not create worktree: $e');
      return false;
    }
  }

  /// Every checkout of [ws]'s repo on the machine [on] (`git worktree list`), the main one first (a bare repo has none).
  Future<List<({String path, String? branch, bool main})>> worktreesOf(WorkspaceModel ws, {required String on}) async {
    final r = await _exec(on, ['git', '-C', ws.git!.top, 'worktree', 'list', '--porcelain']);
    if (r.code != 0) throw r.err.trim();
    final out = <({String path, String? branch, bool main})>[];
    for (final (i, block) in r.out.trim().split(RegExp(r'\n\n+')).indexed) {
      final lines = block.split('\n');
      if (lines.isEmpty || !lines.first.startsWith('worktree ')) continue;
      if (lines.any((l) => l == 'bare' || l.startsWith('prunable'))) continue;
      out.add((
        path: lines.first.substring('worktree '.length),
        branch: lines.where((l) => l.startsWith('branch ')).firstOrNull?.substring(7).replaceFirst('refs/heads/', ''),
        main: i == 0,
      ));
    }
    return out;
  }

  /// Shows the checkout at [path] on the machine [on], made the active one: the space already in it, else a new one there.
  Future<void> openWorktree(String path, {required String on}) async {
    if (machine != on) switchMachine(on);
    final ws = snapshot?.workspaces.where((w) => w.git?.top == path).firstOrNull;
    if (ws != null) {
      selectWorkspace(ws.id);
    } else {
      await createWorkspace(folder: path, on: on);
    }
  }

  /// Whether [ws]'s checkout on [on] has changes not committed (null: git couldn't say).
  Future<bool?> hasChanges(WorkspaceModel ws, {required String on}) async {
    try {
      final r = await _exec(on, ['git', '--no-optional-locks', '-C', ws.git!.top, 'status', '--porcelain']);
      return r.code == 0 ? r.out.trim().isNotEmpty : null;
    } catch (_) {
      return null;
    }
  }

  /// How many commits on [on] only [ws]'s branch has, which deleting it would lose (null: git couldn't say).
  Future<int?> unmergedCommits(WorkspaceModel ws, {required String on}) async {
    final b = ws.git?.branch;
    if (b == null || b.isEmpty) return null;
    try {
      final r = await _exec(on, [
        'git', '-C', ws.git!.top, 'rev-list', '--count', 'refs/heads/$b', //
        '--not', '--exclude=$b', '--branches', '--remotes', '--tags',
      ]);
      return r.code == 0 ? int.tryParse(r.out.trim()) : null;
    } catch (_) {
      return null;
    }
  }

  /// What [ws]'s checkout on [on] changed since its last commit, untracked files included (up to 50), as `git diff`
  /// prints it, a file at a time: its path and its diff. Throws with git's words when it can't say.
  Future<List<({String path, String diff})>> changesOf(WorkspaceModel ws, {required String on}) async {
    final r = await _exec(on, [
      'sh',
      '-c',
      // `diff --no-index` exits 1 when the files differ, which an untracked file always does.
      // Cap untracked files so large untracked build trees don't spawn thousands of diff processes.
      // Nor may it take the index's lock to refresh it, which fails a commit the agent makes just then.
      r'''cd "$1" && git -c diff.autoRefreshIndex=false diff HEAD --no-color --no-ext-diff --src-prefix=a/ --dst-prefix=b/ && git ls-files -o --exclude-standard -z |
tr '\0' '\n' | head -n 50 | tr '\n' '\0' | xargs -0 -r -n1 sh -c 'git diff --no-color --src-prefix=a/ --dst-prefix=b/ --no-index /dev/null "$1"; [ $? -le 1 ]' sh''',
      'sh', ws.git!.top,
    ]);
    if (r.code != 0) throw r.err.trim();
    return [
      for (final file in r.out.split(RegExp(r'^diff --git ', multiLine: true)).skip(1))
        (path: file.substring(file.indexOf(' b/') + 3, file.indexOf('\n')), diff: file.substring(file.indexOf('\n') + 1)),
    ];
  }

  /// Removes [ws]'s linked worktree checkout on [on], uncommitted changes and all (its branch stays unless
  /// [deleteBranch] is true), then closes its space.
  Future<void> removeWorktree(WorkspaceModel ws, {required String on, bool deleteBranch = false}) async {
    final m = on, git = ws.git!;
    final main = git.repo.endsWith('/.git') ? git.repo.substring(0, git.repo.length - 5) : git.repo;
    try {
      final r = await _exec(m, ['git', '-C', main, 'worktree', 'remove', '--force', git.top]);
      if (r.code != 0) throw r.err.trim();
    } catch (e) {
      onError?.call('Could not remove worktree: $e');
      return;
    }
    if (deleteBranch && git.branch != null && git.branch!.isNotEmpty) {
      try {
        final b = await _exec(m, ['git', '-C', main, 'branch', '-D', git.branch!]);
        if (b.code != 0) throw b.err.trim();
      } catch (e) {
        onError?.call('Could not delete branch: $e');
      }
    }
    _conns[m]?.git.remove(ws.folder);
    await deleteWorkspace(ws.id, on: m);
  }

  /// Closes a space and ends its terminals: the app ends those of its tabs, the phone its own ([termTab]);
  /// a phone-made space, a loose folder's space, or any space without the Herdr app, by ending them all.
  Future<void> deleteWorkspace(String workspaceId, {String? on}) async {
    final m = on ?? machine;
    final panes = [...?_conns[m]?.raw?.panes.where((p) => p.workspaceId == workspaceId)];
    Future<void> end() => _end('close space', m, panes);
    if (_isOwnSpace(m, workspaceId)) return end();
    final done = await _app('close space', 'space.close', {'id': workspaceId, 'confirmed': true}, on: m, without: end);
    if (done != null) await _end('close space', m, panes.where((p) => p.tabId.startsWith(termTab)));
  }

  Future<void> renameWorkspace(String workspaceId, String label, {String? on}) async {
    final m = on ?? machine;
    final panes = [...?_conns[m]?.raw?.panes.where((p) => p.workspaceId == workspaceId)];
    if (_isOwnSpace(m, workspaceId)) {
      // A loose folder's space becomes a phone-made one, to carry its name.
      final id = workspaceId.startsWith(looseSpace) ? _newPhoneSpaceId() : workspaceId;
      for (final p in panes) {
        if (id != workspaceId) _label(m, p.id, spaceLabel, id);
        _label(m, p.id, spaceNameLabel, label);
      }
      _rebuild(m);
      notifyListeners();
      return;
    }
    final space = (_conns[m]?.layout?['spaces'] as List?)?.where((s) => s['id'] == workspaceId).firstOrNull as Map?;
    // One the phone made, with no name in the layout to hide the label's.
    final byLabel = isPhoneSpace(workspaceId) && '${space?['name'] ?? ''}'.isEmpty;
    await _app('rename space', 'space.rename', {'id': workspaceId, 'name': label},
        on: on,
        without: !byLabel
            ? null
            : () async {
                for (final p in panes) {
                  _label(m, p.id, spaceNameLabel, label);
                }
                _rebuild(m);
                notifyListeners();
                return true;
              });
  }

  /// Whether [tabId] is one of the Herdr app's tabs, whose pane names only it can change; the phone's own
  /// ([termTab]) are single terminals, named by their own [tabNameLabel].
  static bool isAppTab(String tabId) => !tabId.startsWith(termTab);

  /// Renames a tab: the Herdr app's through it ([tab.rename]), or the phone's own by a label on its terminal;
  /// an empty name goes back to its number, or its terminal's title.
  Future<void> renameTab(String tabId, String name, {String? on}) async {
    final m = on ?? machine;
    bool label(String pane) {
      _label(m, pane, tabNameLabel, name);
      _rebuild(m);
      notifyListeners();
      return true;
    }

    if (!isAppTab(tabId)) {
      label(tabId.substring(termTab.length));
      return;
    }
    final tab = [
      for (final s in (_conns[m]?.layout?['spaces'] as List?) ?? const []) ...(s['tabs'] as List?) ?? const [],
    ].where((t) => t['id'] == tabId).firstOrNull as Map?;
    final own = [..._terminalsIn(tab?['root'])];
    // One a Herdr window made for a terminal of the phone's, with no name in the layout to hide the label's.
    final byLabel = tabId.startsWith(adoptedTab) && own.length == 1 && '${tab?['name'] ?? ''}'.isEmpty;
    await _app('rename tab', 'tab.rename', {'id': tabId, 'name': name},
        on: m, without: byLabel ? () async => label(own.single.$1) : null);
  }

  /// Names the pane showing [paneId] in the Herdr app; an empty name unnames it.
  Future<void> renamePane(String paneId, String name, {String? on}) async {
    final m = on ?? machine;
    if (_blockOf(_conns[m]?.layout, paneId) case final block?) {
      await _app('rename pane', 'pane.rename', {'pane': block, 'name': name}, on: m);
    }
  }

  /// Moves [ids] (a workspace) before [beforeId], or to the end when null. Reorders the local snapshot
  /// first so the list doesn't jump back while the request runs. Without the Herdr app (or for phone-owned/loose
  /// spaces), saves the new order on the phone ([_spaceOrder]).
  Future<void> moveWorkspaces(List<String> ids, String? beforeId, {String? on}) async {
    final m = on ?? machine;
    final list = snapshotOf(m)?.workspaces;
    if (list == null) return;
    final moved = list.where((w) => ids.contains(w.id)).toList();
    list.removeWhere((w) => ids.contains(w.id));
    final at = list.indexWhere((w) => w.id == beforeId);
    list.insertAll(at < 0 ? list.length : at, moved);
    notifyListeners();
    final appMoved = moved.where((w) => !_isOwnSpace(m, w.id)).toList();
    if (appMoved.isEmpty) {
      _setSpaceOrder(m, list);
      return;
    }
    var fellBack = false;
    for (final w in appMoved) {
      final res = await _app(
        'move space',
        'space.move',
        {'id': w.id, 'index': list.indexOf(w) + 1},
        on: m,
        without: () async {
          fellBack = true;
          _setSpaceOrder(m, list);
          return true;
        },
      );
      if (res == null || fellBack) return;
    }
    if (_spaceOrder.remove(m) != null) _saveSpaceOrder();
  }

  /// Opens [url] in the system's browser.
  @visibleForTesting
  Future<void> Function(String url)? onOpenUrl;

  Future<void> openUrl(String url) async {
    try {
      if (onOpenUrl != null) {
        await onOpenUrl!(url);
        return;
      }
      if (Platform.isAndroid) {
        await _android.invokeMethod('openUrl', {'url': url});
      } else {
        await Process.run('xdg-open', [url]);
      }
    } catch (e) {
      onError?.call('Could not open link: ${e is PlatformException ? e.message : _parseError(e)}');
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _stopDiscoveryTimer();
    _hibernateTimer?.cancel();
    for (final t in _stoppingTimers.values) {
      t.cancel();
    }
    _stoppingTimers.clear();
    _later?.cancel();
    _sleep?.cancel();
    _lifecycle.dispose();
    _themeSub?.cancel();
    _conns.keys.toList().forEach(_close);
    super.dispose();
  }
}

/// Extracts and caches the bundled herdr sound files on Linux.
Future<void> warmAlertSounds() async {
  if (!Platform.isLinux) return;
  for (final name in const ['herdr_blocked.mp3', 'herdr_done.mp3']) {
    try {
      final file = File('${Directory.systemTemp.path}/$name');
      final data = await rootBundle.load('assets/sounds/$name');
      final bytes = data.buffer.asUint8List();
      if (!file.existsSync() || file.lengthSync() != bytes.length) {
        file.writeAsBytesSync(bytes);
      }
    } catch (_) {}
  }
}

class _DownloadCancelled implements Exception {
  const _DownloadCancelled();
}
