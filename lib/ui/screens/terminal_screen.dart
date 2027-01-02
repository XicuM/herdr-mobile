import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:file_selector/file_selector.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xterm/xterm.dart';
// ignore: implementation_imports
import 'package:xterm/src/ui/palette_builder.dart'; // the palette xterm paints with, to resolve a cell's colour
import '../../l10n/l10n.dart';
import '../../models/agent_status.dart';
import '../../models/model_switch.dart';
import '../../models/session.dart';
import '../../models/transcript.dart';
import '../../services/attached_image.dart';
import '../../services/chat_feed.dart';
import '../../services/harness_models.dart';
import '../../services/herdr_client.dart';
import '../../services/outbox.dart';
import '../../services/pty_channel.dart';
import '../../services/question_answer.dart';
import 'agents_home_screen.dart';
import 'space_info_screen.dart';
import '../widgets/agent_avatar.dart';
import '../widgets/attachment_preview.dart';
import '../widgets/chat_view.dart';
import '../widgets/composer_panel.dart';
import '../widgets/file_card.dart';
import '../widgets/keyboard_accessory_bar.dart';
import '../widgets/new_sheet.dart';
import '../widgets/workspaces.dart';

class TerminalScreen extends StatefulWidget {
  final HerdrClientService client;

  /// Beside the agents on a wide screen, rather than a screen of its own: then it never goes back, and
  /// the home screen shows something else once its pane or machine is gone.
  final bool embedded;

  final VoidCallback? onOpenSpaces;
  final VoidCallback? onOpenMachines;
  final VoidCallback? onOpenSearch;

  static const _dark = TerminalThemes.defaultTheme;

  /// xterm's colours for a light surface, where its own yellow, white and bright ones can't be read: the same
  /// hues, darker.
  static const _light = TerminalTheme(
    cursor: Color(0xAA5F6368),
    selection: Color(0x663B8EEA),
    foreground: Color(0xFF1E1E1E),
    background: Color(0xFFFFFFFF),
    black: Color(0xFF000000),
    red: Color(0xFFB3261E),
    green: Color(0xFF0B6B2E),
    yellow: Color(0xFF7A5900),
    blue: Color(0xFF0451A5),
    magenta: Color(0xFF9A259A),
    cyan: Color(0xFF00687A),
    white: Color(0xFF5F6368),
    brightBlack: Color(0xFF666666),
    brightRed: Color(0xFFC62828),
    brightGreen: Color(0xFF1B7A3D),
    brightYellow: Color(0xFF856200),
    brightBlue: Color(0xFF1A66C2),
    brightMagenta: Color(0xFFAD35AD),
    brightCyan: Color(0xFF00758A),
    brightWhite: Color(0xFF45494D),
    searchHitBackground: Color(0xFFFFFF2B),
    searchHitBackgroundCurrent: Color(0xFF31FF26),
    searchHitForeground: Color(0xFF000000),
  );

  /// The terminal's colours on the app's surface.
  static TerminalTheme terminalTheme(ColorScheme scheme) {
    final base = scheme.brightness == Brightness.dark ? _dark : _light;
    return TerminalTheme(
      cursor: base.cursor,
      selection: base.selection,
      foreground: scheme.onSurface,
      background: scheme.surface,
      black: base.black,
      white: base.white,
      red: base.red,
      green: base.green,
      yellow: base.yellow,
      blue: base.blue,
      magenta: base.magenta,
      cyan: base.cyan,
      brightBlack: base.brightBlack,
      brightRed: base.brightRed,
      brightGreen: base.brightGreen,
      brightYellow: base.brightYellow,
      brightBlue: base.brightBlue,
      brightMagenta: base.brightMagenta,
      brightCyan: base.brightCyan,
      brightWhite: base.brightWhite,
      searchHitBackground: base.searchHitBackground,
      searchHitBackgroundCurrent: base.searchHitBackgroundCurrent,
      searchHitForeground: base.searchHitForeground,
    );
  }

  const TerminalScreen({
    super.key,
    required this.client,
    this.embedded = false,
    this.onOpenSpaces,
    this.onOpenMachines,
    this.onOpenSearch,
  });

  // Unsent message box text per pane, by `machine/pane`; static, so it outlives the screen, which goes back
  // to the agent list.
  static final _drafts = <String, String>{};
  // The files to go with it, likewise.
  static final _attachments = <String, List<Attachment>>{};
  static bool hasDraft(String paneId, String machine) =>
      (_drafts['$machine/$paneId']?.isNotEmpty ?? false) || _attachments.containsKey('$machine/$paneId');
  static String? draftOf(String paneId, String machine) => _drafts['$machine/$paneId'];
  static void setDraftForTesting(String paneId, String machine, String text) => _drafts['$machine/$paneId'] = text;
  static void clearDraftsForTesting() {
    _drafts.clear();
    _attachments.clear();
  }

  @override
  State<TerminalScreen> createState() => _TerminalScreenState();
}

class _TerminalScreenState extends State<TerminalScreen> {
  // OSC 52 (`52;c;<base64>`): the pane asks for text on the clipboard, as a program over ssh does. A `?`
  // payload asks to read it back, which is not answered. Over 1 MB of text (base64 is 4/3 of that) is dropped.
  final _terminal = Terminal(
    maxLines: 2500,
    onPrivateOSC: (code, args) {
    if (code != '52' || args.length < 2 || args.last == '?' || args.last.length > 1400000) return;
    try {
      Clipboard.setData(ClipboardData(text: utf8.decode(base64.decode(args.last), allowMalformed: true)));
    } on FormatException {
      return; // not base64
    }
  });
  // Taps reach the program through _onTap alone (which also opens links): xterm would send a second click.
  final _controller = TerminalController(pointerInputs: const PointerInputs.none());
  final _view = GlobalKey<TerminalViewState>();
  final _message = TextEditingController();
  final _messageFocus = FocusNode();
  // An image the keyboard inserts (Gboard's copied-image chip, a sticker) attaches to the message,
  // as a desktop Ctrl+V does. Kept on state so it isn't recreated on every rebuild.
  late final _contentInsertion = ContentInsertionConfiguration(
    onContentInserted: (content) {
      final bytes = content.data;
      if (bytes == null || !widget.client.connected) return;
      _uploadImage(bytes);
    },
  );
  final _termFocus = FocusNode(); // the terminal's, to open the keyboard when a tap lifts ([_onTap])
  final _termFocusGate = FocusNode(canRequestFocus: false, skipTraversal: true);
  bool _tapSelected = false; // the press began with text selected, so lifting it only clears that
  int _historyIndex = -1;
  String _savedDraft = '';
  PtyChannel? _ptyChannel;
  String? _shownPane; // whose screen (`machine/pane`) the terminal has
  bool _stale = false; // the pane hasn't streamed for a while: the screen is its last frame, dimmed
  bool _allFiles = false; // every file the agent sent is listed, not only the newest
  String? _ended; // why herdr-core ended or refused the stream (its program exited), until it streams again
  Timer? _staleTimer;
  late final AppLifecycleListener _lifecycle;
  bool _ctrl = false;
  bool _ctrlLocked = false; // it stays armed after a key
  Timer? _ctrlTap; // runs while a second tap on CTRL would lock it
  SharedPreferences? _prefs;
  List<String> _history = []; // sent messages, newest first, shared by every pane
  List<String> _recentCommands = []; // sent slash commands (`/models`…), newest first, for one-tap resend
  String? _draftKey; // the pane whose draft is in the message box
  final _chatFeeds = <String, ChatFeed>{}; // alive feeds keyed by `machine/pane`
  final _mountedChatCounts = <String, int>{}; // mounted PageView slots per `machine/pane`
  ChatFeed? get _feed => _feedKey == null ? null : _chatFeeds[_feedKey];
  String? _feedKey; // whose it is, as `machine/pane`
  String? _busyQuestionId; // question currently being answered or dismissed
  bool _hadActiveQuestion = false;
  PageController? _chatPages;
  String? _chatPagesScope; // `machine/workspaceId` for the current PageView
  int _chatPageCount = 0;
  final _retiredChatPages = <PageController>[];
  bool _onNewPage = false; // true when the chat PageView is on the trailing New tab page
  String? _newPageFromPane; // selectedPaneId when _onNewPage was entered
  bool _creatingNewTab = false;
  String? _creatingNewTabKey;
  String? _visiting; // the chat (`machine/pane`) whose terminal is open for an answer or a menu, until it's left
  final _termScroll = ScrollController(); // xterm's view of its scrollback
  bool _scrolledBack = false; // that view is above the bottom
  bool _left = false; // popped back to the agents, since the machine went off

  // Pinch-to-zoom and history scrolling, tracked from raw pointers so they don't fight the terminal's own gestures.
  final _pointers = <int, Offset>{};
  double? _twoDistance; // how far apart two fingers were when they went down, while two are down
  bool _pinching = false; // two fingers have moved apart or together
  double _pinchFont = 0;
  Offset _downAt = Offset.zero;
  int? _downPointer; // the press that may be a tap; a right or middle click never is
  Duration _downTime = Duration.zero;
  bool _dragging = false; // set once a one-finger drag counts as a scroll
  bool _pinched = false; // the rest of a gesture that pinched never scrolls

  // The current tab in the top bar's strip, scrolled into view when it changes.
  final _tabScroll = ScrollController();
  /// The current tab, to keep it scrolled into view.
  // One key per chip, never moved between chips: a key hopping to whichever chip is current breaks the
  // semantics tree when the strip changes (a tab closed).
  final _chipKeys = <String, GlobalKey>{};
  final _newTabChipKey = GlobalKey();
  String? _shownTabId;

  // The message bar, which an undo snackbar sits above.
  final _messageBar = LayerLink();

  // For the workspaces panel this screen opens over its terminal.

  // The terminal's true background: the colour most of the screen's edges are painted, since full-screen agents
  // paint their own over the default. The message bar and the current tab take it, joining the terminal.
  // Null while it's the default: the scheme's surface, like the rest of the app.
  static final _palette = PaletteBuilder(TerminalScreen._dark).build(),
      _lightPalette = PaletteBuilder(TerminalScreen._light).build();
  Color? _background;
  TerminalTheme? _termTheme;
  TerminalStyle? _termStyle;
  Timer? _bgTimer;
  bool _bgDirty = false;

  @override
  void initState() {
    super.initState();
    widget.client.viewing(true);
    _terminal.onOutput = _send;
    _terminal.onResize = (cols, rows, _, __) {
      _ptyChannel?.sendResize(cols, rows);
      // A resize can drop the selected rows, which the controller doesn't announce: let go of the pane then.
      // After the frame, since this runs in layout.
      if (_ptyChannel?.hold ?? false) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _controller.selection == null) _controller.clearSelection();
        });
      }
    };
    _terminal.addListener(_scheduleFindBackground);
    _termScroll.addListener(() {
      final p = _termScroll.position;
      final back = p.maxScrollExtent - p.pixels > 1;
      if (back != _scrolledBack) setState(() => _scrolledBack = back);
    });

    _message.addListener(_onMessageChanged);
    _messageFocus.addListener(() {
      if (_messageFocus.hasFocus) widget.client.stopSpeaking();
    });
    widget.client.isWriting = _isWriting;
    _messageFocus.onKeyEvent = _onMessageKeyEvent;
    // Shows the Copy button and handles while text is selected, and holds the pane still meanwhile.
    _controller.addListener(() {
      _ptyChannel?.hold = _controller.selection != null;
      setState(() {});
    });
    widget.client.addListener(_onClientUpdate);
    HardwareKeyboard.instance.addHandler(_onHardwareKey);
    // The app now keeps running in the background (for alerts), so the pane is attached only while shown.
    _lifecycle = AppLifecycleListener(onStateChange: (state) {
      _connectTerminal();
      if (state == AppLifecycleState.resumed) _reopenKeyboard();
    });
    _connectTerminal();
    if (widget.client.selectedPaneId case final paneId?) _swapDraft('${widget.client.machine}/$paneId');
    _takeSharedFile();
    SharedPreferences.getInstance().then((p) {
      _prefs = p;
      _history = p.getStringList('message_history') ?? [];
      _recentCommands = p.getStringList('recent_commands') ?? [];
    });
  }

  KeyEventResult _onTermKeyEvent(FocusNode node, KeyEvent event) {
    // Whether Control is down only because the desktop put it there, as Omarchy's SUPER+C does:
    // it reaches the pane as a Ctrl+C whose Control key event was synthesized, with no Control
    // key pressed. A real Ctrl+C always has its own Control keydown first.
    if (event.logicalKey == LogicalKeyboardKey.controlLeft ||
        event.logicalKey == LogicalKeyboardKey.controlRight) {
      _controlSynthesized = event is KeyDownEvent && event.synthesized;
    }
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) return KeyEventResult.ignored;
    if (event is KeyDownEvent &&
        event.logicalKey == LogicalKeyboardKey.keyV &&
        (HardwareKeyboard.instance.isControlPressed || HardwareKeyboard.instance.isMetaPressed) &&
        !Platform.isAndroid &&
        !Platform.isIOS) {
      // An image goes in as its `@`-reference, text as a paste; handled here so xterm's own paste
      // doesn't ask the clipboard again ([_pasteIntoTerminal]).
      _pasteIntoTerminal();
      return KeyEventResult.handled;
    }
    // Ctrl+C copies a selection, as in VS Code's terminal. Omarchy's SUPER+C arrives as a
    // synthesized Ctrl+C, so a copy gesture must copy or do nothing, never reach the pane as an
    // interrupt. A real Ctrl+C, with a Control key of its own, still interrupts.
    final isCopyChord = event.logicalKey == LogicalKeyboardKey.keyC &&
        (event.character == '\x03' ||
            HardwareKeyboard.instance.isControlPressed ||
            HardwareKeyboard.instance.isMetaPressed);
    if (isCopyChord) {
      if (_controller.selection != null) {
        _copySelection();
        return KeyEventResult.handled;
      }
      // Nothing selected: a copy gesture does nothing, so that it can never interrupt the pane.
      if (_controlSynthesized || HardwareKeyboard.instance.isMetaPressed) {
        return KeyEventResult.handled;
      }
    }
    final isShift = HardwareKeyboard.instance.isShiftPressed ||
        HardwareKeyboard.instance.isLogicalKeyPressed(LogicalKeyboardKey.shift) ||
        HardwareKeyboard.instance.isPhysicalKeyPressed(PhysicalKeyboardKey.shiftLeft) ||
        HardwareKeyboard.instance.isPhysicalKeyPressed(PhysicalKeyboardKey.shiftRight);
    final isAlt = HardwareKeyboard.instance.isAltPressed;

    if ((isShift || isAlt) && _handleScrollKey(event, allowAltKJ: isAlt)) {
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.enter || event.logicalKey == LogicalKeyboardKey.numpadEnter) {
      if (isShift) {
        if (event is KeyDownEvent) {
          _send('\n');
        }
        return KeyEventResult.handled;
      }
    }
    return KeyEventResult.ignored;
  }

  // Set by the Control key events above: true when Control is down because the desktop
  // synthesized it, as Omarchy's universal copy does, rather than because a key was pressed.
  bool _controlSynthesized = false;

  KeyEventResult _onMessageKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) return KeyEventResult.ignored;
    if (event.logicalKey == LogicalKeyboardKey.escape && !HardwareKeyboard.instance.isAltPressed) {
      _messageFocus.unfocus();
      if (_chat) return KeyEventResult.handled;
      _termFocus.canRequestFocus = true;
      _termFocus.requestFocus();
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.enter || event.logicalKey == LogicalKeyboardKey.numpadEnter) {
      final isCtrl = HardwareKeyboard.instance.isControlPressed || HardwareKeyboard.instance.isMetaPressed;
      final isShift = HardwareKeyboard.instance.isShiftPressed;
      if (isCtrl) {
        if (event is KeyDownEvent) {
          _sendMessage();
        }
        return KeyEventResult.handled;
      }
      // Enter sends when that mode is picked, with Shift+Enter for a new line; otherwise Enter
      // (with or without Shift) inserts a new line and Ctrl+Enter sends.
      if (widget.client.enterBehavior == EnterBehavior.send && !isShift) {
        if (event is KeyDownEvent) {
          _sendMessage();
        }
        return KeyEventResult.handled;
      }
      if (event is KeyDownEvent) {
        final text = _message.text;
        final sel = _message.selection;
        final start = sel.start >= 0 ? sel.start : text.length;
        final end = sel.end >= 0 ? sel.end : text.length;
        final newText = text.replaceRange(start, end, '\n');
        _message.value = TextEditingValue(
          text: newText,
          selection: TextSelection.collapsed(offset: start + 1),
        );
      }
      return KeyEventResult.handled;
    }
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (event.logicalKey == LogicalKeyboardKey.keyV) {
      final isCtrl = HardwareKeyboard.instance.isControlPressed || HardwareKeyboard.instance.isMetaPressed;
      // A pasted clipboard image attaches instead; text stays the field's own paste, which runs
      // alongside (see [_pasteClipboardImage]). Desktop only: on phones images come through the
      // attach button's picker, or the keyboard's own image insertion (the box's
      // contentInsertionConfiguration).
      if (isCtrl && !Platform.isAndroid && !Platform.isIOS) _pasteClipboardImage();
      return KeyEventResult.ignored;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
      // From further down what's typed it moves the caret, as in any text.
      if (_history.isNotEmpty && (_historyIndex != -1 || _onFirstLine())) {
        if (_historyIndex == -1) _savedDraft = _message.text;
        if (_historyIndex + 1 < _history.length) {
          setState(() {
            _historyIndex++;
            final text = _history[_historyIndex];
            _message.value = TextEditingValue(
              text: text,
              selection: TextSelection.collapsed(offset: text.length),
            );
          });
          return KeyEventResult.handled;
        }
      }
    } else if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
      if (_historyIndex > 0) {
        setState(() {
          _historyIndex--;
          final text = _history[_historyIndex];
          _message.value = TextEditingValue(
            text: text,
            selection: TextSelection.collapsed(offset: text.length),
          );
        });
        return KeyEventResult.handled;
      } else if (_historyIndex == 0) {
        setState(() {
          _historyIndex = -1;
          _message.value = TextEditingValue(
            text: _savedDraft,
            selection: TextSelection.collapsed(offset: _savedDraft.length),
          );
        });
        return KeyEventResult.handled;
      }
    }
    return KeyEventResult.ignored;
  }

  /// Whether the message box's caret is on its first line, as wrapped on screen.
  bool _onFirstLine() {
    final caret = _message.selection.extentOffset;
    final box = _messageFocus.context?.findAncestorStateOfType<EditableTextState>()?.renderEditable;
    if (caret <= 0 || box == null) return true;
    return box.getLocalRectForCaret(TextPosition(offset: caret)).top <=
        box.getLocalRectForCaret(const TextPosition(offset: 0)).top + 1;
  }

  /// Whether a message is being written here, in front of someone.
  bool _isWriting() =>
      _messageFocus.hasFocus &&
      _message.text.isNotEmpty &&
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

  /// Reads the agent's reply.
  Widget _readAloudButtons(String m, String paneId, String text) {
    final client = widget.client;
    return ValueListenableBuilder(
      valueListenable: client.speaking,
      builder: (context, speaking, _) => speaking == '$m/$paneId'
          ? IconButton.filled(tooltip: context.l10n.terminalStopReading, icon: const Icon(Icons.stop), onPressed: client.stopSpeaking)
          : IconButton.filledTonal(
              tooltip: context.l10n.terminalReadAloud,
              icon: const Icon(Icons.volume_up_outlined),
              onPressed: () => client.speak(m, paneId, text)),
    );
  }

  void _onMessageChanged() {
    if (_isWriting()) widget.client.stopSpeaking();
    if (_historyIndex != -1 && (_historyIndex >= _history.length || _message.text != _history[_historyIndex])) {
      _historyIndex = -1;
    }
    if (_draftKey != null) {
      if (_message.text.isNotEmpty) {
        TerminalScreen._drafts[_draftKey!] = _message.text;
      } else {
        TerminalScreen._drafts.remove(_draftKey);
      }
    }
  }

  /// Alt keybindings, volume keys, and Ctrl +/- zoom handling while this screen is active.
  bool _onHardwareKey(KeyEvent event) {
    if (!mounted || ModalRoute.of(context)?.isCurrent != true) return false;
    final key = event.logicalKey;
    final client = widget.client;
    final isAlt = HardwareKeyboard.instance.isAltPressed;
    final isShift = HardwareKeyboard.instance.isShiftPressed;
    final isCtrl = HardwareKeyboard.instance.isControlPressed;

    if (isAlt && !isCtrl) {
      if (_handleScrollKey(event, allowAltKJ: true)) return true;
      if (key == LogicalKeyboardKey.arrowLeft) {
        if (event is! KeyUpEvent) {
          if (isShift) {
            client.moveTabPrevious();
          } else {
            client.previousTab();
          }
        }
        return true;
      }
      if (key == LogicalKeyboardKey.arrowRight) {
        if (event is! KeyUpEvent) {
          if (isShift) {
            client.moveTabNext();
          } else {
            client.nextTab();
          }
        }
        return true;
      }
      if (key == LogicalKeyboardKey.arrowUp) {
        if (event is! KeyUpEvent) client.stepAgent(-1);
        return true;
      }
      if (key == LogicalKeyboardKey.arrowDown) {
        if (event is! KeyUpEvent) client.stepAgent(1);
        return true;
      }
      if (key == LogicalKeyboardKey.keyW) {
        if (event is! KeyUpEvent) {
          final pane = client.selectedPane;
          if (pane != null) {
            final m = client.machine;
            closeWithUndo(context, client, client.snapshot?.agentOf(pane.id) != null ? context.l10n.homeAgentClosed : context.l10n.homePaneClosed,
                ['$m/${pane.id}'], () => client.closePane(pane.id, m), above: _messageBar);
            if (!widget.embedded && Navigator.canPop(context)) {
              Navigator.pop(context);
            }
          }
        }
        return true;
      }
      if (key == LogicalKeyboardKey.keyT || key == LogicalKeyboardKey.keyN) {
        if (event is! KeyUpEvent) {
          final wsId = client.selectedPane?.workspaceId ?? client.snapshot?.workspaces.firstOrNull?.id;
          if (wsId != null) client.createTab(wsId);
        }
        return true;
      }
      if (key == LogicalKeyboardKey.keyG) {
        if (event is! KeyUpEvent) {
          if (widget.onOpenSearch != null) {
            widget.onOpenSearch!();
          } else if (!widget.embedded && Navigator.canPop(context)) {
            Navigator.pop(context, 'search');
          }
        }
        return true;
      }
      if (key == LogicalKeyboardKey.keyO || key == LogicalKeyboardKey.keyA) {
        if (event is! KeyUpEvent) client.jumpToAttention();
        return true;
      }
      if (key == LogicalKeyboardKey.keyB) {
        if (event is! KeyUpEvent) _openSpaces();
        return true;
      }
      if (key == LogicalKeyboardKey.keyM) {
        if (event is! KeyUpEvent) {
          if (widget.onOpenMachines != null) {
            widget.onOpenMachines!();
          } else if (!widget.embedded && Navigator.canPop(context)) {
            Navigator.pop(context, 'machines');
          }
        }
        return true;
      }
      if (key == LogicalKeyboardKey.keyH) {
        if (event is! KeyUpEvent) {
          if (!widget.embedded && Navigator.canPop(context)) {
            Navigator.pop(context);
          }
        }
        return true;
      }
      if (key == LogicalKeyboardKey.keyI) {
        if (event is! KeyUpEvent) {
          if (_messageFocus.hasFocus) {
            _messageFocus.unfocus();
            _termFocus.canRequestFocus = true;
            _termFocus.requestFocus();
          } else {
            _messageFocus.requestFocus();
          }
        }
        return true;
      }

      final digit = switch (key) {
        LogicalKeyboardKey.digit1 || LogicalKeyboardKey.numpad1 => 1,
        LogicalKeyboardKey.digit2 || LogicalKeyboardKey.numpad2 => 2,
        LogicalKeyboardKey.digit3 || LogicalKeyboardKey.numpad3 => 3,
        LogicalKeyboardKey.digit4 || LogicalKeyboardKey.numpad4 => 4,
        LogicalKeyboardKey.digit5 || LogicalKeyboardKey.numpad5 => 5,
        LogicalKeyboardKey.digit6 || LogicalKeyboardKey.numpad6 => 6,
        LogicalKeyboardKey.digit7 || LogicalKeyboardKey.numpad7 => 7,
        LogicalKeyboardKey.digit8 || LogicalKeyboardKey.numpad8 => 8,
        LogicalKeyboardKey.digit9 || LogicalKeyboardKey.numpad9 => 9,
        _ => null,
      };
      if (digit != null && !isShift) {
        if (event is! KeyUpEvent) client.selectTabAt(digit - 1);
        return true;
      }
    }

    if (isCtrl) {
      final isZoomIn =
          key == LogicalKeyboardKey.equal || key == LogicalKeyboardKey.add || key == LogicalKeyboardKey.numpadAdd;
      final isZoomOut = key == LogicalKeyboardKey.minus || key == LogicalKeyboardKey.numpadSubtract;
      final isZoomReset = key == LogicalKeyboardKey.digit0 || key == LogicalKeyboardKey.numpad0;

      if (isZoomIn || isZoomOut || isZoomReset) {
        if (event is! KeyUpEvent && _chat) {
          // The chat's own text, between the sizes Settings has: its terminal is under it.
          const sizes = [0.875, 1.0, 1.125];
          final at = sizes.indexOf(client.chatOptions.textScale);
          final to = isZoomReset || at < 0 ? 1 : (at + (isZoomIn ? 1 : -1)).clamp(0, sizes.length - 1);
          client.setChatOptions(textScale: sizes[to]);
        } else if (event is! KeyUpEvent) {
          if (isZoomIn) {
            client.setFontSize(client.fontSize + 1);
          } else if (isZoomOut) {
            client.setFontSize(client.fontSize - 1);
          } else if (isZoomReset) {
            client.setFontSize(HerdrClientService.defaultFontSize);
          }
        }
        return true;
      }
    }

    if (key != LogicalKeyboardKey.audioVolumeUp && key != LogicalKeyboardKey.audioVolumeDown) return false;
    if (_chat) return false; // they'd type into the covered terminal, or zoom it
    if (client.volumeKeys == VolumeKeys.volume || !Platform.isAndroid) return false;
    if (event is! KeyUpEvent) {
      final up = key == LogicalKeyboardKey.audioVolumeUp;
      if (client.volumeKeys == VolumeKeys.arrows) {
        _key(up ? TerminalKey.arrowUp : TerminalKey.arrowDown);
      } else {
        client.setFontSize(client.fontSize + (up ? 1 : -1));
      }
    }
    return true;
  }

  bool _handleScrollKey(KeyEvent event, {required bool allowAltKJ}) {
    final key = event.logicalKey;
    final lineHeight = widget.client.fontSize * 1.1;
    final pageLines = ((_terminal.viewHeight - 2).clamp(1, 100)).toDouble();
    if (key == LogicalKeyboardKey.pageUp || (allowAltKJ && key == LogicalKeyboardKey.keyK)) {
      if (event is! KeyUpEvent) _chat ? _chatScroller.pages(0.9) : _scrollBy(pageLines * lineHeight);
      return true;
    }
    if (key == LogicalKeyboardKey.pageDown || (allowAltKJ && key == LogicalKeyboardKey.keyJ)) {
      if (event is! KeyUpEvent) _chat ? _chatScroller.pages(-0.9) : _scrollBy(-pageLines * lineHeight);
      return true;
    }
    if (key == LogicalKeyboardKey.home) {
      if (event is! KeyUpEvent) _chat ? _chatScroller.toOldest() : _toBeginning();
      return true;
    }
    if (key == LogicalKeyboardKey.end) {
      if (event is! KeyUpEvent) _chat ? _chatScroller.toLatest() : _toLive();
      return true;
    }
    return false;
  }

  final _chatScroller = ChatScroller();

  /// Goes to the home screen's Spaces page: beside this when embedded, else back to it.
  void _openSpaces() {
    FocusScope.of(context).unfocus();
    if (widget.onOpenSpaces != null) {
      widget.onOpenSpaces!();
    } else if (!widget.embedded && Navigator.canPop(context)) {
      Navigator.pop(context, 'spaces');
    }
  }

  Future<void> _openSpaceInfo(WorkspaceModel ws) async {
    _messageFocus.unfocus();
    FocusScope.of(context).unfocus();
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => SpaceInfoScreen(
          client: widget.client,
          machine: widget.client.machine,
          workspaceId: ws.id,
          onClosed: () {
            if (!widget.embedded && mounted && Navigator.canPop(context)) Navigator.pop(context);
          },
        ),
      ),
    );
  }

  /// Everything typed or tapped reaches the pane here, with an armed CTRL applied once, or to every
  /// key while locked. Typing while scrolled back returns to the live screen first, so you see what you
  /// type.
  void _send(String data) {
    _toLive();
    if (_ctrl) {
      final c = data.length == 1 ? data.codeUnitAt(0) : -1;
      if (c == 0x20 || (c >= 0x40 && c < 0x7f)) data = String.fromCharCode(c & 0x1f);
      setState(() => _ctrl = _ctrlLocked);
    }
    _ptyChannel?.sendInput(data);
  }

  /// Special keys go through xterm so they follow the pane's cursor-key mode.
  void _key(TerminalKey key, {bool shift = false}) {
    final ctrl = _ctrl;
    _toLive();
    setState(() => _ctrl = _ctrlLocked);
    if (key == TerminalKey.enter && shift && !ctrl) {
      _terminal.onOutput?.call('\x1b\r');
      return;
    }
    _terminal.keyInput(key, shift: shift, ctrl: ctrl);
  }

  /// Sends the message box as one paste (so multi-line text doesn't submit line by line), then Enter.
  /// Its files' `@`-references follow the text. An empty box just sends Enter. A [command] is sent in its
  /// place, leaving the box, its files and history be.
  /// False when it didn't go.
  bool _sendMessage([String? command]) {
    final typed = command ?? _message.text;
    final files = command == null ? _attached : const <Attachment>[];
    final fromChat = _chat;
    final slash = typed.trim().startsWith('/');
    // A chat's message takes its files along, uploaded yet or not, and waits for a connection if there's none.
    if (files.any((a) => a.path == null) && (!fromChat || slash)) return false;
    if (!fromChat && (_ptyChannel == null || !widget.client.connected)) return false;
    if (!widget.client.connected && slash) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(context.l10n.terminalCommandOffline)));
      return false;
    }
    final text = _withReferences(typed, files);
    // Its Enter would answer what Claude asks about the switch; a chat message waits for it instead.
    final pane = widget.client.selectedPaneId;
    if (pane != null &&
        widget.client.modelSwitch(widget.client.machine, pane) != null &&
        (!_chat || typed.trim().startsWith('/'))) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(context.l10n.terminalWaitModelSwitch)));
      return false;
    }
    // Its Enter would answer what the agent asks, such as leave to run something: only what's typed in the
    // terminal's own view, with the question in sight, may.
    if (typed.trim().startsWith('/') && (_chat || command != null) && _currentAgent()?.status == 'blocked') {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(context.l10n.terminalAnswerFirst)));
      return false;
    }
    // Slash commands often open a menu, which only the terminal shows.
    if (_chat && typed.trim().startsWith('/') && !_isNewChatCommand(typed)) _setChat(false, visit: true);
    final chat = _chat;
    if (chat && text.trim().isEmpty) return false;
    if (chat &&
        widget.client.connected &&
        _currentAgent()?.status == 'blocked' &&
        (!_hasActiveQuestion() || _busyQuestionId != null)) {
      return false;
    }
    // A new conversation would take the messages meant for this one.
    if (chat && _isNewChatCommand(text) && (_feed?.pending.any((p) => p.queued || p.error != null) ?? false)) {
      ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(context.l10n.terminalWaitQueuedFirst)));
      return false;
    }
    if (!chat) _toLive();
    final channel = _ptyChannel;
    if (chat) {
      _sendChat(text);
    } else if (fromChat) {
      // Its terminal is only now attaching: herdr-core types it, whatever this has streamed yet.
      final client = widget.client;
      if (pane != null) {
        client.sendChat(client.machine, pane, text).then((error) {
          if (error != null) client.onError?.call(error);
        });
      }
    } else if (text.isEmpty) {
      channel?.sendInput('\r');
    } else {
      final paste = AttachedImage.closeReference(text, attached: files.isNotEmpty);
      // Bracketed only for a program that asked for it: others would get the markers as text.
      channel?.sendInput(_terminal.bracketedPasteMode ? '\x1b[200~$paste\x1b[201~' : paste);
      // An Enter in the same read as the paste is taken as part of it (Claude Code), so send it apart.
      // Dropped if the pane was switched meanwhile: its channel is closed.
      Future.delayed(const Duration(milliseconds: 150), () {
        if (_ptyChannel == channel) channel?.sendInput('\r');
      });
    }
    _historyIndex = -1;
    _savedDraft = '';
    final trimmed = typed.trim();
    final wsId = widget.client.selectedPane?.workspaceId;
    if (trimmed.startsWith('/')) _rememberCommand(trimmed, wsId);
    if (command != null) return true;
    _message.clear();
    if (_boxFor != null) setState(() => _boxFor = null);
    if (files.isNotEmpty) setState(() => TerminalScreen._attachments.remove(_draftKey));
    if (text.trim().isNotEmpty) _rememberHistory(text, wsId);
    return true;
  }

  /// Keeps the latest sent slash commands (`/models`…) for one-tap resend, newest first, prioritized by workspace.
  void _rememberCommand(String text, [String? wsId]) {
    _recentCommands = [text, ..._recentCommands.where((c) => c != text)].take(20).toList();
    SharedPreferences.getInstance().then((p) {
      _prefs = p;
      p.setStringList('recent_commands', _recentCommands);
      if (wsId != null) {
        final key = 'recent_commands_$wsId';
        final wsList = [text, ...(p.getStringList(key) ?? []).where((c) => c != text)].take(20).toList();
        p.setStringList(key, wsList);
      }
    });
  }

  /// Keeps the latest sent messages, newest first, prioritized by workspace.
  void _rememberHistory(String text, [String? wsId]) {
    _history = [text, ..._history.where((h) => h != text)].take(30).toList();
    SharedPreferences.getInstance().then((p) {
      _prefs = p;
      p.setStringList('message_history', _history);
      if (wsId != null) {
        final key = 'message_history_$wsId';
        final wsList = [text, ...(p.getStringList(key) ?? []).where((h) => h != text)].take(30).toList();
        p.setStringList(key, wsList);
      }
    });
  }

  /// The files to go with the shown pane's message.
  List<Attachment> get _attached => TerminalScreen._attachments[_draftKey] ?? const [];

  /// [text] with the `@`-references of [files] after it, as the pane's agent writes them.
  String _withReferences(String text, List<Attachment> files) {
    if (files.isEmpty) return text;
    final agent = _currentAgent()?.name;
    final refs = files
        .map((a) => AttachedImage.formatReference(agent, a.path ?? widget.client.holdFile(a.file, widget.client.machine)))
        .join().trimRight();
    return text.trim().isEmpty ? refs : '${text.trimRight()} $refs';
  }

  /// Takes [a] out of [key]'s message.
  void _detach(String? key, Attachment a) {
    final files = TerminalScreen._attachments[key];
    files?.remove(a);
    if (files?.isEmpty ?? false) TerminalScreen._attachments.remove(key);
    if (mounted) setState(() {});
  }

  /// Opens an attached image or text file full screen, from the phone's own copy.
  void _openAttachment(Attachment a) {
    final text = a.text;
    if (!a.isImage && text == null) return;
    Navigator.of(context).push(MaterialPageRoute(
      fullscreenDialog: true,
      builder: (_) {
        if (a.isImage) return AttachedImageView(file: a.file);
        final rows = const LineSplitter().convert(text!);
        return _FileView(path: a.file.name, text: rows.take(5000).join('\n'), lines: rows.length);
      },
    ));
  }

  /// Opens an attached image or text file from a chat bubble, reading from cache or its machine.
  Future<void> _openChatAttachment(ChatAttachment a, Uint8List? bytes) async {
    final client = widget.client;
    final m = client.machine;
    final paneId = client.selectedPaneId ?? '';
    if (bytes != null && AttachedImage.mimeOf(bytes) != null) {
      if (!mounted) return;
      Navigator.of(context).push(MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => AttachedImageView(file: (name: a.name, bytes: bytes)),
      ));
      return;
    }
    if (bytes != null && !bytes.contains(0)) {
      try {
        final rows = const LineSplitter().convert(utf8.decode(bytes));
        if (!mounted) return;
        Navigator.of(context).push(MaterialPageRoute(
          fullscreenDialog: true,
          builder: (_) => _FileView(path: a.name, text: rows.take(5000).join('\n'), lines: rows.length),
        ));
        return;
      } on FormatException {
        // Fall through to remote fetch/open.
      }
    }
    final path = a.path;
    if (path == null || !client.connected) return;
    if (a.isImage) {
      final loaded = await client.loadAttachment(m, paneId, path);
      if (loaded != null && AttachedImage.mimeOf(loaded) != null && mounted) {
        Navigator.of(context).push(MaterialPageRoute(
          fullscreenDialog: true,
          builder: (_) => AttachedImageView(file: (name: a.name, bytes: loaded)),
        ));
      }
      return;
    }
    final file = await client.readFile(m, path, cwd: client.cwdOf(m, paneId));
    if (!mounted) return;
    if (file != null) {
      Navigator.of(context).push(MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => _FileView(path: a.name, text: file.text, lines: file.lines),
      ));
      return;
    }
    await client.downloadIfExists(m, path, paneId: paneId);
  }

  /// Picks one or more files of any kind and uploads them in parallel to go with the message ([_upload]).
  Future<void> _attachFile() async {
    if (_picking) return;
    // The picker is another activity: Android closes the keyboard for it, and as the box never loses its
    // focus, nothing opens it again.
    _keyboardAfterPick = Platform.isAndroid && _messageFocus.hasFocus && MediaQuery.viewInsetsOf(context).bottom > 0;
    final files = <AttachedFile>[];
    final errors = <String>[];
    setState(() => _picking = true);
    try {
      if (Platform.isAndroid) {
        final res = await widget.client.pickFiles();
        files.addAll(res.files);
        if (res.unreadable > 0) {
          errors.add('${res.unreadable} ${res.unreadable == 1 ? 'file' : 'files'} could not be read');
        }
      } else {
        final picked = await openFiles();
        for (final x in picked) {
          final len = await x.length();
          if (len > AttachedImage.maxBytes) {
            errors.add('${x.name} (it is over 8 MB)');
            continue;
          }
          files.add((name: x.name, bytes: await x.readAsBytes()));
        }
      }
    } catch (e) {
      errors.add('Could not attach that file (${e is PlatformException ? e.message : e}).');
    } finally {
      if (mounted) setState(() => _picking = false);
      // Its answer comes before the app is back in front, or after, with a file that had to be downloaded.
      if (WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) _reopenKeyboard();
    }
    if (mounted && files.isNotEmpty) {
      final uploadErrors = await Future.wait(
        files.map((f) => _upload(f, failure: 'Could not attach ${f.name}', reportError: false)),
      );
      errors.addAll(uploadErrors.whereType<String>());
    }
    if (errors.isNotEmpty && mounted) {
      if (errors.length == 1) {
        final only = errors.first;
        _attachError(only.startsWith('Could not attach') ? only : 'Could not attach $only.');
      } else {
        _attachError('Could not attach ${errors.length} files: ${errors.join(', ')}.');
      }
    }
  }

  bool _keyboardAfterPick = false; // the picker closed it

  /// Opens the keyboard again after the file picker, now that the app is in front.
  Future<void> _reopenKeyboard() async {
    if (!_keyboardAfterPick) return;
    _keyboardAfterPick = false;
    // Android may not have given the window its input back yet: ask once more if it didn't open.
    for (final wait in const [Duration.zero, Duration(milliseconds: 300)]) {
      await Future.delayed(wait);
      if (!mounted || !_messageFocus.hasFocus || MediaQuery.viewInsetsOf(context).bottom > 0) return;
      SystemChannels.textInput.invokeMethod<void>('TextInput.show').ignore();
    }
  }

  /// A file shared to the app ([HerdrClientService.sharedFile]) attaches to this pane's box, once
  /// there is a pane on a connected machine to put it beside; the box comes back if the keys had it.
  void _takeSharedFile() {
    final client = widget.client;
    final file = client.sharedFile;
    if (file == null || client.selectedPaneId == null || (!client.connected && !_chat)) return;
    client.sharedFile = null;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _showBox();
    });
    _upload(file, failure: 'Could not attach that file');
  }

  void _attachError(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  bool _picking = false; // the file picker is open

  /// Puts [file] beside the pane's terminal ([HerdrClientService.uploadOnce]), shown above the box
  /// meanwhile and until it's sent, or types its reference into the pane's own prompt when
  /// [intoTerminal]: nothing binary ever reaches a pane, the agent opens the file. [failure] starts the
  /// error shown (or returned when [reportError] is false).
  Future<String?> _upload(AttachedFile file,
      {required String failure, bool intoTerminal = false, bool reportError = true}) async {
    final client = widget.client, m = client.machine, pane = client.selectedPaneId;
    if (pane == null) return null;
    // The pane's, which may not be the one on screen by the time it's uploaded.
    final key = '$m/$pane';
    final attachment = Attachment(file);
    try {
      AttachedImage.checkSize(file.bytes.length);
      if (!intoTerminal) setState(() => (TerminalScreen._attachments[key] ??= []).add(attachment));
      final path = attachment.path = await client.uploadOnce(file, m, pane);
      if (path == null) return null; // reported through onError
      if (intoTerminal && mounted) _pasteFromClipboard(AttachedImage.formatReference(_currentAgent()?.name, path));
      return null;
    } catch (e) {
      final msg = '$failure ($e).';
      if (reportError) _attachError(msg);
      return msg;
    } finally {
      if (attachment.path == null) {
        _detach(key, attachment);
      } else if (mounted) {
        setState(() {});
      }
    }
  }

  /// Uploads a pasted image, as [_upload] does a file.
  Future<void> _uploadImage(Uint8List bytes, {bool intoTerminal = false}) async {
    const failure = 'Could not paste that image';
    late final AttachedFile file;
    try {
      file = AttachedImage.pasted(bytes);
    } catch (e) {
      return _attachError('$failure ($e).');
    }
    await _upload(file, failure: failure, intoTerminal: intoTerminal);
  }

  /// Attaches an image from the clipboard to the message ([_uploadImage]); text is
  /// left to the field's own paste, so the two never double-insert. The clipboard tools' types are
  /// read first, and [Clipboard.getData] is not asked at all: an image has no text to find, and that
  /// ask is a round trip through the desktop's clipboard to whoever owns it.
  void _pasteClipboardImage() {
    if (!widget.client.connected && !_chat) return;
    () async {
      try {
        final bytes = await AttachedImage.readClipboardImage();
        if (bytes == null || !mounted) return; // text (or nothing): the field pastes it
        await _uploadImage(bytes);
      } catch (e) {
        _attachError('Could not paste that image ($e).');
      }
    }();
  }

  /// Ctrl+V in the terminal: an image on the clipboard goes in as its `@`-reference, anything else as
  /// text. The key is handled here so it never reaches xterm's own paste, which would ask the
  /// clipboard for text a second time.
  void _pasteIntoTerminal() {
    if (!widget.client.connected) return;
    () async {
      try {
        final bytes = await AttachedImage.readClipboardImage();
        if (!mounted) return;
        if (bytes != null) return await _uploadImage(bytes, intoTerminal: true);
        _pasteFromClipboard((await Clipboard.getData(Clipboard.kTextPlain))?.text);
      } catch (e) {
        _attachError('Could not paste that image ($e).');
      }
    }();
  }

  List<String> _contextualItems(List<String> global, String prefPrefix) {
    final wsId = widget.client.selectedPane?.workspaceId;
    if (wsId == null || _prefs == null) return global;
    final wsItems = _prefs?.getStringList('${prefPrefix}_$wsId') ?? [];
    if (wsItems.isEmpty) return global;
    return [...wsItems, ...global.where((item) => !wsItems.contains(item))];
  }

  /// The quota [agent] has left, to the left of its model selector; a tap opens its usage sheet.
  Widget _usageButton(AgentModel agent, AgentUsage usage) {
    final scheme = Theme.of(context).colorScheme;
    final used = usage.highestPercent;
    // Grey while the reading is old or failed, as the mod dims it.
    final color = _quotaColor(context, usage.stale ? null : used);
    return Tooltip(
      message: context.l10n.usageTitle,
      child: Material(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.7),
        shape: StadiumBorder(side: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.5))),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          canRequestFocus: false,
          onTap: () => _showUsage(agent, usage),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            // With no quota there's still a balance or the day's spend to open.
            child: used == null
                ? Icon(Icons.data_usage, size: 16, color: color)
                : Text(
                    '${((1.0 - used).clamp(0.0, 1.0) * 100).round()}%',
                    style: Theme.of(context).textTheme.labelMedium?.copyWith(color: color),
                  ),
          ),
        ),
      ),
    );
  }

  /// How much of a quota is [used], as a colour from the status palette: done's green while there's plenty,
  /// draft peach from 75%, needs-you red from 90%; grey when nothing is recorded, so that never looks fine.
  /// Darker on a light theme, as the statuses are.
  static Color _quotaColor(BuildContext context, double? used) => switch (used) {
        null => Theme.of(context).colorScheme.onSurfaceVariant,
        >= 0.90 => AgentStatus.blocked.on(context),
        >= 0.75 => AgentStatus.readable(context, AgentStatus.draftColor),
        _ => AgentStatus.done.on(context),
      };

  static String _formatResetTime(BuildContext context, String raw) {
    final l10n = context.l10n;
    try {
      final parsed = DateTime.parse(raw).toLocal();
      final diff = parsed.difference(DateTime.now());
      if (diff.isNegative) return l10n.usageShortly;
      if (diff.inHours >= 24) {
        final days = diff.inDays;
        final h = diff.inHours % 24;
        return l10n.usageInDaysHours(days, h);
      }
      if (diff.inHours > 0) {
        final m = diff.inMinutes % 60;
        return l10n.usageInHoursMinutes(diff.inHours, m);
      }
      if (diff.inMinutes > 0) {
        return l10n.usageInMinutes(diff.inMinutes);
      }
      return l10n.usageShortly;
    } catch (_) {
      return raw;
    }
  }

  static String _formatTokens(int count) {
    if (count >= 1000000000) return '${(count / 1000000000).toStringAsFixed(1)}B';
    if (count >= 1000000) return '${(count / 1000000).toStringAsFixed(1)}M';
    if (count >= 1000) return '${(count / 1000).toStringAsFixed(1)}k';
    return '$count';
  }

  /// What [ws]'s checkout changed since its last commit, to read before telling the agent what next: a
  /// summary, then each file with how it changed and its lines added and removed, its diff under it when
  /// tapped, as GitHub draws one. Read-only: the agent commits.
  void _showChanges(WorkspaceModel ws) {
    _messageFocus.unfocus();
    FocusScope.of(context).unfocus();
    final m = widget.client.machine;
    var changes = widget.client.changesOf(ws, on: m);
    widget.client.refreshGit(); // the chip's counts, to agree with what's listed
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (context) {
        final theme = Theme.of(context);
        final scheme = theme.colorScheme;
        final mono = theme.textTheme.bodySmall?.copyWith(fontFamily: 'MesloLGS Nerd Font Mono', height: 1.4);
        // As the ↑↓ in the git line: green what it adds, the error colour what it takes away.
        final addColor = AgentStatus.green(scheme.brightness);
        final git = ws.git!;
        return StatefulBuilder(
          builder: (context, setSheet) => DraggableScrollableSheet(
            expand: false,
            initialChildSize: 0.9,
            maxChildSize: 1,
            builder: (context, scroll) => FutureBuilder(
              future: changes,
              builder: (context, snap) {
                final files = [
                  for (final f in snap.data ?? const <({String path, String diff})>[])
                    (
                      path: f.path,
                      lines: f.diff.endsWith('\n')
                          ? f.diff.substring(0, f.diff.length - 1).split('\n')
                          : f.diff.split('\n'),
                    ),
                ];
                int count(List<String> lines, String sign) =>
                    lines.skipWhile((l) => !l.startsWith('@@')).where((l) => l.startsWith(sign)).length;
                final added = files.fold(0, (n, f) => n + count(f.lines, '+'));
                final removed = files.fold(0, (n, f) => n + count(f.lines, '-'));
                return ListView(
                  controller: scroll,
                  padding: const EdgeInsets.only(bottom: 16),
                  children: [
                    ListTile(
                      title: Text(context.l10n.terminalChanges, style: theme.textTheme.titleLarge),
                      subtitle: Text.rich(TextSpan(children: [
                        TextSpan(text: [git.name, git.branch ?? context.l10n.wsDetached].join(' · ')),
                        if (snap.hasData && files.isNotEmpty) ...[
                          TextSpan(text: ' · ${context.l10n.terminalFilesCount(files.length)} '),
                          if (added > 0) TextSpan(text: ' +$added', style: TextStyle(color: addColor)),
                          if (removed > 0) TextSpan(text: ' −$removed', style: TextStyle(color: scheme.error)),
                        ],
                      ])),
                      trailing: IconButton(
                        icon: const Icon(Icons.refresh),
                        tooltip: context.l10n.commonRefresh,
                        onPressed: snap.connectionState == ConnectionState.waiting
                            ? null
                            : () => setSheet(() => changes = widget.client.changesOf(ws, on: m)),
                      ),
                    ),
                    if (snap.connectionState == ConnectionState.waiting)
                      const LinearProgressIndicator()
                    else if (snap.hasError)
                      ListTile(
                        leading: Icon(Icons.error_outline, color: scheme.error),
                        title: Text('${snap.error}'),
                      )
                    else if (files.isEmpty)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 48),
                        child: Column(children: [
                          Icon(Icons.check_circle_outline, size: 48, color: scheme.outline),
                          const SizedBox(height: 12),
                          Text(context.l10n.terminalNothingChanged,
                              style: theme.textTheme.bodyLarge?.copyWith(color: scheme.onSurfaceVariant)),
                        ]),
                      )
                    else
                      for (final f in files)
                        Builder(builder: (context) {
                          final head = f.lines.takeWhile((l) => !l.startsWith('@@'));
                          final body = f.lines.skip(head.length).toList();
                          // How it changed, as git's status letters: Added, Deleted, Renamed, else Modified.
                          final (letter, color) = head.any((l) => l.startsWith('new file mode'))
                              ? ('A', addColor)
                              : head.any((l) => l.startsWith('deleted file mode'))
                                  ? ('D', scheme.error)
                                  : head.any((l) => l.startsWith('rename from'))
                                      ? ('R', scheme.tertiary)
                                      : ('M', scheme.onSurfaceVariant);
                          final plus = body.where((l) => l.startsWith('+')).length;
                          final minus = body.where((l) => l.startsWith('-')).length;
                          final slash = f.path.lastIndexOf('/');
                          return ExpansionTile(
                            initiallyExpanded: files.length == 1,
                            shape: const Border(),
                            collapsedShape: const Border(),
                            leading: Container(
                              width: 24,
                              height: 24,
                              alignment: Alignment.center,
                              decoration: BoxDecoration(
                                color: color.withAlpha(40),
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Text(letter, style: mono?.copyWith(color: color, fontWeight: FontWeight.bold)),
                            ),
                            title: Text(f.path.substring(slash + 1), maxLines: 1, overflow: TextOverflow.ellipsis),
                            subtitle: slash > 0
                                ? Text(f.path.substring(0, slash),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(color: scheme.outline))
                                : null,
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text.rich(
                                  TextSpan(children: [
                                    if (plus > 0) TextSpan(text: '+$plus', style: TextStyle(color: addColor)),
                                    if (plus > 0 && minus > 0) const TextSpan(text: ' '),
                                    if (minus > 0) TextSpan(text: '−$minus', style: TextStyle(color: scheme.error)),
                                  ]),
                                  style: mono,
                                ),
                                IconButton(
                                  tooltip: context.l10n.terminalCommentOnFile,
                                  visualDensity: VisualDensity.compact,
                                  icon: const Icon(Icons.add_comment_outlined, size: 18),
                                  onPressed: () {
                                    Navigator.pop(context);
                                    _insertReference(f.path);
                                  },
                                ),
                              ],
                            ),
                            children: [
                              if (body.isEmpty)
                                ListTile(
                                  dense: true,
                                  title: Text(
                                    head.any((l) => l.startsWith('Binary files')) ? context.l10n.terminalBinaryFile : context.l10n.terminalNoLineChanges,
                                    style: TextStyle(color: scheme.outline),
                                  ),
                                )
                              else
                                _diffView(
                                  body,
                                  mono,
                                  scheme,
                                  addColor,
                                  path: f.path,
                                  onQuote: (ref) {
                                    Navigator.pop(context);
                                    _insertReference(ref);
                                  },
                                ),
                            ],
                          );
                        }),
                  ],
                );
              },
            ),
          ),
        );
      },
    );
  }

  /// The pane (`machine/pane`) whose message box shows though Settings hides it, until what was put there is sent.
  String? _boxFor;

  /// Settings' Hide message bar, where nothing was put in the box.
  bool get _barHidden => widget.client.hideMessageTerminal && (_boxFor == null || _boxFor != _draftKey);

  /// Brings the shown pane's message box, for something about to be put in it: its chat's, where that's the place to
  /// write, else showing the terminal bar if Settings hides it.
  void _showBox() {
    final client = widget.client, pane = client.selectedPaneId;
    if (_chat || pane == null) return;
    if (client.chatByDefault && client.canChat(client.machine, pane)) return _setChat(true);
    if (client.hideMessageTerminal) setState(() => _boxFor = _draftKey);
  }

  /// Inserts `@ref ` into the message box, preserves the draft, and focuses the composer.
  void _insertReference(String ref) {
    _showBox();
    final current = _message.text;
    final prefix = current.isNotEmpty && !RegExp(r'\s$').hasMatch(current) ? ' ' : '';
    final updated = '$current$prefix@$ref ';
    _message.value = TextEditingValue(
      text: updated,
      selection: TextSelection.collapsed(offset: updated.length),
    );
    if (_draftKey != null) TerminalScreen._drafts[_draftKey!] = updated;
    _messageFocus.requestFocus();
  }

  /// Moves a queued message back into the composer box so the user can edit it.
  void _editQueued(PendingMessage p) {
    final client = widget.client, pane = client.selectedPaneId;
    if (pane == null) return;
    _feed?.discard(p, keepFiles: true);
    _editWithFiles(p.text);
  }

  /// [_editInBox], with the files [text] still waits for attached again.
  void _editWithFiles(String text) {
    final client = widget.client;
    final (said, files) = client.takeBack(client.machine, client.selectedPaneId ?? '', text);
    _editInBox(said);
    for (final f in files) {
      _upload(f, failure: 'Could not attach ${f.name}');
    }
  }

  /// Puts [text] in the message box to edit, after what's already there.
  void _editInBox(String text) {
    final current = _message.text;
    final updated = current.trim().isEmpty ? text : '$current\n$text';
    _message.value = TextEditingValue(
      text: updated,
      selection: TextSelection.collapsed(offset: updated.length),
    );
    if (_draftKey != null) TerminalScreen._drafts[_draftKey!] = updated;
    _messageFocus.requestFocus();
    // It may have kept the focus with its keyboard put away.
    if (Platform.isAndroid) SystemChannels.textInput.invokeMethod<void>('TextInput.show').ignore();
  }

  /// [text] with the files still to be uploaded by their names.
  static String _asRead(String text) => [text, ...Outbox.refsIn(text)]
      .reduce((said, ref) => said.replaceFirst(ref, ref.split('/').last));

  /// Collapsible Material 3 tonal card showing queued messages directly above the composer.
  Widget _queuedTray(AgentModel agent, String paneId) {
    final feed = _feed;
    if (feed == null) return const SizedBox.shrink();
    final queued = feed.pending.where((p) => p.queued).toList();
    if (queued.isEmpty) {
      if (_queuedExpandedFor == _draftKey) _queuedExpandedFor = null;
      return const SizedBox.shrink();
    }
    final expanded = _queuedExpandedFor != null && _queuedExpandedFor == _draftKey;
    final label = queued.length == 1 ? context.l10n.commonQueued : '${context.l10n.commonQueued} · ${queued.length}';
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final client = widget.client;
    final disabled = !client.connected || agent.status == 'blocked';
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 4, 8, 2),
      child: Material(
        color: scheme.surfaceContainer,
        borderRadius: BorderRadius.circular(16),
        clipBehavior: Clip.antiAlias,
        child: AnimatedSize(
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOutCubic,
          alignment: Alignment.topCenter,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              InkWell(
                onTap: () => setState(() {
                  _modelsFor = null;
                  _tasksFor = null;
                  _queuedExpandedFor = expanded ? null : _draftKey;
                }),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 10, 12, 10),
                  child: Row(
                    children: [
                      Icon(Icons.schedule, size: 18, color: scheme.onSurfaceVariant),
                      const SizedBox(width: 12),
                      Expanded(
                        child: expanded
                            ? Text(
                                label,
                                style: theme.textTheme.labelMedium?.copyWith(color: scheme.onSurfaceVariant),
                              )
                            : Column(
                                mainAxisSize: MainAxisSize.min,
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    label,
                                    style: theme.textTheme.labelSmall?.copyWith(color: scheme.onSurfaceVariant),
                                  ),
                                  const SizedBox(height: 1),
                                  Text(
                                    _asRead(queued.first.text),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.textTheme.bodyMedium,
                                  ),
                                ],
                              ),
                      ),
                      const SizedBox(width: 8),
                      AnimatedRotation(
                        turns: expanded ? 0.5 : 0,
                        duration: const Duration(milliseconds: 200),
                        curve: Curves.easeOutCubic,
                        child: Icon(Icons.keyboard_arrow_up_rounded, size: 20, color: scheme.onSurfaceVariant),
                      ),
                    ],
                  ),
                ),
              ),
              if (expanded) ...[
                Divider(height: 1, color: scheme.outlineVariant),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 220),
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (var i = 0; i < queued.length; i++) ...[
                          if (i > 0) ...[
                            const SizedBox(height: 10),
                            Divider(height: 1, color: scheme.outlineVariant),
                            const SizedBox(height: 10),
                          ],
                          Text(_asRead(queued[i].text), style: theme.textTheme.bodyMedium),
                          const SizedBox(height: 10),
                          Wrap(
                            alignment: WrapAlignment.end,
                            spacing: 6,
                            runSpacing: 4,
                            children: [
                              TextButton(
                                style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                                onPressed: () => feed.discard(queued[i]),
                                child: Text(context.l10n.commonDismiss),
                              ),
                              TextButton(
                                style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                                onPressed: () => _editQueued(queued[i]),
                                child: Text(context.l10n.commonEdit),
                              ),
                              FilledButton.tonal(
                                style: FilledButton.styleFrom(visualDensity: VisualDensity.compact),
                                onPressed: disabled
                                    ? null
                                    : () => client.sendPending(client.machine, paneId, queued[i]),
                                child: Text(context.l10n.commonSendNow),
                              ),
                            ],
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  /// A file's hunks as GitHub draws them: each line tinted by whether it was added or removed, its number in
  /// the file on the left (the old file's for a removed line), each `@@` a band; it scrolls sideways as a
  /// whole so the tints stay full width. The numbers aren't selected with the code. When [path] and [onQuote]
  /// are given, tapping a numbered line or its gutter quotes `@path:line` into the composer.
  Widget _diffView(
    List<String> lines,
    TextStyle? mono,
    ColorScheme scheme,
    Color addColor, {
    String? path,
    void Function(String ref)? onQuote,
  }) {
    var old = 0, now = 0;
    final rows = <Widget>[];
    for (final l in lines) {
      String? number;
      Color? tint;
      if (l.startsWith('@@')) {
        final m = RegExp(r'^@@ -(\d+)(?:,\d+)? \+(\d+)').firstMatch(l);
        old = int.tryParse(m?.group(1) ?? '') ?? old;
        now = int.tryParse(m?.group(2) ?? '') ?? now;
        tint = scheme.surfaceContainerHighest;
      } else if (l.startsWith('+')) {
        number = '${now++}';
        tint = addColor.withAlpha(40);
      } else if (l.startsWith('-')) {
        number = '${old++}';
        tint = scheme.error.withAlpha(35);
      } else if (!l.startsWith(r'\')) {
        number = '${now++}';
        old++;
      }
      final quoteRef = (path != null && onQuote != null && number != null) ? '$path:$number' : null;
      final VoidCallback? onLineTap = quoteRef == null ? null : () => onQuote!(quoteRef);
      final gutter = Container(
        width: 44,
        padding: const EdgeInsets.only(right: 8),
        alignment: Alignment.centerRight,
        child: Text(number ?? '', style: mono?.copyWith(color: scheme.outline)),
      );
      final rowContent = Container(
        color: tint,
        padding: const EdgeInsets.only(right: 16),
        child: Row(children: [
          SelectionContainer.disabled(
            child: onLineTap == null
                ? gutter
                : Tooltip(
                    message: context.l10n.terminalQuote('@$quoteRef'),
                    child: InkWell(onTap: onLineTap, child: gutter),
                  ),
          ),
          Text(l,
              style: l.startsWith('@@') || l.startsWith(r'\') ? mono?.copyWith(color: scheme.outline) : mono,
              softWrap: false),
        ]),
      );
      rows.add(
        onLineTap == null
            ? rowContent
            : GestureDetector(
                behavior: HitTestBehavior.translucent,
                onTap: onLineTap,
                child: rowContent,
              ),
      );
    }
    return Container(
      color: scheme.surfaceContainerLow,
      child: LayoutBuilder(
        builder: (context, box) => SelectionArea(
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: ConstrainedBox(
              constraints: BoxConstraints(minWidth: box.maxWidth),
              child: IntrinsicWidth(
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: rows),
              ),
            ),
          ),
        ),
      ),
    );
  }

  void _showUsage(AgentModel? agent, AgentUsage? usage) {
    _messageFocus.unfocus();
    FocusScope.of(context).unfocus();
    showModalBottomSheet(
      context: context,
      // Sized to its content: the default caps a sheet at 9/16 of the screen, which cuts an agent with several
      // limits (Antigravity's Gemini + Claude/GPT tiers) off at its edge, its last card flush against it with no hint there's more.
      isScrollControlled: true,
      useSafeArea: true,
      builder: (context) {
        final theme = Theme.of(context);
        final scheme = theme.colorScheme;
        final title = agent?.name.isNotEmpty == true ? agent!.name : 'Agent';
        final tier = usage?.tierLabel;
        // Primary (Gemini) quotas first; secondary tiers (Claude/GPT sharing
        // the Antigravity plan) after, still visible but out of the headline.
        final limits = [...(usage?.limits ?? [])]
          ..sort((a, b) => (a.isPrimary ? 0 : 1).compareTo(b.isPrimary ? 0 : 1));

        return SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    AgentIcon(
                      name: agent?.name ?? '',
                      emoji: agent == null ? null : widget.client.agentEmoji(widget.client.machine, agent.paneId),
                      size: 20,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(title, style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold)),
                          if ([
                            if (tier != null && tier.isNotEmpty) tier,
                            if (usage?.readAt case final at?)
                              (usage!.failed ? context.l10n.usageLastGood : context.l10n.usageUpdated)(
                                  AgentsHomeScreen.ago(DateTime.fromMillisecondsSinceEpoch(at))),
                          ].join(' · ') case final line when line.isNotEmpty)
                            Text(line, style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                if (limits.isNotEmpty) ...[
                  for (var i = 0; i < limits.length; i++) ...[
                    if (i > 0 && !limits[i].isPrimary && limits[i - 1].isPrimary)
                      Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: Text(
                          context.l10n.usageOtherModels,
                          style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                        ),
                      ),
                    Builder(builder: (context) {
                      final limit = limits[i];
                      final leftPct = ((1.0 - limit.percent) * 100).round();
                      final usedPct = (limit.percent * 100).round();
                      final statusColor = usage!.stale ? scheme.onSurfaceVariant : _quotaColor(context, limit.percent);
                      final elapsed = limit.elapsed;
                      final pace = elapsed == null
                          ? null
                          : limit.percent > elapsed + 0.1
                              ? context.l10n.usageAheadOfPace
                              : limit.percent < elapsed - 0.1
                                  ? context.l10n.usageRoomToSpare
                                  : context.l10n.usageOnPace;
                      final bar = limit.title == null && !limit.expired;
                      return Container(
                        margin: const EdgeInsets.symmetric(vertical: 4),
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                        decoration: BoxDecoration(
                          color: scheme.surfaceContainerLow,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    limit.label,
                                    style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
                                  ),
                                ),
                                Text(
                                  limit.expired ? '—' : limit.title ?? context.l10n.usagePctLeft(leftPct),
                                  style: theme.textTheme.titleSmall?.copyWith(
                                    fontWeight: FontWeight.bold,
                                    color: bar ? statusColor : scheme.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ),
                            if (limit.detail case final detail?)
                              Text(detail, style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
                            if (bar) ...[
                              const SizedBox(height: 8),
                              // The share used, and a tick where the window's time stands: a bar past its tick
                              // is being spent faster than the window.
                              SizedBox(
                                height: 12,
                                child: Stack(
                                  alignment: Alignment.center,
                                  children: [
                                    ClipRRect(
                                      borderRadius: BorderRadius.circular(4),
                                      child: LinearProgressIndicator(
                                        value: limit.percent,
                                        minHeight: 8,
                                        backgroundColor: scheme.surfaceContainerHighest,
                                        valueColor: AlwaysStoppedAnimation<Color>(statusColor),
                                      ),
                                    ),
                                    if (elapsed != null)
                                      Align(
                                        alignment: Alignment(elapsed * 2 - 1, 0),
                                        child: Container(width: 2, color: scheme.onSurface),
                                      ),
                                  ],
                                ),
                              ),
                            ],
                            if (bar || limit.resetsAt != null) ...[
                              const SizedBox(height: 8),
                              Row(
                                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                children: [
                                  if (bar)
                                    Text(
                                      [context.l10n.usageUsed(usedPct), if (pace != null) pace].join(' · '),
                                      style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                                    ),
                                  if (limit.resetsAt != null && limit.resetsAt!.isNotEmpty)
                                    Text(
                                      limit.expired ? context.l10n.usageExpired : context.l10n.usageResets(_formatResetTime(context, limit.resetsAt!)),
                                      style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                                    ),
                                ],
                              ),
                            ],
                          ],
                        ),
                      );
                    }),
                  ],
                ] else
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    child: Text(
                      context.l10n.usageNoLimits,
                      style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
                    ),
                  ),
                ...[
                  if (usage?.resetNote case final note?) note,
                  if (usage case final u?) ...[
                    if ([
                      if (u.todayTokens case final t?) '${_formatTokens(t)} ${context.l10n.usageTokens}',
                      if (u.todayPrompts case final p?) '$p ${context.l10n.usagePrompts}',
                      if (u.todayCost case final c?) '\$${c.toStringAsFixed(2)}',
                    ] case final today when today.isNotEmpty)
                      context.l10n.usageToday(today.join(' · ')),
                    if ([
                      if (u.weekTokens case final t?) '${_formatTokens(t)} ${context.l10n.usageTokens}',
                      if (u.weekPrompts case final p?) '$p ${context.l10n.usagePrompts}',
                      if (u.weekCost case final c?) '\$${c.toStringAsFixed(2)}',
                      if (u.monthCost case final c?) context.l10n.usageMonth('\$${c.toStringAsFixed(2)}'),
                    ] case final week when week.isNotEmpty)
                      context.l10n.usageWeek(week.join(' · ')),
                  ],
                ].map((line) => Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text(line, style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant)),
                    )),
              ],
            ),
          ),
        );
      },
    );
  }

  void _scheduleFindBackground() {
    if (_bgTimer != null) {
      _bgDirty = true;
      return;
    }
    _findBackground();
    _bgTimer = Timer(const Duration(milliseconds: 250), () {
      _bgTimer = null;
      if (_bgDirty && mounted) {
        _bgDirty = false;
        _findBackground();
      }
    });
  }

  /// Takes the background most of the screen's edge cells have as [_background]: the top and bottom rows
  /// and the outer columns, which meet the tab strip and the message bar. What's drawn in the middle (a
  /// diff, a selection) doesn't sway it. The default counts as the theme's.
  void _findBackground() {
    final counts = <int, int>{};
    final buffer = _terminal.buffer;
    final first = buffer.height - buffer.viewHeight;
    // Runs on every frame the pane sends, so it visits only those cells.
    for (var y = first; y < buffer.height; y++) {
      final line = buffer.lines[y];
      final edgeRow = y == first || y == buffer.height - 1;
      final last = line.length - 1;
      for (var x = 0; x <= last; x = edgeRow || x == last ? x + 1 : last) {
        final bg = line.getBackground(x);
        counts[bg] = (counts[bg] ?? 0) + 1;
      }
    }
    if (counts.isEmpty) return;
    final top = counts.entries.reduce((a, b) => b.value > a.value ? b : a).key;
    final background = switch (top & CellColor.typeMask) {
      CellColor.normal => null,
      CellColor.rgb => Color(top & CellColor.valueMask | 0xFF000000),
      _ => (Theme.of(context).brightness == Brightness.dark ? _palette : _lightPalette)[top & CellColor.valueMask],
    };
    if (background != _background) setState(() => _background = background);
  }

  /// Back to the bottom of the terminal's scrollback. Input goes through here, so it also lets go of a
  /// selection, whose hold would hide what the input does.
  void _toLive() {
    if (_controller.selection != null) _controller.clearSelection();
    if (_termScroll.hasClients) _termScroll.jumpTo(_termScroll.position.maxScrollExtent);
  }

  /// To the top of the terminal's scrollback.
  void _toBeginning() {
    if (_controller.selection != null) _controller.clearSelection();
    if (_termScroll.hasClients) _termScroll.jumpTo(0);
  }

  /// Closes a chip's pane, with Undo: in a split only that pane, else (its tab's one terminal) the tab.
  void _closeChip(TabModel tab, PaneModel? pane, bool split) {
    final client = widget.client;
    final m = client.machine;
    if (split && pane != null) {
      closeWithUndo(context, client, context.l10n.homePaneClosed, ['$m/${pane.id}'], () => client.closePane(pane.id, m),
          above: _messageBar);
    } else {
      closeWithUndo(context, client, context.l10n.homeTabClosed, ['$m/${tab.id}'], () => client.closeTab(tab.id, m),
          above: _messageBar);
    }
  }

  /// A chip's menu, from a hold or a right-click ([HoldMenu]): open its pane, rename its tab (and, in an
  /// app tab's split, its pane), move its tab, pin/mute/hibernate/wake its agent, or close it as its × does.
  Future<void> _showTabMenu(Offset at, TabModel tab, PaneModel? pane, bool split, List<TabModel> tabs, int index) async {
    final client = widget.client;
    final scheme = Theme.of(context).colorScheme;
    final l10n = context.l10n;
    final m = client.machine;
    final isAgent = pane != null && client.snapshot?.agentOf(pane.id) != null;
    final hibernated = pane != null && client.hibernatedOf(pane.id, m) != null;
    final pinned = pane != null && client.isPinned(pane.id, m);
    final muted = pane != null && client.isMuted(pane.id, m);
    final picked = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(at.dx, at.dy, at.dx, at.dy),
      items: [
        if (pane == null ? tab.id != client.selectedPane?.tabId : pane.id != client.selectedPaneId)
          PopupMenuItem(
              value: 'open', child: ListTile(leading: const Icon(Icons.tab), title: Text(split ? l10n.terminalOpenPane : l10n.terminalOpenTab))),
        if (split && pane != null && HerdrClientService.isAppTab(tab.id))
          PopupMenuItem(
              value: 'pane', child: ListTile(leading: const Icon(Icons.edit_outlined), title: Text(l10n.terminalRenamePane))),
        PopupMenuItem(
            value: 'tab', child: ListTile(leading: const Icon(Icons.edit_outlined), title: Text(l10n.terminalRenameTab))),
        // The phone's own tabs stay after the app's, in no order to change.
        if (index > 0 && HerdrClientService.isAppTab(tab.id))
          PopupMenuItem(
              value: 'left', child: ListTile(leading: const Icon(Icons.arrow_back), title: Text(l10n.terminalMoveLeft))),
        if (index < tabs.length - 1 && HerdrClientService.isAppTab(tab.id) && HerdrClientService.isAppTab(tabs[index + 1].id))
          PopupMenuItem(
              value: 'right', child: ListTile(leading: const Icon(Icons.arrow_forward), title: Text(l10n.terminalMoveRight))),
        if (isAgent) ...[
          PopupMenuItem(
            value: 'pin',
            child: ListTile(
              leading: Icon(pinned ? Icons.push_pin : Icons.push_pin_outlined),
              title: Text(pinned ? l10n.homeUnpin : l10n.homePin),
            ),
          ),
          PopupMenuItem(
            value: 'mute',
            child: ListTile(
              leading: Icon(muted ? Icons.notifications_outlined : Icons.notifications_off_outlined),
              title: Text(muted ? l10n.homeUnmute : l10n.homeMute),
            ),
          ),
        ],
        if (hibernated)
          PopupMenuItem(
            value: 'wake',
            child: ListTile(
              leading: const Icon(Icons.wb_sunny_outlined),
              title: Text(l10n.hibernateWake),
            ),
          )
        else if (isAgent && client.canHibernate(pane.id, m))
          PopupMenuItem(
            value: 'hibernate',
            child: ListTile(
              leading: const Icon(Icons.bedtime_outlined),
              title: Text(l10n.hibernateAction),
            ),
          ),
        PopupMenuItem(
          value: 'close',
          child: ListTile(
            leading: Icon(Icons.close, color: scheme.error),
            title: Text(split ? l10n.terminalClosePane : l10n.terminalCloseTab, style: TextStyle(color: scheme.error)),
          ),
        ),
      ],
    );
    if (!mounted) return;
    switch (picked) {
      case 'open':
        pane == null ? client.selectTab(tab.id) : client.selectPane(pane.id);
      // Empty goes back to what it was called before: its number, or its terminal's title.
      case 'tab':
        final name = await prompt(context, l10n.terminalRenameTab, l10n.terminalTabName, initial: tab.label, hint: l10n.terminalTabNumber('${tab.number}'));
        if (name != null) await client.renameTab(tab.id, name, on: m);
      case 'pane':
        final name = await prompt(context, l10n.terminalRenamePane, l10n.terminalPaneName,
            initial: pane!.name, hint: pane.terminalTitle.isEmpty ? null : pane.terminalTitle);
        if (name != null) await client.renamePane(pane.id, name, on: m);
      case 'left':
        if (index > 0) client.moveTab(tab.id, tabs[index - 1].id);
      case 'right':
        if (index < tabs.length - 1) client.moveTab(tab.id, tabs[index + 1].id);
      case 'pin':
        if (pane != null) client.setPinned(pane.id, !pinned, m);
      case 'mute':
        if (pane != null) client.setMuted(pane.id, !muted, m);
      case 'wake':
        if (pane != null) client.wakeAgent(pane.id, m);
      case 'hibernate':
        if (pane != null) client.hibernateAgent(pane.id, machine: m);
      case 'close':
        _closeChip(tab, pane, split);
    }
  }

  /// Builds a single [ChatView] for [paneId] on [m] backed by [feed].
  Widget _buildChatView(BuildContext context, String m, String paneId, ChatFeed feed, Color background) {
    final client = widget.client;
    final status = client.snapshot?.agentOf(paneId)?.status;
    return ChatView(
      key: ValueKey('$m/$paneId'),
      feed: feed,
      status: status,
      onStop: client.connected && status == 'working' ? () => client.stopAgent(m, paneId) : null,
      stopping: client.isStopping(m, paneId),
      options: client.chatOptions,
      shells: client.shellsOf(m, paneId),
      offline: (paneId == client.selectedPaneId && _stale) || !client.connected
          ? _ended ?? context.l10n.commonReconnecting
          : null,
      background: background,
      scroller: '$m/$paneId' == _feedKey ? _chatScroller : null,
      onOpenUrl: _openLink,
      onTerminal: () => _setChat(false, visit: true),
      onRetry: (text) => _sendChat(text),
      onSendNow: (p) => client.sendPending(m, paneId, p),
      onEdit: (text, attachments) {
        final agent = client.snapshot?.agentOf(paneId)?.name;
        _editWithFiles([
          if (text.isNotEmpty) text,
          for (final a in attachments)
            if (a.path case final path?) AttachedImage.formatReference(agent, path).trimRight(),
        ].join(' '));
      },
      onCopied: _copied,
      onAnswerQuestion: _busyQuestionId != null ? null : _answerQuestion,
      cachedAttachment: (path) => client.cachedAttachment(m, path),
      loadAttachment: (path) => client.loadAttachment(m, paneId, path),
      onOpenAttachment: _openChatAttachment,
      pictures: ChatPictures(
        cached: (path, of) => client.cachedPicture(m, path, of),
        load: (path, of) => client.loadAttachment(m, paneId, path, of: of),
      ),
      readAloud: client.canSpeak ? (text) => _readAloudButtons(m, paneId, text) : null,
      files: ChatFiles(
        _sentFiles(paneId),
        download: client.downloadDelivery,
        cancel: client.cancelDelivery,
        open: client.openDelivery,
        seen: client.dismissDelivery,
        cached: client.cachedPreview,
        load: client.loadPreview,
        measure: client.measure,
        view: (d, bytes) {
          if (!mounted) return;
          Navigator.of(context).push(MaterialPageRoute(
            fullscreenDialog: true,
            builder: (_) => AttachedImageView(
              file: (name: d.name, bytes: bytes),
              actions: [
                if (Platform.isAndroid)
                  IconButton(
                    tooltip: context.l10n.commonShare,
                    icon: const Icon(Icons.share_outlined),
                    onPressed: () => client.openDelivery(d, share: true),
                  ),
                IconButton(
                  tooltip: context.l10n.commonOpen,
                  icon: const Icon(Icons.open_in_new),
                  onPressed: () => client.openDelivery(d),
                ),
              ],
            ),
          ));
        },
      ),
    );
  }

  bool _canShowNewTabPage(WorkspaceModel? workspace) => widget.client.connected && workspace != null;

  void _leaveNewTabPage({bool animate = true}) {
    setState(() {
      _onNewPage = false;
      _newPageFromPane = null;
    });
    if (_chatPages != null && _chatPages!.hasClients) {
      final (chats, index) = _chatPeers();
      if (index >= 0 && index < chats.length) {
        if (animate) {
          _chatPages!.animateToPage(
            index,
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOutCubic,
          );
        } else {
          _chatPages!.jumpToPage(index);
        }
      }
    }
  }

  Future<void> _startNewFromPage(String workspaceId, Map? agent, String key) async {
    if (_creatingNewTab) return;
    setState(() {
      _creatingNewTab = true;
      _creatingNewTabKey = key;
    });
    final client = widget.client;
    final created = await client.createTab(workspaceId, agent);
    if (!mounted) return;
    if (created != null) {
      client.setLastNew(client.machine, workspaceId, agent);
      setState(() {
        _onNewPage = false;
        _newPageFromPane = null;
        _creatingNewTab = false;
        _creatingNewTabKey = null;
      });
    } else {
      setState(() {
        _creatingNewTab = false;
        _creatingNewTabKey = null;
      });
    }
  }

  Widget _buildNewTabPage(BuildContext context, WorkspaceModel workspace, Color background) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final client = widget.client;
    final m = client.machine;
    final subtitle = client.machines.length > 1
        ? '${workspace.displayName} · ${client.nameOf(m)}'
        : workspace.displayName;
    final agents = client.agentsOn(m);
    final last = client.lastNew?.agent ?? '';
    final lastAgent = agents.where((a) => a['key'] == last).firstOrNull;

    final entries = <({String key, Widget leading, String title, Map? agent, bool lastUsed})>[
      if (lastAgent != null)
        (
          key: 'agent:${lastAgent['key']}',
          leading: AgentIcon(name: '${lastAgent['key']}', size: 24),
          title: '${lastAgent['name']}',
          agent: lastAgent,
          lastUsed: true,
        ),
      (
        key: 'terminal',
        leading: const SizedBox.square(
          dimension: 24,
          child: Center(child: Icon(Icons.terminal, size: 20)),
        ),
        title: context.l10n.commonTerminal,
        agent: null,
        lastUsed: false,
      ),
      for (final a in agents)
        if (a != lastAgent)
          (
            key: 'agent:${a['key']}',
            leading: AgentIcon(name: '${a['key']}', size: 24),
            title: '${a['name']}',
            agent: a,
            lastUsed: false,
          ),
    ];

    return ColoredBox(
      key: ValueKey('new-tab-page:$m/${workspace.id}'),
      color: background,
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(20, 28, 20, 28),
            children: [
              Text(context.l10n.terminalNewTab, style: theme.textTheme.headlineSmall),
              const SizedBox(height: 6),
              Row(
                children: [
                  ProjectIcon(
                    name: workspace.git?.name ?? workspace.displayName,
                    icon: client.spaceIconOf(m, workspace),
                    emoji: client.spaceEmoji(m, workspace.id),
                    cover: client.spaceImage(m, workspace.id) != null,
                    size: 18,
                  ),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 20),
              Material(
                color: scheme.surfaceContainerLow,
                borderRadius: BorderRadius.circular(16),
                clipBehavior: Clip.antiAlias,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (final (idx, entry) in entries.indexed) ...[
                      if (idx > 0)
                        Divider(
                          height: 1,
                          indent: 56,
                          color: scheme.outlineVariant.withValues(alpha: 0.4),
                        ),
                      ListTile(
                        enabled: !_creatingNewTab,
                        leading: entry.leading,
                        title: Text(entry.title),
                        trailing: _creatingNewTabKey == entry.key
                            ? const SizedBox.square(
                                dimension: 18,
                                child: CircularProgressIndicator(strokeWidth: 2),
                              )
                            : entry.lastUsed
                                ? Text(
                                    context.l10n.commonLastUsed,
                                    style: theme.textTheme.labelMedium
                                        ?.copyWith(color: scheme.onSurfaceVariant),
                                  )
                                : null,
                        onTap: () => _startNewFromPage(workspace.id, entry.agent, entry.key),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Pager across the current workspace's chats, using Flutter's standard [PageView] physics.
  Widget _buildChatPager(BuildContext context, Color background, WorkspaceModel? workspace) {
    final client = widget.client, pane = client.selectedPane;
    final (chats, index) = _chatPeers();
    if (pane == null || chats.isEmpty || index < 0) {
      return _buildChatView(context, client.machine, pane!.id, _feed!, background);
    }
    if (_chatPages == null) _syncChatPages();
    final canCreate = _canShowNewTabPage(workspace);
    final totalPages = chats.length + (canCreate ? 1 : 0);
    _chatPageCount = totalPages;
    return PageView.builder(
      key: ValueKey('chat-pages:$_chatPagesScope'),
      controller: _chatPages,
      itemCount: totalPages,
      onPageChanged: (i) {
        final (peers, _) = _chatPeers();
        if (canCreate && i == peers.length) {
          setState(() {
            _onNewPage = true;
            _newPageFromPane = client.selectedPaneId;
            _modelsFor = null;
          });
          _messageFocus.unfocus();
        } else if (i >= 0 && i < peers.length) {
          if (_onNewPage) {
            setState(() {
              _onNewPage = false;
              _newPageFromPane = null;
            });
          }
          if (peers[i] != client.selectedPaneId) {
            client.selectPane(peers[i]);
          }
        }
      },
      itemBuilder: (context, i) {
        if (canCreate && i == chats.length) {
          return _buildNewTabPage(context, workspace!, background);
        }
        final paneId = chats[i], m = client.machine, key = '$m/$paneId';
        final feed = _chatFeeds.putIfAbsent(key, () => client.chatFeed(m, paneId));
        return _ChatPageSlot(
          key: ValueKey(key),
          onMount: () => _mountedChatCounts[key] = (_mountedChatCounts[key] ?? 0) + 1,
          onUnmount: () {
            final next = (_mountedChatCounts[key] ?? 1) - 1;
            if (next <= 0) {
              _mountedChatCounts.remove(key);
              if (key != _feedKey) _chatFeeds.remove(key)?.dispose();
            } else {
              _mountedChatCounts[key] = next;
            }
          },
          child: _buildChatView(context, m, paneId, feed, background),
        );
      },
    );
  }

  /// Keeps [_chatPages] aligned with the active workspace and selected chat.
  void _syncChatPages() {
    if (!_chat || _feed == null) {
      _onNewPage = false;
      _newPageFromPane = null;
      return;
    }
    final pane = widget.client.selectedPane;
    final (chats, index) = _chatPeers();
    if (pane == null || chats.isEmpty || index < 0) return;
    final scope = '${widget.client.machine}/${pane.workspaceId}';
    final workspace = widget.client.snapshot?.workspaces.where((w) => w.id == pane.workspaceId).firstOrNull;
    final canCreate = _canShowNewTabPage(workspace);
    if (_onNewPage && (!canCreate || _chatPagesScope != scope || pane.id != _newPageFromPane)) {
      _onNewPage = false;
      _newPageFromPane = null;
    }
    final target = _onNewPage ? chats.length : index;
    if (_chatPages == null || _chatPagesScope != scope || (!_chatPages!.hasClients && _chatPages!.initialPage != target)) {
      if (_chatPages case final old?) {
        if (old.hasClients) {
          _retiredChatPages.add(old);
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (_retiredChatPages.remove(old)) old.dispose();
          });
        } else {
          old.dispose();
        }
      }
      _chatPages = PageController(initialPage: target);
      _chatPagesScope = scope;
      _chatPageCount = 0;
    } else if (_chatPages!.hasClients && _chatPages!.page?.round() != target) {
      if (target < _chatPageCount) {
        _chatPages!.jumpToPage(target);
      } else {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          final (c, i) = _chatPeers();
          final t = _onNewPage ? c.length : i;
          if (_chatPages != null && _chatPages!.hasClients && t >= 0 && t < _chatPageCount && _chatPages!.page?.round() != t) {
            _chatPages!.jumpToPage(t);
          }
        });
      }
    }
  }

  /// The chat pane IDs across the current workspace's tabs, and the selected pane's index in them.
  (List<String>, int) _chatPeers() {
    final client = widget.client, tabs = _tabs()?.$1, panes = client.snapshot?.panes;
    if (tabs == null || panes == null) return (const [], -1);
    final chats = [
      for (final t in tabs)
        for (final p in panes)
          if (p.tabId == t.id && client.isChat(client.machine, p.id)) p.id,
    ];
    return (chats, chats.indexOf(client.selectedPaneId ?? ''));
  }

  /// The workspace's tabs, and the current one's index in them.
  (List<TabModel>, int)? _tabs() {
    final snapshot = widget.client.snapshot;
    final pane = widget.client.selectedPane;
    if (pane == null) return null;
    final tabs = snapshot!.tabs.where((t) => t.workspaceId == pane.workspaceId).toList();
    return (tabs, tabs.indexWhere((t) => t.id == pane.tabId));
  }

  /// Says it was copied, where the system doesn't itself.
  void _copied() {
    if (widget.client.systemShowsCopies) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(context.l10n.commonCopied)));
  }

  void _copySelection() {
    // herdr repaints every cell, blanks included, so each row ends in spaces up to the terminal's width.
    // Real soft wraps (isWrapped) join straight onto the next row with nothing between them; otherwise,
    // agents wrap their own text into rows, continued indented, so a row is joined to the next with a
    // space when that one is indented, isn't a list item, and its first word wouldn't have fit on this row.
    final selection = _controller.selection!.normalized;
    final lines = _terminal.buffer.lines;
    final text = StringBuffer();
    var joined = false;
    for (final segment in selection.toSegments()) {
      final row = segment.line;
      if (row < 0 || row >= lines.length) continue;
      final last = row == selection.end.y || row + 1 >= lines.length;
      final nextWrapped = !last && lines[row + 1].isWrapped;
      final part = lines[row].getText(segment.start, segment.end);
      text.write(joined ? part.trimLeft() : (nextWrapped ? part : part.trimRight()));
      if (last) break;
      if (nextWrapped) {
        joined = false;
        continue;
      }
      final line = lines[row].getText().trimRight();
      final next = RegExp(r'^( +)(?![-*•] |\d+[.)] )(\S+)').firstMatch(lines[row + 1].getText());
      joined = line.trim().isNotEmpty &&
          next != null &&
          next[1]!.length >= line.length - line.trimLeft().length &&
          line.length + 1 + next[2]!.length >= _terminal.viewWidth;
      text.write(joined ? ' ' : '\n');
    }
    Clipboard.setData(ClipboardData(text: text.toString()));
    _controller.clearSelection();
    _copied();
  }

  /// Where a selection handle points, in the terminal's box: under the selection's first cell, or after its
  /// last ([begin] false).
  Offset? _handleAt(bool begin) {
    final selection = _controller.selection?.normalized;
    final render = _view.currentState?.renderTerminal;
    if (selection == null || render == null || !render.hasSize) return null;
    final at = render.getOffset(begin ? selection.begin : selection.end);
    return Offset(at.dx + (widget.embedded ? 4 : 0), at.dy + render.lineHeight);
  }

  /// Moves the selection's first cell, or its last, to under the finger dragging its handle at [global].
  void _dragHandle(bool begin, Offset global) {
    final selection = _controller.selection?.normalized;
    final render = _view.currentState?.renderTerminal;
    if (selection == null || render == null) return;
    // The finger holds the handle's drop, beside and below the point it moves; that point is the line's bottom.
    final cell = render.getCellOffset(render.globalToLocal(global) + Offset(begin ? 10 : -10, -10 - render.lineHeight / 2));
    final buffer = _terminal.buffer;
    _controller.setSelection(buffer.createAnchorFromOffset(begin ? selection.end : selection.begin),
        buffer.createAnchorFromOffset(cell));
  }

  /// Where the Copy button sits: just above the selection, or below it when that's off the top.
  double? _copyTop() {
    final selection = _controller.selection?.normalized;
    final render = _view.currentState?.renderTerminal;
    if (selection == null || render == null || !render.hasSize) return null;
    final above = render.getOffset(selection.begin).dy - 48;
    return above >= 0 ? above : render.getOffset(selection.end).dy + render.lineHeight + 8;
  }

  /// Right/middle mouse buttons never start pinch-zoom or history scrolling: they are
  /// for selection and the context menu. Up/cancel still clears the tracked pointer.
  bool _isMouseSecondary(PointerEvent e) =>
      e.kind == PointerDeviceKind.mouse &&
      e is! PointerUpEvent &&
      e is! PointerCancelEvent &&
      (e.buttons & (kSecondaryMouseButton | kMiddleMouseButton)) != 0;

  /// Desktop context menu: copy the selection, paste the clipboard, select all.
  /// Right-click never clears the selection, unlike a left tap.
  Future<void> _showTerminalMenu(TapDownDetails details) async {
    final hasSelection = _controller.selection != null;
    final clipboard = await Clipboard.getData(Clipboard.kTextPlain);
    final canPaste = (clipboard?.text?.isNotEmpty ?? false) && _ptyChannel != null && widget.client.connected;
    if (!mounted) return;
    final at = details.globalPosition;
    final l10n = context.l10n;
    final picked = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(at.dx, at.dy, at.dx, at.dy),
      items: [
        if (hasSelection)
          PopupMenuItem(value: 'copy', child: ListTile(leading: const Icon(Icons.content_copy), title: Text(l10n.commonCopy))),
        if (canPaste)
          PopupMenuItem(
              value: 'paste', child: ListTile(leading: const Icon(Icons.content_paste), title: Text(l10n.commonPaste))),
        PopupMenuItem(
            value: 'selectAll', child: ListTile(leading: const Icon(Icons.select_all), title: Text(l10n.commonSelectAll))),
        if (hasSelection)
          PopupMenuItem(
              value: 'clear', child: ListTile(leading: const Icon(Icons.clear), title: Text(l10n.commonClearSelection))),
      ],
    );
    switch (picked) {
      case 'copy':
        _copySelection();
      case 'paste':
        _pasteFromClipboard(clipboard?.text);
      case 'selectAll':
        _selectAll();
      case 'clear':
        _controller.clearSelection();
    }
  }

  /// Pastes clipboard text, bracketed when the program asked for it (like the message box); Enter is
  /// left to the user.
  void _pasteFromClipboard(String? text) {
    if (text == null || text.isEmpty) return;
    if (_controller.selection != null) _controller.clearSelection(); // as xterm's own paste does
    _send(_terminal.bracketedPasteMode ? '\x1b[200~$text\x1b[201~' : text);
  }

  /// Selects the visible screen, like xterm's own Select-all action.
  void _selectAll() {
    final buffer = _terminal.buffer;
    final top = buffer.height - _terminal.viewHeight;
    _controller.setSelection(
      buffer.createAnchor(0, top < 0 ? 0 : top),
      buffer.createAnchor(_terminal.viewWidth, buffer.height - 1),
    );
    setState(() {});
  }

  void _trackPointer(PointerEvent e) {
    if (_isMouseSecondary(e)) return;
    if (e is PointerUpEvent || e is PointerCancelEvent) {
      _pointers.remove(e.pointer);
    } else {
      _pointers[e.pointer] = e.position;
    }
    if (e is PointerDownEvent && _pointers.length == 1) {
      _downAt = e.position;
      _downTime = e.timeStamp;
      _dragging = false;
      _pinched = false;
      _tapSelected = _controller.selection != null;
      _downPointer = e.pointer;
    }
    if (e.kind == PointerDeviceKind.touch) _gateKeyboard(e);
    // A press that has made a selection by the time it lifts was a long-press, not a tap.
    if (e is PointerUpEvent &&
        e.pointer == _downPointer &&
        _controller.selection == null &&
        _pointers.isEmpty &&
        !_dragging &&
        !_pinched &&
        e.timeStamp - _downTime < kLongPressTimeout &&
        (e.position - _downAt).distance < kTouchSlop) {
      return _onTap(e);
    }
    if (e is PointerMoveEvent && _pointers.length == 1 && !_pinched) return _scroll(e);
    if (_pointers.length != 2) {
      _twoDistance = null;
      return;
    }
    _pinched = true; // the rest of the gesture never scrolls
    final p = _pointers.values.toList();
    final distance = (p[0] - p[1]).distance;
    if (_twoDistance == null) {
      _twoDistance = distance;
      _pinchFont = widget.client.fontSize;
      _pinching = false;
      return;
    }
    if (!_pinching && (distance - _twoDistance!).abs() > kPanSlop && widget.client.pinchZoom) _pinching = true;
    if (_pinching) widget.client.setFontSize((_pinchFont * distance / _twoDistance!).roundToDouble());
  }

  /// The soft keyboard never opens on a tap: typing is what the control keys are for, and opening it
  /// would shrink the pane and make herdr redraw it under the tap. It opens only from the keyboard button
  /// beside the keys. xterm would still open it on tap-down, before it knows a long-press or a scroll, so
  /// this holds it off by `canRequestFocus` on the terminal's focus node, and never puts it back: only the
  /// keyboard button does. A keyboard already up stays up.
  void _gateKeyboard(PointerEvent e) {
    if (e is PointerDownEvent && _pointers.length == 1) {
      // Unless its keyboard is up already. Focused with it put away (e.g. by back), xterm would bring it back on
      // tap-down too, so this unfocuses it.
      if (!_termFocus.hasFocus || MediaQuery.viewInsetsOf(context).bottom == 0) _termFocus.canRequestFocus = false;
    }
  }

  /// A tap (or a left click) is a click for the pane's program, which xterm drops unless it asked for the mouse.
  /// On a link it opens it instead: a web address in the browser, a terminal's address (`t7`, `vps/t7`) in
  /// place, a file's path (`lib/main.dart:42`) read-only at its line, or a click after all if it's no file.
  /// A tap that clears a selection does only that. xterm selects a word on a double-tap, which isn't wanted
  /// here, so its second tap clears that once the gesture arena has run (which is after this, at the lift).
  void _onTap(PointerUpEvent e) {
    if (_tapSelected) return;
    scheduleMicrotask(() {
      if (mounted && _controller.selection != null) _controller.clearSelection();
    });
    final render = _view.currentState?.renderTerminal;
    if (render == null) return;
    final cell = render.getCellOffset(render.globalToLocal(e.position));
    final client = widget.client;
    if (_linkAt(cell) ?? _urlAt(cell.x, cell.y) case final url?) {
      client.openUrl(url);
      return;
    }
    // xterm counts rows from the buffer's top; the program, from the screen's.
    final at = CellOffset(cell.x, (cell.y - (_terminal.buffer.height - _terminal.viewHeight)).clamp(0, _terminal.viewHeight - 1));
    final m = client.machine;
    final word = _pathAt(cell.x, cell.y);
    if (word != null && RegExp(r'^([\w.-]+/)?t\d+$').hasMatch(word)) {
      if (client.terminalAt(m, word) case (final on, final pane)) {
        if (on != m) client.switchMachine(on);
        client.selectPane(pane);
        return;
      }
    }
    if (word != null) {
      final [path, ...nums] = word.split(':');
      final line = nums.isEmpty ? null : int.tryParse(nums.first);
      // A word that might be a file: with a folder, an extension of two letters or more, or a line.
      if (path.isNotEmpty && (path.contains('/') || RegExp(r'\.[A-Za-z]\w+$').hasMatch(path) || line != null)) {
        _openFile(m, path, line, at);
        return;
      }
    }
    _click(at);
  }

  void _click(CellOffset at) {
    _terminal.mouseInput(TerminalMouseButton.left, TerminalMouseButtonState.down, at);
    _terminal.mouseInput(TerminalMouseButton.left, TerminalMouseButtonState.up, at);
  }

  /// Opens [path] on [m], from the pane's folder, at [line]; a binary file downloads as a delivery,
  /// else a click at [at] when it's no file.
  Future<void> _openFile(String m, String path, int? line, CellOffset at) async {
    final client = widget.client;
    final file = await client.readFile(m, path, cwd: client.cwdOf(m, client.selectedPaneId ?? ''));
    if (!mounted) return;
    if (file == null) {
      if (line == null && Delivery.isBinaryName(path)) {
        if (await client.downloadIfExists(m, path, paneId: client.selectedPaneId)) return;
      }
      return _click(at);
    }
    Navigator.of(context).push(MaterialPageRoute(
      fullscreenDialog: true,
      builder: (_) => _FileView(path: path, text: file.text, lines: file.lines, line: line),
    ));
  }

  /// Opens a link of the chat's: a web page, or a file by its path, as in the terminal, at the line after it
  /// (`:42` or `#L42`).
  Future<void> _openLink(String link) async {
    final client = widget.client, m = client.machine;
    if (RegExp(r'^https?://', caseSensitive: false).hasMatch(link)) return client.openUrl(link);
    var path = link.replaceFirst(RegExp(r'^file://', caseSensitive: false), '');
    if (path.startsWith('#') || RegExp(r'^[A-Za-z][\w+.-]+:(?!\d)').hasMatch(path)) return; // mailto: and such
    try {
      path = Uri.decodeFull(path);
    } catch (_) {
      // A name with a % of its own.
    }
    final at = RegExp(r'(?:#L?|:)(\d+)[^/]*$').firstMatch(path);
    if (at != null) path = path.substring(0, at.start);
    final file = await client.readFile(m, path, cwd: client.cwdOf(m, client.selectedPaneId ?? ''));
    if (!mounted) return;
    if (file != null) {
      Navigator.of(context).push(MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => _FileView(path: path, text: file.text, lines: file.lines, line: int.tryParse(at?[1] ?? '')),
      ));
      return;
    }
    if (Delivery.isBinaryName(path) && await client.downloadIfExists(m, path, paneId: client.selectedPaneId)) return;
    if (mounted) _attachError(context.l10n.terminalCantOpen(path));
  }

  /// What the agent in [paneId] sent, oldest first; not what was tapped in its terminal.
  List<Delivery> _sentFiles(String paneId) => [
        for (final d in widget.client.deliveriesOf(widget.client.machine, paneId))
          if (d.labelKey.isNotEmpty) d
      ]..sort((a, b) => a.sentAt!.compareTo(b.sentAt!));

  /// The files to offer above the box: over the terminal, those not seen yet; over a chat ([feed]), only those
  /// of them it has no place for. And always one tapped in the terminal, while it downloads.
  List<Delivery> _bannerFiles(String? paneId, ChatFeed? feed) {
    final client = widget.client;
    final all = client.deliveriesOf(client.machine, paneId);
    final sent = feed == null || paneId == null
        ? all
        : switch (feed.state) {
            // A moment, unless it can't connect: then they stay above the box.
            ChatState.loading when client.connected => const <Delivery>[],
            ChatState.loading => all,
            ChatState.unavailable => all,
            _ => placeFiles(client.chatOptions.apply(feed.items), _sentFiles(paneId)).out,
          };
    return [
      for (final d in all)
        if (d.labelKey.isEmpty || (sent.contains(d) && !client.isFileSeen(d))) d
    ];
  }

  /// A file the agent sent: its name and what it is, and a download button (or Install/Open once here).
  Widget _deliveryCard(Delivery d, ColorScheme scheme) {
    final text = Theme.of(context).textTheme;
    return Container(
      color: scheme.surfaceContainerHigh,
      padding: const EdgeInsets.fromLTRB(12, 6, 4, 6),
      child: Row(
        children: [
          Icon(
            d.isApk ? Icons.android : isImageName(d.name) ? Icons.image_outlined : Icons.insert_drive_file_outlined,
            color: scheme.onSurfaceVariant,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(d.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: text.titleSmall),
                if (d.detail.isNotEmpty)
                  Text(d.detail,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
              ],
            ),
          ),
          const SizedBox(width: 8),
          FileActions(
            d,
            download: widget.client.downloadDelivery,
            cancel: widget.client.cancelDelivery,
            open: widget.client.openDelivery,
          ),
          IconButton(
            tooltip: context.l10n.commonDismiss,
            icon: const Icon(Icons.close, size: 20),
            onPressed: () => widget.client.dismissDelivery(d),
          ),
        ],
      ),
    );
  }

  /// The stretch of path characters (with any `:line:col`) the tap at ([col], [row]) is in, if any, joining
  /// wrapped terminal lines: `lib/main.dart:42` out of `Update(lib/main.dart:42)`, or `t7`.
  String? _pathAt(int col, int row) {
    final (token, at) = _tokenAt(col, row) ?? ('', -1);
    for (final m in RegExp(r'[\w.@+/-]+(:\d+)*').allMatches(token)) {
      if (at >= m.start && at < m.end) return m.group(0)!.replaceAll(RegExp(r'\.+$'), '');
    }
    return null;
  }

  /// The web address behind the text at [cell] (OSC 8), as Claude Code's links have, if any.
  String? _linkAt(CellOffset cell) {
    final uri = Uri.tryParse(_terminal.linkAt(cell) ?? '');
    return uri != null && (uri.isScheme('https') || uri.isScheme('http')) && uri.host.isNotEmpty ? '$uri' : null;
  }

  /// The web address under the cell at ([col], [row]), if any, joining wrapped terminal lines.
  String? _urlAt(int col, int row) {
    final (candidate, tapOffset) = _tokenAt(col, row) ?? ('', -1);
    final matches = RegExp(r"https?://[^\s<>'`]+", caseSensitive: false).allMatches(candidate);
    for (final m in matches) {
      if (tapOffset >= m.start && tapOffset < m.end) {
        var url = m.group(0)!.replaceAll(RegExp(r'''[.,;:!?'"]+$'''), '');
        while (url.endsWith(')') || url.endsWith(']')) {
          final openParen = '('.allMatches(url).length;
          final closeParen = ')'.allMatches(url).length;
          if (closeParen > openParen && url.endsWith(')')) {
            url = url.substring(0, url.length - 1);
            continue;
          }
          final openBracket = '['.allMatches(url).length;
          final closeBracket = ']'.allMatches(url).length;
          if (closeBracket > openBracket && url.endsWith(']')) {
            url = url.substring(0, url.length - 1);
            continue;
          }
          break;
        }
        url = url.replaceAll(RegExp(r'''[.,;:!?'"]+$'''), '');
        final uri = Uri.tryParse(url);
        if (uri != null && uri.host.isNotEmpty) {
          return url;
        }
      }
    }
    return null;
  }

  /// The run of non-blanks under the cell at ([col], [row]), and where in it the cell is; null on a blank. A
  /// run that fills its row to the edge goes on in the next, past that one's indent: programs wrap long words
  /// themselves, indented as the rest of their text.
  (String, int)? _tokenAt(int col, int row) {
    final width = _terminal.viewWidth;
    if (row < 0 || row >= _terminal.buffer.lines.length || col < 0 || col >= width) return null;
    final line = _cells(row);
    if (line[col] == ' ') return null;

    var start = col;
    while (start > 0 && line[start - 1] != ' ') start--;
    var end = col + 1;
    while (end < width && line[end] != ' ') end++;
    var token = line.substring(start, end);
    var at = col - start;

    var first = line.substring(0, start).trim().isEmpty;
    for (var r = row - 1; first && r >= 0; r--) {
      final prev = _cells(r);
      if (prev[width - 1] == ' ') break;
      final from = prev.lastIndexOf(' ') + 1;
      token = prev.substring(from) + token;
      at += width - from;
      first = prev.substring(0, from).trim().isEmpty;
    }

    for (var r = row + 1; end == width && r < _terminal.buffer.lines.length; r++) {
      final next = _cells(r);
      final from = width - next.trimLeft().length;
      if (from == width) break;
      end = next.indexOf(' ', from);
      if (end < 0) end = width;
      token += next.substring(from, end);
    }
    return (token, at);
  }

  /// A row as one UTF-16 unit per cell, so that columns index it: blanks are spaces, and what doesn't fit (an
  /// emoji, a wide character's second cell) U+FFFD.
  String _cells(int row) {
    final line = _terminal.buffer.lines[row];
    return String.fromCharCodes([
      for (var i = 0; i < _terminal.viewWidth; i++)
        switch (i < line.length ? line.getCodePoint(i) : 0) {
          0 => i > 0 && i <= line.length && line.getWidth(i - 1) == 2 ? 0xFFFD : 0x20,
          > 0xFFFF => 0xFFFD,
          final c => c,
        }
    ]);
  }

  bool get _keyboardUp => (_termFocus.hasFocus || _messageFocus.hasFocus) && MediaQuery.viewInsetsOf(context).bottom > 0;

  bool get _termKeyboardUp => _termFocus.hasFocus && MediaQuery.viewInsetsOf(context).bottom > 0;

  /// Arms CTRL for the next key, or lets go of it; a double tap locks it. It opens the keyboard into the
  /// terminal, which has the letters it's for, but only once no second tap can come, since the keys move up with it.
  void _tapCtrl() {
    final second = _ctrl && (_ctrlTap?.isActive ?? false); // not once a key has used it
    _ctrlTap?.cancel();
    if (second) {
      setState(() => _ctrl = _ctrlLocked = true);
      if (!_termKeyboardUp) _openKeyboard();
      return;
    }
    setState(() {
      _ctrl = !_ctrl;
      _ctrlLocked = false;
    });
    if (!_ctrl) return;
    _ctrlTap = Timer(kDoubleTapTimeout, () {
      // Not when an arrow has used it already, or the keys are gone.
      if (mounted && _ctrl && !_termKeyboardUp) _openKeyboard();
    });
  }

  /// Opens the soft keyboard into the terminal, from the keyboard button among the control keys, or CTRL.
  void _openKeyboard() {
    _termFocus.canRequestFocus = true;
    _view.currentState?.requestKeyboard();
  }

  /// xterm scrolls a one-finger drag itself: its scrollback, or for a full-screen program that takes the
  /// mouse, wheel ticks, sideways too (Claude Code's wide tables). This only notes that the press became a
  /// drag, so it isn't a tap. A press held still past the long-press timeout is text selection instead, and
  /// so is any mouse drag.
  void _scroll(PointerMoveEvent e) {
    if (e.kind == PointerDeviceKind.mouse || _dragging) return;
    if (e.timeStamp - _downTime >= kLongPressTimeout || (e.position - _downAt).distance < kTouchSlop) return;
    _dragging = true;
  }

  /// Scrolls by [dy] pixels, positive toward older history, for the paging keys: xterm's scrollback, or a
  /// wheel tick per line for a full-screen program that takes the mouse.
  void _scrollBy(double dy) {
    if (_controller.selection != null) _controller.clearSelection(); // it would stay on rows whose text moves
    if (_terminal.isUsingAltBuffer) {
      final at = CellOffset(_terminal.viewWidth ~/ 2, _terminal.viewHeight ~/ 2);
      for (var i = 0; i < (dy / (widget.client.fontSize * 1.1)).abs().round(); i++) {
        _terminal.mouseInput(dy > 0 ? TerminalMouseButton.wheelUp : TerminalMouseButton.wheelDown,
            TerminalMouseButtonState.down, at);
      }
    } else if (_termScroll.hasClients) {
      _termScroll.jumpTo((_termScroll.offset - dy).clamp(0, _termScroll.position.maxScrollExtent));
    }
  }

  /// Parks the box's text as the current pane's draft and brings back [key]'s.
  void _swapDraft(String? key) {
    if (_draftKey != null) TerminalScreen._drafts[_draftKey!] = _message.text;
    TerminalScreen._drafts.removeWhere((_, text) => text.isEmpty);
    _draftKey = key;
    final text = TerminalScreen._drafts[key] ?? '';
    _message.value = TextEditingValue(text: text, selection: TextSelection.collapsed(offset: text.length));
  }

  void _onClientUpdate() {
    if (!mounted) return;
    // Each pane keeps its own draft: park the box's text and bring back the new pane's.
    final paneId = widget.client.selectedPaneId;
    final key = paneId == null ? null : '${widget.client.machine}/$paneId';
    if (key != _draftKey) _swapDraft(key);
    if (key != _visiting) _visiting = null;
    _takeSharedFile();
    // Switched off (e.g. from the notification, or its sheet) or removed: nothing to show, so back to the
    // agents, once, along with whatever is open over it.
    final client = widget.client;
    if ((client.isDisconnected || !client.machines.contains(client.machine)) && !_left && !widget.embedded) {
      _left = true;
      final route = ModalRoute.of(context);
      Navigator.popUntil(context, (r) => r == route);
      Navigator.maybePop(context);
    }
    setState(() {});
    _connectTerminal();
  }

  /// Whether the pane on screen is shown as a chat, over its terminal.
  bool get _chat {
    final pane = widget.client.selectedPaneId;
    final m = widget.client.machine;
    return pane != null && _visiting != '$m/$pane' && widget.client.isChat(m, pane);
  }

  /// Switches the pane on screen between its chat and its terminal; to [visit] the terminal, only until the
  /// pane is left or switched back. With [keepKeyboard], a keyboard that is up stays up across the swap.
  void _setChat(bool on, {bool visit = false, bool keepKeyboard = false}) {
    final pane = widget.client.selectedPaneId;
    if (pane == null) return;
    if (_controller.selection != null) _controller.clearSelection();
    visit = !on && visit;
    final keyboardUp = keepKeyboard && MediaQuery.viewInsetsOf(context).bottom > 0;
    if (on) {
      // Move focus before the swap, in one frame, so a keyboard that is up stays up.
      if (keyboardUp) {
        _messageFocus.requestFocus();
      } else {
        _termFocus.unfocus();
      }
      // A CTRL armed for the terminal's next key isn't for later.
      _ctrl = _ctrlLocked = false;
    } else if (keyboardUp && _barHidden) {
      // Lift the chat wrapper's focus exclusion before requesting focus so the hand-off completes
      // before the message TextField unmounts on the rebuild.
      _termFocusGate.descendantsAreFocusable = true;
      // The gate relocks in the same block (see [_gateKeyboard]): split these apart and a stray focus
      // could summon the keyboard uninvited.
      _termFocus.canRequestFocus = true;
      _view.currentState?.requestKeyboard();
      _termFocus.canRequestFocus = false;
    } else if (keyboardUp) {
      _messageFocus.requestFocus();
    }
    _visiting = visit ? '${widget.client.machine}/$pane' : null;
    if (visit) {
      setState(() {});
      _connectTerminal();
    } else {
      widget.client.setChat(widget.client.machine, pane, on);
    }
  }

  /// The pane (`machine/pane`) whose models show above the box.
  String? _modelsFor;

  /// The pane (`machine/pane`) whose tasks show above the box.
  String? _tasksFor;

  /// The pane (`machine/pane`) whose queued message tray is expanded.
  String? _queuedExpandedFor;

  /// Shows or hides the models above the box, or opens the agent's own picker when they aren't known here.
  void _toggleModels(AgentModel agent) {
    final config = HarnessModels.configFor(agent.name);
    if (HarnessModels.staticChoices(agent.name).isEmpty && !config.supportsDynamicList) return _openModelPicker(agent);
    setState(() {
      _tasksFor = null;
      _queuedExpandedFor = null;
      _modelsFor = _modelsFor == _draftKey ? null : _draftKey;
    });
  }

  /// Shows or hides the current task checklist above the box.
  void _toggleTasks() {
    setState(() {
      _modelsFor = null;
      _queuedExpandedFor = null;
      _tasksFor = _tasksFor == _draftKey ? null : _draftKey;
    });
  }

  void _openModelPicker(AgentModel agent) {
    setState(() => _modelsFor = null);
    _sendMessage(HarnessModels.configFor(agent.name).pickerCommand);
  }

  /// Uses [choice], another model or null for the one in use, at [level], or at its own effort when that's null.
  Future<void> _applyModel(AgentModel agent, String paneId, ModelChoice? choice, String? level) async {
    setState(() => _modelsFor = null);
    final client = widget.client, feed = _feed;
    if (agent.status == 'blocked') return client.onError?.call(context.l10n.terminalAnswerInTerminal);
    final m = client.machine;
    final ok = choice != null
        ? await client.switchModel(m, paneId, agent.name, choice,
            transcriptModel: feed?.model, effort: level, transcriptEffort: feed?.effort)
        : await client.switchEffort(m, paneId, level!,
            transcriptEffort: feed?.effort, harness: agent.name);
    if (!ok && mounted) _setChat(false, visit: true);
    if (mounted && feed != null && _feed == feed) feed.poll();
  }

  /// [model]'s name alone, where the agent puts its effort in it.
  static String? _withoutEffort(AgentModel agent, String? model) =>
      model == null || HarnessModels.normalize(agent.name) != 'antigravity'
          ? model
          : HarnessModels.splitEffort(model).model;

  /// What shows above the box, if anything: what Claude asks about a switch, the models, or the slash
  /// commands being typed.
  Widget _composerPanel(AgentModel agent, String paneId) {
    final client = widget.client, m = client.machine;
    final height = MediaQuery.sizeOf(context).height - MediaQuery.viewInsetsOf(context).bottom;
    final maxHeight = (height * 0.4).clamp(96.0, 280.0);
    if (client.modelSwitch(m, paneId) case ModelSwitch(:final prompt?, :final answering) when _chat) {
      return ComposerPanel(
        maxHeight: maxHeight,
        child: ModelPromptCard(
          prompt: prompt,
          answering: answering || !client.connected,
          onAnswer: (option) async {
            final error = await client.answerModelPrompt(m, paneId, option);
            if (error != null) client.onError?.call(error);
          },
        ),
      );
    }
    if (_chat && _modelsFor != null && _modelsFor == _draftKey && client.connected) {
      final model = client.activeModelFor(m, paneId, agent.name, _feed?.model);
      final effort = client.activeEffortFor(m, paneId, agent.name, model: model, transcriptEffort: _feed?.effort);
      return TapRegion(
        groupId: _modelsFor,
        onTapOutside: (_) => setState(() => _modelsFor = null),
        child: ComposerPanel(
          // Taller than the others where there's room: the efforts and the button stay under the models.
          maxHeight: math.max(maxHeight, math.min(380.0, (height - 180) * 0.75)),
          child: ModelList(
            key: ValueKey(_modelsFor),
            harness: agent.name,
            current: _withoutEffort(agent, model),
            effort: effort,
            initial: client.cachedModels(m, paneId, agent.name),
            fetch: ({bool force = false}) => client.fetchModels(m, paneId, agent.name, force: force),
            onApply: (choice, level) => _applyModel(agent, paneId, choice, level),
            onTerminal: () => _openModelPicker(agent),
          ),
        ),
      );
    }
    return ValueListenableBuilder<TextEditingValue>(
      valueListenable: _message,
      builder: (context, value, _) {
        final commands = client.connected && value.text.startsWith('/')
            ? HarnessModels.suggest(agent.name, value.text, _contextualItems(_recentCommands, 'recent_commands'),
                discovered: client.commandsOf(m, paneId, agent.name))
            : const <HarnessCommand>[];
        if (commands.isEmpty) return const SizedBox.shrink();
        return ComposerPanel(
          maxHeight: maxHeight,
          child: CommandSuggestions(
            commands: commands,
            onPick: (command) {
              if (command.needsArgument) {
                final text = '${command.command} ';
                _message.value = TextEditingValue(text: text, selection: TextSelection.collapsed(offset: text.length));
              } else if (_sendMessage(command.command)) {
                _message.clear();
              }
            },
          ),
        );
      },
    );
  }

  /// Follows the transcript only while its chat is on screen.
  void _connectChat() {
    final client = widget.client;
    final key = _chat ? '${client.machine}/${client.selectedPaneId}' : null;
    if (key != _feedKey) {
      if (_feedKey != null) {
        if (client.speaking.value == _feedKey) client.stopSpeaking();
        final prev = _chatFeeds[_feedKey];
        prev?.removeListener(_onFeed);
        prev?.stop();
        if ((_mountedChatCounts[_feedKey] ?? 0) == 0) {
          _chatFeeds.remove(_feedKey)?.dispose();
        }
      }
      _feedKey = key;
      if (key != null) {
        final feed = _chatFeeds.putIfAbsent(key, () => client.chatFeed(client.machine, client.selectedPaneId!));
        feed.addListener(_onFeed);
      }
    }
    final state = WidgetsBinding.instance.lifecycleState;
    final seen = state == null || state == AppLifecycleState.resumed || state == AppLifecycleState.inactive;
    client.connected && seen ? _feed?.start() : _feed?.stop();
    _syncChatPages();
  }

  /// A question that shows up or goes changes whether the terminal is needed.
  void _onFeed() {
    if (!mounted) return;
    final hasQ = _hasActiveQuestion();
    if (hasQ != _hadActiveQuestion) {
      setState(() => _hadActiveQuestion = hasQ);
    }
    if (_needsTerminal != (_ptyChannel != null)) _connectTerminal();
  }

  /// Whether the terminal is attached: in its own view, and under a chat only while its agent asks a question,
  /// whose answer is keys typed there, or is starting, when it may end at once with its reason. Otherwise a chat
  /// does without, as attaching gives the terminal this phone's size and streams everything it prints.
  bool get _needsTerminal {
    if (!_chat) return true;
    final client = widget.client;
    return client.isStarting(client.machine, client.selectedPaneId!) ||
        (_currentAgent()?.status == 'blocked' && _hasActiveQuestion());
  }

  /// Slash commands that start a fresh conversation without opening a terminal menu.
  static bool _isNewChatCommand(String text) {
    final t = text.trim();
    return t == '/new' || t == '/clear' || t.startsWith('/new ');
  }

  /// Sends [text] from the chat, where it shows as on its way until the transcript has it.
  Future<void> _sendChat(String text) async {
    final feed = _feed, client = widget.client, pane = client.selectedPaneId;
    if (feed == null || pane == null) return;
    final trimmed = text.trim();
    if (trimmed == '/new' || trimmed == '/clear') {
      feed.startReset();
      final error = await client.sendChat(client.machine, pane, text);
      if (error != null) {
        feed.finishReset();
        client.onError?.call(error);
      } else {
        feed.clearSent();
        feed.poll();
        Future.delayed(const Duration(milliseconds: 500), () {
          if (_feed == feed) feed.poll();
        });
      }
      return;
    }
    if (trimmed.startsWith('/new ')) {
      final prompt = trimmed.substring(4).trim();
      final p = feed.sending(prompt)..byHand = true;
      final error = await client.sendChat(client.machine, pane, text);
      if (error != null) {
        p.text = text; // sending it again starts the new conversation too
        feed.failed(p, error);
        if (_feed != feed) client.onError?.call(error);
      } else {
        feed.clearSent();
        feed.accepted(p);
        feed.poll();
        Future.delayed(const Duration(milliseconds: 500), () {
          if (_feed == feed) feed.poll();
        });
      }
      return;
    }
    final activeQ = client.connected && _currentAgent()?.status == 'blocked'
        ? activeQuestionIn(feed.items)
        : null;
    if (activeQ != null) {
      final p = feed.queue(text);
      _dismissQuestionAndSend(activeQ, p, client.machine, pane);
      return;
    }
    if (_currentAgent()?.status == 'working' ||
        client.modelSwitch(client.machine, pane) != null ||
        feed.pending.any((p) => p.queued)) {
      feed.queue(text);
      return;
    }
    // After those already on their way, so they arrive in order.
    final after = feed.pending.any((p) => p.waiting);
    final p = feed.sending(text);
    if (!after || !client.connected) await client.sendPending(client.machine, pane, p);
  }

  /// Answers [prompt] by pressing its keys in the terminal, only while it's what the agent is asking there: they
  /// would answer anything else too. False when none were pressed, so it can be tried again.
  Future<bool> _answerQuestion(QuestionPrompt prompt, List<QuestionAnswer> answers) async {
    if (_busyQuestionId != null) return false;
    final channel = _ptyChannel, feed = _feed;
    if (channel == null || feed == null) return false;
    setState(() => _busyQuestionId = prompt.command.id);
    try {
      // Attached when the question came up, so it may still be on its way.
      for (var i = 0; i < 100 && mounted && _ptyChannel == channel && !channel.attached.value; i++) {
        await Future.delayed(const Duration(milliseconds: 50));
      }
      bool asking() =>
          mounted &&
          _ptyChannel == channel &&
          channel.attached.value &&
          widget.client.connected &&
          _currentAgent()?.status == 'blocked' &&
          activeQuestionIn(feed.items)?.command.id == prompt.command.id;
      await feed.poll(); // it may have been answered on the computer since the last read
      if (!asking()) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
              content: Text(context.l10n.terminalQuestionNotSent)));
        }
        return false;
      }
      final steps = buildQuestionKeystrokes(feed.format, prompt, answers);
      for (final step in steps) {
        if (!asking()) break;
        channel.sendInput(step.data);
        await Future.delayed(step.delay);
      }
      if (mounted && _feed == feed) {
        feed.poll();
        Future.delayed(const Duration(seconds: 1), () {
          if (mounted && _feed == feed) feed.poll();
        });
      }
      return true;
    } finally {
      if (mounted && _busyQuestionId == prompt.command.id) {
        setState(() => _busyQuestionId = null);
      }
    }
  }

  /// Closes an active structured question prompt with `Esc` so the queued free-text [pending] message can be
  /// delivered cleanly once the agent leaves `blocked`.
  Future<void> _dismissQuestionAndSend(
    QuestionPrompt prompt,
    PendingMessage pending,
    String machine,
    String pane,
  ) async {
    if (_busyQuestionId != null) return;
    setState(() => _busyQuestionId = prompt.command.id);
    try {
      for (var i = 0;
          i < 100 &&
              mounted &&
              widget.client.machine == machine &&
              widget.client.selectedPaneId == pane &&
              _ptyChannel?.attached.value != true;
          i++) {
        await Future.delayed(const Duration(milliseconds: 50));
      }
      final channel = _ptyChannel, feed = _feed;
      bool stillAsking() =>
          mounted &&
          channel != null &&
          _ptyChannel == channel &&
          channel.attached.value &&
          widget.client.connected &&
          widget.client.machine == machine &&
          widget.client.selectedPaneId == pane &&
          _currentAgent()?.status == 'blocked' &&
          activeQuestionIn(feed?.items ?? const [])?.command.id == prompt.command.id;
      await feed?.poll();
      if (!stillAsking()) {
        if (mounted && widget.client.connected && pending.queued) {
          final status = widget.client.snapshotOf(machine)?.agentOf(pane)?.status;
          if (status != 'blocked' && status != 'working') {
            widget.client.sendPending(machine, pane, pending).ignore();
          }
        }
        return;
      }
      channel!.sendInput('\x1b');
      for (var i = 0; i < 7; i++) {
        await Future.delayed(const Duration(milliseconds: 100));
        if (!stillAsking()) break;
        if (widget.client.snapshotOf(machine)?.agentOf(pane)?.status != 'blocked') break;
      }
      if (stillAsking()) {
        channel.sendInput('\x1b');
      }
      for (var i = 0; i < 20; i++) {
        if (widget.client.snapshotOf(machine)?.agentOf(pane)?.status != 'blocked') break;
        await Future.delayed(const Duration(milliseconds: 100));
        if (i == 10 && widget.client.snapshotOf(machine)?.agentOf(pane)?.status == 'blocked') {
          await feed?.poll();
        }
      }
      final status = widget.client.snapshotOf(machine)?.agentOf(pane)?.status;
      if (status != 'blocked') {
        if (mounted && _feed == feed) feed?.poll();
        if (pending.queued && status != 'working' && widget.client.connected) {
          widget.client.sendPending(machine, pane, pending).ignore();
        }
      } else if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(context.l10n.terminalQuestionDismissFailed),
          action: SnackBarAction(
            label: context.l10n.commonTerminal,
            onPressed: () => _setChat(false, visit: true),
          ),
        ));
      }
    } finally {
      if (mounted && _busyQuestionId == prompt.command.id) {
        setState(() => _busyQuestionId = null);
      }
    }
  }

  bool _hasActiveQuestion() => activeQuestionIn(_feed?.items ?? const []) != null;

  /// (Re)attaches when the selected pane or bridge address changes, or the app comes back on screen, and lets go
  /// when it's not needed ([_needsTerminal]).
  void _connectTerminal() {
    _connectChat();
    final client = widget.client;
    final paneId = client.selectedPaneId;
    final pty = _ptyChannel;
    final state = WidgetsBinding.instance.lifecycleState;
    if (paneId == null ||
        client.isDisconnected ||
        (state != null && state != AppLifecycleState.resumed && state != AppLifecycleState.inactive)) {
      // Machine switched, disconnected, or app in background: detach
      pty?.dispose();
      _ptyChannel = null;
      return;
    }
    if (!_needsTerminal) {
      if (pty == null) return;
      pty.dispose();
      _ptyChannel = null;
      _onAttached(); // not stale: just not wanted
      return;
    }
    if (pty != null && pty.paneId == paneId && pty.machine == client.machine) return;
    pty?.dispose();
    // Another pane's screen isn't this one's last frame.
    final shown = '${client.machine}/$paneId';
    if (_shownPane != null && _shownPane != shown) _terminal.write('\x1b[0m\x1b[?1049l\x1b[r\x1b[2J\x1b[3J\x1b[H');
    _shownPane = shown;
    if (_controller.selection != null) _controller.clearSelection(); // the old pane's text
    final m = client.machine;
    _ptyChannel = PtyChannel(
      machine: m,
      paneId: paneId,
      terminal: _terminal,
      link: () => client.terminalLinkOf(m),
      address: client.addressOf(m, paneId),
      // A reattach repaints everything: a selection goes with the old text, rather than hold the new.
      onAttach: () {
        if (mounted && _controller.selection != null) _controller.clearSelection();
      },
      onClose: (reason) {
        if (mounted) setState(() => _ended = reason);
      },
    );
    _ptyChannel!.attached.addListener(_onAttached);
    _onAttached();
    _ptyChannel!.connect();
  }

  /// Marks the screen stale once the pane has been off for a second, so an ordinary attach never flashes it.
  void _onAttached() {
    _staleTimer?.cancel();
    if (_ptyChannel?.attached.value ?? true) {
      if ((_stale || _ended != null) && mounted) {
        setState(() {
          _stale = false;
          _ended = null;
        });
      }
      return;
    }
    _staleTimer = Timer(const Duration(seconds: 1), () {
      if (mounted) setState(() => _stale = true);
    });
  }

  @override
  void dispose() {
    final client = widget.client, shown = _feedKey;
    if (client.isWriting == _isWriting) client.isWriting = null;
    // Not while the tree is locked: another chat's buttons may listen.
    scheduleMicrotask(() {
      if (shown != null && client.speaking.value == shown) client.stopSpeaking();
    });
    client.viewing(false);
    _ctrlTap?.cancel();
    _termScroll.dispose();
    _onMessageChanged();
    _message.removeListener(_onMessageChanged);
    _tabScroll.dispose();
    _messageFocus.dispose();
    _termFocus.dispose();
    _termFocusGate.dispose();
    _lifecycle.dispose();
    widget.client.removeListener(_onClientUpdate);
    _controller.dispose();
    _message.dispose();
    HardwareKeyboard.instance.removeHandler(_onHardwareKey);
    _ptyChannel?.dispose();
    for (final feed in _chatFeeds.values) {
      feed.dispose();
    }
    _chatFeeds.clear();
    _mountedChatCounts.clear();
    _chatPages?.dispose();
    for (final c in _retiredChatPages) {
      c.dispose();
    }
    _retiredChatPages.clear();
    _staleTimer?.cancel();
    _bgTimer?.cancel();
    _terminal.removeListener(_scheduleFindBackground);
    super.dispose();
  }

  /// The collapsible task tracker card directly above the message box.
  Widget _taskTray(AgentModel agent) {
    final taskList = _feed?.latestTaskList;
    if (taskList == null || taskList.tasks.isEmpty) {
      if (_tasksFor == _draftKey) _tasksFor = null;
      return const SizedBox.shrink();
    }
    final client = widget.client;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final l10n = context.l10n;
    final expanded = _tasksFor != null && _tasksFor == _draftKey;
    final active = (agent.status == 'working' || agent.status == 'monitoring') && client.connected;
    final current = taskList.tasks.where((t) => t.status == TaskStatus.inProgress).firstOrNull;
    final headerLabel = !expanded && current != null
        ? (current.activeTitle.isNotEmpty ? current.activeTitle : current.title)
        : l10n.composerTasks;
    final doneColor = AgentStatus.done.on(context);
    final hasFailed = taskList.tasks.any((t) => t.status == TaskStatus.failed);
    final countColor = taskList.allDone
        ? doneColor
        : hasFailed
            ? scheme.error
            : scheme.onSurfaceVariant;
    final height = MediaQuery.sizeOf(context).height - MediaQuery.viewInsetsOf(context).bottom;
    final maxHeight = (height * 0.4).clamp(96.0, 280.0);

    return TapRegion(
      groupId: 'tasks:$_draftKey',
      onTapOutside: expanded ? (_) => setState(() => _tasksFor = null) : null,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 4, 8, 2),
        child: Material(
          color: scheme.surfaceContainer,
          borderRadius: BorderRadius.circular(16),
          clipBehavior: Clip.antiAlias,
          child: AnimatedSize(
            duration: const Duration(milliseconds: 200),
            curve: Curves.easeOutCubic,
            alignment: Alignment.bottomCenter,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Tooltip(
                  message: l10n.composerTasks,
                  child: InkWell(
                    canRequestFocus: false,
                    onTap: _toggleTasks,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(14, 10, 12, 10),
                      child: Row(
                        children: [
                          if (!expanded && current != null && active)
                            const SizedBox.square(
                              dimension: 18,
                              child: Center(child: StatusGlyph('working', size: 15)),
                            )
                          else
                            Icon(
                              taskList.allDone ? Icons.task_alt : Icons.checklist,
                              size: 18,
                              color: taskList.allDone
                                  ? doneColor
                                  : hasFailed
                                      ? scheme.error
                                      : scheme.onSurfaceVariant,
                            ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              headerLabel,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: expanded
                                  ? theme.textTheme.titleSmall
                                  : theme.textTheme.labelMedium?.copyWith(color: scheme.onSurface),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            '${taskList.completedCount}/${taskList.tasks.length}',
                            style: theme.textTheme.labelMedium?.copyWith(color: countColor),
                          ),
                          const SizedBox(width: 4),
                          AnimatedRotation(
                            turns: expanded ? 0.5 : 0,
                            duration: const Duration(milliseconds: 200),
                            curve: Curves.easeOutCubic,
                            child: Icon(
                              Icons.keyboard_arrow_up_rounded,
                              size: 20,
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                if (expanded)
                  ConstrainedBox(
                    constraints: BoxConstraints(maxHeight: maxHeight),
                    child: TaskPanel(taskList: taskList, active: active, showHeader: false),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// The top bar's ⋮: view mode (chat/terminal), read replies aloud, and close space.
  Widget _moreMenu({required PaneModel? pane, required WorkspaceModel? workspace, required bool chat}) {
    final client = widget.client, m = client.machine;
    final l10n = context.l10n;
    final error = Theme.of(context).colorScheme.error;
    final canChat = pane != null && client.canChat(m, pane.id);
    final aloud = canChat && client.isReadAloud(m, pane.id);
    PopupMenuItem<VoidCallback> item(IconData icon, String text, VoidCallback run, [Color? color]) => PopupMenuItem(
        value: run,
        child: ListTile(leading: Icon(icon, color: color), title: Text(text, style: TextStyle(color: color))));
    return PopupMenuButton<VoidCallback>(
      tooltip: l10n.commonMore,
      onSelected: (run) => run(),
      itemBuilder: (_) => [
        if (canChat)
          item(
            chat ? Icons.terminal : Icons.forum_outlined,
            chat ? l10n.terminalShowTerminal : l10n.terminalShowAsChat,
            () => _setChat(!chat, keepKeyboard: !client.hideMessageTerminal),
          ),
        if (client.canSpeak && canChat)
          item(
            aloud ? Icons.headphones : Icons.headphones_outlined,
            aloud ? l10n.terminalStopReadingReplies : l10n.terminalReadRepliesAloud,
            () => client.setReadAloud(m, pane.id, !aloud),
          ),
        if (workspace != null)
          item(Icons.close, l10n.terminalCloseSpace, () {
            closeWithUndo(context, client, l10n.wsClosed, ['$m/${workspace.id}'],
                () => client.deleteWorkspace(workspace.id, on: m),
                above: widget.embedded ? _messageBar : null);
            if (!widget.embedded && Navigator.canPop(context)) Navigator.pop(context);
          }, error),
      ],
    );
  }

  /// The shown pane's own agent: none for a shell, even split beside one, since what's picked goes to this pane.
  AgentModel? _currentAgent() {
    final pane = widget.client.selectedPaneId;
    return pane == null ? null : widget.client.snapshot?.agentOf(pane);
  }

  Widget _hibernatedBanner(BuildContext context, String machine, HibernatedAgent h) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final l10n = context.l10n;
    final waking = widget.client.isWaking(h.paneId, machine);
    final when = hibernateAgoText(l10n, h.sleepAt);
    final title = h.title?.isNotEmpty == true ? h.title! : null;
    return Material(
      color: scheme.surfaceContainerHigh,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 6, 8, 6),
        child: Row(
          children: [
            AgentIcon(name: h.agentKey, size: 18),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '${h.agentName} · ${l10n.hibernateAgo(when)}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelMedium?.copyWith(color: scheme.onSurface),
                  ),
                  if (title != null)
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                    ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            waking
                ? const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 12),
                    child: SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
                  )
                : FilledButton.tonalIcon(
                    onPressed: widget.client.connected ? () => widget.client.wakeAgent(h.paneId, machine) : null,
                    icon: const Icon(Icons.wb_sunny_outlined, size: 16),
                    label: Text(l10n.hibernateWake),
                  ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final client = widget.client;
    final scheme = Theme.of(context).colorScheme;
    // A chat's is the theme's: its terminal, off, may have another pane's.
    final background = _chat ? scheme.surface : _background ?? scheme.surface;
    final snapshot = client.snapshot;
    final pane = client.selectedPane;
    final currentAgent = _currentAgent();
    final currentUsage = currentAgent?.usage;
    final workspace = snapshot?.workspaces.where((w) => w.id == pane?.workspaceId).firstOrNull;
    final connecting = client.machines.isNotEmpty && !client.connected && !client.isDisconnected;
    final unavailable = client.errorOf(client.machine) != null && snapshot == null
        ? (Icons.cloud_off, context.l10n.terminalCantReach(client.nameOf(client.machine)), client.errorOf(client.machine)!)
        : null;
    final shownStripKey = _onNewPage ? '__new__' : pane?.tabId;
    if (shownStripKey != _shownTabId) {
      _shownTabId = shownStripKey;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_onNewPage) {
          final tab = _newTabChipKey.currentContext;
          if (tab != null) {
            Scrollable.ensureVisible(tab,
                alignment: 0.5, duration: const Duration(milliseconds: 200), curve: Curves.easeInOut);
          } else if (_tabScroll.hasClients) {
            _tabScroll.animateTo(_tabScroll.position.maxScrollExtent,
                duration: const Duration(milliseconds: 200), curve: Curves.easeInOut);
          }
        } else {
          // The strip builds lazily: a current tab far off its end isn't there to scroll to.
          final tab = _chipKeys[pane?.id]?.currentContext;
          if (tab != null) {
            Scrollable.ensureVisible(tab,
                alignment: 0.5, duration: const Duration(milliseconds: 200), curve: Curves.easeInOut);
          }
        }
      });
    }

    final chat = _chat && unavailable == null;
    final barHidden = _barHidden;

    // An agent just started, until it's there: its terminal may be asking something first. Not where agents
    // open in their terminals, which show that themselves.
    final starting = client.chatByDefault &&
        _ended == null &&
        client.isStarting(client.machine, client.selectedPaneId ?? '') &&
        _visiting != '${client.machine}/${client.selectedPaneId}';

    // Hidden in Settings, the unified terminal bar still comes with the keyboard, and when the agent asks
    // something: a phone has no other way to answer it. The keyboard's button is in the top bar then.
    final showTerminalBar =
        !chat && !starting && (!barHidden || _keyboardUp || currentAgent?.status == 'blocked');

    // A sub-agent in no tab is in no space.
    final title = workspace != null
        ? snapshot?.titleOf(workspace) ?? workspace.displayName
        : [
            if (pane != null) ...[client.agentLabel(client.machine, pane.id), pane.terminalTitle, currentAgent?.name ?? ''],
          ].firstWhere((t) => t.isNotEmpty, orElse: () => context.l10n.commonTerminal);
    final wsTabs = _tabs()?.$1 ?? const <TabModel>[];
    final wsPanes = snapshot == null || workspace == null
        ? const <PaneModel>[]
        : snapshot.panes.where((p) => p.workspaceId == workspace.id).toList();
    final showTabStrip = wsTabs.isNotEmpty || wsPanes.isNotEmpty;
    final machineLabel =
        client.machines.length > 1 && client.machine.isNotEmpty ? client.nameOf(client.machine) : null;
    final gitSpans =
        workspace != null ? gitTailSpans(workspace, false, scheme, l10n: context.l10n) : const <InlineSpan>[];
    final subtitleSpans = <InlineSpan>[
      if (machineLabel != null) TextSpan(text: machineLabel),
      if (machineLabel != null && gitSpans.isNotEmpty) const TextSpan(text: ' · '),
      ...gitSpans,
    ];
    final appBarActions = <Widget>[
      if (pane != null &&
          unavailable == null &&
          barHidden &&
          !chat &&
          !starting &&
          defaultTargetPlatform == TargetPlatform.android)
        if (_keyboardUp)
          IconButton(
            tooltip: context.l10n.terminalHideKeyboard,
            icon: const Icon(Icons.keyboard_hide_outlined),
            onPressed: () {
              _termFocus.unfocus();
              _messageFocus.unfocus();
            },
          )
        else if (!showTerminalBar)
          IconButton(
            tooltip: context.l10n.terminalKeyboard,
            icon: const Icon(Icons.keyboard_outlined),
            onPressed: _openKeyboard,
          ),
      if (workspace?.git case final git? when git.changed > 0)
        Padding(
          padding: const EdgeInsets.only(right: 4),
          child: Tooltip(
            message: context.l10n.terminalChanges,
            child: InkWell(
              onTap: () => _showChanges(workspace!),
              borderRadius: BorderRadius.circular(22),
              child: Container(
                constraints: const BoxConstraints(minHeight: 44),
                alignment: Alignment.center,
                padding: const EdgeInsets.symmetric(horizontal: 2),
                child: Material(
                  color: scheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(16),
                  child: Container(
                    height: 32,
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    alignment: Alignment.center,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.difference_outlined, size: 16, color: scheme.onSurfaceVariant),
                        const SizedBox(width: 4),
                        Text(
                          '${git.changed}',
                          style: Theme.of(context).textTheme.labelMedium?.copyWith(color: scheme.onSurfaceVariant),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      if (pane != null &&
          client.canSpeak &&
          client.canChat(client.machine, pane.id) &&
          client.isReadAloud(client.machine, pane.id))
        IconButton(
          icon: const Icon(Icons.headphones),
          tooltip: context.l10n.terminalStopReadingReplies,
          onPressed: () => client.setReadAloud(client.machine, pane.id, false),
        ),
      if (workspace != null || (pane != null && client.canChat(client.machine, pane.id)))
        _moreMenu(pane: pane, workspace: workspace, chat: chat),
    ];

    final activeFg = ThemeData.estimateBrightnessForColor(background) == scheme.brightness
        ? scheme.onSurface
        : scheme.onInverseSurface;
    return PopScope(
      canPop: !_onNewPage,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _onNewPage) _leaveNewTabPage();
      },
      child: Scaffold(
      appBar: AppBar(
        automaticallyImplyLeading: false,
        leading: !widget.embedded && Navigator.canPop(context) ? const BackButton() : null,
        // Beside the back button; embedded, with none, the usual inset from the agents.
        titleSpacing: widget.embedded ? NavigationToolbar.kMiddleSpacing : 0,
        // The terminal isn't content scrolling under the bar: keep the bar's colour when it scrolls.
        notificationPredicate: (_) => false,
        // A step above the terminal's surface, so the current tab stands out joined to the terminal.
        backgroundColor: scheme.surfaceContainerHigh,
        // The workspace's name and git: tapping it opens Space info.
        title: Align(
          alignment: AlignmentDirectional.centerStart,
          heightFactor: 1,
          child: Tooltip(
            message: context.l10n.spaceInfo,
            child: InkWell(
              onTap: workspace == null ? null : () => _openSpaceInfo(workspace),
              borderRadius: BorderRadius.circular(8),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (workspace != null) ...[
                      ProjectIcon(
                        name: workspace.git?.name ?? title,
                        icon: client.spaceIconOf(client.machine, workspace),
                        emoji: client.spaceEmoji(client.machine, workspace.id),
                        cover: client.spaceImage(client.machine, workspace.id) != null,
                        size: 28,
                      ),
                    const SizedBox(width: 10),
                  ],
                  Flexible(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Flexible(
                              child: Text(
                                title,
                                style: Theme.of(context).textTheme.titleMedium,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            if (!showTabStrip &&
                                client.connected &&
                                currentAgent != null &&
                                AgentStatus.fromString(currentAgent.status) == AgentStatus.working) ...[
                              const SizedBox(width: 6),
                              SizedBox.square(
                                dimension: 12,
                                child: CircularProgressIndicator(
                                  strokeWidth: 1.8,
                                  color: AgentStatus.working.on(context),
                                ),
                              ),
                            ],
                          ],
                        ),
                        // The machine name (when more than one is configured) and its repo, branch and ↑↓.
                        if (subtitleSpans.isNotEmpty)
                          DefaultTextStyle.merge(
                            style: Theme.of(context).textTheme.bodySmall,
                            child: Text.rich(
                              TextSpan(children: subtitleSpans),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(color: scheme.outline),
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
              ),
            ),
          ),
        ),
        actions: appBarActions,
        // The workspace's tabs: top-rounded tabs, the current one filled with the terminal's background so it
        // joins the terminal below, with its ×, and a + after the last. Always shown in Chat as in the terminal
        // while the workspace has tabs.
        bottom: !showTabStrip
            ? connecting
                ? const PreferredSize(
                    preferredSize: Size.fromHeight(2), child: LinearProgressIndicator(minHeight: 2))
                : null
            : PreferredSize(
          preferredSize: const Size.fromHeight(36),
          // While connecting, a thin progress bar over the strip's top edge, taking no room of its own.
          child: Stack(
            children: [
              // A vertical wheel scrolls the strip too (Flutter only takes a horizontal one, or Shift+wheel).
              Listener(
                onPointerSignal: (e) {
                  if (e is! PointerScrollEvent || e.scrollDelta.dx != 0 || !_tabScroll.hasClients) return;
                  GestureBinding.instance.pointerSignalResolver.register(e, (_) {
                    final p = _tabScroll.position;
                    _tabScroll.jumpTo((p.pixels + e.scrollDelta.dy).clamp(p.minScrollExtent, p.maxScrollExtent));
                  });
                },
                child: SizedBox(
                height: 36,
                child: switch (_tabs()) {
                  (final tabs, final i) when i >= 0 =>
                    // Hold and drag a tab: the others slide aside to show where it lands, anywhere along the
                    // strip. [to] counts in the order before the move, so a tab goes in the place of the one
                    // now at its final index.
                    ReorderableListView(
                      scrollDirection: Axis.horizontal,
                      scrollController: _tabScroll,
                      buildDefaultDragHandles: false,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      onReorder: (from, to) {
                        if (to > from) to--;
                        if (to != from) client.moveTab(tabs[from].id, tabs[to].id);
                      },
                      proxyDecorator: (child, _, __) => Material(
                        color: background,
                        elevation: 3,
                        borderRadius: const BorderRadius.vertical(top: Radius.circular(10)),
                        child: child,
                      ),
                      footer: SizedBox(
                        height: 36,
                        child: Center(
                          child: Material(
                            key: _newTabChipKey,
                            color: _onNewPage ? background : Colors.transparent,
                            borderRadius: const BorderRadius.vertical(top: Radius.circular(10)),
                            child: IconButton(
                              tooltip: context.l10n.terminalNewTab,
                              iconSize: 20,
                              padding: EdgeInsets.zero,
                              constraints: const BoxConstraints.tightFor(width: 36, height: 36),
                              icon: Icon(Icons.add, color: _onNewPage ? activeFg : scheme.onSurfaceVariant),
                              onPressed: () {
                                if (!_onNewPage) startNew(context, client, at: (client.machine, tabs[i].workspaceId));
                              },
                            ),
                          ),
                        ),
                      ),
                      children: [
                        for (final (j, t) in tabs.indexed)
                          Builder(
                            key: ValueKey(t.id),
                            builder: (context) {
                              // A tab per terminal (its mod panes have none to show), joined in one outline
                              // when it's split; a tab with no terminal yet is one tab of its name.
                              final panes = snapshot!.panes.where((p) => p.tabId == t.id).toList();
                              final split = panes.length > 1;
                              const top = BorderRadius.vertical(top: Radius.circular(10));
                              Widget chipOf(PaneModel? p) {
                                final agent = p == null ? null : snapshot.agentOf(p.id);
                                // A name a person gave first: its pane's, or its tab's when it's the tab's only one.
                                final summary = p != null && p.name.isNotEmpty
                                    ? p.name
                                    : !split && t.label.isNotEmpty
                                        ? t.label
                                        : p != null && p.terminalTitle.isNotEmpty
                                            ? p.terminalTitle
                                            : agent?.name ?? t.displayName;
                                final current = !_onNewPage && (p == null ? j == i : p.id == client.selectedPaneId);
                                final status = AgentStatus.fromString(p?.agentStatus ?? t.agentStatus);
                                final tabFg = current ? activeFg : scheme.onSurfaceVariant;
                                // Held and lifted, its menu; held and dragged, its tab moves.
                                return HoldMenu(
                                  key: p == null ? null : _chipKeys.putIfAbsent(p.id, GlobalKey.new),
                                  onMenu: (at) => _showTabMenu(at, t, p, split, tabs, j),
                                  child: ReorderableDelayedDragStartListener(
                                    index: j,
                                    enabled: HerdrClientService.isAppTab(t.id),
                                    // The full line on hover (manual: hover still shows, touch doesn't fight the hold menu).
                                    child: Tooltip(
                                      message: summary,
                                      triggerMode: TooltipTriggerMode.manual,
                                      waitDuration: const Duration(milliseconds: 500),
                                      child: Material(
                                        color: current ? background : Colors.transparent,
                                        borderRadius: top,
                                        child: InkWell(
                                          borderRadius: top,
                                          onTap: () {
                                            if (_onNewPage) {
                                              final same = p == null
                                                  ? t.id == client.selectedPane?.tabId
                                                  : p.id == client.selectedPaneId;
                                              if (same) {
                                                _leaveNewTabPage();
                                                return;
                                              }
                                              setState(() {
                                                _onNewPage = false;
                                                _newPageFromPane = null;
                                              });
                                            }
                                            if (p == null) {
                                              client.selectTab(t.id);
                                            } else {
                                              client.selectPane(p.id);
                                            }
                                          },
                                          child: ConstrainedBox(
                                            constraints: const BoxConstraints(maxWidth: 200, minHeight: 36),
                                            child: Padding(
                                              padding: EdgeInsets.only(left: 8, right: current ? 0 : 12),
                                              child: Row(
                                                mainAxisSize: MainAxisSize.min,
                                                children: [
                                                  SizedBox.square(
                                                    dimension: 24,
                                                    child: Stack(
                                                      alignment: Alignment.center,
                                                      children: [
                                                        AgentIcon(
                                                          name: agent?.name ?? '',
                                                          emoji: agent == null
                                                              ? null
                                                              : client.agentEmoji(client.machine, agent.paneId),
                                                          size: 16,
                                                        ),
                                                        // Out of reach, whether it still runs isn't known.
                                                        if (client.connected &&
                                                            (status == AgentStatus.working ||
                                                                status == AgentStatus.monitoring))
                                                          SizedBox.square(
                                                            key: status == AgentStatus.monitoring
                                                                ? const ValueKey('monitoring-ring')
                                                                : null,
                                                            dimension: 24,
                                                            child: CircularProgressIndicator(
                                                                strokeWidth: 2, color: status.on(context)),
                                                          ),
                                                        if (status == AgentStatus.done || status == AgentStatus.blocked)
                                                          Positioned(
                                                            right: 0,
                                                            bottom: 0,
                                                            child: Container(
                                                              width: 9,
                                                              height: 9,
                                                              decoration: BoxDecoration(
                                                                shape: BoxShape.circle,
                                                                color: status.on(context),
                                                                border: Border.all(
                                                                    color: current ? background : scheme.surfaceContainer,
                                                                    width: 1.5),
                                                              ),
                                                            ),
                                                          ),
                                                      ],
                                                    ),
                                                  ),
                                                  const SizedBox(width: 8),
                                                  Flexible(
                                                    child: Text(
                                                      summary,
                                                      maxLines: 1,
                                                      overflow: TextOverflow.ellipsis,
                                                      style: Theme.of(context)
                                                          .textTheme
                                                          .labelLarge
                                                          ?.copyWith(color: tabFg),
                                                    ),
                                                  ),
                                                  if (p != null) ...() {
                                                    final hibernated = client.hibernatedOf(p.id, client.machine) != null;
                                                    final muted = client.isMuted(p.id, client.machine);
                                                    if (!hibernated && !muted) return const <Widget>[];
                                                    return <Widget>[
                                                      const SizedBox(width: 4),
                                                      Icon(
                                                        hibernated
                                                            ? Icons.bedtime_outlined
                                                            : Icons.notifications_off_outlined,
                                                        size: 14,
                                                        color: tabFg.withValues(alpha: 0.75),
                                                      ),
                                                    ];
                                                  }(),
                                                  if (current)
                                                    Tooltip(
                                                      message: split ? context.l10n.terminalClosePane : context.l10n.terminalCloseTab,
                                                      child: InkResponse(
                                                        radius: 16,
                                                        onTap: () => _closeChip(t, p, split),
                                                        child: Padding(
                                                          padding: const EdgeInsets.fromLTRB(8, 7, 8, 7),
                                                          child: Icon(Icons.close, size: 18, color: tabFg),
                                                        ),
                                                      ),
                                                    ),
                                                ],
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                );
                              }

                              return Container(
                                margin: const EdgeInsets.symmetric(horizontal: 2),
                                // Drawn over the tabs, so the outline takes none of their room.
                                foregroundDecoration: split
                                    ? BoxDecoration(
                                        border: Border.all(color: scheme.outlineVariant), borderRadius: top)
                                    : null,
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [for (final p in panes.isEmpty ? [null] : panes) chipOf(p)],
                                ),
                              );
                            },
                          ),
                      ],
                    ),
                  _ => null,
                },
              ),
              ),
              if (connecting) const LinearProgressIndicator(minHeight: 2),
            ],
          ),
        ),
      ),
      body: SafeArea(
        child: Column(
          children: [
            // Why, over what was last seen, which stays to be read.
            if (unavailable == null && !client.connected && !client.isOff(client.machine))
              if (client.errorOf(client.machine) case final why?)
                Material(
                  color: scheme.errorContainer,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 4, 8, 4),
                    child: Row(children: [
                      Expanded(
                        child: Text(
                          '${context.l10n.terminalCantReach(client.nameOf(client.machine))}: $why',
                          maxLines: 3,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onErrorContainer),
                        ),
                      ),
                      TextButton(
                        style: TextButton.styleFrom(foregroundColor: scheme.onErrorContainer),
                        onPressed: () => client.redial(client.machine),
                        child: Text(context.l10n.commonRetry),
                      ),
                    ]),
                  ),
                ),
            if (pane != null && unavailable == null)
              if (client.hibernatedOf(pane.id, client.machine) case final h?)
                _hibernatedBanner(context, client.machine, h),
            Expanded(
              key: const ValueKey('terminal_body'),
              // Connected to its bridge, which can't show it (e.g. a machine it reaches over SSH is down), or
              // herdr couldn't restore the pane, which then has no terminal.
              child: Stack(
                children: [
                  Positioned.fill(
                    child: unavailable != null
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(unavailable.$1, size: 48, color: scheme.onSurfaceVariant),
                            const SizedBox(height: 12),
                            Text(unavailable.$2, style: Theme.of(context).textTheme.titleMedium),
                            const SizedBox(height: 8),
                            SelectableText(unavailable.$3,
                                textAlign: TextAlign.center, style: TextStyle(color: scheme.onSurfaceVariant)),
                            const SizedBox(height: 16),
                            FilledButton.tonal(
                                onPressed: () => client.redial(client.machine), child: Text(context.l10n.commonRetry)),
                          ],
                        ),
                      ),
                    )
                  : Stack(
                      children: [
                        Positioned.fill(
                          child: Listener(
                            onPointerDown: _trackPointer,
                            onPointerMove: _trackPointer,
                            onPointerUp: _trackPointer,
                            onPointerCancel: _trackPointer,
                            // Embedded, a little room from the agents and the screen's edge, in the pane's colour.
                            child: Container(
                                color: background,
                                padding: EdgeInsets.symmetric(horizontal: widget.embedded ? 4 : 0),
                                child: Focus(
                                  focusNode: _termFocusGate,
                                  canRequestFocus: false,
                                  skipTraversal: true,
                                  descendantsAreFocusable: !chat,
                                  descendantsAreTraversable: !chat,
                                  child: ExcludeSemantics(
                                    excluding: chat,
                                    child: TerminalView(
                                      _terminal,
                                      key: _view,
                                      controller: _controller,
                                      scrollController: _termScroll,
                                      onSecondaryTapDown: (details, _) => _showTerminalMenu(details),
                                      backgroundOpacity: 1.0,
                                      // xterm's default colours, on the app's surface.
                                      // Kept while unchanged: xterm compares them by identity, and a new one
                                      // drops its whole glyph cache, so every cell is laid out again.
                                      theme: _termTheme = _termTheme?.foreground == scheme.onSurface &&
                                              _termTheme?.background == scheme.surface
                                          ? _termTheme!
                                          : TerminalScreen.terminalTheme(scheme),
                                      textStyle: _termStyle = _termStyle?.fontSize == client.fontSize
                                          ? _termStyle!
                                          : TerminalStyle(
                                              fontSize: client.fontSize,
                                              fontFamily: 'MesloLGS Nerd Font Mono',
                                              height: 1.1,
                                            ),
                                      focusNode: _termFocus,
                                      // Not on the focus node: xterm's own Focus widgets replace a handler set there.
                                      onKeyEvent: _onTermKeyEvent,
                                      // For a hardware keyboard; on a phone it would open the soft one with every agent.
                                      autofocus: !Platform.isAndroid,
                                      simulateScroll: false,
                                    ),
                                  ),
                                ),
                            ),
                          ),
                        ),
                        if (_copyTop() case final top?)
                          // Copy floats by the selection, like Android's own text toolbar.
                          Positioned(
                            top: top,
                            left: 0,
                            right: 0,
                            child: Center(
                              child: FilledButton.tonalIcon(
                                onPressed: _copySelection,
                                icon: const Icon(Icons.content_copy, size: 18),
                                label: Text(context.l10n.commonCopy),
                              ),
                            ),
                          ),
                        // A text field's handles, to adjust the selection once the long-press has let go.
                        for (final begin in [true, false])
                          if (_handleAt(begin) case final at?)
                            Positioned(
                              left: at.dx - (begin ? 32 : 0),
                              top: at.dy,
                              child: GestureDetector(
                                behavior: HitTestBehavior.opaque,
                                onPanUpdate: (d) => _dragHandle(begin, d.globalPosition),
                                child: SizedBox(
                                  width: 32,
                                  height: 32,
                                  child: Align(
                                    alignment: begin ? Alignment.topRight : Alignment.topLeft,
                                    // A drop whose point touches the text, as Android's.
                                    child: Container(
                                      width: 20,
                                      height: 20,
                                      decoration: BoxDecoration(
                                        color: scheme.primary,
                                        borderRadius: BorderRadius.only(
                                          topLeft: Radius.circular(begin ? 10 : 0),
                                          topRight: Radius.circular(begin ? 0 : 10),
                                          bottomLeft: const Radius.circular(10),
                                          bottomRight: const Radius.circular(10),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                        if (_stale)
                          // The connection dropped: the screen is the pane's last frame until it's back.
                          Positioned.fill(
                            child: IgnorePointer(
                              child: ColoredBox(
                                color: background.withAlpha(128),
                                child: Align(
                                  alignment: const Alignment(0, -0.8),
                                  child: Chip(
                                    avatar: Icon(_ended == null ? Icons.wifi_off : Icons.stop_circle_outlined),
                                    label: Text(_ended ?? context.l10n.commonReconnecting),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        if (_scrolledBack)
                          // Back to live: a small round arrow, centred at the bottom.
                          Positioned(
                            bottom: 12,
                            left: 0,
                            right: 0,
                            child: Center(
                              child: FloatingActionButton.small(
                                tooltip: context.l10n.terminalBackToLive,
                                onPressed: _toLive,
                                child: const Icon(Icons.arrow_downward),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                    if (starting && unavailable == null)
                      Positioned.fill(
                        child: ColoredBox(
                          color: scheme.surface,
                          child: Center(
                            child: Padding(
                              padding: const EdgeInsets.all(32),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  const CircularProgressIndicator(),
                                  const SizedBox(height: 24),
                                  Text(context.l10n.commonStarting, style: Theme.of(context).textTheme.titleMedium),
                                  const SizedBox(height: 8),
                                  Text(
                                    context.l10n.terminalStartingHint,
                                    textAlign: TextAlign.center,
                                    style: TextStyle(color: scheme.onSurfaceVariant),
                                  ),
                                  const SizedBox(height: 16),
                                  TextButton(
                                    onPressed: () => _setChat(false, visit: true),
                                    child: Text(context.l10n.homeOpenTerminal),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    // The conversation covers the terminal, which is attached only when needed ([_needsTerminal]).
                    if (chat && _feed != null)
                      Positioned.fill(
                        child: _buildChatPager(context, background, workspace),
                      ),
                ],
              ),
            ),
            // Files with no place in a chat, above the box until dismissed: the newest, and the others
            // behind "N more".
            if (!_onNewPage)
              ListenableBuilder(
                listenable: Listenable.merge([if (chat) _feed]),
                builder: (context, _) {
                  final files = _bannerFiles(pane?.id, chat ? _feed : null).reversed.toList();
                  return Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (final d in _allFiles ? files : files.take(1)) _deliveryCard(d, scheme),
                      if (files.length > 1)
                        Container(
                          color: scheme.surfaceContainerHigh,
                          alignment: Alignment.centerLeft,
                          padding: const EdgeInsets.only(left: 4),
                          child: TextButton.icon(
                            onPressed: () => setState(() => _allFiles = !_allFiles),
                            icon: Icon(_allFiles ? Icons.expand_less : Icons.expand_more, size: 18),
                            label: Text(_allFiles ? context.l10n.terminalShowFewer : context.l10n.terminalMoreCount(files.length - 1)),
                          ),
                        ),
                    ],
                  );
                },
              ),
            if (chat && !_onNewPage && _feed != null && currentAgent != null && pane != null)
              ColoredBox(
                color: background,
                child: ListenableBuilder(
                  listenable: _feed!,
                  builder: (_, __) => _queuedTray(currentAgent, pane.id),
                ),
              )
            else
              const SizedBox.shrink(),
            if (chat && !_onNewPage && _feed != null && currentAgent != null && pane != null)
              ColoredBox(
                color: background,
                child: ListenableBuilder(
                  listenable: _feed!,
                  builder: (_, __) => _taskTray(currentAgent),
                ),
              ),
            if (currentAgent != null && pane != null && ((chat && !_onNewPage) || showTerminalBar))
              ColoredBox(
                color: background,
                child: ListenableBuilder(
                  listenable: Listenable.merge([_feed]),
                  builder: (_, __) => _composerPanel(currentAgent, pane.id),
                ),
              ),
            // Unified terminal composer: compact 1-row control strip above a single-row message pill.
            if (showTerminalBar)
              CompositedTransformTarget(
                link: _messageBar,
                child: Container(
                  decoration: BoxDecoration(
                    color: background,
                    border: Border(top: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.35))),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(6, 4, 6, 4),
                        child: KeyboardAccessoryBar(
                          ctrl: _ctrl,
                          ctrlLocked: _ctrlLocked,
                          onCtrl: _tapCtrl,
                          compact: _keyboardUp,
                          onKey: _key,
                          onText: _send,
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
                        child: Material(
                          color: scheme.surfaceContainerHigh,
                          borderRadius: BorderRadius.circular(24),
                          clipBehavior: Clip.antiAlias,
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              if (_attached.isNotEmpty)
                                Padding(
                                  padding: const EdgeInsets.fromLTRB(4, 8, 4, 0),
                                  child: AttachmentPreviews(
                                    attachments: _attached,
                                    onOpen: _openAttachment,
                                    onRemove: (a) {
                                      client.dropFile(a.file);
                                      _detach(_draftKey, a);
                                    },
                                  ),
                                ),
                              Row(
                                crossAxisAlignment: CrossAxisAlignment.end,
                                children: [
                                  Expanded(
                                    child: TextField(
                                      controller: _message,
                                      focusNode: _messageFocus,
                                      onTap: client.stopSpeaking, // the keyboard's microphone would hear it
                                      minLines: 1,
                                      maxLines: 5,
                                      textCapitalization: TextCapitalization.sentences,
                                      contentInsertionConfiguration: _contentInsertion,
                                      textInputAction: client.enterBehavior == EnterBehavior.send
                                          ? TextInputAction.send
                                          : TextInputAction.newline,
                                      onSubmitted:
                                          client.enterBehavior == EnterBehavior.send ? (_) => _sendMessage() : null,
                                      decoration: InputDecoration(
                                        hintText: context.l10n.terminalMessageTerminal,
                                        hintMaxLines: 1,
                                        border: InputBorder.none,
                                        isDense: true,
                                        contentPadding: const EdgeInsets.fromLTRB(16, 12, 4, 12),
                                      ),
                                    ),
                                  ),
                                  Padding(
                                    padding: const EdgeInsets.fromLTRB(0, 4, 4, 4),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        IconButton(
                                          style: IconButton.styleFrom(
                                            fixedSize: const Size(36, 36),
                                            padding: EdgeInsets.zero,
                                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                          ),
                                          iconSize: 20,
                                          tooltip: context.l10n.terminalAttachFile,
                                          icon: const Icon(Icons.attach_file),
                                          onPressed: _picking || !client.connected ? null : _attachFile,
                                        ),
                                        const SizedBox(width: 4),
                                        ValueListenableBuilder<TextEditingValue>(
                                          valueListenable: _message,
                                          builder: (context, val, _) {
                                            final empty = val.text.isEmpty && _attached.isEmpty;
                                            return IconButton.filled(
                                              style: IconButton.styleFrom(
                                                fixedSize: const Size(38, 38),
                                                iconSize: 20,
                                                padding: EdgeInsets.zero,
                                                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                                backgroundColor: scheme.primary,
                                                foregroundColor: scheme.onPrimary,
                                              ),
                                              tooltip: empty ? context.l10n.commonEnter : context.l10n.commonSend,
                                              icon: Icon(empty ? Icons.keyboard_return : Icons.arrow_upward_rounded),
                                              onPressed: _attached.any((a) => a.path == null) ? null : _sendMessage,
                                            );
                                          },
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            // The chat always has its box: it's the only way to write there.
            if (chat && !_onNewPage)
              CompositedTransformTarget(
                // The undo snackbar sits above the message bar, as Gmail's sits above its composer.
                link: _messageBar,
                child: Container(
                  color: background,
                  padding: const EdgeInsets.fromLTRB(8, 4, 8, 8),
                  // One box: what's typed, and under it, inside too, a row with everything else.
                  child: Material(
                    color: scheme.surfaceContainerHigh,
                    borderRadius: BorderRadius.circular(24),
                    clipBehavior: Clip.antiAlias,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (_attached.isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.fromLTRB(4, 8, 4, 0),
                            child: AttachmentPreviews(
                              attachments: _attached,
                              onOpen: _openAttachment,
                              onRemove: (a) {
                                client.dropFile(a.file);
                                _detach(_draftKey, a);
                              },
                            ),
                          ),
                        TextField(
                          controller: _message,
                          focusNode: _messageFocus,
                          onTap: client.stopSpeaking, // the keyboard's microphone would hear it
                          minLines: 1,
                          maxLines: 5,
                          textCapitalization: TextCapitalization.sentences,
                          contentInsertionConfiguration: _contentInsertion,
                          textInputAction: client.enterBehavior == EnterBehavior.send
                              ? TextInputAction.send
                              : TextInputAction.newline,
                          onSubmitted: client.enterBehavior == EnterBehavior.send ? (_) => _sendMessage() : null,
                          decoration: InputDecoration(
                            hintText: !client.connected
                                ? context.l10n.terminalSendsLater
                                : (currentAgent?.status == 'blocked'
                                    ? (_hasActiveQuestion() ? context.l10n.terminalAnswerAbove : context.l10n.terminalAnswerInTerminal)
                                    : context.l10n.terminalMessageTo(widget.client.chatAgentName(widget.client.machine, pane?.id ?? ''))),
                            hintMaxLines: 1,
                            border: InputBorder.none,
                            isDense: true,
                            contentPadding: const EdgeInsets.fromLTRB(16, 12, 16, 6),
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.fromLTRB(6, 0, 6, 6),
                          child: Row(
                            children: [
                              Expanded(
                                child: Row(
                                  children: [
                                    if (currentAgent != null && currentUsage != null) ...[
                                      _usageButton(currentAgent, currentUsage),
                                      const SizedBox(width: 4),
                                    ],
                                    if (currentAgent != null && pane != null)
                                      Flexible(
                                        child: () {
                                          Widget chip() {
                                            final activeModel = client.activeModelFor(
                                              client.machine,
                                              pane.id,
                                              currentAgent.name,
                                              _feed?.model,
                                            );
                                            final effort = client.activeEffortFor(
                                              client.machine,
                                              pane.id,
                                              currentAgent.name,
                                              model: activeModel,
                                              transcriptEffort: _feed?.effort,
                                            );
                                            final color = client.connected ? scheme.onSurfaceVariant : scheme.outline;
                                            final switching = client.modelSwitch(client.machine, pane.id) != null;
                                            return TapRegion(
                                              groupId: _draftKey,
                                              child: Tooltip(
                                                message: effort == null ? context.l10n.terminalModel : context.l10n.terminalModelAndEffort,
                                                child: InkWell(
                                                  canRequestFocus: false,
                                                  borderRadius: BorderRadius.circular(16),
                                                  onTap: client.connected && !switching
                                                      ? () => _toggleModels(currentAgent)
                                                      : null,
                                                  child: Padding(
                                                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
                                                    child: Row(
                                                      mainAxisSize: MainAxisSize.min,
                                                      children: [
                                                        Flexible(
                                                          child: Text.rich(
                                                            TextSpan(
                                                              style: Theme.of(context)
                                                                  .textTheme
                                                                  .labelMedium
                                                                  ?.copyWith(color: color),
                                                              children: [
                                                                TextSpan(
                                                                  text: _withoutEffort(currentAgent, activeModel) ?? context.l10n.terminalModel,
                                                                  style: const TextStyle(fontWeight: FontWeight.w600),
                                                                ),
                                                                if (effort != null)
                                                                  TextSpan(
                                                                    text: ' ${HarnessModels.effortLabel(effort)}',
                                                                    style: const TextStyle(fontWeight: FontWeight.normal),
                                                                  ),
                                                              ],
                                                            ),
                                                            maxLines: 1,
                                                            overflow: TextOverflow.ellipsis,
                                                          ),
                                                        ),
                                                        const SizedBox(width: 4),
                                                        if (switching)
                                                          const SizedBox.square(
                                                            dimension: 12,
                                                            child: CircularProgressIndicator(strokeWidth: 2),
                                                          )
                                                        else
                                                          Icon(
                                                            _modelsFor != null && _modelsFor == _draftKey
                                                                ? Icons.keyboard_arrow_down_rounded
                                                                : Icons.keyboard_arrow_up_rounded,
                                                            size: 16,
                                                            color: color,
                                                          ),
                                                      ],
                                                    ),
                                                  ),
                                              ),
                                              ),
                                            );
                                          }

                                          return _feed != null
                                              ? ListenableBuilder(listenable: _feed!, builder: (_, __) => chip())
                                              : chip();
                                        }(),
                                      ),
                                  ],
                                ),
                              ),
                              IconButton(
                                style: IconButton.styleFrom(
                                  fixedSize: const Size(36, 36),
                                  padding: EdgeInsets.zero,
                                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                ),
                                iconSize: 20,
                                tooltip: context.l10n.terminalAttachFile,
                                icon: const Icon(Icons.attach_file),
                                onPressed: _picking || (!client.connected && !chat) ? null : _attachFile,
                              ),
                              const SizedBox(width: 4),
                              ValueListenableBuilder<TextEditingValue>(
                                valueListenable: _message,
                                builder: (context, val, _) {
                                  final files = _attached;
                                  final empty = val.text.isEmpty && files.isEmpty;
                                  final canStop = chat &&
                                      pane != null &&
                                      client.connected &&
                                      currentAgent?.status == 'working';
                                  final stopping = pane != null && client.isStopping(client.machine, pane.id);
                                  if (canStop && empty) {
                                    return IconButton.filled(
                                      style: IconButton.styleFrom(
                                        fixedSize: const Size(40, 40),
                                        iconSize: 22,
                                        padding: EdgeInsets.zero,
                                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                        backgroundColor: scheme.errorContainer,
                                        foregroundColor: scheme.onErrorContainer,
                                      ),
                                      tooltip: stopping ? context.l10n.chatStopping : context.l10n.commonStop,
                                      icon: stopping
                                          ? SizedBox.square(
                                              dimension: 18,
                                              child: CircularProgressIndicator(
                                                strokeWidth: 2,
                                                color: scheme.onErrorContainer,
                                              ),
                                            )
                                          : const Icon(Icons.stop_rounded),
                                      onPressed: stopping ? null : () => client.stopAgent(client.machine, pane.id),
                                    );
                                  }
                                  final blockedByPrompt = client.connected &&
                                      currentAgent?.status == 'blocked' &&
                                      (!_hasActiveQuestion() || _busyQuestionId != null);
                                  final blocked = chat &&
                                      ((val.text.trim().isEmpty && files.isEmpty) || blockedByPrompt);
                                  return IconButton.filled(
                                    style: IconButton.styleFrom(
                                      fixedSize: const Size(40, 40),
                                      iconSize: 22,
                                      padding: EdgeInsets.zero,
                                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                      backgroundColor: scheme.primary,
                                      foregroundColor: scheme.onPrimary,
                                    ),
                                    tooltip: empty && !chat ? context.l10n.commonEnter : context.l10n.commonSend,
                                    icon: Icon(empty && !chat ? Icons.keyboard_return : Icons.arrow_upward_rounded),
                                    onPressed: blocked || (!chat && files.any((a) => a.path == null)) ? null : _sendMessage,
                                  );
                                },
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    ));
  }
}

/// A file a tap found in the terminal, read-only, opened at its [line] (marked) when it has one. Its rows
/// are one height, so that line is scrolled to without laying out the ones before it.
class _FileView extends StatefulWidget {
  const _FileView({required this.path, required this.text, required this.lines, this.line});

  final String path;
  final String text;
  final int lines;
  final int? line;

  @override
  State<_FileView> createState() => _FileViewState();
}

class _FileViewState extends State<_FileView> {
  late final List<String> _rows = (widget.text.endsWith('\n')
          ? widget.text.substring(0, widget.text.length - 1)
          : widget.text)
      .split('\n')
      .map((r) => r.replaceAll('\r', '').replaceAll('\t', '    '))
      .toList();
  ScrollController? _scroll;

  @override
  void dispose() {
    _scroll?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final mono = TextStyle(fontFamily: 'MesloLGS Nerd Font Mono', fontSize: 13, height: 1.4, color: scheme.onSurface);
    final cell = TextPainter(
      text: TextSpan(text: 'M', style: mono),
      textDirection: TextDirection.ltr,
      textScaler: MediaQuery.textScalerOf(context),
    )..layout();
    final height = cell.height;
    // The line a few rows down from the top, so what led to it shows too.
    _scroll ??= ScrollController(initialScrollOffset: math.max(0, ((widget.line ?? 1) - 4) * height));
    final gutter = '${_rows.length}'.length;
    final longest = _rows.fold(0, (n, r) => math.max(n, r.length)).clamp(0, 1000);
    final slash = widget.path.lastIndexOf('/');
    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(widget.path.substring(slash + 1), maxLines: 1, overflow: TextOverflow.ellipsis),
            if (slash > 0)
              Text(widget.path.substring(0, slash),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(color: scheme.outline)),
          ],
        ),
      ),
      body: Column(
        children: [
          Expanded(
            child: LayoutBuilder(
              builder: (context, box) => SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: SizedBox(
                  width: math.max(box.maxWidth, (gutter + 2 + longest) * cell.width + 32),
                  child: SelectionArea(
                    child: ListView.builder(
                      controller: _scroll,
                      itemExtent: height,
                      itemCount: _rows.length,
                      itemBuilder: (context, i) => Container(
                        color: i + 1 == widget.line ? scheme.secondaryContainer : null,
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        child: Row(
                          children: [
                            SelectionContainer.disabled(
                              child: Text('${'${i + 1}'.padLeft(gutter)}  ',
                                  style: mono.copyWith(color: scheme.outline), softWrap: false),
                            ),
                            Expanded(child: Text(_rows[i], style: mono, softWrap: false, overflow: TextOverflow.clip)),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          if (widget.lines > _rows.length)
            Padding(
              padding: const EdgeInsets.all(12),
              child: Text(context.l10n.terminalFirstLines(_rows.length, widget.lines),
                  style: theme.textTheme.bodySmall?.copyWith(color: scheme.outline)),
            ),
        ],
      ),
    );
  }
}

/// Tracks when a [PageView] slot is mounted so its [ChatFeed] is disposed only after leaving the screen.
class _ChatPageSlot extends StatefulWidget {
  const _ChatPageSlot({
    super.key,
    required this.onMount,
    required this.onUnmount,
    required this.child,
  });

  final VoidCallback onMount;
  final VoidCallback onUnmount;
  final Widget child;

  @override
  State<_ChatPageSlot> createState() => _ChatPageSlotState();
}

class _ChatPageSlotState extends State<_ChatPageSlot> {
  @override
  void initState() {
    super.initState();
    widget.onMount();
  }

  @override
  void dispose() {
    widget.onUnmount();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
