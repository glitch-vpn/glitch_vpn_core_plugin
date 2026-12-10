package com.glitch_vpn.core

import android.app.Activity

internal object ConsentClose {
    // A person cannot read the dialog and cancel it that fast; the dialog's own finish takes a few hundred milliseconds on a slow device.
    const val CLOSED_AT_ONCE_MS = 1000L

    const val GRANTED = "granted"
    const val REFUSED = "refused"
    const val CLOSED_AT_ONCE = "closedAtOnce"

    fun classify(resultCode: Int, elapsedMs: Long): String = when {
        resultCode == Activity.RESULT_OK -> GRANTED
        resultCode == Activity.RESULT_CANCELED && elapsedMs <= CLOSED_AT_ONCE_MS -> CLOSED_AT_ONCE
        else -> REFUSED
    }
}
