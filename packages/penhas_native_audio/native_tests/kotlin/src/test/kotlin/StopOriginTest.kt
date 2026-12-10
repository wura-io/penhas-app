import br.com.penhas.evidence.core.stopSourceOnServiceDestruction
import org.junit.Assert.assertEquals
import org.junit.Test

class StopOriginTest {
    @Test fun serviceDestructionIsNotAnExplicitUserStop() {
        assertEquals("native_observation", stopSourceOnServiceDestruction(false, "user"))
        assertEquals("user", stopSourceOnServiceDestruction(true, "user"))
        assertEquals("native_observation", stopSourceOnServiceDestruction(true, "native_observation"))
    }
}
