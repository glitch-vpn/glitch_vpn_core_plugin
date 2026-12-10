package com.glitch_vpn.core

/**
 * One VPN consent dialog.
 *
 * The request is pending before the activity starts, so a result delivered
 * before startActivityForResult returns is kept. A throw from that start
 * clears it: otherwise every later call is refused and no dialog opens.
 * A second request while one is open does not replace it, because timing
 * the dialog from the later call makes a real cancel look closed at once.
 */
internal class ConsentRequest<T> {
    @Volatile
    var pending: T? = null
        private set

    /** False when a dialog is already open, or [start] threw. */
    fun begin(request: T, stamp: () -> Unit, start: () -> Unit): Boolean {
        if (pending != null) return false
        return launch(request, stamp, start)
    }

    /** Replaces a dialog already open. A throw from [start] still clears it. */
    fun beginReplacing(request: T, stamp: () -> Unit, start: () -> Unit): Boolean =
        launch(request, stamp, start)

    fun take(): T? {
        val current = pending
        pending = null
        return current
    }

    private fun launch(request: T, stamp: () -> Unit, start: () -> Unit): Boolean {
        pending = request
        stamp()
        return try {
            start()
            true
        } catch (_: Exception) {
            pending = null
            false
        }
    }
}
