import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'compression/compression.dart';

void main() => runApp(const MyApp());

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'MSZ 压缩',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(colorSchemeSeed: Colors.indigo, useMaterial3: true),
      home: const CompressPage(),
    );
  }
}

const XTypeGroup _mszGroup = XTypeGroup(
  label: 'MSZ 压缩包',
  extensions: <String>['msz'],
);

class CompressPage extends StatefulWidget {
  const CompressPage({super.key});

  @override
  State<CompressPage> createState() => _CompressPageState();
}

class _CompressPageState extends State<CompressPage> {
  final CompressionService _service = const CompressionService();
  final List<String> _log = <String>[];
  final ScrollController _logScroll = ScrollController();

  CompressionPreset _preset = CompressionPreset.balanced;
  bool _busy = false;
  String _progress = '';
  String? _lastOutput;
  bool _lastIsDir = false;

  @override
  void dispose() {
    _logScroll.dispose();
    super.dispose();
  }

  // ---------- 基础工具 ----------

  void _line(String s) {
    if (!mounted) return;
    final t = DateTime.now();
    final stamp =
        '${t.hour.toString().padLeft(2, '0')}:'
        '${t.minute.toString().padLeft(2, '0')}:'
        '${t.second.toString().padLeft(2, '0')}';
    setState(() => _log.add('[$stamp] $s'));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_logScroll.hasClients) {
        _logScroll.jumpTo(_logScroll.position.maxScrollExtent);
      }
    });
  }

  String _fmtBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    final kb = bytes / 1024;
    if (kb < 1024) return '${kb.toStringAsFixed(1)} KB';
    final mb = kb / 1024;
    if (mb < 1024) return '${mb.toStringAsFixed(2)} MB';
    return '${(mb / 1024).toStringAsFixed(2)} GB';
  }

  String _ensureMsz(String path) =>
      path.toLowerCase().endsWith('.msz') ? path : '$path.msz';

  /// 移动端（Android/iOS）：file_selector 没有“保存位置”对话框，目录选择也常因
  /// SAF 拿不到可读路径而失败，所以统一写到应用自己的外部目录，路径直接打进日志。
  bool get _isMobile => Platform.isAndroid || Platform.isIOS;

  Future<Directory> _outputDir() async {
    Directory base;
    if (Platform.isAndroid) {
      base =
          await getExternalStorageDirectory() ??
          await getApplicationDocumentsDirectory();
    } else {
      base = await getApplicationDocumentsDirectory();
    }
    final Directory dir = Directory(p.join(base.path, 'msz'));
    if (!dir.existsSync()) dir.createSync(recursive: true);
    return dir;
  }

  /// 桌面：弹系统保存对话框；移动端：直接落在 [_outputDir]。
  Future<String?> _resolveOutputPath(
    String suggestedName, {
    String? initialDirectory,
  }) async {
    final clean = suggestedName.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
    if (_isMobile) {
      try {
        final Directory dir = await _outputDir();
        final String out = _ensureMsz(p.join(dir.path, clean));
        _line('保存到：$out');
        return out;
      } catch (e) {
        _line('准备输出目录失败：$e');
        return null;
      }
    }
    try {
      final FileSaveLocation? save = await getSaveLocation(
        suggestedName: clean,
        initialDirectory: initialDirectory,
        acceptedTypeGroups: const <XTypeGroup>[_mszGroup],
        confirmButtonText: '保存',
      );
      if (save == null) return null;
      return _ensureMsz(save.path);
    } catch (e) {
      _line('选择保存位置失败：$e');
      return null;
    }
  }

  /// 解压输出目录：桌面弹目录选择，移动端用应用目录下的“解压-xxx”。
  Future<String?> _resolveExtractDir(String archivePath) async {
    if (_isMobile) {
      try {
        final String base = p.basenameWithoutExtension(archivePath);
        Directory dir = Directory(
          p.join((await _outputDir()).path, '解压-$base'),
        );
        var i = 2;
        while (dir.existsSync()) {
          dir = Directory(p.join((await _outputDir()).path, '解压-$base($i)'));
          i++;
        }
        dir.createSync(recursive: true);
        _line('解压到：${dir.path}');
        return dir.path;
      } catch (e) {
        _line('准备输出目录失败：$e');
        return null;
      }
    }
    try {
      final String? dir = await getDirectoryPath(
        initialDirectory: p.dirname(archivePath),
        confirmButtonText: '解压到此文件夹',
      );
      return dir;
    } catch (e) {
      _line('选择输出目录失败：$e');
      return null;
    }
  }

  void _logCompressed(CompressResult r) {
    final ratio = r.payloadBytes == 0
        ? '—'
        : '${((1 - r.containerBytes / r.payloadBytes) * 100).toStringAsFixed(1)}%';
    _line(
      '压缩完成：${r.engine.label} L${r.level}，'
      '${_fmtBytes(r.payloadBytes)} → ${_fmtBytes(r.containerBytes)}'
      '（节省 $ratio），耗时 ${r.elapsed.inMilliseconds} ms',
    );
    if (!Platform.isAndroid) _line('输出：${r.outputPath}');
    setState(() {
      _lastOutput = r.outputPath;
      _lastIsDir = false;
    });
  }

  // ---------- 安卓导出到「下载」目录 ----------

  static const MethodChannel _exportChannel = MethodChannel('msz/export');

  /// 安卓上应用私有目录用户看不到，把结果复制到 Download/MSZ 并返回给用户看的路径。
  /// 成功后顺手删掉应用私有目录里的那份，避免同一份文件占两遍空间。
  Future<void> _exportFileToDownloads(String path) async {
    if (!Platform.isAndroid) return;
    try {
      final String? shown = await _exportChannel.invokeMethod<String>(
        'saveFile',
        <String, Object?>{'path': path, 'relativeDir': 'MSZ'},
      );
      if (shown == null) return;
      _line('已保存到：$shown');
      try {
        File(path).deleteSync();
      } catch (_) {}
    } catch (e) {
      _line('保存到「下载」目录失败：$e');
    }
  }

  Future<void> _exportDirToDownloads(String path) async {
    if (!Platform.isAndroid) return;
    try {
      final Map<Object?, Object?>? r = await _exportChannel
          .invokeMapMethod<Object?, Object?>('saveDirectory', <String, Object?>{
            'path': path,
            'relativeDir': 'MSZ',
          });
      if (r != null) {
        _line('已保存到：${r['dir']}（${r['files']} 个文件）');
        final int failed = (r['failed'] as int?) ?? 0;
        if (failed > 0) {
          _line('有 $failed 个文件未能写出，请检查存储空间');
        } else {
          try {
            Directory(path).deleteSync(recursive: true);
          } catch (_) {}
        }
      }
    } catch (e) {
      _line('保存到「下载」目录失败：$e');
    }
  }

  // ---------- 压缩：选文件 ----------

  /// 安卓选择器可能只回传内存字节（path 为空），这里落成真实临时文件再压缩。
  Future<String> _usablePath(XFile f) async {
    if (f.path.isNotEmpty) return f.path;
    final Directory tmp = Directory.systemTemp.createTempSync('msz_pick_');
    final String name = f.name.isEmpty ? 'picked.bin' : f.name;
    final File out = File(p.join(tmp.path, name));
    await out.writeAsBytes(await f.readAsBytes(), flush: true);
    return out.path;
  }

  Future<void> _compressFiles() async {
    if (_busy) return;
    _line('打开系统文件选择器…');
    late final List<XFile> picked;
    try {
      picked = await openFiles(confirmButtonText: '选择文件');
    } catch (e) {
      _line('打开文件选择器失败：$e');
      return;
    }
    if (picked.isEmpty) {
      _line(
        '没有取到文件：选择器返回空列表。安卓上如果选的是云盘/在线文件，'
        '系统可能拿不到文件大小，请换成本地文件再试。',
      );
      return;
    }

    final List<String> paths = <String>[];
    for (final XFile f in picked) {
      try {
        paths.add(await _usablePath(f));
      } catch (e) {
        _line('读取所选文件失败：$e');
      }
    }
    if (paths.isEmpty) {
      _line('所选文件都不可读，已取消');
      return;
    }
    _line('已选择 ${paths.length} 个文件');

    final String first = paths.first;
    final String parentDir = p.dirname(first);
    final String firstBase = p.basenameWithoutExtension(first);
    // macOS 保存面板会按类型组自动补 .msz，这里不要再带扩展名，否则会变成 .msz.msz；
    // Windows/Linux 不自动补，由 _ensureMsz 兜底。
    final String suggested = paths.length == 1
        ? firstBase
        : '${firstBase}_等${paths.length}项';

    final String? outMaybe = await _resolveOutputPath(
      suggested,
      initialDirectory: _isMobile ? null : parentDir,
    );
    if (outMaybe == null) {
      _line('已取消保存');
      return;
    }
    final String outPath = outMaybe;
    final String outBase = p.basenameWithoutExtension(outPath);

    String source = first;
    Directory? tmpRoot;
    try {
      if (paths.length == 1) {
        _line('压缩文件：$first');
      } else {
        // 多文件：拷到临时目录下的同名文件夹，压出来的归档解压后就是该文件夹。
        tmpRoot = Directory.systemTemp.createTempSync('msz_batch_');
        final Directory staging = Directory(p.join(tmpRoot.path, outBase))
          ..createSync(recursive: true);
        final Set<String> used = <String>{};
        for (final String path in paths) {
          var name = p.basename(path);
          var i = 2;
          while (!used.add(name)) {
            final String ext = p.extension(name);
            name = '${p.basenameWithoutExtension(name)} ($i)$ext';
            i++;
          }
          await File(path).copy(p.join(staging.path, name));
        }
        _line('压缩 ${paths.length} 个文件（打包为 $outBase 文件夹）：');
        for (final String path in paths) {
          _line('  · $path');
        }
        source = staging.path;
      }

      setState(() {
        _busy = true;
        _progress = '准备中…';
      });
      _line('档位：${_preset.label}');

      final CompressResult r = await _service.compressPath(
        source,
        outputPath: outPath,
        preset: _preset,
        onProgress: (pct, stage) {
          if (!mounted) return;
          setState(() => _progress = '$stage  ${pct.toStringAsFixed(0)}%');
        },
      );
      _logCompressed(r);
      await _exportFileToDownloads(r.outputPath);
    } catch (e) {
      _line('压缩失败：$e');
    } finally {
      if (tmpRoot != null) {
        try {
          tmpRoot.deleteSync(recursive: true);
        } catch (_) {}
      }
      if (mounted) {
        setState(() {
          _busy = false;
          _progress = '';
        });
      }
    }
  }

  // ---------- 压缩：选文件夹 ----------

  Future<void> _compressFolder() async {
    if (_busy) return;
    _line('打开系统目录选择器…');
    String? dir;
    try {
      dir = await getDirectoryPath(confirmButtonText: '选择文件夹');
    } catch (e) {
      _line('打开目录选择器失败：$e');
      return;
    }
    if (dir == null) return;

    final String folderName = p.basename(dir);
    final String? outMaybe = await _resolveOutputPath(
      folderName,
      initialDirectory: _isMobile ? null : p.dirname(dir),
    );
    if (outMaybe == null) {
      _line('已取消保存');
      return;
    }
    final String outPath = outMaybe;

    setState(() {
      _busy = true;
      _progress = '准备中…';
    });
    _line('压缩文件夹：$dir');
    _line('档位：${_preset.label}');
    try {
      final CompressResult r = await _service.compressPath(
        dir,
        outputPath: outPath,
        preset: _preset,
        onProgress: (pct, stage) {
          if (!mounted) return;
          setState(() => _progress = '$stage  ${pct.toStringAsFixed(0)}%');
        },
      );
      _logCompressed(r);
      await _exportFileToDownloads(r.outputPath);
    } catch (e) {
      _line('压缩失败：$e');
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _progress = '';
        });
      }
    }
  }

  // ---------- 解压 ----------

  Future<void> _decompress() async {
    if (_busy) return;
    _line('打开系统文件选择器…');
    XFile? msz;
    try {
      msz = await openFile(
        acceptedTypeGroups: const <XTypeGroup>[_mszGroup],
        confirmButtonText: '打开',
      );
    } catch (e) {
      _line('打开文件选择器失败：$e');
      return;
    }
    if (msz == null) {
      _line('未选择压缩包');
      return;
    }

    String archive;
    try {
      archive = await _usablePath(msz);
    } catch (e) {
      _line('读取压缩包失败：$e');
      return;
    }

    final String? outDir = await _resolveExtractDir(archive);
    if (outDir == null) return;

    setState(() {
      _busy = true;
      _progress = '准备中…';
    });
    _line('解压：$archive');
    _line('输出目录：$outDir');
    try {
      final ExtractResult r = await _service.decompressFile(
        archive,
        outputDir: outDir,
        onProgress: (pct, stage) {
          if (!mounted) return;
          setState(() => _progress = '$stage  ${pct.toStringAsFixed(0)}%');
        },
      );
      _line(
        '解压完成：${r.engine.label}，'
        '${r.isArchive ? '归档 ${r.entryCount} 项 → 目录' : '单文件'}，'
        'payload ${_fmtBytes(r.payloadBytes)}，耗时 ${r.elapsed.inMilliseconds} ms',
      );
      if (!Platform.isAndroid) _line('结果：${r.outputPath}');
      setState(() {
        _lastOutput = r.outputPath;
        _lastIsDir = r.isArchive;
      });
      if (r.isArchive) {
        await _exportDirToDownloads(r.outputPath);
      } else {
        await _exportFileToDownloads(r.outputPath);
      }
    } catch (e) {
      _line('解压失败：$e');
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _progress = '';
        });
      }
    }
  }

  // ---------- 在文件管理器中定位结果 ----------

  Future<void> _revealLast() async {
    final target = _lastOutput;
    if (target == null) return;
    try {
      if (Platform.isMacOS) {
        await Process.run('open', <String>[if (!_lastIsDir) '-R', target]);
      } else if (Platform.isWindows) {
        await Process.run('explorer.exe', <String>[
          if (_lastIsDir) target else '/select,$target',
        ]);
      } else if (Platform.isLinux) {
        await Process.run('xdg-open', <String>[
          _lastIsDir ? target : p.dirname(target),
        ]);
      }
    } catch (e) {
      _line('打开失败：$e');
    }
  }

  Widget _actionLabel({required String label, required String sub}) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(label, style: const TextStyle(fontWeight: FontWeight.w600)),
        const SizedBox(height: 2),
        Text(
          sub,
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.normal,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }

  /// 宽屏：三个按钮横排（各占一份，图标在左）。
  Widget _actionButton({
    required IconData icon,
    required String label,
    required String sub,
    required VoidCallback? onTap,
  }) {
    return Expanded(
      child: FilledButton.tonalIcon(
        onPressed: onTap,
        icon: Icon(icon),
        label: Padding(
          padding: const EdgeInsets.symmetric(vertical: 10),
          child: _actionLabel(label: label, sub: sub),
        ),
      ),
    );
  }

  /// 窄屏（手机）：整行一个按钮，图标在左、文案两行，避免文字被挤成竖排。
  Widget _actionTile({
    required IconData icon,
    required String label,
    required String sub,
    required VoidCallback? onTap,
  }) {
    return SizedBox(
      width: double.infinity,
      child: FilledButton.tonal(
        onPressed: onTap,
        style: FilledButton.styleFrom(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          alignment: Alignment.centerLeft,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
          ),
        ),
        child: Row(
          children: <Widget>[
            Icon(icon),
            const SizedBox(width: 14),
            Expanded(
              child: _actionLabel(label: label, sub: sub),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;

    return Scaffold(
      appBar: AppBar(
        title: const Text('MSZ 压缩'),
        actions: <Widget>[
          if (_lastOutput != null && !_isMobile)
            TextButton.icon(
              onPressed: _busy ? null : _revealLast,
              icon: const Icon(Icons.folder_open, size: 18),
              label: const Text('显示结果'),
            ),
          const SizedBox(width: 8),
        ],
      ),
      body: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Row(
              children: <Widget>[
                Text('压缩档位', style: textTheme.labelLarge),
                const SizedBox(width: 12),
                Expanded(
                  child: SegmentedButton<CompressionPreset>(
                    showSelectedIcon: false,
                    segments: CompressionPreset.values
                        .map(
                          (e) => ButtonSegment<CompressionPreset>(
                            value: e,
                            label: Text(e.label),
                          ),
                        )
                        .toList(),
                    selected: <CompressionPreset>{_preset},
                    onSelectionChanged: _busy
                        ? null
                        : (s) => setState(() => _preset = s.first),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              _preset.description,
              style: textTheme.bodySmall?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 14),
            LayoutBuilder(
              builder: (context, constraints) {
                // 手机竖屏宽度不够：三个按钮横排会把文案挤成一列字，改成竖排整行按钮。
                final bool narrow = constraints.maxWidth < 620;
                final List<
                  ({
                    IconData icon,
                    String label,
                    String sub,
                    VoidCallback? onTap,
                  })
                >
                actions =
                    <
                      ({
                        IconData icon,
                        String label,
                        String sub,
                        VoidCallback? onTap,
                      })
                    >[
                      (
                        icon: Icons.insert_drive_file_outlined,
                        label: '压缩文件…',
                        sub: '可多选，自动打包',
                        onTap: _busy ? null : _compressFiles,
                      ),
                      // 安卓/iOS 的目录选择走 SAF，拿不到可读路径，暂时不提供。
                      if (!_isMobile)
                        (
                          icon: Icons.folder_outlined,
                          label: '压缩文件夹…',
                          sub: '整目录打包为 .msz',
                          onTap: _busy ? null : _compressFolder,
                        ),
                      (
                        icon: Icons.unarchive_outlined,
                        label: '解压 .msz…',
                        sub: '选择压缩包与输出目录',
                        onTap: _busy ? null : _decompress,
                      ),
                    ];

                final List<Widget> buttons = actions.map((a) {
                  if (narrow) {
                    return _actionTile(
                      icon: a.icon,
                      label: a.label,
                      sub: a.sub,
                      onTap: a.onTap,
                    );
                  }
                  return _actionButton(
                    icon: a.icon,
                    label: a.label,
                    sub: a.sub,
                    onTap: a.onTap,
                  );
                }).toList();

                if (narrow) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      for (var i = 0; i < buttons.length; i++) ...<Widget>[
                        if (i > 0) const SizedBox(height: 8),
                        buttons[i],
                      ],
                    ],
                  );
                }
                return Row(
                  children: <Widget>[
                    for (var i = 0; i < buttons.length; i++) ...<Widget>[
                      if (i > 0) const SizedBox(width: 12),
                      buttons[i],
                    ],
                  ],
                );
              },
            ),
            if (_busy) ...<Widget>[
              const SizedBox(height: 14),
              LinearProgressIndicator(
                value: _progress.endsWith('100%') ? 1 : null,
              ),
              const SizedBox(height: 6),
              Text(
                _progress,
                style: textTheme.bodySmall?.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ],
            const Divider(height: 24),
            Row(
              children: <Widget>[
                Text('日志', style: textTheme.labelLarge),
                const Spacer(),
                TextButton.icon(
                  onPressed: _busy || _log.isEmpty
                      ? null
                      : () => setState(_log.clear),
                  icon: const Icon(Icons.clear_all, size: 18),
                  label: const Text('清空'),
                ),
              ],
            ),
            Expanded(
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: _log.isEmpty
                    ? Center(
                        child: Text(
                          '选择「压缩文件」「压缩文件夹」或「解压 .msz」开始',
                          style: textTheme.bodySmall?.copyWith(
                            color: Theme.of(
                              context,
                            ).colorScheme.onSurfaceVariant,
                          ),
                        ),
                      )
                    : Scrollbar(
                        controller: _logScroll,
                        child: SingleChildScrollView(
                          controller: _logScroll,
                          child: Text(
                            _log.join('\n'),
                            style: const TextStyle(
                              fontFamily: 'monospace',
                              fontSize: 12,
                              height: 1.45,
                            ),
                          ),
                        ),
                      ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
