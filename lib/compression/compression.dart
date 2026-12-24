/// 个人双引擎压缩/解压库的统一导出。
///
/// 支持全平台（Android/iOS/macOS/Windows/Linux，不含 Web）：
/// - Zstandard 原生 FFI（高压缩比、解压极快）；
/// - LZMA 纯 Dart（极限冷归档，与 LZMA2 同核心）；
/// - store 直接存储（已压缩格式智能跳过）；
/// - 自研 .msz 容器、tar 打包、智能路由、CRC 校验与安全解压。
library;

export 'codecs.dart';
export 'compression_service.dart';
export 'container.dart';
export 'engine.dart';
export 'policy.dart';
export 'tar_archive.dart';
