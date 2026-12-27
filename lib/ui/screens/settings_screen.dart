import 'dart:io';
import 'package:flutter/material.dart';
import '../../changelog.dart';
import '../../services/herdr_client.dart';

class SettingsScreen extends StatefulWidget {
  final HerdrClientService client;
  final VoidCallback? onClose;

  const SettingsScreen({super.key, required this.client, this.onClose});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  bool? _batteryOptimized;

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

    return ListenableBuilder(
      listenable: client,
      builder: (context, _) => Scaffold(
        appBar: AppBar(
          automaticallyImplyLeading: widget.onClose == null,
          leading: widget.onClose != null
              ? IconButton(
                  icon: const Icon(Icons.close),
                  tooltip: 'Close',
                  onPressed: widget.onClose,
                )
              : null,
          title: const Text('Settings'),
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
          children: [
            section('Appearance'),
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
            const Divider(),
            section('Notifications'),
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
            const Divider(),
            section('Agent list'),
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
            const Divider(),
            section('Claude agents'),
            const ListTile(
              leading: Icon(Icons.forum_outlined),
              title: Text('Default view'),
              subtitle: Text('What an agent opens in. The button in its top bar switches just that one. '
                  'Other agents always open in their terminal.'),
            ),
            Padding(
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
            const Divider(),
            section('Terminal'),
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
            const Divider(),
            section('Message bar'),
            SwitchListTile(
              secondary: const Icon(Icons.chat_bubble_outline),
              title: const Text('Hide message bar'),
              subtitle: const Text('Hide the message box and control keys under the terminal'),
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
            const Divider(),
            ListTile(
              leading: const Icon(Icons.new_releases_outlined),
              title: const Text("What's new"),
              subtitle: Text('Version ${changelog.first.$1}'),
              onTap: openChangelog,
            ),
            const SizedBox(height: 16),
          ],
        ),
      ),
    );
  }
}
