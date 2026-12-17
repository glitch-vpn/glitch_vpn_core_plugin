package com.glitch_vpn.core

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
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
        val session = ServiceSession()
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

    @Test
    fun revokeStillAppliesToTheTunnelAfterReplacingAProxy() {
        val session = ServiceSession()
        session.hold(SessionKind.Tunnel)
        assertTrue(session.shouldHandleRevoke())
        session.hold(SessionKind.Proxy)
        assertFalse(session.shouldHandleRevoke())
        session.hold(SessionKind.Tunnel)
        assertTrue(session.shouldHandleRevoke())
    }

    @Test
    fun anEmptyTrafficReadCanReleaseAnEndedOrAbandonedProxy() {
        val session = ServiceSession()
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
