package com.glitch_vpn.core

import android.app.Activity

internal object ConsentClose {
    // On a Redmi (MIUI, Android 13) an always-on close returned in 82, 86 and 99 ms, and the fastest Cancel, once the dialog had focus, in 720 to 921 ms; the dialog takes about 600 ms to draw, and 1000 ms reported those Cancels as closed at once.
    const val CLOSED_AT_ONCE_MS = 500L

    const val GRANTED = "granted"
    const val REFUSED = "refused"
    const val CLOSED_AT_ONCE = "closedAtOnce"

    fun classify(resultCode: Int, elapsedMs: Long): String = when {
        resultCode == Activity.RESULT_OK -> GRANTED
        resultCode == Activity.RESULT_CANCELED && elapsedMs <= CLOSED_AT_ONCE_MS -> CLOSED_AT_ONCE
        else -> REFUSED
    }
}
