package com.glitch_vpn.core

import kotlin.test.Test
import kotlin.test.assertEquals

internal class BatteryLimitTest {
    @Test
    fun anExemptionIsUnrestrictedEvenWhenBackgroundRestricted() {
        assertEquals("unrestricted", BatteryLimit.UNRESTRICTED)
        assertEquals(
            BatteryLimit.UNRESTRICTED,
            BatteryLimit.of(ignoringOptimizations = true, backgroundRestricted = true),
        )
        assertEquals(
            BatteryLimit.UNRESTRICTED,
            BatteryLimit.of(ignoringOptimizations = true, backgroundRestricted = false),
        )
    }

    @Test
    fun backgroundRestrictedIsRestrictedAndEverythingElseIsOptimized() {
        assertEquals("restricted", BatteryLimit.RESTRICTED)
        assertEquals("optimized", BatteryLimit.OPTIMIZED)
        assertEquals(
            BatteryLimit.RESTRICTED,
            BatteryLimit.of(ignoringOptimizations = false, backgroundRestricted = true),
        )
        assertEquals(
            BatteryLimit.OPTIMIZED,
            BatteryLimit.of(ignoringOptimizations = false, backgroundRestricted = false),
        )
    }
}
