package com.glitch_vpn.core

import android.content.Intent
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull
import org.mockito.Mockito

/** When a start asks Android for the VPN, and when a running session's switch does not. */
internal class SwitchConsentTest {
    private val rig = ServiceRig()
    private val shown = rig.Engine("interface").show()

    @AfterTest
    fun close() = rig.close()

    private fun arm(): Any? {
        var armed: Any? = null
        shown.call("armSessionGuard", mapOf("swapId" to "swap")) { armed = it }
        // The apps are read on a thread of their own.
        val limit = System.nanoTime() + 10_000_000_000
        while (armed == null && System.nanoTime() < limit) rig.runPosted()
        return armed
    }

    @Test
    fun aFreshConnectAndATunnelAfterAProxyAskOnce() {
        shown.openTunnel()
        assertEquals(1, rig.consentsRead)
        shown.stopTunnel()
        shown.openProxy()
        assertEquals(1, rig.consentsRead)
        shown.phase("replacing")
        shown.openTunnel()
        assertEquals(2, rig.consentsRead)
    }

    @Test
    fun aTunnelInPlaceOfAnotherDoesNotAsk() {
        shown.openTunnel()
        rig.consent = Mockito.mock(Intent::class.java)
        shown.phase("replacing")
        shown.openTunnel(addresses = listOf("10.0.0.1/32"))
        assertEquals(1, rig.consentsRead)
        assertEquals(2, rig.established.size)
        assertEquals(SessionKind.Tunnel, GlitchVpnService.sessionKind)
    }

    @Test
    fun aConnectOverATunnelThatIsNotBeingReplacedAsks() {
        shown.openTunnel()
        rig.service.onRevoke()
        shown.openTunnel()
        assertEquals(2, rig.consentsRead)
    }

    @Test
    fun aReplacementOfATunnelAndroidHasTakenLetsTheSessionGo() {
        shown.openTunnel()
        shown.phase("replacing")
        rig.service.onRevoke()
        rig.establishes = false
        assertEquals("TUN_ERROR: establish() returned null", shown.openTunnel())
        assertEquals(1, rig.consentsRead)
        assertNull(GlitchVpnService.sessionKind)
    }

    @Test
    fun aChangeUnderTheTunnelIsGuardedWithoutAsking() {
        shown.openTunnel()
        rig.consent = Mockito.mock(Intent::class.java)
        assertEquals(true, arm())
        assertEquals(true, GlitchVpnService.confirmSessionGuard("swap"))
        assertEquals(1, rig.consentsRead)
    }

    @Test
    fun aRevokeRefusesTheChangeBeforeItIsArmedAndBeforeItIsConfirmed() {
        shown.openTunnel()
        assertEquals(true, arm())
        rig.service.onRevoke()
        assertEquals(false, GlitchVpnService.confirmSessionGuard("swap"))
        assertEquals(false, arm())
        assertEquals(1, rig.consentsRead)
    }
}
