package com.glitch_vpn.core

import android.net.VpnService
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
import org.mockito.Mockito

/** A quick start pressed while the session before it is still being disconnected, with no interface up. */
internal class StartAfterStopTest {
    private val rig = ServiceRig().apply { makeHeadlessEngines() }

    @AfterTest
    fun close() = rig.close()

    private fun connected(): ServiceRig.Engine {
        val attempt = rig.systemStart()
        return rig.engines.last().apply { openTunnel(attempt); phase("connected") }
    }

    private fun disconnecting() = connected().also { rig.act(GlitchVpnService.ACTION_DISCONNECT) }

    private fun press() = rig.act(GlitchVpnService.ACTION_QUICK_START)

    private fun ServiceRig.Engine.isOver() {
        GlitchVpnService.sessionOver(checkNotNull(session))
        rig.runPosted()
    }

    private fun assertNothingStarts() {
        assertNull(rig.attempt())
        assertFalse(GlitchVpnService.inForeground)
        Mockito.verify(rig.service).stopSelf(rig.lastStartId)
    }

    @Test
    fun aPressDuringTheStopStartsOnceTheSessionIsOver() {
        val old = disconnecting()
        press()
        old.phase("disconnecting")
        assertNull(rig.attempt())
        assertEquals(SessionPhase.Disconnecting, GlitchVpnService.phase)

        old.isOver()
        val attempt = assertNotNull(rig.attempt())
        assertEquals(SystemStarts.REASON_QUICK_ACTION, GlitchVpnService.readSystemStartReason(attempt))
        assertEquals(SessionPhase.Connecting, GlitchVpnService.phase)
        // Out of the foreground, Android may refuse the way back.
        Mockito.verify(rig.service, Mockito.never()).stopForeground(Mockito.anyInt())
        Mockito.verify(rig.service, Mockito.never()).stopSelf(Mockito.anyInt())

        val next = rig.engines.last()
        assertTrue(next !== old)
        next.openTunnel(attempt)
        assertEquals(next.session, GlitchVpnService.currentSession)
    }

    @Test
    fun aStopWithNoPressEndsTheService() {
        disconnecting().isOver()
        assertNothingStarts()
    }

    @Test
    fun severalPressesAreOneStart() {
        val old = disconnecting()
        press()
        press()
        old.isOver()
        rig.engines.last().apply { openTunnel(rig.attempt()) }.isOver()
        assertNothingStarts()
    }

    @Test
    fun aPressOverALiveSessionIsNotKeptForItsEnd() {
        val old = connected()
        press()
        old.isOver()
        assertNothingStarts()
    }

    @Test
    fun aSecondDisconnectDropsTheStart() {
        val old = disconnecting()
        press()
        rig.act(GlitchVpnService.ACTION_DISCONNECT)
        old.isOver()
        assertNothingStarts()
    }

    @Test
    fun theAppsDisconnectDropsTheStart() {
        val old = disconnecting()
        press()
        assertEquals(false, rig.Engine("interface").show().call("cancelSystemStart"))
        old.isOver()
        assertNothingStarts()
    }

    @Test
    fun aPressAfterTheSecondDisconnectIsKeptAgain() {
        val old = disconnecting()
        press()
        rig.act(GlitchVpnService.ACTION_DISCONNECT)
        press()
        old.isOver()
        assertNotNull(rig.attempt())
    }

    @Test
    fun aRefusedStopDropsTheStart() {
        val old = disconnecting()
        press()
        old.stopTunnel()
        assertNothingStarts()
    }

    @Test
    fun aStopTheCoreNeverEndsDropsTheStart() {
        disconnecting()
        press()
        rig.pass(15_000)
        assertNothingStarts()
    }

    @Test
    fun anotherVpnTakingOverDropsTheStart() {
        val old = disconnecting()
        press()
        rig.service.onRevoke()
        old.isOver()
        assertNothingStarts()
    }

    @Test
    fun aRevokeWhileTheOldSessionIsLetGoDropsTheStart() {
        val old = disconnecting()
        press()
        val tunnel = rig.established.last()
        Mockito.doAnswer { rig.service.onRevoke() }.`when`(tunnel).close()
        old.isOver()
        Mockito.verify(tunnel).close()
        assertNothingStarts()
    }

    @Test
    fun aRevokeOnceTheStartHasBegunCancelsIt() {
        val old = disconnecting()
        press()
        old.isOver()
        assertNotNull(rig.attempt())
        rig.service.onRevoke()
        rig.runPosted()
        rig.pass(2_000)
        assertNothingStarts()
    }

    /** A quick start under way as Android says that the VPN went to another app; its look for that app takes 2 s. */
    private fun revokedStart(): Pair<ServiceRig.Engine, Long> {
        rig.runOn(28)
        val old = disconnecting()
        press()
        old.isOver()
        rig.service.onRevoke()
        return rig.engines.last() to assertNotNull(rig.attempt())
    }

    @Test
    fun aRevokedStartConnectsNeitherAtOnceNorDuringTheWait() {
        val (start, attempt) = revokedStart()
        val asked = rig.consentsRead
        val refusal = "SYSTEM_START_CANCELLED: Android system start was cancelled"
        // On the binder thread's word alone, with nothing posted run yet.
        assertEquals(refusal, start.openTunnel(attempt))
        assertEquals("SYSTEM_START_CANCELLED", rig.queueTunnel(attempt))
        rig.runPosted()
        repeat(9) { rig.pass(200) }
        assertEquals(refusal, start.openTunnel(attempt))
        assertEquals(asked, rig.consentsRead)
        rig.pass(200)
        assertNothingStarts()
        rig.die()
        assertNull(rig.restart())
    }

    @Test
    fun aRevokeHoldsTheStartBackBeforeItWaitsForTheStorage() {
        val attempt = rig.systemStart()
        var mayConnect: Boolean? = null
        rig.duringCommit = { mayConnect = GlitchVpnService.isSystemStartCurrent(attempt) }
        rig.service.onRevoke()
        assertEquals(false, mayConnect)
    }

    @Test
    fun aRevokedStartInTheInterfaceStaysOverWhenTheAppConnects() {
        rig.runOn(28)
        val shown = rig.Engine("interface").show()
        val attempt = rig.systemStart()
        rig.service.onRevoke()
        rig.runPosted()
        shown.openTunnel()
        val session = shown.session
        assertFalse(GlitchVpnService.isSystemStartCurrent(attempt))
        assertEquals("SYSTEM_START_CANCELLED: Android system start was cancelled", shown.openTunnel(attempt))
        repeat(10) { rig.pass(200) }
        assertEquals(session, GlitchVpnService.currentSession)
        assertEquals(SessionKind.Tunnel, GlitchVpnService.sessionKind)
    }

    @Test
    fun theAppsOwnConnectOverARevokedStartStands() {
        val (_, attempt) = revokedStart()
        rig.runPosted()
        val shown = rig.Engine("interface").show().apply { openTunnel() }
        repeat(10) { rig.pass(200) }
        assertEquals(shown.session, GlitchVpnService.currentSession)
        assertEquals(SessionKind.Tunnel, GlitchVpnService.sessionKind)
        assertFalse(GlitchVpnService.isSystemStartCurrent(attempt))
    }

    @Test
    fun alwaysOnSwitchedOnOverAStartGivesTheVpnBackToIt() {
        val (start, attempt) = revokedStart()
        rig.runPosted()
        rig.act(VpnService.SERVICE_INTERFACE)
        start.openTunnel(attempt)
        repeat(10) { rig.pass(200) }
        assertEquals(start.session, GlitchVpnService.currentSession)
        assertEquals(SessionKind.Tunnel, GlitchVpnService.sessionKind)
    }

    private fun goesForeground(start: () -> Unit) {
        Mockito.clearInvocations(rig.service)
        start()
        Mockito.verify(rig.service).startForeground(Mockito.anyInt(), Mockito.any())
    }

    // startForegroundService() has to be answered with startForeground(), also
    // by a service that is in the foreground: Android 8 to 11 end the process.
    @Test
    fun everyPressIsAnsweredWithAForegroundStart() {
        goesForeground { press() }
        val phase = GlitchVpnService.phase
        goesForeground { press() }
        assertEquals(phase, GlitchVpnService.phase)

        val live = rig.engines.last().apply { openTunnel(rig.attempt()); phase("connected") }
        goesForeground { press() }
        assertEquals(SessionPhase.Connected, GlitchVpnService.phase)

        rig.act(GlitchVpnService.ACTION_DISCONNECT)
        goesForeground { press() }
        assertEquals(SessionPhase.Disconnecting, GlitchVpnService.phase)
        live.stopTunnel()
        assertNothingStarts()
    }

    @Test
    fun aPressThatRaisesARestartIsAnsweredToo() {
        connected()
        rig.die()
        assertNotNull(rig.restart())
        goesForeground { press() }
    }

    @Test
    fun aRefusedConnectIsAnsweredAndLeavesNoNotification() {
        val attempt = rig.systemStart()
        GlitchVpnService.cancelPendingSystemStart()
        for (action in listOf(GlitchVpnService.ACTION_START, GlitchVpnService.ACTION_START_PROXY)) {
            goesForeground { rig.actNaming(action, attempt) }
            assertNothingStarts()
        }
    }

    @Test
    fun aConnectRefusedOverALiveTunnelIsAnsweredAndLeavesItsNotification() {
        val start = connected()
        rig.act(GlitchVpnService.ACTION_DISCONNECT)
        start.stopTunnel()
        rig.act(VpnService.SERVICE_INTERFACE)
        rig.engines.last().openTunnel(rig.attempt())
        goesForeground { rig.act(GlitchVpnService.ACTION_START_PROXY) }
        assertTrue(GlitchVpnService.inForeground)
        assertEquals(SessionKind.Tunnel, GlitchVpnService.sessionKind)
    }

    // With the number of the last start, Android keeps a service that has
    // another start queued. The bare call would destroy it with that start.
    @Test
    fun theServiceNeverStopsOverAStartItHasNotSeen() {
        disconnecting().isOver()
        rig.act(GlitchVpnService.ACTION_UPDATE)
        rig.act(GlitchVpnService.ACTION_DISCONNECTING)
        rig.act(GlitchVpnService.ACTION_DISCONNECT)
        rig.act(GlitchVpnService.ACTION_DISCONNECT)
        for (id in rig.lastStartId - 4..rig.lastStartId) Mockito.verify(rig.service).stopSelf(id)
        Mockito.verify(rig.service, Mockito.never()).stopSelf()
    }

    @Test
    fun theEndOfTheServiceDropsTheStart() {
        val old = disconnecting()
        press()
        val engines = rig.engines.size
        rig.service.onDestroy()
        old.isOver()
        assertNull(rig.attempt())
        assertEquals(engines, rig.engines.size)
        assertEquals(SessionPhase.Idle, GlitchVpnService.phase)
    }

    @Test
    fun aSessionOpenedMeanwhileTakesTheStartsPlace() {
        disconnecting()
        press()
        val shown = rig.Engine("interface").show().apply { openTunnel() }
        shown.isOver()
        assertNothingStarts()
    }

    @Test
    fun aStartNobodyPressedIsNotKept() {
        for (start in listOf<() -> Unit>(
            { rig.service.onStartCommand(null, 0, 0) },
            { rig.act(SystemStarts.ACTION_BOOT) },
            { rig.act(SystemStarts.ACTION_PACKAGE_REPLACED) },
            { rig.act(VpnService.SERVICE_INTERFACE) },
        )) {
            val old = disconnecting()
            start()
            old.isOver()
            assertNull(rig.attempt())
            assertFalse(GlitchVpnService.inForeground)
        }
    }

    @Test
    fun theStartIsWantedOnlyOnceItConnects() {
        val old = disconnecting()
        press()
        rig.die()
        assertNull(rig.restart())

        val again = disconnecting()
        press()
        again.isOver()
        assertNotNull(rig.attempt())
        rig.die()
        assertNull(rig.restart())

        val last = disconnecting()
        press()
        last.isOver()
        rig.engines.last().openTunnel(rig.attempt())
        rig.die()
        assertNotNull(rig.restart())
        assertTrue(old.destroyed)
    }

    @Test
    fun withTheInterfaceUpTheStartRunsThere() {
        val old = disconnecting()
        press()
        val shown = rig.Engine("interface").show()
        old.isOver()
        assertEquals(listOf("sessionEnded", "runSystemStart"), shown.heard)
    }
}
