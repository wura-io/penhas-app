package br.com.penhas.evidence

import android.media.AudioRecord
import android.os.Looper
import androidx.test.core.app.ApplicationProvider
import br.com.penhas.evidence.core.CaptureSession
import br.com.penhas.evidence.core.EvidenceStore
import br.com.penhas.evidence.core.SignedJournal
import br.com.penhas.evidence.core.appendCompletedRead
import java.io.File
import java.security.KeyPairGenerator
import java.security.Signature
import java.security.interfaces.ECPublicKey
import java.security.spec.ECGenParameterSpec
import java.util.UUID
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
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
        NativeRuntime.stopReplies.add { replyError, _ -> replies.add(replyError) }
        NativeRuntime.stopped(error)
        shadowOf(Looper.getMainLooper()).idle()

        assertEquals(listOf("Cannot persist final chunk"), replies)
        assertEquals(0, NativeRuntime.stopReplies.size)
    }

    private fun capture(beforeWrite: (String) -> Unit = {}): Pair<EvidenceStore, CaptureSession> {
        val context = ApplicationProvider.getApplicationContext<android.content.Context>()
        val root = File(context.cacheDir, "recording-stop-${UUID.randomUUID()}")
        val session = UUID.randomUUID().toString()
        val pair = KeyPairGenerator.getInstance("EC").apply {
            initialize(ECGenParameterSpec("secp256r1"))
        }.generateKeyPair()
        fun coordinate(n: java.math.BigInteger) = n.toByteArray().let {
            if (it.size >= 32) it.takeLast(32).toByteArray() else ByteArray(32 - it.size) + it
        }
        val point = (pair.public as ECPublicKey).w
        val public = byteArrayOf(4) + coordinate(point.affineX) + coordinate(point.affineY)
        val journal = SignedJournal(File(root, "signed/${"a".repeat(64)}/$session"), public, "owner", sign = {
            Signature.getInstance("SHA256withECDSA").run {
                initSign(pair.private); update(it); sign()
            }
        })
        val store = EvidenceStore(root, beforeWrite = beforeWrite,
            signedJournal = { _, _ -> journal })
        return store to CaptureSession(store, "owner", session, 8000, 5, 30)
    }

    @Test fun stoppingBeforeTheFirstSampleCannotConfirmAnEmptyRecording() {
        val (_, recording) = capture()

        recording.stop()

        assertEquals("failed", recording.snapshot().state)
        assertEquals(0, recording.snapshot().capturedFrames)
    }

    @Test fun aPositiveReadIsPersistedEvenWhenStopIsRequested() {
        val (_, recording) = capture()

        NativeRuntime.stopRequested = true
        try {
            val read = appendCompletedRead(recording, shortArrayOf(120), 1, NativeRuntime.stopRequested, first = true)
            recording.stop()

            assertEquals(120, read.peak)
            assertFalse(read.confirmStart)
            assertEquals(1, recording.snapshot().capturedFrames)
            assertEquals("stopped", recording.snapshot().state)
        } finally {
            NativeRuntime.stopRequested = false
        }
    }

    @Test fun aUserStopBetweenStartAndStateProbeIsNotAStartFailure() {
        checkRecordingState(AudioRecord.RECORDSTATE_RECORDING - 1, stopping = true)
        checkRecordingState(AudioRecord.RECORDSTATE_RECORDING, stopping = false)
        assertThrows(IllegalStateException::class.java) {
            checkRecordingState(AudioRecord.RECORDSTATE_RECORDING - 1, stopping = false)
        }
    }

    @Test fun transitionCleanupFailureRejectsStopEvenWhenStateWasPersisted() {
        var failCleanup = false
        val (store, capture) = capture {
            if (failCleanup && it == "transition_cleanup") error("transition cleanup failed")
        }
        capture.append(ByteArray(2))
        val session = capture.snapshot().id
        failCleanup = true

        assertThrows(IllegalStateException::class.java) { capture.stop() }
        val persisted = store.session(session, "owner").channelState()
        assertEquals("stopped", persisted["state"])
        val error = terminalStopError(persisted + ("message" to "transition cleanup failed"))
        val replies = mutableListOf<String?>()
        NativeRuntime.stopReplies.add { error, _ -> replies.add(error) }

        NativeRuntime.stopped(error)
        shadowOf(Looper.getMainLooper()).idle()

        assertEquals(listOf("transition cleanup failed"), replies)
        assertThrows(IllegalStateException::class.java) {
            store.confirmedStopped(session, "owner")
        }
        assertEquals(0, NativeRuntime.stopReplies.size)
    }

    @Test fun automaticLimitCleanupFailureCannotBeConfirmedLater() {
        var failCleanup = false
        val (store, capture) = capture {
            if (failCleanup && it == "transition_cleanup") error("transition cleanup failed")
        }
        val session = capture.snapshot().id
        capture.append(byteArrayOf(1, 0))
        failCleanup = true

        assertThrows(IllegalStateException::class.java) {
            capture.append(ByteArray(8000 * 2 * 30))
        }
        assertEquals("stopped", store.session(session, "owner").state)
        assertEquals("native_observation", store.session(session, "owner").events.last().source)
        assertThrows(IllegalStateException::class.java) {
            store.inactiveSession(session, "owner")
        }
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

    @Test fun cleanupStopCannotBeRelabeledAsAnExplicitUserStop() {
        NativeRuntime.active = true
        NativeRuntime.activeSession = "A"
        NativeRuntime.stopRequested = false
        try {
            NativeRuntime.requestStop("A", source = "native_observation") { _, _ -> }
            NativeRuntime.requestStop("A") { _, _ -> }
            assertEquals("native_observation", NativeRuntime.stopSource)
        } finally {
            NativeRuntime.stopReplies.clear()
            NativeRuntime.stopRequested = false
            NativeRuntime.stopSource = "user"
            NativeRuntime.active = false
            NativeRuntime.activeSession = null
        }
    }

    @Test fun stopInterruptsAReadWaitingForTheFirstSample() {
        NativeRuntime.active = true
        NativeRuntime.activeSession = "A"
        NativeRuntime.stopRequested = false
        var interruptions = 0
        val interrupted = CountDownLatch(1)
        NativeRuntime.cancelBlockedRead = { interruptions++; interrupted.countDown() }

        NativeRuntime.requestStop("A") { _, _ -> }

        assertTrue(interrupted.await(1, TimeUnit.SECONDS))
        assertEquals(1, interruptions)
        assertEquals(true, NativeRuntime.stopRequested)
        NativeRuntime.cancelBlockedRead = null
        NativeRuntime.stopReplies.clear()
        NativeRuntime.active = false
        NativeRuntime.activeSession = null
    }

    @Test fun stoppingTheMicrophoneCannotBlockThePluginThread() {
        NativeRuntime.active = true
        NativeRuntime.activeSession = "A"
        NativeRuntime.stopRequested = false
        val entered = CountDownLatch(1)
        val release = CountDownLatch(1)
        val returned = CountDownLatch(1)
        NativeRuntime.cancelBlockedRead = {
            entered.countDown()
            release.await(2, TimeUnit.SECONDS)
        }
        val caller = Thread {
            NativeRuntime.requestStop("A") { _, _ -> }
            returned.countDown()
        }.also { it.start() }
        try {
            assertTrue(entered.await(1, TimeUnit.SECONDS))
            assertTrue(returned.await(150, TimeUnit.MILLISECONDS))
        } finally {
            release.countDown()
            caller.join(1000)
            NativeRuntime.cancelBlockedRead = null
            NativeRuntime.stopReplies.clear()
            NativeRuntime.active = false
            NativeRuntime.activeSession = null
        }
    }

}
