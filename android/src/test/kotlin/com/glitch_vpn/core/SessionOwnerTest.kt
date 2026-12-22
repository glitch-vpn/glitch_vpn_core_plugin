package com.glitch_vpn.core

import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import org.mockito.Mockito

/** Which session an isolate means, and who is told of its end. */
internal class SessionOwnerTest {
    private val rig = ServiceRig()

    @AfterTest
    fun close() = rig.close()

    @Test
    fun anInterfaceThatHearsTheCoreAgainMeansTheSessionHeldNow() {
        val first = rig.Engine("first").show().apply { openTunnel() }
        val second = rig.Engine("second").show().apply { openTunnel() }
        assertNotNull(second.session)

        first.stopTunnel()
        assertEquals(SessionKind.Tunnel, GlitchVpnService.sessionKind)
        second.destroy()
        first.stopTunnel()
        assertNull(GlitchVpnService.sessionKind)
    }

    @Test
    fun aHandlerThatHearsTheCoreMeansTheSessionItNames() {
        rig.Engine("interface").show().apply { openTunnel(); destroy() }
        val handler = rig.Engine("handler")
        handler.session = 1
        handler.stopTunnel()
        assertEquals(SessionKind.Tunnel, GlitchVpnService.sessionKind)
        handler.session = null
        handler.stopTunnel()
        assertNull(GlitchVpnService.sessionKind)
    }

    private fun over(session: Long?) {
        GlitchVpnService.sessionOver(checkNotNull(session))
        rig.runPosted()
    }

    @Test
    fun theCoreCanCallTheServiceFromItsCreation() = assertEquals(1, rig.timesBound)

    @Test
    fun theCoreEndsTheSessionWithNobodyThereToHearIt() {
        val gone = rig.Engine("interface").show().apply { openTunnel(); destroy() }
        over(gone.session)
        assertNull(GlitchVpnService.sessionKind)
        Mockito.verify(rig.established.single()).close()
    }

    @Test
    fun theEndOfASessionIsToldToEveryIsolateOnce() {
        val opener = rig.Engine("interface").show().apply { openTunnel() }
        val other = rig.Engine("handler")
        over(opener.session)
        over(opener.session)
        assertEquals(listOf("sessionEnded"), opener.heard)
        assertEquals(listOf("sessionEnded"), other.heard)
    }

    @Test
    fun theCoreIsAnsweredOnTheMainThread() {
        val opener = rig.Engine("interface").show().apply { openTunnel() }
        GlitchVpnService.sessionOver(checkNotNull(opener.session))
        assertEquals(SessionKind.Tunnel, GlitchVpnService.sessionKind)
    }

    @Test
    fun theEndOfAnEarlierSessionLeavesTheOneHeld() {
        val opener = rig.Engine("interface").show().apply { openTunnel() }
        val earlier = opener.session
        opener.openTunnel()
        over(earlier)
        assertEquals(SessionKind.Tunnel, GlitchVpnService.sessionKind)
        assertEquals(emptyList(), opener.heard)
    }

    @Test
    fun theEndOfASessionBeingReplacedLeavesItsInterface() {
        val opener = rig.Engine("interface").show().apply { openTunnel() }
        opener.phase("replacing")
        over(opener.session)
        assertEquals(SessionKind.Tunnel, GlitchVpnService.sessionKind)
        opener.openTunnel()
        assertEquals(1, rig.established.size)
    }
}
