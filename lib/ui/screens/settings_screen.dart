import 'dart:io';
import 'package:flutter/material.dart';
import '../../changelog.dart';
import '../../l10n/l10n.dart';
import '../../services/herdr_client.dart';

/// One under another with large text, where side by side their words would break.
Axis _segments(BuildContext context) =>
    MediaQuery.textScalerOf(context).scale(14) > 16 ? Axis.vertical : Axis.horizontal;

/// Settings' menu: each opens in its place, so it works the same beside the agents on a tablet.
enum _Page {
  appearance(Icons.palette_outlined),
  language(Icons.language),
  notifications(Icons.notifications_outlined),
  chat(Icons.forum_outlined),
  terminal(Icons.terminal),
  message(Icons.keyboard_outlined);

  const _Page(this.icon);
  final IconData icon;

  String title(AppLocalizations l10n) => switch (this) {
        appearance => l10n.settingsAppearanceTitle,
        language => l10n.settingsLanguageTitle,
        notifications => l10n.settingsNotificationsTitle,
        chat => l10n.settingsChatTitle,
        terminal => l10n.settingsTerminalTitle,
        message => l10n.settingsMessageBarTitle,
      };

  String about(AppLocalizations l10n) => switch (this) {
        appearance => l10n.settingsAppearanceAbout,
        language => l10n.settingsLanguageAbout,
        notifications => l10n.settingsNotificationsAbout,
        chat => l10n.settingsChatAbout,
        terminal => l10n.settingsTerminalAbout,
        message => l10n.settingsMessageBarAbout,
      };
}

class SettingsScreen extends StatefulWidget {
  final HerdrClientService client;
  final VoidCallback? onClose;

  const SettingsScreen({super.key, required this.client, this.onClose});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> with WidgetsBindingObserver {
  bool? _batteryOptimized;
  _Page? _page; // null: the menu (defaults to appearance in wide mode)
  bool _showChangelog = false;
  Future<int>? _savedSize;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _checkBattery();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _checkBattery();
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

  static const _languageOptions = <Locale?>[
    null,
    Locale('en'),
    Locale('es'),
    Locale('de'),
    Locale('ca'),
  ];

  String _languageName(AppLocalizations l10n, Locale? locale) => switch (locale?.languageCode) {
        null => l10n.langSystem,
        'en' => l10n.langEnglish,
        'es' => l10n.langSpanish,
        'de' => l10n.langGerman,
        'ca' => l10n.langCatalan,
        _ => l10n.langSystem,
      };

  @override
  Widget build(BuildContext context) {
    final client = widget.client;
    final scheme = Theme.of(context).colorScheme;
    Widget section(String title) => Padding(
          padding: const EdgeInsets.fromLTRB(16, 24, 16, 8),
          child: Text(title, style: Theme.of(context).textTheme.titleSmall?.copyWith(color: scheme.primary)),
        );
    void openChangelog(bool wide) {
      if (wide) {
        setState(() => _showChangelog = true);
        return;
      }
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (context) => Scaffold(
            appBar: AppBar(title: Text(context.l10n.settingsWhatsNew)),
            body: const SingleChildScrollView(
              padding: EdgeInsets.fromLTRB(24, 8, 24, 24),
              child: ChangelogView(changelog),
            ),
          ),
        ),
      );
    }

    List<Widget> menuTiles(AppLocalizations l10n, {required bool wide, required _Page activePage}) => [
          for (final p in _Page.values)
            ListTile(
              leading: Icon(p.icon),
              title: Text(p.title(l10n)),
              subtitle: Text(
                p == _Page.language && client.locale != null
                    ? _languageName(l10n, client.locale)
                    : p.about(l10n),
              ),
              selected: wide && !_showChangelog && activePage == p,
              trailing: wide ? null : const Icon(Icons.chevron_right),
              onTap: () => setState(() {
                _page = p;
                _showChangelog = false;
              }),
            ),
          const Divider(),
          ListTile(
            leading: const Icon(Icons.new_releases_outlined),
            title: Text(l10n.settingsWhatsNew),
            subtitle: Text(l10n.settingsVersion(changelog.first.$1)),
            selected: wide && _showChangelog,
            onTap: () => openChangelog(wide),
          ),
        ];

    List<Widget> page(AppLocalizations l10n, _Page current) => switch (current) {
      _Page.appearance => [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: SegmentedButton<Brightness?>(
                direction: _segments(context),
                segments: [
                  ButtonSegment(
                    value: null,
                    label: Text(l10n.settingsThemeSystem),
                    icon: const Icon(Icons.brightness_auto_outlined),
                  ),
                  ButtonSegment(
                    value: Brightness.light,
                    label: Text(l10n.settingsThemeLight),
                    icon: const Icon(Icons.light_mode_outlined),
                  ),
                  ButtonSegment(
                    value: Brightness.dark,
                    label: Text(l10n.settingsThemeDark),
                    icon: const Icon(Icons.dark_mode_outlined),
                  ),
                ],
                selected: {client.brightness},
                onSelectionChanged: (s) => client.setBrightness(s.first),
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
                      tooltip: l10n.settingsThemeSystem,
                      style: IconButton.styleFrom(backgroundColor: color),
                      icon: Icon(
                        client.pickedSeed == null ? Icons.check : Icons.wallpaper,
                        color: ThemeData.estimateBrightnessForColor(color) == Brightness.dark
                            ? Colors.white
                            : Colors.black,
                      ),
                      onPressed: () => client.setSeed(null),
                    ),
                  for (final color in _seeds)
                    IconButton.filled(
                      tooltip: l10n.settingsAccentColor,
                      style: IconButton.styleFrom(backgroundColor: color),
                      icon: Icon(
                        Icons.check,
                        color: client.pickedSeed == color ||
                                (client.pickedSeed == null && client.systemSeed == null && color == client.seed)
                            ? (ThemeData.estimateBrightnessForColor(color) == Brightness.dark
                                ? Colors.white
                                : Colors.black)
                            : Colors.transparent,
                      ),
                      onPressed: () => client.setSeed(color),
                    ),
                ],
              ),
            ),
          ],
      _Page.language => [
            for (final option in _languageOptions)
              ListTile(
                title: Text(_languageName(l10n, option)),
                trailing: client.locale?.languageCode == option?.languageCode
                    ? Icon(Icons.check, color: scheme.primary)
                    : null,
                onTap: () => client.setLocale(option),
              ),
          ],
      _Page.notifications => [
            SwitchListTile(
              secondary: const Icon(Icons.notifications_outlined),
              title: Text(l10n.settingsAgentAlerts),
              subtitle: Text(l10n.settingsAgentAlertsSubtitle),
              value: client.alerts,
              onChanged: client.setAlerts,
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
                              l10n.settingsBatteryWarning,
                              style: TextStyle(color: scheme.onErrorContainer, fontSize: 13),
                            ),
                          ),
                          TextButton(
                            onPressed: () {
                              client.askBattery();
                              _checkBattery();
                            },
                            child: Text(l10n.commonFix),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              SwitchListTile(
                secondary: const Icon(Icons.error_outline),
                title: Text(l10n.settingsNeedsYou),
                subtitle: Text(l10n.settingsNeedsYouSubtitle),
                value: client.alertBlocked,
                onChanged: client.setAlertBlocked,
              ),
              SwitchListTile(
                secondary: const Icon(Icons.check_circle_outline),
                title: Text(l10n.settingsFinished),
                subtitle: Text(l10n.settingsFinishedSubtitle),
                value: client.alertFinished,
                onChanged: client.setAlertFinished,
              ),
              if (Platform.isAndroid)
                ListTile(
                  leading: const Icon(Icons.notifications_active_outlined),
                  title: Text(l10n.settingsSystemNotificationSettings),
                  subtitle: Text(l10n.settingsSystemNotificationSettingsSubtitle),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: client.openNotificationSettings,
                ),
              if (Platform.isLinux) ...[
                SwitchListTile(
                  secondary: const Icon(Icons.volume_up_outlined),
                  title: Text(l10n.settingsSound),
                  subtitle: Text(l10n.settingsSoundSubtitle),
                  value: client.alertSound,
                  onChanged: client.setAlertSound,
                ),
                SwitchListTile(
                  secondary: const Icon(Icons.desktop_windows_outlined),
                  title: Text(l10n.settingsDesktopNotifications),
                  subtitle: Text(l10n.settingsDesktopNotificationsSubtitle),
                  value: client.alertDesktop,
                  onChanged: client.setAlertDesktop,
                ),
              ],
            ],
          ],
      _Page.chat => [
            ListTile(
              leading: const Icon(Icons.forum_outlined),
              title: Text(l10n.settingsDefaultView),
              subtitle: Text(l10n.settingsDefaultViewSubtitle),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: SegmentedButton<bool>(
                direction: _segments(context),
                segments: [
                  ButtonSegment(
                    value: true,
                    label: Text(l10n.settingsViewChat),
                    icon: const Icon(Icons.forum_outlined),
                  ),
                  ButtonSegment(
                    value: false,
                    label: Text(l10n.commonTerminal),
                    icon: const Icon(Icons.terminal),
                  ),
                ],
                selected: {client.chatByDefault},
                onSelectionChanged: (s) => client.setChatByDefault(s.first),
              ),
            ),
            section(l10n.settingsTextSize),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: SegmentedButton<double>(
                direction: _segments(context),
                segments: [
                  ButtonSegment(value: 0.875, label: Text(l10n.settingsSizeSmall)),
                  ButtonSegment(value: 1, label: Text(l10n.settingsSizeDefault)),
                  ButtonSegment(value: 1.125, label: Text(l10n.settingsSizeLarge)),
                ],
                selected: {client.chatOptions.textScale},
                onSelectionChanged: (s) => client.setChatOptions(textScale: s.first),
              ),
            ),
            section(l10n.settingsWhatChatShows),
            SwitchListTile(
              secondary: const Icon(Icons.psychology_outlined),
              title: Text(l10n.settingsThinking),
              subtitle: Text(l10n.settingsThinkingSubtitle),
              value: client.chatOptions.thinking,
              onChanged: (v) => client.setChatOptions(thinking: v),
            ),
            SwitchListTile(
              secondary: const Icon(Icons.bolt_outlined),
              title: Text(l10n.settingsBackgroundEvents),
              subtitle: Text(l10n.settingsBackgroundEventsSubtitle),
              value: client.chatOptions.events,
              onChanged: (v) => client.setChatOptions(events: v),
            ),
            SwitchListTile(
              secondary: const Icon(Icons.linear_scale),
              title: Text(l10n.settingsMessageMarks),
              subtitle: Text(l10n.settingsMessageMarksSubtitle),
              value: client.chatOptions.rail,
              onChanged: (v) => client.setChatOptions(rail: v),
            ),
            if (client.saved case final saved?) ...[
              section(l10n.settingsOnThisPhone),
              FutureBuilder(
                future: _savedSize ??= saved.size(),
                builder: (context, size) => ListTile(
                  leading: const Icon(Icons.delete_outline),
                  title: Text(l10n.settingsClearSavedChats),
                  subtitle: Text([
                    l10n.settingsClearSavedChatsSubtitle,
                    if (size.hasData) l10n.settingsClearSavedChatsSize((size.data! / 1e6).toStringAsFixed(1)),
                  ].join(' ')),
                  onTap: () async {
                    final messenger = ScaffoldMessenger.of(context);
                    final clearedMsg = l10n.settingsSavedChatsCleared;
                    final ok = await showDialog<bool>(
                      context: context,
                      builder: (context) => AlertDialog(
                        title: Text(context.l10n.settingsClearSavedChatsConfirmTitle),
                        content: Text(context.l10n.settingsClearSavedChatsConfirmBody),
                        actions: [
                          TextButton(
                            onPressed: () => Navigator.pop(context, false),
                            child: Text(context.l10n.commonCancel),
                          ),
                          TextButton(
                            style: TextButton.styleFrom(foregroundColor: Theme.of(context).colorScheme.error),
                            onPressed: () => Navigator.pop(context, true),
                            child: Text(context.l10n.commonClear),
                          ),
                        ],
                      ),
                    );
                    if (ok != true) return;
                    await client.clearSaved();
                    if (!mounted) return;
                    setState(() => _savedSize = null);
                    messenger.showSnackBar(SnackBar(content: Text(clearedMsg)));
                  },
                ),
              ),
            ],
          ],
      _Page.terminal => [
            ListTile(
              leading: const Icon(Icons.format_size),
              title: Text(l10n.settingsFontSize),
              subtitle: client.pinchZoom ||
                      (Platform.isAndroid && client.volumeKeys == VolumeKeys.fontSize) ||
                      Platform.isLinux
                  ? Text(l10n.settingsFontSizeOr([
                      if (Platform.isLinux) l10n.settingsFontSizeCtrl,
                      if (client.pinchZoom) l10n.settingsFontSizePinch,
                      if (Platform.isAndroid && client.volumeKeys == VolumeKeys.fontSize) l10n.settingsFontSizeVolume,
                    ].join(l10n.settingsFontSizeJoin)))
                  : null,
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    tooltip: l10n.settingsDecreaseFontSize,
                    icon: const Icon(Icons.remove),
                    onPressed: client.fontSize > HerdrClientService.minFontSize
                        ? () => client.setFontSize(client.fontSize - 1)
                        : null,
                  ),
                  Text('${client.fontSize.round()}', style: Theme.of(context).textTheme.labelLarge),
                  IconButton(
                    tooltip: l10n.settingsIncreaseFontSize,
                    icon: const Icon(Icons.add),
                    onPressed: client.fontSize < HerdrClientService.maxFontSize
                        ? () => client.setFontSize(client.fontSize + 1)
                        : null,
                  ),
                ],
              ),
            ),
            SwitchListTile(
              secondary: const Icon(Icons.pinch_outlined),
              title: Text(l10n.settingsPinchToZoom),
              subtitle: Text(l10n.settingsPinchToZoomSubtitle),
              value: client.pinchZoom,
              onChanged: client.setPinchZoom,
            ),
            // Only on Android, where the terminal screen takes them ([VolumeKeys]).
            if (Platform.isAndroid) ...[
              ListTile(
                leading: const Icon(Icons.volume_up_outlined),
                title: Text(l10n.settingsVolumeKeys),
                subtitle: Text(l10n.settingsVolumeKeysSubtitle),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: SegmentedButton<VolumeKeys>(
                  direction: _segments(context),
                  segments: [
                    ButtonSegment(
                      value: VolumeKeys.fontSize,
                      label: Text(l10n.settingsFontSize),
                      icon: const Icon(Icons.text_fields),
                    ),
                    const ButtonSegment(value: VolumeKeys.arrows, label: Text('↑ / ↓'), icon: Icon(Icons.unfold_more)),
                    ButtonSegment(
                      value: VolumeKeys.volume,
                      label: Text(l10n.settingsVolumeKeysVolume),
                      icon: const Icon(Icons.volume_up_outlined),
                    ),
                  ],
                  selected: {client.volumeKeys},
                  onSelectionChanged: (s) => client.setVolumeKeys(s.first),
                ),
              ),
            ],
            section(l10n.hibernateSection),
            ListTile(
              leading: const Icon(Icons.bedtime_outlined),
              title: Text(l10n.hibernateWhenIdleFor),
              subtitle: Text(l10n.hibernateNote),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: SegmentedButton<int>(
                segments: [
                  for (final h in HerdrClientService.hibernateHourSteps)
                    ButtonSegment<int>(
                      value: h,
                      label: Text(h == 0 ? l10n.hibernateOff : '${h}h'),
                    ),
                ],
                selected: {client.hibernateHours},
                onSelectionChanged: (s) => client.setHibernateHours(s.first),
              ),
            ),
          ],
      _Page.message => [
            SwitchListTile(
              secondary: const Icon(Icons.chat_bubble_outline),
              title: Text(l10n.settingsHideMessageBar),
              subtitle: Text(l10n.settingsHideMessageBarSubtitle),
              value: client.hideMessageTerminal,
              onChanged: client.setHideMessageTerminal,
            ),
            ListTile(
              leading: const Icon(Icons.keyboard_return_outlined),
              title: Text(l10n.settingsEnterKey),
              subtitle: Text(l10n.settingsEnterKeySubtitle),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: SegmentedButton<EnterBehavior>(
                direction: _segments(context),
                segments: [
                  ButtonSegment(
                    value: EnterBehavior.newline,
                    label: Text(l10n.settingsEnterNewLine),
                    icon: const Icon(Icons.wrap_text),
                  ),
                  ButtonSegment(
                    value: EnterBehavior.send,
                    label: Text(l10n.commonSend),
                    icon: const Icon(Icons.send_outlined),
                  ),
                ],
                selected: {client.enterBehavior},
                onSelectionChanged: (s) => client.setEnterBehavior(s.first),
              ),
            ),
          ],
    };

    return ListenableBuilder(
      listenable: client,
      builder: (context, _) {
        final l10n = context.l10n;
        final size = MediaQuery.sizeOf(context);
        final wide = size.width >= 840 && size.shortestSide >= 600;
        final activePage = _page ?? _Page.appearance;
        return PopScope(
          // Back leaves a page for the menu first on narrow screens.
          canPop: wide || _page == null,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop) setState(() => _page = null);
          },
          child: Scaffold(
            appBar: AppBar(
              automaticallyImplyLeading: widget.onClose == null,
              leading: wide
                  ? widget.onClose != null
                      ? IconButton(
                          icon: const Icon(Icons.close),
                          tooltip: l10n.commonClose,
                          onPressed: widget.onClose,
                        )
                      : const BackButton()
                  : _page != null
                      ? BackButton(onPressed: () => setState(() => _page = null))
                      : widget.onClose != null
                          ? IconButton(
                              icon: const Icon(Icons.close),
                              tooltip: l10n.commonClose,
                              onPressed: widget.onClose,
                            )
                          : null,
              title: Text(wide || _page == null ? l10n.settingsTitle : _page!.title(l10n)),
              actions: [
                Padding(
                  padding: const EdgeInsets.only(right: 12),
                  child: TextButton(
                    onPressed: () => openChangelog(wide),
                    child: Text(
                      'v${changelog.first.$1}',
                      style: Theme.of(context).textTheme.labelLarge?.copyWith(color: scheme.onSurfaceVariant),
                    ),
                  ),
                ),
              ],
            ),
            body: wide
                ? Row(
                    children: [
                      SizedBox(
                        width: 320,
                        child: ListView(
                          children: menuTiles(l10n, wide: true, activePage: activePage),
                        ),
                      ),
                      const VerticalDivider(width: 1),
                      Expanded(
                        child: _showChangelog
                            ? const SingleChildScrollView(
                                padding: EdgeInsets.fromLTRB(24, 8, 24, 24),
                                child: ChangelogView(changelog),
                              )
                            : ListView(
                                key: ValueKey(activePage),
                                children: [
                                  const SizedBox(height: 16),
                                  ...page(l10n, activePage),
                                  const SizedBox(height: 16),
                                ],
                              ),
                      ),
                    ],
                  )
                : ListView(
                    key: ValueKey(_page), // each page starts at its top
                    children: [
                      ...(_page == null
                          ? menuTiles(l10n, wide: false, activePage: activePage)
                          : page(l10n, _page!)),
                      const SizedBox(height: 16),
                    ],
                  ),
          ),
        );
      },
    );
  }
}
