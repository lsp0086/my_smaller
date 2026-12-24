import 'dart:typed_data';

import 'package:lzma/lzma.dart';
import 'package:zstandard/zstandard.dart';

import 'engine.dart';

/// 按引擎编码（压缩）原始字节。
///
/// - [CompressionEngine.zstd]：走原生 FFI 插件，异步、高压缩级且解压极快；
/// - [CompressionEngine.lzma]：纯 Dart 同步 LZMA（LZMA2 同核心），极限冷归档，
///   压缩较慢、解压快，适合文本/日志等冷数据；
/// - [CompressionEngine.store]：原样返回，用于已压缩格式避免二次膨胀。
Future<Uint8List> encodePayload(
  CompressionEngine engine,
  Uint8List raw,
  int level,
) async {
  try {
    switch (engine) {
      case CompressionEngine.store:
        return raw;
      case CompressionEngine.zstd:
        final out = await Zstandard().compress(raw, level);
        if (out == null) {
          throw const CompressionException('Zstandard 压缩返回空结果');
        }
        return out;
      case CompressionEngine.lzma:
        // lzma 为同步纯 Dart 实现；async 签名保持三引擎调用方式一致。
        return Uint8List.fromList(lzma.encoder.convert(raw));
    }
  } on CompressionException {
    rethrow;
  } catch (e) {
    throw CompressionException('${engine.label} 压缩失败', e);
  }
}

/// 按引擎解码（解压）容器载荷字节。
Future<Uint8List> decodePayload(
  CompressionEngine engine,
  Uint8List encoded,
) async {
  try {
    switch (engine) {
      case CompressionEngine.store:
        return encoded;
      case CompressionEngine.zstd:
        final out = await Zstandard().decompress(encoded);
        if (out == null) {
          throw const CompressionException('Zstandard 解压返回空（数据可能已损坏）');
        }
        return out;
      case CompressionEngine.lzma:
        return Uint8List.fromList(lzma.decoder.convert(encoded));
    }
  } on CompressionException {
    rethrow;
  } catch (e) {
    throw CompressionException('${engine.label} 解压失败', e);
  }
}

/// 探测当前运行环境是否可加载 zstd 原生引擎。
///
/// `flutter test` 的 host Dart VM 通常没有构建插件原生库，此时返回 false，
/// 以便测试跳过 zstd 闭环；在 Android/iOS/macOS/Windows/Linux 真机或桌面
/// `flutter run` / `flutter build` 时原生库由各端构建系统提供，返回 true。
Future<bool> isZstdAvailable() async {
  try {
    final out = await Zstandard()
        .compress(Uint8List.fromList(const [1, 2, 3, 4, 5]), 3);
    return out != null && out.isNotEmpty;
  } catch (_) {
    return false;
  }
}
