package com.glitch_vpn.core

import java.util.concurrent.atomic.AtomicLong

/**
 * Tells which session a delayed callback was posted for. A callback
 * captures [current] when it is posted and acts only while [isCurrent] holds,
 * so a session's timers die with it.
 *
 * [current] is safe to read on the binder thread that delivers onRevoke.
 * That call captures the session before posting: the post runs later, and
 * a new session may have started.
 *
 * A number is never given twice in a process, so an end sent to one instance
 * of the service names nothing in the next.
 */
internal class SessionGeneration {
    companion object {
        private val last = AtomicLong()
    }

    // onRevoke reads this on a binder thread, while begin and end run on main.
    private val lock = Any()
    private var generation = last.incrementAndGet()

    val current: Long
        get() = synchronized(lock) { generation }

    /** A new session starts: every earlier callback is now stale. */
    fun begin(): Long = synchronized(lock) {
        generation = last.incrementAndGet()
        generation
    }

    /** The session ended: every callback posted for it is stale. */
    fun end() {
        synchronized(lock) { generation = last.incrementAndGet() }
    }

    fun isCurrent(session: Long): Boolean = synchronized(lock) { session == generation }

    /** Whether an end that names [session] is this session's. One that names none is. */
    fun isEndedBy(session: Long?): Boolean = session == null || isCurrent(session)
}
