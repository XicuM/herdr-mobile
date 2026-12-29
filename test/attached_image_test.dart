import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_mobile/services/attached_image.dart';
import 'package:herdr_mobile/services/herdr_client.dart';

const pngMagic = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A];

void main() {
  test('mimeOf sniffs image magics', () {
    expect(AttachedImage.mimeOf(Uint8List.fromList(pngMagic)), 'image/png');
    expect(AttachedImage.mimeOf(Uint8List.fromList(const [0xFF, 0xD8, 0xFF, 0x00])), 'image/jpeg');
    expect(AttachedImage.mimeOf(Uint8List.fromList(const [0x47, 0x49, 0x46, 0x38, 0x39, 0x61])), 'image/gif');
    expect(
        AttachedImage.mimeOf(Uint8List.fromList(const [0x52, 0x49, 0x46, 0x46, 0, 0, 0, 0, 0x57, 0x45, 0x42, 0x50])),
        'image/webp');
    expect(AttachedImage.mimeOf(Uint8List.fromList(const [0x52, 0x49, 0x46, 0x46, 0, 0, 0, 0, 0x4A, 0x50, 0x45, 0x47])),
        isNull);
    expect(AttachedImage.mimeOf(Uint8List.fromList('hello'.codeUnits)), isNull);
    expect(AttachedImage.mimeOf(Uint8List(0)), isNull);
  });

  test('a pasted image is named after its type, and must be one', () {
    final png = Uint8List.fromList(pngMagic);
    expect(AttachedImage.pasted(png), (name: 'image.png', bytes: png));
    expect(AttachedImage.pasted(Uint8List.fromList(const [0xFF, 0xD8, 0xFF])).name, 'image.jpg');
    expect(() => AttachedImage.pasted(Uint8List.fromList('hello'.codeUnits)), throwsA(isA<String>()));
  });

  test('checkSize refuses what herdr-core would', () {
    AttachedImage.checkSize(AttachedImage.maxBytes);
    expect(() => AttachedImage.checkSize(AttachedImage.maxBytes + 1), throwsA(isA<String>()));
  });

  test('safeName keeps a name whole in an @-reference', () {
    expect(AttachedImage.safeName('my report (1).pdf'), 'my-report-1.pdf');
    expect(AttachedImage.safeName('build_log-2.tar.gz'), 'build_log-2.tar.gz');
    expect(AttachedImage.safeName('.env'), '.env');
    expect(AttachedImage.safeName('informació.txt'), 'informació.txt');
    expect(AttachedImage.safeName('../a/b.txt'), '..-a-b.txt');
    expect(AttachedImage.safeName('..'), 'file');
    expect(AttachedImage.safeName('???'), 'file');
  });

  test('pickClipboardType prefers images, then typeless bytes', () {
    expect(AttachedImage.pickClipboardType('text/plain;charset=utf-8\nimage/png\nTEXT'), 'image/png');
    expect(AttachedImage.pickClipboardType('image/jpeg\nimage/png'), 'image/png');
    expect(AttachedImage.pickClipboardType('application/octet-stream'), 'application/octet-stream');
    expect(AttachedImage.pickClipboardType('text/plain;charset=utf-8'), isNull);
    expect(AttachedImage.pickClipboardType(''), isNull);
  });

  test('closeReference puts a space after a reference that ends the message', () {
    expect(AttachedImage.closeReference('see @/a/img.png'), 'see @/a/img.png ');
    expect(AttachedImage.closeReference('@"/a/my img.png"'), '@"/a/my img.png" ');
    expect(AttachedImage.closeReference('see @/a/my img.png', attached: true), 'see @/a/my img.png ');
    expect(AttachedImage.closeReference('see @/a/img.png please'), 'see @/a/img.png please');
    expect(AttachedImage.closeReference('mail me@x.org'), 'mail me@x.org');
    expect(AttachedImage.closeReference('/compact'), '/compact');
  });

  test('formatReference formats for each agent', () {
    expect(AttachedImage.formatReference('codex', 'img.png'), 'img.png ');
    expect(AttachedImage.formatReference('codex', 'my img.png'), '"my img.png" ');
    expect(AttachedImage.formatReference('agy', 'img.png'), '@img.png ');
    expect(AttachedImage.formatReference('copilot', 'img.png'), '@img.png ');
    expect(AttachedImage.formatReference('grok', 'img.png'), '@img.png ');
    expect(AttachedImage.formatReference('opencode', 'img.png'), '@img.png ');
    expect(AttachedImage.formatReference('pi', 'img.png'), '@img.png ');
    expect(AttachedImage.formatReference('pi', 'my img.png'), '@"my img.png" ');
    expect(AttachedImage.formatReference('claude', 'img.png'), '@img.png ');
    expect(AttachedImage.formatReference('claude', 'my img.png'), '@"my img.png" ');
    expect(AttachedImage.formatReference(null, 'img.png'), '@img.png ');
    expect(AttachedImage.formatReference('unknown', 'img.png'), '@img.png ');
  });

  group('HerdrClientService.pickFiles', () {
    const channel = MethodChannel('herdr/android');
    late TestDefaultBinaryMessenger messenger;
    late HerdrClientService client;

    setUp(() {
      TestWidgetsFlutterBinding.ensureInitialized();
      messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      client = HerdrClientService();
    });

    tearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
    });

    test('parses multiple picked files', () async {
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'pickFiles');
        return [
          {'name': 'a.png', 'bytes': Uint8List.fromList(pngMagic)},
          {'name': 'b.txt', 'bytes': Uint8List.fromList('hi'.codeUnits)},
        ];
      });
      final res = await client.pickFiles();
      expect(res.unreadable, 0);
      expect(res.files.map((f) => f.name), ['a.png', 'b.txt']);
      expect(res.files[1].bytes, Uint8List.fromList('hi'.codeUnits));
    });

    test('counts unreadable null entries alongside valid files', () async {
      messenger.setMockMethodCallHandler(channel, (call) async {
        return [
          {'name': 'good.txt', 'bytes': Uint8List.fromList('ok'.codeUnits)},
          null,
          null,
        ];
      });
      final res = await client.pickFiles();
      expect(res.unreadable, 2);
      expect(res.files.map((f) => f.name), ['good.txt']);
    });

    test('returns empty result when cancelled (null)', () async {
      messenger.setMockMethodCallHandler(channel, (call) async => null);
      final res = await client.pickFiles();
      expect(res.files, isEmpty);
      expect(res.unreadable, 0);
    });
  });
}
