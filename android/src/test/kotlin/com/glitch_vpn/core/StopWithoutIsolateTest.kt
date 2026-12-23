package com.glitch_vpn.core

import java.util.concurrent.ConcurrentLinkedQueue
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue
import org.mockito.Mockito

/** The service gives up on whoever was to stop the engine, and stops it by the session's name. */
internal class StopWithoutIsolateTest {
    private val rig = ServiceRig()

    @AfterTest
    fun close() {
        rig.coreStops = {}
        rig.close()
    }

    private fun shown() = rig.Engine("interface").show()

    private fun press() = rig.act(GlitchVpnService.ACTION_DISCONNECT)

    private fun ServiceRig.Engine.isOver() {
        GlitchVpnService.sessionOver(checkNotNull(session))
        rig.runPosted()
    }

    private fun assertLetGo() {
        assertNull(GlitchVpnService.sessionKind)
        assertFalse(GlitchVpnService.inForeground)
        assertFalse(rig.notificationUp)
        assertFalse(rig.wakeLockHeld)
        assertEquals(emptyList(), rig.ownBindings)
    }

    private fun assertHeld() {
        assertTrue(rig.notificationUp)
        assertTrue(rig.wakeLockHeld)
        assertEquals(1, rig.ownBindings.size)
    }

    @Test
    fun anInterfaceGoneAfterThePressLeavesTheStopToTheService() {
        val gone = shown().apply { openTunnel() }
        press()
        gone.destroy()
        rig.pass(14_999)
        assertEquals(emptyList(), rig.stopsInCore())
        assertHeld()

        rig.pass(1)
        assertEquals(listOf(gone.session), rig.stopsInCore())
        Mockito.verify(rig.established.single()).close()
        assertLetGo()
    }

    @Test
    fun aProxyWhoseInterfaceIsGoneIsStoppedToo() {
        val gone = shown().apply { openProxy() }
        press()
        gone.destroy()
        rig.pass(15_000)
        assertEquals(listOf(gone.session), rig.stopsInCore())
        assertLetGo()
    }

    @Test
    fun aRevokesLimitStaysWhenDisconnectingArrives() {
        val opener = shown().apply { openTunnel() }
        rig.service.onRevoke()
        rig.runPosted()
        rig.pass(1_000)
        opener.phase("disconnecting")
        rig.pass(3_999)
        assertEquals(emptyList(), rig.stopsInCore())
        assertHeld()

        rig.pass(1)
        assertEquals(listOf(opener.session), rig.stopsInCore())
        assertLetGo()
    }

    @Test
    fun aRevokeBringsTheLimitNearer() {
        val opener = shown().apply { openTunnel(); phase("disconnecting") }
        rig.pass(1_000)
        rig.service.onRevoke()
        rig.runPosted()
        rig.pass(5_000)
        assertEquals(listOf(opener.session), rig.stopsInCore())
        assertLetGo()
    }

    @Test
    fun anEarlierSessionsLimitIsNotTheNextOnes() {
        val opener = shown().apply { openTunnel() }
        press()
        rig.pass(10_000)
        opener.openTunnel()
        press()
        rig.pass(14_999)
        assertEquals(emptyList(), rig.stopsInCore())
        rig.pass(1)
        assertEquals(listOf(opener.session), rig.stopsInCore())
        assertLetGo()
    }

    @Test
    fun aHeadlessEngineThatFailsLeavesTheStopToTheService() {
        val gone = shown().apply { openTunnel(); destroy() }
        press()
        assertEquals(emptyList(), rig.engines)
        rig.pass(15_000)
        assertEquals(listOf(gone.session), rig.stopsInCore())
        assertLetGo()
    }

    @Test
    fun aStopTheCoreEndsInTimeIsNotAskedForAgain() {
        val opener = shown().apply { openTunnel() }
        press()
        opener.isOver()
        rig.pass(15_000)
        assertEquals(emptyList(), rig.stopsInCore())
    }

    @Test
    fun aSlowStopIsAskedForOnceAndItsLateEndChangesNothing() {
        val opener = shown().apply { openTunnel(); phase("disconnecting") }
        rig.pass(15_000)
        opener.isOver()
        rig.pass(60_000)
        assertEquals(listOf(opener.session), rig.stopsInCore())
        assertLetGo()
    }

    @Test
    fun aSessionBegunBeforeTheLimitIsLeftAlone() {
        val opener = shown().apply { openTunnel() }
        press()
        opener.openTunnel()
        rig.pass(15_000)
        assertEquals(emptyList(), rig.stopsInCore())
        assertEquals(opener.session, GlitchVpnService.currentSession)
        assertEquals(SessionKind.Tunnel, GlitchVpnService.sessionKind)
    }

    @Test
    fun aStopThatWaitsForTheCoreHoldsNothingBackAndKeepsItsName() {
        val released = CountDownLatch(1)
        val askedOn = ConcurrentLinkedQueue<Thread>()
        rig.coreStops = { askedOn += Thread.currentThread(); released.await(5, TimeUnit.SECONDS) }
        val opener = shown().apply { openTunnel() }
        val first = opener.session
        press()
        rig.pass(15_000)
        assertLetGo()

        opener.openTunnel()
        val second = opener.session
        press()
        rig.pass(15_000)
        opener.openTunnel()
        released.countDown()
        assertEquals(listOf(first, second), rig.stopsInCore())
        assertFalse(Thread.currentThread() in askedOn)
        assertEquals(SessionKind.Tunnel, GlitchVpnService.sessionKind)
    }

    @Test
    fun aCoreWithoutTheCallLetsTheServiceGoAllTheSame() {
        rig.coreStops = { throw UnsatisfiedLinkError("nativeStopSession") }
        val opener = shown().apply { openTunnel() }
        press()
        rig.pass(15_000)
        assertEquals(listOf(opener.session), rig.stopsInCore())
        assertLetGo()
        opener.openTunnel()
        assertEquals(SessionKind.Tunnel, GlitchVpnService.sessionKind)
    }

    @Test
    fun aReplaceNobodyFinishesStopsTheReplacedSession() {
        val gone = shown().apply { openTunnel(); phase("replacing"); destroy() }
        rig.pass(29_999)
        assertEquals(emptyList(), rig.stopsInCore())
        rig.pass(1)
        assertEquals(listOf(gone.session), rig.stopsInCore())
        assertLetGo()
    }

    @Test
    fun aReplaceThatWasFinishedStopsNothing() {
        val opener = shown().apply { openTunnel(); phase("replacing"); openTunnel() }
        rig.pass(30_000)
        assertEquals(emptyList(), rig.stopsInCore())
        assertEquals(opener.session, GlitchVpnService.currentSession)
    }
}
