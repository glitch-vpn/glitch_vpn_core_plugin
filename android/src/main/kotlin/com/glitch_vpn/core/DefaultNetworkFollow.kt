package com.glitch_vpn.core

/**
 * The default network a session follows, and when a change of it resets the
 * engine's connections.
 *
 * The first network is the one the session opened on: it becomes current and
 * does not reset. A different network resets once, [debounceMs] after the
 * latest such change, so several changes inside that window are one reset.
 * Losing the network resets nothing; the reset waits until a network is back.
 * A repeat of the current network does not reset. [stop] cancels a pending
 * reset, and later reports are ignored. [engineReplaced] and [stop] cancel a
 * pending reset and report that network to [onChange] (the change is logged
 * and not reset). A reset dropped for a newer network, or because the network
 * was lost, is not reported to [onChange]. [trace] hears a reset that is
 * waiting and one that was dropped; [reset] is called with the network it is
 * for.
 */
internal class DefaultNetworkFollow<T : Any>(
    private val debounceMs: Long = 1_000L,
    private val schedule: (delayMs: Long, action: () -> Unit) -> () -> Unit,
    private val reset: (network: T) -> Unit,
    private val trace: (notice: UnderlyingNotice, network: T) -> Unit = { _, _ -> },
    private val onChange: (network: T) -> Unit = { _ -> },
) {
    private var current: T? = null
    private var seen = false
    private var stopped = false
    private var cancelPending: (() -> Unit)? = null
    private var pending: T? = null

    fun onDefault(network: T): UnderlyingNetworks {
        if (stopped) return UnderlyingNetworks.Keep
        if (!seen) {
            seen = true
            current = network
            return UnderlyingNetworks.Set
        }
        if (network == current) return UnderlyingNetworks.Keep
        current = network
        armReset(network)
        return UnderlyingNetworks.Set
    }

    /**
     * [network] is no longer the default. A loss of an earlier network, after
     * a newer one is already current, changes nothing.
     */
    fun onLost(network: T): UnderlyingNetworks {
        if (stopped || network != current) return UnderlyingNetworks.Keep
        current = null
        cancelReset()
        return UnderlyingNetworks.Clear
    }

    /**
     * A new engine took over the session and dials on the current network,
     * so a reset armed for the one before it is dropped.
     */
    fun engineReplaced() = cancelReset(reportChange = true)

    fun stop() {
        stopped = true
        cancelReset(reportChange = true)
    }

    private fun armReset(network: T) {
        cancelReset()
        pending = network
        trace(UnderlyingNotice.Deferred, network)
        cancelPending = schedule(debounceMs) {
            cancelPending = null
            pending = null
            if (!stopped && current == network) reset(network)
        }
    }

    private fun cancelReset(reportChange: Boolean = false) {
        val cancel = cancelPending
        val armed = pending
        cancelPending = null
        pending = null
        if (cancel == null) return
        cancel()
        if (reportChange && armed != null) onChange(armed)
        if (armed != null) trace(UnderlyingNotice.Cancelled, armed)
    }
}

/** What the tunnel's underlying networks should become after a report. */
internal enum class UnderlyingNetworks {
    /** Use the network just reported. */
    Set,

    /** No default network remains. */
    Clear,

    /** Leave them as they are. */
    Keep,
}
