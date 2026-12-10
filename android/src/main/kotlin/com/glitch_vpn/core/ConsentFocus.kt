package com.glitch_vpn.core

/**
 * Whether the activity window lost focus while one consent was up.
 *
 * Fed by the decor view's OnWindowFocusChangeListener for that consent.
 * A later consent has its own instance, so one dialog's loss does not
 * mark the next. Gaining focus again leaves the loss in place: the dialog
 * did take the window.
 */
internal class ConsentFocus {
    var lostFocus: Boolean = false
        private set

    fun onWindowFocusChanged(hasFocus: Boolean) {
        if (!hasFocus) lostFocus = true
    }
}

internal fun consentTimingMessage(elapsedMs: Long, resultCode: Int, lostFocus: Boolean): String =
    "consent elapsedMs=$elapsedMs resultCode=$resultCode lostFocus=$lostFocus"
