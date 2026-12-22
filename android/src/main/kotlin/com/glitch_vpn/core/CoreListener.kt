package com.glitch_vpn.core

import android.util.Log

/** The claim of a disconnect's handler and of a cancelled start's. */
internal const val HANDLER_CLAIM = -1

/**
 * An engine's claim to the core's events: the interface shown last, then the
 * handler of the start in progress, then any other. [shownAt] numbers the
 * times an engine showed an activity, 0 for one that never did.
 */
internal fun coreClaim(shownAt: Int, systemStart: Boolean): Int = when {
    shownAt > 0 -> shownAt
    systemStart -> 0
    else -> HANDLER_CLAIM
}

/**
 * Which engine's isolate hears the core, which reports to one port per process.
 *
 * An isolate [offer]s its port, and [send] points the core at the port of the
 * strongest claim, the last to come among equals, or at 0 for none.
 *
 * Main thread only.
 */
internal class CoreListener<E : Any>(
    private val claim: (E) -> Int,
    private val send: (port: Long) -> Unit,
) {
    private val ports = LinkedHashMap<E, Long>()
    private var listener: E? = null
    private var refused = false

    /** Those with a port, whether or not they hear the core. */
    val engines: List<E> get() = ports.keys.toList()

    fun hears(engine: E): Boolean = listener === engine

    /** [port] is the engine's first, a new one after a hot restart, or the same again for a replay. */
    fun offer(engine: E, port: Long) {
        ports[engine] = port
        if (listener === engine) listener = null
        choose()
    }

    /** [engine] is being destroyed. */
    fun gone(engine: E) {
        ports -= engine
        choose()
    }

    /** Also for a claim that has changed. */
    fun choose() {
        val next = ports.keys.reduceOrNull { best, other -> if (claim(other) >= claim(best)) other else best }
        if (next === listener) return
        try {
            send(next?.let(ports::get) ?: 0L)
        } catch (e: LinkageError) {
            // A core without the call goes on with the port it has.
            if (!refused) Log.e("CoreListener", "The core takes no port: ${e.message}")
            refused = true
            return
        }
        listener = next
    }
}
