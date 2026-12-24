import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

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
    final stamp = '${t.hour.toString().padLeft(2, '0')}:'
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

  void _logCompressed(CompressResult r) {
    final ratio = r.payloadBytes == 0
        ? '—'
        : '${((1 - r.containerBytes / r.payloadBytes) * 100).toStringAsFixed(1)}%';
    _line('压缩完成：${r.engine.label} L${r.level}，'
        '${_fmtBytes(r.payloadBytes)} → ${_fmtBytes(r.containerBytes)}'
        '（节省 $ratio），耗时 ${r.elapsed.inMilliseconds} ms');
    _line('输出：${r.outputPath}');
    setState(() {
      _lastOutput = r.outputPath;
      _lastIsDir = false;
    });
  }

  // ---------- 压缩：选文件 ----------

  Future<void> _compressFiles() async {
    if (_busy) return;
    final List<XFile> files =
        await openFiles(confirmButtonText: '选择文件');
    if (files.isEmpty) return;

    final first = files.first.path;
    final parentDir = p.dirname(first);
    final firstBase = p.basenameWithoutExtension(first);
    // macOS 保存面板会按类型组自动补 .msz，这里不要再带扩展名，否则会变成 .msz.msz；
    // Windows/Linux 不自动补，由 _ensureMsz 兜底。
    final suggested = files.length == 1
        ? firstBase
        : '${firstBase}_等${files.length}项';

    final FileSaveLocation? save = await getSaveLocation(
      suggestedName: suggested,
      initialDirectory: parentDir,
      acceptedTypeGroups: const <XTypeGroup>[_mszGroup],
      confirmButtonText: '保存',
    );
    if (save == null) return;
    final outPath = _ensureMsz(save.path);
    final outBase = p.basenameWithoutExtension(outPath);

    String source = first;
    Directory? tmpRoot;
    try {
      if (files.length == 1) {
        _line('压缩文件：$first');
      } else {
        // 多文件：拷到临时目录下的同名文件夹，压出来的归档解压后就是该文件夹。
        tmpRoot = Directory.systemTemp.createTempSync('msz_batch_');
        final staging = Directory(p.join(tmpRoot.path, outBase))
          ..createSync(recursive: true);
        final used = <String>{};
        for (final f in files) {
          var name = p.basename(f.path);
          var i = 2;
          while (!used.add(name)) {
            final ext = p.extension(name);
            name = '${p.basenameWithoutExtension(name)} ($i)$ext';
            i++;
          }
          await File(f.path).copy(p.join(staging.path, name));
        }
        _line('压缩 ${files.length} 个文件（打包为 $outBase 文件夹）：');
        for (final f in files) {
          _line('  · ${f.path}');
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
    final String? dir = await getDirectoryPath(
      confirmButtonText: '选择文件夹',
    );
    if (dir == null) return;

    final folderName = p.basename(dir);
    final FileSaveLocation? save = await getSaveLocation(
      suggestedName: folderName,
      initialDirectory: p.dirname(dir),
      acceptedTypeGroups: const <XTypeGroup>[_mszGroup],
      confirmButtonText: '保存',
    );
    if (save == null) return;
    final outPath = _ensureMsz(save.path);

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
    final XFile? msz = await openFile(
      acceptedTypeGroups: const <XTypeGroup>[_mszGroup],
      confirmButtonText: '打开',
    );
    if (msz == null) return;

    final outDir = await getDirectoryPath(
      initialDirectory: p.dirname(msz.path),
      confirmButtonText: '解压到此文件夹',
    );
    if (outDir == null) return;

    setState(() {
      _busy = true;
      _progress = '准备中…';
    });
    _line('解压：${msz.path}');
    _line('输出目录：$outDir');
    try {
      final ExtractResult r = await _service.decompressFile(
        msz.path,
        outputDir: outDir,
        onProgress: (pct, stage) {
          if (!mounted) return;
          setState(() => _progress = '$stage  ${pct.toStringAsFixed(0)}%');
        },
      );
      _line('解压完成：${r.engine.label}，'
          '${r.isArchive ? '归档 ${r.entryCount} 项 → 目录' : '单文件'}，'
          'payload ${_fmtBytes(r.payloadBytes)}，耗时 ${r.elapsed.inMilliseconds} ms');
      _line('结果：${r.outputPath}');
      setState(() {
        _lastOutput = r.outputPath;
        _lastIsDir = r.isArchive;
      });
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
        await Process.run('open', <String>[
          if (!_lastIsDir) '-R',
          target,
        ]);
      } else if (Platform.isWindows) {
        await Process.run(
          'explorer.exe',
          <String>[if (_lastIsDir) target else '/select,$target'],
        );
      } else if (Platform.isLinux) {
        await Process.run(
          'xdg-open',
          <String>[_lastIsDir ? target : p.dirname(target)],
        );
      }
    } catch (e) {
      _line('打开失败：$e');
    }
  }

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
          child: Column(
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
          ),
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
          if (_lastOutput != null)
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
                        .map((e) => ButtonSegment<CompressionPreset>(
                              value: e,
                              label: Text(e.label),
                            ))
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
            Row(
              children: <Widget>[
                _actionButton(
                  icon: Icons.insert_drive_file_outlined,
                  label: '压缩文件…',
                  sub: '可多选，自动打包',
                  onTap: _busy ? null : _compressFiles,
                ),
                const SizedBox(width: 10),
                _actionButton(
                  icon: Icons.folder_outlined,
                  label: '压缩文件夹…',
                  sub: '整目录打包为 .msz',
                  onTap: _busy ? null : _compressFolder,
                ),
                const SizedBox(width: 10),
                _actionButton(
                  icon: Icons.unarchive_outlined,
                  label: '解压 .msz…',
                  sub: '选择压缩包与输出目录',
                  onTap: _busy ? null : _decompress,
                ),
              ],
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
                            color: Theme.of(context)
                                .colorScheme
                                .onSurfaceVariant,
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
