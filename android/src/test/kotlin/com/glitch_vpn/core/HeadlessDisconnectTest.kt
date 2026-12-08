package com.glitch_vpn.core

import kotlin.test.Test
import kotlin.test.assertFalse
import kotlin.test.assertTrue

internal class HeadlessDisconnectTest {
    @Test
    fun aSecondDisconnectIsSkippedWhileTheFirstIsOpen() {
        val disconnect = HeadlessDisconnect()
        assertTrue(disconnect.begin())
        assertFalse(disconnect.begin())
    }

    @Test
    fun aSecondDisconnectStartsOnceTheFirstHasFinished() {
        val disconnect = HeadlessDisconnect()
        assertTrue(disconnect.begin())
        disconnect.finished()
        assertTrue(disconnect.begin())
    }

    @Test
    fun finishingWithNoneOpenStillAllowsTheNext() {
        val disconnect = HeadlessDisconnect()
        disconnect.finished()
        assertTrue(disconnect.begin())
    }
}
