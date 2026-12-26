package com.example.musicbox

import android.content.Context
import android.os.Handler
import android.os.Looper
import com.yausername.ffmpeg.FFmpeg
import com.yausername.youtubedl_android.YoutubeDL
import com.yausername.youtubedl_android.YoutubeDLRequest
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.concurrent.ConcurrentHashMap

class Downloads(private val context: Context, messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, "musicbox/downloads")
    private val jobs = ConcurrentHashMap<String, Thread>()
    private val main = Handler(Looper.getMainLooper())

    init {
        channel.setMethodCallHandler { call, result ->
            // FFmpeg.init has already unpacked the libraries for the download.
            if (call.method == "ffmpeg") {
                val packages = File(context.noBackupFilesDir, "${YoutubeDL.baseName}/packages")
                result.success(mapOf(
                    "binary" to File(context.applicationInfo.nativeLibraryDir, "libffmpeg.so").path,
                    "libraries" to listOf("python", "ffmpeg").joinToString(":") {
                        File(packages, "$it/usr/lib").path
                    }
                ))
                return@setMethodCallHandler
            }
            val id = call.argument<String>("id") ?: return@setMethodCallHandler result.error("id", null, null)
            if (call.method == "cancel") {
                jobs[id]?.interrupt()
                result.success(null)
                return@setMethodCallHandler
            }
            val source = call.argument<String>("source").orEmpty()
            val folder = call.argument<String>("folder")
            val worker = Thread({
                try {
                    val request = YoutubeDLRequest(when (call.method) {
                        "search" -> "ytsearch12:$source"
                        "scSearch" -> "scsearch10:$source"
                        else -> source
                    })
                    when (call.method) {
                        "search", "scSearch" -> {
                            require(source.length in 1..440 && source.none { it.isISOControl() })
                            request.addCommands(listOf("--flat-playlist", "--skip-download",
                                "--print", "%(.{id,title,channel,duration,availability,live_status,uploader,webpage_url})j"))
                        }
                        "playlist" -> {
                            require(Regex("""https://www\.youtube\.com/playlist\?list=[\w-]{2,128}""").matches(source))
                            request.addCommands(listOf("--flat-playlist", "--yes-playlist", "--skip-download",
                                "--playlist-end", "1001", "--print",
                                "%(.{id,title,channel,availability,playlist_title,playlist_count})j"))
                        }
                        "audio" -> {
                            require(Regex("""https://(www\.youtube\.com/watch\?v=[\w-]{11}|soundcloud\.com/[\w-]+/[\w-]+)""").matches(source))
                            val dir = File(requireNotNull(folder)).canonicalFile
                            require(dir.parentFile == context.cacheDir.canonicalFile && dir.name.startsWith("musicbox-audio-"))
                            call.argument<String>("videoFormat")?.let { format ->
                                require(source.startsWith("https://www.youtube.com/") && format.startsWith("bv["))
                                request.addCommands(listOf("-f", format, "--merge-output-format", "mkv", "--keep-video"))
                            }
                            request.addCommands(listOf("--no-playlist", "--newline", "--progress", "--progress-template",
                                "download:MB:%(progress.downloaded_bytes)s:%(progress.total_bytes)s:%(progress.total_bytes_estimate)s:%(info.format_id)s",
                                "--max-filesize", "1G",
                                "-x", "--embed-metadata", "-o", File(dir, "track.%(ext)s").path))
                        }
                        else -> throw IllegalArgumentException()
                    }
                    synchronized(YoutubeDL) {
                        // The wrapper otherwise keeps the old zipapp across APK upgrades.
                        val marker = File(context.noBackupFilesDir, "musicbox-ytdlp.version")
                        val version = File(context.applicationInfo.sourceDir).lastModified().toString()
                        val executable = File(context.noBackupFilesDir,
                            "${YoutubeDL.baseName}/${YoutubeDL.ytdlpDirName}/${YoutubeDL.ytdlpBin}")
                        if (!marker.exists() || marker.readText() != version || !executable.exists()) {
                            executable.parentFile!!.mkdirs()
                            val tmp = File(executable.parentFile, "yt-dlp.tmp")
                            context.resources.openRawResource(R.raw.ytdlp).use { input ->
                                tmp.outputStream().use { output -> input.copyTo(output) }
                            }
                            check(tmp.renameTo(executable))
                            marker.writeText(version)
                        }
                        YoutubeDL.init(context)
                        FFmpeg.init(context)
                    }
                    if (Thread.interrupted()) throw InterruptedException()
                    request.addCommands(listOf("--ignore-config", "--socket-timeout", "15", "--retries", "2"))
                    val response = YoutubeDL.execute(request, id, false) { _, _, line ->
                        if (line.startsWith("MB:")) main.post {
                            channel.invokeMethod("progress", mapOf("id" to id, "line" to line))
                        }
                    }
                    result.success(if (folder == null) response.out else "")
                } catch (e: Exception) {
                    // Dart classifies this locally and discards the raw diagnostic.
                    result.error("download", e.javaClass.simpleName, e.message?.takeLast(8192))
                } finally {
                    jobs.remove(id)
                }
            }, "MusicBox download")
            jobs[id] = worker
            worker.start()
        }
    }

    fun close() {
        channel.setMethodCallHandler(null)
        jobs.values.forEach { it.interrupt() }
    }
}
