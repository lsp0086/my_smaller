import 'dart:convert';
import 'dart:typed_data';

import 'engine.dart';

/// 自研 .msz 容器格式（个人使用，无发布包袱）。
///
/// 布局（全部小端）：
///
/// ```
/// 偏移     长度   字段
/// 0        4      magic = "MSZ1" (4D 53 5A 31)
/// 4        1      version = 1
/// 5        1      engineId（见 CompressionEngine.id）
/// 6        1      level（实际压缩等级；store = 0）
/// 7        1      flags（bit0: 载荷为 tar 归档；bit1: 含原始名单）
/// 8        8      origSize（未压缩载荷字节数；流式未知时可为 0，以 trailer 为准）
/// 16       2      nameLen（原始名单的 UTF-8 字节长度）
/// 18       N      name（UTF-8，可选；单文件为 basename，tar 归档为空）
/// 18+N     ...    payload（engine 编码后的字节；isTar 时其解码结果是 tar 流）
/// 末尾-24  24     trailer: origSize u64 | compSize u64 | crc32 u32 | "END1"
/// ```
///
/// trailer 固定 24 字节且位于文件末尾，便于在不全读入内存的情况下定位载荷
/// 边界与校验，也为将来的流式分帧/追加预留。当前编解码以整块字节进行。
class MszFormat {
  MszFormat._();

  static const List<int> magic = [0x4D, 0x53, 0x5A, 0x31]; // MSZ1
  static const List<int> endMagic = [0x45, 0x4E, 0x44, 0x31]; // END1
  static const int version = 1;

  /// magic4 + ver1 + engine1 + level1 + flags1 + origSize8 + nameLen2 = 18
  static const int fixedHeaderSize = 18;
  static const int trailerSize = 24;

  static const int flagIsTar = 0x01;
  static const int flagHasName = 0x02;

  /// 原始名单最大 UTF-8 字节数（nameLen 为 uint16）。
  static const int maxNameBytes = 65535;
}

/// 解码后的容器头信息与载荷视图（不拷贝载荷）。
class DecodedContainer {
  final int version;
  final int engineId;
  final int level;
  final int flags;
  final String? origName;
  final int headerOrigSize;
  final int origSize;
  final int compSize;
  final int crc32;

  /// engine 编码后的载荷字节（容器内的视图，请勿在外部修改）。
  final Uint8List payload;

  const DecodedContainer({
    required this.version,
    required this.engineId,
    required this.level,
    required this.flags,
    required this.origName,
    required this.headerOrigSize,
    required this.origSize,
    required this.compSize,
    required this.crc32,
    required this.payload,
  });

  bool get isTar => (flags & MszFormat.flagIsTar) != 0;
  bool get hasName => (flags & MszFormat.flagHasName) != 0;

  CompressionEngine get engine => CompressionEngine.fromId(engineId);
}

/// IEEE CRC32（多项式 0xEDB88320 反射形式），与 zip/xz 等一致，用于载荷校验。
class Crc32 {
  Crc32._();

  static final List<int> _table = _buildTable();

  static List<int> _buildTable() {
    final t = List<int>.filled(256, 0);
    for (var i = 0; i < 256; i++) {
      var c = i;
      for (var k = 0; k < 8; k++) {
        c = (c & 1) != 0 ? (0xEDB88320 ^ (c >> 1)) : (c >> 1);
      }
      t[i] = c & 0xFFFFFFFF;
    }
    return t;
  }

  static int calculate(List<int> data, [int start = 0, int? end]) {
    final e = end ?? data.length;
    var crc = 0xFFFFFFFF;
    for (var i = start; i < e; i++) {
      crc = _table[(crc ^ data[i]) & 0xFF] ^ (crc >> 8);
    }
    return (crc ^ 0xFFFFFFFF) & 0xFFFFFFFF;
  }
}

/// 把原始载荷与其编码后的字节封装成完整 .msz 容器字节。
///
/// [origPayload] 是未压缩内容（单文件字节或 tar 流），[encodedPayload] 是
/// 按 [engineId] 编码后的字节；store 引擎下二者相同。
Uint8List encodeContainer({
  required int engineId,
  required int level,
  required bool isTar,
  String? origName,
  required Uint8List origPayload,
  required Uint8List encodedPayload,
}) {
  final nameBytes = (origName != null && origName.isNotEmpty)
      ? utf8.encode(origName)
      : Uint8List(0);
  if (nameBytes.length > MszFormat.maxNameBytes) {
    throw CompressionException(
        '原始文件名过长（${nameBytes.length} 字节），超过 ${MszFormat.maxNameBytes}');
  }

  final hasName = nameBytes.isNotEmpty;
  final flags = (isTar ? MszFormat.flagIsTar : 0) |
      (hasName ? MszFormat.flagHasName : 0);

  final origSize = origPayload.length;
  final compSize = encodedPayload.length;
  final crc = Crc32.calculate(origPayload);

  final headerLen = MszFormat.fixedHeaderSize + nameBytes.length;
  final total = headerLen + compSize + MszFormat.trailerSize;

  final out = Uint8List(total);
  final bd = out.buffer.asByteData();

  out.setRange(0, 4, MszFormat.magic);
  out[4] = MszFormat.version;
  out[5] = engineId;
  out[6] = level;
  out[7] = flags;
  bd.setUint64(8, origSize, Endian.little);
  bd.setUint16(16, nameBytes.length, Endian.little);
  if (hasName) {
    out.setRange(MszFormat.fixedHeaderSize, headerLen, nameBytes);
  }

  final payloadStart = headerLen;
  out.setRange(payloadStart, payloadStart + compSize, encodedPayload);

  final t = payloadStart + compSize; // trailer 起点
  bd.setUint64(t + 0, origSize, Endian.little);
  bd.setUint64(t + 8, compSize, Endian.little);
  bd.setUint32(t + 16, crc, Endian.little);
  out.setRange(t + 20, t + 24, MszFormat.endMagic);

  return out;
}

/// 解析 .msz 容器，校验魔数、版本、尾部与载荷边界；不做引擎解码。
DecodedContainer decodeContainer(Uint8List file) {
  if (file.length < MszFormat.fixedHeaderSize + MszFormat.trailerSize) {
    throw const CompressionException('文件过小，不是有效的 .msz 容器');
  }

  for (var i = 0; i < 4; i++) {
    if (file[i] != MszFormat.magic[i]) {
      throw const CompressionException('魔数错误，不是 .msz 文件');
    }
  }

  final version = file[4];
  if (version != MszFormat.version) {
    throw CompressionException('不支持的容器版本: $version（本实现支持 ${MszFormat.version}）');
  }

  final engineId = file[5];
  final level = file[6];
  final flags = file[7];

  final view = ByteData.view(file.buffer, file.offsetInBytes, file.lengthInBytes);
  final headerOrigSize = view.getUint64(8, Endian.little);
  final nameLen = view.getUint16(16, Endian.little);
  final headerLen = MszFormat.fixedHeaderSize + nameLen;

  if (file.length < headerLen + MszFormat.trailerSize) {
    throw const CompressionException('容器被截断：头部声明的名称/长度超出文件范围');
  }

  String? origName;
  if ((flags & MszFormat.flagHasName) != 0 && nameLen > 0) {
    try {
      origName = utf8.decode(Uint8List.sublistView(
          file, MszFormat.fixedHeaderSize, headerLen));
    } catch (e) {
      throw CompressionException('原始文件名不是合法 UTF-8', e);
    }
  }

  final tOff = file.length - MszFormat.trailerSize;
  for (var i = 0; i < 4; i++) {
    if (file[tOff + 20 + i] != MszFormat.endMagic[i]) {
      throw const CompressionException('结束魔数错误，容器尾部损坏或被截断');
    }
  }

  final origSize = view.getUint64(tOff + 0, Endian.little);
  final compSize = view.getUint64(tOff + 8, Endian.little);
  final crc = view.getUint32(tOff + 16, Endian.little);

  if (headerOrigSize != 0 && headerOrigSize != origSize) {
    throw const CompressionException('头部与尾部记录的原始大小不一致，容器可能损坏');
  }
  if (headerLen + compSize != tOff) {
    throw CompressionException(
        '载荷长度与容器边界不一致：headerLen=$headerLen, compSize=$compSize, trailerAt=$tOff');
  }
  if (compSize < 0 ||
      headerLen + compSize > file.length - MszFormat.trailerSize) {
    throw const CompressionException('载荷长度越界，容器可能损坏');
  }

  final payload =
      Uint8List.sublistView(file, headerLen, headerLen + compSize);

  return DecodedContainer(
    version: version,
    engineId: engineId,
    level: level,
    flags: flags,
    origName: origName,
    headerOrigSize: headerOrigSize,
    origSize: origSize,
    compSize: compSize,
    crc32: crc,
    payload: payload,
  );
}

/// 引擎解码出原始字节后，校验长度与 CRC32。不匹配说明数据损坏或解码错误。
void verifyDecodedPayload(DecodedContainer c, Uint8List orig) {
  if (orig.length != c.origSize) {
    throw CompressionException(
        '解压后大小不匹配：容器记录 ${c.origSize} 字节，实际解码 ${orig.length} 字节');
  }
  final crc = Crc32.calculate(orig);
  if (crc != c.crc32) {
    throw CompressionException(
        'CRC32 校验失败（期望 ${c.crc32.toRadixString(16)}，实际 ${crc.toRadixString(16)}），'
        '数据可能已损坏或引擎解码错误');
  }
}
