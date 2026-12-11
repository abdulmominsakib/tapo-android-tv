package io.github.topo.topo_tv

import android.util.SparseArray
import androidx.annotation.OptIn
import androidx.media3.common.C
import androidx.media3.common.Format
import androidx.media3.common.MimeTypes
import androidx.media3.common.util.ParsableByteArray
import androidx.media3.common.util.UnstableApi
import androidx.media3.extractor.ExtractorOutput
import androidx.media3.extractor.TrackOutput
import androidx.media3.extractor.ts.DefaultTsPayloadReaderFactory
import androidx.media3.extractor.ts.ElementaryStreamReader
import androidx.media3.extractor.ts.PesReader
import androidx.media3.extractor.ts.TsPayloadReader

/**
 * Tapo camera audio.
 *
 * Tapo cameras put G.711 audio (A-law, 8 kHz mono) in their MPEG-TS with the
 * private stream type 0x90 (PCMU as 0x91). ExoPlayer does not know these
 * types and silently drops the track, so the stream played without sound.
 *
 * Here those PES packets are decoded to 16-bit PCM in Kotlin and handed to
 * ExoPlayer as raw audio, so no G.711 decoder is needed on the TV. AAC
 * (0x0F), which some models send, is still handled by ExoPlayer itself.
 */
@OptIn(UnstableApi::class)
class TapoTsPayloadReaderFactory(
    flags: Int,
    private val sampleRate: Int = 8000,
) : TsPayloadReader.Factory {
    private val fallback = DefaultTsPayloadReaderFactory(flags)

    override fun createInitialPayloadReaders(): SparseArray<TsPayloadReader> =
        fallback.createInitialPayloadReaders()

    override fun createPayloadReader(streamType: Int, esInfo: TsPayloadReader.EsInfo): TsPayloadReader? =
        when (streamType) {
            STREAM_TYPE_TAPO_PCMA -> PesReader(G711Reader(alaw = true, sampleRate = sampleRate))
            STREAM_TYPE_TAPO_PCMU -> PesReader(G711Reader(alaw = false, sampleRate = sampleRate))
            else -> fallback.createPayloadReader(streamType, esInfo)
        }

    companion object {
        const val STREAM_TYPE_TAPO_PCMA = 0x90
        const val STREAM_TYPE_TAPO_PCMU = 0x91
    }
}

/** One PES packet = one audio sample of 16-bit PCM, timed by the PES timestamp. */
@OptIn(UnstableApi::class)
private class G711Reader(
    private val alaw: Boolean,
    private val sampleRate: Int,
) : ElementaryStreamReader {
    private lateinit var output: TrackOutput
    private var timeUs = C.TIME_UNSET
    private var nextTimeUs = C.TIME_UNSET
    private var size = 0
    private var pcmData = ByteArray(0)
    private val pcm = ParsableByteArray()

    override fun seek() {
        timeUs = C.TIME_UNSET
        nextTimeUs = C.TIME_UNSET
        size = 0
    }

    override fun createTracks(extractorOutput: ExtractorOutput, idGenerator: TsPayloadReader.TrackIdGenerator) {
        idGenerator.generateNewId()
        output = extractorOutput.track(idGenerator.trackId, C.TRACK_TYPE_AUDIO)
        output.format(
            Format.Builder()
                .setId(idGenerator.formatId)
                .setSampleMimeType(MimeTypes.AUDIO_RAW)
                .setPcmEncoding(C.ENCODING_PCM_16BIT)
                .setChannelCount(1)
                .setSampleRate(sampleRate)
                .build()
        )
    }

    override fun packetStarted(pesTimeUs: Long, flags: Int) {
        timeUs = if (pesTimeUs != C.TIME_UNSET) pesTimeUs else nextTimeUs
        size = 0
    }

    override fun consume(data: ParsableByteArray) {
        val n = data.bytesLeft()
        if (n <= 0) return
        val needed = n * 2
        if (pcmData.size < needed) {
            pcmData = ByteArray(needed)
        }
        pcm.reset(pcmData, needed)
        val out = pcmData
        val table = if (alaw) ALAW else ULAW
        for (i in 0 until n) {
            val s = table[data.readUnsignedByte()].toInt()
            out[i * 2] = (s and 0xFF).toByte()              // little endian
            out[i * 2 + 1] = ((s shr 8) and 0xFF).toByte()
        }
        output.sampleData(pcm, needed)
        size += needed
    }

    override fun packetFinished(isEndOfInput: Boolean) {
        if (timeUs != C.TIME_UNSET && size > 0) {
            output.sampleMetadata(timeUs, C.BUFFER_FLAG_KEY_FRAME, size, 0, null)
            nextTimeUs = timeUs + (size / 2L) * 1_000_000L / sampleRate
        }
        size = 0
    }

    companion object {
        /** ITU-T G.711 A-law -> 16-bit linear. */
        val ALAW = ShortArray(256) { i ->
            val a = i xor 0x55
            val seg = (a shr 4) and 0x07
            var t = (a and 0x0F) shl 4
            t = when (seg) {
                0 -> t + 8
                1 -> t + 0x108
                else -> (t + 0x108) shl (seg - 1)
            }
            (if (a and 0x80 != 0) t else -t).toShort()
        }

        /** ITU-T G.711 mu-law -> 16-bit linear. */
        val ULAW = ShortArray(256) { i ->
            val u = i.inv() and 0xFF
            var t = ((u and 0x0F) shl 3) + 0x84
            t = t shl ((u and 0x70) shr 4)
            (if (u and 0x80 != 0) 0x84 - t else t - 0x84).toShort()
        }
    }
}
