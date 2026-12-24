/// 个人压缩/解压核心：双引擎公共类型。
///
/// 不包含分卷、恢复记录、加密、发布签名等面向分发的能力——这是只给自己用的
/// 全平台（Android/iOS/macOS/Windows/Linux，不含 Web）压缩解压逻辑。
library;

/// 写入 .msz 容器头的引擎标识。数值会进入历史文件，必须长期稳定。
enum CompressionEngine {
  store(0, 'store', '直接存储（不压缩）'),
  zstd(1, 'zstd', 'Zstandard（高压缩比、解压极快）'),
  lzma(2, 'lzma', 'LZMA（LZMA2 同核心，极限冷归档）');

  final int id;
  final String key;
  final String label;
  const CompressionEngine(this.id, this.key, this.label);

  static CompressionEngine fromId(int id) {
    for (final e in values) {
      if (e.id == id) return e;
    }
    throw CompressionException('未知的压缩引擎标识: $id');
  }
}

/// 压缩档位。自动路由据此选择引擎与等级；手动指定引擎时仍参考档位选等级。
enum CompressionPreset {
  /// 最快：Zstd-3；已是压缩格式的文件直接存储。
  fast('快速', 'Zstd-3：速度优先；已是压缩格式的文件直接存储'),

  /// 默认：Zstd-16，高压缩比，而 Zstd 解压速度几乎不随压缩等级下降。
  balanced('均衡', 'Zstd-16：默认档，压缩比与速度平衡'),

  /// 极限：文本/代码/日志等冷数据走 LZMA 高压缩（与 LZMA2 同核心），其余可压缩数据走 Zstd-22。
  extreme('极限', 'LZMA / Zstd-22：冷数据极限压缩，耗时更长');

  /// 界面显示名。
  final String label;

  /// 档位说明。
  final String description;

  const CompressionPreset(this.label, this.description);
}

/// 阶段进度回调：[percent] 为 0~100，[stage] 为可读阶段名。
typedef CompressProgress = void Function(double percent, String stage);

/// 可预期的压缩/解压异常：格式错误、校验失败、路径穿越、引擎不可用等。
class CompressionException implements Exception {
  final String message;
  final Object? cause;
  const CompressionException(this.message, [this.cause]);

  @override
  String toString() => cause == null
      ? 'CompressionException: $message'
      : 'CompressionException: $message（原因: $cause）';
}

/// 一次压缩的结果与统计。
class CompressResult {
  final String outputPath;
  final CompressionEngine engine;
  final int level;
  final bool isArchive;
  final int entryCount;

  /// 未压缩载荷字节数（单文件内容或 tar 流）。
  final int payloadBytes;

  /// 最终 .msz 容器字节数（含容器头与尾部）。
  final int containerBytes;
  final Duration elapsed;

  const CompressResult({
    required this.outputPath,
    required this.engine,
    required this.level,
    required this.isArchive,
    required this.entryCount,
    required this.payloadBytes,
    required this.containerBytes,
    required this.elapsed,
  });

  /// 容器大小 / 原始载荷大小（越小越好）。
  double get ratio => payloadBytes == 0 ? 0 : containerBytes / payloadBytes;

  /// 节省的空间比例，0~1。
  double get saving =>
      payloadBytes == 0 ? 0 : 1 - containerBytes / payloadBytes;

  @override
  String toString() =>
      'CompressResult(${engine.key} L$level, ${isArchive ? "tar×$entryCount" : "单文件"}, '
      '$payloadBytes→$containerBytes 字节, 占比 ${(ratio * 100).toStringAsFixed(1)}%, '
      '耗时 ${elapsed.inMilliseconds}ms) → $outputPath';
}
