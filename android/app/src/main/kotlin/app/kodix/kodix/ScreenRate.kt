package app.kodix.kodix

import android.app.Activity
import android.app.UiModeManager
import android.content.Context
import android.content.res.Configuration
import kotlin.math.abs
import kotlin.math.roundToInt

internal data class ScreenMode(val id: Int, val width: Int, val height: Int, val rate: Float)

/**
 * The mode that shows every film frame equally long: a rate that is a whole multiple of [film].
 * Never changes the resolution. Null when nothing fits or the screen is right already.
 */
internal fun modeFor(film: Double, now: ScreenMode, all: List<ScreenMode>): ScreenMode? {
    fun error(m: ScreenMode): Double {
        val times = (m.rate / film).roundToInt()
        return if (times < 1) 1.0 else abs(m.rate / (film * times) - 1)
    }
    val fitting = all.filter { it.width == now.width && it.height == now.height && error(it) < 0.002 }
    // 23.976 and 24 differ by 0.1 %: the exact one wins, then the higher rate for smooth menus.
    val best = fitting.sortedWith(compareBy<ScreenMode> { (error(it) * 5000).roundToInt() }.thenByDescending { it.rate }).firstOrNull()
    return best?.takeIf { it.id != now.id && error(now) > error(it) + 0.0002 }
}

@Suppress("DEPRECATION")
internal class ScreenRate(private val activity: Activity) {
    /** True when a TV switches, which blanks the picture for a moment. */
    fun match(film: Double): Boolean {
        val display = activity.windowManager.defaultDisplay
        fun of(m: android.view.Display.Mode) = ScreenMode(m.modeId, m.physicalWidth, m.physicalHeight, m.refreshRate)
        val mode = modeFor(film, of(display.mode), display.supportedModes.map(::of)) ?: return false
        ask(mode.id)
        val ui = activity.getSystemService(Context.UI_MODE_SERVICE) as UiModeManager
        return ui.currentModeType == Configuration.UI_MODE_TYPE_TELEVISION
    }

    fun release() = ask(0)

    private fun ask(id: Int) {
        val window = activity.window
        if (window.attributes.preferredDisplayModeId == id) return
        window.attributes = window.attributes.apply { preferredDisplayModeId = id }
    }
}
