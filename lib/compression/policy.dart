import 'dart:typed_data';

import 'package:path/path.dart' as p;

import 'engine.dart';

/// 自动路由的决策结果：用哪个引擎、什么等级、为什么。
class PolicyDecision {
  final CompressionEngine engine;
  final int level;
  final String reason;

  const PolicyDecision(this.engine, this.level, this.reason);

  @override
  String toString() => 'PolicyDecision(${engine.key} L$level, $reason)';
}

/// 智能压缩策略：根据扩展名、内容魔数与档位选择引擎/等级。
///
/// 核心直觉：
/// - 已经是高效压缩/编码的格式（jpg/mp4/zip/mp3/...）二次压缩几乎无收益，
///   还可能变大、白烧 CPU，直接 [CompressionEngine.store]；
/// - 文本/代码/日志/数据库导出等高度可压缩数据，极限档走 LZMA 冷归档
///   （纯 Dart 的 LZMA SDK 移植，与 LZMA2 同一压缩核心，极限压缩、解压快）；
/// - 其余可压缩数据用 Zstd 高等级——压缩比逼近 LZMA，解压速度快数倍；
/// - 任何自动判断都可被 [engineOverride] 手动覆盖。
class SmartPolicy {
  const SmartPolicy();

  /// 已压缩或高效编码、二次整体压缩收益极低的扩展名（小写、含点）。
  ///
  /// 注意：`.wav/.bmp/.aiff/.tar` 是未压缩数据，不在此列；`.ts` 同时是
  /// TypeScript 与 MPEG-TS，按代码归档更常见，故不放入视频集合。
  static const Set<String> _compressedExt = {
    // 图片
    '.jpg', '.jpeg', '.png', '.webp', '.avif', '.gif', '.heic', '.heif',
    '.jxl', '.jp2',
    // 视频
    '.mp4', '.mov', '.mkv', '.avi', '.webm', '.m4v', '.3gp', '.m2ts', '.mts',
    '.flv', '.wmv',
    // 压缩包 / 基于 zip 的办公与应用包
    '.zip', '.jar', '.apk', '.aab', '.ipa', '.xpi', '.crx', '.docx', '.xlsx',
    '.pptx', '.odt', '.ods', '.odp', '.epub', '.gz', '.tgz', '.bz2', '.xz',
    '.lzma', '.zst', '.zstd', '.7z', '.rar', '.lz4', '.br', '.sz', '.cab',
    // 音频（多为已压缩编码；wav/aiff 这类未压缩 PCM 不在此列）
    '.mp3', '.aac', '.ogg', '.opus', '.m4a', '.flac', '.wma', '.amr', '.ape',
    // 内部多为已压缩流，整体再压收益很低
    '.pdf',
  };

  /// 高度可压缩、适合极限 LZMA 冷归档的文本/代码/数据扩展名。
  static const Set<String> _textLikeExt = {
    '.txt', '.md', '.markdown', '.log', '.json', '.xml', '.yaml', '.yml',
    '.csv', '.tsv', '.ini', '.conf', '.cfg', '.properties', '.toml', '.env',
    '.rst', '.tex', '.lock',
    '.dart', '.java', '.kt', '.kts', '.swift', '.m', '.mm', '.h', '.hpp',
    '.c', '.cpp', '.cc', '.cxx', '.hxx', '.py', '.pyi', '.js', '.mjs', '.cjs',
    '.ts', '.tsx', '.jsx', '.html', '.htm', '.css', '.scss', '.sass', '.less',
    '.sql', '.sh', '.bash', '.zsh', '.bat', '.cmd', '.ps1', '.rb', '.go',
    '.rs', '.php', '.lua', '.r', '.scala', '.clj', '.ex', '.exs', '.erl',
    '.hs', '.vue', '.svelte', '.svg', '.gradle', '.groovy', '.pl', '.pm',
    '.cs', '.fs', '.jl', '.nim', '.zig', '.v', '.diff', '.patch', '.mk',
    '.cmake', '.gitignore', '.dockerfile',
  };

  /// 为一个条目决定压缩引擎与等级。
  ///
  /// [fileName] 用于扩展名判断；[headBytes] 为文件开头若干字节（可为空），
  /// 用于魔数嗅探；[preset] 为压缩档位；[engineOverride] 非空时强制使用该引擎。
  PolicyDecision decide({
    required String fileName,
    Uint8List? headBytes,
    CompressionPreset preset = CompressionPreset.balanced,
    CompressionEngine? engineOverride,
  }) {
    if (engineOverride != null) {
      return PolicyDecision(
        engineOverride,
        _levelFor(engineOverride, preset),
        '手动指定引擎：${engineOverride.label}',
      );
    }

    final ext = p.extension(fileName).toLowerCase();
    final alreadyCompressed =
        _compressedExt.contains(ext) || _sniffAlreadyCompressed(headBytes);

    if (alreadyCompressed) {
      return const PolicyDecision(
        CompressionEngine.store,
        0,
        '已是高效压缩/编码格式，直接存储以避免二次膨胀与 CPU 浪费（可手动覆盖引擎）',
      );
    }

    switch (preset) {
      case CompressionPreset.fast:
        return const PolicyDecision(
          CompressionEngine.zstd,
          3,
          '快速档：Zstd-3',
        );
      case CompressionPreset.balanced:
        return const PolicyDecision(
          CompressionEngine.zstd,
          16,
          '均衡档：Zstd-16（高压缩比，解压速度几乎不随等级下降）',
        );
      case CompressionPreset.extreme:
        if (_textLikeExt.contains(ext) || _looksText(headBytes)) {
          return const PolicyDecision(
            CompressionEngine.lzma,
            9,
            '极限冷归档：文本/代码/日志使用 LZMA 高压缩（与 LZMA2 同核心，纯 Dart）',
          );
        }
        return const PolicyDecision(
          CompressionEngine.zstd,
          22,
          '极限档：Zstd-22 最高压缩级（解压仍远快于 LZMA）',
        );
    }
  }

  /// 手动指定引擎时，按引擎与档位给出等级。
  ///
  /// 注意：纯 Dart 的 lzma 包使用固定的高压缩参数，[CompressionEngine.lzma]
  /// 分支返回的 9 仅作为“极限”意图记录进容器头，实际编码参数由该包决定。
  int _levelFor(CompressionEngine engine, CompressionPreset preset) {
    switch (engine) {
      case CompressionEngine.store:
        return 0;
      case CompressionEngine.zstd:
        return switch (preset) {
          CompressionPreset.fast => 3,
          CompressionPreset.balanced => 16,
          CompressionPreset.extreme => 22,
        };
      case CompressionEngine.lzma:
        return 9;
    }
  }

  /// 通过开头魔数判断是否已是压缩/高效编码格式。
  bool _sniffAlreadyCompressed(Uint8List? b) {
    if (b == null || b.length < 4) return false;

    bool eq(int off, List<int> sig) {
      if (b.length < off + sig.length) return false;
      for (var i = 0; i < sig.length; i++) {
        if (b[off + i] != sig[i]) return false;
      }
      return true;
    }

    // zip / jar / apk / aab / Office(zip) / epub / xpi / crx
    if (eq(0, [0x50, 0x4B, 0x03, 0x04]) ||
        eq(0, [0x50, 0x4B, 0x05, 0x06]) ||
        eq(0, [0x50, 0x4B, 0x07, 0x08])) {
      return true;
    }
    if (eq(0, [0x28, 0xB5, 0x2F, 0xFD])) return true; // zstd
    if (eq(0, [0xFD, 0x37, 0x7A, 0x58, 0x5A, 0x00])) return true; // xz
    if (eq(0, [0x1F, 0x8B])) return true; // gzip
    if (eq(0, [0x42, 0x5A, 0x68])) return true; // bzip2 "BZh"
    if (eq(0, [0x52, 0x61, 0x72, 0x21, 0x1A, 0x07])) return true; // rar
    if (eq(0, [0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C])) return true; // 7z
    if (eq(0, [0xFF, 0xD8, 0xFF])) return true; // jpeg
    if (eq(0, [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])) {
      return true; // png
    }
    if (eq(0, [0x47, 0x49, 0x46, 0x38])) return true; // gif
    if (eq(0, [0x49, 0x44, 0x33])) return true; // mp3 ID3
    if (b.length >= 2 &&
        b[0] == 0xFF &&
        (b[1] == 0xFB || b[1] == 0xF3 || b[1] == 0xF2)) {
      return true; // mp3 帧同步
    }
    if (eq(0, [0x4F, 0x67, 0x67, 0x53])) return true; // ogg
    if (eq(0, [0x66, 0x4C, 0x61, 0x43])) return true; // flac
    if (eq(0, [0x1A, 0x45, 0xDF, 0xA3])) return true; // mkv/webm EBML
    if (eq(4, [0x66, 0x74, 0x79, 0x70])) {
      return true; // ISO BMFF: mp4/mov/m4a/heic/avif/3gp
    }
    if (eq(0, [0x52, 0x49, 0x46, 0x46]) && b.length >= 12) {
      // RIFF 容器：WEBP 是已压缩图像；WAVE 是未压缩 PCM（可压），AVI 多为已压缩视频。
      final type = String.fromCharCodes(b, 8, 12);
      if (type == 'WEBP' || type == 'AVI ') return true;
    }
    return false;
  }

  /// 无扩展名时的内容启发式：前 1KB 内无 NUL、控制字符极少即视为文本。
  /// UTF-8 多字节（中文等）字节 >= 0x80，不计为控制字符。
  bool looksText(Uint8List? b) => _looksText(b);

  bool _looksText(Uint8List? b) {
    if (b == null || b.isEmpty) return false;
    final n = b.length < 1024 ? b.length : 1024;
    var controls = 0;
    for (var i = 0; i < n; i++) {
      final c = b[i];
      if (c == 0x00) return false; // NUL：二进制
      final isWhitespace =
          c == 0x09 || c == 0x0A || c == 0x0D || c == 0x0C || c == 0x08;
      final isAsciiPrintable = c >= 0x20 && c <= 0x7E;
      final isHighUtf8 = c >= 0x80;
      if (!(isWhitespace || isAsciiPrintable || isHighUtf8)) controls++;
    }
    return controls / n < 0.05;
  }
}
