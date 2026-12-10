package com.glitch_vpn.core

/**
 * One disconnect handler call per tunnel session.
 *
 * A revoke is claimed for the session that was current when Android called
 * onRevoke, taken on that binder thread before the main-thread post. The
 * watch notifies only while that session is still current, so a tunnel that
 * starts in between is left alone. A later revoke or notification Disconnect
 * of a session already asked to stop does not call the handler; the first
 * source stands.
 */
internal class SessionStop(private val sessions: SessionGeneration) {
    private var claimedSession = Long.MIN_VALUE

    fun claim(session: Long, source: String): String? {
        if (!sessions.isCurrent(session)) return null
        if (claimedSession == session) return null
        claimedSession = session
        return source
    }
}
