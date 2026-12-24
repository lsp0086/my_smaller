package com.own.my_smaller

import android.content.ContentValues
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.IOException

/**
 * 安卓侧导出：把压缩/解压结果写进系统“下载”目录（Download/MSZ），
 * 这样用户在文件管理器里能直接看到结果，而不是埋在应用私有目录里。
 * Android 10+ 用 MediaStore，不需要存储权限；更老的版本退回公共下载目录。
 */
class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "msz/export")
            .setMethodCallHandler { call, result ->
                try {
                    when (call.method) {
                        "saveFile" -> {
                            val path = call.argument<String>("path")
                            if (path == null) {
                                result.error("bad_arg", "缺少 path", null)
                                return@setMethodCallHandler
                            }
                            val sub = call.argument<String>("relativeDir") ?: "MSZ"
                            result.success(saveFile(File(path), sub))
                        }
                        "saveDirectory" -> {
                            val path = call.argument<String>("path")
                            if (path == null) {
                                result.error("bad_arg", "缺少 path", null)
                                return@setMethodCallHandler
                            }
                            val sub = call.argument<String>("relativeDir") ?: "MSZ"
                            result.success(saveDirectory(File(path), sub))
                        }
                        else -> result.notImplemented()
                    }
                } catch (t: Throwable) {
                    result.error("export_failed", t.message ?: t.toString(), null)
                }
            }
    }

    private fun saveFile(src: File, subDir: String): String {
        if (!src.exists()) throw IOException("源文件不存在：${src.path}")
        return writeEntry(src, subDir, src.name)
    }

    private fun saveDirectory(src: File, subDir: String): Map<String, Any> {
        if (!src.isDirectory) throw IOException("源目录不存在：${src.path}")
        val root = "$subDir/${src.name}"
        var ok = 0
        var failed = 0
        src.walkTopDown().filter { it.isFile }.forEach { f ->
            val relPath = f.relativeTo(src).invariantSeparatorsPath
            val parent = relPath.substringBeforeLast('/', "")
            val targetSub = if (parent.isEmpty()) root else "$root/$parent"
            try {
                writeEntry(f, targetSub, f.name)
                ok++
            } catch (t: Throwable) {
                failed++
            }
        }
        return mapOf("dir" to "Download/$root", "files" to ok, "failed" to failed)
    }

    /** 写一个文件进下载目录下的 [subDir]，返回给用户看的路径。 */
    private fun writeEntry(src: File, subDir: String, fileName: String): String {
        val notAllowed = Regex("[\\\\/:*?\"<>|]")
        val safeName = fileName.replace(notAllowed, "_")
        val relDir = "${Environment.DIRECTORY_DOWNLOADS}/$subDir"

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val values = ContentValues().apply {
                put(MediaStore.MediaColumns.DISPLAY_NAME, safeName)
                put(MediaStore.MediaColumns.MIME_TYPE, "application/octet-stream")
                put(MediaStore.MediaColumns.RELATIVE_PATH, relDir)
                put(MediaStore.MediaColumns.IS_PENDING, 1)
            }
            val uri = contentResolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values)
                ?: throw IOException("无法在下载目录创建文件：$safeName")
            val out = contentResolver.openOutputStream(uri)
                ?: throw IOException("无法写入下载目录：$safeName")
            out.use { sink -> src.inputStream().use { it.copyTo(sink) } }
            val publish = ContentValues().apply { put(MediaStore.MediaColumns.IS_PENDING, 0) }
            contentResolver.update(uri, publish, null, null)
            return "Download/$subDir/$safeName"
        }

        val dir = File(
            Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS),
            subDir,
        )
        if (!dir.exists() && !dir.mkdirs()) throw IOException("无法创建目录：$dir")
        val target = File(dir, safeName)
        src.copyTo(target, overwrite = true)
        return target.absolutePath
    }
}
