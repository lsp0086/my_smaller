// 临时基准脚本：用项目自身 CompressionService 实测各档位压缩率与速度。
// 用法：dart run tool/bench_ratio.dart <path1> [path2 ...]
import 'dart:io';

import '../lib/compression/compression.dart';
import 'package:path/path.dart' as p;

String fmt(int bytes) {
  if (bytes < 1024) return '$bytes B';
  final kb = bytes / 1024;
  if (kb < 1024) return '${kb.toStringAsFixed(1)} KB';
  final mb = kb / 1024;
  if (mb < 1024) return '${mb.toStringAsFixed(2)} MB';
  return '${(mb / 1024).toStringAsFixed(2)} GB';
}

Future<void> main(List<String> args) async {
  const service = CompressionService();
  for (final target in args) {
    stdout.writeln('== ${p.basename(target)} (${fmt(_sizeOf(target))})');
    for (final preset in CompressionPreset.values) {
      final out = p.join(Directory.systemTemp.path,
          'bench_${p.basename(target)}_${preset.name}.msz');
      try {
        final r = await service.compressPath(target, outputPath: out, preset: preset);
        final mbPerSec = r.elapsed.inMilliseconds == 0
            ? double.infinity
            : (r.payloadBytes / 1024 / 1024) /
                (r.elapsed.inMilliseconds / 1000.0);
        stdout.writeln('  ${preset.label.padRight(3)} '
            '${r.engine.key}-L${r.level}  '
            '${fmt(r.payloadBytes)} → ${fmt(r.containerBytes)}  '
            '占比 ${(r.ratio * 100).toStringAsFixed(1)}%  '
            '节省 ${(r.saving * 100).toStringAsFixed(1)}%  '
            '${r.elapsed.inMilliseconds}ms  '
            '${mbPerSec.isFinite ? '${mbPerSec.toStringAsFixed(1)} MB/s' : '-'}');
      } catch (e) {
        stdout.writeln('  ${preset.label}: 失败 $e');
      } finally {
        final f = File(out);
        if (f.existsSync()) f.deleteSync();
      }
    }
  }
}

int _sizeOf(String path) {
  final t = FileSystemEntity.typeSync(path);
  if (t == FileSystemEntityType.file) return File(path).lengthSync();
  if (t == FileSystemEntityType.directory) {
    var total = 0;
    for (final f in Directory(path).listSync(recursive: true)) {
      if (f is File) total += f.lengthSync();
    }
    return total;
  }
  return 0;
}
