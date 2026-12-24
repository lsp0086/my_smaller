import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import 'codecs.dart';
import 'container.dart';
import 'engine.dart';
import 'policy.dart';
import 'tar_archive.dart';

/// 一次解压的结果与统计。
class ExtractResult {
  final String outputPath;
  final bool isArchive;
  final int entryCount;
  final CompressionEngine engine;
  final int payloadBytes;
  final Duration elapsed;
  final List<String> entries;

  const ExtractResult({
    required this.outputPath,
    required this.isArchive,
    required this.entryCount,
    required this.engine,
    required this.payloadBytes,
    required this.elapsed,
    required this.entries,
  });

  @override
  String toString() =>
      'ExtractResult(${engine.key}, ${isArchive ? "tar×$entryCount → 目录" : "单文件"}, '
      '$payloadBytes 字节, 耗时 ${elapsed.inMilliseconds}ms) → $outputPath';
}

/// 高层压缩/解压服务：文件或目录 → .msz，.msz → 还原文件/目录。
///
/// 自己使用的个人格式：不做分卷、恢复记录、加密与发布签名；只追求极限压缩比、
/// 解压效率、全平台（除 Web）一致与安全解压（防路径穿越/恶意链接）。
class CompressionService {
  final SmartPolicy policy;

  const CompressionService({this.policy = const SmartPolicy()});

  /// 压缩一个文件或目录到 [outputPath]（默认 `<input>.msz`）。
  ///
  /// 目录会先打成 tar 再整体编码；[preset] 控制自动路由档位，
  /// [engineOverride] 可强制使用指定引擎（store/zstd/lzma）。
  Future<CompressResult> compressPath(
    String inputPath, {
    String? outputPath,
    CompressionPreset preset = CompressionPreset.balanced,
    CompressionEngine? engineOverride,
    CompressProgress? onProgress,
  }) async {
    final sw = Stopwatch()..start();

    final type = FileSystemEntity.typeSync(inputPath);
    if (type == FileSystemEntityType.notFound) {
      throw CompressionException('输入路径不存在: $inputPath');
    }

    final Uint8List raw;
    final bool isTar;
    final String? origName;
    var entryCount = 0;
    var policyName = p.basename(inputPath);
    Uint8List? headForSniff;

    if (type == FileSystemEntityType.directory) {
      onProgress?.call(0.05, '打包目录为 tar…');
      final pack = await packDirectory(inputPath);
      raw = pack.bytes;
      entryCount = pack.fileCount;
      isTar = true;
      origName = null;
      // 用合成 .tar 名让策略按“未压缩归档”评估；tar 头不是压缩魔数，
      // 且不传 head 给内容嗅探，避免 tar 内文件名（ASCII）被误判为纯文本。
      policyName = '${p.basename(inputPath)}.tar';
    } else {
      onProgress?.call(0.05, '读取文件…');
      raw = await File(inputPath).readAsBytes();
      isTar = false;
      origName = p.basename(inputPath);
      if (raw.isNotEmpty) {
        final n = raw.length < 32 ? raw.length : 32;
        headForSniff = Uint8List.sublistView(raw, 0, n);
      }
    }

    final decision = policy.decide(
      fileName: policyName,
      headBytes: headForSniff,
      preset: preset,
      engineOverride: engineOverride,
    );

    onProgress?.call(
      0.35,
      '${decision.reason}；${decision.engine.key} L${decision.level} 编码中…',
    );
    final encoded =
        await encodePayload(decision.engine, raw, decision.level);

    onProgress?.call(0.8, '封装 .msz 容器…');
    final container = encodeContainer(
      engineId: decision.engine.id,
      level: decision.level,
      isTar: isTar,
      origName: origName,
      origPayload: raw,
      encodedPayload: encoded,
    );

    final out = outputPath ?? '$inputPath.msz';
    await File(out).writeAsBytes(container, flush: true);

    onProgress?.call(1.0, '完成');
    sw.stop();

    return CompressResult(
      outputPath: out,
      engine: decision.engine,
      level: decision.level,
      isArchive: isTar,
      entryCount: entryCount,
      payloadBytes: raw.length,
      containerBytes: container.length,
      elapsed: sw.elapsed,
    );
  }

  /// 解压一个 .msz 文件到 [outputDir]（默认为 .msz 所在目录）。
  ///
  /// tar 归档会还原目录结构（含 zip-slip/链接防护）；单文件用容器内记录的
  /// 原始文件名（剥离任何路径）写出。解压后校验大小与 CRC32。
  Future<ExtractResult> decompressFile(
    String mszPath, {
    String? outputDir,
    CompressProgress? onProgress,
  }) async {
    final sw = Stopwatch()..start();

    onProgress?.call(0.05, '读取容器…');
    final fileBytes = await File(mszPath).readAsBytes();
    final c = decodeContainer(fileBytes);

    onProgress?.call(0.25, '${c.engine.label} 解码中…');
    final raw = await decodePayload(c.engine, c.payload);

    onProgress?.call(0.6, '校验大小与 CRC32…');
    verifyDecodedPayload(c, raw);

    final outRoot = outputDir ?? p.dirname(p.absolute(mszPath));
    final entries = <String>[];
    final bool isArchive;
    final int entryCount;
    final String outputPath;

    if (c.isTar) {
      isArchive = true;
      onProgress?.call(0.75, '解包 tar（路径安全校验）…');
      final written = unpackTarSafe(raw, outRoot);
      entries.addAll(written);
      entryCount = written.length;
      outputPath = outRoot;
    } else {
      isArchive = false;
      onProgress?.call(0.8, '写出单文件…');
      final base = p.basename(mszPath);
      final fallback = base.toLowerCase().endsWith('.msz')
          ? base.substring(0, base.length - 4)
          : base;
      final name = safeOutputName(c.origName ?? fallback);
      await Directory(outRoot).create(recursive: true);
      final target = p.join(outRoot, name);
      await File(target).writeAsBytes(raw, flush: true);
      entries.add(target);
      entryCount = 1;
      outputPath = target;
    }

    onProgress?.call(1.0, '完成');
    sw.stop();

    return ExtractResult(
      outputPath: outputPath,
      isArchive: isArchive,
      entryCount: entryCount,
      engine: c.engine,
      payloadBytes: raw.length,
      elapsed: sw.elapsed,
      entries: entries,
    );
  }
}
