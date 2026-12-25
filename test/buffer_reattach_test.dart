import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:xterm/xterm.dart';

void main() {
  // What each reattach does (PtyChannel.connect): drop the scrollback, then the paint brings it again.
  Terminal reattached() {
    final t = Terminal(maxLines: 100)..resize(20, 5);
    for (var i = 0; i < 40; i++) {
      t.write('old $i\r\n');
    }
    t.mainBuffer.clearScrollback();
    return t;
  }

  test('Lines know their row after the scrollback is cleared', () {
    final t = reattached();
    final lines = t.buffer.lines;
    expect([for (var i = 0; i < lines.length; i++) lines[i].index], [for (var i = 0; i < lines.length; i++) i]);
  });

  test('A selection covers the row it was made on after the scrollback is cleared', () {
    final t = reattached();
    final c = TerminalController();
    c.setSelection(t.buffer.createAnchor(0, 1), t.buffer.createAnchor(6, 1));
    expect(c.selection!.begin.y, 1);
    expect(t.buffer.getText(c.selection), 'old 37');
  });

  test('A selection on scrollback that is cleared is gone', () {
    final t = Terminal(maxLines: 100)..resize(20, 5);
    for (var i = 0; i < 40; i++) {
      t.write('old $i\r\n');
    }
    final c = TerminalController();
    c.setSelection(t.buffer.createAnchor(0, 1), t.buffer.createAnchor(5, 1));
    t.mainBuffer.clearScrollback();
    expect(c.selection, isNull);
  });

  test('A new width after the scrollback is cleared keeps the screen', () {
    final t = reattached();
    t.resize(15, 5);
    expect(t.buffer.getText().trimRight(), 'old 36\nold 37\nold 38\nold 39');
    t.write('new');
    expect(t.buffer.getText(), contains('new'));
  });

  for (final (name, seq) in [
    ('scrolling up', '\x1b[2S'),
    ('scrolling down', '\x1b[2T'),
    ('deleting lines', '\x1b[2;1H\x1b[2M'),
    ('inserting lines', '\x1b[2;1H\x1b[2L'),
    ('scrolling in margins', '\x1b[2;4r\x1b[4;1H\n\n\x1b[r'),
    ('a reverse index', '\x1b[H\x1bM'),
  ]) {
    test('Every line can be selected after $name', () {
      final t = Terminal(maxLines: 100)..resize(20, 5);
      t.write('a\r\nb\r\nc\r\nd\r\ne$seq');
      final lines = t.buffer.lines;
      final c = TerminalController();
      for (var i = 0; i < lines.length; i++) {
        c.setSelection(t.buffer.createAnchor(0, i), t.buffer.createAnchor(1, i));
        expect(c.selection?.begin.y, i, reason: 'row $i');
      }
    });
  }

  test('A reused terminal shows the same as a new one', () {
    for (var seed = 0; seed < 300; seed++) {
      final r = Random(seed);
      final used = Terminal(maxLines: 60)..resize(20, 8);
      for (var i = 0; i < r.nextInt(150); i++) {
        used.write('old $i\r\n');
      }
      used.mainBuffer.clearScrollback();
      used.write('\x1b[r\x1b[0m\x1b[2J\x1b[H');
      final fresh = Terminal(maxLines: 60)..resize(20, 8);
      for (var i = 0; i < 80; i++) {
        final n = r.nextInt(4) + 1;
        final op = r.nextInt(12);
        final (w, h) = (r.nextInt(20) + 10, r.nextInt(8) + 4);
        for (final t in [used, fresh]) {
          switch (op) {
            case 0: t.write('\x1b[${n}S');
            case 1: t.write('\x1b[${n}T');
            case 2: t.write('\x1b[${n}M');
            case 3: t.write('\x1b[${n}L');
            case 4: t.write('\x1b[${n}A');
            case 5: t.write('\x1b[1;${n + 2}r');
            case 6: t.write('\x1b[r');
            case 7: t.write('\x1b[3J');
            case 8: t.resize(w, h);
            default: t.write('line $i of some text\r\n' * n);
          }
        }
        final at = 'seed $seed, step $i, op $op';
        expect(used.buffer.getText(), fresh.buffer.getText(), reason: at);
        for (final t in [used, fresh]) {
          for (var y = 0; y < t.buffer.height; y++) {
            expect(t.buffer.lines[y].attached && t.buffer.lines[y].index == y, isTrue, reason: '$at, row $y');
          }
        }
      }
    }
  });

  test('Skipped cells read as spaces, a wide character as one', () {
    final t = Terminal()..resize(30, 5);
    t.write('B\x1b[5Cgap 日本 x');
    expect(t.buffer.lines[0].getText(), 'B     gap 日本 x');
  });

  test('A hyperlink ends with its text, and erasing drops it', () {
    final t = Terminal()..resize(30, 5);
    t.write('\x1b]8;id=1;https://a.b\x1b\\link\x1b]8;;\x1b\\ no');
    expect([for (final x in [0, 3, 4, 6]) t.linkAt(CellOffset(x, 0))], ['https://a.b', 'https://a.b', null, null]);
    t.write('\x1b]8;;https://a.b\x1b\\\x1b[2J');
    expect(t.linkAt(const CellOffset(0, 0)), isNull);
  });
}
