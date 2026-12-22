package com.glitch_vpn.core

import java.io.Closeable
import java.util.concurrent.ConcurrentHashMap
import kotlin.concurrent.thread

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
 * [hold] closes the previous descriptor once a fresh interface is established.
 * [engineStarted] closes it when a proxy takes over from a tunnel.
 * [release] closes it at the session's end.
 */
internal class ServiceSession<Descriptor : Closeable>(private val onCloseFailed: (Throwable) -> Unit = {}) {
    @Volatile var kind: SessionKind? = null
        private set
    @Volatile private var descriptor: Descriptor? = null
    @Volatile private var builtFrom: TunnelInterface? = null

    /** The engine is stopping for a session that takes this one's place. */
    @Volatile var replacing = false
        private set

    val replacingTunnel: Boolean get() = replacing && kind == SessionKind.Tunnel

    var notificationSwapRevision = 0L
        private set

    fun confirmNotificationSwitch(revision: Long?): Boolean {
        if (revision == null || revision <= notificationSwapRevision) return false
        notificationSwapRevision = revision
        return true
    }

    val held: Boolean get() = kind != null

    val hasInterface: Boolean get() = descriptor != null

    fun beginReplace() {
        replacing = true
    }

    fun standsFor(wanted: TunnelInterface): Boolean =
        !replacing && kind == SessionKind.Tunnel && descriptor != null && builtFrom == wanted

    fun prepareTunnel(wanted: TunnelInterface, engineEnded: Boolean, establish: () -> Descriptor?): Descriptor? {
        check(!hasReassignedAppUids(wanted)) { "App UIDs changed while the VPN interface was held" }
        val standing = descriptor
        if (standing != null) {
            check(engineEnded) { "The previous engine has not released the TUN" }
            if (replacing && builtFrom == wanted) return standing
        }
        return establish()
    }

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
            closeInterface()
            descriptor = opened
            this.builtFrom = builtFrom
        }
        this.kind = kind
        replacing = false
        notificationSwapRevision = 0L
    }

    /** True when this let go of the interface of the tunnel a proxy replaced. */
    fun engineStarted(): Boolean {
        if (kind != SessionKind.Proxy || descriptor == null) return false
        closeInterface()
        return true
    }

    fun release() {
        closeInterface()
        kind = null
        replacing = false
    }

    private fun closeInterface() {
        val closing = descriptor ?: return
        descriptor = null
        builtFrom = null
        try { closing.close() } catch (t: Throwable) { onCloseFailed(t) }
    }

    fun shouldHandleRevoke() = kind != SessionKind.Proxy

    /**
     * The core runs nothing for the session: [traffic] is empty, which it is
     * not while a start is in flight. A session whose isolate went between
     * opening it and starting the engine is one nobody else lets go.
     */
    fun shouldFinalize(
        traffic: String?,
        wasConnected: Boolean,
        hasDartOwner: Boolean,
        startAgeMs: Long,
    ): Boolean =
        held && traffic == "" &&
            (kind == SessionKind.Proxy && wasConnected || !hasDartOwner && startAgeMs >= 60_000)
}

// More than one request may be armed while the core is choosing its latest request.
internal class SessionGuards(
    // Reading the apps takes seconds while the package manager is busy.
    private val read: (() -> Unit) -> Unit = { thread(name = "GlitchVpnSessionGuard", block = it) },
) {
    private class Guard(val generation: Long, val matches: () -> Boolean)
    private val guards = ConcurrentHashMap<String, Guard>()

    /**
     * Runs [matches] once, off the calling thread, and gives [answer] where
     * [post] runs it: true when it held and the guard still stands. The guard is
     * in place before the read, so a [clear] at any time until then refuses it.
     * One that is refused, or whose asker is no longer [awaited], is not kept.
     */
    fun arm(
        swapId: String,
        generation: Long,
        post: (() -> Unit) -> Unit,
        awaited: () -> Boolean,
        answer: (Boolean) -> Unit,
        matches: () -> Boolean,
    ) {
        val guard = Guard(generation, matches)
        if (guards.putIfAbsent(swapId, guard) != null) return answer(false)
        read {
            val held = holds(swapId, guard)
            post {
                val armed = held && awaited() && guards[swapId] === guard
                if (!armed) guards.remove(swapId, guard)
                answer(armed)
            }
        }
    }

    fun confirm(swapId: String): Boolean {
        val guard = guards[swapId] ?: return false
        return holds(swapId, guard)
    }

    private fun holds(swapId: String, guard: Guard): Boolean =
        try {
            guard.matches() && guards[swapId] === guard
        } catch (_: RuntimeException) {
            false
        } catch (_: LinkageError) {
            false
        }

    fun drop(swapId: String) {
        guards.remove(swapId)
    }

    fun finish(swapId: String, sessions: SessionGeneration, post: (() -> Unit) -> Unit, finalize: () -> Unit) {
        val guard = guards.remove(swapId) ?: return
        post {
            if (sessions.isCurrent(guard.generation)) finalize()
        }
    }

    fun clear() = guards.clear()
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
