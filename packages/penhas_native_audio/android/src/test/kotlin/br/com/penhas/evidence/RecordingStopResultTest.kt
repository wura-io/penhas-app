package br.com.penhas.evidence

import android.os.Looper
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [28])
class RecordingStopResultTest {
    @Test fun failedFinalizationRejectsPendingStop() {
        val error = terminalStopError(mapOf(
            "state" to "failed", "message" to "Cannot persist final chunk",
        ))
        val replies = mutableListOf<String?>()
        NativeRuntime.stopReplies.add { replies.add(it) }

        NativeRuntime.stopped(error)
        shadowOf(Looper.getMainLooper()).idle()

        assertEquals(listOf("Cannot persist final chunk"), replies)
        assertEquals(0, NativeRuntime.stopReplies.size)
    }

    @Test fun onlyPersistedStoppedStateSucceeds() {
        assertNull(terminalStopError(mapOf("state" to "stopped", "session" to "current")))
        assertEquals("Recording finalization not confirmed",
            terminalStopError(mapOf("state" to "recording")))
    }

    @Test fun previousStopReplyCannotFinishTheNextCapture() {
        val replies = mutableListOf<String?>()
        NativeRuntime.stopReplies.add { replies.add("A:$it") }
        NativeRuntime.stopped("A failed")
        NativeRuntime.stopReplies.add { replies.add("B:$it") }
        shadowOf(Looper.getMainLooper()).idle()

        assertEquals(listOf("A:A failed"), replies)
        assertEquals(1, NativeRuntime.stopReplies.size)
        NativeRuntime.stopReplies.clear()
    }
}
