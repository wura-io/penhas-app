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
        NativeRuntime.stopReplies.add { error, _ -> replies.add(error) }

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
        NativeRuntime.stopReplies.add { error, _ -> replies.add("A:$error") }
        NativeRuntime.stopped("A failed")
        NativeRuntime.stopReplies.add { error, _ -> replies.add("B:$error") }
        shadowOf(Looper.getMainLooper()).idle()

        assertEquals(listOf("A:A failed"), replies)
        assertEquals(1, NativeRuntime.stopReplies.size)
        NativeRuntime.stopReplies.clear()
    }

    @Test fun staleSessionCannotRequestStopOfAnActiveCapture() {
        val earlierSession = "A"
        NativeRuntime.active = true
        NativeRuntime.activeSession = "B"
        NativeRuntime.stopRequested = false
        val replies = mutableListOf<String?>()

        NativeRuntime.requestStop(earlierSession) { error, _ -> replies.add(error) }
        assertEquals(false, NativeRuntime.stopRequested)
        assertEquals(0, NativeRuntime.stopReplies.size)
        assertEquals(listOf("Recording session changed"), replies)
        NativeRuntime.active = false
        NativeRuntime.activeSession = null
    }

    @Test fun stopReplyKeepsItsOwnTerminalSnapshot() {
        val sessions = mutableListOf<String?>()
        NativeRuntime.stopReplies.add { _, terminal -> sessions.add(terminal?.get("session") as? String) }
        NativeRuntime.stopped(null, mapOf("state" to "stopped", "session" to "A"))
        NativeRuntime.state = mapOf("state" to "recording", "session" to "B")
        shadowOf(Looper.getMainLooper()).idle()

        assertEquals(listOf("A"), sessions)
    }

    @Test fun completedSessionCanBeConfirmedWhileAnotherCaptureRemainsActive() {
        NativeRuntime.active = true
        NativeRuntime.activeSession = "B"
        NativeRuntime.stopRequested = false

        assertEquals(true, NativeRuntime.shouldConfirmStoredSession("A"))
        assertEquals(false, NativeRuntime.shouldConfirmStoredSession("B"))
        assertEquals(false, NativeRuntime.stopRequested)
        NativeRuntime.active = false
        NativeRuntime.activeSession = null
    }

    @Test fun stopInterruptsAReadWaitingForTheFirstSample() {
        NativeRuntime.active = true
        NativeRuntime.activeSession = "A"
        NativeRuntime.stopRequested = false
        var interruptions = 0
        NativeRuntime.cancelBlockedRead = { interruptions++ }

        NativeRuntime.requestStop("A") { _, _ -> }

        assertEquals(1, interruptions)
        assertEquals(true, NativeRuntime.stopRequested)
        NativeRuntime.cancelBlockedRead = null
        NativeRuntime.stopReplies.clear()
        NativeRuntime.active = false
        NativeRuntime.activeSession = null
    }

}
