package com.glitch_vpn.core

/**
 * The revoke watch belongs to the session it was started for.
 *
 * A revoke of another session replaces the watch, so a tunnel that starts
 * while the previous watch is still waiting is still reported when Android
 * revokes it. Finalizing a session or starting a new one cancels a watch
 * that belongs to some other session. A watch that settles clears the slot
 * only when it is still the one stored.
 */
internal class SessionRevokeWatch {
    private var session = Long.MIN_VALUE
    private var watch: RevokeWatch? = null

    fun start(session: Long, create: () -> RevokeWatch): RevokeWatch? {
        if (watch != null && this.session == session) return null
        val previous = watch
        watch = null
        previous?.stop()
        val created = create()
        this.session = session
        watch = created
        return created
    }

    fun cancelUnless(session: Long) {
        val current = watch ?: return
        if (this.session == session) return
        watch = null
        current.stop()
    }

    fun stop() {
        val current = watch ?: return
        watch = null
        current.stop()
    }

    fun finished(watch: RevokeWatch) {
        if (this.watch !== watch) return
        this.watch = null
    }
}
