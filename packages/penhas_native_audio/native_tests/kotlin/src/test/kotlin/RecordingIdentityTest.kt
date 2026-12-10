import br.com.penhas.evidence.core.sameRecordingSession
import br.com.penhas.evidence.core.recordingFailureEvent
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.UUID

class RecordingIdentityTest {
    @Test fun alternateUuidCaseStillMatchesTheActiveRecorder() {
        val session = UUID.randomUUID().toString()
        assertTrue(sameRecordingSession(session.uppercase(), session))
        assertFalse(sameRecordingSession(UUID.randomUUID().toString(), session))
        assertFalse(sameRecordingSession(session, null))
    }

    @Test fun failureCarriesTheAttemptedSessionBeforeRuntimeClearsIt() {
        val session = UUID.randomUUID().toString()
        val event = recordingFailureEvent(session, "Microphone unavailable")
        assertEquals(session, event["session"])
        assertEquals("failed", event["state"])
    }
}
