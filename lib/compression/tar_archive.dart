import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:path/path.dart' as p;

import 'engine.dart';

/// 目录打包结果：tar 字节与文件条目数（不含目录/链接）。
class TarPack {
  final Uint8List bytes;
  final int fileCount;

  const TarPack(this.bytes, this.fileCount);
}

/// 把一个目录递归打成未压缩 tar 字节。
///
/// - 条目名以 [rootDir] 的父目录为基准，归档内带顶层目录名，例如
///   `/x/y/mydir/a.txt` → `mydir/a.txt`，解压会还原出 `mydir/`。
/// - 不跟随、也不打包符号链接（个人备份不需要，链接目标还可能逃逸）。
/// - 空目录不单独保留（tar 以文件路径为主，解压时按需创建父目录）。
Future<TarPack> packDirectory(String rootDir) async {
  final dir = Directory(rootDir);
  if (!dir.existsSync()) {
    throw CompressionException('待压缩目录不存在: $rootDir');
  }

  final parent = dir.parent.path;
  final archive = Archive();
  var count = 0;

  await for (final entity in dir.list(recursive: true, followLinks: false)) {
    // 目录与链接都不是 File：目录无需显式条目，链接不打包。
    if (entity is! File) continue;

    final rel = p.relative(entity.path, from: parent);
    // 统一为 tar 规范的 '/' 分隔（Windows 上 p.split 后用 posix join）。
    final entryName = p.posix.joinAll(p.split(rel));
    final data = await entity.readAsBytes();
    archive.add(ArchiveFile.bytes(entryName, data));
    count++;
  }

  final bytes = TarEncoder().encodeBytes(archive);
  return TarPack(Uint8List.fromList(bytes), count);
}

/// 校验并解析 tar 内条目名到 [outputRoot] 下的安全目标路径。
///
/// 拒绝绝对路径、Windows 盘符/UNC、以及规范化后以 `../` 开头的路径逃逸；
/// 最终目标必须位于 [outputRoot] 之内。返回规范化后的绝对目标路径。
/// 纯函数，便于单元测试（zip-slip 防护）。
String resolveSafeTarPath(String outputRoot, String entryName) {
  final rel = entryName.replaceAll('\\', '/');
  if (rel.isEmpty) {
    throw const CompressionException('tar 条目名为空');
  }

  // 绝对路径：posix 前导 '/'，或 Windows 盘符（C:）/ UNC（//server）。
  if (rel.startsWith('/') || RegExp(r'^[a-zA-Z]:').hasMatch(rel)) {
    throw CompressionException('拒绝绝对路径条目: $entryName');
  }

  final norm = p.posix.normalize(rel);
  if (p.posix.isAbsolute(norm) || norm == '..' || norm.startsWith('../')) {
    throw CompressionException('拒绝路径逃逸条目: $entryName（规范化为 $norm）');
  }

  final root = p.canonicalize(outputRoot);
  final segments =
      norm.split('/').where((s) => s.isNotEmpty && s != '.').toList();
  final target = p.canonicalize(p.joinAll([root, ...segments]));

  // target == root 对应根目录条目（norm 为 '.'），允许；其余必须在 root 内。
  if (target != root && !p.isWithin(root, target)) {
    throw CompressionException('条目解析后越出输出目录: $entryName → $target');
  }
  return target;
}

/// 把 tar 字节安全解包到 [outputDir]，返回写出的文件/目录绝对路径列表。
///
/// [TarDecoder.decodeBytes] 开启 verify 以 tar 头校验和区分有效 tar 与无关数据；
/// 符号链接/硬链接一律拒绝，文件落盘前再次做路径穿越校验。
List<String> unpackTarSafe(Uint8List tarBytes, String outputDir) {
  final outDir = Directory(outputDir);
  outDir.createSync(recursive: true);
  final root = p.canonicalize(outputDir);

  final Archive archive;
  try {
    archive = TarDecoder().decodeBytes(
      tarBytes,
      verify: true,
      throwOnError: true,
    );
  } catch (e) {
    throw CompressionException('tar 解码失败（数据不是有效 tar 或已损坏）', e);
  }

  final written = <String>[];
  for (final entry in archive) {
    final name = entry.name;

    if (entry.isSymbolicLink || entry.isHardLink) {
      throw CompressionException('出于安全考虑，拒绝解压链接条目: $name');
    }

    final target = resolveSafeTarPath(root, name);

    if (entry.isDirectory || name.endsWith('/')) {
      Directory(target).createSync(recursive: true);
      written.add(target);
      continue;
    }

    final bytes = entry.readBytes();
    if (!entry.isFile || bytes == null) {
      // 非常规文件（设备/FIFO 等）或无内容，个人解压不需要，跳过。
      continue;
    }

    final file = File(target);
    file.parent.createSync(recursive: true);
    file.writeAsBytesSync(bytes, flush: true);
    written.add(target);
  }

  return written;
}

/// 单文件解压时的安全输出名：剥离任何目录部分，只保留纯文件名。
///
/// 容器里的原始名可能被篡改含路径（如 `../../etc/passwd` 或绝对路径），
/// 这里统一取 posix basename，使其只能落在输出目录内；`.`/`..`/空名拒绝。
String safeOutputName(String rawName) {
  if (rawName.isEmpty) {
    throw const CompressionException('输出文件名为空');
  }
  final base = p.posix.basename(rawName.replaceAll('\\', '/'));
  if (base.isEmpty || base == '.' || base == '..') {
    throw CompressionException('非法的输出文件名: $rawName');
  }
  return base;
}
