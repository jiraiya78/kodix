package app.kodix.kodix

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class ScreenRateTest {
    private fun modes(vararg rates: Float) = rates.mapIndexed { i, r -> ScreenMode(i + 1, 3840, 2160, r) }

    @Test
    fun picksTheRateOfTheFilm() {
        val tv = modes(60f, 59.94f, 50f, 30f, 29.97f, 25f, 24f, 23.976f)
        fun rate(film: Double, now: Int = 0) = modeFor(film, tv[now], tv)?.rate
        assertEquals(23.976f, rate(23.976)!!, 0f)
        assertEquals(24f, rate(24.0)!!, 0f)
        assertEquals(50f, rate(25.0)!!, 0f)
        assertEquals(59.94f, rate(29.97)!!, 0f)
        assertNull("already right", rate(30.0))
        assertNull("already right", rate(23.976, 7))
    }

    @Test
    fun leavesOtherScreensAlone() {
        val plain = modes(60f)
        assertNull(modeFor(23.976, plain[0], plain))
        val phone = modes(60f, 120f)
        assertEquals(120f, modeFor(23.976, phone[0], phone)!!.rate, 0f)
        val small = phone + ScreenMode(9, 1920, 1080, 24f)
        assertEquals("never another resolution", 120f, modeFor(24.0, small[0], small)!!.rate, 0f)
    }
}
