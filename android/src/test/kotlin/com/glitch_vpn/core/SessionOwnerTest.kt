package com.glitch_vpn.core

import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull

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
}
