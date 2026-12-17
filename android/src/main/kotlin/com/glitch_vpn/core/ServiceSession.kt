package com.glitch_vpn.core

internal enum class SessionKind {
    Tunnel, Proxy;

    fun startIsReady(fd: Int?): Boolean = when (this) {
        Tunnel -> fd != null && fd > 0
        Proxy -> fd == null
    }
}

internal class ServiceSession {
    @Volatile var kind: SessionKind? = null
        private set

    val held: Boolean get() = kind != null

    fun hold(kind: SessionKind) {
        this.kind = kind
    }

    fun release() {
        kind = null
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
