package com.glitch_vpn.core

/**
 * Tells which tunnel session a delayed callback was posted for. A callback
 * captures [current] when it is posted and acts only while [isCurrent] holds,
 * so a session's timers die with it.
 *
 * [current] is safe to read on the binder thread that delivers onRevoke.
 * That call captures the session before posting: the post runs later, and
 * a new tunnel may have started.
 */
internal class SessionGeneration {
    // onRevoke reads this on a binder thread, while begin and end run on main.
    private val lock = Any()
    private var generation = 0L

    val current: Long
        get() = synchronized(lock) { generation }

    /** A new session starts: every earlier callback is now stale. */
    fun begin(): Long = synchronized(lock) {
        generation += 1
        generation
    }

    /** The session ended: every callback posted for it is stale. */
    fun end() {
        synchronized(lock) { generation += 1 }
    }

    fun isCurrent(session: Long): Boolean = synchronized(lock) { session == generation }
}
