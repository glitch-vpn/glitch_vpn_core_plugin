package com.glitch_vpn.core

import java.util.concurrent.atomic.AtomicLong

internal const val SYSTEM_START_CANCELLED = "SYSTEM_START_CANCELLED"

/**
 * One system start before a session is held, and a later start that arrives
 * during it.
 *
 * Always-on outranks a quick action, which outranks a sticky restart, boot and
 * a package replace: a person's start stays theirs when Android restarts the
 * service around it. A higher start raises the reason [readReason] returns. A decline that
 * answers a reason raised after that read does not stop: the caller runs
 * the handler again and the next read returns the raised reason. After
 * [connectBegan], a decline leaves that connect running.
 */
internal class SystemStartSession {
    companion object {
        private val nextAttempt = AtomicLong()
    }

    private val lock = Any()
    private var active: String? = null
    private var activeAttempt: Long? = null
    private var generation = 0
    private var readGeneration = 0
    private var connecting = false

    fun onStart(incoming: String, sessionHeld: Boolean): SystemStartArrival = synchronized(lock) {
        if (sessionHeld) return@synchronized SystemStartArrival.KeepSession
        val current = active
        if (current == null) {
            active = incoming
            activeAttempt = nextAttempt.incrementAndGet()
            generation = 1
            readGeneration = 0
            return@synchronized SystemStartArrival.Begin
        }
        if (rank(incoming) > rank(current)) {
            active = incoming
            generation += 1
            return@synchronized SystemStartArrival.Raised
        }
        SystemStartArrival.Absorbed
    }

    val attempt: Long? get() = synchronized(lock) { activeAttempt }

    fun isCurrent(attempt: Long): Boolean = synchronized(lock) { activeAttempt == attempt }

    fun readReason(attempt: Long? = null): String? = synchronized(lock) {
        if (attempt != null && attempt != activeAttempt) return@synchronized null
        readGeneration = generation
        active
    }

    /** Unlike [readReason], says nothing about what the handler has answered. */
    fun reasonOf(attempt: Long): String? = synchronized(lock) { active.takeIf { attempt == activeAttempt } }

    fun cancelPending(sessionHeld: Boolean): Long? = synchronized(lock) {
        if (sessionHeld) return@synchronized null
        val cancelled = activeAttempt ?: return@synchronized null
        clear()
        cancelled
    }

    fun connectBegan() = synchronized(lock) { connecting = true }

    fun connectEnded() = synchronized(lock) { connecting = false }

    /**
     * Whether a session of [kind] may start: always-on takes a tunnel only.
     * [alwaysOn] is Android's own answer, null with no tunnel up and below
     * Android 10. The start's reason then stands in, except over a [held]
     * proxy, which Android or that reason has let start.
     */
    fun allowsConnect(kind: SessionKind, held: SessionKind?, alwaysOn: Boolean?): Boolean = synchronized(lock) {
        kind == SessionKind.Tunnel ||
            !(alwaysOn ?: (held != SessionKind.Proxy && active == SystemStarts.REASON_ALWAYS_ON))
    }

    /** [declined] is the attempt the decline names. */
    fun onDecline(sessionHeld: Boolean, declined: Long? = attempt): SystemStartDecline = synchronized(lock) {
        if (declined == null || declined != activeAttempt) return@synchronized SystemStartDecline.StopIfIdle
        if (sessionHeld) return@synchronized SystemStartDecline.KeepConnect
        val raisedSinceRead = readGeneration != 0 && generation != readGeneration
        if (raisedSinceRead && !connecting) {
            // Consumed, so a second decline without a newer raise stops.
            readGeneration = generation
            return@synchronized SystemStartDecline.RunAgain
        }
        if (connecting) return@synchronized SystemStartDecline.KeepConnect
        clear()
        SystemStartDecline.Stop
    }

    fun finished() = synchronized(lock) { clear() }

    private fun clear() {
        active = null
        activeAttempt = null
        generation = 0
        readGeneration = 0
        connecting = false
    }

    private fun rank(reason: String): Int = when (reason) {
        SystemStarts.REASON_ALWAYS_ON -> 2
        SystemStarts.REASON_QUICK_ACTION -> 1
        else -> 0
    }
}

internal enum class SystemStartArrival { Begin, Raised, Absorbed, KeepSession }

/** [StopIfIdle] answers a decline of a start already over: it may have woken a service with nothing to do. */
internal enum class SystemStartDecline { Stop, RunAgain, KeepConnect, StopIfIdle }
