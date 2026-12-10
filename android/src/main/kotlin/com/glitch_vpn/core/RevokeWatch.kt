package com.glitch_vpn.core

import android.net.NetworkCapabilities

internal object DisconnectSource {
    const val NOTIFICATION = "notification"
    const val TAKEN_OVER = "takenOver"
    const val REVOKED = "revoked"

    // How long a revoke waits to see whether a VPN is the default network.
    const val WAIT_MS = 2_000L
    const val POLL_MS = 200L

    fun afterRevoke(vpnIsDefault: Boolean): String =
        if (vpnIsDefault) TAKEN_OVER else REVOKED
}

internal fun networkIsVpn(hasTransport: (Int) -> Boolean): Boolean =
    hasTransport(NetworkCapabilities.TRANSPORT_VPN)

/**
 * After onRevoke, whether another VPN is now the default network.
 *
 * A VPN on the first look can be this app's own interface, which Android
 * has revoked and may not have dropped. Taken over is a VPN that appears
 * after a look with none, or one still there when the wait ends. None by
 * then is revoked. A VPN that excludes this app is not the default network
 * here, so the wait ends revoked.
 */
internal class RevokeWatch(
    private val waitMs: Long = DisconnectSource.WAIT_MS,
    private val pollMs: Long = DisconnectSource.POLL_MS,
    private val schedule: (delayMs: Long, action: () -> Unit) -> () -> Unit,
    private val vpnIsDefault: () -> Boolean,
    private val onSource: (String) -> Unit,
) {
    private var elapsed = 0L
    private var sawClear = false
    private var cancel: (() -> Unit)? = null
    private var settled = false

    fun start() = check()

    fun stop() {
        if (settled) return
        settled = true
        cancel?.invoke()
        cancel = null
    }

    private fun check() {
        if (settled) return
        val vpn = readVpn()
        if (!vpn) sawClear = true
        // A VPN that shows up after the tunnel was already down is another app.
        if (vpn && sawClear) {
            settle(true)
            return
        }
        if (elapsed >= waitMs) {
            settle(vpn)
            return
        }
        val delay = pollMs.coerceAtMost(waitMs - elapsed)
        cancel = schedule(delay) {
            elapsed += delay
            check()
        }
    }

    private fun readVpn(): Boolean = try {
        vpnIsDefault()
    } catch (_: Throwable) {
        false
    }

    private fun settle(vpn: Boolean) {
        if (settled) return
        settled = true
        cancel?.invoke()
        cancel = null
        onSource(DisconnectSource.afterRevoke(vpn))
    }
}
