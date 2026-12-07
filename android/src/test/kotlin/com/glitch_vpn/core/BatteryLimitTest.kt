package com.glitch_vpn.core

import kotlin.test.Test
import kotlin.test.assertEquals

internal class BatteryLimitTest {
    @Test
    fun anExemptionIsUnrestrictedEvenWhenBackgroundRestricted() {
        assertEquals("unrestricted", BatteryLimit.UNRESTRICTED)
        assertEquals(
            BatteryLimit.UNRESTRICTED,
            BatteryLimit.of(28, ignoringOptimizations = true, backgroundRestricted = true),
        )
        assertEquals(
            BatteryLimit.UNRESTRICTED,
            BatteryLimit.of(28, ignoringOptimizations = true, backgroundRestricted = false),
        )
    }

    @Test
    fun backgroundRestrictedIsRestrictedAndEverythingElseIsOptimized() {
        assertEquals("restricted", BatteryLimit.RESTRICTED)
        assertEquals("optimized", BatteryLimit.OPTIMIZED)
        assertEquals(
            BatteryLimit.RESTRICTED,
            BatteryLimit.of(28, ignoringOptimizations = false, backgroundRestricted = true),
        )
        assertEquals(
            BatteryLimit.OPTIMIZED,
            BatteryLimit.of(23, ignoringOptimizations = false, backgroundRestricted = false),
        )
        assertEquals(
            BatteryLimit.OPTIMIZED,
            BatteryLimit.of(28, ignoringOptimizations = false, backgroundRestricted = false),
        )
    }

    @Test
    fun beforeDozeTheStateIsUnrestricted() {
        assertEquals(23, BatteryLimit.DOZE_SDK)
        assertEquals(
            BatteryLimit.UNRESTRICTED,
            BatteryLimit.of(21, ignoringOptimizations = false, backgroundRestricted = false),
        )
        assertEquals(
            BatteryLimit.UNRESTRICTED,
            BatteryLimit.of(22, ignoringOptimizations = false, backgroundRestricted = true),
        )
        assertEquals(
            BatteryLimit.UNRESTRICTED,
            BatteryLimit.of(22, ignoringOptimizations = true, backgroundRestricted = true),
        )
    }
}
