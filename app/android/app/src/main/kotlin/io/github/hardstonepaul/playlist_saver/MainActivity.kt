package io.github.hardstonepaul.playlist_saver

import android.Manifest
import android.content.ContentValues
import android.content.Intent
import android.content.pm.PackageManager
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaMuxer
import android.os.Build
import android.provider.MediaStore
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.nio.ByteBuffer
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {
    private val worker = Executors.newSingleThreadExecutor()
    private var permissionReply: MethodChannel.Result? = null
    private val songs = MediaStore.Audio.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "playlist_saver/device")
            .setMethodCallHandler { call, reply ->
                when (call.method) {
                    "cacheDir" -> reply.success(cacheDir.path)
                    "askPermissions" -> askPermissions(reply)
                    "remux" -> inBackground(reply) { remux(call.text("from"), call.text("to")); null }
                    "exists" -> inBackground(reply) { exists(call.text("folder"), call.text("name")) }
                    "save" -> inBackground(reply) {
                        save(File(call.text("from")), call.text("folder"), call.text("name"))
                        null
                    }
                    "keepAlive" -> {
                        val intent = Intent(this, DownloadService::class.java).putExtra("text", call.text("text"))
                        // Android may refuse a new service while the app is in the background.
                        runCatching { startForegroundService(intent) }
                        reply.success(null)
                    }
                    "release" -> {
                        stopService(Intent(this, DownloadService::class.java))
                        reply.success(null)
                    }
                    else -> reply.notImplemented()
                }
            }
    }

    private fun MethodCall.text(key: String): String = argument<String>(key)!!

    private fun inBackground(reply: MethodChannel.Result, work: () -> Any?) {
        worker.execute {
            val result = runCatching(work)
            runOnUiThread {
                result.fold({ reply.success(it) }, { reply.error("device", it.message ?: it.toString(), null) })
            }
        }
    }

    /** Reading music lets the app skip songs saved before a reinstall; saving works without it. */
    private fun askPermissions(reply: MethodChannel.Result) {
        val wanted = if (Build.VERSION.SDK_INT >= 33) {
            listOf(Manifest.permission.READ_MEDIA_AUDIO, Manifest.permission.POST_NOTIFICATIONS)
        } else {
            listOf(Manifest.permission.READ_EXTERNAL_STORAGE)
        }
        val missing = wanted.filter { checkSelfPermission(it) != PackageManager.PERMISSION_GRANTED }
        if (missing.isEmpty() || permissionReply != null) return reply.success(null)
        permissionReply = reply
        requestPermissions(missing.toTypedArray(), 1)
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        permissionReply?.success(null)
        permissionReply = null
    }

    private fun remux(from: String, to: String) {
        val input = MediaExtractor()
        try {
            input.setDataSource(from)
            val index = (0 until input.trackCount).first {
                input.getTrackFormat(it).getString(MediaFormat.KEY_MIME)!!.startsWith("audio/")
            }
            input.selectTrack(index)
            val output = MediaMuxer(to, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
            try {
                val track = output.addTrack(input.getTrackFormat(index))
                output.start()
                val buffer = ByteBuffer.allocate(1 shl 20)
                val info = MediaCodec.BufferInfo()
                while (true) {
                    val size = input.readSampleData(buffer, 0)
                    if (size < 0) break
                    info.set(0, size, input.sampleTime, MediaCodec.BUFFER_FLAG_KEY_FRAME)
                    output.writeSampleData(track, buffer, info)
                    input.advance()
                }
                output.stop()
            } finally {
                output.release()
            }
        } finally {
            input.release()
        }
    }

    private fun exists(folder: String, name: String): Boolean = contentResolver.query(
        songs,
        arrayOf(MediaStore.Audio.Media._ID),
        "${MediaStore.Audio.Media.RELATIVE_PATH} = ? AND ${MediaStore.Audio.Media.DISPLAY_NAME} = ?",
        arrayOf("$folder/", name),
        null,
    )?.use { it.count > 0 } ?: false

    private fun save(file: File, folder: String, name: String) {
        val values = ContentValues().apply {
            put(MediaStore.Audio.Media.DISPLAY_NAME, name)
            put(MediaStore.Audio.Media.MIME_TYPE, "audio/mp4")
            put(MediaStore.Audio.Media.RELATIVE_PATH, "$folder/")
            put(MediaStore.Audio.Media.IS_PENDING, 1)
        }
        val uri = contentResolver.insert(songs, values) ?: error("Android refused to create the file")
        try {
            contentResolver.openOutputStream(uri)!!.use { out -> file.inputStream().use { it.copyTo(out) } }
            contentResolver.update(uri, ContentValues().apply { put(MediaStore.Audio.Media.IS_PENDING, 0) }, null, null)
        } catch (e: Exception) {
            contentResolver.delete(uri, null, null) // never leave half a song behind
            throw e
        }
    }

    override fun onDestroy() {
        stopService(Intent(this, DownloadService::class.java))
        worker.shutdown()
        super.onDestroy()
    }
}
