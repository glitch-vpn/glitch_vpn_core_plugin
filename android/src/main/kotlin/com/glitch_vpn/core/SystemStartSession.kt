package com.glitch_vpn.core

/**
 * One system start before a session is held, and a later start that arrives
 * during it.
 *
 * Always-on and a sticky restart outrank boot and a package replace. A
 * higher start raises the reason [readReason] returns. A decline that
 * answers a reason raised after that read does not stop: the caller runs
 * the handler again and the next read returns the raised reason. After
 * [connectBegan], a decline leaves that connect running.
 */
internal class SystemStartSession {
    private val lock = Any()
    private var active: String? = null
    private var generation = 0
    private var readGeneration = 0
    private var connecting = false

    fun onStart(incoming: String, sessionHeld: Boolean): SystemStartArrival = synchronized(lock) {
        if (sessionHeld) return@synchronized SystemStartArrival.KeepSession
        val current = active
        if (current == null) {
            active = incoming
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

    fun readReason(): String? = synchronized(lock) {
        readGeneration = generation
        active
    }

    fun connectBegan() = synchronized(lock) { connecting = true }

    fun connectEnded() = synchronized(lock) { connecting = false }

    fun allowsConnect(kind: SessionKind): Boolean = synchronized(lock) {
        kind == SessionKind.Tunnel || active != SystemStarts.REASON_ALWAYS_ON
    }

    fun onDecline(sessionHeld: Boolean): SystemStartDecline = synchronized(lock) {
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
        generation = 0
        readGeneration = 0
        connecting = false
    }

    private fun rank(reason: String): Int = when (reason) {
        SystemStarts.REASON_ALWAYS_ON, SystemStarts.REASON_RESTART -> 1
        else -> 0
    }
}

internal enum class SystemStartArrival { Begin, Raised, Absorbed, KeepSession }

internal enum class SystemStartDecline { Stop, RunAgain, KeepConnect }
