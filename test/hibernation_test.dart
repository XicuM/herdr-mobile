import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_mobile/l10n/generated/app_localizations_en.dart';
import 'package:herdr_mobile/models/session.dart';
import 'package:herdr_mobile/services/herdr_client.dart';
import 'package:herdr_mobile/ui/screens/agents_home_screen.dart';

void main() {
  group('hibernatedCommand', () {
    test('uses explicit hibernate.cmd when present', () {
      expect(
        HerdrClientService.hibernatedCommand({
          'hibernate.cmd': 'claude --model opus --resume abc-123',
          'resume.agent': 'codex',
          'resume.session': 'ignored',
        }),
        'claude --model opus --resume abc-123',
      );
    });

    test('reconstructs resume command for all supported agents', () {
      expect(
        HerdrClientService.hibernatedCommand({
          'resume.agent': 'claude',
          'resume.session': 'sess-1',
          'resume.args': '--dangerously-skip-permissions',
        }),
        'claude --dangerously-skip-permissions --resume sess-1',
      );
      expect(
        HerdrClientService.hibernatedCommand({
          'resume.agent': 'codex',
          'resume.session': 'codex_42',
          'resume.args': '',
        }),
        'codex resume codex_42',
      );
      expect(
        HerdrClientService.hibernatedCommand({
          'resume.agent': 'agy',
          'resume.session': 'conv-99',
        }),
        'agy --conversation conv-99',
      );
      expect(
        HerdrClientService.hibernatedCommand({
          'resume.agent': 'opencode',
          'resume.session': 'oc-7',
          'resume.args': '--model gpt-5',
        }),
        'opencode --model gpt-5 --session oc-7',
      );
    });

    test('rejects unknown agents and unsafe session ids or args', () {
      expect(HerdrClientService.hibernatedCommand(null), isNull);
      expect(HerdrClientService.hibernatedCommand({}), isNull);
      expect(
        HerdrClientService.hibernatedCommand({'resume.agent': 'unknown', 'resume.session': 'a'}),
        isNull,
      );
      expect(
        HerdrClientService.hibernatedCommand({'resume.agent': 'claude', 'resume.session': 'a; rm -rf /'}),
        isNull,
      );
      expect(
        HerdrClientService.hibernatedCommand({
          'resume.agent': 'claude',
          'resume.session': 'ok-1',
          'resume.args': '\$(whoami)',
        }),
        isNull,
      );
    });
  });

  group('SessionSnapshot.hibernatedOf', () {
    test('finds hibernated agent by paneId', () {
      const h = HibernatedAgent(
        paneId: 't7',
        agentKey: 'claude',
        agentName: 'Claude Code',
        command: 'claude --resume abc',
        title: 'Fix login',
        sleepAt: 1000,
      );
      final snap = SessionSnapshot(
        workspaces: const [],
        tabs: const [],
        panes: const [],
        agents: const [],
        hibernated: const [h],
      );
      expect(snap.hibernatedOf('t7')?.title, 'Fix login');
      expect(snap.hibernatedOf('t8'), isNull);
    });
  });

  group('hibernateAgoText', () {
    final l10n = AppLocalizationsEn();

    test('formats restart, just now, minutes, hours, and days', () {
      final now = DateTime.now().millisecondsSinceEpoch;
      expect(hibernateAgoText(l10n, 0), 'before restart');
      expect(hibernateAgoText(l10n, now - 10000), 'just now');
      expect(hibernateAgoText(l10n, now - 5 * 60000), '5m ago');
      expect(hibernateAgoText(l10n, now - 3 * 3600000), '3h ago');
      expect(hibernateAgoText(l10n, now - 2 * 86400000), '2d ago');
    });
  });
}
