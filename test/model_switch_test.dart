import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_mobile/models/model_switch.dart';
import 'package:herdr_mobile/services/harness_models.dart';

// As Claude Code 2.1.358 draws them, 46 columns wide.
const cached = '''
● ok
▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔
  Switch model?

  Your next response will be slower and use
  more tokens

  This conversation is cached for the
  current model. Switching to Opus 5.6 means
  the full history gets re-read.

  ❯ 1. Yes, switch to Opus 5.6
    2. No, go back

  enter to confirm · esc to cancel
''';
const credits = '''
▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔
  Switch to Fable 5.2?
  Fable 5.2 runs on usage credits, purchased
  separately from your plan.
  You don't have usage credits yet.
  ❯ No, keep my current model
    Request usage credits from your admin
  enter to confirm · esc to cancel
''';

void main() {
  test('reads what Claude asks about a switch, with its own answers', () {
    final p = ModelPrompt.parse(cached)!;
    expect(p.title, 'Switch model?');
    expect(p.body, startsWith('Your next response will be slower and use more tokens\nThis conversation'));
    expect(p.options, ['Yes, switch to Opus 5.6', 'No, go back']);
    expect(p.selected, 0);
    final c = ModelPrompt.parse(credits)!;
    expect(c.title, 'Switch to Fable 5.2?');
    expect(c.options, ['No, keep my current model', 'Request usage credits from your admin']);
    expect(c.selected, 0);
    expect(c.sameAs(p), isFalse);
  });

  test('sees nothing asked elsewhere, or once it is over', () {
    expect(ModelPrompt.parse('❯ /model opus\n  ⎿  Set model to Opus 5.6'), isNull);
    expect(ModelPrompt.parse('● Why\n  Switch model?\n  is a question'), isNull);
    expect(ModelPrompt.parse('$cached\n──────────────────────\n❯ \n──────────────────────'), isNull);
  });

  test('says how it went, and is not taken in by an older switch', () {
    ModelSwitch to(String id, {bool asked = false}) => ModelSwitch(ModelChoice(id: id, label: id), null)..asked = asked;
    expect(to('opus').outcome('  ⎿  Set model to Opus 5.6 and saved as your default for\n     new sessions'), 'Opus 5.6');
    expect(to('sonnet').outcome('  ⎿  Set model to Opus 5.6 and saved as'), isNull);
    expect(to('opus').outcome('                Set model to Opus 5.6'), 'Opus 5.6');
    expect(to('opus', asked: true).outcome('  ⎿  Kept model as Haiku 5.5'), '');
    expect(to('opus').outcome('  ⎿  Kept model as Haiku 5.5'), isNull);
    expect(to('opus').outcome('❯ '), isNull);
  });

  test('an effort switch goes by its own words', () {
    EffortSwitch to(String level, {bool asked = false}) => EffortSwitch(level, null)..asked = asked;
    expect(to('high').outcome('  ⎿  Set effort level to high (saved as your default for new sessions): Compre'), 'high');
    expect(to('max').outcome('  ⎿  Set effort level to max (this session only): Maximum'), 'max');
    expect(to('low').outcome('  ⎿  Set effort level to high (saved'), isNull);
    expect(to('low').outcome('  ⎿  Set model to Opus 5.6'), isNull);
    expect(to('low', asked: true).outcome('  ⎿  Kept effort level as high'), '');
    expect(to('low').outcome('  ⎿  Kept effort level as high'), isNull);
  });

  test('suggests commands by what is typed, recent ones first', () {
    List<String> of(String typed) =>
        HarnessModels.suggest('claude', typed, ['/review', '/clear']).map((c) => c.command).toList();
    expect(of('/').take(3), ['/review', '/clear', '/compact']);
    expect(of('/c'), ['/clear', '/compact', '/cost']);
    expect(of('/mo'), ['/model']);
    expect(of('/compact now'), isEmpty);
    expect(of('hi /c'), isEmpty);
    expect(of(''), isEmpty);
  });
}
