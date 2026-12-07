package com.glitch_vpn.core

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

internal class VpnConsentTest {
    @Test
    fun theOpIsActivateVpnAndOnlyModeAllowedIsGranted() {
        assertEquals("android:activate_vpn", VpnConsent.OP)
        assertEquals(0, VpnConsent.MODE_ALLOWED)
        assertTrue(VpnConsent.granted(VpnConsent.MODE_ALLOWED))
    }

    @Test
    fun everyOtherModeIsNotGranted() {
        // AppOpsManager: IGNORED, ERRORED, DEFAULT, FOREGROUND, and anything else.
        assertFalse(VpnConsent.granted(1))
        assertFalse(VpnConsent.granted(2))
        assertFalse(VpnConsent.granted(3))
        assertFalse(VpnConsent.granted(4))
        assertFalse(VpnConsent.granted(5))
        assertFalse(VpnConsent.granted(-1))
    }
}
