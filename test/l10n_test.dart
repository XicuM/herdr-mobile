import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:herdr_mobile/changelog.dart';
import 'package:herdr_mobile/l10n/l10n.dart';
import 'package:herdr_mobile/main.dart';
import 'package:herdr_mobile/services/herdr_client.dart';
import 'package:herdr_mobile/ui/screens/settings_screen.dart';

void main() {
  test('supportedLocales includes en, es, de, ca', () {
    final codes = AppLocalizations.supportedLocales.map((l) => l.languageCode).toSet();
    expect(codes, containsAll(['en', 'es', 'de', 'ca']));
  });

  test('l10nFor resolves supported locales and falls back to English', () {
    expect(l10nFor(const Locale('en')).settingsTitle, 'Settings');
    expect(l10nFor(const Locale('es')).settingsTitle, 'Ajustes');
    expect(l10nFor(const Locale('de')).settingsTitle, 'Einstellungen');
    expect(l10nFor(const Locale('ca')).settingsTitle, 'Configuració');
    expect(l10nFor(const Locale('es', 'MX')).settingsTitle, 'Ajustes');
    expect(l10nFor(const Locale('ja')).settingsTitle, 'Settings');
  });

  test('setLocale persists app_locale and load restores or clears invalid codes', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();

    final client = HerdrClientService()..load(prefs);
    expect(client.locale, isNull);

    client.setLocale(const Locale('es'));
    await Future<void>.delayed(Duration.zero);
    expect(prefs.getString('app_locale'), 'es');

    final reloaded = HerdrClientService()..load(prefs);
    expect(reloaded.locale, const Locale('es'));
    expect(reloaded.l10n.settingsTitle, 'Ajustes');

    reloaded.setLocale(null);
    await Future<void>.delayed(Duration.zero);
    expect(prefs.getString('app_locale'), isNull);

    await prefs.setString('app_locale', 'xx');
    final invalid = HerdrClientService()..load(prefs);
    expect(invalid.locale, isNull);
  });

  testWidgets('changing language in Settings updates UI immediately', (tester) async {
    SharedPreferences.setMockInitialValues({'last_seen_changelog': changelog.first.$1});
    final prefs = await SharedPreferences.getInstance();
    final client = HerdrClientService()..load(prefs);
    client.setLocale(const Locale('en'));

    await tester.pumpWidget(HerdrMobileApp(client: client));
    await tester.pumpAndSettle();

    // Home screen starts in English.
    expect(find.text('Agents'), findsWidgets);

    // Open Settings -> Language.
    await tester.tap(find.byTooltip('Settings'));
    await tester.pumpAndSettle();
    expect(find.byType(SettingsScreen), findsOneWidget);
    expect(find.text('Language'), findsOneWidget);

    await tester.tap(find.text('Language'));
    await tester.pumpAndSettle();

    // Switch to Spanish.
    await tester.tap(find.text('Español'));
    await tester.pumpAndSettle();
    expect(find.text('Idioma'), findsOneWidget);
    expect(client.locale, const Locale('es'));

    // Switch to German.
    await tester.tap(find.text('Deutsch'));
    await tester.pumpAndSettle();
    expect(find.text('Sprache'), findsOneWidget);
    expect(client.locale, const Locale('de'));

    // Switch to Catalan.
    await tester.tap(find.text('Català'));
    await tester.pumpAndSettle();
    expect(find.text('Idioma'), findsOneWidget);
    expect(client.locale, const Locale('ca'));

    // Switch back to System.
    await tester.tap(find.text('Sistema'));
    await tester.pumpAndSettle();
    expect(client.locale, isNull);
  });
}
