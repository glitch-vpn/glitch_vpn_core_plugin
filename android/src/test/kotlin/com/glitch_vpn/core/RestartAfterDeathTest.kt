package com.glitch_vpn.core

import android.app.Service
import android.net.VpnService
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
import org.mockito.Mockito

/** A process that dies with a session up, and the restart Android makes of it. */
internal class RestartAfterDeathTest {
    private val rig = ServiceRig()

    @AfterTest
    fun close() = rig.close()

    private fun shown() = rig.Engine("interface").show()

    /** The tunnel of a person's connect. */
    private fun connected() = shown().apply { openTunnel(); phase("connected") }

    private fun comesBack(): Boolean {
        rig.die()
        val attempt = rig.restart()
        assertEquals(attempt != null, GlitchVpnService.inForeground)
        return attempt != null
    }

    @Test
    fun aSessionSomebodyStartedComesBack() {
        connected()
        assertTrue(comesBack())
    }

    @Test
    fun aProxyComesBackToo() {
        shown().openProxy()
        assertTrue(comesBack())
    }

    @Test
    fun aQuickActionsSessionComesBack() {
        rig.startEngine("start").openTunnel(rig.systemStart())
        assertTrue(comesBack())
    }

    @Test
    fun aRestartWithNoSessionStoredShowsNothing() {
        assertFalse(comesBack())
        Mockito.verify(rig.service, Mockito.never()).startForeground(Mockito.anyInt(), Mockito.any())
        Mockito.verify(rig.service).stopSelf()
    }

    @Test
    fun aDisconnectFromTheNotificationIsStoredBeforeAnythingElse() {
        connected()
        rig.act(GlitchVpnService.ACTION_DISCONNECT)
        assertFalse(comesBack())
    }

    @Test
    fun aRevokeIsStoredOnTheThreadThatBringsIt() {
        connected()
        rig.service.onRevoke()
        // Nothing posted has run, the watch for another VPN included.
        assertFalse(comesBack())
    }

    @Test
    fun aRevokeOfTheVpnAProxyDoesNotUseLeavesTheProxyWanted() {
        shown().openProxy()
        rig.service.onRevoke()
        assertTrue(comesBack())
    }

    @Test
    fun aSessionOpenedAsTheOldOneIsRevokedIsWanted() {
        val shown = connected()
        shown.phase("replacing")
        rig.beforeStart = { rig.service.onRevoke() }
        shown.openTunnel()
        assertTrue(comesBack())
    }

    @Test
    fun theAppsDisconnectIsStoredWhileItWaitsForItsTurn() {
        connected().call("disconnectAsked")
        assertFalse(comesBack())
    }

    @Test
    fun aStartTheAppsDisconnectWaitsForIsNotWanted() {
        val shown = shown()
        rig.beforeStart = { shown.call("disconnectAsked") }
        shown.openTunnel()
        assertFalse(comesBack())
    }

    @Test
    fun aStartAskedAfterTheDisconnectBeganToWaitIsNotWanted() {
        for (open in listOf<(ServiceRig.Engine) -> Unit>(
            { it.openTunnel(disconnectAsked = true) },
            { it.openProxy(disconnectAsked = true) },
        )) {
            connected()
            open(shown())
            assertFalse(comesBack())
        }
    }

    @Test
    fun aConnectAfterADisconnectIsWantedAgain() {
        for (open in listOf<(ServiceRig.Engine) -> Unit>({ it.openTunnel() }, { it.openProxy() })) {
            val shown = connected()
            shown.call("disconnectAsked")
            shown.phase("disconnecting")
            open(shown)
            assertTrue(comesBack())
        }
    }

    @Test
    fun aDisconnectOfAStartAlreadyOverMarksNoOtherSession() {
        rig.startEngine("start")
        val attempt = rig.systemStart()
        val shown = connected()
        shown.call("disconnectAsked", attempt)
        assertTrue(comesBack())
    }

    @Test
    fun aDisconnectOfTheStartUnderWayIsStored() {
        val start = rig.startEngine("start")
        val attempt = rig.systemStart()
        start.openTunnel(attempt)
        start.call("disconnectAsked", attempt)
        assertFalse(comesBack())
    }

    @Test
    fun aSessionThatIsBeingDisconnectedIsNotSticky() {
        val shown = connected()
        assertEquals(Service.START_STICKY, rig.act(GlitchVpnService.ACTION_UPDATE))
        assertEquals(Service.START_NOT_STICKY, rig.act(GlitchVpnService.ACTION_DISCONNECT))
        assertEquals(Service.START_NOT_STICKY, rig.act(GlitchVpnService.ACTION_DISCONNECT))
        assertEquals(Service.START_NOT_STICKY, rig.act(GlitchVpnService.ACTION_QUICK_START))
        shown.stopTunnel()
        shown.openTunnel()
        assertEquals(Service.START_NOT_STICKY, rig.act(GlitchVpnService.ACTION_DISCONNECTING))
    }

    @Test
    fun whatALiveSessionTurnsAwayLeavesItToComeBack() {
        val (_, attempt) = rig.startEngine("start") to rig.systemStart()
        shown().openTunnel()
        assertEquals(Service.START_STICKY, rig.act(GlitchVpnService.ACTION_QUICK_START))
        assertEquals(Service.START_STICKY, rig.act(GlitchVpnService.ACTION_SYSTEM_START_DECLINED))
        assertEquals(Service.START_STICKY, rig.actNaming(GlitchVpnService.ACTION_START, attempt))
    }

    @Test
    fun aProxyRefusedOverAnAlwaysOnTunnelLeavesTheTunnelToComeBack() {
        val start = rig.startEngine("start")
        rig.act(VpnService.SERVICE_INTERFACE)
        start.openTunnel(rig.attempt())
        assertEquals(Service.START_STICKY, rig.act(GlitchVpnService.ACTION_START_PROXY))
        assertEquals(SessionKind.Tunnel, GlitchVpnService.sessionKind)
    }

    @Test
    fun aStartWhoseAskerDiedOpensNoTunnelAndIsARestart() {
        for (action in listOf(GlitchVpnService.ACTION_START, GlitchVpnService.ACTION_START_PROXY)) {
            connected()
            rig.established.clear()
            rig.die()
            assertNotNull(rig.retry(action))
            assertNull(GlitchVpnService.sessionKind)
            assertEquals(0, rig.established.size)
            rig.die()
        }
    }

    @Test
    fun aStartWhoseAskerDiedAfterADisconnectGoesForegroundOnlyToStop() {
        connected().call("disconnectAsked")
        rig.die()
        assertNull(rig.retry(GlitchVpnService.ACTION_START))
        // Android ends a process whose foreground start never got there.
        Mockito.verify(rig.service).startForeground(Mockito.anyInt(), Mockito.any())
        Mockito.verify(rig.service).stopSelf()
        assertFalse(GlitchVpnService.inForeground)
    }
}
