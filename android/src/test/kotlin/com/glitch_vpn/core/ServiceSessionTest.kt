package com.glitch_vpn.core

import java.io.Closeable
import java.io.IOException
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertSame
import kotlin.test.assertTrue

internal class ServiceSessionTest {
    @Test
    fun theTunnelStillReturnsAValidFdAndTheProxyReturnsNone() {
        assertTrue(SessionKind.Tunnel.startIsReady(42))
        assertFalse(SessionKind.Tunnel.startIsReady(null))
        assertFalse(SessionKind.Tunnel.startIsReady(-1))
        assertFalse(SessionKind.Tunnel.startIsReady(0))
        assertTrue(SessionKind.Proxy.startIsReady(null))
        assertFalse(SessionKind.Proxy.startIsReady(42))
    }

    @Test
    fun bothKindsHoldTheForegroundSessionUntilReleased() {
        val session = ServiceSession<Interface>()
        assertFalse(session.held)
        for (kind in SessionKind.entries) {
            session.hold(kind)
            assertTrue(session.held)
            assertEquals(kind, session.kind)
            session.release()
            assertFalse(session.held)
            assertNull(session.kind)
        }
    }

    private class Interface : Closeable {
        var closes = 0
        override fun close() { closes += 1 }
    }

    @Test
    fun aTunnelKeepsItsInterfaceUntilTheNextOneStands() {
        val session = ServiceSession<Interface>()
        val first = Interface()
        val second = Interface()
        session.hold(SessionKind.Tunnel, first)
        session.beginReplace()
        assertTrue(session.replacing)
        assertFalse(session.engineStarted())
        assertEquals(0, first.closes)

        session.hold(SessionKind.Tunnel, second)
        assertFalse(session.replacing)
        assertEquals(1, first.closes)
        assertEquals(0, second.closes)
        session.release()
        assertEquals(1, first.closes)
        assertEquals(1, second.closes)
    }

    private val built = TunnelInterface(
        addresses = listOf("10.0.0.2/32", "fdfe::2/128"),
        routes = listOf("0.0.0.0/0", "::/0"),
        dnsServers = listOf("1.1.1.1"),
        mtu = 1420,
        apps = AppRouting(onlyListed = false, mapOf("app.example.own" to 10_001)),
    )

    @Test
    fun theHeldInterfaceServesTheNextSessionBuiltFromTheSame() {
        val session = ServiceSession<Interface>()
        val tunnel = Interface()
        session.hold(SessionKind.Tunnel, tunnel, built)
        repeat(2) {
            session.beginReplace()
            val standing = session.descriptorFor(built.copy(), engineEnded = true)
            assertSame(tunnel, standing)
            session.hold(SessionKind.Tunnel, standing, built)
            assertFalse(session.replacing)
            assertEquals(0, tunnel.closes)
        }
        session.release()
        assertEquals(1, tunnel.closes)
    }

    @Test
    fun aChangeUnderTheStandingTunnelNeedsTheSameBuildIncludingAnAppsUid() {
        val session = ServiceSession<Interface>()
        val tunnel = Interface()
        session.hold(SessionKind.Tunnel, tunnel, built)
        assertTrue(session.standsFor(built.copy()))
        assertFalse(
            session.standsFor(
                built.copy(apps = built.apps.copy(uids = mapOf("app.example.own" to 10_099))),
            ),
        )
        session.release()
        assertFalse(session.standsFor(built))
    }

    @Test
    fun changedUidsForTheSamePackagesNeedTheOldInterfaceGone() {
        val session = ServiceSession<Interface>()
        val withRule = built.copy(apps = built.apps.copy(uids = built.apps.uids + ("a" to 10_002)))
        val reassigned = withRule.copy(apps = withRule.apps.copy(uids = withRule.apps.uids + ("a" to 10_099)))
        session.hold(SessionKind.Tunnel, Interface(), withRule)
        assertTrue(session.hasReassignedAppUids(reassigned))
        assertFalse(session.hasReassignedAppUids(withRule))
        assertFalse(session.hasReassignedAppUids(built))
        session.release()
        assertFalse(session.hasReassignedAppUids(reassigned))
    }

    @Test
    fun anyDifferenceInWhatItIsBuiltFromNeedsAnotherInterface() {
        val session = ServiceSession<Interface>()
        session.hold(SessionKind.Tunnel, Interface(), built)
        session.beginReplace()
        for (other in listOf(
            built.copy(addresses = listOf("10.0.0.2/32")),
            built.copy(routes = listOf("0.0.0.0/0")),
            built.copy(dnsServers = listOf("9.9.9.9")),
            built.copy(mtu = 1280),
            built.copy(apps = built.apps.copy(onlyListed = true)),
            built.copy(apps = built.apps.copy(uids = built.apps.uids + ("a" to 10_002))),
        )) {
            assertNull(session.descriptorFor(other, engineEnded = true))
        }
    }

    @Test
    fun theHeldInterfaceIsNotHandedOnOutsideAReplace() {
        val session = ServiceSession<Interface>()
        assertNull(session.descriptorFor(built, engineEnded = true))
        session.hold(SessionKind.Tunnel, Interface(), built)
        assertNull(session.descriptorFor(built, engineEnded = true))
    }

    @Test
    fun anInterfaceAnEngineStillReadsOrAndroidHasRevokedIsNotHandedOn() {
        val session = ServiceSession<Interface>()
        session.hold(SessionKind.Tunnel, Interface(), built)
        session.beginReplace()
        assertNull(session.descriptorFor(built, engineEnded = false))
        session.interfaceRevoked()
        assertNull(session.descriptorFor(built, engineEnded = true))

        val next = Interface()
        session.hold(SessionKind.Tunnel, next, built)
        session.beginReplace()
        assertSame(next, session.descriptorFor(built, engineEnded = true))
    }

    @Test
    fun aProxyLetsTheTunnelsInterfaceGoOnceItsEngineHasStarted() {
        val session = ServiceSession<Interface>()
        val tunnel = Interface()
        session.hold(SessionKind.Tunnel, tunnel)
        session.beginReplace()
        session.hold(SessionKind.Proxy)
        assertTrue(session.hasInterface)
        assertEquals(0, tunnel.closes)

        assertTrue(session.engineStarted())
        assertFalse(session.hasInterface)
        assertEquals(1, tunnel.closes)
        assertFalse(session.engineStarted())
    }

    @Test
    fun aProxyThatDoesNotStartLetsTheTunnelsInterfaceGoAtItsEnd() {
        val session = ServiceSession<Interface>()
        val tunnel = Interface()
        session.hold(SessionKind.Tunnel, tunnel)
        session.hold(SessionKind.Proxy)
        session.hold(SessionKind.Proxy)
        assertEquals(0, tunnel.closes)
        session.release()
        assertEquals(1, tunnel.closes)
    }

    @Test
    fun aTunnelTakesOverTheInterfaceAProxyStillHeld() {
        val session = ServiceSession<Interface>()
        val first = Interface()
        val second = Interface()
        session.hold(SessionKind.Tunnel, first)
        session.hold(SessionKind.Proxy)
        session.hold(SessionKind.Tunnel, second)
        assertEquals(1, first.closes)
        assertFalse(session.engineStarted())
        assertEquals(0, second.closes)
    }

    @Test
    fun aReplaceThatEndsWithNoNewSessionLetsTheInterfaceGo() {
        val session = ServiceSession<Interface>()
        val tunnel = Interface()
        session.hold(SessionKind.Tunnel, tunnel)
        session.beginReplace()
        session.release()
        assertEquals(1, tunnel.closes)
        assertFalse(session.held)
        assertFalse(session.replacing)
    }

    @Test
    fun aCloseThatFailsIsToldAndNotTriedAgain() {
        val failures = mutableListOf<Throwable>()
        val session = ServiceSession<Closeable> { failures += it }
        session.hold(SessionKind.Tunnel, Closeable { throw IOException("x") })
        session.release()
        session.release()
        assertEquals(1, failures.size)
        assertFalse(session.held)
    }

    @Test
    fun revokeStillAppliesToTheTunnelAfterReplacingAProxy() {
        val session = ServiceSession<Interface>()
        session.hold(SessionKind.Tunnel)
        assertTrue(session.shouldHandleRevoke())
        session.hold(SessionKind.Proxy)
        assertFalse(session.shouldHandleRevoke())
        session.hold(SessionKind.Tunnel)
        assertTrue(session.shouldHandleRevoke())
    }

    @Test
    fun anEmptyTrafficReadCanReleaseAnEndedOrAbandonedProxy() {
        val session = ServiceSession<Interface>()
        session.hold(SessionKind.Tunnel)
        assertFalse(session.shouldFinalizeProxy("", true, false, 61_000))
        assertFalse(session.shouldFinalizeProxy("", false, false, 61_000))
        session.hold(SessionKind.Proxy)
        assertFalse(session.shouldFinalizeProxy("", false, true, 61_000))
        assertFalse(session.shouldFinalizeProxy("", false, false, 59_999))
        assertFalse(session.shouldFinalizeProxy(null, true, false, 61_000))
        assertFalse(session.shouldFinalizeProxy("0,0", true, false, 61_000))
        assertTrue(session.shouldFinalizeProxy("", true, false, 0))
        assertTrue(session.shouldFinalizeProxy("", false, false, 60_000))
    }

    @Test
    fun theTunnelStillFollowsTheNetworkBeneathItOnEachAndroidVersion() {
        val before = mapOf(
            23 to NetworkFollowRegistration.Unavailable,
            24 to NetworkFollowRegistration.Default,
            25 to NetworkFollowRegistration.Default,
            26 to NetworkFollowRegistration.DefaultOnHandler,
            27 to NetworkFollowRegistration.DefaultOnHandler,
            28 to NetworkFollowRegistration.RequestNonVpn,
            30 to NetworkFollowRegistration.RequestNonVpn,
            31 to NetworkFollowRegistration.BestNonVpn,
            36 to NetworkFollowRegistration.BestNonVpn,
        )
        for ((sdk, registration) in before) {
            assertEquals(registration, networkFollowRegistration(SessionKind.Tunnel, sdk), "SDK $sdk")
        }
    }

    @Test
    fun aProxyFollowsTheAppsDefaultNetworkIncludingAnotherVpn() {
        assertEquals(NetworkFollowRegistration.Unavailable, networkFollowRegistration(SessionKind.Proxy, 23))
        assertEquals(NetworkFollowRegistration.Default, networkFollowRegistration(SessionKind.Proxy, 24))
        for (sdk in listOf(26, 28, 31, 36)) {
            assertEquals(NetworkFollowRegistration.DefaultOnHandler, networkFollowRegistration(SessionKind.Proxy, sdk))
        }
    }
}
