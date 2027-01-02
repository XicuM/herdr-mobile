import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:intl/intl.dart' as intl;

import 'app_localizations_ca.dart';
import 'app_localizations_de.dart';
import 'app_localizations_en.dart';
import 'app_localizations_es.dart';

// ignore_for_file: type=lint

/// Callers can lookup localized strings with an instance of AppLocalizations
/// returned by `AppLocalizations.of(context)`.
///
/// Applications need to include `AppLocalizations.delegate()` in their app's
/// `localizationDelegates` list, and the locales they support in the app's
/// `supportedLocales` list. For example:
///
/// ```dart
/// import 'generated/app_localizations.dart';
///
/// return MaterialApp(
///   localizationsDelegates: AppLocalizations.localizationsDelegates,
///   supportedLocales: AppLocalizations.supportedLocales,
///   home: MyApplicationHome(),
/// );
/// ```
///
/// ## Update pubspec.yaml
///
/// Please make sure to update your pubspec.yaml to include the following
/// packages:
///
/// ```yaml
/// dependencies:
///   # Internationalization support.
///   flutter_localizations:
///     sdk: flutter
///   intl: any # Use the pinned version from flutter_localizations
///
///   # Rest of dependencies
/// ```
///
/// ## iOS Applications
///
/// iOS applications define key application metadata, including supported
/// locales, in an Info.plist file that is built into the application bundle.
/// To configure the locales supported by your app, you’ll need to edit this
/// file.
///
/// First, open your project’s ios/Runner.xcworkspace Xcode workspace file.
/// Then, in the Project Navigator, open the Info.plist file under the Runner
/// project’s Runner folder.
///
/// Next, select the Information Property List item, select Add Item from the
/// Editor menu, then select Localizations from the pop-up menu.
///
/// Select and expand the newly-created Localizations item then, for each
/// locale your application supports, add a new item and select the locale
/// you wish to add from the pop-up menu in the Value field. This list should
/// be consistent with the languages listed in the AppLocalizations.supportedLocales
/// property.
abstract class AppLocalizations {
  AppLocalizations(String locale)
      : localeName = intl.Intl.canonicalizedLocale(locale.toString());

  final String localeName;

  static AppLocalizations? of(BuildContext context) {
    return Localizations.of<AppLocalizations>(context, AppLocalizations);
  }

  static const LocalizationsDelegate<AppLocalizations> delegate =
      _AppLocalizationsDelegate();

  /// A list of this localizations delegate along with the default localizations
  /// delegates.
  ///
  /// Returns a list of localizations delegates containing this delegate along with
  /// GlobalMaterialLocalizations.delegate, GlobalCupertinoLocalizations.delegate,
  /// and GlobalWidgetsLocalizations.delegate.
  ///
  /// Additional delegates can be added by appending to this list in
  /// MaterialApp. This list does not have to be used at all if a custom list
  /// of delegates is preferred or required.
  static const List<LocalizationsDelegate<dynamic>> localizationsDelegates =
      <LocalizationsDelegate<dynamic>>[
    delegate,
    GlobalMaterialLocalizations.delegate,
    GlobalCupertinoLocalizations.delegate,
    GlobalWidgetsLocalizations.delegate,
  ];

  /// A list of this localizations delegate's supported locales.
  static const List<Locale> supportedLocales = <Locale>[
    Locale('ca'),
    Locale('de'),
    Locale('en'),
    Locale('es')
  ];

  /// No description provided for @appTitle.
  ///
  /// In en, this message translates to:
  /// **'Herdr Mobile'**
  String get appTitle;

  /// No description provided for @commonOk.
  ///
  /// In en, this message translates to:
  /// **'OK'**
  String get commonOk;

  /// No description provided for @commonCancel.
  ///
  /// In en, this message translates to:
  /// **'Cancel'**
  String get commonCancel;

  /// No description provided for @commonClose.
  ///
  /// In en, this message translates to:
  /// **'Close'**
  String get commonClose;

  /// No description provided for @commonSave.
  ///
  /// In en, this message translates to:
  /// **'Save'**
  String get commonSave;

  /// No description provided for @commonAdd.
  ///
  /// In en, this message translates to:
  /// **'Add'**
  String get commonAdd;

  /// No description provided for @commonRetry.
  ///
  /// In en, this message translates to:
  /// **'Retry'**
  String get commonRetry;

  /// No description provided for @commonRemove.
  ///
  /// In en, this message translates to:
  /// **'Remove'**
  String get commonRemove;

  /// No description provided for @commonClear.
  ///
  /// In en, this message translates to:
  /// **'Clear'**
  String get commonClear;

  /// No description provided for @commonCopy.
  ///
  /// In en, this message translates to:
  /// **'Copy'**
  String get commonCopy;

  /// No description provided for @commonCopied.
  ///
  /// In en, this message translates to:
  /// **'Copied'**
  String get commonCopied;

  /// No description provided for @commonPaste.
  ///
  /// In en, this message translates to:
  /// **'Paste'**
  String get commonPaste;

  /// No description provided for @commonSelectAll.
  ///
  /// In en, this message translates to:
  /// **'Select all'**
  String get commonSelectAll;

  /// No description provided for @commonClearSelection.
  ///
  /// In en, this message translates to:
  /// **'Clear selection'**
  String get commonClearSelection;

  /// No description provided for @commonShare.
  ///
  /// In en, this message translates to:
  /// **'Share'**
  String get commonShare;

  /// No description provided for @commonOpen.
  ///
  /// In en, this message translates to:
  /// **'Open'**
  String get commonOpen;

  /// No description provided for @commonInstall.
  ///
  /// In en, this message translates to:
  /// **'Install'**
  String get commonInstall;

  /// No description provided for @commonDownload.
  ///
  /// In en, this message translates to:
  /// **'Download'**
  String get commonDownload;

  /// No description provided for @commonStop.
  ///
  /// In en, this message translates to:
  /// **'Stop'**
  String get commonStop;

  /// No description provided for @commonStopDownload.
  ///
  /// In en, this message translates to:
  /// **'Stop download'**
  String get commonStopDownload;

  /// No description provided for @commonRename.
  ///
  /// In en, this message translates to:
  /// **'Rename'**
  String get commonRename;

  /// No description provided for @commonMore.
  ///
  /// In en, this message translates to:
  /// **'More'**
  String get commonMore;

  /// No description provided for @commonUndo.
  ///
  /// In en, this message translates to:
  /// **'Undo'**
  String get commonUndo;

  /// No description provided for @commonSearch.
  ///
  /// In en, this message translates to:
  /// **'Search'**
  String get commonSearch;

  /// No description provided for @commonEdit.
  ///
  /// In en, this message translates to:
  /// **'Edit'**
  String get commonEdit;

  /// No description provided for @commonDismiss.
  ///
  /// In en, this message translates to:
  /// **'Dismiss'**
  String get commonDismiss;

  /// No description provided for @commonCollapse.
  ///
  /// In en, this message translates to:
  /// **'Collapse'**
  String get commonCollapse;

  /// No description provided for @commonKeep.
  ///
  /// In en, this message translates to:
  /// **'Keep'**
  String get commonKeep;

  /// No description provided for @commonName.
  ///
  /// In en, this message translates to:
  /// **'Name'**
  String get commonName;

  /// No description provided for @commonIcon.
  ///
  /// In en, this message translates to:
  /// **'Icon'**
  String get commonIcon;

  /// No description provided for @commonTerminal.
  ///
  /// In en, this message translates to:
  /// **'Terminal'**
  String get commonTerminal;

  /// No description provided for @commonSettings.
  ///
  /// In en, this message translates to:
  /// **'Settings'**
  String get commonSettings;

  /// No description provided for @commonSubmit.
  ///
  /// In en, this message translates to:
  /// **'Submit'**
  String get commonSubmit;

  /// No description provided for @commonSent.
  ///
  /// In en, this message translates to:
  /// **'Sent'**
  String get commonSent;

  /// No description provided for @commonSending.
  ///
  /// In en, this message translates to:
  /// **'Sending…'**
  String get commonSending;

  /// No description provided for @commonSend.
  ///
  /// In en, this message translates to:
  /// **'Send'**
  String get commonSend;

  /// No description provided for @commonSendNow.
  ///
  /// In en, this message translates to:
  /// **'Send now'**
  String get commonSendNow;

  /// No description provided for @commonSendAgain.
  ///
  /// In en, this message translates to:
  /// **'Send again'**
  String get commonSendAgain;

  /// No description provided for @commonEnter.
  ///
  /// In en, this message translates to:
  /// **'Enter'**
  String get commonEnter;

  /// No description provided for @commonRefresh.
  ///
  /// In en, this message translates to:
  /// **'Refresh'**
  String get commonRefresh;

  /// No description provided for @commonFix.
  ///
  /// In en, this message translates to:
  /// **'Fix'**
  String get commonFix;

  /// No description provided for @commonNotNow.
  ///
  /// In en, this message translates to:
  /// **'Not now'**
  String get commonNotNow;

  /// No description provided for @commonTurnOn.
  ///
  /// In en, this message translates to:
  /// **'Turn on'**
  String get commonTurnOn;

  /// No description provided for @commonAnswer.
  ///
  /// In en, this message translates to:
  /// **'Answer'**
  String get commonAnswer;

  /// No description provided for @commonApprove.
  ///
  /// In en, this message translates to:
  /// **'Approve'**
  String get commonApprove;

  /// No description provided for @commonOther.
  ///
  /// In en, this message translates to:
  /// **'Other'**
  String get commonOther;

  /// No description provided for @commonQueued.
  ///
  /// In en, this message translates to:
  /// **'Queued'**
  String get commonQueued;

  /// No description provided for @commonDone.
  ///
  /// In en, this message translates to:
  /// **'Done'**
  String get commonDone;

  /// No description provided for @commonPending.
  ///
  /// In en, this message translates to:
  /// **'Pending'**
  String get commonPending;

  /// No description provided for @commonInProgress.
  ///
  /// In en, this message translates to:
  /// **'In progress'**
  String get commonInProgress;

  /// No description provided for @commonSkipped.
  ///
  /// In en, this message translates to:
  /// **'Skipped'**
  String get commonSkipped;

  /// No description provided for @commonFailed.
  ///
  /// In en, this message translates to:
  /// **'Failed'**
  String get commonFailed;

  /// No description provided for @commonRecommended.
  ///
  /// In en, this message translates to:
  /// **'Recommended'**
  String get commonRecommended;

  /// No description provided for @commonInUse.
  ///
  /// In en, this message translates to:
  /// **'In use'**
  String get commonInUse;

  /// No description provided for @commonLastUsed.
  ///
  /// In en, this message translates to:
  /// **'Last used'**
  String get commonLastUsed;

  /// No description provided for @commonLeft.
  ///
  /// In en, this message translates to:
  /// **'Left'**
  String get commonLeft;

  /// No description provided for @commonDown.
  ///
  /// In en, this message translates to:
  /// **'Down'**
  String get commonDown;

  /// No description provided for @commonUp.
  ///
  /// In en, this message translates to:
  /// **'Up'**
  String get commonUp;

  /// No description provided for @commonRight.
  ///
  /// In en, this message translates to:
  /// **'Right'**
  String get commonRight;

  /// No description provided for @commonLocked.
  ///
  /// In en, this message translates to:
  /// **'locked'**
  String get commonLocked;

  /// No description provided for @commonLoading.
  ///
  /// In en, this message translates to:
  /// **'Loading…'**
  String get commonLoading;

  /// No description provided for @commonStarting.
  ///
  /// In en, this message translates to:
  /// **'Starting…'**
  String get commonStarting;

  /// No description provided for @commonReconnecting.
  ///
  /// In en, this message translates to:
  /// **'Reconnecting…'**
  String get commonReconnecting;

  /// No description provided for @commonConnecting.
  ///
  /// In en, this message translates to:
  /// **'Connecting…'**
  String get commonConnecting;

  /// No description provided for @commonOffline.
  ///
  /// In en, this message translates to:
  /// **'Offline'**
  String get commonOffline;

  /// No description provided for @commonDraft.
  ///
  /// In en, this message translates to:
  /// **'Draft'**
  String get commonDraft;

  /// No description provided for @commonPinned.
  ///
  /// In en, this message translates to:
  /// **'Pinned'**
  String get commonPinned;

  /// No description provided for @commonIdle.
  ///
  /// In en, this message translates to:
  /// **'Idle'**
  String get commonIdle;

  /// No description provided for @statusWorking.
  ///
  /// In en, this message translates to:
  /// **'Working…'**
  String get statusWorking;

  /// No description provided for @statusBlocked.
  ///
  /// In en, this message translates to:
  /// **'Needs you'**
  String get statusBlocked;

  /// No description provided for @statusMonitoring.
  ///
  /// In en, this message translates to:
  /// **'Monitoring…'**
  String get statusMonitoring;

  /// No description provided for @statusDone.
  ///
  /// In en, this message translates to:
  /// **'Done'**
  String get statusDone;

  /// No description provided for @statusIdle.
  ///
  /// In en, this message translates to:
  /// **'Idle'**
  String get statusIdle;

  /// No description provided for @langSystem.
  ///
  /// In en, this message translates to:
  /// **'System'**
  String get langSystem;

  /// No description provided for @langEnglish.
  ///
  /// In en, this message translates to:
  /// **'English'**
  String get langEnglish;

  /// No description provided for @langSpanish.
  ///
  /// In en, this message translates to:
  /// **'Español'**
  String get langSpanish;

  /// No description provided for @langGerman.
  ///
  /// In en, this message translates to:
  /// **'Deutsch'**
  String get langGerman;

  /// No description provided for @langCatalan.
  ///
  /// In en, this message translates to:
  /// **'Català'**
  String get langCatalan;

  /// No description provided for @settingsTitle.
  ///
  /// In en, this message translates to:
  /// **'Settings'**
  String get settingsTitle;

  /// No description provided for @settingsWhatsNew.
  ///
  /// In en, this message translates to:
  /// **'What\'s new'**
  String get settingsWhatsNew;

  /// No description provided for @settingsVersion.
  ///
  /// In en, this message translates to:
  /// **'Version {version}'**
  String settingsVersion(String version);

  /// No description provided for @settingsAppearanceTitle.
  ///
  /// In en, this message translates to:
  /// **'Appearance'**
  String get settingsAppearanceTitle;

  /// No description provided for @settingsAppearanceAbout.
  ///
  /// In en, this message translates to:
  /// **'Theme and accent colour'**
  String get settingsAppearanceAbout;

  /// No description provided for @settingsLanguageTitle.
  ///
  /// In en, this message translates to:
  /// **'Language'**
  String get settingsLanguageTitle;

  /// No description provided for @settingsLanguageAbout.
  ///
  /// In en, this message translates to:
  /// **'App language'**
  String get settingsLanguageAbout;

  /// No description provided for @settingsNotificationsTitle.
  ///
  /// In en, this message translates to:
  /// **'Notifications'**
  String get settingsNotificationsTitle;

  /// No description provided for @settingsNotificationsAbout.
  ///
  /// In en, this message translates to:
  /// **'Alerts when an agent needs you or finishes'**
  String get settingsNotificationsAbout;

  /// No description provided for @settingsChatTitle.
  ///
  /// In en, this message translates to:
  /// **'Chat'**
  String get settingsChatTitle;

  /// No description provided for @settingsChatAbout.
  ///
  /// In en, this message translates to:
  /// **'Default view, text size and what it shows'**
  String get settingsChatAbout;

  /// No description provided for @settingsTerminalTitle.
  ///
  /// In en, this message translates to:
  /// **'Terminal'**
  String get settingsTerminalTitle;

  /// No description provided for @settingsTerminalAbout.
  ///
  /// In en, this message translates to:
  /// **'Font size, zoom, volume keys and auto-hibernate'**
  String get settingsTerminalAbout;

  /// No description provided for @settingsMessageBarTitle.
  ///
  /// In en, this message translates to:
  /// **'Message bar'**
  String get settingsMessageBarTitle;

  /// No description provided for @settingsMessageBarAbout.
  ///
  /// In en, this message translates to:
  /// **'Its visibility and the Enter key'**
  String get settingsMessageBarAbout;

  /// No description provided for @settingsThemeSystem.
  ///
  /// In en, this message translates to:
  /// **'System'**
  String get settingsThemeSystem;

  /// No description provided for @settingsThemeLight.
  ///
  /// In en, this message translates to:
  /// **'Light'**
  String get settingsThemeLight;

  /// No description provided for @settingsThemeDark.
  ///
  /// In en, this message translates to:
  /// **'Dark'**
  String get settingsThemeDark;

  /// No description provided for @settingsAgentAlerts.
  ///
  /// In en, this message translates to:
  /// **'Agent alerts'**
  String get settingsAgentAlerts;

  /// No description provided for @settingsAgentAlertsSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Alert when an agent on any saved machine needs input or finishes, even in the background.'**
  String get settingsAgentAlertsSubtitle;

  /// No description provided for @settingsBatteryWarning.
  ///
  /// In en, this message translates to:
  /// **'Battery optimization may pause background alerts when asleep.'**
  String get settingsBatteryWarning;

  /// No description provided for @settingsNeedsYou.
  ///
  /// In en, this message translates to:
  /// **'Needs you'**
  String get settingsNeedsYou;

  /// No description provided for @settingsNeedsYouSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Alert when an agent is blocked or waiting for input'**
  String get settingsNeedsYouSubtitle;

  /// No description provided for @settingsFinished.
  ///
  /// In en, this message translates to:
  /// **'Finished'**
  String get settingsFinished;

  /// No description provided for @settingsFinishedSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Alert when an agent finishes its task'**
  String get settingsFinishedSubtitle;

  /// No description provided for @settingsSystemNotificationSettings.
  ///
  /// In en, this message translates to:
  /// **'System notification settings'**
  String get settingsSystemNotificationSettings;

  /// No description provided for @settingsSystemNotificationSettingsSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Manage alert sounds, vibration, and channels'**
  String get settingsSystemNotificationSettingsSubtitle;

  /// No description provided for @settingsSound.
  ///
  /// In en, this message translates to:
  /// **'Sound'**
  String get settingsSound;

  /// No description provided for @settingsSoundSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Play an audio alert tone'**
  String get settingsSoundSubtitle;

  /// No description provided for @settingsDesktopNotifications.
  ///
  /// In en, this message translates to:
  /// **'Desktop notifications'**
  String get settingsDesktopNotifications;

  /// No description provided for @settingsDesktopNotificationsSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Show desktop notification banners on Linux'**
  String get settingsDesktopNotificationsSubtitle;

  /// No description provided for @settingsDefaultView.
  ///
  /// In en, this message translates to:
  /// **'Default view'**
  String get settingsDefaultView;

  /// No description provided for @settingsDefaultViewSubtitle.
  ///
  /// In en, this message translates to:
  /// **'What Claude, Antigravity and OpenCode agents open in. The button in the top bar switches just one. Other agents always open in their terminal.'**
  String get settingsDefaultViewSubtitle;

  /// No description provided for @settingsViewChat.
  ///
  /// In en, this message translates to:
  /// **'Chat'**
  String get settingsViewChat;

  /// No description provided for @settingsTextSize.
  ///
  /// In en, this message translates to:
  /// **'Text size'**
  String get settingsTextSize;

  /// No description provided for @settingsSizeSmall.
  ///
  /// In en, this message translates to:
  /// **'Small'**
  String get settingsSizeSmall;

  /// No description provided for @settingsSizeDefault.
  ///
  /// In en, this message translates to:
  /// **'Default'**
  String get settingsSizeDefault;

  /// No description provided for @settingsSizeLarge.
  ///
  /// In en, this message translates to:
  /// **'Large'**
  String get settingsSizeLarge;

  /// No description provided for @settingsWhatChatShows.
  ///
  /// In en, this message translates to:
  /// **'What the chat shows'**
  String get settingsWhatChatShows;

  /// No description provided for @settingsThinking.
  ///
  /// In en, this message translates to:
  /// **'Thinking'**
  String get settingsThinking;

  /// No description provided for @settingsThinkingSubtitle.
  ///
  /// In en, this message translates to:
  /// **'The agent\'s thoughts, when it shares them'**
  String get settingsThinkingSubtitle;

  /// No description provided for @settingsBackgroundEvents.
  ///
  /// In en, this message translates to:
  /// **'Background events'**
  String get settingsBackgroundEvents;

  /// No description provided for @settingsBackgroundEventsSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Finished background tasks and messages from other agents'**
  String get settingsBackgroundEventsSubtitle;

  /// No description provided for @settingsMessageMarks.
  ///
  /// In en, this message translates to:
  /// **'Message marks'**
  String get settingsMessageMarks;

  /// No description provided for @settingsMessageMarksSubtitle.
  ///
  /// In en, this message translates to:
  /// **'One on the right for each message of yours: tap to jump to it, or slide to find one'**
  String get settingsMessageMarksSubtitle;

  /// No description provided for @settingsOnThisPhone.
  ///
  /// In en, this message translates to:
  /// **'On this phone'**
  String get settingsOnThisPhone;

  /// No description provided for @settingsClearSavedChats.
  ///
  /// In en, this message translates to:
  /// **'Clear saved chats'**
  String get settingsClearSavedChats;

  /// No description provided for @settingsClearSavedChatsSubtitle.
  ///
  /// In en, this message translates to:
  /// **'The latest part of each chat is kept here, to read without a connection.'**
  String get settingsClearSavedChatsSubtitle;

  /// No description provided for @settingsClearSavedChatsSize.
  ///
  /// In en, this message translates to:
  /// **'Now {mb} MB.'**
  String settingsClearSavedChatsSize(String mb);

  /// No description provided for @settingsClearSavedChatsConfirmTitle.
  ///
  /// In en, this message translates to:
  /// **'Clear saved chats?'**
  String get settingsClearSavedChatsConfirmTitle;

  /// No description provided for @settingsClearSavedChatsConfirmBody.
  ///
  /// In en, this message translates to:
  /// **'Without a connection there\'ll be nothing to read until each chat is opened again. The conversations stay on their computers.'**
  String get settingsClearSavedChatsConfirmBody;

  /// No description provided for @settingsSavedChatsCleared.
  ///
  /// In en, this message translates to:
  /// **'Saved chats cleared'**
  String get settingsSavedChatsCleared;

  /// No description provided for @settingsFontSize.
  ///
  /// In en, this message translates to:
  /// **'Font size'**
  String get settingsFontSize;

  /// No description provided for @settingsFontSizeOr.
  ///
  /// In en, this message translates to:
  /// **'Or {methods}'**
  String settingsFontSizeOr(String methods);

  /// No description provided for @settingsFontSizeCtrl.
  ///
  /// In en, this message translates to:
  /// **'use Ctrl + / Ctrl -'**
  String get settingsFontSizeCtrl;

  /// No description provided for @settingsFontSizePinch.
  ///
  /// In en, this message translates to:
  /// **'pinch the terminal'**
  String get settingsFontSizePinch;

  /// No description provided for @settingsFontSizeVolume.
  ///
  /// In en, this message translates to:
  /// **'use the volume keys'**
  String get settingsFontSizeVolume;

  /// No description provided for @settingsFontSizeJoin.
  ///
  /// In en, this message translates to:
  /// **', or '**
  String get settingsFontSizeJoin;

  /// No description provided for @settingsPinchToZoom.
  ///
  /// In en, this message translates to:
  /// **'Pinch to zoom'**
  String get settingsPinchToZoom;

  /// No description provided for @settingsPinchToZoomSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Pinch the terminal with two fingers to change the font size'**
  String get settingsPinchToZoomSubtitle;

  /// No description provided for @settingsVolumeKeys.
  ///
  /// In en, this message translates to:
  /// **'Volume keys'**
  String get settingsVolumeKeys;

  /// No description provided for @settingsVolumeKeysSubtitle.
  ///
  /// In en, this message translates to:
  /// **'What the volume keys do while the terminal is on screen'**
  String get settingsVolumeKeysSubtitle;

  /// No description provided for @settingsVolumeKeysVolume.
  ///
  /// In en, this message translates to:
  /// **'Volume'**
  String get settingsVolumeKeysVolume;

  /// No description provided for @settingsHideMessageBar.
  ///
  /// In en, this message translates to:
  /// **'Hide message bar'**
  String get settingsHideMessageBar;

  /// No description provided for @settingsHideMessageBarSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Hide the message box and control keys under the terminal. The keyboard\'s button moves to the top bar, and the keys come back while you type or an agent needs you. The chat keeps its message box.'**
  String get settingsHideMessageBarSubtitle;

  /// No description provided for @settingsEnterKey.
  ///
  /// In en, this message translates to:
  /// **'Enter key'**
  String get settingsEnterKey;

  /// No description provided for @settingsEnterKeySubtitle.
  ///
  /// In en, this message translates to:
  /// **'What Enter does in the message box'**
  String get settingsEnterKeySubtitle;

  /// No description provided for @settingsEnterNewLine.
  ///
  /// In en, this message translates to:
  /// **'New line'**
  String get settingsEnterNewLine;

  /// No description provided for @homeAgents.
  ///
  /// In en, this message translates to:
  /// **'Agents'**
  String get homeAgents;

  /// No description provided for @homeSpaces.
  ///
  /// In en, this message translates to:
  /// **'Spaces'**
  String get homeSpaces;

  /// No description provided for @homeMachines.
  ///
  /// In en, this message translates to:
  /// **'Machines'**
  String get homeMachines;

  /// No description provided for @homeWelcomeTitle.
  ///
  /// In en, this message translates to:
  /// **'Welcome to Herdr Mobile'**
  String get homeWelcomeTitle;

  /// No description provided for @homeWelcomeBody.
  ///
  /// In en, this message translates to:
  /// **'Herdr Mobile is a remote control for Herdr, the app for terminals and AI coding agents.\n\n1. Install Herdr (or herdr-core) on each computer, and turn SSH on there.\n2. Make sure this phone reaches it, e.g. on the same Tailscale network.\n3. Add each computer by its SSH target (me@laptop), then copy the login command shown there and run it once on that computer (Tailscale SSH needs none).\n\nEvery agent on every machine is listed here, the ones that need you first. Tap one for its terminal, and long-press or tap its icon to pick several. Swipe sideways to switch between Agents, Spaces and Machines. In a terminal, its tabs sit under the top bar; type in the box at the bottom, with autocorrect and voice, and pinch to change the font size.'**
  String get homeWelcomeBody;

  /// No description provided for @homeAddAMachine.
  ///
  /// In en, this message translates to:
  /// **'Add a machine'**
  String get homeAddAMachine;

  /// No description provided for @homeAddMachine.
  ///
  /// In en, this message translates to:
  /// **'Add machine'**
  String get homeAddMachine;

  /// No description provided for @homeNew.
  ///
  /// In en, this message translates to:
  /// **'New agent'**
  String get homeNew;

  /// No description provided for @homeNewSpace.
  ///
  /// In en, this message translates to:
  /// **'New space'**
  String get homeNewSpace;

  /// No description provided for @homeOpenTerminal.
  ///
  /// In en, this message translates to:
  /// **'Open terminal'**
  String get homeOpenTerminal;

  /// No description provided for @homePin.
  ///
  /// In en, this message translates to:
  /// **'Pin'**
  String get homePin;

  /// No description provided for @homeUnpin.
  ///
  /// In en, this message translates to:
  /// **'Unpin'**
  String get homeUnpin;

  /// No description provided for @homeMute.
  ///
  /// In en, this message translates to:
  /// **'Mute'**
  String get homeMute;

  /// No description provided for @homeUnmute.
  ///
  /// In en, this message translates to:
  /// **'Unmute'**
  String get homeUnmute;

  /// No description provided for @homeMarkRead.
  ///
  /// In en, this message translates to:
  /// **'Mark read'**
  String get homeMarkRead;

  /// No description provided for @homeMarkUnread.
  ///
  /// In en, this message translates to:
  /// **'Mark unread'**
  String get homeMarkUnread;

  /// No description provided for @homeSelect.
  ///
  /// In en, this message translates to:
  /// **'Select'**
  String get homeSelect;

  /// No description provided for @homeDeselect.
  ///
  /// In en, this message translates to:
  /// **'Deselect'**
  String get homeDeselect;

  /// No description provided for @homeSortByPriority.
  ///
  /// In en, this message translates to:
  /// **'Sort by priority'**
  String get homeSortByPriority;

  /// No description provided for @homeGroupBySpace.
  ///
  /// In en, this message translates to:
  /// **'Group by space'**
  String get homeGroupBySpace;

  /// No description provided for @homeNoMachinesTitle.
  ///
  /// In en, this message translates to:
  /// **'No machines'**
  String get homeNoMachinesTitle;

  /// No description provided for @homeNoMachinesBody.
  ///
  /// In en, this message translates to:
  /// **'Add a computer running Herdr, by its SSH target, to see its agents.'**
  String get homeNoMachinesBody;

  /// No description provided for @homeAllMachinesOffTitle.
  ///
  /// In en, this message translates to:
  /// **'All machines are off'**
  String get homeAllMachinesOffTitle;

  /// No description provided for @homeAllMachinesOffBody.
  ///
  /// In en, this message translates to:
  /// **'Switch one on to see its agents.'**
  String get homeAllMachinesOffBody;

  /// No description provided for @homeCantReachMachines.
  ///
  /// In en, this message translates to:
  /// **'Can\'t reach your machines'**
  String get homeCantReachMachines;

  /// No description provided for @homeNoAgentsTitle.
  ///
  /// In en, this message translates to:
  /// **'No agents'**
  String get homeNoAgentsTitle;

  /// No description provided for @homeNoAgentsBodyOffline.
  ///
  /// In en, this message translates to:
  /// **'Agents started in Herdr show up here.'**
  String get homeNoAgentsBodyOffline;

  /// No description provided for @homeNoAgentsBodyOnline.
  ///
  /// In en, this message translates to:
  /// **'Start one with New agent.'**
  String get homeNoAgentsBodyOnline;

  /// No description provided for @homeAgentClosed.
  ///
  /// In en, this message translates to:
  /// **'Agent closed'**
  String get homeAgentClosed;

  /// No description provided for @homeAgentsClosed.
  ///
  /// In en, this message translates to:
  /// **'Agents closed'**
  String get homeAgentsClosed;

  /// No description provided for @homeHelpersCount.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 helper} other{{count} helpers}}'**
  String homeHelpersCount(int count);

  /// No description provided for @machineOff.
  ///
  /// In en, this message translates to:
  /// **'Off'**
  String get machineOff;

  /// No description provided for @machineConnected.
  ///
  /// In en, this message translates to:
  /// **'Connected'**
  String get machineConnected;

  /// No description provided for @machineWaitingFor.
  ///
  /// In en, this message translates to:
  /// **'Waiting for {parent}'**
  String machineWaitingFor(String parent);

  /// No description provided for @machineGiveSshTarget.
  ///
  /// In en, this message translates to:
  /// **'Give its SSH target'**
  String get machineGiveSshTarget;

  /// No description provided for @machineGiveUserHost.
  ///
  /// In en, this message translates to:
  /// **'Give it as user@host, or user@host:port'**
  String get machineGiveUserHost;

  /// No description provided for @machineRemoveTitle.
  ///
  /// In en, this message translates to:
  /// **'Remove machine?'**
  String get machineRemoveTitle;

  /// No description provided for @machineRemoveParentBody.
  ///
  /// In en, this message translates to:
  /// **'\"{name}\" will be removed from herdr-core on {parent}. Its terminals keep running there.'**
  String machineRemoveParentBody(String name, String parent);

  /// No description provided for @machineRemoveLocalBody.
  ///
  /// In en, this message translates to:
  /// **'\"{name}\" ({target}) will be forgotten.'**
  String machineRemoveLocalBody(String name, String target);

  /// No description provided for @machineCopyError.
  ///
  /// In en, this message translates to:
  /// **'Copy the error'**
  String get machineCopyError;

  /// No description provided for @machineConnectFrom.
  ///
  /// In en, this message translates to:
  /// **'Connect from'**
  String get machineConnectFrom;

  /// No description provided for @machineThisPhone.
  ///
  /// In en, this message translates to:
  /// **'This phone'**
  String get machineThisPhone;

  /// No description provided for @machineSshTarget.
  ///
  /// In en, this message translates to:
  /// **'SSH target'**
  String get machineSshTarget;

  /// No description provided for @machineHelperParent.
  ///
  /// In en, this message translates to:
  /// **'As {parent} reaches it, with its own keys'**
  String machineHelperParent(String parent);

  /// No description provided for @machineHelperPhone.
  ///
  /// In en, this message translates to:
  /// **'user@host, :port if not 22'**
  String get machineHelperPhone;

  /// No description provided for @machineHelperPhoneLinux.
  ///
  /// In en, this message translates to:
  /// **'user@host, :port if not 22; \"local\" is this computer'**
  String get machineHelperPhoneLinux;

  /// No description provided for @machineSshKeyTitle.
  ///
  /// In en, this message translates to:
  /// **'SSH key'**
  String get machineSshKeyTitle;

  /// No description provided for @machineCopyLoginCommand.
  ///
  /// In en, this message translates to:
  /// **'Copy login command'**
  String get machineCopyLoginCommand;

  /// No description provided for @machineLoginHint.
  ///
  /// In en, this message translates to:
  /// **'Run this command once on that computer to add this phone\'s key to ~/.ssh/authorized_keys.'**
  String get machineLoginHint;

  /// No description provided for @machineFileSkillToggle.
  ///
  /// In en, this message translates to:
  /// **'Agents can send files here'**
  String get machineFileSkillToggle;

  /// No description provided for @machineFileSkillToggleSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Adds a skill to its agents that tells them how. Those already running may need a new session.'**
  String get machineFileSkillToggleSubtitle;

  /// No description provided for @machineForgetHostKey.
  ///
  /// In en, this message translates to:
  /// **'Forget its host key'**
  String get machineForgetHostKey;

  /// No description provided for @wsShowSpaces.
  ///
  /// In en, this message translates to:
  /// **'Show spaces'**
  String get wsShowSpaces;

  /// No description provided for @wsHideSpaces.
  ///
  /// In en, this message translates to:
  /// **'Hide spaces'**
  String get wsHideSpaces;

  /// No description provided for @wsShowWorktrees.
  ///
  /// In en, this message translates to:
  /// **'Show worktrees'**
  String get wsShowWorktrees;

  /// No description provided for @wsHideWorktrees.
  ///
  /// In en, this message translates to:
  /// **'Hide worktrees'**
  String get wsHideWorktrees;

  /// No description provided for @wsNoWorktrees.
  ///
  /// In en, this message translates to:
  /// **'No worktrees found'**
  String get wsNoWorktrees;

  /// No description provided for @wsCheckingWorktree.
  ///
  /// In en, this message translates to:
  /// **'Checking worktree…'**
  String get wsCheckingWorktree;

  /// No description provided for @wsNewWorktree.
  ///
  /// In en, this message translates to:
  /// **'New worktree'**
  String get wsNewWorktree;

  /// No description provided for @wsOpenWorktree.
  ///
  /// In en, this message translates to:
  /// **'Open worktree'**
  String get wsOpenWorktree;

  /// No description provided for @wsRemoveWorktree.
  ///
  /// In en, this message translates to:
  /// **'Remove worktree'**
  String get wsRemoveWorktree;

  /// No description provided for @wsRenameSpace.
  ///
  /// In en, this message translates to:
  /// **'Rename space'**
  String get wsRenameSpace;

  /// No description provided for @wsSpaceName.
  ///
  /// In en, this message translates to:
  /// **'Space name'**
  String get wsSpaceName;

  /// No description provided for @wsClosed.
  ///
  /// In en, this message translates to:
  /// **'Space closed'**
  String get wsClosed;

  /// No description provided for @wsBranch.
  ///
  /// In en, this message translates to:
  /// **'Branch'**
  String get wsBranch;

  /// No description provided for @wsBranchHint.
  ///
  /// In en, this message translates to:
  /// **'e.g. feat/my-feature'**
  String get wsBranchHint;

  /// No description provided for @wsCouldNotListWorktrees.
  ///
  /// In en, this message translates to:
  /// **'Could not list worktrees: {error}'**
  String wsCouldNotListWorktrees(String error);

  /// No description provided for @wsDetached.
  ///
  /// In en, this message translates to:
  /// **'(detached)'**
  String get wsDetached;

  /// No description provided for @wsRemoveWorktreeTitle.
  ///
  /// In en, this message translates to:
  /// **'Remove {name}?'**
  String wsRemoveWorktreeTitle(String name);

  /// No description provided for @wsRemoveWorktreeBase.
  ///
  /// In en, this message translates to:
  /// **'Its checkout is deleted and its space closed. Its branch is kept.'**
  String get wsRemoveWorktreeBase;

  /// No description provided for @wsRemoveWorktreeDirty.
  ///
  /// In en, this message translates to:
  /// **'It has uncommitted changes, which are lost for good.'**
  String get wsRemoveWorktreeDirty;

  /// No description provided for @wsRemoveWorktreeUnknown.
  ///
  /// In en, this message translates to:
  /// **'Anything uncommitted in it is lost for good.'**
  String get wsRemoveWorktreeUnknown;

  /// No description provided for @wsCreatingWorktree.
  ///
  /// In en, this message translates to:
  /// **'Creating worktree…'**
  String get wsCreatingWorktree;

  /// No description provided for @wsRemovingWorktree.
  ///
  /// In en, this message translates to:
  /// **'Removing worktree…'**
  String get wsRemovingWorktree;

  /// No description provided for @wsMainCheckout.
  ///
  /// In en, this message translates to:
  /// **'Main checkout'**
  String get wsMainCheckout;

  /// No description provided for @wsDeleteBranch.
  ///
  /// In en, this message translates to:
  /// **'Also delete branch {branch}'**
  String wsDeleteBranch(String branch);

  /// No description provided for @wsRemoveWorktreeBaseDeleteBranch.
  ///
  /// In en, this message translates to:
  /// **'Its checkout and branch are deleted and its space closed.'**
  String get wsRemoveWorktreeBaseDeleteBranch;

  /// No description provided for @wsRenameAgent.
  ///
  /// In en, this message translates to:
  /// **'Rename agent'**
  String get wsRenameAgent;

  /// No description provided for @newChooseMachine.
  ///
  /// In en, this message translates to:
  /// **'Choose machine'**
  String get newChooseMachine;

  /// No description provided for @newChooseSpace.
  ///
  /// In en, this message translates to:
  /// **'Choose space'**
  String get newChooseSpace;

  /// No description provided for @newParentFolder.
  ///
  /// In en, this message translates to:
  /// **'Parent folder'**
  String get newParentFolder;

  /// No description provided for @newHideHiddenFolders.
  ///
  /// In en, this message translates to:
  /// **'Hide hidden folders'**
  String get newHideHiddenFolders;

  /// No description provided for @newShowHiddenFolders.
  ///
  /// In en, this message translates to:
  /// **'Show hidden folders'**
  String get newShowHiddenFolders;

  /// No description provided for @newFilterOrPath.
  ///
  /// In en, this message translates to:
  /// **'Filter or enter path'**
  String get newFilterOrPath;

  /// No description provided for @newGoToHome.
  ///
  /// In en, this message translates to:
  /// **'Go to ~'**
  String get newGoToHome;

  /// No description provided for @newOpenPath.
  ///
  /// In en, this message translates to:
  /// **'Open {path}'**
  String newOpenPath(String path);

  /// No description provided for @newNoSubfolders.
  ///
  /// In en, this message translates to:
  /// **'No subfolders'**
  String get newNoSubfolders;

  /// No description provided for @newNoMatchingFolders.
  ///
  /// In en, this message translates to:
  /// **'No matching folders'**
  String get newNoMatchingFolders;

  /// No description provided for @newCreateIn.
  ///
  /// In en, this message translates to:
  /// **'Create in {folder}'**
  String newCreateIn(String folder);

  /// No description provided for @composerMoreModels.
  ///
  /// In en, this message translates to:
  /// **'More models'**
  String get composerMoreModels;

  /// No description provided for @composerRefreshModels.
  ///
  /// In en, this message translates to:
  /// **'Refresh models'**
  String get composerRefreshModels;

  /// No description provided for @composerMoreInTerminal.
  ///
  /// In en, this message translates to:
  /// **'More in terminal…'**
  String get composerMoreInTerminal;

  /// No description provided for @composerEffort.
  ///
  /// In en, this message translates to:
  /// **'Effort'**
  String get composerEffort;

  /// No description provided for @composerMaxSessionOnly.
  ///
  /// In en, this message translates to:
  /// **'Max is for this session only'**
  String get composerMaxSessionOnly;

  /// No description provided for @composerModelAndMaxNote.
  ///
  /// In en, this message translates to:
  /// **'Model also for new sessions. Max is for this session only'**
  String get composerModelAndMaxNote;

  /// No description provided for @composerDefaultNewSessions.
  ///
  /// In en, this message translates to:
  /// **'Also your default for new sessions'**
  String get composerDefaultNewSessions;

  /// No description provided for @composerUseModel.
  ///
  /// In en, this message translates to:
  /// **'Use {model}'**
  String composerUseModel(String model);

  /// No description provided for @composerTasks.
  ///
  /// In en, this message translates to:
  /// **'Tasks'**
  String get composerTasks;

  /// No description provided for @terminalStopReading.
  ///
  /// In en, this message translates to:
  /// **'Stop reading'**
  String get terminalStopReading;

  /// No description provided for @terminalReadAloud.
  ///
  /// In en, this message translates to:
  /// **'Read aloud'**
  String get terminalReadAloud;

  /// No description provided for @terminalStopReadingReplies.
  ///
  /// In en, this message translates to:
  /// **'Stop reading replies aloud'**
  String get terminalStopReadingReplies;

  /// No description provided for @terminalChanges.
  ///
  /// In en, this message translates to:
  /// **'Changes'**
  String get terminalChanges;

  /// No description provided for @terminalNewTab.
  ///
  /// In en, this message translates to:
  /// **'New tab'**
  String get terminalNewTab;

  /// No description provided for @terminalWaitModelSwitch.
  ///
  /// In en, this message translates to:
  /// **'Wait until the model has been switched'**
  String get terminalWaitModelSwitch;

  /// No description provided for @terminalAnswerFirst.
  ///
  /// In en, this message translates to:
  /// **'Answer what the agent is asking first'**
  String get terminalAnswerFirst;

  /// No description provided for @terminalWaitQueuedFirst.
  ///
  /// In en, this message translates to:
  /// **'Send or dismiss the messages still waiting first'**
  String get terminalWaitQueuedFirst;

  /// No description provided for @terminalNothingChanged.
  ///
  /// In en, this message translates to:
  /// **'Nothing changed since the last commit'**
  String get terminalNothingChanged;

  /// No description provided for @terminalCommentOnFile.
  ///
  /// In en, this message translates to:
  /// **'Comment on file'**
  String get terminalCommentOnFile;

  /// No description provided for @terminalOpenPane.
  ///
  /// In en, this message translates to:
  /// **'Open pane'**
  String get terminalOpenPane;

  /// No description provided for @terminalOpenTab.
  ///
  /// In en, this message translates to:
  /// **'Open tab'**
  String get terminalOpenTab;

  /// No description provided for @terminalRenamePane.
  ///
  /// In en, this message translates to:
  /// **'Rename pane'**
  String get terminalRenamePane;

  /// No description provided for @terminalRenameTab.
  ///
  /// In en, this message translates to:
  /// **'Rename tab'**
  String get terminalRenameTab;

  /// No description provided for @terminalTabName.
  ///
  /// In en, this message translates to:
  /// **'Tab name'**
  String get terminalTabName;

  /// No description provided for @terminalMoveLeft.
  ///
  /// In en, this message translates to:
  /// **'Move left'**
  String get terminalMoveLeft;

  /// No description provided for @terminalMoveRight.
  ///
  /// In en, this message translates to:
  /// **'Move right'**
  String get terminalMoveRight;

  /// No description provided for @terminalClosePane.
  ///
  /// In en, this message translates to:
  /// **'Close pane'**
  String get terminalClosePane;

  /// No description provided for @terminalCloseTab.
  ///
  /// In en, this message translates to:
  /// **'Close tab'**
  String get terminalCloseTab;

  /// No description provided for @terminalQuestionNotSent.
  ///
  /// In en, this message translates to:
  /// **'Not sent: the terminal isn\'t ready, or the question was already answered'**
  String get terminalQuestionNotSent;

  /// No description provided for @terminalShowTerminal.
  ///
  /// In en, this message translates to:
  /// **'Show terminal'**
  String get terminalShowTerminal;

  /// No description provided for @terminalShowAsChat.
  ///
  /// In en, this message translates to:
  /// **'Show as chat'**
  String get terminalShowAsChat;

  /// No description provided for @terminalBackToLive.
  ///
  /// In en, this message translates to:
  /// **'Back to live'**
  String get terminalBackToLive;

  /// No description provided for @terminalShowFewer.
  ///
  /// In en, this message translates to:
  /// **'Show fewer'**
  String get terminalShowFewer;

  /// No description provided for @terminalMoreCount.
  ///
  /// In en, this message translates to:
  /// **'{count} more'**
  String terminalMoreCount(int count);

  /// No description provided for @terminalMessageBox.
  ///
  /// In en, this message translates to:
  /// **'Message box'**
  String get terminalMessageBox;

  /// No description provided for @terminalHideKeyboard.
  ///
  /// In en, this message translates to:
  /// **'Hide keyboard'**
  String get terminalHideKeyboard;

  /// No description provided for @terminalKeyboard.
  ///
  /// In en, this message translates to:
  /// **'Keyboard'**
  String get terminalKeyboard;

  /// No description provided for @terminalControlKeys.
  ///
  /// In en, this message translates to:
  /// **'Control keys'**
  String get terminalControlKeys;

  /// No description provided for @terminalAttachFile.
  ///
  /// In en, this message translates to:
  /// **'Attach file'**
  String get terminalAttachFile;

  /// No description provided for @terminalFirstLines.
  ///
  /// In en, this message translates to:
  /// **'The first {shown} of {total} lines'**
  String terminalFirstLines(int shown, int total);

  /// No description provided for @fileNoLongerThere.
  ///
  /// In en, this message translates to:
  /// **'No longer there'**
  String get fileNoLongerThere;

  /// No description provided for @attachRemove.
  ///
  /// In en, this message translates to:
  /// **'Remove {name}'**
  String attachRemove(String name);

  /// No description provided for @attachCantShowImage.
  ///
  /// In en, this message translates to:
  /// **'Can\'t show this image'**
  String get attachCantShowImage;

  /// No description provided for @chatNewFile.
  ///
  /// In en, this message translates to:
  /// **'New file'**
  String get chatNewFile;

  /// No description provided for @chatNewCount.
  ///
  /// In en, this message translates to:
  /// **'{count} new'**
  String chatNewCount(int count);

  /// No description provided for @chatToLatest.
  ///
  /// In en, this message translates to:
  /// **'To the latest'**
  String get chatToLatest;

  /// No description provided for @chatRunningInBackground.
  ///
  /// In en, this message translates to:
  /// **'Running in the background'**
  String get chatRunningInBackground;

  /// No description provided for @chatAgentNeedsYou.
  ///
  /// In en, this message translates to:
  /// **'{agent} needs you'**
  String chatAgentNeedsYou(String agent);

  /// No description provided for @chatAskingInTerminal.
  ///
  /// In en, this message translates to:
  /// **'It is asking something in its terminal.'**
  String get chatAskingInTerminal;

  /// No description provided for @chatYourMessages.
  ///
  /// In en, this message translates to:
  /// **'Your messages'**
  String get chatYourMessages;

  /// No description provided for @chatImageCount.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 image} other{{count} images}}'**
  String chatImageCount(int count);

  /// No description provided for @chatShowAllChars.
  ///
  /// In en, this message translates to:
  /// **'Show all {count} characters'**
  String chatShowAllChars(int count);

  /// No description provided for @chatWaitingToRead.
  ///
  /// In en, this message translates to:
  /// **'Waiting for {agent} to read it'**
  String chatWaitingToRead(String agent);

  /// No description provided for @chatCode.
  ///
  /// In en, this message translates to:
  /// **'Code'**
  String get chatCode;

  /// No description provided for @chatNoResultYet.
  ///
  /// In en, this message translates to:
  /// **'No result yet'**
  String get chatNoResultYet;

  /// No description provided for @chatNoOutput.
  ///
  /// In en, this message translates to:
  /// **'No output'**
  String get chatNoOutput;

  /// No description provided for @chatCopyCommand.
  ///
  /// In en, this message translates to:
  /// **'Copy command'**
  String get chatCopyCommand;

  /// No description provided for @chatCopyOutput.
  ///
  /// In en, this message translates to:
  /// **'Copy output'**
  String get chatCopyOutput;

  /// No description provided for @chatCommand.
  ///
  /// In en, this message translates to:
  /// **'Command'**
  String get chatCommand;

  /// No description provided for @chatOutput.
  ///
  /// In en, this message translates to:
  /// **'Output'**
  String get chatOutput;

  /// No description provided for @chatPlan.
  ///
  /// In en, this message translates to:
  /// **'Plan'**
  String get chatPlan;

  /// No description provided for @chatNotAccepted.
  ///
  /// In en, this message translates to:
  /// **'Not accepted'**
  String get chatNotAccepted;

  /// No description provided for @chatCopyPlan.
  ///
  /// In en, this message translates to:
  /// **'Copy plan'**
  String get chatCopyPlan;

  /// No description provided for @chatShowWholePlan.
  ///
  /// In en, this message translates to:
  /// **'Show whole plan'**
  String get chatShowWholePlan;

  /// No description provided for @chatFromPeer.
  ///
  /// In en, this message translates to:
  /// **'From {peer}'**
  String chatFromPeer(String peer);

  /// No description provided for @chatFromAnotherAgent.
  ///
  /// In en, this message translates to:
  /// **'From another agent'**
  String get chatFromAnotherAgent;

  /// No description provided for @chatToPeer.
  ///
  /// In en, this message translates to:
  /// **'To {peer}'**
  String chatToPeer(String peer);

  /// No description provided for @chatToAnotherAgent.
  ///
  /// In en, this message translates to:
  /// **'To another agent'**
  String get chatToAnotherAgent;

  /// No description provided for @chatReadFiles.
  ///
  /// In en, this message translates to:
  /// **'Read {count, plural, =1{1 file} other{{count} files}}'**
  String chatReadFiles(int count);

  /// No description provided for @chatCommandsCount.
  ///
  /// In en, this message translates to:
  /// **'{count} commands'**
  String chatCommandsCount(int count);

  /// No description provided for @chatFailedCount.
  ///
  /// In en, this message translates to:
  /// **'{count} failed'**
  String chatFailedCount(int count);

  /// No description provided for @chatTypeAnswerHint.
  ///
  /// In en, this message translates to:
  /// **'Type your answer…'**
  String get chatTypeAnswerHint;

  /// No description provided for @notifAgentsNeedYou.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 agent needs you} other{{count} agents need you}}'**
  String notifAgentsNeedYou(int count);

  /// No description provided for @notifAgentsWorking.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 agent working} other{{count} agents working}}'**
  String notifAgentsWorking(int count);

  /// No description provided for @notifAgentsMonitoring.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 agent monitoring} other{{count} agents monitoring}}'**
  String notifAgentsMonitoring(int count);

  /// No description provided for @notifNoAgentsRunning.
  ///
  /// In en, this message translates to:
  /// **'No agents running'**
  String get notifNoAgentsRunning;

  /// No description provided for @notifAllAgentsIdle.
  ///
  /// In en, this message translates to:
  /// **'All agents idle'**
  String get notifAllAgentsIdle;

  /// No description provided for @notifReconnecting.
  ///
  /// In en, this message translates to:
  /// **'reconnecting…'**
  String get notifReconnecting;

  /// No description provided for @notifAnAgent.
  ///
  /// In en, this message translates to:
  /// **'An agent'**
  String get notifAnAgent;

  /// No description provided for @notifWhoNeedsYou.
  ///
  /// In en, this message translates to:
  /// **'{who} needs you'**
  String notifWhoNeedsYou(String who);

  /// No description provided for @notifWhoFinished.
  ///
  /// In en, this message translates to:
  /// **'{who} finished'**
  String notifWhoFinished(String who);

  /// No description provided for @notifSummaryNeedsYou.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 needs you} other{{count} need you}}'**
  String notifSummaryNeedsYou(int count);

  /// No description provided for @notifSummaryWorking.
  ///
  /// In en, this message translates to:
  /// **'{count} working'**
  String notifSummaryWorking(int count);

  /// No description provided for @notifSummaryMonitoring.
  ///
  /// In en, this message translates to:
  /// **'{count} monitoring'**
  String notifSummaryMonitoring(int count);

  /// No description provided for @notifSummaryIdle.
  ///
  /// In en, this message translates to:
  /// **'{count} idle'**
  String notifSummaryIdle(int count);

  /// No description provided for @notifNoAgents.
  ///
  /// In en, this message translates to:
  /// **'No agents'**
  String get notifNoAgents;

  /// No description provided for @hibernateSection.
  ///
  /// In en, this message translates to:
  /// **'Hibernated'**
  String get hibernateSection;

  /// No description provided for @hibernateAction.
  ///
  /// In en, this message translates to:
  /// **'Hibernate'**
  String get hibernateAction;

  /// No description provided for @hibernateWake.
  ///
  /// In en, this message translates to:
  /// **'Wake'**
  String get hibernateWake;

  /// No description provided for @hibernateWaking.
  ///
  /// In en, this message translates to:
  /// **'Waking…'**
  String get hibernateWaking;

  /// No description provided for @hibernateOpenWithoutWaking.
  ///
  /// In en, this message translates to:
  /// **'Open without waking'**
  String get hibernateOpenWithoutWaking;

  /// No description provided for @hibernateForget.
  ///
  /// In en, this message translates to:
  /// **'Forget'**
  String get hibernateForget;

  /// No description provided for @hibernateBeforeRestart.
  ///
  /// In en, this message translates to:
  /// **'before restart'**
  String get hibernateBeforeRestart;

  /// No description provided for @hibernateJustNow.
  ///
  /// In en, this message translates to:
  /// **'just now'**
  String get hibernateJustNow;

  /// No description provided for @hibernateAgo.
  ///
  /// In en, this message translates to:
  /// **'Hibernated {when}'**
  String hibernateAgo(String when);

  /// No description provided for @hibernateWhenIdleFor.
  ///
  /// In en, this message translates to:
  /// **'Hibernate when idle for'**
  String get hibernateWhenIdleFor;

  /// No description provided for @hibernateOff.
  ///
  /// In en, this message translates to:
  /// **'Off'**
  String get hibernateOff;

  /// No description provided for @terminalReadRepliesAloud.
  ///
  /// In en, this message translates to:
  /// **'Read replies aloud'**
  String get terminalReadRepliesAloud;

  /// No description provided for @terminalCloseSpace.
  ///
  /// In en, this message translates to:
  /// **'Close space'**
  String get terminalCloseSpace;

  /// No description provided for @homeNoAgentOpen.
  ///
  /// In en, this message translates to:
  /// **'No agent open'**
  String get homeNoAgentOpen;

  /// No description provided for @homeNoAgentOpenBody.
  ///
  /// In en, this message translates to:
  /// **'Pick one to see its terminal.'**
  String get homeNoAgentOpenBody;

  /// No description provided for @homeNoResults.
  ///
  /// In en, this message translates to:
  /// **'No results'**
  String get homeNoResults;

  /// No description provided for @homeNothingMatches.
  ///
  /// In en, this message translates to:
  /// **'Nothing matches \"{query}\".'**
  String homeNothingMatches(String query);

  /// No description provided for @homeTabs.
  ///
  /// In en, this message translates to:
  /// **'Tabs'**
  String get homeTabs;

  /// No description provided for @homePaneClosed.
  ///
  /// In en, this message translates to:
  /// **'Pane closed'**
  String get homePaneClosed;

  /// No description provided for @homeTabClosed.
  ///
  /// In en, this message translates to:
  /// **'Tab closed'**
  String get homeTabClosed;

  /// No description provided for @wsNewSpaceThere.
  ///
  /// In en, this message translates to:
  /// **'New space there'**
  String get wsNewSpaceThere;

  /// No description provided for @wsBranchCommitsLost.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 commit is only on this branch and is lost for good.} other{{count} commits are only on this branch and are lost for good.}}'**
  String wsBranchCommitsLost(int count);

  /// No description provided for @wsBranchCommitsUnknown.
  ///
  /// In en, this message translates to:
  /// **'Any commits only on this branch are lost for good.'**
  String get wsBranchCommitsUnknown;

  /// No description provided for @usageTitle.
  ///
  /// In en, this message translates to:
  /// **'Usage and quotas'**
  String get usageTitle;

  /// No description provided for @usageUpdated.
  ///
  /// In en, this message translates to:
  /// **'updated {ago} ago'**
  String usageUpdated(String ago);

  /// No description provided for @usageLastGood.
  ///
  /// In en, this message translates to:
  /// **'last good reading {ago} ago'**
  String usageLastGood(String ago);

  /// No description provided for @usageOtherModels.
  ///
  /// In en, this message translates to:
  /// **'Other models'**
  String get usageOtherModels;

  /// No description provided for @usageUsed.
  ///
  /// In en, this message translates to:
  /// **'{percent}% used'**
  String usageUsed(int percent);

  /// No description provided for @usageExpired.
  ///
  /// In en, this message translates to:
  /// **'Reset, not read since'**
  String get usageExpired;

  /// No description provided for @usageResets.
  ///
  /// In en, this message translates to:
  /// **'Resets {when}'**
  String usageResets(String when);

  /// No description provided for @usageNoLimits.
  ///
  /// In en, this message translates to:
  /// **'No active rate limits recorded for this agent.'**
  String get usageNoLimits;

  /// No description provided for @usageToday.
  ///
  /// In en, this message translates to:
  /// **'Today: {what}'**
  String usageToday(String what);

  /// No description provided for @usageWeek.
  ///
  /// In en, this message translates to:
  /// **'7 days: {what}'**
  String usageWeek(String what);

  /// No description provided for @terminalFilesCount.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 file} other{{count} files}}'**
  String terminalFilesCount(int count);

  /// No description provided for @terminalBinaryFile.
  ///
  /// In en, this message translates to:
  /// **'Binary file'**
  String get terminalBinaryFile;

  /// No description provided for @terminalNoLineChanges.
  ///
  /// In en, this message translates to:
  /// **'No changes to its lines'**
  String get terminalNoLineChanges;

  /// No description provided for @terminalQuote.
  ///
  /// In en, this message translates to:
  /// **'Quote {ref}'**
  String terminalQuote(String ref);

  /// No description provided for @terminalPaneName.
  ///
  /// In en, this message translates to:
  /// **'Pane name'**
  String get terminalPaneName;

  /// No description provided for @terminalTabNumber.
  ///
  /// In en, this message translates to:
  /// **'Tab {n}'**
  String terminalTabNumber(String n);

  /// No description provided for @terminalStartingHint.
  ///
  /// In en, this message translates to:
  /// **'If this takes long, the agent may be asking something first, such as whether to trust the folder.'**
  String get terminalStartingHint;

  /// No description provided for @terminalAnswerAbove.
  ///
  /// In en, this message translates to:
  /// **'Answer above, or send a message instead'**
  String get terminalAnswerAbove;

  /// No description provided for @terminalQuestionDismissFailed.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t close the question — queued until you answer or cancel it in the terminal'**
  String get terminalQuestionDismissFailed;

  /// No description provided for @terminalAnswerInTerminal.
  ///
  /// In en, this message translates to:
  /// **'Answer in the terminal first'**
  String get terminalAnswerInTerminal;

  /// No description provided for @terminalMessageTo.
  ///
  /// In en, this message translates to:
  /// **'Message {agent}…'**
  String terminalMessageTo(String agent);

  /// No description provided for @terminalMessageTerminal.
  ///
  /// In en, this message translates to:
  /// **'Message terminal…'**
  String get terminalMessageTerminal;

  /// No description provided for @terminalModel.
  ///
  /// In en, this message translates to:
  /// **'Model'**
  String get terminalModel;

  /// No description provided for @terminalModelAndEffort.
  ///
  /// In en, this message translates to:
  /// **'Model and effort'**
  String get terminalModelAndEffort;

  /// No description provided for @chatNotOnPhone.
  ///
  /// In en, this message translates to:
  /// **'Not on this phone yet'**
  String get chatNotOnPhone;

  /// No description provided for @chatNotOnPhoneBody.
  ///
  /// In en, this message translates to:
  /// **'This chat will show as soon as its computer answers, and is then kept here to read without a connection.'**
  String get chatNotOnPhoneBody;

  /// No description provided for @chatCantShow.
  ///
  /// In en, this message translates to:
  /// **'Can\'t show this chat'**
  String get chatCantShow;

  /// No description provided for @chatNew.
  ///
  /// In en, this message translates to:
  /// **'New conversation'**
  String get chatNew;

  /// No description provided for @chatNewBody.
  ///
  /// In en, this message translates to:
  /// **'What you and {agent} say will show here.'**
  String chatNewBody(String agent);

  /// No description provided for @chatStartingNew.
  ///
  /// In en, this message translates to:
  /// **'Starting new conversation…'**
  String get chatStartingNew;

  /// No description provided for @chatNotUpdating.
  ///
  /// In en, this message translates to:
  /// **'Not updating: what you see may be behind.'**
  String get chatNotUpdating;

  /// No description provided for @chatConnectForEarlier.
  ///
  /// In en, this message translates to:
  /// **'Connect to load earlier messages'**
  String get chatConnectForEarlier;

  /// No description provided for @chatLoadEarlier.
  ///
  /// In en, this message translates to:
  /// **'Load earlier messages'**
  String get chatLoadEarlier;

  /// No description provided for @chatSent.
  ///
  /// In en, this message translates to:
  /// **'Sent'**
  String get chatSent;

  /// No description provided for @chatWaitingForConnection.
  ///
  /// In en, this message translates to:
  /// **'Waiting for a connection'**
  String get chatWaitingForConnection;

  /// No description provided for @terminalSendsLater.
  ///
  /// In en, this message translates to:
  /// **'Not connected: it sends when it\'s back'**
  String get terminalSendsLater;

  /// No description provided for @terminalCommandOffline.
  ///
  /// In en, this message translates to:
  /// **'Commands need a connection'**
  String get terminalCommandOffline;

  /// No description provided for @chatNotConfirmed.
  ///
  /// In en, this message translates to:
  /// **'Not confirmed yet. Check the terminal before sending it again.'**
  String get chatNotConfirmed;

  /// No description provided for @chatImage.
  ///
  /// In en, this message translates to:
  /// **'Image'**
  String get chatImage;

  /// No description provided for @chatYouRan.
  ///
  /// In en, this message translates to:
  /// **'You ran'**
  String get chatYouRan;

  /// No description provided for @chatInBackground.
  ///
  /// In en, this message translates to:
  /// **'In the background'**
  String get chatInBackground;

  /// No description provided for @chatFailedInBackground.
  ///
  /// In en, this message translates to:
  /// **'Failed in the background'**
  String get chatFailedInBackground;

  /// No description provided for @chatStopped.
  ///
  /// In en, this message translates to:
  /// **'Stopped'**
  String get chatStopped;

  /// No description provided for @chatStopping.
  ///
  /// In en, this message translates to:
  /// **'Stopping…'**
  String get chatStopping;

  /// No description provided for @chatWentToBackground.
  ///
  /// In en, this message translates to:
  /// **'Went to the background'**
  String get chatWentToBackground;

  /// No description provided for @chatInBackgroundHow.
  ///
  /// In en, this message translates to:
  /// **'In the background: {how}'**
  String chatInBackgroundHow(String how);

  /// No description provided for @chatRewound.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{Rewound: 1 entry left behind} other{Rewound: {count} entries left behind}}'**
  String chatRewound(int count);

  /// No description provided for @hibernateNote.
  ///
  /// In en, this message translates to:
  /// **'Claude Code agents left idle quit to free memory, and wake with their conversation. Works while this app is running and connected; pinned agents are left alone.'**
  String get hibernateNote;

  /// No description provided for @notifReply.
  ///
  /// In en, this message translates to:
  /// **'Reply'**
  String get notifReply;

  /// No description provided for @notifMessage.
  ///
  /// In en, this message translates to:
  /// **'Message'**
  String get notifMessage;

  /// No description provided for @notifDisconnect.
  ///
  /// In en, this message translates to:
  /// **'Disconnect'**
  String get notifDisconnect;

  /// No description provided for @notifChannelBlocked.
  ///
  /// In en, this message translates to:
  /// **'Agent needs you'**
  String get notifChannelBlocked;

  /// No description provided for @notifChannelFinished.
  ///
  /// In en, this message translates to:
  /// **'Agent finished'**
  String get notifChannelFinished;

  /// No description provided for @notifChannelStatus.
  ///
  /// In en, this message translates to:
  /// **'Connection'**
  String get notifChannelStatus;

  /// No description provided for @notifChannelFiles.
  ///
  /// In en, this message translates to:
  /// **'Files from agents'**
  String get notifChannelFiles;

  /// No description provided for @hibernateAgoMinutes.
  ///
  /// In en, this message translates to:
  /// **'{count}m ago'**
  String hibernateAgoMinutes(int count);

  /// No description provided for @hibernateAgoHours.
  ///
  /// In en, this message translates to:
  /// **'{count}h ago'**
  String hibernateAgoHours(int count);

  /// No description provided for @hibernateAgoDays.
  ///
  /// In en, this message translates to:
  /// **'{count}d ago'**
  String hibernateAgoDays(int count);

  /// No description provided for @chatAgentAsking.
  ///
  /// In en, this message translates to:
  /// **'{agent} is asking'**
  String chatAgentAsking(String agent);

  /// No description provided for @chatRailPosition.
  ///
  /// In en, this message translates to:
  /// **'{current} of {total}'**
  String chatRailPosition(int current, int total);

  /// No description provided for @chatImageAlt.
  ///
  /// In en, this message translates to:
  /// **'image'**
  String get chatImageAlt;

  /// No description provided for @terminalCantOpen.
  ///
  /// In en, this message translates to:
  /// **'Can\'t open {path}'**
  String terminalCantOpen(String path);

  /// No description provided for @terminalCantReach.
  ///
  /// In en, this message translates to:
  /// **'Can\'t reach {machine}'**
  String terminalCantReach(String machine);

  /// No description provided for @usageShortly.
  ///
  /// In en, this message translates to:
  /// **'shortly'**
  String get usageShortly;

  /// No description provided for @usageInDaysHours.
  ///
  /// In en, this message translates to:
  /// **'in {days}d {hours}h'**
  String usageInDaysHours(int days, int hours);

  /// No description provided for @usageInHoursMinutes.
  ///
  /// In en, this message translates to:
  /// **'in {hours}h {minutes}m'**
  String usageInHoursMinutes(int hours, int minutes);

  /// No description provided for @usageInMinutes.
  ///
  /// In en, this message translates to:
  /// **'in {minutes}m'**
  String usageInMinutes(int minutes);

  /// No description provided for @usageAheadOfPace.
  ///
  /// In en, this message translates to:
  /// **'ahead of pace'**
  String get usageAheadOfPace;

  /// No description provided for @usageRoomToSpare.
  ///
  /// In en, this message translates to:
  /// **'room to spare'**
  String get usageRoomToSpare;

  /// No description provided for @usageOnPace.
  ///
  /// In en, this message translates to:
  /// **'on pace'**
  String get usageOnPace;

  /// No description provided for @usagePctLeft.
  ///
  /// In en, this message translates to:
  /// **'{pct}% left'**
  String usagePctLeft(int pct);

  /// No description provided for @usageTokens.
  ///
  /// In en, this message translates to:
  /// **'tokens'**
  String get usageTokens;

  /// No description provided for @usagePrompts.
  ///
  /// In en, this message translates to:
  /// **'prompts'**
  String get usagePrompts;

  /// No description provided for @usageMonth.
  ///
  /// In en, this message translates to:
  /// **'month {amount}'**
  String usageMonth(String amount);

  /// No description provided for @settingsDecreaseFontSize.
  ///
  /// In en, this message translates to:
  /// **'Decrease font size'**
  String get settingsDecreaseFontSize;

  /// No description provided for @settingsIncreaseFontSize.
  ///
  /// In en, this message translates to:
  /// **'Increase font size'**
  String get settingsIncreaseFontSize;

  /// No description provided for @settingsAccentColor.
  ///
  /// In en, this message translates to:
  /// **'Accent colour'**
  String get settingsAccentColor;

  /// No description provided for @spaceInfo.
  ///
  /// In en, this message translates to:
  /// **'Space info'**
  String get spaceInfo;

  /// No description provided for @spaceChangeIcon.
  ///
  /// In en, this message translates to:
  /// **'Change icon'**
  String get spaceChangeIcon;

  /// No description provided for @spaceChooseImage.
  ///
  /// In en, this message translates to:
  /// **'Choose image'**
  String get spaceChooseImage;

  /// No description provided for @spaceChooseEmoji.
  ///
  /// In en, this message translates to:
  /// **'Choose emoji'**
  String get spaceChooseEmoji;

  /// No description provided for @spaceResetIcon.
  ///
  /// In en, this message translates to:
  /// **'Reset icon'**
  String get spaceResetIcon;
}

class _AppLocalizationsDelegate
    extends LocalizationsDelegate<AppLocalizations> {
  const _AppLocalizationsDelegate();

  @override
  Future<AppLocalizations> load(Locale locale) {
    return SynchronousFuture<AppLocalizations>(lookupAppLocalizations(locale));
  }

  @override
  bool isSupported(Locale locale) =>
      <String>['ca', 'de', 'en', 'es'].contains(locale.languageCode);

  @override
  bool shouldReload(_AppLocalizationsDelegate old) => false;
}

AppLocalizations lookupAppLocalizations(Locale locale) {
  // Lookup logic when only language code is specified.
  switch (locale.languageCode) {
    case 'ca':
      return AppLocalizationsCa();
    case 'de':
      return AppLocalizationsDe();
    case 'en':
      return AppLocalizationsEn();
    case 'es':
      return AppLocalizationsEs();
  }

  throw FlutterError(
      'AppLocalizations.delegate failed to load unsupported locale "$locale". This is likely '
      'an issue with the localizations generation tool. Please file an issue '
      'on GitHub with a reproducible sample app and the gen-l10n configuration '
      'that was used.');
}
