import 'dart:io';
import 'package:flutter/material.dart';
import '../../changelog.dart';
import '../../services/herdr_client.dart';

/// Settings' menu: each opens in its place, so it works the same beside the agents on a tablet.
enum _Page {
  appearance('Appearance', 'Theme and accent colour', Icons.palette_outlined),
  notifications('Notifications', 'Alerts when an agent needs you or finishes', Icons.notifications_outlined),
  list('Agent list', 'What swiping an agent does', Icons.swipe_outlined),
  chat('Chat', 'Default view, text size and what it shows', Icons.forum_outlined),
  terminal('Terminal', 'Font size, zoom and volume keys', Icons.terminal),
  message('Message bar', 'Its visibility and the Enter key', Icons.keyboard_outlined);

  const _Page(this.title, this.about, this.icon);
  final String title, about;

  /// The same in assistant mode, which leaves some settings out.
  String get aboutChats => switch (this) {
        list => 'What swiping a chat does',
        chat => 'Text size and what it shows',
        message => 'The Enter key',
        _ => about,
      };
  final IconData icon;
}

class SettingsScreen extends StatefulWidget {
  final HerdrClientService client;
  final VoidCallback? onClose;

  const SettingsScreen({super.key, required this.client, this.onClose});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  bool? _batteryOptimized;
  _Page? _page; // null: the menu
  Future<int>? _savedSize;

  @override
  void initState() {
    super.initState();
    _checkBattery();
  }

  void _checkBattery() {
    if (Platform.isAndroid) {
      widget.client.isIgnoringBatteryOptimizations().then((ignored) {
        if (mounted) setState(() => _batteryOptimized = !ignored);
      });
    }
  }

  /// Accent colours to pick from, besides the system's.
  static const _seeds = [
    Color(0xFF38BDF8), // sky
    Color(0xFF6366F1), // indigo
    Color(0xFFA855F7), // purple
    Color(0xFFEC4899), // pink
    Color(0xFFEF4444), // red
    Color(0xFFF97316), // orange
    Color(0xFFEAB308), // yellow
    Color(0xFF22C55E), // green
    Color(0xFF14B8A6), // teal
    Color(0xFF94A3B8), // slate
  ];

  @override
  Widget build(BuildContext context) {
    final client = widget.client;
    final scheme = Theme.of(context).colorScheme;
    Widget section(String title) => Padding(
          padding: const EdgeInsets.fromLTRB(16, 24, 16, 8),
          child: Text(title, style: Theme.of(context).textTheme.titleSmall?.copyWith(color: scheme.primary)),
        );
    void openChangelog() => Navigator.push(
          context,
          MaterialPageRoute(
            builder: (context) => Scaffold(
              appBar: AppBar(title: const Text("What's new")),
              body: const SingleChildScrollView(
                padding: EdgeInsets.fromLTRB(24, 8, 24, 24),
                child: ChangelogView(changelog),
              ),
            ),
          ),
        );

    List<Widget> page() => switch (_page) {
      null => [
            // First, and nowhere else: Settings is in the same place in both.
            const ListTile(
              leading: Icon(Icons.switch_account_outlined),
              title: Text('Mode'),
              subtitle: Text('Assistant: only your chats, on one computer. Coder: every machine, space and terminal.'),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: SegmentedButton<bool>(
                segments: const [
                  ButtonSegment(value: true, label: Text('Assistant'), icon: Icon(Icons.forum_outlined)),
                  ButtonSegment(value: false, label: Text('Coder'), icon: Icon(Icons.terminal)),
                ],
                selected: {client.assistant},
                onSelectionChanged: (s) {
                  client.setAssistant(s.first);
                  // The first time there's something to set up, on the home screen.
                  if (s.first && client.assistantSetup(client.assistantMachine) == null) {
                    widget.onClose != null ? widget.onClose!() : Navigator.maybePop(context);
                  }
                },
              ),
            ),
            const Divider(),
            for (final p in _Page.values)
              if (!client.assistant || p != _Page.terminal)
              ListTile(
                leading: Icon(p.icon),
                title: Text(client.assistant && p == _Page.list ? 'Chat list' : p.title),
                subtitle: Text(client.assistant ? p.aboutChats : p.about),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => setState(() => _page = p),
              ),
            const Divider(),
            ListTile(
              leading: const Icon(Icons.new_releases_outlined),
              title: const Text("What's new"),
              subtitle: Text('Version ${changelog.first.$1}'),
              onTap: openChangelog,
            ),
          ],
      _Page.appearance => [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: SegmentedButton<Brightness?>(
                segments: const [
                  ButtonSegment(value: null, label: Text('System'), icon: Icon(Icons.brightness_auto_outlined)),
                  ButtonSegment(value: Brightness.light, label: Text('Light'), icon: Icon(Icons.light_mode_outlined)),
                  ButtonSegment(value: Brightness.dark, label: Text('Dark'), icon: Icon(Icons.dark_mode_outlined)),
                ],
                selected: {client.brightness},
                onSelectionChanged: (s) => setState(() => client.setBrightness(s.first)),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  // Material You's accent, the default where there is one.
                  if (client.systemSeed case final color?)
                    IconButton.filled(
                      tooltip: 'System',
                      style: IconButton.styleFrom(backgroundColor: color),
                      icon: Icon(client.pickedSeed == null ? Icons.check : Icons.wallpaper, color: Colors.black),
                      onPressed: () => setState(() => client.setSeed(null)),
                    ),
                  for (final color in _seeds)
                    IconButton.filled(
                      style: IconButton.styleFrom(backgroundColor: color),
                      icon: Icon(Icons.check,
                          color: color == client.seed && client.systemSeed != client.seed
                              ? Colors.black
                              : Colors.transparent),
                      onPressed: () => setState(() => client.setSeed(color)),
                    ),
                ],
              ),
            ),
          ],
      _Page.notifications => [
            SwitchListTile(
              secondary: const Icon(Icons.notifications_outlined),
              title: const Text('Agent alerts'),
              subtitle: const Text(
                  'Alert when an agent on any saved machine needs input or finishes, even in the background.'),
              value: client.alerts,
              onChanged: (v) => setState(() => client.setAlerts(v)),
            ),
            if (client.alerts) ...[
              if (_batteryOptimized == true)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                  child: Card(
                    color: scheme.errorContainer,
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Row(
                        children: [
                          Icon(Icons.battery_alert, color: scheme.onErrorContainer),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Text(
                              'Battery optimization may pause background alerts when asleep.',
                              style: TextStyle(color: scheme.onErrorContainer, fontSize: 13),
                            ),
                          ),
                          TextButton(
                            onPressed: () {
                              client.askBattery();
                              _checkBattery();
                            },
                            child: const Text('Fix'),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              SwitchListTile(
                secondary: const Icon(Icons.error_outline),
                title: const Text('Needs you'),
                subtitle: const Text('Alert when an agent is blocked or waiting for input'),
                value: client.alertBlocked,
                onChanged: (v) => setState(() => client.setAlertBlocked(v)),
              ),
              SwitchListTile(
                secondary: const Icon(Icons.check_circle_outline),
                title: const Text('Finished'),
                subtitle: const Text('Alert when an agent finishes its task'),
                value: client.alertFinished,
                onChanged: (v) => setState(() => client.setAlertFinished(v)),
              ),
              if (Platform.isAndroid)
                ListTile(
                  leading: const Icon(Icons.notifications_active_outlined),
                  title: const Text('System notification settings'),
                  subtitle: const Text('Manage alert sounds, vibration, and channels'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: client.openNotificationSettings,
                ),
              if (Platform.isLinux) ...[
                SwitchListTile(
                  secondary: const Icon(Icons.volume_up_outlined),
                  title: const Text('Sound'),
                  subtitle: const Text('Play an audio alert tone'),
                  value: client.alertSound,
                  onChanged: (v) => setState(() => client.setAlertSound(v)),
                ),
                SwitchListTile(
                  secondary: const Icon(Icons.desktop_windows_outlined),
                  title: const Text('Desktop notifications'),
                  subtitle: const Text('Show desktop notification banners on Linux'),
                  value: client.alertDesktop,
                  onChanged: (v) => setState(() => client.setAlertDesktop(v)),
                ),
              ],
            ],
          ],
      _Page.list => [
            for (final (right, icon, title) in [
              (true, Icons.swipe_right_outlined, 'Swipe right'),
              (false, Icons.swipe_left_outlined, 'Swipe left'),
            ])
              ListTile(
                leading: Icon(icon),
                title: Text(title),
                trailing: DropdownButton<SwipeAction>(
                  value: right ? client.swipeRight : client.swipeLeft,
                  underline: const SizedBox.shrink(),
                  items: [for (final a in SwipeAction.values) DropdownMenuItem(value: a, child: Text(a.label))],
                  onChanged: (a) => setState(() => right ? client.setSwipe(right: a) : client.setSwipe(left: a)),
                ),
              ),
          ],
      _Page.chat => [
            if (!client.assistant) const ListTile(
              leading: Icon(Icons.forum_outlined),
              title: Text('Default view'),
              subtitle: Text('What Claude, Antigravity and OpenCode agents open in. The button in the top bar switches just one. '
                  'Other agents always open in their terminal.'),
            ),
            if (!client.assistant) Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: SegmentedButton<bool>(
                segments: const [
                  ButtonSegment(value: true, label: Text('Chat'), icon: Icon(Icons.forum_outlined)),
                  ButtonSegment(value: false, label: Text('Terminal'), icon: Icon(Icons.terminal)),
                ],
                selected: {client.chatByDefault},
                onSelectionChanged: (s) => setState(() => client.setChatByDefault(s.first)),
              ),
            ),
            section('Text size'),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: SegmentedButton<double>(
                segments: const [
                  ButtonSegment(value: 0.875, label: Text('Small')),
                  ButtonSegment(value: 1, label: Text('Default')),
                  ButtonSegment(value: 1.125, label: Text('Large')),
                ],
                selected: {client.chatOptions.textScale},
                onSelectionChanged: (s) => client.setChatOptions(textScale: s.first),
              ),
            ),
            section('What the chat shows'),
            SwitchListTile(
              secondary: const Icon(Icons.psychology_outlined),
              title: const Text('Thinking'),
              subtitle: const Text("The agent's thoughts, when it shares them"),
              value: client.chatOptions.thinking,
              onChanged: (v) => client.setChatOptions(thinking: v),
            ),
            SwitchListTile(
              secondary: const Icon(Icons.bolt_outlined),
              title: const Text('Background events'),
              subtitle: const Text('Finished background tasks and messages from other agents'),
              value: client.chatOptions.events,
              onChanged: (v) => client.setChatOptions(events: v),
            ),
            SwitchListTile(
              secondary: const Icon(Icons.linear_scale),
              title: const Text('Message marks'),
              subtitle: const Text('One on the right for each message of yours: tap to jump to it, or slide to find one'),
              value: client.chatOptions.rail,
              onChanged: (v) => client.setChatOptions(rail: v),
            ),
            if (!client.assistant) SwitchListTile(
              secondary: const Icon(Icons.terminal),
              title: const Text('Terminal button'),
              subtitle: const Text('Show it beside the message box. When the agent needs you, Answer still opens the terminal.'),
              value: client.chatTerminalButton,
              onChanged: client.setChatTerminalButton,
            ),
            if (client.saved case final saved?) ...[
              section('On this phone'),
              FutureBuilder(
                future: _savedSize ??= saved.size(),
                builder: (context, size) => ListTile(
                  leading: const Icon(Icons.delete_outline),
                  title: const Text('Clear saved chats'),
                  subtitle: Text('The latest part of each chat is kept here, to read without a connection. '
                      '${size.hasData ? 'Now ${(size.data! / 1e6).toStringAsFixed(1)} MB.' : ''}'),
                  onTap: () async {
                    final messenger = ScaffoldMessenger.of(context);
                    final ok = await showDialog<bool>(
                      context: context,
                      builder: (context) => AlertDialog(
                        title: const Text('Clear saved chats?'),
                        content: const Text("Without a connection there'll be nothing to read until each chat is opened again. "
                            'The conversations stay on their computers.'),
                        actions: [
                          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
                          TextButton(
                            style: TextButton.styleFrom(foregroundColor: Theme.of(context).colorScheme.error),
                            onPressed: () => Navigator.pop(context, true),
                            child: const Text('Clear'),
                          ),
                        ],
                      ),
                    );
                    if (ok != true) return;
                    await client.clearSaved();
                    if (!mounted) return;
                    setState(() => _savedSize = null);
                    messenger.showSnackBar(const SnackBar(content: Text('Saved chats cleared')));
                  },
                ),
              ),
            ],
          ],
      _Page.terminal => [
            ListTile(
              leading: const Icon(Icons.format_size),
              title: const Text('Font size'),
              subtitle: client.pinchZoom || (Platform.isAndroid && client.volumeKeys == VolumeKeys.fontSize) || Platform.isLinux
                  ? Text('Or ${[
                      if (Platform.isLinux) 'use Ctrl + / Ctrl -',
                      if (client.pinchZoom) 'pinch the terminal',
                      if (Platform.isAndroid && client.volumeKeys == VolumeKeys.fontSize) 'use the volume keys',
                    ].join(', or ')}')
                  : null,
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    icon: const Icon(Icons.remove),
                    onPressed: client.fontSize > HerdrClientService.minFontSize
                        ? () => setState(() => client.setFontSize(client.fontSize - 1))
                        : null,
                  ),
                  Text('${client.fontSize.round()}', style: Theme.of(context).textTheme.labelLarge),
                  IconButton(
                    icon: const Icon(Icons.add),
                    onPressed: client.fontSize < HerdrClientService.maxFontSize
                        ? () => setState(() => client.setFontSize(client.fontSize + 1))
                        : null,
                  ),
                ],
              ),
            ),
            SwitchListTile(
              secondary: const Icon(Icons.pinch_outlined),
              title: const Text('Pinch to zoom'),
              subtitle: const Text('Pinch the terminal with two fingers to change the font size'),
              value: client.pinchZoom,
              onChanged: (v) => setState(() => client.setPinchZoom(v)),
            ),
            // Only on Android, where the terminal screen takes them ([VolumeKeys]).
            if (Platform.isAndroid) ...[
              const ListTile(
                leading: Icon(Icons.volume_up_outlined),
                title: Text('Volume keys'),
                subtitle: Text('What the volume keys do while the terminal is on screen'),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: SegmentedButton<VolumeKeys>(
                  segments: const [
                    ButtonSegment(value: VolumeKeys.fontSize, label: Text('Font size'), icon: Icon(Icons.text_fields)),
                    ButtonSegment(value: VolumeKeys.arrows, label: Text('↑ / ↓'), icon: Icon(Icons.unfold_more)),
                    ButtonSegment(value: VolumeKeys.volume, label: Text('Volume'), icon: Icon(Icons.volume_up_outlined)),
                  ],
                  selected: {client.volumeKeys},
                  onSelectionChanged: (s) => setState(() => client.setVolumeKeys(s.first)),
                ),
              ),
            ],
          ],
      _Page.message => [
            if (!client.assistant) SwitchListTile(
              secondary: const Icon(Icons.chat_bubble_outline),
              title: const Text('Hide message bar'),
              subtitle: const Text('Hide the message box and control keys under the terminal. The chat keeps its message box.'),
              value: client.hideMessageTerminal,
              onChanged: (v) => setState(() => client.setHideMessageTerminal(v)),
            ),
            const ListTile(
              leading: Icon(Icons.keyboard_return_outlined),
              title: Text('Enter key'),
              subtitle: Text('What Enter does in the message box'),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: SegmentedButton<EnterBehavior>(
                segments: const [
                  ButtonSegment(value: EnterBehavior.newline, label: Text('New line'), icon: Icon(Icons.wrap_text)),
                  ButtonSegment(value: EnterBehavior.send, label: Text('Send'), icon: Icon(Icons.send_outlined)),
                ],
                selected: {client.enterBehavior},
                onSelectionChanged: (s) => setState(() => client.setEnterBehavior(s.first)),
              ),
            ),
          ],
    };

    return ListenableBuilder(
      listenable: client,
      builder: (context, _) => PopScope(
        // Back leaves a page for the menu first.
        canPop: _page == null,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) setState(() => _page = null);
        },
        child: Scaffold(
        appBar: AppBar(
          automaticallyImplyLeading: widget.onClose == null,
          leading: _page != null
              ? BackButton(onPressed: () => setState(() => _page = null))
              : widget.onClose != null
              ? IconButton(
                  icon: const Icon(Icons.close),
                  tooltip: 'Close',
                  onPressed: widget.onClose,
                )
              : null,
          title: Text(_page?.title ?? 'Settings'),
          actions: [
            Padding(
              padding: const EdgeInsets.only(right: 12),
              child: TextButton(
                onPressed: openChangelog,
                child: Text(
                  'v${changelog.first.$1}',
                  style: Theme.of(context).textTheme.labelLarge?.copyWith(color: scheme.onSurfaceVariant),
                ),
              ),
            ),
          ],
        ),
        body: ListView(
          key: ValueKey(_page), // each page starts at its top
          children: [
            ...page(),
            const SizedBox(height: 16),
          ],
        ),
      ),
      ),
    );
  }
}
