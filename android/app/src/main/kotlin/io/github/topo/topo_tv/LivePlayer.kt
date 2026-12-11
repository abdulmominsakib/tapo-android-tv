package io.github.topo.topo_tv

import android.content.Context
import android.graphics.Bitmap
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.view.TextureView
import android.view.View
import androidx.annotation.OptIn
import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.PlaybackException
import androidx.media3.common.PlaybackParameters
import androidx.media3.common.Player
import androidx.media3.common.VideoSize
import androidx.media3.common.util.TimestampAdjuster
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.DefaultHttpDataSource
import androidx.media3.exoplayer.DefaultLoadControl
import androidx.media3.exoplayer.DefaultRenderersFactory
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.mediacodec.MediaCodecSelector
import androidx.media3.exoplayer.source.ProgressiveMediaSource
import androidx.media3.extractor.Extractor
import androidx.media3.extractor.ExtractorsFactory
import androidx.media3.extractor.text.SubtitleParser
import androidx.media3.extractor.ts.DefaultTsPayloadReaderFactory
import androidx.media3.extractor.ts.TsExtractor
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory
import java.io.File
import java.util.concurrent.Executors

/**
 * Native live video view: ExoPlayer rendering into an Android TextureView,
 * embedded in Flutter with hybrid composition.
 *
 * A native view is used instead of a Flutter texture because on some
 * devices the texture's buffers are never handed back to the decoder and
 * the picture freezes after a few frames. The view is never focusable, so
 * the D-pad focus always stays in Flutter.
 */
class LiveVideoViewFactory(private val channel: MethodChannel) :
    PlatformViewFactory(StandardMessageCodec.INSTANCE) {
    override fun create(context: Context, viewId: Int, args: Any?): PlatformView {
        val params = args as? Map<*, *>
        val url = params?.get("url") as? String
            ?: throw IllegalArgumentException("url is required")
        val mode = params["mode"] as? String ?: "live"
        val isRecording = mode == "recording"
        // Never overwrite live thumbnails with SD card playback frames.
        val snapshot = if (isRecording) null else (params["snapshot"] as? String)?.let(::File)
        // Sound in the full-screen live view and in recording playback; previews stay silent.
        val audio = isRecording || (params["audio"] as? Boolean ?: false)
        return LiveVideoView(context, url, snapshot, audio, isRecording) { event ->
            channel.invokeMethod("event", event + ("id" to viewId))
        }
    }
}

/** Writes snapshots off the main thread, one at a time. */
private val snapshotWriter = Executors.newSingleThreadExecutor()

@OptIn(UnstableApi::class)
private class LiveVideoView(
    context: Context,
    url: String,
    private val snapshotFile: File?,
    private val audio: Boolean,
    private val isRecording: Boolean,
    private val emit: (Map<String, Any?>) -> Unit,
) : PlatformView {
    private val handler = Handler(Looper.getMainLooper())
    private val textureView = TextureView(context).apply {
        isFocusable = false
        isFocusableInTouchMode = false
        importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
    }
    private val player: ExoPlayer
    private var released = false
    @Volatile
    private var lastFrameAtMs = 0L
    private var firstFrameSeen = false
    private var stallReported = false
    private val stallMs = if (isRecording) 15_000L else 8_000L
    private var lastPosEmitMs = 0L

    /**
     * Saves a small JPEG of the current frame so the app can show the last
     * picture instantly next time, while the stream is still connecting.
     */
    private val snapshotTask: Runnable = object : Runnable {
        override fun run() {
            if (released) return
            val file = snapshotFile
            val bitmap = if (file != null && textureView.isAvailable) textureView.getBitmap(480, 270) else null
            if (file != null && bitmap != null) {
                snapshotWriter.execute {
                    try {
                        file.parentFile?.mkdirs()
                        val tmp = File(file.path + ".tmp")
                        tmp.outputStream().use { bitmap.compress(Bitmap.CompressFormat.JPEG, 80, it) }
                        if (tmp.renameTo(file)) handler.post { if (!released) emit(mapOf("state" to "snapshot")) }
                    } catch (_: Exception) {
                    } finally {
                        bitmap.recycle()
                    }
                }
            }
            handler.postDelayed(this, 20_000)
        }
    }
    private var speedUp = false

    /**
     * Watches for frozen frames (e.g. decoder/renderer stalls while the relay
     * connection stays open) and keeps live playback near the live edge by
     * playing slightly faster while more than ~1.5 s is buffered.
     */
    private val monitor: Runnable = object : Runnable {
        override fun run() {
            if (released) return
            val now = SystemClock.elapsedRealtime()
            if (firstFrameSeen && player.playWhenReady && !stallReported && now - lastFrameAtMs > stallMs) {
                stallReported = true
                emit(mapOf("state" to "error", "message" to "The video stopped updating"))
                return
            }
            if (isRecording) {
                if (firstFrameSeen && now - lastPosEmitMs >= 1_000L) {
                    lastPosEmitMs = now
                    emit(mapOf("state" to "position", "ms" to player.currentPosition))
                }
            } else {
                val ahead = player.bufferedPosition - player.currentPosition
                if (!speedUp && ahead > 1500) {
                    speedUp = true
                    player.playbackParameters = PlaybackParameters(1.25f)
                } else if (speedUp && ahead < 600) {
                    speedUp = false
                    player.playbackParameters = PlaybackParameters(1f)
                }
            }
            handler.postDelayed(this, 500)
        }
    }

    init {
        // Live previews keep small buffers for low latency; SD recordings
        // buffer more ahead for smooth playback at 1.0x speed.
        val loadControl = DefaultLoadControl.Builder()
            .setBufferDurationsMs(
                if (isRecording) 2000 else 500,
                if (isRecording) 15000 else 4000,
                if (isRecording) 1000 else 250,
                if (isRecording) 2000 else 500,
            )
            .setPrioritizeTimeOverSizeThresholds(true)
            .build()
        // The relay always sends MPEG-TS. A custom payload reader factory adds
        // Tapo's G.711 audio (see TapoAudio.kt), which ExoPlayer drops.
        val tsFlags = DefaultTsPayloadReaderFactory.FLAG_ALLOW_NON_IDR_KEYFRAMES or
            DefaultTsPayloadReaderFactory.FLAG_DETECT_ACCESS_UNITS
        val audioSampleRate = if (isRecording) 16000 else 8000
        val extractors = ExtractorsFactory {
            arrayOf<Extractor>(
                TsExtractor(
                    TsExtractor.MODE_SINGLE_PMT,
                    TsExtractor.FLAG_EMIT_RAW_SUBTITLE_DATA,
                    SubtitleParser.Factory.UNSUPPORTED,
                    TimestampAdjuster(0),
                    TapoTsPayloadReaderFactory(tsFlags, audioSampleRate),
                    TsExtractor.DEFAULT_TIMESTAMP_SEARCH_BYTES,
                )
            )
        }
        val dataSource = DefaultHttpDataSource.Factory()
            .setConnectTimeoutMs(10_000)
            .setReadTimeoutMs(30_000)
        val source = ProgressiveMediaSource.Factory(dataSource, extractors)
            .createMediaSource(MediaItem.fromUri(Uri.parse(url)))

        player = ExoPlayer.Builder(context, renderersFactory(context))
            .setLoadControl(loadControl)
            .build()
        if (audio) {
            // Media usage lets the TV's volume keys control stream volume.
            // A camera viewer must never pause its video because of audio focus.
            player.setAudioAttributes(
                AudioAttributes.Builder()
                    .setUsage(C.USAGE_MEDIA)
                    .setContentType(C.AUDIO_CONTENT_TYPE_MOVIE)
                    .build(),
                false,
            )
            player.volume = 1f
        } else {
            // Don't even decode audio for silent previews.
            player.trackSelectionParameters = player.trackSelectionParameters.buildUpon()
                .setTrackTypeDisabled(C.TRACK_TYPE_AUDIO, true)
                .build()
            player.volume = 0f
        }
        player.setVideoTextureView(textureView)
        player.setVideoFrameMetadataListener { _, _, _, _ ->
            lastFrameAtMs = SystemClock.elapsedRealtime()
        }
        player.addListener(object : Player.Listener {
            override fun onPlaybackStateChanged(state: Int) {
                when (state) {
                    Player.STATE_BUFFERING -> emit(mapOf("state" to "buffering"))
                    Player.STATE_READY -> emit(mapOf("state" to "playing"))
                    Player.STATE_ENDED -> emit(
                        if (isRecording) mapOf("state" to "ended")
                        else mapOf("state" to "error", "message" to "Stream ended")
                    )
                    else -> {}
                }
            }

            override fun onVideoSizeChanged(videoSize: VideoSize) {
                if (videoSize.width <= 0 || videoSize.height <= 0) return
                emit(
                    mapOf(
                        "state" to "size",
                        "width" to videoSize.width,
                        "height" to videoSize.height,
                    )
                )
            }

            override fun onRenderedFirstFrame() {
                firstFrameSeen = true
                lastFrameAtMs = SystemClock.elapsedRealtime()
                emit(mapOf("state" to "firstFrame"))
                if (snapshotFile != null) {
                    handler.removeCallbacks(snapshotTask)
                    handler.postDelayed(snapshotTask, 1500)
                }
            }

            override fun onPlayerError(error: PlaybackException) {
                emit(mapOf("state" to "error", "message" to (error.cause?.message ?: error.message)))
            }
        })
        player.setMediaSource(source)
        player.playWhenReady = true
        player.prepare()
        handler.postDelayed(monitor, 1000)
    }

    override fun getView(): View = textureView

    companion object {
        /**
         * Emulators expose a "goldfish" hardware decoder that stalls after a
         * dozen frames on live H.264, so there prefer the software decoder.
         * Real TVs keep their hardware decoders.
         */
        private val isEmulator: Boolean =
            Build.HARDWARE.contains("goldfish") || Build.HARDWARE.contains("ranchu") ||
                Build.PRODUCT.startsWith("sdk_") || Build.FINGERPRINT.contains("generic")

        fun renderersFactory(context: Context): DefaultRenderersFactory {
            val factory = DefaultRenderersFactory(context).setEnableDecoderFallback(true)
            if (!isEmulator) return factory
            return factory.setMediaCodecSelector { mimeType, secure, tunneling ->
                MediaCodecSelector.DEFAULT.getDecoderInfos(mimeType, secure, tunneling)
                    .sortedBy { it.hardwareAccelerated }
            }
        }
    }

    override fun dispose() {
        if (released) return
        released = true
        handler.removeCallbacks(monitor)
        handler.removeCallbacks(snapshotTask)
        player.release()
    }
}
