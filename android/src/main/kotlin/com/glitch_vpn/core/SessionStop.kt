package com.glitch_vpn.core

/**
 * The session a revoke may stop.
 *
 * A revoke is claimed for the session that was current when Android called
 * onRevoke, taken on that binder thread before the main-thread post. The
 * watch notifies only while that session is still current, so a tunnel that
 * starts in between is left alone.
 */
internal class SessionStop(private val sessions: SessionGeneration) {
    fun claim(session: Long, source: String): String? {
        if (!sessions.isCurrent(session)) return null
        return source
    }
}
