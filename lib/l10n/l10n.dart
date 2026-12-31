import 'dart:ui';

import 'package:flutter/widgets.dart';

import 'generated/app_localizations.dart';
import 'generated/app_localizations_en.dart';

export 'generated/app_localizations.dart';

final _fallbackEn = AppLocalizationsEn();

/// Convenience accessor for localized strings from a [BuildContext].
///
/// Falls back to English when no [AppLocalizations] delegate is mounted
/// (for example in widget tests that pump a screen inside a bare [MaterialApp]).
extension AppLocalizationsX on BuildContext {
  AppLocalizations get l10n => AppLocalizations.of(this) ?? _fallbackEn;
}

/// Resolves [AppLocalizations] for [locale] (or the platform locale when null),
/// matching by language code against [AppLocalizations.supportedLocales] and
/// falling back to English.
AppLocalizations l10nFor(Locale? locale) {
  final target = locale ?? PlatformDispatcher.instance.locale;
  for (final supported in AppLocalizations.supportedLocales) {
    if (supported.languageCode == target.languageCode) {
      return lookupAppLocalizations(supported);
    }
  }
  return _fallbackEn;
}
