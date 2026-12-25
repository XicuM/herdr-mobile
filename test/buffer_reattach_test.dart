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

  for (final (seq, x, y) in [
    ('\x1b[4H', 0, 3),
    ('\x1b[4;H', 0, 3),
    ('\x1b[;6H', 5, 0),
    ('\x1b[4;6H', 5, 3),
    ('\x1b[4f', 0, 3),
    ('\x1b[H', 0, 0),
  ]) {
    test('The cursor goes where ${seq.substring(1)} says', () {
      final t = Terminal()..resize(20, 8);
      t.write('\x1b[3;3H$seq');
      expect((t.buffer.cursorX, t.buffer.cursorY), (x, y));
    });
  }

  test('Margins with no bottom reach the last row', () {
    final t = Terminal()..resize(20, 8);
    t.write('\x1b[2;r');
    expect((t.buffer.marginTop, t.buffer.marginBottom), (1, 7));
  });

  test('Claude Code\'s first screen keeps its rows', () {
    final t = Terminal()..resize(20, 8);
    t.write('\x1b[?1049h\x1b[2J\x1b[H\x1b[2;3Htitle\x1b[5H-----\r\x1b[B> try\r\x1b[B-----\r\x1b[B  auto\x1b[6;3H');
    expect([for (var i = 0; i < 8; i++) t.buffer.lines[i].getText().trimRight()],
        ['', '  title', '', '', '-----', '> try', '-----', '  auto']);
  });

  test('SGR 22 clears both bold and faint', () {
    final t = Terminal()..resize(20, 5);
    t.write('\x1b[1;2mhi\x1b[22mbye');
    final a = t.buffer.lines[0].getAttributes(0);
    final b = t.buffer.lines[0].getAttributes(2);
    expect(a & (CellFlags.bold | CellFlags.faint), CellFlags.bold | CellFlags.faint);
    expect(b & (CellFlags.bold | CellFlags.faint), 0);
  });

  test('SGR 58/59 are skipped without leaking and truncated SGR 38 does not throw', () {
    final t = Terminal()..resize(20, 5);
    t.write('\x1b[1;58;2;255;0;0mA\x1b[58;5;196mB\x1b[59mC\x1b[38;2;1mD');
    expect(t.buffer.lines[0].getText().trimRight(), 'ABCD');
    for (var x = 0; x < 3; x++) {
      final attrs = t.buffer.lines[0].getAttributes(x);
      expect(attrs & CellFlags.bold, isNonZero, reason: 'col $x');
      expect(attrs & (CellFlags.faint | CellFlags.blink), 0, reason: 'col $x');
    }
  });

  test('Zero-width characters do not advance the cursor', () {
    final t = Terminal()..resize(20, 5);
    t.write('a\u0301b\uFE0Fc');
    expect(t.buffer.lines[0].getText().trimRight(), 'abc');
    expect(t.buffer.cursorX, 3);
  });

  test('Wide characters at the right edge wrap before writing', () {
    final t = Terminal()..resize(5, 3);
    t.write('abcd日');
    expect(t.buffer.lines[0].getText().trimRight(), 'abcd');
    expect(t.buffer.lines[1].getText().trimRight(), '日');
  });

  test('DECAWM off stops wrapping at the right edge', () {
    final t = Terminal()..resize(5, 3);
    t.write('\x1b[?7labcdefg');
    expect(t.buffer.lines[0].getText().trimRight(), 'abcdg');
    expect(t.buffer.lines[1].getText().trimRight(), '');
  });

  test('CSI 6 n reports 1-based cursor position', () {
    String? sent;
    final t = Terminal(onOutput: (d) => sent = d)..resize(20, 8);
    t.write('\x1b[4;7H\x1b[6n');
    expect(sent, '\x1b[4;7R');
  });

  test('CSI s/u save and restore cursor while CSI > 1 u is ignored', () {
    final t = Terminal()..resize(20, 8);
    t.write('\x1b[3;5H\x1b[s\x1b[6;9H\x1b[>1u');
    expect((t.buffer.cursorX, t.buffer.cursorY), (8, 5));
    t.write('\x1b[u');
    expect((t.buffer.cursorX, t.buffer.cursorY), (4, 2));
  });

  test('CSI ? 1049 l restores the saved cursor', () {
    final t = Terminal()..resize(20, 8);
    t.write('\x1b[3;6H\x1b[?1049h\x1b[7;10H\x1b[?1049l');
    expect((t.buffer.cursorX, t.buffer.cursorY), (5, 2));
  });

  test('CSI 1 K erases through the cursor cell inclusively', () {
    final t = Terminal()..resize(10, 3);
    t.write('abcdef\x1b[1;3H\x1b[1K');
    expect(t.buffer.lines[0].getText(), '   def');
  });

  test('CSI intermediate bytes do not collide with normal commands', () {
    final t = Terminal()..resize(20, 8);
    t.write('\x1b[4;5H\x1b[2\$r\x1b[2 A');
    expect((t.buffer.cursorX, t.buffer.cursorY), (4, 3));
    expect((t.buffer.marginTop, t.buffer.marginBottom), (0, 7));
  });

  test('DEC 2026 synchronized output batches notifications', () {
    var count = 0;
    final t = Terminal()..resize(20, 8);
    t.addListener(() => count++);
    t.write('\x1b[?2026hhello');
    expect(count, 0);
    t.write(' world');
    expect(count, 0);
    t.write('!\x1b[?2026l');
    expect(count, 1);
  });

  test('DECCKM drives application cursor keys', () {
    String? sent;
    final t = Terminal(onOutput: (d) => sent = d)..resize(20, 8);
    t.keyInput(TerminalKey.arrowUp);
    expect(sent, '\x1b[A');
    t.write('\x1b[?1h');
    t.keyInput(TerminalKey.arrowUp);
    expect(sent, '\x1bOA');
  });
}
