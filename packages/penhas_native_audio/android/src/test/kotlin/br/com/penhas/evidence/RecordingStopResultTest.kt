package br.com.penhas.evidence

import android.os.Looper
import androidx.test.core.app.ApplicationProvider
import br.com.penhas.evidence.core.CaptureSession
import br.com.penhas.evidence.core.EvidenceStore
import br.com.penhas.evidence.core.SignedJournal
import java.io.File
import java.security.KeyPairGenerator
import java.security.Signature
import java.security.interfaces.ECPublicKey
import java.security.spec.ECGenParameterSpec
import java.util.UUID
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [28])
class RecordingStopResultTest {
    @Test fun transitionCleanupFailureRejectsStopEvenWhenStateWasPersisted() {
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
        var failCleanup = false
        val store = EvidenceStore(root,
            beforeWrite = { if (failCleanup && it == "transition_cleanup") error("transition cleanup failed") },
            signedJournal = { _, _ -> journal })
        val capture = CaptureSession(store, "owner", session, 8000, 5, 30)
        failCleanup = true

        assertThrows(IllegalStateException::class.java) { capture.stop() }
        val persisted = store.session(session, "owner").channelState()
        assertEquals("stopped", persisted["state"])
        val error = terminalStopError(persisted + ("message" to "transition cleanup failed"))
        val replies = mutableListOf<String?>()
        NativeRuntime.stopReplies.add { replies.add(it) }
        NativeRuntime.stopped(error)
        shadowOf(Looper.getMainLooper()).idle()

        assertEquals(listOf("transition cleanup failed"), replies)
        assertEquals(0, NativeRuntime.stopReplies.size)
    }

    @Test fun onlyConfirmedStoppedStateSucceeds() {
        assertNull(terminalStopError(mapOf("state" to "stopped", "session" to "current")))
        assertEquals("Recording finalization not confirmed",
            terminalStopError(mapOf("state" to "recording")))
    }

    @Test fun terminalReplyCannotCompleteTheNextRecording() {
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
