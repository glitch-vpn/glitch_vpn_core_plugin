package com.glitch_vpn.core

/** The isolate whose disconnect handler hears a Disconnect. */
internal enum class DisconnectListener { Interface, SystemStart, Headless }

/** With neither the interface nor the isolate of a system start up, the stored handler gets one of its own. */
internal fun disconnectListener(uiAttached: Boolean, systemStartEngine: Boolean): DisconnectListener = when {
    uiAttached -> DisconnectListener.Interface
    systemStartEngine -> DisconnectListener.SystemStart
    else -> DisconnectListener.Headless
}

/**
 * One headless disconnect request at a time.
 *
 * [begin] is null while a request is open. [finished] ends that request and
 * leaves its engine up, so the next one is not skipped and the handler can
 * still be running. [done] and [backstop] are what drop an engine. A later
 * request gets its own id; an older engine stays until its own [done] or
 * [backstop].
 */
internal class HeadlessDisconnect {
    private var openId: Int? = null
    private val alive = HashSet<Int>()
    private var nextId = 0

    fun begin(): Int? {
        if (openId != null) return null
        return adopt().also { openId = it }
    }

    /** An engine that is up already runs the handler. It is dropped as the others are, and opens no request. */
    fun adopt(): Int {
        val id = ++nextId
        alive.add(id)
        return id
    }

    /** Finalize and onDestroy. The engine stays. */
    fun finished() {
        openId = null
    }

    fun alive(id: Int): Boolean = alive.contains(id)

    /** The entry point reported that it has returned. */
    fun done(id: Int) {
        alive.remove(id)
        if (openId == id) openId = null
    }

    /**
     * The 30 s backstop. Drops this engine, and a request that never
     * finished does not stay open. A newer request's engine is left alone.
     */
    fun backstop(id: Int) {
        alive.remove(id)
        if (openId == id) openId = null
    }
}
