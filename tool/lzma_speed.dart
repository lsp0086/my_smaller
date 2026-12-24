// 纯 Dart LZMA 吞吐实测（与项目 lib/compression/codecs.dart 的 lzma 用法一致）
import 'dart:io';

import 'package:lzma/lzma.dart';

void main(List<String> args) {
  final path = args.isNotEmpty ? args.first : '/tmp/bench/text_5m.log';
  final raw = File(path).readAsBytesSync();
  final sw = Stopwatch()..start();
  final out = lzma.encoder.convert(raw);
  sw.stop();
  final mb = raw.length / 1024 / 1024;
  final secs = sw.elapsedMilliseconds / 1000.0;
  stdout.writeln('纯 Dart LZMA: ${mb.toStringAsFixed(1)} MB -> '
      '${(out.length / 1024 / 1024).toStringAsFixed(2)} MB '
      '(${(out.length / raw.length * 100).toStringAsFixed(1)}%), '
      '用时 ${secs.toStringAsFixed(2)}s, '
      '${(mb / secs).toStringAsFixed(2)} MB/s');
}
