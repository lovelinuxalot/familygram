package cc.lovelinuxalot.familygram

import android.content.Context
import android.graphics.Bitmap
import android.media.MediaMetadataRetriever
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import androidx.media3.common.MediaItem
import androidx.media3.common.MimeTypes
import androidx.media3.common.util.UnstableApi
import androidx.media3.effect.FrameDropEffect
import androidx.media3.effect.Presentation
import androidx.media3.transformer.Composition
import androidx.media3.transformer.DefaultEncoderFactory
import androidx.media3.transformer.EditedMediaItem
import androidx.media3.transformer.EditedMediaItemSequence
import androidx.media3.transformer.Effects
import androidx.media3.transformer.ExportException
import androidx.media3.transformer.ExportResult
import androidx.media3.transformer.ProgressHolder
import androidx.media3.transformer.Transformer
import androidx.media3.transformer.VideoEncoderSettings
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.File
import java.util.UUID
import java.util.concurrent.Executors

// Video probe, frame grab and H.265 compress for video posts (channel familygram/video).
// See docs/design/2026-12-16-video-posts.md §4.
@UnstableApi
class VideoTools(private val context: Context, messenger: BinaryMessenger) :
    MethodChannel.MethodCallHandler, EventChannel.StreamHandler {

    private val main = Handler(Looper.getMainLooper())
    private val io = Executors.newSingleThreadExecutor()
    private var progressSink: EventChannel.EventSink? = null
    private var transformer: Transformer? = null
    // Non-null while a compress runs (probe and encode); marks the job busy.
    private var pending: MethodChannel.Result? = null
    private var pendingOut: File? = null

    private val methods = MethodChannel(messenger, "familygram/video")
    private val events = EventChannel(messenger, "familygram/video/progress")

    init {
        methods.setMethodCallHandler(this)
        events.setStreamHandler(this)
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) { progressSink = events }
    override fun onCancel(arguments: Any?) { progressSink = null }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        if (call.method == "cancel") {
            stop("stopped", "cancelled")
            return result.success(null)
        }
        val path = call.argument<String>("path") ?: return result.error("args", "path required", null)
        when (call.method) {
            "probe" -> background(result) { probe(path) }
            "frames" -> {
                val times = call.argument<List<Number>>("timesMs") ?: emptyList()
                val maxHeight = call.argument<Int>("maxHeight") ?: 160
                // One frame (the cover) must be exact; the trim strip can use fast sync frames.
                val opt = if (times.size == 1) MediaMetadataRetriever.OPTION_CLOSEST else MediaMetadataRetriever.OPTION_CLOSEST_SYNC
                background(result) { times.map { frame(path, it.toLong(), maxHeight, opt) } }
            }
            "compress" -> compress(
                path,
                (call.argument<Number>("startMs") ?: 0).toLong(),
                (call.argument<Number>("durationMs") ?: 30_000).toLong(),
                result,
            )
            else -> result.notImplemented()
        }
    }

    private fun background(result: MethodChannel.Result, work: () -> Any) {
        io.execute {
            try {
                val value = work()
                main.post { result.success(value) }
            } catch (e: Exception) {
                main.post { result.error("failed", e.message, null) }
            }
        }
    }

    private fun probe(path: String): Map<String, Any> {
        val r = MediaMetadataRetriever()
        try {
            r.setDataSource(path)
            val w = r.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_WIDTH)?.toInt() ?: 0
            val h = r.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_HEIGHT)?.toInt() ?: 0
            val rot = r.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_ROTATION)?.toInt() ?: 0
            val swap = rot == 90 || rot == 270
            return mapOf(
                "durationMs" to (r.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLong() ?: 0L),
                "width" to if (swap) h else w,
                "height" to if (swap) w else h,
                "hasAudio" to (r.extractMetadata(MediaMetadataRetriever.METADATA_KEY_HAS_AUDIO) == "yes"),
                "mime" to (r.extractMetadata(MediaMetadataRetriever.METADATA_KEY_MIMETYPE) ?: ""),
            )
        } finally {
            r.release()
        }
    }

    private fun frame(path: String, timeMs: Long, maxHeight: Int, opt: Int): ByteArray {
        val r = MediaMetadataRetriever()
        try {
            r.setDataSource(path)
            val us = timeMs * 1000
            val full = r.getFrameAtTime(us, opt) ?: throw IllegalStateException("no frame at $timeMs ms")
            // getFrameAtTime applies the rotation flag; scale here (getScaledFrameAtTime needs API 27).
            val scale = minOf(1f, maxHeight.toFloat() / full.height)
            val bmp = if (scale < 1f) {
                Bitmap.createScaledBitmap(full, (full.width * scale).toInt().coerceAtLeast(1), maxHeight, true)
            } else full
            val out = ByteArrayOutputStream()
            bmp.compress(Bitmap.CompressFormat.JPEG, 85, out)
            return out.toByteArray()
        } finally {
            r.release()
        }
    }

    // Ends the running job (cancel or error) and answers its pending call once.
    private fun stop(code: String, message: String) {
        val r = pending ?: return
        pending = null
        transformer?.cancel()
        transformer = null
        main.removeCallbacks(poller)
        pendingOut?.delete()
        pendingOut = null
        r.error(code, message, null)
    }

    // Called from MainActivity.cleanUpFlutterEngine.
    fun dispose() {
        stop("stopped", "engine destroyed")
        methods.setMethodCallHandler(null)
        events.setStreamHandler(null)
        io.shutdown()
    }

    private val progressHolder = ProgressHolder()
    private val poller = object : Runnable {
        override fun run() {
            val current = transformer ?: return
            if (current.getProgress(progressHolder) == Transformer.PROGRESS_STATE_AVAILABLE) {
                progressSink?.success(progressHolder.progress / 100.0)
            }
            main.postDelayed(this, 250)
        }
    }

    private fun compress(path: String, startMs: Long, durationMs: Long, result: MethodChannel.Result) {
        if (pending != null) return result.error("busy", "compression already running", null)
        pending = result
        // probe reads the file, so keep it off the main thread.
        io.execute {
            val src = try { probe(path) } catch (e: Exception) {
                main.post { stop("failed", e.message ?: "probe failed") }
                return@execute
            }
            main.post { if (pending === result) start(path, startMs, durationMs, src, result) }
        }
    }

    // Runs on the main thread: Transformer must start on a Looper thread; Media3 encodes on its own threads.
    private fun start(path: String, startMs: Long, durationMs: Long, src: Map<String, Any>, result: MethodChannel.Result) {
        val w = src["width"] as Int
        val h = src["height"] as Int
        val effects = mutableListOf<androidx.media3.common.Effect>(FrameDropEffect.createDefaultFrameDropEffect(30f))
        val shortSide = minOf(w, h)
        if (shortSide > 1080) {
            // Presentation works on the rotated (display) frame; keep the aspect ratio.
            val targetHeight = (h * 1080f / shortSide).toInt() / 2 * 2
            effects.add(Presentation.createForHeight(targetHeight))
        }
        val item = MediaItem.Builder()
            .setUri(Uri.fromFile(File(path)))
            .setClippingConfiguration(
                MediaItem.ClippingConfiguration.Builder()
                    .setStartPositionMs(startMs)
                    .setEndPositionMs(startMs + durationMs)
                    .build(),
            )
            .build()
        val edited = EditedMediaItem.Builder(item).setEffects(Effects(listOf(), effects)).build()
        val composition = Composition.Builder(EditedMediaItemSequence.Builder(edited).build())
            .setHdrMode(Composition.HDR_MODE_TONE_MAP_HDR_TO_SDR_USING_OPEN_GL)
            .build()
        val out = File(context.cacheDir, "video-${UUID.randomUUID()}.mp4")

        // No fallback: a phone without an H.265 encoder fails early instead of after a full H.264 encode.
        val encoders = DefaultEncoderFactory.Builder(context)
            .setRequestedVideoEncoderSettings(VideoEncoderSettings.Builder().setBitrate(6_000_000).setiFrameIntervalSeconds(2f).build())
            .setEnableFallback(false)
            .build()
        val t = Transformer.Builder(context)
            .setVideoMimeType(MimeTypes.VIDEO_H265)
            .setAudioMimeType(MimeTypes.AUDIO_AAC)
            .setEncoderFactory(encoders)
            .addListener(object : Transformer.Listener {
                override fun onCompleted(composition: Composition, exportResult: ExportResult) {
                    if (pending !== result) return // cancelled
                    pending = null
                    transformer = null
                    pendingOut = null
                    main.removeCallbacks(poller)
                    if (exportResult.videoMimeType != MimeTypes.VIDEO_H265) {
                        out.delete()
                        result.error("unsupported", "encoder gave ${exportResult.videoMimeType}", null)
                        return
                    }
                    io.execute {
                        try {
                            val p = probe(out.path)
                            val value = mapOf(
                                "path" to out.path,
                                "width" to p["width"]!!,
                                "height" to p["height"]!!,
                                "durationMs" to p["durationMs"]!!,
                                "codec" to "hevc",
                            )
                            main.post { result.success(value) }
                        } catch (e: Exception) {
                            out.delete()
                            main.post { result.error("failed", e.message, null) }
                        }
                    }
                }

                override fun onError(composition: Composition, exportResult: ExportResult, exportException: ExportException) {
                    if (pending !== result) return // cancelled
                    stop("failed", exportException.message ?: "export failed")
                }
            })
            .build()
        transformer = t
        pendingOut = out
        try {
            t.start(composition, out.path)
        } catch (e: Exception) {
            stop("failed", e.message ?: "export failed")
            return
        }
        main.removeCallbacks(poller)
        main.post(poller)
    }
}
