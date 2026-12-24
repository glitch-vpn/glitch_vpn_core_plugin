package com.glitch_vpn.core

import android.app.Service
import android.content.Intent
import android.net.NetworkCapabilities
import android.net.VpnService
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
import org.mockito.ArgumentCaptor
import org.mockito.Mockito

/** A process that dies with a session up, and the restart Android makes of it. */
internal class RestartAfterDeathTest {
    private val rig = ServiceRig()

    @AfterTest
    fun close() = rig.close()

    @Test
    fun aFailedDisconnectWriteDoesNotLeaveADurableRestart() {
        rig.runOn(30)
        connected()
        rig.storageWrites = false
        rig.act(GlitchVpnService.ACTION_DISCONNECT)
        rig.die()
        rig.storageWrites = true
        assertNull(rig.restart())
    }

    @Test
    fun anAppDisconnectWhileIdleCancelsAQueuedRestart() {
        connected()
        rig.die()
        shown().call("cancelSystemStart")
        assertNull(rig.restart())
    }

    @Test
    fun aDisconnectBeforeTheInterfaceHearsTheSessionEndsItsClaim() {
        connected()
        shown().call("cancelSystemStart")
        assertFalse(comesBack())
    }

    @Test
    fun destroyingTheServiceEndsItsClaim() {
        connected()
        rig.service.onDestroy()
        assertFalse(comesBack())
    }

    @Test
    fun aHeadlessStartThatReturnsWithoutAReplacementLeavesNothingWanted() {
        rig.startEngine("tile")
        val attempt = rig.systemStart()
        PluginPrefs.openingSession()
        PluginPrefs.sessionHeld(rig.service)
        rig.actNaming(GlitchVpnService.ACTION_SYSTEM_START_DECLINED, attempt)
        assertFalse(comesBack())
    }

    @Test
    fun aQuickDisconnectReachesBothAQueuedRestartAndOneAlreadyPreparing() {
        connected()
        rig.die()
        GlitchVpnService.disconnectFromQuickAction(rig.service)
        assertNull(rig.restart())
        val (start, attempt) = restarted()
        GlitchVpnService.disconnectFromQuickAction(rig.service)
        assertNull(rig.attempt())
        assertEquals("SYSTEM_START_CANCELLED: Android system start was cancelled", start.openTunnel(attempt))
    }

    @Test
    fun aProcessThatDiesDuringEstablishmentHasNoSessionToRecover() {
        PluginPrefs.openingSession()
        assertFalse(comesBack())
    }

    @Test
    fun aRevokeDuringEstablishmentKeepsTheNewSessionOff() {
        PluginPrefs.openingSession()
        rig.service.onRevoke()
        PluginPrefs.sessionHeld(rig.service)
        assertFalse(comesBack())
    }

    @Test
    fun aRefusedPromotionDoesNotLaunchTheHandlerOrTryAgain() {
        connected()
        rig.die()
        rig.startEngine("restart")
        Mockito.doThrow(IllegalStateException()).`when`(rig.service).startForeground(Mockito.anyInt(), Mockito.any())
        rig.act(SystemStarts.ACTION_RESTART)
        assertNull(rig.attempt())
        assertFalse(GlitchVpnService.inForeground)
        Mockito.verify(rig.service).startForeground(Mockito.anyInt(), Mockito.any())
        assertFalse(comesBack())
    }

    private fun shown() = rig.Engine("interface").show()

    /** The tunnel of a person's connect. */
    private fun connected() = shown().apply { openTunnel(); phase("connected") }

    private fun comesBack(): Boolean {
        rig.die()
        val attempt = rig.restart()
        assertEquals(attempt != null, GlitchVpnService.inForeground)
        return attempt != null
    }

    private fun restarted(): Pair<ServiceRig.Engine, Long> {
        connected()
        rig.die()
        val attempt = assertNotNull(rig.restart())
        return rig.engines.last() to attempt
    }

    @Test
    fun aTunnelBindsTheServiceToItselfWithTheSystemsIntentUntilItEnds() {
        val shown = shown()
        assertEquals(0, rig.ownBindings.size)
        shown.openTunnel()
        assertEquals(1, rig.ownBindings.size)
        val intent = ArgumentCaptor.forClass(Intent::class.java)
        Mockito.verify(rig.service).bindService(intent.capture(), Mockito.any(), Mockito.eq(0))
        assertEquals("android.net.VpnService", intent.value.action)
        Mockito.verify(intent.value).setClass(rig.service, GlitchVpnService::class.java)
        shown.openTunnel()
        assertEquals(1, rig.ownBindings.size)
        shown.stopTunnel()
        assertEquals(0, rig.ownBindings.size)
    }

    @Test
    fun theBindingGoesWithTheSessionWhoeverEndsIt() {
        connected()
        GlitchVpnService.sessionOver(checkNotNull(GlitchVpnService.currentSession))
        rig.runPosted()
        assertEquals(0, rig.ownBindings.size)

        val start = rig.startEngine("start").apply { openTunnel(rig.systemStart()) }
        rig.act(GlitchVpnService.ACTION_DISCONNECT)
        assertEquals(1, rig.ownBindings.size)
        start.stopTunnel()
        assertEquals(0, rig.ownBindings.size)
    }

    @Test
    fun aTunnelThatFailsToOpenOverAnotherLeavesNoBinding() {
        val shown = connected()
        rig.establishes = false
        shown.openTunnel(addresses = listOf("10.0.0.1/32"))
        assertEquals(0, rig.ownBindings.size)
    }

    @Test
    fun aServiceDestroyedWithItsTunnelUpLetsItsBindingGo() {
        connected()
        rig.close()
        assertEquals(0, rig.ownBindings.size)
    }

    @Test
    fun aProxyNeedsNoBinding() {
        shown().openProxy()
        assertEquals(0, rig.ownBindings.size)
    }

    @Test
    fun aProxyThatTookATunnelsPlaceLetsItsBindingGo() {
        val shown = connected()
        shown.phase("replacing")
        shown.openProxy()
        assertEquals(1, rig.ownBindings.size)
        shown.phase("connected")
        assertEquals(0, rig.ownBindings.size)
        assertEquals(SessionKind.Proxy, GlitchVpnService.sessionKind)
    }

    @Test
    fun aRefusedUnbindDoesNotStopTheEnd() {
        val shown = connected()
        rig.unbinds = false
        shown.stopTunnel()
        assertNull(GlitchVpnService.sessionKind)
        assertFalse(GlitchVpnService.inForeground)
        Mockito.verify(rig.established.single()).close()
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
        Mockito.verify(rig.service).stopSelf(rig.lastStartId)
    }

    @Test
    fun aRestartThePluginAsksForIsAndroidsRestart() {
        connected()
        rig.die()
        rig.startEngine("restart")
        rig.act(SystemStarts.ACTION_RESTART)
        assertTrue(GlitchVpnService.isRestart(assertNotNull(rig.attempt())))
        assertTrue(GlitchVpnService.inForeground)
        rig.die()
        // It counts as the one restart a session gets until it has lasted.
        assertNull(rig.restart())
    }

    @Test
    fun aRestartAskedForWithNoSessionWantedGoesForegroundOnlyToStop() {
        rig.act(SystemStarts.ACTION_RESTART)
        assertNull(rig.attempt())
        // Android ends a process whose foreground start never got there.
        Mockito.verify(rig.service).startForeground(Mockito.anyInt(), Mockito.any())
        Mockito.verify(rig.service).stopSelf(rig.lastStartId)
        assertFalse(GlitchVpnService.inForeground)
    }

    @Test
    fun aRestartAskedForOverAndroidsOwnChangesNothing() {
        val (start, attempt) = restarted()
        rig.act(SystemStarts.ACTION_RESTART)
        assertEquals(attempt, rig.attempt())
        start.openTunnel(attempt)
        assertEquals(Service.START_STICKY, rig.act(SystemStarts.ACTION_RESTART))
        assertEquals(SessionKind.Tunnel, GlitchVpnService.sessionKind)
        assertTrue(GlitchVpnService.inForeground)
    }

    @Test
    fun aSessionThatEndedByItselfIsNotWanted() {
        connected()
        GlitchVpnService.sessionOver(checkNotNull(GlitchVpnService.currentSession))
        rig.runPosted()
        assertFalse(comesBack())

        val shown = shown()
        rig.establishes = false
        shown.openTunnel()
        rig.establishes = true
        assertFalse(comesBack())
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
            assertTrue(GlitchVpnService.isRestart(assertNotNull(rig.retry(action))))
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
        Mockito.verify(rig.service).stopSelf(rig.lastStartId)
        assertFalse(GlitchVpnService.inForeground)
    }

    @Test
    fun aQuickActionHandedOutAgainIsStillThePersons() {
        val attempt = assertNotNull(rig.retry(GlitchVpnService.ACTION_QUICK_START))
        assertFalse(GlitchVpnService.isRestart(attempt))
    }

    @Test
    fun aRestartLeavesTheVpnToTheAppThatHasIt() {
        val (start, attempt) = restarted()
        val asked = rig.consentsRead
        rig.networks = listOf(NetworkCapabilities.TRANSPORT_WIFI, NetworkCapabilities.TRANSPORT_VPN)
        assertEquals("ANOTHER_VPN_ACTIVE: Another app's VPN is up", start.openTunnel(attempt))
        rig.networks = listOf(NetworkCapabilities.TRANSPORT_WIFI)
        start.openTunnel(attempt)
        assertNotNull(start.session)
        assertEquals(asked, rig.consentsRead)
    }

    @Test
    fun aRestartEndsWhereTheVpnIsNoLongerThisApps() {
        val (start, attempt) = restarted()
        val asked = rig.consentsRead
        rig.establishes = false
        assertEquals("TUN_ERROR: establish() returned null", start.openTunnel(attempt))
        assertEquals(asked, rig.consentsRead)
        assertFalse(GlitchVpnService.inForeground)
    }

    @Test
    fun aSwitchOfTheRestartedTunnelGoesByTheTunnelItHolds() {
        val (start, attempt) = restarted()
        start.openTunnel(attempt)
        rig.networks = listOf(NetworkCapabilities.TRANSPORT_VPN)
        start.phase("replacing")
        val switched = start.openTunnel(attempt)
        assertTrue(switched is Map<*, *>)
    }

    @Test
    fun aStartSomebodyAskedForTakesTheVpn() {
        rig.networks = listOf(NetworkCapabilities.TRANSPORT_VPN)
        val start = rig.startEngine("start")
        start.openTunnel(rig.systemStart())
        assertNotNull(start.session)
        assertNotNull(shown().apply { openTunnel() }.session)
        assertEquals(2, rig.consentsRead)
    }

    @Test
    fun aPressOnTheTileDuringARestartIsThePersonsStart() {
        val (start, attempt) = restarted()
        rig.act(GlitchVpnService.ACTION_QUICK_START)
        assertEquals(attempt, rig.attempt())
        rig.networks = listOf(NetworkCapabilities.TRANSPORT_VPN)
        start.openTunnel(attempt)
        assertNotNull(start.session)
        assertTrue(comesBack())
    }

    @Test
    fun aRestartDuringAPressOnTheTileLeavesItThePersons() {
        rig.startEngine("start")
        val attempt = rig.systemStart()
        rig.service.onStartCommand(null, 0, 0)
        assertEquals(attempt, rig.attempt())
        assertFalse(GlitchVpnService.isRestart(attempt))
    }

    @Test
    fun theLookForAnotherVpnDoesNotAnswerForTheHandler() {
        val (start, attempt) = restarted()
        assertTrue(GlitchVpnService.isRestart(attempt))
        assertFalse(GlitchVpnService.isRestart(attempt + 1))
        start.call("systemStart", attempt)
        rig.act(GlitchVpnService.ACTION_QUICK_START)
        assertFalse(GlitchVpnService.isRestart(attempt))
        // The handler has read `restart` only, so its decline answers no press.
        start.call("declineSystemStart", attempt)
        assertEquals(attempt, rig.attempt())
    }

    @Test
    fun aRestartThatDiesBeforeAMinuteOfSessionIsTheLast() {
        val (start, attempt) = restarted()
        start.openTunnel(attempt)
        start.phase("connected")
        rig.pass(59_999)
        assertFalse(comesBack())
    }

    @Test
    fun aRestartThatLastedAMinuteMayBeFollowedByAnother() {
        val (start, attempt) = restarted()
        start.openTunnel(attempt)
        start.phase("connected")
        rig.pass(60_000)
        assertTrue(comesBack())
    }

    @Test
    fun aDisconnectInTheMinuteIsNotTakenBackWhenItIsUp() {
        for (end in listOf<(ServiceRig.Engine) -> Unit>(
            { it.call("disconnectAsked") },
            { rig.service.onRevoke() },
        )) {
            val (start, attempt) = restarted()
            start.openTunnel(attempt)
            start.phase("connected")
            rig.pass(59_999)
            end(start)
            rig.pass(1)
            assertFalse(comesBack())
        }
    }

    @Test
    fun aSessionBeingReplacedWhenItsMinuteIsUpProvesNothing() {
        val (start, attempt) = restarted()
        start.openTunnel(attempt)
        start.phase("connected")
        rig.pass(40_000)
        start.phase("replacing")
        rig.pass(20_000)
        assertFalse(comesBack())
    }

    @Test
    fun theMinuteOfAReplacedSessionProvesNothingForTheNext() {
        val (start, attempt) = restarted()
        start.openTunnel(attempt)
        start.phase("connected")
        rig.pass(30_000)
        start.phase("replacing")
        start.openTunnel(attempt)
        start.phase("connected")
        rig.pass(30_000)
        assertFalse(comesBack())
    }

    @Test
    fun aSessionThatNeverConnectedProvesNothing() {
        val (start, attempt) = restarted()
        start.openTunnel(attempt)
        rig.pass(60_000)
        assertFalse(comesBack())
    }

    @Test
    fun aConnectInTheAppAllowsARestartAgain() {
        restarted()
        shown().openTunnel()
        assertTrue(comesBack())
    }

    @Test
    fun aPressOnTheTileAllowsARestartAgain() {
        restarted()
        assertFalse(comesBack())
        rig.startEngine("start").openTunnel(rig.systemStart())
        assertTrue(comesBack())
    }

    @Test
    fun alwaysOnIsStartedWhateverTheRestartBefore() {
        restarted()
        rig.die()
        rig.startEngine("start")
        rig.act(VpnService.SERVICE_INTERFACE)
        assertTrue(GlitchVpnService.inForeground)
    }

    @Test
    fun aRestartThatCannotBeStoredStops() {
        connected()
        rig.storageWrites = false
        assertFalse(comesBack())
    }
}
