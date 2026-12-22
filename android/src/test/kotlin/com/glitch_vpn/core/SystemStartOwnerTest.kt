package com.glitch_vpn.core

import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue
import org.mockito.Mockito

/** A system start's engine against the sessions other engines open. */
internal class SystemStartOwnerTest {
    private val rig = ServiceRig()

    @AfterTest
    fun close() = rig.close()

    private fun started(): Pair<ServiceRig.Engine, Long> = rig.startEngine("start") to rig.systemStart()

    @Test
    fun theStartHearsThatItIsUpWhenTheInterfaceReportsIt() {
        val (start, attempt) = started()
        start.openTunnel(attempt)
        val shown = rig.Engine("interface").show()
        shown.phase("connected")
        assertEquals(listOf("sessionConnected"), start.heard)
        assertEquals(emptyList(), shown.heard)
        assertFalse(start.destroyed)
    }

    @Test
    fun aSessionTheInterfaceOpensEndsTheStartBeforeItCanPassForItsOutcome() {
        val (start, attempt) = started()
        start.openTunnel(attempt)
        val shown = rig.Engine("interface").show().apply { openTunnel(); phase("connected") }
        assertTrue(start.destroyed)
        assertEquals(emptyList(), start.heard)
        assertEquals(shown.session, GlitchVpnService.currentSession)
    }

    @Test
    fun aStartPreparingBehindTheInterfacesOwnIsRefused() {
        val (start, attempt) = started()
        rig.Engine("interface").show().openTunnel()
        assertTrue(start.destroyed)
        assertFalse(GlitchVpnService.isSystemStartCurrent(attempt))
        val late = rig.queueTunnel(attempt)
        assertEquals("SYSTEM_START_CANCELLED", late)
        assertEquals(SessionKind.Tunnel, GlitchVpnService.sessionKind)
    }

    @Test
    fun theStartsOwnSessionKeepsIt() {
        val (start, attempt) = started()
        start.openTunnel(attempt)
        assertFalse(start.destroyed)
        assertTrue(GlitchVpnService.isSystemStartCurrent(attempt))
    }

    @Test
    fun theInterfaceThatRunsARaisedStartTakesItFromTheStartsEngine() {
        val (start, attempt) = started()
        start.call("systemStart", attempt)
        rig.act("android.net.VpnService")
        rig.Engine("interface").show()
        start.call("declineSystemStart", attempt)
        assertTrue(start.destroyed)
        assertTrue(GlitchVpnService.isSystemStartCurrent(attempt))
    }

    @Test
    fun theEndOfTheSessionDestroysTheStartsEngine() {
        val (start, attempt) = started()
        start.openTunnel(attempt)
        GlitchVpnService.sessionOver(checkNotNull(start.session))
        rig.runPosted()
        assertTrue(start.destroyed)
        assertEquals(emptyList(), start.heard)
    }

    private fun disconnected(): ServiceRig.Engine {
        val (start, attempt) = started()
        start.openTunnel(attempt)
        rig.act(GlitchVpnService.ACTION_DISCONNECT)
        assertFalse(GlitchVpnService.isSystemStartCurrent(attempt))
        GlitchVpnService.sessionOver(checkNotNull(start.session))
        rig.runPosted()
        return start
    }

    @Test
    fun theStartsIsolateFinishesTheDisconnectsHandlerAfterTheSessionHasGone() {
        val start = disconnected()
        assertNull(GlitchVpnService.sessionKind)
        assertFalse(GlitchVpnService.inForeground)
        Mockito.verify(rig.established.single()).close()
        assertEquals(listOf("onDisconnectPressed", "sessionEnded"), start.heard)
        assertFalse(start.destroyed)

        start.call("headlessDisconnectDone")
        rig.runPosted()
        assertTrue(start.destroyed)
    }

    @Test
    fun aDisconnectsHandlerThatHangsInTheStartsIsolateIsEnded() {
        val start = disconnected()
        assertFalse(start.destroyed)
        rig.runDelayed(30_000)
        assertTrue(start.destroyed)
    }

    // Row 9: the engine of a cancelled start gives way to a later handler.
    @Test
    fun aCancelledStartNoLongerHearsBeforeADisconnectsHandler() {
        rig.startEngine("start")
        rig.systemStart()
        rig.Engine("disconnect")
        val before = rig.sentToCore.toList()
        GlitchVpnService.cancelPendingSystemStart()
        assertEquals(before + 2L, rig.sentToCore)
    }
}
