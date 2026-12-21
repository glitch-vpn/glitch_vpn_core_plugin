package com.glitch_vpn.core

import java.io.Closeable

internal enum class SessionKind {
    Tunnel, Proxy;

    fun startIsReady(fd: Int?): Boolean = when (this) {
        Tunnel -> fd != null && fd > 0
        Proxy -> fd == null
    }
}

/**
 * What the service holds for its session: the kind, and the TUN descriptor,
 * which nothing else closes. The engine works on a copy of its own.
 *
 * The descriptor closes in three places only. [hold] closes it once another
 * interface stands in its place. [engineStarted] closes the one a proxy took
 * over from a tunnel. [release] closes it at the session's end. The whole
 * order of a replace is in the wiki, Getting Started, *Replacing a session*.
 */
internal class ServiceSession<Descriptor : Closeable>(private val onCloseFailed: (Throwable) -> Unit = {}) {
    @Volatile var kind: SessionKind? = null
        private set
    @Volatile private var descriptor: Descriptor? = null
    @Volatile private var builtFrom: TunnelInterface? = null

    /** The engine is stopping for a session that takes this one's place. */
    var replacing = false
        private set

    val held: Boolean get() = kind != null

    val hasInterface: Boolean get() = descriptor != null

    fun beginReplace() {
        replacing = true
    }

    /**
     * The held descriptor when it serves the session that replaces this one,
     * which needs [wanted]; null when that session needs an interface of its
     * own. An engine that has not [engineEnded] still reads the held one and
     * would take the new engine's packets.
     */
    fun descriptorFor(wanted: TunnelInterface, engineEnded: Boolean): Descriptor? =
        descriptor.takeIf { replacing && engineEnded && builtFrom == wanted }

    /**
     * The held interface was built from [wanted]. A change under that tunnel
     * does not stop the engine, so this does not ask for a replace or an end.
     */
    fun standsFor(wanted: TunnelInterface): Boolean =
        descriptor != null && builtFrom == wanted

    // Android can keep the old UID ranges when the package list in its handover is unchanged.
    fun hasReassignedAppUids(wanted: TunnelInterface): Boolean {
        val previous = builtFrom?.apps ?: return false
        val next = wanted.apps
        return previous.onlyListed == next.onlyListed &&
            previous.uids.keys == next.uids.keys && previous.uids != next.uids
    }

    /** Android has taken the VPN from this app: the held interface carries nothing more. */
    fun interfaceRevoked() {
        builtFrom = null
    }

    /**
     * [opened] is the interface the session runs on, built from [builtFrom]:
     * the one `establish()` has just put up or the held one; null for a proxy.
     */
    fun hold(kind: SessionKind, opened: Descriptor? = null, builtFrom: TunnelInterface? = null) {
        if (opened != null && opened !== descriptor) {
            closeDescriptor()
            descriptor = opened
            this.builtFrom = builtFrom
        }
        this.kind = kind
        replacing = false
    }

    /** True when this let go of the interface of the tunnel a proxy replaced. */
    fun engineStarted(): Boolean {
        if (kind != SessionKind.Proxy || descriptor == null) return false
        closeDescriptor()
        return true
    }

    fun release() {
        closeDescriptor()
        kind = null
        replacing = false
    }

    private fun closeDescriptor() {
        val closing = descriptor ?: return
        descriptor = null
        builtFrom = null
        try { closing.close() } catch (t: Throwable) { onCloseFailed(t) }
    }

    fun shouldHandleRevoke() = kind != SessionKind.Proxy

    // The traffic read still runs after the Activity's Dart isolate goes away.
    fun shouldFinalizeProxy(
        traffic: String?,
        wasConnected: Boolean,
        hasDartOwner: Boolean,
        startAgeMs: Long,
    ): Boolean =
        kind == SessionKind.Proxy && traffic == "" &&
            (wasConnected || (!hasDartOwner && startAgeMs >= 60_000))
}

internal enum class NetworkFollowRegistration {
    Unavailable, Default, DefaultOnHandler, RequestNonVpn, BestNonVpn,
}

internal fun networkFollowRegistration(kind: SessionKind, sdk: Int): NetworkFollowRegistration = when {
    sdk < 24 -> NetworkFollowRegistration.Unavailable
    sdk < 26 -> NetworkFollowRegistration.Default
    kind == SessionKind.Proxy || sdk < 28 -> NetworkFollowRegistration.DefaultOnHandler
    sdk < 31 -> NetworkFollowRegistration.RequestNonVpn
    else -> NetworkFollowRegistration.BestNonVpn
}
