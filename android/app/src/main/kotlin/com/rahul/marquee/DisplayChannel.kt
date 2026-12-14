package com.rahul.marquee

import android.app.Activity
import android.os.Build
import android.view.Display
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import kotlin.math.abs

/**
 * `marquee/display` — the screen's refresh rate while a film plays, without a plugin.
 *
 *   modes                  -> List<Double>  the refresh rates the screen offers at its present
 *                                           resolution (empty when it cannot be asked)
 *   setRefreshRate {rate}  -> Boolean       rate: one of `modes`, asked for through the
 *                                           window's preferred display mode; null hands the
 *                                           choice back to the system. False when the screen
 *                                           has no such mode or refused.
 *
 * Which rate suits a film is decided in Dart (lib/engine/refresh_rate.dart, where it is
 * tested); this side only reports and asks. The resolution is never changed: only modes as
 * large as the present one are offered or chosen.
 */
class DisplayChannel(
    private val activity: Activity,
    messenger: BinaryMessenger,
) : MethodChannel.MethodCallHandler {

    private val channel = MethodChannel(messenger, NAME)

    init {
        channel.setMethodCallHandler(this)
    }

    fun dispose() {
        channel.setMethodCallHandler(null)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "modes" -> result.success(rates())
            "setRefreshRate" ->
                result.success(setRefreshRate(call.argument<Number>("rate")?.toDouble()))
            else -> result.notImplemented()
        }
    }

    private fun screen(): Display? =
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) activity.display else legacyScreen()
        } catch (e: RuntimeException) {
            // An activity with no screen of its own (it is closing): nothing to match.
            null
        }

    @Suppress("DEPRECATION")
    private fun legacyScreen(): Display? = activity.windowManager.defaultDisplay

    /** The modes as large as the present one: the refresh rate is all that may change. */
    private fun sameSizeModes(display: Display): List<Display.Mode> {
        val now = display.mode
        return display.supportedModes.filter {
            it.physicalWidth == now.physicalWidth && it.physicalHeight == now.physicalHeight
        }
    }

    private fun rates(): List<Double> =
        try {
            val display = screen()
            if (display == null) {
                emptyList()
            } else {
                sameSizeModes(display).map { it.refreshRate.toDouble() }
            }
        } catch (e: RuntimeException) {
            emptyList()
        }

    private fun modeIdFor(rate: Double): Int? {
        val display = screen() ?: return null
        val nearest = sameSizeModes(display).minByOrNull { abs(it.refreshRate.toDouble() - rate) }
            ?: return null
        val miss = abs(nearest.refreshRate.toDouble() - rate)
        return if (miss <= NEAR_ENOUGH) nearest.modeId else null
    }

    private fun setRefreshRate(rate: Double?): Boolean =
        try {
            // Mode id 0 is "no preference": the system picks, as it does for every other app.
            val id = if (rate == null) 0 else modeIdFor(rate)
            if (id == null) {
                false
            } else {
                val window = activity.window
                val attributes = window.attributes
                if (attributes.preferredDisplayModeId != id) {
                    attributes.preferredDisplayModeId = id
                    window.attributes = attributes
                }
                true
            }
        } catch (e: RuntimeException) {
            // Some screens refuse; the film plays at the rate it had.
            false
        }

    private companion object {
        const val NAME = "marquee/display"

        // Dart sends back a rate this side reported, so it matches almost exactly; the slack
        // only covers a screen whose list changed in between (a cable plugged in).
        const val NEAR_ENOUGH = 0.5
    }
}
