package com.glitch_vpn.core

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

internal class HeadlessDisconnectTest {
    @Test
    fun theStoredHandlerRunsHeadlessOnceTheInterfaceHasGone() {
        assertEquals(DisconnectListener.Headless, disconnectListener(uiAttached = false, systemStartEngine = false))
        assertEquals(DisconnectListener.SystemStart, disconnectListener(uiAttached = false, systemStartEngine = true))
        for (engine in listOf(true, false)) {
            assertEquals(DisconnectListener.Interface, disconnectListener(uiAttached = true, engine))
        }
    }

    @Test
    fun aSecondDisconnectIsSkippedWhileTheFirstIsOpen() {
        val disconnect = HeadlessDisconnect()
        assertNotNull(disconnect.begin())
        assertNull(disconnect.begin())
    }

    @Test
    fun anEngineThatIsUpAlreadyOpensNoRequest() {
        val disconnect = HeadlessDisconnect()
        val first = disconnect.begin()!!
        val adopted = disconnect.adopt()
        disconnect.done(adopted)
        assertNull(disconnect.begin())
        disconnect.done(first)
        disconnect.adopt()
        assertNotNull(disconnect.begin())
    }

    @Test
    fun aSecondDisconnectStartsOnceTheFirstHasFinished() {
        val disconnect = HeadlessDisconnect()
        assertNotNull(disconnect.begin())
        disconnect.finished()
        assertNotNull(disconnect.begin())
    }

    @Test
    fun finishingWithNoneOpenStillAllowsTheNext() {
        val disconnect = HeadlessDisconnect()
        disconnect.finished()
        assertNotNull(disconnect.begin())
    }

    @Test
    fun finalizeLeavesTheEngineAlive() {
        val disconnect = HeadlessDisconnect()
        val id = disconnect.begin()!!
        disconnect.finished()
        assertTrue(disconnect.alive(id))
    }

    @Test
    fun theDoneSignalDestroysTheEngine() {
        val disconnect = HeadlessDisconnect()
        val id = disconnect.begin()!!
        disconnect.done(id)
        assertFalse(disconnect.alive(id))
    }

    @Test
    fun theBackstopDestroysTheEngine() {
        val disconnect = HeadlessDisconnect()
        val id = disconnect.begin()!!
        disconnect.backstop(id)
        assertFalse(disconnect.alive(id))
        assertNotNull(disconnect.begin())
    }

    @Test
    fun aRequestAfterFinalizeIsNotSkipped() {
        val disconnect = HeadlessDisconnect()
        val first = disconnect.begin()!!
        disconnect.finished()
        val second = assertNotNull(disconnect.begin())
        assertTrue(first != second)
        assertTrue(disconnect.alive(first))
        assertTrue(disconnect.alive(second))
        disconnect.done(first)
        assertFalse(disconnect.alive(first))
        assertTrue(disconnect.alive(second))
    }

    @Test
    fun anOlderBackstopDoesNotDropTheOpenRequest() {
        val disconnect = HeadlessDisconnect()
        val first = disconnect.begin()!!
        disconnect.finished()
        val second = disconnect.begin()!!
        disconnect.backstop(first)
        assertFalse(disconnect.alive(first))
        assertTrue(disconnect.alive(second))
        assertNull(disconnect.begin())
    }
}
