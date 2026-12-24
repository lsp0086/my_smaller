import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:my_smaller/compression/compression.dart';
import 'package:path/path.dart' as p;

void main() {
  group('Crc32 + .msz container', () {
    test('store roundtrip keeps fields and payload', () {
      final raw = Uint8List.fromList(utf8.encode('hello world ' * 100));
      final enc = encodeContainer(
        engineId: CompressionEngine.store.id,
        level: 0,
        isTar: false,
        origName: 'a.txt',
        origPayload: raw,
        encodedPayload: raw,
      );
      final c = decodeContainer(enc);
      expect(c.engine, CompressionEngine.store);
      expect(c.isTar, isFalse);
      expect(c.origName, 'a.txt');
      expect(c.origSize, raw.length);
      expect(c.compSize, raw.length);
      expect(c.payload, raw);
      verifyDecodedPayload(c, raw); // 不抛即通过
    });

    test('bad magic throws', () {
      final raw = Uint8List.fromList([1, 2, 3, 4]);
      final enc = encodeContainer(
        engineId: 0,
        level: 0,
        isTar: false,
        origPayload: raw,
        encodedPayload: raw,
      );
      final bad = Uint8List.fromList(enc);
      bad[0] ^= 0xFF;
      expect(() => decodeContainer(bad), throwsA(isA<CompressionException>()));
    });

    test('corrupted payload fails crc verify', () {
      final raw = Uint8List.fromList(utf8.encode('crc check data ' * 100));
      final enc = encodeContainer(
        engineId: 0,
        level: 0,
        isTar: false,
        origName: 'x',
        origPayload: raw,
        encodedPayload: raw,
      );
      final bad = Uint8List.fromList(enc);
      // header=18 + nameLen(1) => 载荷从 19 开始；翻转载荷中部字节，避开尾部 trailer。
      bad[60] ^= 0xFF;
      final c = decodeContainer(bad);
      final decoded = Uint8List.fromList(c.payload);
      expect(
        () => verifyDecodedPayload(c, decoded),
        throwsA(isA<CompressionException>()),
      );
    });
  });

  group('SmartPolicy', () {
    const policy = SmartPolicy();

    test('compressed extensions go store', () {
      expect(policy.decide(fileName: 'a.jpg').engine, CompressionEngine.store);
      expect(policy.decide(fileName: 'b.mp4').engine, CompressionEngine.store);
      expect(policy.decide(fileName: 'c.zip').engine, CompressionEngine.store);
      expect(policy.decide(fileName: 'd.mp3').engine, CompressionEngine.store);
    });

    test('magic sniff: zip/webp store, wav stays compressible', () {
      final zip = Uint8List.fromList([0x50, 0x4B, 0x03, 0x04, 0, 0]);
      expect(
        policy.decide(fileName: 'noext', headBytes: zip).engine,
        CompressionEngine.store,
      );

      final webp = Uint8List.fromList(
          [0x52, 0x49, 0x46, 0x46, 0, 0, 0, 0, 0x57, 0x45, 0x42, 0x50]);
      expect(
        policy.decide(fileName: 'img', headBytes: webp).engine,
        CompressionEngine.store,
      );

      final wave = Uint8List.fromList(
          [0x52, 0x49, 0x46, 0x46, 0, 0, 0, 0, 0x57, 0x41, 0x56, 0x45]);
      final d = policy.decide(fileName: 's.wav', headBytes: wave);
      expect(d.engine, isNot(CompressionEngine.store));
    });

    test('text: balanced zstd16, extreme lzma9', () {
      final b = policy.decide(
          fileName: 'log.txt', preset: CompressionPreset.balanced);
      expect(b.engine, CompressionEngine.zstd);
      expect(b.level, 16);

      final e = policy.decide(
          fileName: 'log.txt', preset: CompressionPreset.extreme);
      expect(e.engine, CompressionEngine.lzma);
      expect(e.level, 9);
    });

    test('unknown binary extreme uses zstd22', () {
      final bin = Uint8List.fromList(
          List<int>.generate(64, (i) => i % 7 == 0 ? 0 : i + 1));
      final d = policy.decide(
        fileName: 'data.bin',
        headBytes: bin,
        preset: CompressionPreset.extreme,
      );
      expect(d.engine, CompressionEngine.zstd);
      expect(d.level, 22);
    });

    test('override forces engine and level', () {
      final d = policy.decide(
        fileName: 'a.jpg',
        engineOverride: CompressionEngine.zstd,
        preset: CompressionPreset.fast,
      );
      expect(d.engine, CompressionEngine.zstd);
      expect(d.level, 3);
    });
  });

  group('safe tar paths', () {
    const root = '/tmp/msz_out';

    test('in-root and internal .. allowed', () {
      expect(
        resolveSafeTarPath(root, 'mydir/a.txt'),
        p.canonicalize(p.join(root, 'mydir/a.txt')),
      );
      expect(
        resolveSafeTarPath(root, 'a/../b.txt'),
        p.canonicalize(p.join(root, 'b.txt')),
      );
      expect(
        resolveSafeTarPath(root, './x/y'),
        p.canonicalize(p.join(root, 'x/y')),
      );
    });

    test('traversal and absolute paths rejected', () {
      expect(() => resolveSafeTarPath(root, '../evil.txt'),
          throwsA(isA<CompressionException>()));
      expect(() => resolveSafeTarPath(root, '../../etc/passwd'),
          throwsA(isA<CompressionException>()));
      expect(() => resolveSafeTarPath(root, '/abs/path'),
          throwsA(isA<CompressionException>()));
      expect(() => resolveSafeTarPath(root, 'C:/windows/x'),
          throwsA(isA<CompressionException>()));
      expect(() => resolveSafeTarPath(root, 'a/../../b'),
          throwsA(isA<CompressionException>()));
    });

    test('safeOutputName strips directories', () {
      expect(safeOutputName('../../etc/passwd'), 'passwd');
      expect(safeOutputName('/abs/x.txt'), 'x.txt');
      expect(safeOutputName('a/b/c.dat'), 'c.dat');
      expect(() => safeOutputName('..'),
          throwsA(isA<CompressionException>()));
    });
  });

  group('tar + service end-to-end (pure-dart engines)', () {
    late Directory tmp;
    setUp(() => tmp = Directory.systemTemp.createTempSync('msz_test_'));
    tearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });

    test('pack/unpack directory roundtrip', () async {
      final src = Directory(p.join(tmp.path, 'proj'))
        ..createSync(recursive: true);
      File(p.join(src.path, 'a.txt'))
          .writeAsBytesSync(utf8.encode('hello ' * 50));
      Directory(p.join(src.path, 'sub')).createSync(recursive: true);
      File(p.join(src.path, 'sub', 'b.json')).writeAsBytesSync(
          utf8.encode(jsonEncode({'k': 'v' * 100})));

      final pack = await packDirectory(src.path);
      expect(pack.fileCount, 2);

      final out = Directory(p.join(tmp.path, 'out'))
        ..createSync(recursive: true);
      final written = unpackTarSafe(pack.bytes, out.path);
      expect(written.length, greaterThanOrEqualTo(2));

      expect(
        File(p.join(out.path, 'proj', 'a.txt')).readAsStringSync(),
        'hello ' * 50,
      );
      expect(
        File(p.join(out.path, 'proj', 'sub', 'b.json')).existsSync(),
        isTrue,
      );
    });

    test('single file lzma compress/decompress', () async {
      final f = File(p.join(tmp.path, 'doc.txt'))
        ..writeAsBytesSync(utf8.encode('compress me ' * 1000));
      final svc = CompressionService();
      final msz = p.join(tmp.path, 'doc.msz');

      final r = await svc.compressPath(
        f.path,
        outputPath: msz,
        engineOverride: CompressionEngine.lzma,
      );
      expect(r.engine, CompressionEngine.lzma);
      expect(File(msz).existsSync(), isTrue);

      final outDir = Directory(p.join(tmp.path, 'ex'))
        ..createSync(recursive: true);
      final x = await svc.decompressFile(msz, outputDir: outDir.path);
      expect(x.isArchive, isFalse);

      final restored = File(p.join(outDir.path, 'doc.txt'));
      expect(restored.existsSync(), isTrue);
      expect(restored.readAsBytesSync(), f.readAsBytesSync());
    });

    test('directory tar+store compress/decompress', () async {
      final src = Directory(p.join(tmp.path, 'data'))
        ..createSync(recursive: true);
      File(p.join(src.path, 'x.log'))
          .writeAsBytesSync(utf8.encode('log line\n' * 500));

      final svc = CompressionService();
      final msz = p.join(tmp.path, 'data.msz');
      await svc.compressPath(
        src.path,
        outputPath: msz,
        engineOverride: CompressionEngine.store,
      );

      final outDir = Directory(p.join(tmp.path, 'exdir'))
        ..createSync(recursive: true);
      final x = await svc.decompressFile(msz, outputDir: outDir.path);
      expect(x.isArchive, isTrue);
      expect(
        File(p.join(outDir.path, 'data', 'x.log')).readAsStringSync(),
        'log line\n' * 500,
      );
    });

    test('zstd roundtrip when native available (skipped on host test VM)',
        () async {
      final available = await isZstdAvailable();
      if (!available) {
        markTestSkipped(
            'zstd 原生库在 flutter test host 不可用；请在 macOS/真机 flutter run 验证');
      } else {
        final f = File(p.join(tmp.path, 'z.txt'))
          ..writeAsBytesSync(utf8.encode('zstd payload ' * 1000));
        final svc = CompressionService();
        final msz = p.join(tmp.path, 'z.msz');

        final r = await svc.compressPath(
          f.path,
          outputPath: msz,
          preset: CompressionPreset.balanced,
        );
        expect(r.engine, CompressionEngine.zstd);

        final outDir = Directory(p.join(tmp.path, 'zex'))
          ..createSync(recursive: true);
        await svc.decompressFile(msz, outputDir: outDir.path);
        expect(
          File(p.join(outDir.path, 'z.txt')).readAsBytesSync(),
          f.readAsBytesSync(),
        );
      }
    });
  });
}
