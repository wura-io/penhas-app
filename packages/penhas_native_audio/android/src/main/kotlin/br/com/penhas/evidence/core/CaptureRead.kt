package br.com.penhas.evidence.core

import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.abs

data class CompletedRead(val peak: Int?, val confirmStart: Boolean)

fun appendCompletedRead(
    capture: CaptureSession, samples: ShortArray, count: Int, stopping: Boolean, first: Boolean
): CompletedRead {
    if (count <= 0) {
        if (stopping) return CompletedRead(null, false)
        error("Microphone read failed ($count)")
    }
    val bytes = ByteBuffer.allocate(count * 2).order(ByteOrder.LITTLE_ENDIAN)
    var peak = 0
    for (i in 0 until count) { bytes.putShort(samples[i]); peak = maxOf(peak, abs(samples[i].toInt())) }
    capture.append(bytes.array())
    return CompletedRead(peak, first && !stopping)
}
