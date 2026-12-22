package com.glitch_vpn.core

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull

internal class EngineTrafficTest {
    @Test
    fun readsRxThenTxThenTheLink() {
        assertEquals(EngineTraffic(1024, 512, EngineLink.Up), parseEngineTraffic("1024,512,up"))
        assertEquals(EngineTraffic(1024, 512, EngineLink.Down), parseEngineTraffic("1024,512,down"))
    }

    @Test
    fun anUnknownLinkIsEmptyOrAbsent() {
        assertEquals(EngineTraffic(1024, 512, null), parseEngineTraffic("1024,512,"))
        assertEquals(EngineTraffic(1024, 512, null), parseEngineTraffic("1024,512"))
    }

    @Test
    fun noEngineRunningIsNull() {
        assertNull(parseEngineTraffic(""))
        assertNull(parseEngineTraffic("starting"))
    }

    @Test
    fun garbageIsNull() {
        assertNull(parseEngineTraffic("1024"))
        assertNull(parseEngineTraffic("a,b"))
        assertNull(parseEngineTraffic("1,2,3"))
        assertNull(parseEngineTraffic("1,2,sideways"))
        assertNull(parseEngineTraffic("1,2,up,4"))
    }
}
